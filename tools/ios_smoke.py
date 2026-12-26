"""Runs the examples in Apple's iOS simulator (`make ios-smoke`, on a Mac).

Each debug app (build/ios/<app>.app) is installed on a simulated iPhone, started
and driven through its control socket (a simulated app is a process of the Mac,
so `--control` names a path of the Mac's); the system's own part is asked of the
simulator: leaving for the home screen and coming back, light and dark, and what
is on its screen (screenshots/ios/).
"""

import glob
import json
import os
import socket
import struct
import subprocess
import sys
import tempfile
import time

import phone_screen


def simctl(*args, check=True):
    r = subprocess.run(['xcrun', 'simctl', *args], capture_output=True, text=True, timeout=300)
    if check and r.returncode:
        raise RuntimeError(f'simctl {" ".join(args)}: {r.stderr.strip()}')
    return r.stdout.strip()


def phone():
    """A simulated iPhone, booted."""
    runtimes = json.loads(simctl('list', 'devices', 'available', '--json'))['devices']
    for runtime in sorted(runtimes, reverse=True):
        for d in runtimes[runtime]:
            if 'iOS' in runtime and d['name'].startswith('iPhone'):
                print(f'{d["name"]}, {runtime.rsplit(".", 1)[-1]}', flush=True)
                if d['state'] != 'Booted':
                    simctl('boot', d['udid'])
                simctl('bootstatus', d['udid'], '-b')
                # It goes on starting for a while, and ends what takes long to open:
                # one of its own apps first.
                simctl('launch', d['udid'], 'com.apple.Preferences', check=False)
                time.sleep(20)
                simctl('terminate', d['udid'], 'com.apple.Preferences', check=False)
                return d['udid']
    raise SystemExit('ios_smoke: Xcode has no simulated iPhone')


class App:
    started = False  # one did, since the simulator began

    def __init__(self, device, name, work):
        self.device, self.name, self.id = device, name, f'org.gler.{name}'
        self.sock, self.log = os.path.join(work, f'{name}.sock'), os.path.join(work, f'{name}.log')
        self.began = time.time()
        simctl('install', device, f'build/ios/{name}.app')
        self.unanswered = ''
        self.start()
        # (The system ends the first app after the simulator's own start when that
        # takes long: once more then, unless it crashed.)
        for again in (True, True, False):
            try:
                self.wait(lambda: self.ctl('tree').get('ok'), 'the app does not answer', 90)
                break
            except AssertionError:
                if not again or App.started or self.running() or self.crash_report():
                    raise
                print(f'{name:<8} was ended as it started: once more', flush=True)
                self.start()
        App.started = True
        self.wait(lambda: self.frames() > 0, 'no frame was drawn')
        assert self.window()['gpu'], 'the GPU did not start: drawn by the CPU'

    def start(self):
        """Starts it, what it writes going to `log`."""
        with open(self.log, 'w') as log:
            self.launched = subprocess.Popen(['xcrun', 'simctl', 'launch', '--console-pty', self.device, self.id, '--control', self.sock], stdin=subprocess.DEVNULL, stdout=log, stderr=log)

    def crash_report(self):
        """The path of the one the system wrote since the app was installed, '' for none."""
        time.sleep(3)  # (it takes a moment)
        found = glob.glob(os.path.expanduser(f'~/Library/Logs/DiagnosticReports/{self.name}*.ips'))
        return max((f for f in found if os.path.getmtime(f) > self.began), key=os.path.getmtime, default='')

    def running(self):
        return subprocess.run(['pgrep', '-f', f'/{self.name}.app/{self.name}'], stdout=subprocess.DEVNULL).returncode == 0

    def what_happened(self):
        """What the app wrote, whether it runs, its crash report and what the system says of it."""
        def sh(command):
            return subprocess.run(['sh', '-c', command], capture_output=True, text=True, errors='replace').stdout
        out = [f'control: {self.unanswered}', f'started: exit {self.launched.poll()}']
        if os.path.exists(self.log):
            with open(self.log, errors='replace') as f:
                out.append('wrote: ' + f.read()[-1500:])
        out.append('processes: ' + sh(f'ps -axo pid,stat,time,command | grep "[/]{self.name}.app/"')[-500:])
        report = self.crash_report()
        if report:
            with open(report, errors='replace') as f:
                f.readline()
                crash = json.loads(f.read())
            images = crash.get('usedImages', [])
            stack = next((t for t in crash.get('threads', []) if t.get('triggered')), {}).get('frames', [])[:15]
            out.append(f'crash: {crash.get("exception")} {crash.get("termination")} {crash.get("asi")}')
            out += [f'  {images[f["imageIndex"]].get("name")} {f.get("symbol", hex(f["imageOffset"]))}' for f in stack]
        else:
            out.append('system: ' + sh(f'xcrun simctl spawn {self.device} log show --last 90s --style compact --predicate \'process == "{self.name}"\' | cut -c1-300 | tail -30'))
        return '\n'.join(out)

    def ctl(self, line):
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
            s.settimeout(20)
            try:
                s.connect(self.sock)
                s.sendall(line.encode() + b'\n')
                data = b''
                while not data.endswith(b'\n'):
                    more = s.recv(1 << 16)
                    if not more:
                        return {}
                    data += more
                return json.loads(data)
            except OSError as e:
                self.unanswered = f'{self.sock}: {e}'
                return {}

    def do(self, line):
        got = self.ctl(line)
        assert got.get('ok'), f'{line}: {got}'
        return got

    def frames(self):
        return self.ctl('perf').get('perf', {}).get('counters', {}).get('presented', 0)

    def window(self):
        return self.do('windows')['windows'][0]

    def wait(self, test, what, seconds=60):  # (a shared Mac is slow at times)
        until = time.monotonic() + seconds
        while time.monotonic() < until:
            if got := test():
                return got
            time.sleep(0.2)
        raise AssertionError(f'{what}; it shows:\n{self.ctl("tree").get("tree", "(nothing)")}')

    def shows(self, text):
        self.wait(lambda: text in self.ctl('tree').get('tree', ''), f'no {text!r}')

    def on_screen(self):
        """The simulated screen shows what the app means to draw, soon."""
        until = time.monotonic() + 20
        while wrong := self.off_screen():
            assert time.monotonic() < until, f'the screen shows something else: {wrong}'
            time.sleep(1)

    def off_screen(self):
        """What differs between the two, '' for nothing."""
        self.do(f'screenshot {self.sock}.meant')
        path = f'{self.sock}.bmp'
        simctl('io', self.device, 'screenshot', '--type=bmp', path)
        with open(path, 'rb') as f:
            data = f.read()
        start, = struct.unpack('<I', data[10:14])
        w, h, _, bits = struct.unpack('<iiHH', data[18:30])
        step, row = bits // 8, (w * bits // 8 + 3) // 4 * 4

        def px(x, y):
            at = start + (h - 1 - y if h > 0 else y) * row + x * step
            return data[at + 2], data[at + 1], data[at]
        window = self.window()
        with open(f'{self.sock}.meant.png', 'rb') as f:
            return phone_screen.shows(f.read(), px, window['scale'], window['place'])

    def shot(self, what=''):
        os.makedirs('screenshots/ios', exist_ok=True)
        simctl('io', self.device, 'screenshot', f'screenshots/ios/{self.name}{what}.png')


def counter(app):
    app.do('click #inc')
    app.do('click #inc')
    app.shows('#count "2"')
    w = app.window()
    assert w['scale'] >= 2 and w['place'][1] > 0, f'no room for the status bar: {w}'
    time.sleep(1)
    before = app.frames()
    time.sleep(2)
    assert app.frames() == before, f'{app.frames() - before} frames drawn while nothing happens'
    app.on_screen()
    app.shot()


def todo(app):
    tall = app.window()['size'][1]
    app.do('click #new')
    app.do('type "Buy milk"')
    app.do('key enter')
    app.shows('"Buy milk"')
    # (A simulator without its window can count as one with a keyboard of its own:
    # iOS then shows none, which is not the app's doing.)
    until = time.monotonic() + 10
    while app.window()['size'][1] > tall * 0.8 and time.monotonic() < until:
        time.sleep(0.5)
    app.shot()
    if app.window()['size'][1] > tall * 0.8:
        print('todo     (iOS shows no keyboard here: the room it takes was not tried)')
    # Away and back: everything is still there.
    simctl('launch', app.device, 'com.apple.Preferences')
    time.sleep(3)
    simctl('launch', app.device, app.id)
    app.shows('"Buy milk"')
    before = app.frames()
    app.do('click #filter')
    app.wait(lambda: app.frames() > before, 'nothing was drawn after coming back')


def widgets(app):
    app.do('fill #name "Ada Lovelace"')
    app.shows('"Ada Lovelace"')
    simctl('ui', app.device, 'appearance', 'dark')
    app.wait(lambda: app.do('tree') and app.on_screen() is None, 'dark does not show')
    app.shot('-dark')
    simctl('ui', app.device, 'appearance', 'light')
    app.do('choose #tabs About')
    time.sleep(1)
    app.shot()


def music(app):
    app.shows('Gler Music')
    app.on_screen()
    app.shot()


def cube(app):
    app.wait(lambda: app.frames() > 5, 'the cube does not turn')
    app.shot()


def main():
    names = sys.argv[1:] or ['counter', 'todo', 'widgets', 'music', 'cube']
    failed = 0
    device = phone()
    # (A socket's path is short: not the Mac's own temporary directory.)
    with tempfile.TemporaryDirectory(dir='/tmp') as work:
        for name in names:
            app = None
            try:
                app = App.__new__(App)
                app.__init__(device, name, work)
                globals()[name](app)
                app.do('tree')  # (still there)
                assert not app.crash_report(), 'it crashed'
                print(f'{name:<8} ok', flush=True)
            except (AssertionError, RuntimeError, KeyError) as e:
                failed += 1
                print(f'{name:<8} FAILED: {type(e).__name__} {e}\n{app.what_happened()}', flush=True)
                try:
                    app.shot('-failed')
                except RuntimeError:
                    pass
            finally:
                simctl('terminate', device, f'org.gler.{name}', check=False)
    if failed:
        raise SystemExit(f'ios_smoke: {failed} of {len(names)} examples failed')


if __name__ == '__main__':
    main()

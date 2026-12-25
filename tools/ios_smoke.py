"""Runs the examples in Apple's iOS simulator (`make ios-smoke`, on a Mac).

Each debug app (build/ios/<app>.app) is installed on a simulated iPhone, started
and driven through its control socket (a simulated app is a process of the Mac,
so `--control` names a path of the Mac's); the system's own part is asked of the
simulator: leaving for the home screen and coming back, light and dark, and what
is on its screen (screenshots/ios/).
"""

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
                return d['udid']
    raise SystemExit('ios_smoke: Xcode has no simulated iPhone')


class App:
    def __init__(self, device, name, work):
        self.device, self.name, self.id = device, name, f'org.skald.{name}'
        self.sock, self.log = os.path.join(work, f'{name}.sock'), os.path.join(work, f'{name}.log')
        simctl('install', device, f'build/ios/{name}.app')
        self.start()
        self.wait(lambda: self.ctl('tree').get('ok'), 'the app does not answer', 60)
        self.wait(lambda: self.frames() > 0, 'no frame was drawn')

    def start(self):
        """Starts it, or brings it to the front."""
        simctl('launch', f'--stdout={self.log}', f'--stderr={self.log}', self.device, self.id, '--control', self.sock)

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
            except OSError:
                return {}

    def do(self, line):
        got = self.ctl(line)
        assert got.get('ok'), f'{line}: {got}'
        return got

    def frames(self):
        return self.ctl('perf').get('perf', {}).get('counters', {}).get('presented', 0)

    def window(self):
        return self.do('windows')['windows'][0]

    def wait(self, test, what, seconds=20):
        until = time.monotonic() + seconds
        while time.monotonic() < until:
            if got := test():
                return got
            time.sleep(0.2)
        raise AssertionError(f'{what}; it shows:\n{self.ctl("tree").get("tree", "(nothing)")}')

    def shows(self, text):
        self.wait(lambda: text in self.ctl('tree').get('tree', ''), f'no {text!r}')

    def on_screen(self):
        """The simulated screen shows what the app means to draw."""
        time.sleep(1)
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
            wrong = phone_screen.shows(f.read(), px, window['scale'], window['place'])
        assert not wrong, f'the screen shows something else: {wrong}'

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
    app.do('type Buy milk')
    app.do('key enter')
    app.shows('"Buy milk"')
    time.sleep(2)
    keyboard = app.window()['size'][1]
    app.shot()
    assert keyboard < tall * 0.8, f'the keyboard takes no room: {keyboard} of {tall}'
    # Away and back: everything is still there.
    simctl('launch', app.device, 'com.apple.Preferences')
    time.sleep(3)
    app.start()
    app.shows('"Buy milk"')
    before = app.frames()
    app.do('click #filter')
    app.wait(lambda: app.frames() > before, 'nothing was drawn after coming back')


def widgets(app):
    app.do('fill #name "Ada Lovelace"')
    app.shows('"Ada Lovelace"')
    simctl('ui', app.device, 'appearance', 'dark')
    time.sleep(1)
    app.shot('-dark')
    simctl('ui', app.device, 'appearance', 'light')
    app.do('choose #tabs About')
    time.sleep(1)
    app.shot()


def music(app):
    app.shows('Skald Music')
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
                print(f'{name:<8} ok', flush=True)
            except (AssertionError, RuntimeError, KeyError) as e:
                failed += 1
                log = open(app.log, errors='replace').read()[-3000:] if os.path.exists(getattr(app, 'log', '')) else ''
                crash = subprocess.run(['sh', '-c', f'cat "$(ls -t ~/Library/Logs/DiagnosticReports/{name}*.ips 2>/dev/null | head -1)" 2>/dev/null | grep -oE \'"symbol":"[^"]*"\' | head -30'], capture_output=True, text=True).stdout
                print(f'{name:<8} FAILED: {type(e).__name__} {e}\n{log}\n{crash}', flush=True)
                try:
                    app.shot('-failed')
                except RuntimeError:
                    pass
            finally:
                simctl('terminate', device, f'org.skald.{name}', check=False)
    if failed:
        raise SystemExit(f'ios_smoke: {failed} of {len(names)} examples failed')


if __name__ == '__main__':
    main()

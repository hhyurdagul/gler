"""Runs the examples on an Android device or emulator (`make android-smoke`).

Each debug package (build/android/<app>.apk) is installed and started, and
driven two ways at once: by Android itself (`adb shell input`: fingers, the
keyboard, the back button, the home screen, turning the screen) and by its own
control socket, which adb forwards to this computer, to say what came of it.
Without a device it starts an emulator (GLER_AVD_SDK, in the `android-ci` dev
shell) and stops it after.
"""

import json
import os
import shutil
import re
import socket
import struct
import subprocess
import sys
import tempfile
import time

import phone_screen

ADB = [os.path.join(os.environ['ANDROID_HOME'], 'platform-tools', 'adb')]


def adb(*args, binary=False, check=True):
    try:
        for _ in range(3):
            r = subprocess.run([*ADB, *args], capture_output=True, timeout=120)
            if b'device offline' not in r.stderr:
                break
            subprocess.run([*ADB, 'wait-for-device'], timeout=60)  # (a busy emulator's connection comes and goes)
    except subprocess.TimeoutExpired:
        raise RuntimeError(f'adb {" ".join(args)}: no answer in 2 minutes') from None
    if check and r.returncode:
        raise RuntimeError(f'adb {" ".join(args)}: {r.stderr.decode(errors="replace").strip() or r.stdout.decode(errors="replace").strip()}')
    return r.stdout if binary else r.stdout.decode(errors='replace').strip()


def connected():
    return any(line.endswith('\tdevice') for line in adb('devices').split('\n'))


def reconnected(seconds=60):
    """Whether the device is there, now or soon."""
    try:
        subprocess.run([*ADB, 'wait-for-device'], timeout=seconds)
    except subprocess.TimeoutExpired:
        pass
    return connected()


class App:
    """One example on the device."""

    def __init__(self, name, work):
        self.name, self.id, self.sock = name, f'org.gler.{name}', os.path.join(work, f'{name}.sock')
        adb('uninstall', self.id, check=False)
        adb('install', '-r', f'build/android/{name}.apk')
        adb('logcat', '-c')
        self.start()
        self.forward()
        self.wait(lambda: self.ctl('tree').get('ok'), 'the app does not answer', 60)
        self.wait(lambda: self.frames() > 0, 'no frame was drawn')

    def forward(self):
        # (adb keeps a forward it has, and does not make the socket's file again.)
        adb('forward', '--remove', f'localfilesystem:{self.sock}', check=False)
        if os.path.exists(self.sock):
            os.remove(self.sock)
        adb('forward', f'localfilesystem:{self.sock}', f'localabstract:gler-{self.id}')

    def start(self, *args):
        adb('shell', 'am', 'start', '-n', f'{self.id}/org.gler.GlerActivity', *(('--esa', 'args', ','.join(args)) if args else ()))

    def ctl(self, line):
        """One command's reply ({} while the app does not answer)."""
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

    def window(self):
        for _ in range(5):
            if windows := self.ctl('windows').get('windows'):
                return windows[0]
            # (A busy emulator's connection comes and goes, and takes the forward along.)
            reconnected()
            self.forward()
            time.sleep(2)
        raise AssertionError('the app does not answer')

    def settled(self):
        """The app's size once it stays: the system's bars and keyboard slide."""
        size, since = self.window()['size'], time.monotonic()
        while time.monotonic() - since < 1.5:
            time.sleep(0.2)
            now = self.window()['size']
            if now != size:
                size, since = now, time.monotonic()
        return size

    def frames(self):
        return self.ctl('perf').get('perf', {}).get('counters', {}).get('presented', 0)

    def wait(self, test, what, seconds=15):
        for _ in range(2):
            until = time.monotonic() + seconds
            while time.monotonic() < until:
                if got := test():
                    return got
                time.sleep(0.2)
            if self.ctl('tree'):
                break
            reconnected()  # (as in `window`)
            self.forward()
        raise AssertionError(f'{what}; it shows:\n{self.ctl("tree").get("tree", "(nothing)")}')

    def shows(self, text):
        self.wait(lambda: text in self.ctl('tree').get('tree', ''), f'no {text!r}')

    def open(self, node):
        """Whether the menu or dialog shows."""
        return re.search(re.escape(node) + r' [^\n\[]*\bopen\b', self.ctl('tree').get('tree', ''))

    def px(self, node, dx=0.5):
        """Screen px at `dx` of the node's width, in its middle."""
        window = self.window()
        place, scale = window['place'], window['scale']
        at = re.search(re.escape(node) + r'(?= ).*?\[(-?\d+),(-?\d+) (\d+)x(\d+)\]', self.ctl('tree')['tree'])
        x, y, w, h = map(int, at.groups())
        return round((x + w * dx) * scale + place[0]), round((y + h / 2) * scale + place[1])

    def tap(self, node, dx=0.5):
        x, y = self.px(node, dx)
        adb('shell', 'input', 'tap', str(x), str(y))

    def hold(self, node, dx=0.5):
        x, y = self.px(node, dx)
        adb('shell', 'input', 'swipe', str(x), str(y), str(x), str(y), '2500')

    def key(self, code):
        adb('shell', 'input', 'keyevent', code)

    def on_screen(self):
        """The screen shows what the app means to draw, soon."""
        until = time.monotonic() + 40
        while wrong := self.off_screen():
            assert time.monotonic() < until, f'the screen shows something else: {wrong}'
            # The emulator shows a picture that its software GPU takes long for as
            # black ("Timeout when waiting for the Qsri fence" in its log): one that
            # changes little is quick.
            self.ctl('key tab')
            time.sleep(1)

    def off_screen(self):
        """What differs between the two, '' for nothing."""
        self.wait(lambda: self.ctl('screenshot shot').get('ok'), 'no screenshot')  # in the app's own directory
        meant = adb('exec-out', 'run-as', self.id, 'cat', 'files/screenshots/shot.png', binary=True)
        data = adb('exec-out', 'screencap', binary=True)  # width, height, format (and color space), RGBA
        if len(data) < 1000:  # (a busy emulator's pipe can end early, again and again: by a file then)
            data = adb('exec-out', 'screencap /data/local/tmp/screen; cat /data/local/tmp/screen', binary=True)
        w, h = struct.unpack('<II', data[:8].ljust(8, b'\0'))
        start = len(data) - w * h * 4
        if start not in (12, 16):  # (the connection was lost on the way)
            return f'the picture of the screen, {w}x{h}, came in {len(data)} bytes'

        def px(x, y):
            at = start + (y * w + x) * 4
            return data[at], data[at + 1], data[at + 2]
        window = self.window()
        return phone_screen.shows(meant, px, window['scale'], window['place'])

    def running(self):
        return bool(adb('shell', 'pidof', self.id, check=False))

    def stop(self):
        adb('forward', '--remove', f'localfilesystem:{self.sock}', check=False)
        adb('shell', 'am', 'force-stop', self.id, check=False)


def counter(app):
    app.tap('#inc')
    app.tap('#inc')
    app.shows('#count "2"')
    app.on_screen()
    before = app.frames()
    time.sleep(2)
    assert app.frames() == before, f'{app.frames() - before} frames drawn while nothing happens'
    app.key('KEYCODE_BACK')
    app.wait(lambda: not app.running(), 'the back button did not end the app')
    app.start('--gpu', 'off')
    app.shows('#count "0"')
    app.on_screen()
    assert not app.window()['gpu'], 'the GPU drew it, not the CPU'


def todo(app):
    app.settled()
    app.tap('#entry')
    typing = app.settled()[1]
    adb('shell', 'input', 'text', 'Buy%smilk')
    app.key('KEYCODE_ENTER')
    app.shows('"Buy milk"')
    app.key('KEYCODE_BACK')
    app.wait(lambda: app.window()['size'][1] > typing * 1.25, 'the keyboard takes no room, or does not give it back')
    app.settled()  # (it still slides away, and takes the taps)
    app.on_screen()
    # A tap on the field, which kept the focus, brings the keyboard back.
    app.tap('#entry')
    app.wait(lambda: app.window()['size'][1] == typing, 'the keyboard does not come back')
    adb('shell', 'input', 'text', 'Eggs')
    app.shows('#entry "Eggs"')
    app.key('KEYCODE_BACK')
    app.settled()
    # What is open over the app closes first.
    app.tap('#filter')
    app.shows('"Active"')
    app.key('KEYCODE_BACK')
    app.wait(lambda: '"Active"' not in app.ctl('tree')['tree'], 'the back button did not close the menu')
    # Away and back, and on its side: everything is still there.
    app.key('KEYCODE_HOME')
    time.sleep(2)
    app.start()
    app.shows('"Buy milk"')
    before = app.frames()
    adb('shell', 'settings', 'put', 'system', 'accelerometer_rotation', '0')
    adb('shell', 'settings', 'put', 'system', 'user_rotation', '1')
    try:
        app.wait(lambda: (lambda s: s[0] > s[1])(app.window()['size']), 'it does not turn')
        app.wait(lambda: app.frames() > before, 'nothing was drawn after coming back')
        app.shows('"Buy milk"')
    finally:
        adb('shell', 'settings', 'put', 'system', 'user_rotation', '0')


def widgets(app):
    app.tap('#name')
    adb('shell', 'input', 'text', 'Ada%sLovelace')
    app.shows('"Ada Lovelace"')
    app.hold('#name', 0.3)
    app.wait(lambda: app.open('#window-edit'), 'holding text offers nothing')
    app.tap('#window-edit/menu-item[0]')  # Cut
    app.shows('#name "Ada "')
    app.hold('#root')
    app.wait(lambda: app.open('#actions'), 'no context menu')
    app.key('KEYCODE_BACK')
    app.wait(lambda: not app.open('#actions'), 'the back button did not close the menu')


def music(app):
    app.shows('Gler Music')
    app.on_screen()
    # The small player opens over the screen; Back closes it, then goes back a page,
    # and ends the app from its first one.
    app.tap('#quick-1')
    app.shows('#view-title "Late Night Drive"')
    app.tap('#np')
    app.wait(lambda: app.ctl('expect "#app.expanded"').get('ok'), 'the player does not open')
    app.key('KEYCODE_BACK')
    app.wait(lambda: app.ctl('expect "#app:not(.expanded)"').get('ok'), 'the back button did not close the player')
    app.key('KEYCODE_BACK')
    app.wait(lambda: app.ctl('expect "#nav-home.active"').get('ok'), 'the back button did not go back')
    app.key('KEYCODE_BACK')
    app.wait(lambda: not app.running(), 'the back button did not end the app')


def cube(app):
    if not app.window()['gpu']:  # (--no-gpu)
        print('cube     has no GPU to turn on')
        return
    # (An emulator's software GPU takes a second or more for each frame.)
    before = app.frames()
    app.wait(lambda: app.frames() > before + 1, 'the cube does not turn', 60)


def settle():
    """After its start a system goes on with much of its own: until that is over, for
    at most two minutes."""
    until = time.monotonic() + 120
    while time.monotonic() < until:
        time.sleep(5)
        load = adb('shell', 'cat', '/proc/loadavg', check=False).split()
        if load and float(load[0]) < 2:
            return


def emulator_said(proc, work):
    with open(os.path.join(work, 'emulator.log'), errors='replace') as f:
        said = f.read()[-2500:]
    free = shutil.disk_usage(work).free >> 20
    return f'the emulator: exit {proc.poll()}, {free} MiB free on its disk\n{said}'


def emulator(sdk, work):
    env = {**os.environ, 'ANDROID_HOME': sdk, 'ANDROID_SDK_ROOT': sdk, 'ANDROID_AVD_HOME': work, 'ANDROID_EMULATOR_HOME': work, 'QT_QPA_PLATFORM': 'offscreen'}
    for name in ('DISPLAY', 'WAYLAND_DISPLAY'):
        env.pop(name, None)
    tools = os.path.join(sdk, 'cmdline-tools', sorted(os.listdir(os.path.join(sdk, 'cmdline-tools')))[-1], 'bin')
    image = os.path.join(sdk, 'system-images')
    level = sorted(os.listdir(image))[-1]
    kind = os.listdir(os.path.join(image, level))[0]
    subprocess.run([os.path.join(tools, 'avdmanager'), 'create', 'avd', '-n', 'gler', '-k', f'system-images;{level};{kind};x86_64', '-d', 'pixel_7', '--force'], input=b'no\n', env=env, check=True, stdout=subprocess.DEVNULL)
    proc = subprocess.Popen([os.path.join(sdk, 'emulator', 'emulator'), '-avd', 'gler', '-no-window', '-no-audio', '-no-boot-anim', '-no-snapshot', '-no-metrics', '-memory', '2048', '-gpu', 'swiftshader_indirect'], env=env, stdout=open(os.path.join(work, 'emulator.log'), 'w'), stderr=subprocess.STDOUT)
    until = time.monotonic() + 300
    while time.monotonic() < until and proc.poll() is None:
        if adb('shell', 'getprop', 'sys.boot_completed', check=False) == '1':
            settle()
            # (Its keyboard is taken for one that needs none on the screen.)
            adb('shell', 'settings', 'put', 'secure', 'show_ime_with_hard_keyboard', '1')
            return proc
        time.sleep(2)
    raise SystemExit(f'android_smoke: the emulator did not start\n{emulator_said(proc, work)}')


def main():
    # --no-gpu: for a device without Vulkan (the emulator's for Android 10).
    names = [a for a in sys.argv[1:] if a != '--no-gpu'] or ['counter', 'todo', 'widgets', 'music', 'cube']
    failed = 0
    with tempfile.TemporaryDirectory() as work:
        proc = None
        if not connected():
            sdk = os.environ.get('GLER_AVD_SDK')
            if not sdk:
                raise SystemExit('android_smoke: no device (adb devices), and no emulator to start (nix develop .#android-ci)')
            proc = emulator(sdk, work)
        try:
            for name in names:
                app = None
                try:
                    app = App(name, work)
                    assert app.window()['gpu'] or '--no-gpu' in sys.argv, 'the GPU did not start: drawn by the CPU'
                    globals()[name](app)
                    crashes = adb('logcat', '-d', '-s', 'DEBUG', 'AndroidRuntime:E')
                    assert 'signal' not in crashes and 'FATAL' not in crashes, f'it crashed:\n{crashes}'
                    print(f'{name:<8} ok', flush=True)
                except (AssertionError, RuntimeError, KeyError) as e:
                    failed += 1
                    print(f'{name:<8} FAILED: {type(e).__name__} {e}', flush=True)
                    if proc and not reconnected():
                        raise SystemExit(emulator_said(proc, work))
                    os.makedirs('screenshots/android', exist_ok=True)
                    with open(f'screenshots/android/{name}-failed.png', 'wb') as f:
                        f.write(adb('exec-out', 'screencap', '-p', binary=True, check=False))
                    print(adb('shell', 'dumpsys window | grep -E "mCurrentFocus|mFocusedApp"', check=False), flush=True)
                    print(adb('logcat', '-d', '-s', 'gler', 'DEBUG', check=False)[-3000:], flush=True)
                finally:
                    if app:
                        app.stop()
        finally:
            if proc:
                adb('emu', 'kill', check=False)
                proc.wait(timeout=60)
    if failed:
        raise SystemExit(f'android_smoke: {failed} of {len(names)} examples failed')


if __name__ == '__main__':
    main()

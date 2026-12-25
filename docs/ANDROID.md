# Android

A Skald app runs on Android 10 or later, on phones, tablets and the emulator,
from the same code as on a desktop. `tools/android.sh` makes its package:

```sh
nix develop .#android                       # Google's SDK and NDK (you accept their license by using it), a JDK
tools/android.sh ~/my-app --name "My app" --id com.example.app --icon icon.png
tools/android.sh ~/my-app --debug --install # a build to try, on the phone that is plugged in
make android                                # the examples: build/android/*.apk
make android-smoke                          # and tries them, on a device or (nix develop .#android-ci) an emulator
```

`tools/android.sh --help` lists its options: the version, the ABIs, a keystore of
your own (without one a package is signed with a debug key, which Google Play
does not take) and a manifest of your own.

To try an app on a phone, turn on its developer options (Settings, About phone,
tap "Build number" seven times), then "USB debugging" in them, plug it in and say
yes to the question it asks. `adb devices` lists it.

## What is different there

- The app has one window, as large as the screen: `open_window` works as without
  a window of its own on a desktop's compositor, and is best not used. No title
  bar. The UI fills what the status bar, the camera and the on-screen keyboard
  leave; around it shows the root's background, and the system's icons are dark or
  light by it. `@media (max-width: ...)` and `(orientation: ...)` tell a phone's
  layout.
- One finger scrolls and taps, two pinch (`set_zoomable`). A finger held still
  selects a word, more while it moves on, and offers Cut, Copy, Paste and Select
  all when it lifts; anywhere else it is the right button (`Context_Menu`).
- The back button or gesture closes what is open over the app (a menu, a
  dialog), as Escape does. With nothing open it asks to close the app: a
  `Close_Request`, which an app with pages refuses to go back one (`refuse_close`).
- In the background the app sleeps: no frames, no timers, and its GPU memory is
  given back. It may be ended there without a word, so save when things change.
- What the app prints is in the phone's log: `adb logcat -s skald`.
- Files: `os.get_env("HOME")` means nothing there. SDL's `GetPrefPath` is the app's
  own directory, and `open_file` shows the system's dialog.
- Not there yet: a screen reader (TalkBack) hears nothing of the app, and nothing
  can be dragged out of it.

## Driving it

A `--debug` build answers the same commands as an app on a desktop
([DRIVING.md](DRIVING.md)), through adb. Any Skald app's `ctl` sends them:

```sh
adb forward localfilesystem:/tmp/app.sock localabstract:skald-com.example.app
./build/counter ctl --control /tmp/app.sock tree
./build/counter ctl --control /tmp/app.sock click '#inc'
```

Only the computer that debugs the phone gets in; a release build has no socket.

## Without Nix

Install a JDK (17), `zip`, and Android Studio's SDK with a platform, build-tools
and the NDK, and set:

- `ANDROID_HOME`: the SDK.
- `SKALD_ANDROID_SDL`: a directory with `SDL3-3.4.20.aar` unpacked, from
  <https://github.com/libsdl-org/SDL/releases> (`SDL3-devel-3.4.20-android.zip`).
- `SKALD_ANDROID_WGPU`: a directory with `wgpu-android-aarch64-release/` (and
  `wgpu-android-x86_64-release/` for the emulator) unpacked, from
  <https://github.com/gfx-rs/wgpu-native/releases/tag/v29.0.1.1>.
- `ODIN_ROOT`: Odin's, with the patches of `nix/` in its vendored C libraries
  (AGENTS.md, "Building without Nix").

## How it works

The app is a library, `libmain.so`, that SDL's activity loads; Skald's activity
(`android/SkaldActivity.java`) is a small subclass that tells what SDL does not:
which edges the system keeps, and which icons it shows. Everything else is the
same code (`skald/android.odin` has the rest): SDL's window and input,
wgpu-native on Vulkan, the system's fonts.

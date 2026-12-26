# Android

A Gler app runs on Android 10 or later, on phones, tablets and the emulator,
from the same code as on a desktop. `tools/android.sh` makes its package:

```sh
nix develop .#android                       # Google's SDK and NDK (you accept their license by using it), a JDK
tools/android.sh ~/my-app --name "My app" --id com.example.app --icon icon.png
tools/android.sh ~/my-app --debug --install # a build to try, on the phone that is plugged in
tools/android.sh app -- -collection:kit=../kit   # after --, flags for odin build
make android                                # the examples: build/android/*.apk
make android-smoke                          # and tries them, on a device or (nix develop .#android-ci) an emulator
```

`tools/android.sh --help` lists its options: the version, the ABIs, a keystore of
your own (without one a package is signed with a debug key, which Google Play
does not take), what the app asks Android for (`--permission INTERNET`: an app
without it reaches no network) and a manifest of your own.

To try an app on a phone, turn on its developer options (Settings, About phone,
tap "Build number" seven times), then "USB debugging" in them, plug it in and say
yes to the question it asks. `adb devices` lists it.

## What is different there

- The app has one window, as large as the screen: `open_window` works as without
  a window of its own on a desktop's compositor, and is best not used. No title
  bar. The UI fills what the status bar, the camera and the on-screen keyboard
  leave; around it shows the root's background, and the system's icons are dark or
  light by it. `@media (max-width: ...)` and `(orientation: ...)` tell a phone's
  layout, `(hover: none)` and `(pointer: coarse)` a finger's.
- A field's keyboard is made for what it takes: `input(purpose = .Email)`,
  `.Number`, `.Phone` and so on (it checks nothing).
- One finger scrolls and taps, two pinch (`set_zoomable`). A finger held still
  selects a word, more while it moves on, and offers Cut, Copy, Paste and Select
  all when it lifts; anywhere else it is the right button (`Context_Menu`).
- The back button or gesture closes what is open over the app (a menu, a
  dialog), as Escape does. With nothing open it asks to close the app: a
  `Close_Request`, which an app with pages refuses to go back one (`refuse_close`).
- In the background the app sleeps: no frames, no timers, and its GPU memory is
  given back. It may be ended there without a word, so save when things change.
- What the app prints is in the phone's log: `adb logcat -s gler`.
- Files: `HOME` and the working directory are the app's own directory, `TMPDIR` its
  cache. What the user picks (`pick_files`, `pick_save_file`) has an address
  (`content://...`) instead of a path: `read_file` and `write_file` take it. The
  system has no dialog for a folder. (`os.make_directory_all` fails there: it looks
  into every parent from `/` down, which an app may not. Make the last ones with
  `os.make_directory`.)
- Not there yet: a screen reader (TalkBack) hears nothing of the app, and nothing
  can be dragged out of it.

## Driving it

A `--debug` build answers the same commands as an app on a desktop
([DRIVING.md](DRIVING.md)), through adb. Any Gler app's `ctl` sends them:

```sh
adb forward localfilesystem:/tmp/app.sock localabstract:gler-com.example.app
./build/counter ctl --control /tmp/app.sock tree
./build/counter ctl --control /tmp/app.sock click '#inc'
```

Only the computer that debugs the phone gets in; a release build has no socket.

## Without Nix

The dev shell for Android is for Linux on x86_64, and only there have packages been
built. On a Mac the way below should do, but nobody has tried it.

The dev shell builds wgpu-native and SDL for phones itself, with only what Gler
uses (`flake.nix`): an example is a 6 MB package for one kind of processor. With
their published libraries, as here, it is about 13 MB and works the same.

Install a JDK (17), `zip`, and Android Studio's SDK with a platform, build-tools
and the NDK, and set:

- `ANDROID_HOME`: the SDK.
- `GLER_ANDROID_SDL`: a directory with `SDL3-3.4.20.aar` unpacked, from
  <https://github.com/libsdl-org/SDL/releases> (`SDL3-devel-3.4.20-android.zip`).
- `GLER_ANDROID_WGPU`: a directory with `wgpu-android-aarch64-release/` (and
  `wgpu-android-x86_64-release/` for the emulator) unpacked, from
  <https://github.com/gfx-rs/wgpu-native/releases/tag/v29.0.1.1>.
- `ODIN_ROOT`: Odin's, with the patches of `nix/` in its vendored C libraries
  (AGENTS.md, "Building without Nix").

## How it works

The app is a library, `libmain.so`, that SDL's activity loads; Gler's activity
(`android/GlerActivity.java`) is a small subclass that tells what SDL does not:
which edges the system keeps, and which icons it shows. Everything else is the
same code (`gler/android.odin` has the rest): SDL's window and input,
wgpu-native on Vulkan, the system's fonts. What the graphics driver compiled is
kept in the app's cache (`gler-pipelines`) from one start to the next, which
Android's drivers do not do by themselves (a first frame of 285 ms was 28 ms with
it, on a laptop's driver without a cache of its own).

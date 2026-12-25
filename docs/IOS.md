# iPhone and iPad

A Skald app runs on iOS 17.4 or later from the same code as on a desktop. It is
built on a Mac with Xcode, by `tools/ios.sh`:

```sh
tools/setup_odin.sh ~/odin && export ODIN_ROOT=~/odin PATH=~/odin:$PATH   # once
tools/ios.sh ~/my-app --name "My app" --id com.example.app --icon icon.png --debug
xcrun simctl install booted build/ios/my-app.app
xcrun simctl launch booted com.example.app
make ios            # the examples, for the simulator: build/ios/*.app
make ios-smoke      # and tries them there
```

`tools/ios.sh --help` lists its options. For a device, `--device` with a signing
identity (`--sign`) and its provisioning profile (`--profile`), both from an Apple
developer account; `xcrun devicectl device install app` then installs it. This
part has not been tried yet: what is tested, on every change, is the simulator (where
iOS may show no on-screen keyboard; the room it takes is then not tested).

## What is different there

- One window as large as the screen; no title bar. The UI fills what the status
  bar, the camera, the home indicator and the on-screen keyboard leave, around it
  shows the root's background, and the status bar's text is dark or light by it.
- Touch works as on Android ([ANDROID.md](ANDROID.md)): one finger scrolls and taps,
  two pinch, a finger held still selects a word and offers Cut, Copy, Paste and
  Select all, or is the right button. There is no back button: an app with pages
  needs one of its own on the screen.
- In the background the app sleeps and may be ended without a word: save when
  things change. Apple does not let an app end itself; `quit` does, and is best
  not offered.
- A small app is about 15 MB: 10 its own (wgpu, the fonts and the text shaper are
  inside), 4 SDL.
- `HOME` is the app's own container; it keeps its files in `Documents` and
  `Library` there.
- Not there yet: a screen reader (VoiceOver) hears nothing of the app, and nothing
  can be dragged out of it.

## Driving it

In the simulator a `--debug` build answers the same commands as an app on a
desktop ([DRIVING.md](DRIVING.md)); a simulated app is a process of the Mac, so its
socket is a path there (a short one):

```sh
xcrun simctl launch booted com.example.app --control /tmp/app.sock
./build/counter ctl --control /tmp/app.sock tree
```

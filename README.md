# Gler

Gler (Icelandic for glass) is a retained-mode GUI framework for [Odin](https://odin-lang.org). It
draws every pixel itself (no native widgets, no browser engine): a tree of
nodes in Odin, styled by a CSS subset, laid out with flexbox and grid, shaped
with kb_text_shape and rasterized on the GPU (wgpu) or the CPU. The same app
runs in a window on Linux, macOS and Windows, in a browser (WebGPU, or the CPU
without it), and on Android and iOS. Every app binary can also be driven from the command line (`click #inc`, `tree`, `screenshot`),
so an agent or a script can use it without extra tools.

![The music example: a sidebar of playlists, a grid of albums and a player](docs/images/music.webp)

Status: before v1. Linux, macOS, Windows and the web are built and tested in CI;
Android and iOS too, in an emulator and a simulator; of real phones, a Galaxy S24+ (Android 17) has run the examples.
See "Platforms" in [docs/DESIGN.md](docs/DESIGN.md).

Gler is licensed under the [Apache License 2.0](LICENSE). Third-party code
and fonts keep their own licenses, listed in [THIRD_PARTY.md](THIRD_PARTY.md).

## Quick start

With [Nix](https://nixos.org), everything comes with the dev shell (Odin,
wgpu-native, SDL3, the Vulkan loader, make):

```sh
nix develop                # or `direnv allow` once; then every command below
```

Without it, on Linux, macOS (Apple silicon) and Windows (in Git Bash), a script
puts the Odin that Gler builds with into a directory of its own (what it needs
from the system: "Building without Nix" in [AGENTS.md](AGENTS.md)):

```sh
tools/setup_odin.sh ~/odin-gler
export ODIN_ROOT=~/odin-gler PATH=~/odin-gler:$PATH
```

Then:

```sh
make counter               # builds build/counter
./build/counter            # opens its window
```

A window-less run: commands in, replies and PNG screenshots out.

```sh
printf 'tree\nclick #inc\nexplain #inc\nscreenshot /tmp/counter\n' | ./build/counter run
./build/counter --headless &       # or drive an app that is already open
./build/counter ctl click '#inc'
./build/counter ctl quit
```

An app is a tree built once and changed through handles, a stylesheet, and an
event loop (`examples/counter/main.odin` is the whole program):

```odin
ui := gler.create({title = "Counter", size = {360, 220}})
gler.add_stylesheet(ui, "counter.css", STYLE)
gler.mount(ui, gler.col(id = "root", children = {
	gler.text(id = "count", text = "0"),
	gler.button(id = "inc", text = "+", on_click = Msg.Increment),
}))
gler.loop(ui, app, handle_events)
```

## Your own app

An app is an Odin package that imports Gler through a collection. With Gler
in `../Gler`, a file `app/main.odin` that starts with

```odin
package main

import "gler:gler"
```

builds with

```sh
nix develop ../Gler -c ../Gler/tools/build.sh app            # build/app: stylesheets reload when saved
nix develop ../Gler -c ../Gler/tools/build.sh app --release  # build/release/app: optimized, 7 MB
nix develop ../Gler -c ../Gler/tools/build.sh app --web      # build/web/: a folder to serve over HTTP (no `core:os`)
```

(without Nix, `../Gler/tools/build.sh app` alone; phones: [ANDROID.md](docs/ANDROID.md),
[IOS.md](docs/IOS.md)). It takes the same command line as the examples: `build/app` opens the window,
`build/app run FILE` and `build/app ctl` drive it. `odin doc ../Gler/gler`
lists the API (what `Config`, `Event` and `Event_Kind` hold is said in
[gler/ui.odin](gler/ui.odin) and [gler/input.odin](gler/input.odin)); [examples/](examples/) uses most of it. `gler.create` returns the
UI, constructors (`gler.col`, `gler.button`, `gler.input`, ...) describe a tree,
`gler.mount` builds it, `set_*` procedures change it, and `gler.loop` hands over
events: an enum value of yours for a click, `.Change` and `.Submit` for fields.
`:root { color-scheme: light dark }` in its stylesheet gives an app the built-in
light and dark looks. `gler.open_window` opens another window, with a UI of its own. `gler.add_gpu_canvas` gives
a rectangle of the page to your own WGSL shaders ([examples/cube](examples/cube)).

## Size and speed

Measured on a Meteor Lake laptop (integrated GPU, Linux, niri, Mesa) with
`make release` builds of the music example.

| | |
|---|---|
| App binary | 7.0 MB (the music player 7.6 MB): wgpu, the text shaper and the fonts are inside; SDL3 is inside too; it loads the system's Vulkan loader and display libraries |
| Web example | 3.7 MB of wasm, 1.1 MB with brotli |
| Android package | 6 MB for one kind of processor |
| Start | about 60 ms from `main` to the first frame on screen |
| Memory | about 32 MB resident with the window open (`counter`: 26 MB) |
| Idle | no wakeups |
| A frame while the pointer moves over list rows | 0.07 ms |
| A frame of a running animation | 0.07 ms |
| A frame of a page change | 0.17 ms |
| A frame while a list of 2,000 rows scrolls | 0.21 ms |
| A frame while typing in the search field | 0.40 ms |

The frame times are the CPU time of Gler's stages for one changed frame
(update, paint, damage, encode) with about 530 nodes in a 931×1002 window
at 1.8 px per CSS px, as `make bench` reports them; the GPU driver's submit
comes on top. `perf` in a running app shows all of them live
([docs/DRIVING.md](docs/DRIVING.md)).

Two build flags leave out what an app may not need (sizes of `counter`):

| Flag | Leaves out | Native | Web, brotli |
|---|---|---|---|
| `-define:GLER_BOLD_FONTS=false` | the bundled semibold and bold: bold text draws in Inter Regular unless the app adds a face for it | -0.6 MB | -0.14 MB |
| `-define:GLER_TOOLING=false` | everything that drives the app from outside ([docs/DRIVING.md](docs/DRIVING.md), "Building without tooling") | -0.5 MB | |

With both, `counter` is 5.9 MB. The image and font formats beyond PNG and
TrueType/OpenType cost nothing until imported (`gler/formats/`).

## Make targets

| Target | What it does |
|---|---|
| `make check` | Type-check the core (native and `js_wasm32`), the examples, `tests` and `tests/fuzz` with `-vet -strict-style` |
| `make test` | Run `tests/` (leaks fail; hot reload compiled in). `GLER_REQUIRE_GPU=1 make test` fails instead of skipping the GPU parity tests when no adapter is found |
| `make fuzz` | Random stylesheets and command files against a UI holding every widget |
| `make counter`, `todo`, `widgets`, `music`, `cube` | Debug builds of the examples in `build/` |
| `make release` | The examples with `-o:speed`, no stylesheet hot reload, stripped (7.0–7.8 MB each), in `build/release/`. They run on glibc 2.36 (2022) or newer; `make release RELR=0` builds for older ones, 0.5 MB larger |
| `make smoke` | Each example's `smoke.txt` without a window; PNGs and layout JSON in `screenshots/` |
| `make bench` | A report, not a gate: optimized builds of the music example, a large tree (`tools/scale`, about 10,000 nodes) and a long document (`tools/doc`) run their bench files without a window, and each prints a table of scenarios with the average µs of each update and frame stage, and the counters (`perf`, docs/DRIVING.md). Times vary from run to run; the counters do not |
| `make budget` | The gate: release and web sizes, the three benches' counters and peak memory against `tools/budgets.json`; `make budget-update` rewrites the budgets from a measurement |
| `make web` | The examples for the browser in `build/web/` (needs clang, lld and binaryen; serve with `python3 -m http.server -d build/web`) |
| `make android`, `make ios` | The examples as phone apps in `build/android/` (`nix develop .#android`) and `build/ios/` (a Mac with Xcode); `make android-smoke`, `make ios-smoke` try them in an emulator, a simulator |
| `make clean` | Remove `build/` and `screenshots/` |

## Documentation

- [docs/DESIGN.md](docs/DESIGN.md): architecture, pipeline, platforms and what
  is simplified; the source of truth for design decisions.
- [docs/CSS.md](docs/CSS.md): the supported CSS (selectors, properties, at-rules,
  units) and what is rejected.
- [docs/DRIVING.md](docs/DRIVING.md): command line options, the control socket,
  every command, assistive technology.
- [docs/ANDROID.md](docs/ANDROID.md), [docs/IOS.md](docs/IOS.md): building, signing
  and driving phone apps, and what is different there.
- [AGENTS.md](AGENTS.md): working on Gler: environment, conventions, workflow,
  building without Nix.

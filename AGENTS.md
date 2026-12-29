# Working on Gler

Gler is a retained-mode GUI framework in Odin. Read `docs/DESIGN.md` before
changing architecture; `docs/CSS.md` and `docs/DRIVING.md` are the contracts
for stylesheets and for driving apps (control socket and commands files).

## Environment

Builds run inside the Nix dev shell. With direnv it loads by itself when you
`cd` into the repo (`.envrc` has `use flake`; run `direnv allow` once):

```sh
nix develop            # odin (+ wgpu-native), ols, make, SDL3, Vulkan loader
nix develop -c make check
nix develop .#ci       # CI's shell: also Mesa's software Vulkan (Lavapipe,
                       # GLER_REQUIRE_GPU=1), and
                       # Chromium for make web-smoke
```

The shell sets `ODIN_ROOT` to an Odin tree with the wgpu-native library the
`vendor:wgpu` bindings expect (linked statically), `LD_LIBRARY_PATH`, and
`GLER_RPATH`. The Makefile bakes `GLER_RPATH` into built apps as their
runpath, so `./build/counter` also runs from a plain terminal (it finds the
Vulkan loader and the Wayland and X11 libraries SDL loads in the Nix store). SDL3 is linked statically, built
with only what a window needs (`sdlStatic` in `flake.nix`).

On Linux the flake builds that library from source (nixpkgs' `wgpu-native`,
the same v29.0.1.1), so the first `nix develop` compiles Rust for a minute or
so (on 6 cores). It keeps only what Gler uses: the Vulkan backend, taking
SPIR-V as it is (`GLER_WGPU_SPIRV=1`, exported by the shell: the Makefile
then leaves the shader's text out of apps) and compiling WGSL for the apps that
ask it to (a GPU canvas's shaders; the compiler, 0.9 MB, is only linked into
those: `nix/wgpu-hal-shader-compiler.rs`); it is link-time optimized for size,
aborts on a panic, comes with a standard library built along for size
(without backtraces: 0.25 MB), and creates devices with wgpu's `Manual` memory hint
(GPU memory taken in blocks that start at 256 KiB, double with each block of
a memory type and stop at 64 MiB, rather than starting at 128 MiB; the C API
has no field for the hint, so the flake patches the one line, and the 4 MiB
floor of block sizes in wgpu-hal and gpu-allocator, and keeps empty blocks
of up to 2 MiB, where freeing them made every frame of a large tree allocate
and free its upload's memory: a 1920x34 window holds 2-18 MiB less GPU
memory, a usual one 6 MiB less); a device lost at a submit,
a poll or a surface texture is reported instead of aborting (patched too;
the shell exports `GLER_WGPU_REPORTS_LOSS=1`, which lets the test of that
case run). A shell entered
before the flake changed keeps the old `ODIN_ROOT` (and library) and
variables: after pulling a flake change, enter it again or prefix commands
with `nix develop -c`. It also builds Odin's vendored kb_text_shape again with
`nix/kbts-uid-memo.patch` (it ran its whole shape-config placement on every
shaping call only to find the cached config: a large tree starts about 20%
faster, a keystroke's relayout 10-15%) and `nix/kbts-config-script.patch`
(its config cache matched a config's lookups but not its script, so a face
whose tables are the same for two scripts shaped both with the first one's
shaper: digits after Hebrew came out right to left) and
`nix/kbts-start-direction.patch` (text whose direction is the paragraph's
got no direction break, so a piece of neutrals alone came out left to right
in a right-to-left paragraph) and `nix/kbts-grapheme-zwj.patch` (an emoji
ZWJ sequence broke after its first joined pictograph: "👩‍👩‍👧" was two
graphemes) and `nix/kbts-fast-load.patch` (loading a font converted its
kerning tables one record and its coverage one bit at a time: over half of
a small app's startup instructions, now a quarter of that, to the same
bytes) and `nix/kbts-shape-faster.patch` (shaping remembers what it looked
up about characters, classes and coverages, and merges the glyphs a lookup
visits instead of inserting them in order: a quarter fewer instructions for
a long document, the same glyphs; it also loads a font and sets up its first
shaping in half the instructions) and `nix/kbts-null-anchor.patch` (a mark
on a ligature that has no anchor for it crashed: a Khmer word did); `make web` compiles the same patched header. It builds stb_truetype again too, native and
wasm32, with `nix/stb-truetype-steep-edge.patch` (a steep glyph edge ending
just right of a pixel's edge inside a scanline failed an assertion and
aborted the app). A release app
(`make release`) is about 7.0 MB. On macOS the flake takes Odin's and
wgpu-native's prebuilt libraries, without any of these patches;
`tools/setup_odin.sh` (without Nix; CI of macOS, Windows and an Ubuntu) takes
wgpu-native's too, but builds kb_text_shape and stb_truetype with every
patch of theirs in `nix/`.

On Linux, window apps join the accessibility bus (AT-SPI) by themselves;
`GLER_A11Y=1` puts headless apps and `run` on it too, `GLER_A11Y=0` keeps
every app off (`docs/DRIVING.md`; on Windows it keeps an app off UI
Automation). The test suite unsets `GLER_A11Y` itself
(`tests/machine_test.odin`).

### Platforms

Linux (Wayland, X11), macOS, Windows and the web are built and tested in CI:
`make check test smoke budget web-smoke` on Linux (in the `ci` shell: GPU
tests on Lavapipe), `make release smoke test` on macOS and Windows (without
Nix: `tools/setup_odin.sh` prepares Odin; on Windows Git's shell runs the
Makefile; its accessibility test needs a desktop session, which CI's runner
has). `make check` type-checks the core for `windows_amd64`, and the
core, the examples and `tests` for `darwin_arm64`. On macOS,
`tests/a11y_macos_test.odin` reads and drives an app with a window through
the AXUIElement API, as VoiceOver does; the terminal it runs in needs the
Accessibility permission (System Settings, Privacy & Security), else it is
skipped with a warning (and fails in CI, whose runners have it).
Android has its own guide, `docs/ANDROID.md`: `make android` builds the
examples, `make android-smoke` tries them on a device or an emulator (CI does),
and `make check` type-checks the core for it. iPhones have `docs/IOS.md`: `make
ios` and `make ios-smoke` (Apple's simulator) need a Mac, and CI runs them.
`docs/DESIGN.md` ("Platforms") has the
table; keep it true when a platform gains or loses something.

### Building without Nix

`tools/setup_odin.sh DIR` (Linux on x86_64 and arm64, macOS on arm64, Windows on
x86_64 in Git Bash; CI runs it on all three) puts into DIR the Odin release the
flake pins, wgpu-native's release where `vendor:wgpu` looks for it, and
kb_text_shape and stb_truetype built with the patches in `nix/`: with Odin's own
kb_text_shape ordinary Khmer text crashes, with its own stb_truetype a damaged font
can. On Linux it also builds the other vendored C libraries and SDL3, static, into
`DIR/lib`, which the Makefile links by itself (and `tools/build.sh`, for
your own app). Then:

```sh
export ODIN_ROOT=DIR PATH=DIR:$PATH
```

What the system must have:

- Linux: a C compiler, clang (Odin links with it), cmake, curl, unzip, patch,
  make, and the display's headers. On Debian or Ubuntu: `apt install build-essential
  clang cmake curl unzip patch libwayland-dev libxkbcommon-dev libdecor-0-dev
  libdbus-1-dev libegl-dev libx11-dev libxext-dev libxcursor-dev libxi-dev
  libxfixes-dev libxrandr-dev libxss-dev libxtst-dev`; to run, a Vulkan driver
  (`mesa-vulkan-drivers`), else apps draw on the CPU.
- macOS: Xcode's command line tools and `brew install sdl3`.
- Windows: Visual Studio's build tools and LLVM (`clang`, `llvm-lib`).
- For `make web`: clang with the `wasm32` target, lld (`wasm-ld`), binaryen
  (`wasm-opt`), and `python3` to serve `build/web/`.

wgpu-native's release has every backend and shader language, no cross-crate
optimization and 128 MiB memory blocks: apps come out about 4.5 MB larger than the
flake's on Linux.

Then `make check test` as usual, `make release` for optimized apps without
stylesheet hot reload (`build/release/`).

## Commands

| Command | What it does |
|---|---|
|`make check`|Reject `core:slice` sorts in `gler/` (each element type instantiates its own ~40 KB sort; use `sort_by`/`sort_by_ctx` from `gler/sort.odin`), then type-check every package with `-vet -strict-style -vet-nil-deref -vet-uninitialized` (the core also with `-vet-atomic-access`) (the core, the examples, `tests`, `tests/fuzz`, `tools/scale`, `tools/doc`), the opt-in format packages (`gler/formats/*`) natively and for `js_wasm32` and `windows_amd64`, the core also for `windows_amd64`, the core, the examples and `tests` also for `darwin_arm64` (`make check-darwin` alone: against a copy of Odin's root made of links, with an empty stand-in for wgpu-native's macOS library when the root has none, since a check links nothing), the core and every example also for `js_wasm32`, and `examples/counter` (the core also for `js_wasm32`) with `-define:GLER_TOOLING=false` (no way to drive the app: `docs/DRIVING.md`, "Building without tooling") |
| `make test` | Run `tests/`; a leak or bad free fails the test, and hot reload is compiled in so its test runs. The GPU parity tests log a warning and skip without an adapter; `GLER_REQUIRE_GPU=1 make test` fails instead (set it wherever a GPU should exist) |
| `make fuzz` | Random stylesheets and commands files against a UI holding every widget, and mutated font, image and SVG files (the SVG fixtures of `tests/data/svg`), 22 workers for `FUZZ_SECONDS` (30) each, `FUZZ_SEED` to vary; the font workers mutate Inter, or the fonts `FUZZ_FONTS` lists (`FUZZ_FONTS=a.otf:b.ttc:c.ttf`: CFF, CFF2, gvar and CBDT fonts reach parsers Inter does not); the `ci` shell sets it to Inter, a CFF font (Source Code Pro), CFF2 and gvar variable fonts (Source Sans 3 VF, OpenType and TrueType) and a CBDT emoji font (Noto Color Emoji), all from nixpkgs; each worker logs its slowest input's time and keeps the input as `slowest…`; a crash leaves its input in `build/fuzz/` (`FUZZ_DIR` to change it; it outlives the dev shell, whose `TMPDIR` goes with it), replay it with `make fuzz-repro FUZZ_REPRO=FILE`; `make fuzz-asan` runs them under AddressSanitizer |
| `make counter`, `make todo`, `make widgets`, `make music`, `make cube` | Build `build/counter`, `build/todo`, `build/widgets`, `build/music`, `build/cube` (`cube`: 3D the app draws with wgpu; run without options: they open their window; `music` also plays its synthesized tracks through miniaudio, and in a browser through Web Audio) |
| `make release` | The five examples with `-o:speed` (`OPT=size`: 0.7 MB smaller, 5 to 10% more CPU time), no `-debug` and no stylesheet hot reload, linked with unused sections and unwinding tables (`tools/release.ld`) dropped, relocations packed (glibc 2.36 or newer to run; `RELR=0` for older) and symbols and debug info stripped, in `build/release/`|
| `make shaders` | Compile `gler/shaders/ui.wgsl` to the SPIR-V that Linux apps carry (`gler/shaders/ui.spv`, `gler/ui_spirv.odin`) and to the text without comments that the others do (`ui.min.wgsl`), with `tools/shader` and SPIR-V's own tools from Nix |
| `make smoke` | Run each example's `smoke.txt` without a window; PNG + layout JSON in `screenshots/<example>/` |
| `make bench` | A report, not a gate: builds the music example, a large tree (`tools/scale`, about 10,000 nodes) and a long document (`tools/doc`, 1,500 blocks) like `release` into `build/bench/`, runs their bench files without a window (each changed frame drawn on the CPU side as a 1.8x window would, `perf frames on`) and prints a table each through `tools/bench.py`: per scenario the updates, cascades, frames drawn, partial frames, px drawn per frame and the average µs per call of each stage, then the peak memory and startup times (for `tools/bench.py` directly: `--runs N` takes each time's minimum over N runs and prints their spread, `--json OUT` writes the result, `--compare BASE` puts the change from another app, run alternately, or from a `--json` file beside every time and fails when a counter grew). Times vary from run to run, counters do not; fails when a command fails |
| `make budget` | The gate: runs `tools/budget_test.py`, builds `release`, `web` and the bench apps side by side (`-j`), then `tools/budget.py` checks them against `tools/budgets.json`: release and wasm sizes (raw, gzip, brotli), each bench scenario's counters and gauges (exact; px per frame, partial and skipped frames are reported, not gated), each bench's peak memory and scale; a scenario or counter measured without a budget, or budgeted and no longer measured, fails too. Fails past a budget, reports room to tighten; `python3 tools/budget.py --times` adds stage and startup times (machine-dependent) |
| `make budget-update` | Writes what was measured, with headroom, into `tools/budgets.json` and prints what grew or shrank (for the commit message); on a machine without a section of its own it starts one from another machine's files and bench apps; review the diff before committing it |
| `make web` | Build the examples for the browser into `build/web/` (serve with `python3 -m http.server -d build/web`, open `index.html`, `index.html?app=todo`, `?app=widgets`, `?app=cube` or `?app=music`; other `app` values are refused; draws with WebGPU, else, or with `&gpu=off`, on the CPU) |
| `tools/build.sh DIR [--release\|--web]` | Builds an app that is not in this repository with the flags the Makefile has for the examples (`make flags-debug`, ...); README, "Your own app" |
| `make web-smoke` | Builds `web`, loads each example in headless Chromium (driven over the DevTools protocol, in real time) with SwiftShader's WebGPU, again on the CPU (`?gpu=off`) and once more on WebGPU with its device taken away until it gives WebGPU up (`window.gler.gpu(true)`: after each loss but the last it must draw again on a new device, after the last on the CPU; Dawn runs on SwiftShader's Vulkan, where devices do not get lost by themselves as through ANGLE), drives it with `window.gler.run`, a real mouse click and a finger's tap, and checks that it drew (with WebGPU in the GPU variants, never with `?gpu=off`: `window.gler.gpu().frames`), that it runs no frames while idle and, on the CPU, that the canvas is the `screenshot`; last, todo in a page with a native input beside the canvas: a relayout must not take that input's focus, a press back on Gler's field must give typing back to it, F5 and Alt+arrows must stay the browser's, the open dropdown must be a list box its combo box points at, and `quit` must end the app at once and leave the page without errors; last, widgets' name field and its Save dialog's field with real keys, inserted text and IME compositions: typing must reach the focused field as the dialog opens over the focused name field (during a composition too), when its field is pressed or tabbed to, and after it closes; then the page API: two apps in one page (counter and todo, each in its canvas) must keep their mirrors, ids and input apart and survive each other's `destroy`; `runGler`'s controller started, destroyed and started again (WebGPU, CPU, WebGPU) must leave no listener, node, style sheet, animation frame or error behind and destroy the WebGPU device, the widgets field's copy and cut events must carry its selection, and the music example, after a real press, must run an audio context that renders its track (suspended by a pause, running again by a play; no sound hardware needed) (`tools/web_smoke.py`; Chromium is in the `ci` shell) |

`make` builds an app again when Gler, the app's own directory or the flags
changed (`make -B` always); Android's and iOS's packages every time.

Every Gler app can be driven from the command line, no extra tool:

```sh
make counter
printf 'tree\nclick #inc\nexplain #inc\nscreenshot /tmp/counter\n' | ./build/counter run   # batch, replies on stdout
./build/counter run examples/counter/smoke.txt    # commands file, deterministic
```

For a session over several steps, start `./build/counter --headless &` (no
window) and send commands with `./build/counter ctl COMMAND` until `ctl quit`
(`ctl help` lists them). The same works on an app that is already running,
one the user started too: every window app listens on its own socket by
default and `ctl` finds it (`ctl list` when several run, then `--pid N`).
Keyboard and text: `focus SEL`, `type TEXT`, `key KEY...` (`key tab`,
`key primary+a backspace`), `fill SEL TEXT`, `choose SEL TEXT` (dropdowns,
radio groups, tabs), `slide SEL VALUE` (sliders); `examples/todo/smoke.txt`
and `examples/widgets/smoke.txt` use most of them.

To see where an app's time goes, `ctl perf` (or `perf` in a commands file)
replies the time per update and frame stage and the frame counters since
the last `perf reset` (`docs/DRIVING.md`, Profiling); `make bench` tables
the music example's scenarios.

## Layout

- `gler/` public API and core stages; `platform.odin` the platform contract
  (`docs/DESIGN.md`, "Platform contract"), implemented by `window.odin` +
  `gpu_native.odin` (desktop, SDL3) and `web.odin` (browser); `gpu.odin` +
  `gpu_wgpu.odin` + `shaders/ui.wgsl` (GPU renderer); `gler/css/` parser;
  `gler/raster/` CPU rasterizer. Files, process and args go through `sys_*`
  procs (`sys_desktop.odin`, `sys_web.odin`), never `core:os`, so the core
  builds for `js_wasm32`.
- The larger stages span files by role:
  - styles: `prop.odin` (the `Prop` and `Shorthand` tables), `style.odin`
    (declaration values), `parse_style.odin` (parsing declarations),
    `compute_style.odin` (computing; initial styles); named colors and
    `parse_color` in `color.odin`;
  - layout: `layout.odin` (marks, passes, measuring), `layout_box.odin`
    (`Lay_Box` and the accessors that read a style in a box's axes),
    `arrange.odin` (placing children: flex, alignment), `baseline.odin`
    (baseline alignment: boxes' first baselines), `ink.odin` (how far
    nodes paint); grid in `grid_parse.odin` (its values, their storage and
    parsing), `grid_place.odin` (placing items) and `grid.odin` (sizing
    tracks, measuring, arranging);
  - painting: `draw.odin` (the draw list's commands; drawing it on the CPU:
    `render`, `screenshot`), `paint.odin` (the tree walk: boxes, clips,
    layers), `paint_text.odin` (text, fields, selection),
    `glyph_raster.odin` (glyph masks: slant, blur, color glyphs, huge
    glyphs' tiles), `leave.odin` (pictures of what closed or went,
    `leave-animation`), `animate_changes.odin` (changes that slide);
  - the AT-SPI backend: `a11y_atspi.odin` (connecting, listeners,
    publishing), `a11y_atspi_iface.odin` (requests, replies),
    `a11y_atspi_events.odin` (signals), `a11y_atspi_defs.odin` (names,
    roles, states, introspection data);
  - the UI Automation backend (Windows): `a11y_uia.odin` (the window's
    message, COM objects, publishing, events), `a11y_uia_iface.odin`
    (elements and patterns), `a11y_uia_text.odin` (text ranges),
    `a11y_uia_defs.odin` (ids, roles, the DLL's procedures); the backends
    share `a11y_text.odin`;
  - the macOS accessibility backend: `a11y_ns.odin` (the hooks in SDL's view,
    elements, publishing), `a11y_ns_element.odin` (what an element answers
    and does), `a11y_ns_events.odin` (notifications), `a11y_ns_defs.odin`
    (roles and names);
  - commands: `commands.odin` (`execute`), `command_args.odin` (words,
    numbers, selectors, paths), `command_reply.odin` (pending replies,
    JSON), `expect.odin` (`expect`, `wait`), `target.odin` (`:text()` and
    the other filters, suggestions), `app_command.odin` (`add_command`); the control socket in `control_socket.odin` (listening, clients),
    `control_path.odin` (discovery, stale sockets) and `control_dial.odin`
    (`ctl`'s connection), on `socket_posix.odin` and `socket_windows.odin`
    (sockets, polling, the socket's file, directory, lock and peer checks).
- `web/` the page, `gler.js` (loader, `window.gler` controller: `run`,
  `destroy`; IME textarea, accessibility mirror DOM, copy/cut/paste events,
  Web Audio output) and the kb_text_shape wasm build.
- `examples/` apps (each with a commands file). `tests/` black-box tests.
- `tools/bench.py` turns the `perf` replies of a benchmark commands file
  into the `make bench` table; `tools/budget.py` checks sizes and bench
  results against `tools/budgets.json` (`make budget`); `tools/scale` (a large
  tree) and `tools/doc` (a long document) are bench apps; `tools/web_smoke.py` drives the web build in
  headless Chromium (`make web-smoke`); `tools/svg_refs.sh` makes the
  Chromium drawings `tests/svg_test.odin` compares SVG images with, and
  `tools/layout_refs.py` writes Chromium's boxes into the layout cases of
  `tests/data/layout/cases.txt` (both in the `ci` shell).
- `assets/fonts/` bundled fonts, `assets/hyphen/` hyphenation patterns
  (embedded with `#load`: US English in the core, German, French, Spanish
  and Turkish by `gler/hyphen`, only into apps that add them),
  `assets/words/` ICU's word lists of Thai, Lao, Khmer and Myanmar
  (`gler/words`, the same).

## Conventions

- Odin style: tabs, `snake_case` procedures and variables, `Ada_Case` types,
  `SCREAMING_CASE` constants. Code must pass the `-vet` flags `make check` passes.
- Nodes are `Node` handles into `UI.nodes` (`#soa`). Never store pointers into
  the store; it reallocates.
- What is public is a promise from v1 on (`docs/DESIGN.md`, "What may change").
  Make a procedure `@(private)`; one that only tests or a host need ends its
  comment with the line `// Internal: may change in any release.`.
- Every tree or state change goes through the procedures in `gler/node.odin`,
  `gler/input.odin`, `gler/focus.odin` or `gler/edit.odin` so dirty bits,
  events and command replies stay correct.
- Remove a subtree with `drop_subtree`, never `detach` + `remove_subtree`: it
  blurs focus inside the subtree first, while the tree is whole.
- Call `stacking_sync` wherever a node's style is stored (a new node's,
  `finish_style`, generated content): stacking context, layer and
  not-displayed flags are kept beside the style and read by every paint and
  hit test. Tests and `-debug` builds (`CHECKED`) assert that they match the
  style, and the other piecewise-kept state (ink) against computing it whole.
- Per-frame scratch memory uses `context.temp_allocator`; long-lived data
  uses `ui.allocator`.
- Only the main thread touches the UI; other threads report with `gler.post`
  (`gler/post.odin`).
- New CSS properties: a longhand is a `Prop` value with its row in
  `PROP_INFO` (`gler/prop.odin`): name, effect (what a change makes Gler
  redo: `.Layout`, `.Ink` or `.Paint`), flags (`.Inherited`, `.Animated`,
  `.Reaching`) and parser (keywords, a length, a color... or `.Custom`, then
  a case in `parse_longhand`, `parse_style.odin`); a shorthand is a
  `Shorthand` value with its longhands in `SHORTHAND_INFO` and a case in
  `parse_shorthand`. Every list
  the stages read (inherited, animatable, the tick's reach) is made from the
  table. The compiler then names what else the property needs: its
  computing (`apply_value`) and copying (`copy_prop`), both in
  `compute_style.odin`, and two sample values
  (`PROP_SAMPLES`, `tests/style_test.odin`). Then compare its field in
  `same_layout` or `same_ink` (cascade.odin) as its effect says, and give
  an `.Animated` one its `anim_get`/`anim_set` cases (transition.odin):
  `style_prop_table` checks both. List it in `docs/CSS.md` and test what it
  does in `tests/style_test.odin`.
- New commands: implement in `execute` (`gler/commands.odin`), add them to
  `COMMANDS_HELP`, `COMMAND_NAMES` and `docs/DRIVING.md`, add a test in
  `tests/commands_test.odin`.
- Errors users or agents can cause (bad CSS, unknown selectors, bad commands)
  are reported as data, never panics. Programmer errors (stale handles) assert.
- Rendering changes go into both renderers (`gler/raster` and
  `shaders/ui.wgsl`; run `make shaders` after changing it: builds fail until then); `render_gpu_matches_cpu` in `tests/render_test.odin`
  keeps them pixel-equal, and new parity scenes go through its
  `gpu_matches_cpu` helper. Tests create UIs with `no_window = true`, and with
  `no_system_fonts = true` (`new_ui` in `tests/style_test.odin`) wherever text
  could contain characters Inter lacks, so measured widths do not depend on
  the machine's fonts. A test that cannot run on this machine (no GPU adapter,
  hot reload compiled out) says so with `log.warn` instead of returning silently (a missing GPU also
  fails when `GLER_REQUIRE_GPU=1`); fixtures go to the temp directory, not
  the source tree.
- To look at a real window on niri:
  `niri msg action screenshot-window --id ID --path ABS.png` (ids from
  `niri msg --json windows`; it also replaces the clipboard).
- In a browser, drive a web build with `window.gler.run("click #inc")`
  (same JSON replies as `ctl`); `window.gler.frames` counts the frames the
  page ran (it draws on demand: none while idle). Headless Chromium on NixOS needs
  `env -u LD_LIBRARY_PATH chromium --headless=new --enable-unsafe-webgpu
  --enable-unsafe-swiftshader --use-angle=swiftshader --enable-features=Vulkan
  --use-vulkan=swiftshader --use-webgpu-adapter=swiftshader`, or WebGPU canvases
  stay blank in screenshots (`?gpu=off` draws on the CPU instead).

## Odin notes (dev-2026-12, verify against `$(odin root)` when unsure)

- `core:os` is the new file API (old `os2`): `os.read_entire_file(path, allocator)`
  returns `([]byte, os.Error)`.
- `core:image` `Image.pixels` is `[dynamic]byte`; `core:image/png` has `save`.
- Struct fields have no default values: name boolean options so the zero value
  is the default (`ignore_args`, not `read_args`).
- `or_continue` works on `(T, bool)` returns; enum `switch` must be exhaustive
  unless `#partial`.
- `core:fmt` also accepts `{}` placeholders: write literal braces in format
  strings as `{{` and `}}`, or write JSON with `strings.write_string`.
- `#soa` arrays: read and write fields (`ui.nodes[i].rect = r`); don't take the
  address of a whole element.
- Polymorphic procedures are only type-checked when instantiated; `-vet`
  flags imports used only inside them unless marked `@(require)`.
- Anything a deferred command reply keeps (pending outcomes) must outlive the
  command's temp memory: use static strings or the pending arena.
- `vendor:sdl3` procedures returning `bool` must be handled (`_ = SDL.X(...)`).
- `vendor:wgpu` callbacks with `mode = .AllowSpontaneos` fire synchronously in
  wgpu-native; `DevicePoll(device, true)` waits for buffer maps.
- Search the web or read the stdlib source for anything newer than this list.

## Workflow

- Run `make check` and `make test` before every commit.
- Commit at each milestone with a short imperative subject.
- Update `docs/` in the same commit as behavior it describes.

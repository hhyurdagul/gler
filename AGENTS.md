# Working on Skald

Skald is a retained-mode GUI framework in Odin. Read `docs/DESIGN.md` before
changing architecture; `docs/CSS.md` and `docs/DRIVING.md` are the contracts
for stylesheets and for driving apps (commands from stdin or files).

## Environment

Builds run inside the Nix dev shell. With direnv it loads by itself when you
`cd` into the repo (`.envrc` has `use flake`; run `direnv allow` once):

```sh
nix develop            # odin (+ wgpu-native), ols, make, SDL3, Vulkan loader
nix develop -c make check
```

The shell sets `ODIN_ROOT` to an Odin tree with the wgpu-native library the
`vendor:wgpu` bindings expect (linked statically), `LD_LIBRARY_PATH`, and
`SKALD_RPATH`. The Makefile bakes `SKALD_RPATH` into built apps as their
runpath, so `./build/counter` also runs from a plain terminal (it finds SDL3
and the Vulkan loader in the Nix store).

## Commands

| Command | What it does |
|---|---|
| `make check` | Type-check every package with `-vet -strict-style` |
| `make test` | Run `tests/` |
| `make counter`, `make todo` | Build `build/counter`, `build/todo` (run without options: they open their window) |
| `make smoke` | Run each example's `smoke.txt` without a window; PNG + layout JSON in `screenshots/<example>/` |

Every Skald app can be driven from the command line, no extra tool:

```sh
make counter
printf 'tree\nclick #inc\nexplain #inc\nscreenshot /tmp/counter\nquit\n' | ./build/counter --headless
./build/counter run examples/counter/smoke.txt    # commands file, deterministic
```

An agent can also start `./build/counter --headless` once and keep writing
commands to its stdin, reading one JSON reply per line (`help` lists them).
To drive an app that is already running (one the user started, too), send
commands with `./build/counter ctl COMMAND`: every window app listens on its
own socket by default and `ctl` finds it (`ctl list` when several run, then
`--pid N`). `serve` runs the app without a window, socket open.
Keyboard and text: `focus SEL`, `type TEXT`, `key KEY...` (`key tab`,
`key primary+a backspace`), `fill SEL TEXT`; `examples/todo/smoke.txt` uses
them all.

## Layout

- `skald/` public API and core stages, `window.odin` (SDL3), `gpu.odin` +
  `gpu_wgpu.odin` + `shaders/ui.wgsl` (GPU renderer); `skald/css/` parser;
  `skald/raster/` CPU rasterizer.
- `examples/` apps (each with a commands file). `tests/` black-box tests.
- `assets/fonts/` bundled fonts (embedded with `#load`).

## Conventions

- Odin style: tabs, `snake_case` procedures and variables, `Ada_Case` types,
  `SCREAMING_CASE` constants. Code must pass `-vet -strict-style`.
- Nodes are `Node` handles into `UI.nodes` (`#soa`). Never store pointers into
  the store; it reallocates.
- Every tree or state change goes through the procedures in `skald/node.odin`,
  `skald/input.odin`, `skald/focus.odin` or `skald/edit.odin` so dirty bits,
  events and command replies stay correct.
- Per-frame scratch memory uses `context.temp_allocator`; long-lived data
  uses `ui.allocator`.
- New CSS properties: add parsing and computing in `skald/style.odin`, list
  them in `docs/CSS.md`, add a test in `tests/style_test.odin`.
- New commands: implement in `execute` (`skald/commands.odin`), add them to
  `COMMANDS_HELP` and `docs/DRIVING.md`, add a test in
  `tests/commands_test.odin`.
- Errors users or agents can cause (bad CSS, unknown selectors, bad commands)
  are reported as data, never panics. Programmer errors (stale handles) assert.
- Rendering changes go into both renderers (`skald/raster` and
  `shaders/ui.wgsl`); `render_gpu_matches_cpu` in `tests/render_test.odin`
  keeps them pixel-equal. Tests create UIs with `no_window = true`.
- To look at a real window on niri:
  `niri msg action screenshot-window --id ID --path ABS.png` (ids from
  `niri msg --json windows`; it also replaces the clipboard).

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

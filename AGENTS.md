# Working on Skald

Skald is a retained-mode GUI framework in Odin. Read `docs/DESIGN.md` before
changing architecture; `docs/CSS.md` and `docs/DRIVING.md` are the contracts
for stylesheets and for driving apps (commands and playbooks).

## Environment

Everything runs inside the Nix dev shell:

```sh
nix develop            # odin, ols, make, python3
nix develop -c make check
```

## Commands

| Command | What it does |
|---|---|
| `make check` | Type-check every package with `-vet -strict-style` |
| `make test` | Run `tests/` |
| `make counter` | Build `build/counter` |
| `make play` | Run `examples/counter/smoke.play` without a window; PNG + layout JSON in `snaps/` |

Every Skald app drives itself, no extra tool (`./build/counter send help`):

```sh
make counter
./build/counter headless &              # no window, listening for commands
./build/counter send outline            # the UI as text
./build/counter send click '#inc'       # what changed
./build/counter send explain '#inc'     # why it looks like that
./build/counter send snap /tmp/counter  # /tmp/counter.png + .layout.json
./build/counter send stop
./build/counter play examples/counter/smoke.play   # playbook, deterministic
```

## Layout

- `skald/` public API and core stages; `skald/css/` parser; `skald/raster/`
  CPU rasterizer.
- `examples/` apps (each with playbooks). `tests/` black-box tests.
- `assets/fonts/` bundled fonts (embedded with `#load`).

## Conventions

- Odin style: tabs, `snake_case` procedures and variables, `Ada_Case` types,
  `SCREAMING_CASE` constants. Code must pass `-vet -strict-style`.
- Nodes are `Node` handles into `UI.nodes` (`#soa`). Never store pointers into
  the store; it reallocates.
- Every tree or state change goes through the procedures in `skald/node.odin`
  or `skald/input.odin` so dirty bits and command replies stay correct.
- Per-frame scratch memory uses `context.temp_allocator`; long-lived data
  uses `ui.allocator`.
- New CSS properties: add parsing and computing in `skald/style.odin`, list
  them in `docs/CSS.md`, add a test in `tests/style_test.odin`.
- New commands: implement in `execute` (`skald/commands.odin`), add them to
  `COMMANDS_HELP` and `docs/DRIVING.md`, add a test in
  `tests/protocol_test.odin`.
- Errors users or agents can cause (bad CSS, unknown selectors, bad commands)
  are reported as data, never panics. Programmer errors (stale handles) assert.

## Odin notes (dev-2026-12, verify against `$(odin root)` when unsure)

- `core:os` is the new file API (old `os2`): `os.read_entire_file(path, allocator)`
  returns `([]byte, os.Error)`.
- `core:image` `Image.pixels` is `[dynamic]byte`; `core:image/png` has `save`.
- Unix sockets come from `core:sys/posix` (`posix.socket(.UNIX, .STREAM)`).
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
- Search the web or read the stdlib source for anything newer than this list.

## Workflow

- Run `make check` and `make test` before every commit.
- Commit at each milestone with a short imperative subject.
- Update `docs/` in the same commit as behavior it describes.

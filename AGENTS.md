# Working on Skald

Skald is a retained-mode GUI framework in Odin. Read `docs/DESIGN.md` before
changing architecture; `docs/CSS.md` and `docs/PROTOCOL.md` are the contracts
for stylesheets and the agent socket.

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
| `make cli` | Build `build/skald` (protocol client) |

Run an example headless and drive it:

```sh
make counter cli
./build/counter &
./build/skald snapshot
./build/skald click '#inc'
./build/skald screenshot /tmp/counter.png
```

## Layout

- `skald/` public API and core stages; `skald/css/` parser; `skald/raster/`
  CPU rasterizer.
- `cmd/skald/` CLI client. `examples/` apps. `tests/` black-box tests.
- `assets/fonts/` bundled fonts (embedded with `#load`).

## Conventions

- Odin style: tabs, `snake_case` procedures and variables, `Ada_Case` types,
  `SCREAMING_CASE` constants. Code must pass `-vet -strict-style`.
- Nodes are `Node` handles into `UI.nodes` (`#soa`). Never store pointers into
  the store; it reallocates.
- Every tree or state change goes through the procedures in `skald/node.odin`
  or `skald/input.odin` so dirty bits and the protocol stay correct.
- Per-frame scratch memory uses `context.temp_allocator`; long-lived data
  uses `ui.allocator`.
- New CSS properties: add parsing and computing in `skald/style.odin`, list
  them in `docs/CSS.md`, add a test in `tests/style_test.odin`.
- New protocol methods: implement in `skald/server.odin`, document in
  `docs/PROTOCOL.md`, wire into the CLI, add a test.
- Errors users or agents can cause (bad CSS, unknown ids over the socket) are
  reported as data, never panics. Programmer errors (stale handles) assert.

## Odin notes (dev-2026-12, verify against `$(odin root)` when unsure)

- `core:os` is the new file API (old `os2`): `os.read_entire_file(path, allocator)`
  returns `([]byte, os.Error)`.
- `core:image` `Image.pixels` is `[dynamic]byte`; `core:image/png` has `save`.
- Unix sockets come from `core:sys/posix` (`posix.socket(.UNIX, .STREAM)`).
- Struct fields have no default values: name boolean options so the zero value
  is the default (`no_socket`, not `socket`).
- `or_continue` works on `(T, bool)` returns; enum `switch` must be exhaustive
  unless `#partial`.
- `core:fmt` also accepts `{}` placeholders: write literal braces in format
  strings as `{{` and `}}` (see the JSON replies in `skald/server.odin`).
- `#soa` arrays: read and write fields (`ui.nodes[i].rect = r`); don't take the
  address of a whole element.
- Polymorphic procedures are only type-checked when instantiated; `-vet`
  flags imports used only inside them unless marked `@(require)`.
- Anything a deferred protocol reply keeps (pending results) must outlive the
  request's temp memory: use static strings or the pending arena.
- Search the web or read the stdlib source for anything newer than this list.

## Workflow

- Run `make check` and `make test` before every commit.
- Commit at each milestone with a short imperative subject.
- Update `docs/` in the same commit as behavior it describes.

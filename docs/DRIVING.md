# Driving a Skald app

Every Skald app binary can be inspected and driven by agents and tests with
nothing else installed. Commands are plain text, one per line; each gets one
JSON reply line.

| Run | Use |
|---|---|
| `APP --headless [--size WxH] [--out DIR]` | No window. Reads commands from stdin and prints replies on stdout. An agent starts the app and talks to it through the pipe. |
| `APP run FILE [--size WxH] [--out DIR]` | No window. Runs the commands in FILE, then exits (status 1 at the first failing command). For repeatable checks and screenshots. |
| `APP [--control [PATH]] [--gpu low\|high]` | The app as usual (with its window). `--control` adds a control socket, so an app that is already running can be driven from another terminal; clicks and hovers show in the window. `--gpu` picks the GPU: `low` = integrated (default), `high` = discrete. |
| `APP serve [--control PATH] [--size WxH] [--out DIR]` | No window, control socket open, until `quit`. |
| `APP ctl [--control PATH] [--json] COMMAND...` | Sends one command to the running app over its control socket and prints the reply. |
| `APP ctl [--control PATH] --file FILE` | Sends FILE's commands one by one; stops at the first failure (status 1). |
| `APP ctl help` | Options and commands. |

Without options the app opens its window. `sk.create` reads these options
from the command line; set `Config.ignore_args` to keep `os.args` to
yourself. Programs and tests can set `Config.headless`, `Config.control`,
`Config.commands`, `Config.no_window` or `Config.gpu` instead.

## Control socket

Off unless asked for. `PATH` defaults to
`<$XDG_RUNTIME_DIR | $TMPDIR | /tmp>/skald/APP.sock`, for both the app and
`ctl`. The socket is readable and writable by your user only. A second app
on a path that is in use refuses to start (status 1); pass `--control PATH`.
Any program can connect and speak the same lines as stdin; `ctl` is one such
client. It prints `tree`/`explain` as text and clicks as their diff (`--json`
prints the raw reply), quotes arguments with spaces, and sends `css` file
paths absolute.

```text
$ ./build/counter --control &
$ ./build/counter ctl click '#inc'
clicked (frame 3)
  #count text "0" → "1"
  #dec -disabled
  #inc +hover
```

Windows gets the socket with its window backend.

With a window open, `size W H` asks the window manager for that size; the
reply has the size the window really got (a tiling compositor may refuse).
Screenshots are always rendered on the CPU at 1 px per CSS px, whatever the
window's pixel density, so they are identical with or without a window.

## Stdin

Only replies go to stdout (keep your app's own prints on stderr when running
`--headless`). Status lines and stylesheet errors go to stderr. End of input
stops the app, like `quit`.

```text
$ printf 'click #inc\nclick #nope\nquit\n' | ./build/counter --headless
{"ok":true,"frame":3,"result":"clicked","diff":["#count text \"0\" → \"1\"","#dec -disabled","#inc +hover"]}
{"ok":false,"error":"no node matches '#nope'"}
{"ok":true}
```

An input command's reply comes after the app has handled the events it
caused, so `diff` includes what the app changed in response.

## Command syntax

- Words are separated by spaces. Double quotes group words and accept `\"`,
  `\\`, `\n`, `\t`.
- `SEL` is a CSS selector (see `docs/CSS.md`): `#inc`, `button.ghost`,
  `"row > button:last-child"`. Commands use its first match in document
  order. Quote selectors with spaces, except for `tree`, `dump` and
  `explain`, which take the rest of the line as the selector.
- In command files, blank lines and lines starting with `#` are skipped (`#`
  in the middle of a line is a selector).

## Commands

| Command | Reply fields | Does |
|---|---|---|
| `help` | `help` | The command list |
| `tree [SEL]` | `frame`, `tree` | The UI as indented text, or the subtrees of SEL's matches |
| `dump [SEL]` | `frame`, `size`, `nodes` | JSON: every node (or SEL's matches) with key, kind, depth, rect, classes, text, states, action |
| `pick X Y` | `frame`, `key`, `node` | The node at a window point |
| `explain SEL` | `frame`, `text` | Rules in cascade order with `sheet:line`, the declaration behind each property, computed values, box model |
| `click X Y` \| `click SEL` | `frame`, `result`, `diff` | Press and release at a point or SEL's center |
| `hover SEL` | `frame`, `result`, `diff` | Move the pointer to SEL's center |
| `move X Y` | `frame`, `result`, `diff` | Move the pointer |
| `down [X Y]`, `up [X Y]` | `frame`, `result`, `diff` | Press / release the button (moving first) |
| `screenshot NAME [SEL]` | `frame`, `size`, `png`, `layout` | Writes `NAME.png` (window, or SEL's box) and `NAME.json` (as `dump`) under the out dir (default `screenshots/`); an absolute NAME is used as is |
| `expect SEL [TEXT]` | `frame`, `node` | Fails unless SEL matches and (with TEXT) its first match shows exactly TEXT |
| `css` | `sheets` | Stylesheet names and error counts |
| `css NAME PATH` | `frame`, `errors` | Adds or replaces stylesheet NAME from a file; replies with its errors |
| `css NAME` | `frame` | Removes stylesheet NAME |
| `errors` | `errors` | Every stylesheet error, including `var()` errors |
| `size W H` | `frame`, `size` | Resizes the window |
| `quit` | | Makes the app's `sk.wait` return false |

### Click results

`clicked`, `disabled` (the target is disabled: no event), `hidden` (no visible
box) or `covered` (another node is on top of its center; nothing is pressed).

### Diffs

`<key> text "a" → "b"`, `<key> +state` / `-state` (`hidden`, `disabled`,
`hover`, `active`, `focus`), `<key> class "a" → "a b"`,
`<key> rect [x,y wxh] → [...]`, `added <node line>`, `removed <key>`.
`<key>` is `#id`, or a path such as `#list/row[2]` for nodes without an id.
`hover`/`active` are reported on the deepest node only.

### Frames

Every reply that describes the UI carries `frame`. The frame advances
whenever style, layout or paint is recomputed.

## Command files

```text
# examples/counter/smoke.txt
size 360 220
expect #count 0
expect #dec:disabled
screenshot start

click #inc
click #inc
expect #count 2
screenshot two
```

`make smoke` runs it. A failure is reported as `FILE:LINE: COMMAND: ERROR`
and stops the app; programs and tests read it with `sk.run_failure(ui)`.

Runs without a window are deterministic: bundled fonts, CPU rasterizer, no
wall clock.

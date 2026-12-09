# Driving a Skald app: control commands and scripts

Every Skald app binary can be inspected and driven by agents and scripts with
no extra tooling. The same text commands run in three ways:

| Way | Command | Use |
|---|---|---|
| Live, one command | `APP ctl COMMAND...` | Ask a running app something, click something |
| Live, a file | `APP ctl --file SCRIPT` | Replay steps against a running app |
| Headless script | `APP shot SCRIPT [--out DIR] [--size WxH]` | Deterministic runs, screenshots, regression checks |

The control endpoint is **opt-in**. A running app listens only when started
with `APP serve` (headless) or `APP --control EP`, or when the app sets
`Config.control`.

## Tooling arguments

`sk.create` reads these from the command line (set `Config.ignore_args` to
keep `os.args` to yourself):

```text
APP --control EP                run the app with a control endpoint at EP (socket path)
APP serve [--control EP] [--out DIR] [--size WxH]
                                run headless with a control endpoint until 'quit'
APP shot SCRIPT [--out DIR] [--size WxH]
                                play SCRIPT headless; shots go to DIR (default shots/<script>)
APP ctl [--control EP] [--json] COMMAND...
                                send one command to the running app and print the reply
APP ctl [--control EP] --file SCRIPT
                                send a script's commands one by one, stop at the first failure
APP ctl help                    the tooling and command lists
```

`EP` is a Unix socket path; it defaults to
`<$XDG_RUNTIME_DIR | $TMPDIR | /tmp>/skald/APP.sock` for `serve` and `ctl`.
The socket is created `0600` (only your user can connect). Starting a second
`serve` on a live endpoint fails; pass `--control` for another path. Windows
and web transports come with their backends.

`APP shot` exits with status 1 when a command fails; `serve` and `--control`
exit with status 1 when they cannot open the endpoint.

## Wire format

One command line in, one JSON line out:

```text
→ click #inc
← {"ok":true,"frame":3,"result":"clicked","diff":["#count text \"0\" → \"1\"","#dec -disabled","#inc +hover"]}
→ click #nope
← {"ok":false,"error":"no node matches '#nope'"}
```

Any program can connect to the socket and speak this; `APP ctl` is one such
client. Commands from one client run in order; an input command's reply waits
until the app has handled the events it caused.

## Command syntax

- Words are separated by spaces. Double quotes group words and accept `\"`,
  `\\`, `\n`, `\t`.
- `SEL` is a CSS selector (see `docs/CSS.md`): `#inc`, `button.ghost`,
  `"row > button:last-child"`. Commands use its first match in document
  order. Quote selectors with spaces, except for `tree`, `dump` and `explain`,
  which take the rest of the line as the selector.
- `APP ctl` quotes shell arguments that contain spaces for you, and sends
  `css` file paths absolute.
- In scripts, blank lines and lines starting with `#` are skipped (`#` in the
  middle of a line is a selector).

## Commands

| Command | Reply fields | Does |
|---|---|---|
| `help` | `help` | The command list |
| `stats` | `frame`, `size`, `pointer`, `nodes` | Counters |
| `tree [SEL]` | `frame`, `tree` | The UI as an indented text tree, or the subtrees of SEL's matches |
| `dump [SEL]` | `frame`, `size`, `nodes` | Layout JSON: every node (or SEL's matches) with key, kind, depth, rect, classes, text, states, action |
| `pick X Y` | `frame`, `key`, `node` | The node at a window point |
| `explain SEL` | `frame`, `text` | Rules in cascade order with `sheet:line`, the declaration behind each property, computed values, box model |
| `click X Y` \| `click SEL` | `frame`, `result`, `diff` | Press and release at a point or SEL's center |
| `hover SEL` | `frame`, `result`, `diff` | Move the pointer to SEL's center |
| `move X Y` | `frame`, `result`, `diff` | Move the pointer |
| `down [X Y]`, `up [X Y]` | `frame`, `result`, `diff` | Press / release (moving first) |
| `shot NAME [SEL]` | `frame`, `size`, `png`, `layout` | Writes `NAME.png` (window, or SEL's box) and `NAME.json` (layout, as `dump`) under the out dir; absolute NAME is used as is |
| `expect SEL [TEXT]` | `frame`, `node` | Fails unless SEL matches and (with TEXT) its first match shows exactly TEXT |
| `css` | `sheets` | Stylesheet names and error counts |
| `css NAME PATH` | `frame`, `errors` | Adds or replaces sheet NAME from a file; replies with its errors |
| `css NAME` | `frame` | Removes sheet NAME |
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

## Scripts

```text
# examples/counter/smoke.txt
size 360 220
expect #count 0
expect #dec:disabled
shot start

click #inc
click #inc
expect #count 2
shot two
```

`make shots` plays the example scripts. A script ends the app when it
finishes or at the first failing command, reported as
`script.txt:LINE: COMMAND: ERROR`. Programs (and tests) can play a script
without the command line through `Config.script`, then read
`sk.script_failure(ui)`.

Headless runs are deterministic: bundled fonts, CPU rasterizer, no wall clock.

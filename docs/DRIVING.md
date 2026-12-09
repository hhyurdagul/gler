# Driving a Skald app: commands and playbooks

Every Skald app binary can be inspected and driven by agents and tests with
nothing else installed. The same text commands run in three ways:

| Way | Run | Use |
|---|---|---|
| Live, one command | `APP send COMMAND...` | Ask a running app something, click something |
| Live, a file | `APP send --playbook FILE` | Replay steps against a running app |
| Windowless playbook | `APP play PLAYBOOK [--out DIR] [--size WxH]` | Deterministic runs, snaps, regression checks |

Listening is **opt-in**. A running app accepts commands only when started
with `APP headless` (no window) or `APP --listen PATH`, or when the app sets
`Config.listen`.

## Command-line options

`sk.create` reads these from the command line (set `Config.ignore_args` to
keep `os.args` to yourself):

```text
APP --listen PATH               run the app and accept commands on the socket at PATH
APP headless [--listen PATH] [--out DIR] [--size WxH]
                                run without a window, accepting commands until 'stop'
APP play PLAYBOOK [--out DIR] [--size WxH]
                                run a playbook without a window; snaps go to DIR
                                (default snaps/<playbook>)
APP send [--to PATH] [--json] COMMAND...
                                send one command to the running app and print the reply
APP send [--to PATH] --playbook FILE
                                send a playbook's commands one by one, stop at the first failure
APP send help                   the option and command lists
```

`PATH` is a Unix socket path; it defaults to
`<$XDG_RUNTIME_DIR | $TMPDIR | /tmp>/skald/APP.sock` for `headless` and
`send`. The socket is created `0600` (only your user can connect). Starting a
second `headless` on a socket another app is listening on fails; pass
`--listen` for another path. Windows and web transports come with their
backends.

`APP play` exits with status 1 when a command fails; `headless` and
`--listen` exit with status 1 when they cannot open the socket.

## Wire format

One command line in, one JSON line out:

```text
→ click #inc
← {"status":"ok","frame":3,"outcome":"clicked","changes":["#count text \"0\" → \"1\"","#dec -disabled","#inc +hover"]}
→ click #nope
← {"status":"error","message":"no node matches '#nope'"}
```

Any program can connect to the socket and speak this; `APP send` is one such
client. Commands from one client run in order; an input command's reply waits
until the app has handled the events it caused.

## Command syntax

- Words are separated by spaces. Double quotes group words and accept `\"`,
  `\\`, `\n`, `\t`.
- `SEL` is a CSS selector (see `docs/CSS.md`): `#inc`, `button.ghost`,
  `"row > button:last-child"`. Commands use its first match in document
  order. Quote selectors with spaces, except for `outline`, `layout` and
  `explain`, which take the rest of the line as the selector.
- `APP send` quotes shell arguments that contain spaces for you, and sends
  `style` file paths absolute.
- In playbooks, blank lines and lines starting with `#` are skipped (`#` in
  the middle of a line is a selector).

## Commands

| Command | Reply fields | Does |
|---|---|---|
| `help` | `help` | The command list |
| `status` | `frame`, `size`, `pointer`, `nodes` | Counters |
| `outline [SEL]` | `frame`, `outline` | The UI as indented text, or the subtrees of SEL's matches |
| `layout [SEL]` | `frame`, `size`, `nodes` | JSON: every node (or SEL's matches) with key, kind, depth, rect, classes, text, states, action |
| `at X Y` | `frame`, `key`, `node` | The node at a window point |
| `explain SEL` | `frame`, `text` | Rules in cascade order with `sheet:line`, the declaration behind each property, computed values, box model |
| `click X Y` \| `click SEL` | `frame`, `outcome`, `changes` | Press and release at a point or SEL's center |
| `hover SEL` | `frame`, `outcome`, `changes` | Move the pointer to SEL's center |
| `move X Y` | `frame`, `outcome`, `changes` | Move the pointer |
| `press [X Y]`, `release [X Y]` | `frame`, `outcome`, `changes` | Press / release the button (moving first) |
| `snap NAME [SEL]` | `frame`, `size`, `image`, `layout` | Writes `NAME.png` (window, or SEL's box) and `NAME.layout.json` (as `layout`) under the out dir; an absolute NAME is used as is |
| `assert SEL [TEXT]` | `frame`, `node` | Fails unless SEL matches and (with TEXT) its first match shows exactly TEXT |
| `styles` | `sheets` | Stylesheet names and error counts |
| `style NAME PATH` | `frame`, `errors` | Adds or replaces stylesheet NAME from a file; replies with its errors |
| `unstyle NAME` | `frame` | Removes stylesheet NAME |
| `errors` | `errors` | Every stylesheet error, including `var()` errors |
| `viewport W H` | `frame`, `size` | Resizes the window |
| `stop` | | Makes the app's `sk.wait` return false |

### Click outcomes

`clicked`, `disabled` (the target is disabled: no event), `hidden` (no visible
box) or `covered` (another node is on top of its center; nothing is pressed).

### Changes

`<key> text "a" → "b"`, `<key> +state` / `-state` (`hidden`, `disabled`,
`hover`, `active`, `focus`), `<key> class "a" → "a b"`,
`<key> rect [x,y wxh] → [...]`, `added <node line>`, `removed <key>`.
`<key>` is `#id`, or a path such as `#list/row[2]` for nodes without an id.
`hover`/`active` are reported on the deepest node only.

### Frames

Every reply that describes the UI carries `frame`. The frame advances
whenever style, layout or paint is recomputed.

## Playbooks

```text
# examples/counter/smoke.play
viewport 360 220
assert #count 0
assert #dec:disabled
snap start

click #inc
click #inc
assert #count 2
snap two
```

`make play` runs the example playbooks. A playbook stops the app when it
finishes or at the first failing command, reported as
`smoke.play:LINE: COMMAND: ERROR`. Programs (and tests) can run one without
the command line through `Config.playbook`, then read
`sk.playbook_failure(ui)`.

Windowless runs are deterministic: bundled fonts, CPU rasterizer, no wall
clock.

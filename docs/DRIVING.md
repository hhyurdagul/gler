# Driving a Gler app

Every Gler app binary can be inspected and driven by agents and tests with
nothing else installed. Commands are plain text, one per line; each gets one
JSON reply line. There are two ways in: the app's control socket (for a
running app, with or without a window) and `run` (a batch of commands from a
file or a pipe). Replies are always valid JSON: bytes of app text that are
not valid UTF-8 come back as U+FFFD.

| Run | Use |
|---|---|
| `APP [--no-control \| --control PATH] [--gpu low\|high\|off] [--titlebar gler\|system\|none]` | The app as usual, with its window and its control socket, so the running app can be driven from another terminal; clicks and hovers show in the window. `--no-control` turns the socket off; `--control PATH` listens at PATH instead. `--gpu` picks the GPU: `low` = integrated (default), `high` = discrete, `off` = none: it draws on the CPU, as it does where no GPU starts. `--titlebar` picks the decorations: Gler's own bar (default), the `system`'s, or `none` (tiling window managers). |
| `APP --headless [--size WxH] [--out DIR] [--control PATH]` | No window, control socket open, until `quit`, Ctrl+C or a plain `kill` (the app saves as it does when it quits; on Windows those end it at once). Cannot be combined with `--no-control` (nothing could drive it). |
| `APP run [FILE] [--size WxH] [--out DIR]` | No window, no socket. Runs the commands in FILE, or piped on stdin, prints each reply on stdout and exits (status 1 at the first failing command). For repeatable checks, CI and one-shot batches. |
| `APP ctl [--pid N \| --control PATH] [--timeout SECONDS] [--json] COMMAND...` | Sends one command to the running app over its control socket and prints the reply. Gives up (status 1) when the app does not accept the connection or answer within SECONDS (default 30): an app paused in a debugger. |
| `APP ctl [--pid N \| --control PATH] [--timeout SECONDS] --file FILE` | Sends FILE's commands one by one; stops at the first failure (status 1). SECONDS applies to each command. |
| `APP ctl list` | Running instances of APP (pid and socket; `(not answering)` for one that does not accept connections right now). |
| `APP help`, `APP --help`, `APP -h`, `APP ctl help` | Options and commands, without starting the app. |

Without options the app opens its window and its socket. `gler.create` reads
these options from the command line and `gler.app_args(ui)` has the rest, the
app's own: `notes ~/notes`. After `--` everything is the app's, which is
also how the other ways to run it take arguments for the app: `notes run
check.txt -- ~/notes`, `notes --headless -- ~/notes`. `run` and `--headless`
come before everything else, `--size` and `--out` after one of them; elsewhere
they are a usage error, for the window would open instead. Set
`Config.ignore_args` to keep the whole command line to yourself. Programs and tests can set `Config.headless`,
`Config.control`, `Config.commands`, `Config.no_window`, `Config.no_control`,
`Config.gpu`, `Config.titlebar` or `Config.no_system_fonts` (text with characters
the bundled font lacks then never takes a system font: the same metrics on
every machine) instead.

A window app's tree starts with its title bar (`row #titlebar`, then the
app's nodes): `click #window-close` closes the app, `#window-maximize`
toggles maximize, `#window-minimize` minimizes. Headless apps and `run`
have no title bar, so their trees and screenshots start with the app.

## Control socket

On by default for every app with a window and for `--headless`, like Tern:
an agent can drive an app it did not start. Each app listens on
`$XDG_RUNTIME_DIR/gler/APP-PID.sock`; without `$XDG_RUNTIME_DIR` the
directory is `<$TMPDIR | /tmp>/gler-UID/`, one per user, never a name shared
between accounts. The app creates the directory with mode `0700` and uses it
only when it is a real directory (not a link) that belongs to you and no
one else can enter; otherwise it refuses to open a socket and says why
(a directory someone else made there stays untouched). The socket is
readable and writable by your user only (an app that cannot make it so does
not listen), and removed on exit, but only while it is still the file the
app bound: a socket another process put at that path meanwhile is left
alone. `ctl` finds it: with one instance of APP running no option is needed;
with several it lists them and `--pid N` picks one (`ctl list` shows them
too; with `--pid` only that instance's socket is touched). Before sending
anything `ctl` checks that the process at the other end of the socket runs as
your user (`SO_PEERCRED`, `getpeereid`) and refuses otherwise. A socket left
by a crashed app is removed when `ctl` looks or when an app starts on its
path; a path that is not a socket is never removed, and neither is a socket
whose app is merely busy: an app holds a lock on a file next to its socket
(`PATH.lock`) as long as it lives, and only a socket that refuses connections
and whose lock is free is a crashed app's (macOS and Windows refuse a
connection to a busy app too). `run` and tests (`Config.no_window`)
open no socket.

Turn it off with `--no-control`, `Config.no_control`, or for a whole build
with `-define:GLER_CONTROL=false` (commands files and `run` stay; for an app
that nothing can drive, see "Building without tooling"). `--control PATH` (or `Config.control`)
listens at a fixed path instead; it refuses a path a live app already uses
and a path that exists and is not a socket (the file is not touched). Only
processes of the app's own user may connect (the server checks each
connection's credentials), and `--control PATH` together with `--no-control`
is a usage error.

Limits, so one peer cannot make the app hold memory or stall: at most 32
connections are open (past them the oldest client that is done sending and
only waits, in a `wait`, is told so and gives its place to the new one;
without such a one the new one is told that there are too many); an app that
is out of file descriptors tries to take the next connection every 250 ms; a command line is at most
1 MiB (a longer one is detected while it arrives and drops the connection);
at most 2 MiB of a client's unread commands are buffered (the rest waits in
the kernel, holding the peer back); a client whose unsent replies pass 256 KiB
gets no further command run until it reads them, is dropped when a reply
would take them past 16 MiB, and when it takes no reply bytes for 30 s (also
when the app is otherwise idle); and
after `quit` no further command runs (not the rest of a file, not what a
client sent behind it); at most 16 commands run before the window and the
sockets get their turn, counting those whose replies wait for the app (so a
pipeline of thousands of commands, clicks included, cannot freeze it), and
the client after the one that used them up goes first in the next turn (so
it cannot keep the other clients waiting either).

A command is a line ending in a newline. A client that closes or stops
sending (`shutdown` of its write side, `printf 'tree\n' | nc -U PATH`) still
gets every command it finished answered (when it can still read), one it left
half-written is dropped, and the app closes the connection after the last
reply. One that closes without reading its replies has every command it
finished run all the same, but for those that only reply (`tree`, `expect`):
end with a `wait` or an `expect` you read the reply of to know that they are done. An app that ends waits up to a second for its clients to take the
replies they have coming.

Any program can connect and speak the same lines; `ctl` is one such
client. It prints `tree`/`explain` as text, clicks as their diff and `expect`
as the node line (`--json` prints the raw reply), quotes arguments with
spaces, and sends `css` file paths absolute.

```text
$ ./build/counter --headless &      # or the app you already have open
$ ./build/counter ctl click '#inc'
clicked (frame 3)
  #count text "0" → "1"
  #dec -disabled
  #inc +hover
$ ./build/counter ctl quit
```

On Windows (10 version 1803 or later) all of this works the same, also over a
Unix socket. The default sockets are in `%LOCALAPPDATA%\gler`, which other
users cannot open; for a `--control PATH` somewhere else, the app checks each
connection and answers only processes of your user. It finds out whose a
connection is by looking the client's process up, so a client stays until it
has its reply: one that sent its commands and ended before the app took the
connection is turned away, commands and all.

With a window open, `size W H` asks the window manager for that size; the
reply has the size the window really got (a tiling compositor may refuse).
Screenshots are always rendered on the CPU at 1 px per CSS px, whatever the
window's pixel density, so they are identical with or without a window.

## Assistive technology (Linux)

Window apps show up by themselves to screen readers and other AT-SPI
clients (Orca, Accerciser, `gi.repository.Atspi`). Headless apps and `run`
stay off the accessibility bus unless `GLER_A11Y=1` is set, so a check can
look at what a screen reader sees without a window:
`GLER_A11Y=1 ./build/todo --headless &`, then walk the desktop's
applications with any AT-SPI client. `GLER_A11Y=0` keeps every app off the
bus. `AT_SPI_BUS_ADDRESS` names the accessibility bus directly (else the
session bus's `org.a11y.Bus` gives it); `Config.a11y_bus` does the same from
code (a D-Bus address such as `unix:path=/tmp/bus`), wins over both and
joins the bus even without a window, which is how the tests give an app a
fake bus. Only the registry (`org.a11y.atspi.Registry`, whoever answers the
app's first call to it) is believed about event listeners, and a listener
that leaves the bus is forgotten. A control whose label is a separate
text node gets its name from it with `gler.set_labelled_by(ui, control,
label)` (clients see the LABELLED_BY / LABEL_FOR relations too), or from
`set_label` / a `label =` argument.
Headings (`gler.heading`), landmarks (`role = .Navigation`, `.Main`, ...), live
regions (`live =`, `gler.announce`) and the invalid and required states reach
the bus as AT-SPI roles, object attributes (`level`, `xml-roles`,
`container-live`), states and `Announcement` events; the same app on the web
has them as ARIA in its mirror DOM (`docs/DESIGN.md`, "Accessibility").
So do the roles a UI kit gives its boxes (`set_role`: progress bar, tree,
tree item, table, table row, cell, column header, toolbar, splitter), a
progress bar's or splitter's value (`set_range_value`: AT-SPI's Value interface, `aria-valuenow`;
indeterminate without one) and the expanded and selected states
(`set_expanded`, `set_row_selected`), and the row a field's user is on
(`set_active_row`; `active=#row` in `tree`). An `input(role = .Spin_Button)` is a
number field (`set_range_value` gives its value and range), and
`described_by = ID` (`set_described_by`) ties a field to its help or error
text, which is then its description.

## Assistive technology (Windows)

Apps with a window answer UI Automation by themselves (Narrator, NVDA,
Accessibility Insights, any `IUIAutomation` client); an element's automation
id is its node's id. Nothing is built or loaded before a client asks.
`GLER_A11Y=0` keeps an app off it. Headless apps and `run` have no window, so
no client finds them. What each role gives is in `docs/DESIGN.md`,
"Accessibility".

## Assistive technology (macOS)

Apps with a window answer NSAccessibility by themselves (VoiceOver,
Accessibility Inspector, any client of the AXUIElement API); an element's
AXIdentifier is its node's id. Nothing is built before a client looks at the
window. `GLER_A11Y=0` keeps an app off it. Headless apps and `run` have no
window, so no client finds them. A client needs the user's permission (System
Settings, Privacy & Security, Accessibility). What each role gives is in
`docs/DESIGN.md`, "Accessibility".

## In the browser: `gler.run`

An app built for the web (`make web`) has no socket. The page it runs in
gets `window.gler.run(command)`: it takes one command line and returns its
reply, the same JSON as over the socket, parsed into an object (the page's
`runGler(wasm)` resolves to the same object, with `destroy()` to end the
app and clean the page: `docs/DESIGN.md`, "Web"). Any tool
that can evaluate JavaScript in the page (a CDP client, Playwright, the
browser's console) can drive it:

```js
gler.run("click #inc")
// {ok: true, frame: 3, result: "clicked", diff: ['#count text "0" → "1"', "#dec -disabled", ...]}
gler.run("expect #count 1")
gler.run("screenshot shot").png   // "data:image/png;base64,..."
```

The call is synchronous. Input the page received since the last frame is
handled before the command runs, and commands that wait for the app (`click`,
`type`, `key`, ...) reply after it handled their events, so a reply never
lags behind the UI. Differences from the socket:

- `screenshot` writes no files: `png` is the image as a data URL, and the
  reply has no `layout` (`dump` returns the same data).
- Commands that read or write files (`css NAME PATH`, `record FILE`) fail
  with `there is no file system in the browser`.
- `size W H` resizes the canvas; the page's CSS may override it on the next
  layout of the page.
- There is no title bar: trees and screenshots start with the app.
- The page draws only when something changed: `gler.frames` counts the
  animation frames it has run (none while it is idle), and a command that
  only reads (`tree`, `perf`) runs none. `index.html?gpu=off` draws on the
  CPU, as a browser without WebGPU does; the canvas then shows exactly what
  `screenshot` renders.
- `gler.gpu()` says how the page draws (`{backend: "gpu" | "cpu" |
  "pending", shown, losses}`: `shown` while the canvas has the current
  frame, `losses` the WebGPU devices lost so far); `gler.gpu(true)` first
  takes the WebGPU device away, as a crashed GPU process does, to test the
  recovery (a new device; the CPU when none comes or after three losses;
  `make web-smoke` does).

The page also keeps a mirror of the app for screen readers over the canvas
(`[data-gler-a11y]`, `docs/DESIGN.md` "Web"), so a client can read the UI as
assistive technology does, through the browser's accessibility tree (CDP
`Accessibility.getFullAXTree`), and act on it as a screen reader would (a
`click` event on an element activates its node). It is up to date when a
`gler.run` call returns. While a modal dialog is open, everything outside
it is `inert` there, as it is to the mouse.

## Batches: `run`

`run` reads all of FILE (or stdin when no FILE is given), runs the commands
in order and exits when they end or one fails (status 1). An app that quits
by itself (not for a `quit` or `window close`) with commands left fails at the first of those: it was not run.
Each reply goes to stdout as one JSON line; the summary and the failure go to stderr (keep your app's own
prints on stderr too).

```text
$ printf 'click #inc\nclick #nope\n' | ./build/counter run
{"ok":true,"frame":3,"result":"clicked","diff":["#count text \"0\" → \"1\"","#dec -disabled","#inc +hover"]}
{"ok":false,"error":"no node matches '#nope'"}
gler: stdin:2: click #nope: no node matches '#nope'
```

An input command's reply comes after the app has handled the events it
caused, so `diff` includes what the app changed in response. `events` lists
those events (`"#save Action Save"`, `"#entry Change"`,
`"#p1 Replace \"x\" for #p1 3 to #p2 0"`: text typed over a document's selection; the first 4 of a
kind; not Focus and Blur, which `diff` has as `+focus` and `-focus`): with
an empty `diff` it tells an event the app did nothing visible with from a
click nothing listens to. `ctl` prints them when nothing changed.

## Building without tooling

`-define:GLER_TOOLING=false` builds an app that nothing outside it can
drive. For kiosks, security-sensitive apps and anything else whose command
surface should not exist; a build that uses it cannot be driven by agents
or tests through Gler's means either (no `ctl`, no `run`, no `gler.run`), so
use it for the shipped binary and keep the default for the one you test.
What it removes (the code is not in the binary, not just switched off):

- the control socket (so `GLER_CONTROL` is implied; the window's watcher
  thread then waits only on the accessibility bus, and an app off that bus
  starts none), `APP ctl`, and every socket default;
- every command-line option of Gler: `run`, `ctl`, `help`, `--headless`,
  `--control`, `--no-control`, `--gpu`, `--titlebar`, `--size`, `--out`,
  `-h`. `gler.create` reads no arguments, they are the app's own (`--gpu`
  and `--titlebar` become `Config.gpu` and `Config.titlebar`);
- commands files: `Config.commands` is ignored, like `Config.headless` and
  `Config.control` (an app that sets them gets its window as if it had not);
- the command interpreter itself (`execute`: `tree`, `click`, `screenshot`,
  `perf`, ... ) and everything only it reaches;
- recording: no input is recorded, and `start_recording` returns an error
  instead of starting;
- the browser bridge: a web build exports no `gler_run`, and
  `window.gler.run` throws.

What stays is the API an app calls itself: `snapshot_text`, `take_snapshot`,
`diff_snapshots`, `explain`, `explain_json`, `check_usability` and `Config`'s other fields.
`wait` without a window returns false at once (nothing can ever happen). A release `counter` is about 0.5 MB
(7%) smaller for it. Start-up and frame times are the same either way: tooling
does no work while nothing drives the app.

`make check` type-checks the core and `examples/counter` with the flag off,
so it keeps compiling; the test suite needs the commands and runs with it on.

## Command syntax

- Words are separated by spaces. Double quotes group words and accept `\"`,
  `\\`, `\n`, `\t`.
- `SEL` is a CSS selector (see `docs/CSS.md`): `#inc`, `button.ghost`,
  `"row > button:last-child"`. Commands use its first match in document
  order. Quote selectors with spaces (for `tree`, `dump` and `explain`,
  which take the rest of the line as the selector, quotes are optional). A command
  name may be quoted too (`"tree" .row`). Numbers must be finite: `NaN` and
  `Inf` are refused, as they could not be written back as JSON.
- `SEL` can also be a node key as `tree`, diffs and labeled screenshots show
  it: `#item-2/button[0]` (the first button child of `#item-2`) or `window`.
  A key names exactly one node.
- `SEL` may end in filters on what a node shows or is, as a person or a
  screen reader finds it: `:text(T)` (its accessible name or the text it
  shows is T), `:contains(T)` (holds T), both ignoring case, and `:role(R)`
  (`button`, `tab`, `text-field`, `heading`...). `"button:text(Save as)"`,
  `"#files :role(tree-item):contains(.md)"`, `:text(Home)`: they narrow what
  the selector before them matches (any node without one), come last, and
  never match a node that does not show. Stylesheets do not have them.
- When nothing matches, the error names the closest id, class or name there
  is: `no node matches '#sav' (did you mean '#save'?)`.
- In command files, blank lines and lines starting with `#` are skipped (`#`
  in the middle of a line is a selector).

## Several windows

A command goes to the app's main window, or to the one it names first:
`@settings click #save`. The names are the app's (`Config.name`; `main` for the
main one, `w2`, `w3`, ... for windows it gave none), and `windows` lists them. A
reply says which windows a command opened and closed:
`"windows":["+settings"]`. What belongs to the app is the same from any window:
`clock`, `clipboard`, `record`, `quit`. The app's own commands work in every
window too: the event a command raises is the window's it was given to. A
recording names each window that is
not the main one, and a `wait` for a window that closes meanwhile fails.

## Commands

| Command | Reply fields | Does |
|---|---|---|
| `help` | `help` | The command list, with the commands the app added (`ctl help` asks the running app) |
| `tree [--controls] [--depth N] [SEL]` | `frame`, `tree` | The UI as indented text, or the subtrees of SEL's matches. `--depth N`: at most N levels below them, a node with more ending in how many are left out (`(+12)`). `--controls`: only what can be operated now, one line each with its kind, key, name, value, states and action (`row #nav-home "Home" action=Nav_Home`): a small part of the whole tree, and what `click`, `fill` and the others need |
| `diff` | `frame`, `diff` | Every change the last reply that had a `diff` told of, none summed up (see Diffs); `[]` before the first |
| `dump [SEL]` | `frame`, `size`, `nodes` | JSON: every node (or SEL's matches) with key, kind, depth, rect, classes, text, placeholder, states, caret, scroll, action. Rects are layout boxes: CSS transforms move what paints and hits, not the rect |
| `pick X Y` | `frame`, `key`, `node`, `cursor`; `cursor_image`, `cursor_hotspot` when an image cursor shows | The node at a window point, and the mouse cursor shown there (`text`, `pointer`, ...; with `cursor: url(...)`, the image's source and hotspot, `cursor` being the fallback keyword) |
| `explain [--json] SEL` | `frame`, `text`; with `--json` `explain` | Rules in cascade order with `sheet:line`, the declaration behind each property, computed values, box model. `--json` gives the same as an object instead of the text: `node` (its tree line), `rules` (`sheet`, `line`, `selector`), `declarations` (`name`, `value`, `important`, `sheet`, `line`, `selector`), `computed` (`color`, `background`, `border_width`, `border_style`, `border_color`, `opacity`, `font_family`, `font_weight`, `font_size`, `text_align`, `direction`, the flex values and the `width`/`height`/`min_*`/`max_*` lengths) and `box` (`margin`, `border`, `padding` as top, right, bottom, left; `content`, `preferred`, `content_based` as width, height) |
| `click [FLAGS] X Y` \| `click [FLAGS] SEL` | `frame`, `result`, `diff` | Press and release at a point or SEL's center (where a CSS transform puts it); `click SEL` first scrolls SEL into view, as a person would. Flags, before the target: `--button left\|right\|middle\|back\|forward` (the right button focuses as a press does and raises a Context_Menu event; the middle, back and forward ones an Aux_Click), `--mods MODS` (modifiers held, `ctrl+shift`: any of `ctrl`, `shift`, `alt`, `super`, `primary`; an Action carries them, `shift` extends a selection), `--clicks N` (1 to 3 clicks in a row: 2 is a double click, which selects a word in text and raises a Double_Click event after the second click's own) |
| `drag FROM TO` | `frame`, `result`, `diff` | Presses the left button at FROM (`SEL`, its center scrolled into view as for `click`, or `X Y`), moves to TO in steps (`SEL`'s center, `X Y`, or `--by DX DY` from FROM) and releases: a slider, a selection, a scrollbar, a resizer or a node that tracks the pointer (its Pointer_Down, Pointer_Move and Pointer_Up events, `set_track_pointer`) follows, and what a draggable node gives (`set_draggable`, its Drag_Start event) is dropped at TO, in this window. Result `dragged`, or why FROM cannot be pressed (`hidden`, `covered`) |
| `drop SEL FILE...` \| `drop X Y FILE...` \| `drop SEL --text TEXT` \| `drop X Y --text TEXT` | `frame`, `result`, `diff` | Drops files on SEL's center (or at a window point) as a file manager does (a Drop event for SEL, or the control or clickable box it is in), with their paths made absolute (in a browser: the names, with no contents); or text, as dragged from another app: an editable input, textarea or paragraph takes it at that point (focused, the text inserted there and selected, a Change event), anything else gets a Drop event with it. Result `dropped`, `hidden` or `covered` |
| `files` | `request` | The file dialog the app waits for (`{"kind": "open"\|"folder"\|"save", "many", "name", "filters"}`), or `null` |
| `files PATH...` \| `files --cancel` | `frame`, `result`, `diff` | Answers that dialog as its user would: the paths picked (made absolute; one, unless it takes many; files to open must exist), or none. No system dialog shows without a window, nor when a command made the app ask (its reply's `events` say so): this is how such a dialog is answered. Result `picked` or `cancelled` |
| `clipboard` | `clipboard` (`image`) | The clipboard's text (the system's with a window, the in-memory one without), and as `html` its formatting, if another program put some there; with an image on it, `image` is its size, `[W, H]` |
| `clipboard set TEXT` | `clipboard` | Puts TEXT on the clipboard, as copying elsewhere would (then `key primary+v` pastes it) |
| `clipboard html HTML TEXT` | `clipboard`, `html` | Puts TEXT there with its formatting, as a copy in a browser would (`clipboard_html`); without a window only |
| `clipboard image PATH` | `clipboard`, `image` | Puts the image file at PATH, or the app's image or canvas of that name, on the clipboard: `key primary+v` then raises a Paste_Image event |
| `hover SEL` | `frame`, `result`, `diff` | Move the pointer to the center of SEL's visible part (through any CSS transform), scrolling it into view first as `click` does; result `moved`, or `hidden` (nothing moved) when it has no visible box |
| `move X Y` | `frame`, `result`, `diff` | Move the pointer |
| `down [X Y]`, `up [X Y]` | `frame`, `result`, `diff` | Press / release the button (moving first) |
| `focus SEL` | `frame`, `result`, `diff` | Keyboard focus to SEL (an enabled, visible button, clickable box, input or editable paragraph), as from the keyboard (`:focus-visible`) |
| `blur` | `frame`, `result`, `diff` | Removes keyboard focus |
| `type TEXT` | `frame`, `result`, `diff` | Types TEXT into the focused input, textarea or editable paragraph (replacing its selection; cut to its max length; in a paragraph, in the style at the caret); fails when none has focus or it is read-only |
| `key KEY...` | `frame`, `result`, `diff` | Presses keys in order, as the keyboard does (see Keys); after a key that makes events for the app (a Submit, an Action, a Change) the app handles them before the next key, as with keys sent one by one, and the reply comes once, after the last |
| `fill SEL TEXT` | `frame`, `result`, `diff` | Focuses the input, textarea or editable paragraph SEL, selects its value and types TEXT over it (`""` clears it; `\n` breaks lines in a textarea or paragraph; cut to its max length); fails on a read-only field |
| `choose SEL TEXT` | `frame`, `result`, `diff` | Chooses option TEXT of the dropdown, radio group or tabs SEL (focusing the dropdown, or the radio or tab for TEXT), a Change event when it changed; on an open menu SEL, focuses its item TEXT and chooses it as Enter does (its Action event, the menus closing; an item with a submenu opens it); fails listing the options or items when none matches, and on a closed menu or a disabled item |
| `popover SEL X Y` \| `popover SEL ANCHOR [SIDE]` | `frame`, `result`, `diff` | Opens the popover or menu SEL at window point X Y (a context menu, where a right click would open it) or against the node ANCHOR on SIDE (`below`, the default, `above`, `start`, `end`), as the app's `open_popover_at`/`open_popover` do: focus moves into it; one already open moves there. Result `opened` |
| `slide SEL VALUE` | `frame`, `result`, `diff` | Focuses the slider SEL and moves it to VALUE, snapped to its step (a Change event when it moved); fails when VALUE is outside its range |
| `wheel X Y DX DY` | `frame`, `result`, `diff` | Mouse wheel at a point: the innermost scroll container under it that can move scrolls by DX DY px (DY > 0 = down); result `scrolled` or `nothing to scroll` (a notch on a `scroll-behavior: smooth` box eases over 140ms: `clock step 200` finishes it) |
| `zoom SEL FACTOR`, `zoom X Y FACTOR [DX DY]` | `frame`, `result`, `diff` | Pinches over the middle of SEL, or over a point: 2 makes it twice as large, 0.5 half; DX DY is how far the fingers moved to get there. The zoomable node there (`set_zoomable`) gets a Zoom event; result `zoomed` or `nothing to zoom` |
| `scroll SEL [ROW]` | `frame`, `result`, `diff` | Scrolls SEL into view (every clipping ancestor, the least needed); with ROW, scrolls the list SEL until its row ROW shows whole (the reply comes after the app filled the rows that came into view); result `scrolled` or `already in view`. A container with `scroll-behavior: smooth` eases there over 300ms of clock time: `clock settle` finishes it |
| `select SEL [FROM TO]` \| `select SEL FROM SEL2 TO` | `frame`, `result`, `diff` | Selects characters FROM to TO (counted in characters, from 0; FROM after TO selects backwards) of the input, textarea, editable paragraph or selectable text SEL, all of it without a range; an input, textarea or editable paragraph is focused (the caret ends at TO), text is selected as a drag would. With SEL2 the selection runs from character FROM of SEL to character TO of that text, with what lies between, as a drag from one to the other does; both may be parts of one document (`set_document_part`). Fails when SEL has no selectable text (`user-select: none`, a password field, a disabled or hidden input) or the range is outside it. Result `selected` |
| `selection` | `frame`, `selection` | What is selected: `{"node": KEY, "from": N, "to": N, "text": ...}` (with `"to_node": KEY` when it ends in another text) for the focused input (a caret alone has `from` = `to` and an empty `text`) or else the node with selected text; `null` when nothing is. `from` is where the selection started and `to` where it ends; a password field's text is its mask |
| `check [--target PX] [--contrast RATIO] [SEL]` | `frame`, `issues` | Usability problems in the window (or SEL's subtrees); fails listing them, so a command file stops (see Usability checks). The failure reply has `error` (the text, one problem per line) and `issues`: one object per problem with `rule` (the name in the table below), `node` (its tree line), `selector` (its key, which `click` and `expect` take), `message` and `rect` (`[x, y, w, h]`); success replies `"issues":[]` |
| `screenshot NAME [SEL] [--labels]` | `frame`, `size`, `png`, `layout` | Writes `NAME.png` (window, or SEL's box) and `NAME.json` (as `dump`) under the out dir (default `screenshots/`; under `run` it is `screenshots/<FILE stem>`, or `screenshots/stdin` for piped commands); an absolute NAME is used as is. `--labels` outlines every visible button and input and tags it with its key (`#id` or path), the selector that reaches it; disabled ones in grey |
| `expect [FLAGS] SEL [TEXT]` | `frame`, `node` (`count` with `--count`) | Fails unless SEL matches and (with TEXT) its first match shows exactly TEXT (a password field shows a `•` per character; a paragraph its spans' text too). Flags, before SEL: `--not` (the opposite: fails when everything given holds; no match at all passes), `--count N` (SEL matches exactly N nodes, N may be 0; takes no TEXT or `--state`), `--state STATE` (the first match has the state: `focus` (or `focused`), `hover`, `active`, `checked`, `indeterminate`, `disabled`, `open`, `hidden`, `clipped`, `read-only`, `broken`, `animating`: the names `tree` and diffs use). Failures say what was found: `'.item' matches 3 nodes, expected 2`, `#save is not focus (states: hover)`, `#in shows "a", expected "b"`, `expected not: #off is disabled` |
| `wait [--timeout SECONDS] [FLAGS] SEL [TEXT]` | `frame`, `result`, `diff`, `node` (`count` with `--count`) | Replies once what `expect` with the same arguments checks holds: `met`, with what changed since the command came. For what the app finishes later on its own (a thread that reports with `gler.post`, a timer). Fails after SECONDS of real time (default 5, at most 3600) saying what was found instead, with the `diff` so far; an invalid selector fails at once. See Waiting |
| `css` | `sheets` | Stylesheet names and error counts |
| `css NAME PATH` | `frame`, `errors` | Adds or replaces stylesheet NAME from a file (a regular file of at most 16 MiB); replies with its errors |
| `css NAME` | `frame` | Removes stylesheet NAME |
| `errors` | `errors` | Every stylesheet error, including `var()` errors |
| `size W H` | `frame`, `size` | Resizes the window (positive, at most 16384 px a side: `gler.MAX_WINDOW_SIDE`) |
| `window close` | `frame`, `result`, `diff` | Asks the app to close the window, as its close button and the system do (a Close_Request event). Result `closing` (the app ends, as after `quit`), or `refused` when the app keeps it open (`refuse_close`, by this window or by one that would close with it), with what it shows instead in `diff` |
| `window hide` \| `window show` \| `window fullscreen [on\|off]` \| `window maximized [on\|off]` | `frame`, `result`, `diff` | What the app or its user can do with the window (`hide_window`, `set_window_fullscreen`, ...). Without a window it takes effect at once: the state, `@media (display-mode: fullscreen)`, not the size |
| `windows` | `windows` | The app's open windows, the main one first: `name`, `title`, `size`, `fullscreen`, `maximized`, `hidden`; on a phone also `scale` and `place`, the px of the screen left and above it that are the system's, and `gpu`, whether the GPU draws |
| `window focus` \| `window blur` | `frame`, `result`, `diff` | Tells the app that the window took the keyboard's focus, or lost it (Window_Focus, Window_Blur), as going to another window and back does |
| `media` | `frame`, `width`, `height`, `resolution`, one field per discrete media feature (`prefers-color-scheme`, `hover`, ...), `emulated` | What `@media` queries read now |
| `media FEATURE VALUE` | as `media` | Emulates a preference, like devtools: `prefers-color-scheme` light/dark, `prefers-reduced-motion` and `prefers-reduced-transparency` no-preference/reduce, `prefers-contrast` no-preference/more/less/custom, `forced-colors` none/active, `hover` none/hover, `pointer` none/coarse/fine; VALUE `auto` returns to the system's. Matching rules restyle at once |
| `matches QUERY` | `matches` | Whether a media query list (`(prefers-color-scheme: dark) and (min-width: 600px)`) matches now |
| `perf` | `frame`, `perf` | Where the time of updates and frames went since the last reset, and what the frames did (see Profiling) |
| `perf reset` | `frame` | Starts the times and counters over |
| `perf frames on [SCALE]` \| `perf frames off` | `frame` | Without a window: the frame the commands before changed is drawn before the next command runs (and before a `--headless` app waits), as a window shows it, doing a window frame's CPU side at SCALE px per CSS px (default 1), so `perf` times its paint, damage and encode stages; the updates a command makes on its way (a click's hover, press and release) are not drawn each, as a window does not draw them; `on` first draws the current frame. Off by default; fails in an app with a window (its frames are timed anyway) |
| `quit` | | Ends the app: `gler.wait` returns false, `gler.loop` returns (on the web, the page stops drawing). The app is not asked; `window close` asks it |
| `record FILE` | `recording`, `active`, `commands` | Records input as a commands file (see Recording); `ctl` sends FILE as an absolute path |
| `record stop` | `recording`, `active`, `commands` | Stops recording; `record` alone tells whether it is on (fails when not). Fails when the file could not be written or closed completely (a full disk), with the path and how many whole lines made it; `commands` counts only lines that were written |
| `clock` | `clock`, `paused`, `transitions`, `animations` | The UI clock in ms, whether it is paused and how many CSS transitions and animations run |
| `clock pause` \| `clock run` | `clock`, `paused`, `transitions`, `animations` | Stops the clock / lets it follow real time again from where it stands |
| `clock step MS` | `clock`, `paused`, `transitions`, `animations` | Pauses the clock and moves it forward MS ms; app timers that came due fire, and the app handles them before the next command |
| `clock settle` | `clock`, `paused`, `transitions`, `animations` | Pauses the clock and moves it to the end of every running transition and finite animation (endless ones keep going) |

### Usability checks

`check` reports what a person would hit but a tree or screenshot hides:

| Problem | When |
|---|---|
| `covered` | Another node is on top of an enabled button's or input's visible center (a click there presses the other node) |
| `small-target` | An enabled button or input is smaller than 24×24 px (WCAG 2.5.8; `--target PX`) |
| `too-deep` | An app nested boxes deeper than 200 levels: what is deeper sits beside its parent, not in it (the last such node) |
| `cut-off` | The text of a text, button, option, tab, checkbox, toggle, radio or dropdown is larger than the room its content box leaves it (after an indicator); text in a box that scrolls on that axis (`overflow: auto` or `scroll`) is not |
| `off-window` | A node sticks out of the window and no scroll container can bring it into view |
| `low-contrast` | Text contrast below 4.5:1, or 3:1 for large text (24 px, or 18.66 px bold) (WCAG AA; `--contrast RATIO` sets the normal-text ratio, large text scales with it). Colors are composited: backgrounds from the window (white) down, `opacity`, then the text color |

Disabled controls are exempt from `covered`, `small-target` and
`low-contrast`, as in WCAG. Content scrolled out of view is not a problem.

Boxes are checked where they are drawn: through CSS transforms (a
`translate` out of the window is `off-window`, a `scale` that shrinks a
button is `small-target`), and a `position: fixed` or `absolute` box is not
excused by a scroll container it is only written in. A node with
`visibility: hidden` is skipped (its visible children are not). `covered`
also reports a node whose center lies under a scrollbar. The contrast of an
empty input's placeholder uses its `::placeholder` color.
While a dialog is open everything outside the topmost one (except the window
title bar) is inert, so `check` audits the dialog only: the nodes behind it
are neither reported as `covered` nor checked at all (close the dialog to
check them).
Apps can run the same checks: `gler.check_usability(ui, node, options)`.

### Click results

`clicked`, `disabled` (the target is disabled: no event), `hidden` (no visible
box, or the update before the click removed it, as a refreshed list's rows
are: nothing is pressed, its slot may already hold another node) or `covered` (another node, or a shown scrollbar, is on top of its
center; nothing is pressed). A press on a scrollbar drags its thumb or pages
(nothing else is pressed, focus stays).
Clicking a button or input focuses it (clicking inside a clickable box
focuses the box); clicking anything else removes focus.

### Keys

`key` takes names like `enter`, `tab`, `escape`, `backspace`, `delete`,
`space`, `left`, `right`, `up`, `down`, `home`, `end`, `pageup`, `pagedown`,
`a`–`z`, `0`–`9`, `f1`–`f12`, `minus`, `equals`, `comma`, `period`, `slash`,
`semicolon`, `quote`, `backquote`, `bracketleft`, `bracketright`,
`backslash`, `menu` (the context menu key), joined to modifiers with `+`: `ctrl`, `shift`, `alt`, `super`
(`cmd`), and `primary` (Cmd on macOS, Ctrl elsewhere: use it for portable
shortcuts like `primary+a`). Each key goes where a real key press goes:

- The focused input edits: `left`/`right` (with `shift` to select, `ctrl`
  — Option on macOS — by word), `home`/`end`, `backspace`/`delete` (by word
  with `ctrl`), `primary+a` select all, `primary+c`/`x`/`v` copy, cut,
  paste, `primary+z` undo, `primary+shift+z` (or `ctrl+y`) redo, `enter`
  submits. Carets move and delete by grapheme cluster: `e` plus a combining
  accent, or an emoji with its skin tone, is one step; `backspace` takes
  such an accent (a Thai or Hindi vowel sign) alone, an emoji whole. A line
  break is a step of its own by word. A printable key
  types its character (US layout); prefer `type` for text.
- Linux and Windows also have `ctrl+insert`, `shift+insert` and
  `shift+delete` (copy, paste, cut), and `ctrl+shift+backspace`/`delete`
  (to the line's start and end); on Windows `ctrl+right` goes to the next
  word's start, elsewhere to a word's end. On macOS `cmd+left`/`right` go to
  the line's ends, `cmd+up`/`down` to the text's, `cmd+backspace`/`delete`
  delete to the line's ends, and `ctrl` with `a`, `e`, `b`, `f`, `p`, `n`,
  `h`, `d` and `k` edits as in Emacs.
- A focused textarea edits the same way, plus: `up`/`down` move a line
  (keeping the caret's x), `pageup`/`pagedown` a view's lines (on macOS they
  scroll, the caret stays), `home`/`end` go to the ends of the visual line,
  `primary+home`/`primary+end` to the ends of the text, `enter` inserts a
  line break and `primary+enter` submits. `type` and `fill` keep `\n` in a
  textarea (`fill #notes "one\ntwo"`) and make it a space in an input.
- A focused editable paragraph (`para(editable = true)`: rich text in
  spans) edits as a textarea across its spans, except: `enter` submits and
  `shift+enter` breaks the line; `backspace` at its start, `delete` at its
  end and `up`/`down` past its first and last line reach the app as keys
  (the app joins, splits or leaves paragraphs); `primary+b` and the like
  are the app's shortcuts. Typed text takes the style before the caret.
  In `tree` it shows its spans' text, its spans as children, and `caret=N`
  or `selection=A-B` in that text; `expect #ed "..."` reads that text,
  `expect "#ed span:last-child" "..."` a span's.
- `tab` / `shift+tab` move focus through buttons and fields in tree order;
  tabbing into an input selects its value.
- `enter` or `space` presses the focused button or clickable box (its
  Action event carries the key in `ev.key`); `space` flips the focused
  checkbox or toggle (as does `click`; a Change event either way).
- On a focused dropdown: `space`, `enter` or `alt+down` opens it; while
  open, `up`/`down`/`home`/`end` move the highlight, `enter`/`space`
  chooses, `escape`/`tab` closes; while closed, `up`/`down`/`home`/`end`
  change its value. `click` on it opens the popup, which shows in `tree`
  (`#lang/col[0]/option[2]` is its third option, clickable); a click
  elsewhere closes it.
- On a focused slider: `left`/`down` and `right`/`up` (in right-to-left text
  `right`/`down` and `left`/`up`) move one step,
  `pagedown`/`pageup` a tenth of the range, `home`/`end` to the ends (a
  Change event each time it moves). Its value is its text in `tree`
  (`slider #vol "40" min=0 max=100 step=1`), so `expect #vol 40` works.
  Apps move the range with `gler.set_slider_range(ui, node, min, max)`.
- On a focused radio: arrows move to the previous or next radio of its
  group (wrapping, skipping disabled ones) and choose it; `space` chooses
  the focused one. On a focused tab: `left`/`right` do the same (`up`/`down`
  in a tab list laid out as a column),
  `home`/`end` go to the first or last tab, `enter`/`space` choose. A
  group is one `tab` stop: its chosen item.
- Typing on a focused dropdown (or in an open menu)
  finds an option (an item) by type-ahead: the next one starting with what
  was typed, case ignored; the same letter again goes on to the next one
  starting with it. What is typed within a second of clock time makes one
  prefix (`key d e` finds "Deutsch", `key n e w space y` "New York"); without a window the clock is paused,
  so `clock step 1000` starts a new search. Closed, the dropdown chooses
  the option (a Change event); open, its highlight moves there.
  `pageup`/`pagedown` move an open dropdown's highlight by the options its
  popup shows.
- In an open menu (`menu #actions open` in `tree`; the app opens it, or
  `popover SEL X Y`): the menu has focus, `down`/`up` move it through the
  items that can take it (wrapping, past separators and disabled items),
  `home`/`end` to the first and last, `enter` or `space` choose the focused
  item (its Action event; the menus close and focus goes back where it was
  before they opened), `right` (`left` in right-to-left text) or `enter`
  opens an item's submenu and focuses its first item, `left` closes the
  submenu, `escape` closes the top menu, `tab` closes the menus and moves
  focus on. `hover` on an item focuses it and opens its submenu; `click`
  chooses it.
- In an open popover, `tab` moves through its controls, then on to what follows
  the node it opened against (`shift+tab` back to that node); `escape` closes it
  and gives focus back to where it was, while a `click` outside it (but
  not on its anchor) or focus moving out of it closes it and leaves focus
  where it went. Each of these is a Close event for the app.
- With nothing focused, `tab` goes on from where the focus was (its node went,
  was hidden or disabled), or from what was pressed last.
- While a dialog is open (`dialog #confirm open` in `tree`), `escape`
  closes it (the app gets a Close event) and focus returns to where it was;
  `tab` cycles through the dialog's controls only. Clicks on anything
  behind it reply `covered`, and `focus` refuses those nodes.
- `menu` or `shift+f10` asks for the focused node's context menu (the
  window's with nothing focused): a Context_Menu event at its middle. When the
  app opens no menu for a field's (as for a right click on it), Gler's shows,
  `menu #window-edit`: `click "#window-edit menu-item:text(Paste)"`.
- `pageup`/`pagedown` scroll the container around the focused node (a
  textarea takes them itself); with
  nothing focused (or when it is in none that scrolls) the one around where the
  focus was or the last press, else the largest one that shows. With nothing focused `up`,
  `down`, `home` and `end` scroll it too.
- Anything else, and a scrolling key with nothing left to scroll, reaches
  the app as a Key event (shortcuts, `escape`).

A password field (`gler.input(password = true)`) shows a `•` per character
(grapheme) in `tree`, `dump`, screenshots and to `expect`; `primary+c` and
`primary+x` do nothing in it, and word moves go to its ends. A read-only
field (`read_only = true`, `tree` state `read-only`) takes focus, selects
and copies, but no typing, paste, cut or deletion; printable keys reach the
app as Key events. A field with a max length (`max_length = N`) takes what
fits of typed, pasted and filled text.

Without a window, copy and paste use an in-memory clipboard, so runs never
touch your system clipboard and stay deterministic.

### Virtual lists

A `list` holds nodes only for the rows in view (and 3 more each side), so
`tree` shows those: `list #log count=10000 rows=488-503`, each row with its
index (`row #log/row[0] .list-row index=488`). Keys of rows are positions
among the rows that exist, so they change as the list scrolls; find a row
by its content or index instead. To reach any row, `scroll #log 5000`
(the row shows whole; the reply comes once the app filled the new rows),
then select inside it (`click "#log .list-row:last-child button"`). The
wheel and `pageup`/`pagedown` scroll it like any scroll container. A row
that holds focus is kept when it scrolls out (`tree` shows `pinned=N`).

### Spans and links

A paragraph's spans and links show in `tree` under it, each with its text
(`text #p ""`, then `span #s "Read "`, `link #l "count it" action=Open
[x,y wxh]`; a span's rect bounds its boxes on the lines it is on). `click
SEL` on a link presses the center of its first box that shows (a wrapped
link's bounds hold other text) and reports its action; on a plain span it
presses the paragraph's text (starting no action). `focus SEL` and `key
enter` activate a link too; `expect SEL TEXT` reads a span's text. `check`
does not report a link as a small target (it is as tall as its text, as
WCAG's inline exception has it).

### Clickable boxes

`gler.clickable(desc, on_click, data = 0, label = "")` makes a `col` or `row` act as a
button holding other content (an HTML `<button>` with a layout): a track
row, a card. It shows as itself with its action in `tree`
(`row #track-3 .track action=Play [...]`), and `click SEL` (on it or
anything inside), `focus SEL` and `key enter` / `key space` press it, as a
person would. The app gets an Action event with `ev.node` the box;
keyboard presses also set `ev.key` (`.Enter`, `.Space`; `.None` for a
click), so an app can keep Space for a shortcut of its own.

```odin
gler.clickable(gler.row(id = "track-3", class = "track", children = {
	gler.text("Song"), gler.text("Artist"),
	gler.button("♥", Msg.Like), // keeps its own clicks
}), Msg.Play, data = 3) // ev.action.data == 3
```

It is a tab stop with `:hover`, `:active` and `:focus-visible` (the UA
sheet outlines it), shows the pointer cursor (unless CSS sets `cursor`),
and `check` and labeled screenshots treat it as a control. A button, input
or other control inside keeps its own clicks, and a press on its text
starts no selection. `set_disabled` stops it (`click` replies `disabled`).
Assistive technology sees a button named `label`, else by its shown
descendants' text; its Activate action presses the box itself.

`gler.clickable(gler.list(...), Msg.Pick)` makes every row of a virtual list a
clickable box: the Action event's node is the row (`ev.node`, as for Fill)
and `ev.action.data` its index, so the app needs no clickable inside the
rows it fills. The list is one Tab stop: on a row `up`, `down`, `home`, `end`,
`pageup` and `pagedown` move the focus to another one (a Focus event, whose
node `gler.list_row` gives the index of), `tab` goes to the row's own controls,
then out of the list. (To assistive technology the row stays a list item.)

### The app's own commands

`gler.add_command(ui, name, help, msg)` adds a command for what the UI has no
button for, or takes many steps: export a file, load a fixture, read the
app's state. It arrives as an Action event carrying `msg`, as a button's
click would, and its reply comes once the app handled it, with the `diff`
and `events` of any input command:

```odin
gler.add_command(ui, "export", "PATH: write the document to PATH", Msg.Export)
// in the event handler:
case .Export:
	args := gler.command_args(ev) // the words after the name, quotes taken off
	if len(args) != 1 do gler.fail_command(ui, "usage: export PATH")
	else do gler.reply_command(ui, fmt.tprintf("%d bytes", export(app, args[0])))
```

```text
$ ./build/app ctl export /tmp/a.md
done (frame 12)
1204 bytes
  #status text "" → "Exported"
```

`reply` in the JSON is the text given to `reply_command`; `fail_command`
makes the reply a failure, which stops a commands file. `help` lists the
command, a recording holds it as sent, and `owner = node` makes it a
widget's own: its handler gets it, and it goes with the node. A command that
starts work ending later replies at once; `wait` for what it shows. Paths are
the app's to read: relative ones mean its directory, not `ctl`'s.

### File dialogs and links

`gler.pick_files(ui, msg, filters, many)`, `gler.pick_folder(ui, msg)` and
`gler.pick_save_file(ui, msg, name)` open the system's dialog; its answer is an
Action event carrying `msg`, with the files in `ev.files` (none when
cancelled; `ev.text` says why when it could not show). `gler.read_file`
reads one, `gler.write_file` writes to the one `pick_save_file` gave (in a
browser: a download; there are no folders to pick there). An agent answers
with `files`:

```text
$ ./build/app ctl click '#open'
clicked (frame 4)
  no visible change
  event: #open Action Open
  event: file dialog (open): answer with `files PATH` or `files --cancel`
$ ./build/app ctl files notes.md
picked (frame 5)
  #title text "Untitled" → "notes.md"
```

`gler.open_url(ui, url)` opens a link in the user's browser; without a window
nothing opens, and the reply's `events` show the address.

### Timers

`gler.every(ui, interval_ms, msg)` and `gler.after(ui, delay_ms, msg)` start a
repeating or one-shot timer on the UI clock (see Time); `gler.stop_timer(ui,
timer)` stops it (0, or a finished timer, is fine) and `gler.is_timer_active(ui,
timer)` tells whether it will fire again. Each firing reaches the
app as an Action event carrying `msg`, the timer's `data` (`data = n` when
it was started: `ev.action.data`, as a button's) and the timer
(`ev.timer`), with `ev.node` the zero Node. Stopping a timer also cancels its firing that is
already in the batch being handled, like a browser's `clearTimeout`: the
event stays in the batch as an empty Action (`gler.action` decodes nothing). A
timer fires at most once per wake-up: after a late wake-up or a long `clock
step` the app gets one event, not the missed ones, so work out elapsed
time from `gler.clock_ms(ui)` rather than by counting ticks. A repeating
timer keeps its rhythm when on time and counts its next interval from now
when late. Without a window the clock is paused, so timers fire only when
a commands file or `ctl` steps it: `clock step 1000` fires what came due,
and the app handles those events before the next command runs, so the
next `expect` or `tree` sees what it did.

### Waiting

An input command's reply comes after the app handled its events, so
`expect` right after it is enough for whatever the app does at once. What
it finishes later (a download, a file scan) needs `wait`:

```text
$ ./build/app ctl click '#load'
$ ./build/app ctl wait '#status' 'Loaded'
met (frame 9)
  #status text "Loading…" → "Loaded"
$ ./build/app ctl wait --timeout 60 --not .spinner
```

Its time is real time, whatever the UI clock does. A paused clock (no
window) fires no timers and moves no transitions while a `wait` runs: step
it with `clock step`, or let it run with `clock run` first. A `wait` holds
back only the later commands of its own client or file; other clients' run
meanwhile, so one can do what another waits for. When the app quits first,
the `wait` fails. `ctl` adds the command's SECONDS to its own `--timeout`.
In a browser `gler.run("wait ...")` fails unless the condition holds
already, as the page cannot go on before the call returns: ask again with
`expect` from a timer.

### Background work

Only the main thread may touch the UI. Another thread reports what it did
with `gler.post(ui, msg)` or `gler.post(ui, msg, data)`: an Action event with
no node, handed to the app like a button's (`gler.action(ev, Msg)`,
`ev.action.data`), waking it if it sleeps. One thread's posts arrive in the
order it made them. End such threads before the UI goes (`gler.loop`'s
`on_quit`, a widget's `on_remove`).

`gler.post`, `gler.every` and `gler.after` take an `owner` node: the event is then
about that node, so a widget (`gler.widget`, `gler/widget.odin`) gets what
its own threads and timers report, and nothing comes once the node is gone.
A command's reply shows what widgets did as it does what the app did.

### Tooltips

A node with a tooltip shows it in `tree` (`button #save "Save"
tooltip="Save the file"`). To see it as a person would, rest the pointer
on it: `hover #save`, then `clock step 500` (without a window the clock is
paused, so the delay passes only when you step it). The tooltip appears as
the window's last child, `tooltip "Save the file"`, and `screenshot`
captures it. A click, key or wheel hides it. Keyboard focus shows it too:
`focus #save` (or `key tab` onto it), then `clock step 500`; it goes when
focus moves on, and `key escape` hides it and does nothing else.

### Diffs

A reply's `diff` says what a person would notice, in as few lines as that
takes. One line for each node that changed, all of it on that line:

```text
#play +focus +.playing -.paused
#count text "0" → "1"
#rows scroll 0,0 → 0,640
#name text "…end of the ol…" → "…end of the li…" (1204 → 1205 chars)
```

- `+state` / `-state`: `hidden`, `clipped`, `disabled`, `hover`, `active`,
  `focus`, `checked`, `indeterminate`, `broken`, `animating`, `open`. `+.name` / `-.name` are
  classes. `hover` and `active` are on the deepest node only.
- `text "a" → "b"`; of a text over 80 bytes only the part that differs, with
  both lengths. An image's source is its `text` here.
- `<key> +hidden (300 nodes)`, `removed <key> (300 nodes)`: a subtree that
  went is one line; more than 3 siblings that went are one together
  (`removed 12 × row from #songs (108 nodes)`).
- `added <node line> (300 nodes)`, `<key> -hidden (300 nodes)`: a subtree
  that came. Under it, indented, is what can be operated (with the key to
  click it by), has an id or says something; plain texts follow what holds
  them on its line. A long text is cut (`"The first words…" (900 chars)`).
  After about 1000 bytes of one subtree and 2400 of a reply, and for what is
  out of view, there is `… 120 more nodes (tree #songs)`: that command
  shows them.
- `nodes moved or resized: 37`, `nodes +clipped: 8`, `nodes +animating: 5`:
  nodes with no other change, by name when there are 3 or fewer
  (`<key> rect [x,y wxh] → [...]`). `hidden nodes changed: 4`: in a subtree
  that shows neither before nor after. `… 60 more nodes changed`: past the
  first 40.

`<key>` is `#id`, or a path such as `#list/row[2]` for nodes without an id.
Scrolling is one `scroll` line: nodes that only moved because an ancestor
scrolled are not in `nodes moved`. A virtual list's row that shows another
item is a new row. Caret and selection moves are not diffed; `tree` shows
them.

`diff` has the rest: the last reply's lines when they summed nothing up, else
every change on a line of its own (`<key> class "a" → "a b"`, `<key> rect ...`
for each node that moved, `added <node line>` for each new one), as
`diff_snapshots` gives an app.

An image's line in `tree` shows its source (`image #logo src="logo.png"
[...]`) and `broken` when it could not be loaded (it is then 0×0).

### Scrolling in `tree`

A scroll container shows `scroll=X,Y/MAX_X,MAX_Y` (offset and how far it can
go); a node scrolled out of view, or outside the window, is `clipped`
(where it shows, through its transforms, as `click` finds it: one a
transform moves into the window is not, one moved out is). Rects
are always in window coordinates. Apps scroll a container themselves with
`gler.scroll_to(ui, node, offset)` (px from its content's start, clamped;
`gler.scroll_offset` reads it), a textarea's text too.

### Inputs and selections in `tree`

```text
input #entry "Ship it" placeholder="What needs doing?" focus selection=0-4 [24,70 307x35]
text #title "Todo" role=heading level=1 selection=0-2 [24,24 372x34]
```

An input or textarea shows its value (a textarea's `\n` as `\n`), then the
placeholder; the focused one adds `caret=N` or `selection=A-B`, counted in
characters. A text node with selected text shows `selection=A-B`; select
with the mouse commands (`down X Y`, `move X Y`, `up`), and `key primary+c`
copies it.

### Accessibility in `tree`

What the app said about a node for assistive technology follows its text
(after a slider's or list's own detail): the role it gave, when the node
took it (`role=heading`, `role=navigation`, `role=tree-item`; a clickable
box given a heading's stays a button and shows none), a progress bar's
`value=40 min=0 max=100` or `indeterminate`, `level=N`, `expanded` or
`collapsed` (`set_expanded`), `selected` (`set_row_selected`):

```text
col #files role=tree [0,0 300x200]
  row #src role=tree-item level=1 expanded selected [0,0 300x24]
row #upload role=progress-bar value=40 min=0 max=100 [0,210 300x8]
```

These are not diffed (`tree` shows them; `dump` has them in `info`).

### Recording

`record FILE` turns what happens next into a commands file that `APP run
FILE` replays: what a person does in the window, input through the public
input procs, and input commands from `ctl` or a file (as sent; the input a
command causes is not recorded twice). The file starts with `size W H`.

| Input | Recorded as |
|---|---|
| Click on a button, clickable box or input | `click "KEY"`, by node key, so replays survive layout changes, when a click at its center does the same: the press was at the center, or where it was does not matter (not a slider's value or the caret in an input that has text) and the center has the same thing to act on (not a button inside a clickable box) |
| Typing into an empty input just clicked on | `fill "KEY" "TEXT"` (the click and the text in one line) |
| Clicking an option of an open dropdown, a radio or a tab | `choose "KEY" "TEXT"`, KEY being the dropdown, radio group or tabs and TEXT the option (the click that opened the dropdown is part of it); only where TEXT names the option, else the raw click |
| Pressing, dragging or releasing a slider | `slide "KEY" VALUE`, the value the slider ended at |
| Dragging a selection inside an input, textarea or selectable text | `select "KEY" FROM TO`, in characters (not for a password field) |
| Pasting (Ctrl+V) into an input | `clipboard set "TEXT"` before the key, unless a copy or `clipboard set` in the recording left that text there (a replay starts with an empty in-memory clipboard); a paste that goes to the app because it has lines or formatting, into a paragraph of a document, is the same (`clipboard html` for the latter); copying is its key (`key ctrl+c`), and a paste into a password field is left out as typed text is |
| Files dropped on the window | `drop "KEY" "PATH"...` on the node that got them, or `drop X Y "PATH"...` at the point when that node's center would lead elsewhere |
| Other click (also on a node that tracks the pointer) | `click X Y` |
| Clicks in a row at one place (a double click), modifier clicks | `click --clicks N ...`, `click --mods MODS ...` (a click is written once the next input shows it is not part of a run) |
| Right, middle, back or forward button | `click --button B X Y` (at the press) |
| Press, move more than 3 px, release | `down X Y` + `up X Y` (drag selection) |
| Typed text | `type "TEXT"` (one line per run of typing; text typed into a password field is left out) |
| Other keys | `key KEY...` (one line per run of keys); a printable key typed into an input is recorded only as text |
| Wheel | `wheel X Y DX DY` (steps at one point in one direction summed: they scroll as their sum does; a step back starts a new line) |
| Pinch, wheel with Primary held, over a zoomable node | `zoom X Y FACTOR [DX DY]` (steps at one point multiplied) |
| Window resize | `size W H` |
| Closing a window with its close button | `window close` (not for a window that was open before the recording and is not used in it) |

A recording is made in the app's space, as `APP run` (which has no title
bar) replays it: in a window with Gler's title bar, points move up by the
bar's height, the size leaves the bar out, presses on the bar are not
recorded, and key paths do not count the bar among their siblings (so
`window/row[0]` is the app's first row in a window too). Input commands are
recorded as sent.

Not recorded: hover-only pointer moves, a key press that types a character
Gler has no key name for while no field has the focus (`ö` as a shortcut), IME compositions in progress (the
committed text is), what is typed or pasted into a password field, text
dropped on the window (a `drop` command is recorded as sent).
Apps can record too: `gler.start_recording(ui, path)`, `gler.stop_recording(ui)`.

### Time

The UI has its own clock; caret blinking, CSS transitions, CSS
animations and app timers read it. With a window it follows real time; without one
(`--headless`, `run FILE`, tests) it starts paused at 0, so the caret is
always in its visible phase and screenshots repeat exactly. An app that
should do real-time work only on screen (play audio, poll a device) asks
`gler.is_window_open(ui)`. In a window,
`clock pause` freezes the blink where it is and each `clock step 500` flips
it. Typing or moving the caret (or the IME's cursor in a composition)
restarts the blink with the caret on.

On a paused clock a transition waits at its start: `hover #b` then
`screenshot` shows the old color. `clock step 75` shows it 75 ms in;
`clock settle` jumps to the end of every running transition and finite
animation. Nodes with transitions or animations running (not paused or
over) show `animating` in `tree` (and `+animating` / `-animating` in diffs).

### Frames

Every reply that describes the UI carries `frame`. The frame advances
whenever style, layout or paint is recomputed.

### Profiling: `perf`

Every app times its own work, always (a few clock reads per update and
frame, nothing else), and `perf` reports it since the app started or the
last `perf reset`:

```text
$ printf 'perf frames on 1.8\nclick #nav-library\nperf\n' | ./build/music run
...
{"ok":true,"frame":5,"perf":{"since_ms":34.5,"frames_from":"windowless","scale":1.8,
 "stages":{"update":{"calls":5,"avg_us":3597.99,"max_us":7052.84,"last_us":2493.28},
  "style":{"calls":5,"avg_us":2602.36,"max_us":3909.58,"last_us":1752.46},...},
 "counters":{"frames":5,"presented":2,"skipped":0,"partial":0,"drawn_px":5132160,"cascades":581},
 "memory":{"peak_kib":41208,"gpu_kib":0},
 "startup":{"fonts_us":3712.4,"stylesheet_us":1520.9,"window_us":0.0,"gpu_us":0.0,"first_frame_us":31620.5},
 "gauges":{"nodes":467,"draw_cmds":916,"gpu_instances":759,...}}}
```

(The reply is one line; it is broken here to fit.)

- `stages`: for each stage, how many times it ran (`calls`) and its average,
  longest and last run in µs. `update` is a whole `update` that changed the
  frame; inside it `style` (styles recomputed, with generated content),
  `layout` (layout, with the rows virtual lists add as they scroll), `scroll`
  (a scroll alone, boxes moved without a layout). A window frame:
  `paint` (the draw list), `damage` (what changed since the frame on screen),
  `encode` (the GPU instances and commands; in a browser without WebGPU,
  rasterizing the frame on the CPU), `wait` (for the window's
  previous frame still on the GPU; not in a browser, which paces frames
  itself) and `submit` (handing the frame to the GPU and the screen; on the
  CPU, copying it to the canvas). In a browser, `gler.run("perf")` replies
  the same.
- `counters`: `frames` (updates that changed the frame), `presented` (frames
  drawn), `skipped` (frames that drew the same as the one on screen: nothing
  to draw), `partial` (frames drawn again only where they changed),
  `drawn_px` (the px those frames drew), `cascades` (style cascades run).
- `memory`: `peak_kib`, the most memory the app has had resident since it
  started (Linux: the process's `VmHWM`; in a browser, the size of the wasm
  memory, which only grows; 0 where Gler cannot tell), and `gpu_kib`, the
  GPU memory the process holds now: on Linux the `drm-total-*` lines the
  kernel's GPU driver reports for each client the process has open in
  `/proc/self/fdinfo` (i915, xe, amdgpu and others; textures, buffers and the
  driver's own pools, the window's swapchain included), 0 without a GPU
  open (no window), where the driver does not report it (NVIDIA's) and on
  other platforms. `perf reset` resets neither.
- `startup`: how the app started, in µs from `create`, never reset:
  `fonts_us` (the bundled faces and their shapers), `stylesheet_us` (the
  user-agent stylesheet), `window_us` (opening the window, the GPU included;
  0 without one), `gpu_us` (the GPU's adapter, device, surface and
  pipelines; 0 without a window; in a browser, from asking for them, which
  waits for the page to know whether it has WebGPU, to the pipelines, or
  to choosing the CPU) and `first_frame_us` (from `create` to the first frame
  drawn, the app's own setup and `mount` included; 0 before one).
- `gauges`, as things stand now: live `nodes`, the last frame's `draw_cmds`
  and `gpu_instances`, laid-out text `lines`, and the text caches (`shapes`,
  `text_breaks`, `text_break_bytes`, `glyphs`, `glyph_bytes`, `color_glyphs`,
  `color_glyph_bytes`) and `images`.
- `frames_from`: `window`, `windowless` (`perf frames on`) or `none` (no
  frame stages run: an app without a window draws nothing), and `scale`, the
  px per CSS px those frames have.

Times are wall clock: they vary from run to run and machine to machine,
while the counters and gauges of a run without a window are the same every
time. To compare changes, time a fixed commands file without a window:
`perf frames on 1.8` first, then each scenario followed by `perf` and `perf
reset`, as `examples/music/bench.txt` does (`make bench` prints it as a
table).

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
(`stdin:LINE` for piped commands) and stops the app with status 1; programs
and tests read it with `gler.run_failure(ui)`.

Runs without a window are deterministic: bundled fonts, CPU rasterizer, no
wall clock.

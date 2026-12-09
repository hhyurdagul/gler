# Skald agent protocol

Every Skald app listens on a local socket so agents (and the `skald` CLI) can
inspect and drive it. Requests and replies are single lines of JSON
(newline-delimited). Protocol version: `1`.

## Transport

- Unix domain socket (Linux, macOS, BSD). Windows and web transports come with
  their backends.
- Path: `Config.socket_path`, else `$SKALD_SOCKET`, else
  `<$XDG_RUNTIME_DIR | $TMPDIR | /tmp>/skald/<program>-<pid>.sock`.
  The app prints it to stderr on start (`skald: agent socket ...`).
- Disable with `Config.no_socket`.
- Any number of clients; requests from one client are answered in order.

## Requests and replies

```text
→ {"id": 1, "m": "<method>", ...params}
← {"id": 1, "ok": <result>}
← {"id": 1, "error": "<message>"}
```

`id` is echoed back (0 when missing or the line is not valid JSON).

Every result that describes the UI carries `frame`, the frame number it
reflects. The frame advances whenever style, layout or paint is recomputed.

## Targets

`target` is a node id, with or without `#` (`"#save"` or `"save"`). For
`screenshot`, an empty target or `"window"` means the whole window. Unknown
ids are errors: `no node with id 'x'`.

## Methods

### `hello`
```text
→ {"id":1,"m":"hello"}
← {"id":1,"ok":{"name":"Counter","protocol":1,"frame":3,"size":[360,220],"methods":"hello, snapshot, ..."}}
```

### `snapshot`
The UI as an indented text tree: kind, `#id`, `.classes`, quoted text,
states (`hidden`, `disabled`, `hover`, `active`, `focus`), `action=Name`
for buttons, and the rounded border box `[x,y wxh]`. `hover`/`active` are shown
only on the deepest node (CSS also applies them to ancestors).
```text
→ {"id":2,"m":"snapshot"}
← {"id":2,"ok":{"frame":3,"tree":"window \"Counter\" 360x220 frame=3\n  col #root [0,0 360x220]\n ..."}}
```

### `click`
Moves the pointer to the center of `target`, presses and releases. The reply
waits until the app has handled the resulting events, then reports what
changed.
```text
→ {"id":3,"m":"click","target":"#inc"}
← {"id":3,"ok":{"frame":5,"result":"clicked","diff":["#count text \"0\" → \"1\"","#dec -disabled","#inc +hover"]}}
```
`result` is `clicked`, `disabled` (no event), `hidden` (no visible box) or
`covered` (another node is on top of its center; nothing is pressed).

Diff lines: `<key> text "a" → "b"`, `<key> +state` / `-state`,
`<key> class "a" → "a b"`, `<key> rect [..] → [..]`, `added <node line>`,
`removed <key>`. `<key>` is `#id`, or a path like `#list/row[2]` for nodes
without an id.

### `pointer`
Raw pointer event in window coordinates; same reply shape as `click`.
```text
→ {"id":4,"m":"pointer","action":"move","x":10,"y":20}
```
`action`: `move` (default), `down`, `up`.

### `screenshot`
Rasterizes the current frame on the CPU (deterministic: bundled fonts, no
GPU). With `path`, writes a PNG there (absolute path; the app may run in
another directory); without it, returns the PNG base64-encoded.
```text
→ {"id":5,"m":"screenshot","path":"/tmp/app.png","target":"#buttons"}
← {"id":5,"ok":{"frame":5,"size":[104,35],"path":"/tmp/app.png"}}
→ {"id":6,"m":"screenshot"}
← {"id":6,"ok":{"frame":5,"size":[360,220],"png":"iVBORw0KGgo..."}}
```

### `explain`
Why a node looks the way it does: its snapshot line, matching rules in
cascade order with `sheet:line`, the declaration behind each property in
effect, key computed values and the box model.
```text
→ {"id":7,"m":"explain","target":"#inc"}
← {"id":7,"ok":{"frame":5,"text":"button #inc \"+\" action=Increment [184,109 48x35]\n\nrules, lowest to highest priority:\n  skald:ua:8  button\n  counter.css:31  button\n..."}}
```

### `stylesheet`
Adds a stylesheet, or replaces the one with the same `name` in place (default
name `agent`). Returns that sheet's errors. The built-in `skald:ua` sheet
cannot be replaced.
```text
→ {"id":8,"m":"stylesheet","name":"counter.css","css":"#count { colr: red }"}
← {"id":8,"ok":{"frame":6,"errors":[{"sheet":"counter.css","line":1,"col":10,"message":"unknown property 'colr' (did you mean 'color'?)"}]}}
```

### `errors`
All current stylesheet errors, including `var()` errors found while styling.
```text
← {"id":9,"ok":{"errors":[...]}}
```

### `resize`
```text
→ {"id":10,"m":"resize","w":800,"h":600}
← {"id":10,"ok":{"frame":7,"size":[800,600]}}
```

### `quit`
Makes the app's `sk.wait` return false.
```text
← {"id":11,"ok":true}
```

## CLI

`skald` (build with `make cli`) wraps every method:

```sh
skald ls
skald snapshot
skald click '#inc'
skald pointer move 10 20
skald screenshot out.png '#buttons'
skald explain '#inc'
skald stylesheet counter.css examples/counter/counter.css
skald errors
skald resize 800 600
skald quit
skald raw '{"id":1,"m":"hello"}'
```

It finds the socket from `--socket`, `$SKALD_SOCKET`, or the only live socket
in the default directory (stale sockets are removed).

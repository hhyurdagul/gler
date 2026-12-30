# Gler design

Gler is a retained-mode GUI framework for Odin. One codebase draws every pixel
itself, so an app draws the same pixels on every platform it runs on (see
"Platforms" below for which those are). It is built to be driven by AI agents as easily as by people.

This file is the source of truth for architecture decisions. Change it in the
same commit as any change that contradicts it.

## Principles

1. **Self-drawn, no native widgets, no browser engine.** The framework owns
   layout, text and rasterization. Platform code is limited to windowing,
   input, clipboard and IME.
2. **Data-oriented retained tree.** Nodes live in a `#soa` store addressed by
   generational handles. No pointers between nodes. Every node pays for
   every column, so what only some kinds have (a slider's value and range,
   a dropdown's or group's options, a field's placeholder and text scroll,
   a grid container's tracks, generated content, what animations set,
   the custom properties the app set on it)
   lives in `UI.exts` (`Node_Ext`, at the node's `ext`, made on the first
   write), its booleans are one bit set (`Node_Data.bits`), and nodes with
   equal styles point at one (`Node_Data.style`, style_share.odin: a
   `Style` is 636 bytes, and the 10,000 nodes of `tools/scale` share 10):
   to change a node's style, give it another (`style_set`).
3. **One mutation path.** App code, commands and stylesheet reloads all
   change the UI through the same procedures; a `click` command produces
   exactly the event a mouse click does.
4. **The program says what, the stylesheet says how.** Element kinds
   (`col`, `row`, `text`, `button`) carry semantics; CSS decides looks.
5. **Agents first, with nothing to install.** Every app binary can be
   driven from the command line (`APP ctl` on a running app, `APP run FILE`):
   stable ids, CSS selectors as targets, a text tree, diffs after every
   action, deterministic screenshots with layout JSON, structured errors.
6. **Strict.** Unsupported CSS is an error with a location and a suggestion,
   never silently ignored.

## Platforms

The core (style, layout, text, CPU raster, commands) is portable Odin with no
OS calls outside `sys_*`. What runs where, as of today:

| | Linux (Wayland, X11) | Web (`js_wasm32`, WebGPU or CPU) | macOS | Windows | Android ([ANDROID.md](ANDROID.md)) | iOS ([IOS.md](IOS.md)) |
|---|---|---|---|---|---|---|
| Built and tested | yes (CI, `make check test smoke`) | built and driven in headless Chromium, with WebGPU and on the CPU (`make web-smoke`) | yes (CI, `make release smoke test` on macOS 15, arm64) | yes (CI, `make release smoke test` on Windows Server 2025, GPU tests on Chrome's software Vulkan); needs Git's shell and make | built, installed and driven on an emulator (CI, `make android-smoke`) | built, installed and driven in Apple's simulator (CI, `make ios-smoke`); never on a device |
| Window, GPU, input | SDL3 + wgpu-native (Vulkan) | canvas + WebGPU (the CPU rasterizer and a 2D context without it), DOM pointer (mouse, pen, touch) and key input | SDL3 + wgpu-native (Metal), or the CPU | SDL3 + wgpu-native (Vulkan), or the CPU | SDL3 + wgpu-native (Vulkan); one window, touch, on-screen keyboard | SDL3 + wgpu-native (Metal); one window, touch, on-screen keyboard |
| Control socket, `--headless`, `ctl` | yes | no (`window.gler.run`) | yes (Unix socket, code shared with Linux) | yes (Unix sockets, Windows 10 version 1803 or later, `socket_windows.odin`) | debug builds, through adb | debug builds in the simulator, `--control PATH` |
| Accessibility | AT-SPI2 | mirror DOM | NSAccessibility (`a11y_ns*.odin`), driven by a client in CI | UI Automation (`a11y_uia*.odin`), driven by a client in CI | none yet | none yet |
| System-font fallback | fontconfig's dirs (without a configuration: `/usr/share/fonts`, `~/.local/share/fonts`) | none: only the font list's families | `/System/Library/Fonts`, `/Library/Fonts`, `~/Library/Fonts` | `%WINDIR%\Fonts`, `%LOCALAPPDATA%\Microsoft\Windows\Fonts` | `/system/fonts`, `/product/fonts` | `/System/Library/Fonts` |
| Discrete-GPU driver limiting (`gpu_limit_drivers`) | yes | n/a | no | no | n/a | n/a |

All of it is built and tested in CI. Pixel output of the CPU rasterizer (screenshots) does not
depend on the platform; windows differ by GPU driver within the tolerances
`render_gpu_matches_cpu` allows.

## Platform contract

The core reaches the system only through one interface, which each
platform implements as a set of files picked by build tags, every one
defining the same procedures with the same signatures (no function
tables): `gler/platform.odin` states it, `window.odin` (SDL3, every
non-web target) and `web.odin` (the browser) implement it. Adding a
platform (a native macOS or Windows window) means a new file
set with these procedures and the tags that select it; nothing in the core
changes. The pieces:

| Piece | Files today | What it provides |
|---|---|---|
| Window | `window.odin`, `web.odin` (+ `window_linux.odin`/`window_other.odin` for SDL's start on Wayland) | `Platform_Window` and the `window_*` procedures below |
| GPU device request | `gpu_native.odin` (synchronous), `web.odin` (asynchronous) | `gpu_start`/`gpu_init`: instance, adapter, device with its device-lost callback, then the shared `gpu_setup` |
| GPU driver helpers | `gpu_linux.odin`, `gpu_other.odin` | `gpu_limit_drivers`, `gpu_unlimit_drivers`, `gpu_memory_kib` |
| Accessibility | `a11y_atspi*.odin`, `a11y_uia*.odin`, `a11y_ns*.odin`, `a11y_web.odin`, `a11y_other.odin` | `A11y_Backend`, `a11y_backend_sync`, `a11y_backend_poll`, `a11y_backend_destroy` |
| Files, process | `sys_desktop.odin` (+ `font_system.odin`), `sys_web.odin` | the `sys_*` procedures, `HAS_FILES` |
| Control socket | `socket_posix.odin`, `socket_windows.odin` under the shared `control_socket.odin`, `control_path.odin`, `control_dial.odin` and `fd_watch.odin`; `control_web.odin`, `fd_watch_web.odin` (none) | sockets, polling, the wake pair, the socket's file, its directory and lock; `CONTROL_SUPPORTED` (tooling) |

The core keeps what it needs of a window in `Window` (`ui.window`): `open`,
`backend` (`Window_Backend`: `Pending`, `Gpu`, `Cpu`), the `Gpu`, the CPU
backend's frame, `scale`, `pixel_size`, which frame is on screen, the IME's
state and the GPU's recovery counters; the platform's own state is
`Window.os` (`Platform_Window`), which the core never reads.

**The platform implements** (all on the main thread unless said):

| Procedure | Called by | Does |
|---|---|---|
| `WINDOW_LOOP_HOSTED` | `loop`, `wait` | false: `gler.wait` drives the app and blocks in `window_wait`; true: the host owns the loop (`loop` calls `window_host_loop(ui)` and returns, the host calls back: the web's `gler_frame` and input exports; `wait` panics) |
| `window_open(ui) -> string` | `create` | makes the window and its surface, sets `open`, `scale`, `pixel_size` (`window_sized`, `media_sync`) and starts the GPU (`window_gpu_start`); an error string is fatal |
| `window_gpu_start(ui) -> string` | `window_open`, `window_gpu_recover` | (re)starts the GPU on the window: synchronously (desktop: at the start an error means the CPU backend, `window_use_cpu`; later it is retried) or by starting the requests (web: `backend` stays `Gpu` with `gpu.ready` false until the device comes; a refusal makes it `window_use_cpu`) |
| `window_close(ui)` | `destroy` | frees the window (`window_backend_destroy` frees the GPU or CPU frame); the thread that wakes it is stopped first (the core stops the window's watcher before) |
| `window_wait(ui, timeout_ms) -> bool` | `wait` | waits for input or a wake-up, at most `timeout_ms` (-1: no limit; 0: only what is pending; else what `window_wait_ms` computed: caret blink, timers, animation, a frame to retry), hands every pending event to the core, true when `ui.events` has some |
| `window_wake(data) "contextless"` | `post` from any thread, and the window's watcher thread (it waits on the control socket and the AT-SPI connection), `data` the UI | makes `window_wait` return soon; may be lost when the event queue is full (the watcher asks again); the only procedure callable off the main thread |
| `window_host_loop(ui)` | `loop` (hosted platforms) | takes the UI: from now on the host calls back |
| `window_set_cursor(ui, cursor, ref, img, hot)` | `window_present` (`cursor_sync`) | shows the CSS cursor (or the image `img`, `ref` != 0, hotspot `hot`); called each frame while the pointer is inside: the platform skips what it shows already |
| `window_set_text_input(ui, mode, area, again)` | `text_input_sync` | turns text input / the IME on or off for what the focused field is (`Text_Input`: `Text`; `Password`: the system's hidden-password input, no IME or suggestions; `Read_Only` and `Off`: no text input) and places its candidates at `area` (content box x, y, w, h and caret x), with the keyboard for its `input_purpose` on a phone; called only on a change. `again`: another field has the focus, or the caret went elsewhere other than by typing: the input method starts anew, or a composition (on a phone, the correction of a word) would go on there |
| `window_shown(ui)` | `window_present` | after each frame: a window not mapped yet shows (SDL outside Wayland: its first frame is drawn first) |
| `window_sight(ui) -> Window_Sight` | `present_frame`, `next_tick_ms` | whether anybody sees the window (Occluded, below); `window_frame_begins(ui)` before each frame, for a system that tells by its answers |
| `window_blit(ui, canvas, parts) -> bool` | CPU backend | puts the rects `parts` of the CPU frame on screen (all of it where the screen's own buffer is new); false when it cannot now: the frame is shown whole later |
| `window_resize(ui, size)` | `size` command | asks for a new logical size, then syncs it |
| `window_minimize(ui)`, `window_set_maximized(ui, on)`, `window_set_fullscreen(ui, on)`, `window_set_hidden(ui, on)`, `window_raise(ui)` | the procedures of `window_control.odin`, `focus_window`, title bar buttons | window management (in a browser only fullscreen, through `gler.js`, and hiding the canvas); the platform reports what came of it with `window_state_changed` |
| `window_set_icon(ui, img)`, `window_normal(ui) -> (size, position, positioned)` | `set_window_icon`, `window_placement` | the icon; the size and place the window has when neither maximized nor fullscreen |
| `window_set_title(ui, title)` | `set_window_title` | the title the system shows (`document.title` in a browser; the core's own title bar is the core's) |
| `window_file_dialog(ui) -> string` | `file_dialog` | shows the system's dialog for `ui.file_request`; an error string ends it. Desktop: answers from any thread (`file_dialog_sdl.odin`), so it sets `shown` and `window_file_poll(ui)` (each `update` while it shows) takes the answer, `window_file_forget(ui)` lets go of a dialog nobody waits for. Web: `gler_files_end` brings it |
| `window_drag_start(ui, out) -> string` | `start_drag` while a window is open | the system's drag with `out`'s data, begun by the press that still holds the button; `window_drag_poll(ui)` (each `update` while it goes on) says how it ended (`drag_out_ended`), `window_drag_watch(ui)` keeps what Wayland needs to begin one, `window_drag_close(ui)` ends it with the window. Web: the page calls `gler_drag_start` and `gler_drag_end` |
| `window_open_url(ui, url) -> bool`, `window_download(name, data) -> string` (web) | `open_url`, `write_file` | open a link; a download in place of a file |
| `window_clipboard_get() -> string`, `window_clipboard_set(text)`; where there is one (`PRIMARY_SELECTION`) `window_primary_get()`, `window_primary_set(text)` | `clipboard_get/set`, a selection made, a middle press while a window is open | the system clipboard and the primary selection (temp-allocated text) |
| `window_clipboard_html() -> string`, `window_clipboard_set_html(text, html)` | `clipboard_html`, `set_clipboard_html` while a window is open | the HTML beside the text on it, "" for none (temp-allocated); Windows has it as "HTML Format" with its own header (`windows_html`, `windows_html_of`), which SDL neither gives nor takes; on a Mac Gler adds it to the pasteboard itself, so that it outlives the app; phones get the text alone |
| `window_clipboard_has_image() -> bool`, `window_clipboard_image(allocator) -> (png, err)`, `window_clipboard_set_image(png, img) -> err` | pasting, `clipboard_image`, `set_clipboard_image` while a window is open | the image on it, as PNG; on Windows, whose clipboard has bitmaps, made from one and into one (`decode_bmp`, `encode_bmp`) |
| `window_position(ui) -> ([2]f32, bool)`, `window_focused(ui) -> bool` | the AT-SPI and UI Automation backends (desktop window files) | screen position where known (not on Wayland), keyboard focus |
| `a11y_backend_sync/poll/destroy` | `wait` (after `update`), `destroy` | publish the accessibility tree after each update that changed it, answer assistive technology (true when that made app events), tear down before the window closes |

**The core provides** what the platform calls with what happened, from its
event handling (main thread, or the host's callbacks with a temp allocator
guard): pointer input `pointer_down/move/up/cancel/wheel` (mouse, pen and touch
alike, with the button and the modifiers held; a finger on a touch screen
is `touch_down/move/up/cancel` (a tap or a scroll that flicks on:
`fling.odin`), `pointer_wheel`'s `precise` marks a touchpad's steps,
`Pointer_Batch` coalesces moves and wheel turns and turns a Shift+wheel
sideways on the desktop, where browsers do it themselves), `pointer_drop`
(files or text dropped on the window: SDL's drop events, the canvas's DOM
`drop` with its files read), `key_down`, `text_input`, `set_preedit` (IME composition;
`begin_composition`/`commit_composition` where the IME reports its start
and end), sizes
(`window_sized`, after setting `scale` and `pixel_size` and configuring
the GPU when the pixels changed; `media_sync` for the theme, density and
media preferences in `ui.media_system`), `close_request` (the user or the
system wants the window closed: a Close_Request event for the app, then
`close_settle` sets `ui.quit` once the app handled it and did not call
`refuse_close`), `window_focus_moved` (after a focus loss's
`pointer_cancel`), `watcher_woken` after a
wake-up, and the lifecycle procedures in `platform.odin`. A platform hands
on input events until one makes events for the app, and leaves the rest for
after the app handled them (SDL's queue, the browser's next DOM event), so a
Submit reads the value before a key typed after Enter changes it:

- **Focus lost** with a button down, or a browser's `pointercancel` or lost
  capture: the platform ends the press with `pointer_cancel`, which acts on
  nothing (no Action, no checkbox flip: a press taken away is not a click)
  and keeps what a drag did, so nothing stays dragged.
- **Exposed** (`window_exposed`): the compositor lost the window's contents;
  the next frame shows the frame again.
- **Occluded** (minimized, covered, on another workspace): `window_sight`. SDL
  tells it for most systems: no frames until it says otherwise. A Wayland
  compositor that does not say so stops asking for frames
  (`window_sight_linux.odin`): without an answer for half a second the window
  draws once a second. Animations go on at `OCCLUDED_RETRY_MS`, for their
  events; timers and posts as always. (A surface may also give no texture: the
  frame is retried as often.)
- **Resized by the user** on macOS and Windows (there also moved): the system does
  not come back from SDL's wait until the button is let go, but SDL asks for
  frames from in there: `window_live` gives the app a turn (`app_events`) and
  draws.
- **Suspend / resume** (`window_suspend`, `window_resume`: SDL's background
  events, which only phones and tablets send): no frames or retries while
  suspended; the GPU is let go and started again at the first frame after
  (Android takes the surface away).
- **Surface lost or outdated**: `gpu_present` configures an outdated or
  timed-out surface again; a lost one sets `Gpu.lost`.
- **Device lost**: the platform's device-lost callback sets `Gpu.lost`
  (wgpu-native calls it from the call that found the loss, on that thread;
  the browser from `GPUDevice.lost`, between tasks).

**The core guarantees**: it calls the platform only from the main thread
(only `window_wake` comes from others); it opens one window per UI, at most
once (the main one's UI first: it starts and ends SDL), and closes it once,
after stopping every thread that could wake it; `window_wait` is called with
the main UI and hands each event to the UI of its window;
`window_present` (core) syncs the IME, then the cursor, then draws only when
the frame changed (`present_frame`) and then calls `window_shown`; nothing
runs while nothing changes (`window_wait` gets -1 when no timer, animation,
blink or retry is due); a frame that did not reach the screen is retried
after `PRESENT_RETRY_MS`, doubling with each failure in a row up to
`PRESENT_RETRY_MAX_MS`, so a broken surface or GPU never spins.

**GPU loss and recovery** (`present.odin`, `window_gpu_recover`): a frame
that finds `Gpu.lost` set, or no GPU running (a start that failed, a
resume), destroys what the GPU held and asks the platform to start it again
(`window_gpu_start`): a new instance, adapter, device and surface, the
pipelines and atlas textures made again. The glyph masks and image pixels
live on the CPU side (the glyph cache, the image store), so the new atlases
fill again as the first frame draws, and with no history that frame is
drawn whole. A start that fails is retried at the next frame, spaced out as
failed presents are. The browser asks for a new adapter and device
asynchronously, skipping frames until they come; one that is refused, or a
window that lost `WEB_GPU_LOSSES_MAX` (3) devices, draws on the CPU instead
(the canvas WebGPU drew on gets a fresh copy in its place for its 2D
context). wgpu-native reports a lost device only from calls that create
something and aborts the process when submitting, polling or acquiring a
surface texture finds one; so each frame makes its command encoder before
anything else, which finds a lost device, and nothing is submitted once
`Gpu.lost` is set. A loss the driver reports first at a submit, a poll or
a surface texture aborts the process in wgpu-native as released; the
flake's build reports it instead (nothing submitted: index 0; the texture
`Lost`), which Gler takes as a lost device (`GLER_WGPU_REPORTS_LOSS`,
and `lose_gpu_device(at_submit = true)` in tests). Tests destroy
a session's device (`lose_gpu_device`) and check the next frame against the
CPU (`tests/platform_test.odin`); `make web-smoke` takes the browser's
device away until the window draws on the CPU (`window.gler.gpu(true)`),
checking that each loss but the last is followed by a frame on a new
device, and the last by one on the CPU. (Headless Chromium runs Dawn on
SwiftShader's Vulkan for it: through ANGLE its devices get lost by
themselves soon after they draw, and new ones may not come.)

## Pipeline

```mermaid
flowchart LR
  A[App code / command] --> B[Node store]
  B --> C[Style: cascade + compute]
  C --> D[Layout: flex]
  D --> E[Paint: draw list at a scale]
  E --> F[CPU raster -> PNG, scale 1]
  E --> G[GPU: wgpu, window pixel density]
  B --> H[Snapshot text + diff]
```

Each stage runs only when it is dirty (`UI.dirty`):

- **Style**: a change marks only what it can affect (node.odin): a class
  or state (hover, active, focus, checked, disabled) as the sheets' selectors
  test it (`restyle_class`, `restyle_state`, by the `Invalidation` of that
  class or state in `Style_Index`): the node alone where a rightmost compound
  tests it, the descendants that can match the selectors that test it
  further left (`.card:hover .play`: the card's `.play` descendants), its
  parent's subtree where a sibling selector read it; hover and
  `:focus-within` chains only the nodes that gained or lost the state. An
  added or removed node restyles its siblings only when a selector read
  their positions or siblings (the cascade notes that on their parent,
  `Style_Mark.Child_Positions`, `.Child_Siblings`; `restyle_children`). A node restyled
  alone (`restyle_node`) passes the change on to its children only when
  what they read from it changed: what they inherit (`same_inherited`),
  anything for a child that takes a property with `inherit`, its custom
  properties or the root's font size (rem) for the whole subtree, and
  whether `display: none` hides them, which only nodes running transitions
  or animations act on (so showing or hiding a page cascades the page, not
  its contents). Ancestors on the way that declare custom properties pass
  them down as their cascade resolved them: the first walk past one matches
  its rules for them and keeps them (`node_vars_store`), the next take them
  while its `vars_hash` stays (sheet changes forget them; they own copies of
  their names and tokens, as the `var()` parse store does, so a value set
  with `set_var` may go). A transition or animation
  frame cascades nothing: the clock changes no selector match and no
  cascaded value, so each moving node keeps the style the cascade gave it
  (`ui.anim_base`) and a frame applies its transitions and animations to
  that again (`transition_tick`), as browsers do. Only where the moving
  values reach other nodes' styles is the node's subtree restyled
  (`tick_restyles`): an inherited property (`INHERITED_WORDS`, what
  `compute_style` copies), `display`, `position`, text decorations,
  counters and `content` (`PROP_INFO`'s `.Inherited` and `.Reaching`
  flags, prop.odin); a child or pseudo-element that takes a property
  from it with `inherit` (in rules or keyframes, noted by the cascade); a
  node in a `display: none` subtree, or any frame where a whole-tree
  restyle is due. That restyle is not widened by `:has()` or sibling
  selectors (`mark_restyle`). Stylesheets and fonts restyle everything; a
  mounted or added subtree is styled whole.
  Logical properties (`margin-inline-start`, `inline-size`...) have no
  fields of their own: `compute_style` turns each into the physical
  property its element's writing mode and direction map it to
  (`map_logical`, logical.odin), where it was declared after that physical
  one (the cascade notes when each winning value was declared), so
  everything after the style pass sees physical properties only.
- **Layout** runs when content or sizes changed, or when a new style changed
  something layout reads (`same_layout`, cascade.odin: the properties
  whose `PROP_INFO` effect is `.Layout`); a hover that only recolors does
  not relayout. It lays out what changed (Layout:
  Invalidation): a keystroke in a field lays out the field, not the
  document around it. Text segmentation (grapheme and line-break
  opportunities, `text_breaks`) is cached per text beside the shapes, so
  what is measured again is measured from caches. Over their limits (4096
  shapes, 1 MB of text) the caches drop the entries no recent frame asked
  for, least recently used first, never the last layout's working set.
- **Scroll** alone (`.Scroll`: wheel, scrollbars, scroll-into-view, smooth
  scrolls) skips measure and arrange, which never read offsets. Every
  offset change goes through `scroll_moved`, which notes the container (the
  offset is kept as it is, and moves the content by whole px of the window,
  `scroll_px`: by a fraction each edge would round by itself, and rows trade a
  px of height as they scroll);
  `rescroll` then walks only the content of the containers noted: each box
  whose shift changed goes to where arrange left it (`box`) less its new
  shift (its ink is kept in the space of `box`: `shown_ink`), and a
  box whose shift stays (a positioned box whose clip chain leaves the
  container) is skipped with its subtree, unless it holds boxes that follow
  one outside it (`Out_Below`: positioned, sticky), which can move though it
  stays. The container's own box, its ink
  (it clips its content) and everything outside stay. Nested containers,
  positioned and fixed boxes and list rows get their shifts from the same
  `child_shift` as the whole pass, and sticky boxes theirs less their
  sticky offset (`sticky_shift`: their insets kept in their scroll
  container's content box, within their parent's), so a sticky header
  moves with scrolling and never takes a layout; past 8 containers in one update the
  whole tree goes again (`scroll_pass`). Tests and `-debug` builds run
  the whole pass after each incremental one and compare every box's rect
  and offsets, bit for bit. Virtual lists that scroll new
  rows into view still lay those out.
  The exception is an open dropdown popup or a shown tooltip: arrange places
  it from its anchor's scrolled position (`scroll_shift`), so a scroll that
  moves the anchor lays out again (`overlays_stale`). After any scroll,
  `update` re-hit-tests the hover under a pointer that is in the window
  (`refresh_hover`), which also moves the tooltip's owner.
- **Paint** builds the draw list from the visible part only: layout records
  each node's ink (its box, outline, overflowing text and children; a scroll
  container's is its own box), and paint skips subtrees whose ink misses the
  current clip; hit testing skips the ones whose ink misses the point (the
  ink holds every box in the subtree's flow). A box with many children
  (32 and more) has the ones in its flow indexed (`row_index`, rebuilt when
  an ink, the tree or a node's stacking flags change): when their inks
  start and end in order along an axis (a column of rows, a wrapping grid),
  paint and hit testing find the run that reaches the view or the point by
  bisection instead of testing each child; the order is checked on the
  very values the culling tests compute (at the paint's scale, without a
  transform), so the draw list is the same, which tests and `-debug` builds
  assert for every child skipped. The window paints when the
  frame changed (or the compositor
  asks), compares the new draw list with the one in its frame texture, and
  draws again only where they differ (Rendering: partial redraws), nothing
  when they are the same; screenshots paint their own list at scale 1 and
  rasterize all of it.

Every stage is timed, always (`UI.perf`, perf.odin): two monotonic clock
reads around `update`, its style, layout and scroll stages, and a window
frame's paint, damage, encode, wait and submit, summed per stage with frame
counters (drawn, skipped, partial, px drawn, cascades); nothing allocates or
formats until the `perf` command reads it (docs/DRIVING.md). Without a
window, `perf frames on` runs a window frame's CPU side after each changed
update through the window path's own procs (paint_tree, draw_damage,
build_instances, draw_history_keep) on a `Gpu` without a device, so a
commands file times frames headless (`make bench`).

On a 2000-row list (6000 nodes, 800x600), a hover went from 8.6 ms to 0.1 ms
per update, a transition frame from 10 ms to 0.01 ms, and a CPU render from
15 ms to 7 ms (mostly rasterizing the canvas).

On 2500 nodes (100 cards of 6 rows of text, 1200x900): a text change that
relayouts went from 6.8 ms to 1.3 ms per update with the segmentation cache,
and a wheel scroll from 1.3 ms to 0.24 ms.

An animation in a real window (2026-12-16; the music example's release
build playing on its library page, 931x1002 at scale 1, niri, Intel
graphics): about 156 frames a second (the display's rate) take 9.6% of a
core, utime and stime from `/proc/PID/stat` over 30 s. Gler's own stages
are 5.8% of it: per frame paint 87 µs (the whole tree, 1200 commands, for
the bars that move), damage 27 µs, encode 77 µs (8 instances), update
24 µs; wgpu's submit and present 116 µs and the wait for the frame before
35 µs. The rest is the kernel and the driver. Retained paint and fewer
frames for small animations are what would cut it further.

Startup of the counter's release build, same machine: on Wayland the
window is up in 36 ms and the first frame at 44 ms; on X11 (through
Xwayland, `SDL_VIDEO_DRIVER=x11`), which draws before it shows the
window, 52 and 57 ms, the frame the same. GNOME (libdecor's path) has not
been run.

## Packages

| Path | Package | Role |
|---|---|---|
| `gler/` | `gler` | Public API, node store, style, layout, text, paint, input, snapshot, commands, command files, control socket, command-line options, app loop (`loop.odin`), the platform contract (`platform.odin`) and its platforms (`window.odin` SDL3 + `gpu_native.odin` for the desktop, `web.odin` for browsers; `sys_desktop.odin`/`sys_web.odin` for files and process), GPU (`gpu.odin` batching + atlas, `gpu_wgpu.odin` backend, `present.odin` frames, the CPU backend and GPU recovery) |
| `gler/shaders/` | | `ui.wgsl`, the single UI shader (embedded with `#load`) |
| `gler/css/` | `gler_css` | CSS tokenizer and parser (syntax only, no property knowledge) |
| `gler/raster/` | `gler_raster` | CPU rasterizer: rounded rects with borders, alpha masks, PNG output; paths (`path.odin`: segments, flattening) and polygons (`polygon.odin`: the coverage clip-path, canvases and SVG images fill with, `region_mask` that coverage over a rect at once); images (PNG decoding, the image format registry, vector images' rasters per size, downscaling); `box_geometry` shared with the GPU |
| `gler/formats/jpeg/` | `gler_jpeg` | Opt-in JPEG images (`core:image/jpeg`), turned the way up their Exif orientation says, registered by importing it: `import _ "gler/formats/jpeg"` |
| `gler/formats/webp/` | `gler_webp` | Opt-in WebP images: lossless (VP8L, RFC 9649), lossy (VP8, ported from libwebp: the same pixels as dwebp and browsers), alpha (ALPH: raw or lossless, filtered), an animation's first frame |
| `gler/formats/svg/` | `gler_svg` | Opt-in SVG images: an XML reader, a static subset of SVG drawn on the CPU with `gler/raster` at the size each image shows at; `import _ "gler/formats/svg"` |
| `gler/formats/woff/` | `gler_woff` | Opt-in WOFF 1.0 fonts: zlib-inflated tables (`core:compress`), laid out in the file's order (the original font back) |
| `gler/formats/woff2/` | `gler_woff2` | Opt-in WOFF2 fonts: a Brotli decoder (RFC 7932, with its static dictionary, `assets/brotli/`), the glyf/loca and hmtx transforms rebuilt |
| `gler/formats/sfnt/` | `gler_sfnt` | What the WOFF decoders share: big-endian reads, checksums, writing an sfnt from its tables |
| `gler/formats/prefix/` | `gler_prefix` | What VP8L and Brotli share: an LSB-first bit reader and canonical prefix codes |
| `web/` | | `gler.js` (loader and `window.gler.run` bridge), `index.html`, `kb_text_shape_wasm.c` (the shaper compiled to wasm32 by clang) |
| `examples/` | | Example apps |
| `tests/` | `gler_tests` | Black-box tests against the public API |

## Core model

- **Node** (`gler.Node`): `{index, gen}` handle. A stale handle (node removed)
  fails an assertion with a clear message instead of touching another node.
  What the UI itself keeps of a node across changes (focus, the pointer's
  press, selection and drags, the `:hover`/`:active` chains, the open
  dropdown, the dialog and popover stacks, the tooltip and its owner, the title bar) is a
  handle too, read through `live` (0 once the node is gone), so a removed
  node's index, reused, is never taken for it.
- **Kinds**: `Root` (the window, matched by `:root`), `Col`, `Row`, `Text`,
  `Button`, `Input`, `Textarea`, `Checkbox`, `Toggle`, `Dropdown`, `Image`,
  `Option` (built by Gler inside an open dropdown), `Slider`,
  `Radio_Group` and its `Radio`s, `Tabs` with the `Tab_List`, `Tab`s and
  `Tab_Panel`s, `Dialog`, `Tooltip` (built by Gler), `List`, `Span` and `Link` (runs of a paragraph's text, below),
  `Popover`, `Menu` with its `Menu_Item`s, and `Separator`.
  CSS type selectors use the lowercase kind name, with `-`
  for `_` (`radio-group`, `tab-panel`).
- **Desc**: plain values describing a subtree, built by `col`, `row`, `text`,
  `button`, `input`, `textarea`, `checkbox`, `toggle`, `dropdown`, `image`,
  `canvas` (an `image` node showing a canvas), `slider`, `radio_group`,
  `tabs`, `dialog`, `popover`, `menu`, `menu_item`,
  `submenu`, `separator`, `list`, `para`, `span`, `link`;
  `mount`/`add` turn them into nodes and copy everything they need, so a
  Desc retains nothing. Until then it points at nothing in its maker's stack
  frame either: the constructors copy the slices they are given (`children`,
  `options`, the labels and panels of `tabs`) to the temp allocator, so a
  helper can return `row(children = {...})` as it is; like a temp string
  given as a text, the copy lasts for the rest of the event handler, where
  the Desc is mounted. An `id` is unique in the UI and made of CSS name
  characters (letters, digits, `-`, `_`, non-ASCII), so `#id` selects it
  and node keys (`#id/button[0]`) stay unambiguous; another id panics, as a
  duplicate does, and so do the window's own ids, `titlebar` and any
  starting with `window-` (its title bar's parts), in every app, with a
  window or not. Constructors of one kind take the same
  trailing parameters in the same order (`id`, `class`, `disabled`,
  `tooltip`, `label`, `labelled_by`, `ref`, where they apply); the ones
  that report an action take the content first and the enum value second
  (`button(text, msg)`, `clickable(desc, msg)`). What describes a node from
  the start a constructor takes too (not what follows what it does:
  `set_expanded`, `set_busy`, `set_range_value`, `set_var`): `label` names a button, link,
  checkbox, toggle, col, row, dialog or list for assistive technology (`col`,
  `row`, `text` and `para` also take `role` and `live`, controls
  `described_by`, `required` and `invalid`: Accessibility, below),
  `labelled_by` (an id) names a control by another node's text as
  `set_labelled_by` does, resolved once the whole Desc is built (so it may
  name a node built after it, in the same `mount`, or one already in the
  UI; an id that names nothing panics, as a duplicate id does), and
  `clickable` takes `disabled` and `tooltip`. `ref: ^Node` is where
  `mount`, `add` and `insert_*` store the handle of the node they build
  from that Desc, so an app gets its handles while it describes the tree
  (`gler.text("0", ref = &app.count)`), with no `find` by id afterwards.
- **Tree changes** (`node.odin`): `mount`/`add` build a Desc last,
  `insert_at(parent, index, desc)` and `insert_before(sibling, desc)` in
  place; `remove`, `clear_children` (every child, as `remove` does each:
  focus inside blurs, events about them are dropped; the title bar and a
  shown tooltip stay) and `replace_children(node, descs)`.
  `animate_changes(node)` before any of these has the change seen: what moves
  slides, what comes and goes fades (Determinism rules, "Changes that move").
  `move_node(node, parent, index = -1)` reorders a node or takes it to
  another parent, its handle and state intact: focus stays on it while
  `:focus-within` moves from its old ancestors to the new ones, the
  pointer's `:hover`/`:active` chain is rebuilt from the node up, a
  selection in a paragraph whose spans it changes ends, and the subtree is
  restyled and laid out again (its parents' :nth-child, :empty and the
  like too). Positions count the app's children only: a generated
  `::before` box stays first and `::after` last. Walking:
  `children`, `child_count`, `first_child`, `last_child`, `next_sibling`,
  `prev_sibling`, `parent`. Classes: `set_class`, `toggle_class`,
  `set_classes` (replaces them; restyles what the classes that came or
  went reach). Custom properties: `set_var(node, "--x", value)` (an inline
  custom property: the node and its subtree restyle, "" removes it).
  Content: `set_text`, `set_placeholder`, `set_options`
  (a dropdown's, a radio group's or tabs' options; a group keeps the items
  that stay and the focus on one, an open dropdown closes, no Change
  event), `set_action` (a button's, link's or clickable box's, or a
  clickable list's rows'; a col or row without one becomes clickable),
  `set_lang` (the language of a node and its subtree, a BCP 47 tag, as
  `Desc.lang`: `hyphens: auto` takes its patterns; the root's is the
  document's).
  Nodes Gler builds and places (radios, tabs, a list's rows, popups, the
  title bar) are not the app's to move or insert beside, and a node whose
  children Gler builds (a dropdown, a group, a list) takes none from the
  app (`add`, `insert_*`): those assert. So do setters on a kind they do not
  apply to: `set_checked` takes a checkbox or toggle, `set_selected_index` and
  `set_options` a dropdown, radio group or tabs, `set_slider_value` and
  `set_slider_range` a slider, and `set_text` refuses the kinds whose text
  Gler keeps from their options or value (those, their options, radios
  and tabs, a slider).
- **Memory of results**: results an app keeps or frees itself (snapshots,
  screenshots, `render`, `explain`, `check_usability`) default to
  `context.allocator` and take an `allocator`; views for the handler at
  hand (`children`, `find_all`, `style_errors`, `a11y_tree`,
  `key_string`) default to the temp allocator. Strings the getters
  `get_text`, `node_id` and `get_tooltip` return are borrowed from the node and
  valid until it next changes (`strings.clone` to keep one).
- **Public surface**: what apps call (constructors, node and input
  procedures, events) and what hosts and tests drive (`update`, `step_clock`,
  `pointer_*`, `key_down`, `anim_next_ms`, `parse_tool_args`,
  `render`, snapshots). Helpers of one stage (the property bit sets
  `prop_has`/`prop_incl`, `initial_style`, `is_known_property`, `a11y_diff`,
  tuning constants such as `SCROLLBAR_AUTO` or `GPU_KIND_*`) are
  `@(private)`: a test of one observes it through those public procedures.
- **File formats**: the core reads PNG images and sfnt fonts (TrueType,
  OpenType, their collections); every other format is an opt-in package
  under `gler/formats/` that registers itself from an `@(init)` procedure
  when the app imports it (`import _ "gler/formats/jpeg"`), so an app
  that reads no JPEG carries no JPEG decoder (about 180 KB of a release
  binary, measured on `counter` at `-o:speed`). An image format is a `raster.Image_Format` (a name, a `sniff`
  of the file's signature, a decoder to `raster.Image_Samples`: 1 to 4
  channels of 8 or 16 bits, straight alpha) given to
  `raster.register_image_format`; `raster.decode_image` sniffs PNG, then
  the registered formats in order, and premultiplies and scales what the
  decoder gives as it does PNG's. A vector format (SVG) also gives a
  `render` (its image drawn at any w × h, premultiplied, with the color it
  paints `currentColor` in): its `decode` gives the natural size only, and
  the image keeps its file (`Image.vector`) to be drawn again at the size it
  shows at (below). A font format is a `Font_Format` (a
  name, a `sniff`, a decoder to the sfnt the file holds) given to
  `register_font_format`; `add_font` and `@font-face` pass every file
  through `decode_font_file`, which returns an sfnt as it is (no copy) and
  a registered format's file decoded. Bytes of a format Gler knows whose
  package is not imported (JPEG, WebP, SVG, WOFF, WOFF2, by signature) are
  refused as data: "format not enabled: import gler/formats/jpeg";
  `raster.decode_image_with` and `decode_font_file_with` read only the
  formats they are given (an app taking untrusted files can narrow them).
  The registries are fixed arrays written only by `@(init)` procedures, so
  decoding reads them without locks. The decoders written in Odin
  (`gler/formats/webp`, `woff`, `woff2`) check every length and offset
  against their data (32-bit `int`s on the web included) and fail with a
  message, never a bounds-check panic: `make fuzz` mutates WebP, JPEG,
  WOFF and WOFF2 files. **WebP** decodes in Odin rather than through
  libwebp's C decoder: libwebp's decoder library is about 395 KB of x86-64
  code (with its SIMD variants) and would need a wasm32 build of its own;
  the Odin decoder adds about 105 KB to a release binary and builds for
  every target. Its lossy path follows libwebp to the bit (the boolean decoder's
  arithmetic, the loop filter, "fancy" chroma upsampling, the 14-bit
  YUV-to-RGB constants), so a WebP shows the pixels a browser shows.
  Images are at most 2^28 pixels (VP8L's own limit; an animation's
  canvas too). Of an animated WebP the first frame shows, placed at its
  offset on a transparent canvas of the animation's size (Gler images
  are still; playing frames would need a timeline per image). **WOFF**
  keeps each table zlib-compressed in the original font's order, so the
  decoded font is the original, byte for byte. **WOFF2** compresses all
  tables as one Brotli stream and may transform glyf, loca and hmtx, which
  loses their encoding (WOFF2 requires only that the glyphs be the same):
  the decoder rebuilds them as fontTools does (glyph flags packed as its
  compiler packs them, odd glyphs padded to even lengths while the table
  stays under 128 KiB, loca in the transformed table's format, tables in
  OpenType's recommended order, checksums and checkSumAdjustment
  recomputed), so a font fontTools converted comes back byte for byte (the
  tests check it, and it held for twenty-one system fonts, TrueType and
  CFF, while writing it). Brotli is written in Odin too (with its 122,784
  byte static dictionary, which only WOFF2 apps embed). A WOFF2 font
  collection (its collection directory naming each font's tables, glyf
  and loca pairs transformed per font, shared tables once) decodes to the
  collection fontTools writes of the same fonts (`TTCollection.save`: the
  TTC header, then each font's directory and the tables it does not share
  with an earlier font, written in fontTools' order, dependencies first;
  a table of the same tag and bytes as an earlier one is shared; each
  font's checkSumAdjustment over its own directory). Decoded fonts are at
  most 256 MiB.
- **Images** (`image.odin`): `image(src)` takes a name registered with
  `add_image(ui, name, bytes)` (PNG bytes, or a registered format's, e.g. `#load`ed), else a
  file path, loaded once into a table owned by the UI (pixels premultiplied
  RGBA8, decoded by `gler/raster/image.odin`, which also area-averages
  color glyph bitmaps down to their size; images over 2048 px a side (unless the app asks for more: large images, below) are
  box-filtered down by a whole factor
  (the last row and column of cells take what is left of a side the factor
  does not divide),
  so one fits a GPU texture). `add_image` on a used name replaces the pixels
  in place, so its nodes update; a source that cannot load leaves the node
  `broken` (0×0). Both renderers sample bilinearly between pixel centers.
  An image drawn smaller is sampled from its **mip chain** (anti-aliased
  downscaling): levels of premultiplied pixels, each the one before halved
  (rounding up, each px the mean of the up to 2×2 it covers) down to 1×1,
  made on the CPU (`raster.image_mips`) the first time the image is drawn
  smaller than its size, in a column beside the image (`Image.mips`;
  `raster.mip_level` places a level). `raster.image_lod` gives the level
  once per draw: log2 of the most image px a window px spans along either
  axis, through the draw's transform (as a GPU picks its level), less half
  a level (`MIP_BIAS`: toward the sharper level; bilinear sampling holds up
  to a 2×2 footprint, so an image drawn at 1/√2 of its size or more is
  sampled from its pixels alone, as before, and slices squeezed a little by
  `border-image: round` stay as Chromium draws them), at most the last
  level; both renderers sample the two levels around
  it bilinearly (the point at level 0 px u is at u / 2^l on level l, kept
  half a texel inside the part drawn) and mix them by its fraction. The GPU
  gets the level in the instance (`fill.x`) and the column beside the image
  in its slot or texture, so the CPU and the GPU compute the same. An image
  that never needs a level makes no chain (color glyphs, whose images have
  no `mip_allocator`, never do). The GPU
  packs images of up to 256 px a side (`ATLAS_IMAGE_SIDE`; with their mip
  column, its size beside them) into one RGBA atlas
  (made at the first image, as tall as its shelves reach, like the glyph
  atlas below), so a frame of icons stays one instanced
  draw; a larger image, or one the atlas has no room for, gets a texture of
  its own at its natural size, drawn as a run of its own with that texture
  bound as the images. Those textures are uploaded once and kept while frames
  draw them, so no image is left out and a steady frame uploads nothing.
  **SVG images** (`gler/formats/svg`, opt-in) are drawn on the CPU, so
  both renderers draw their pixels like any image's and stay equal by
  construction. When loaded, an SVG is drawn at its natural size (the root's
  width and height, one of them from the viewBox's ratio, else the
  viewBox's size, else 300 × 150; scaled down to fit 2048 px), which is
  what layout, cursors, `border-image` and `canvas_image` use. Where an
  image node, a background or a mask layer shows it at another size (its
  device px: the box's size times the window's scale, CSS transforms not
  counted), `paint_image` and the background painter take
  `raster.vector_raster`: the SVG drawn again at that size, its viewBox
  mapped by preserveAspectRatio, with the node's CSS `color` as
  `currentColor` (Chromium's `<img>` paints it black; the natural raster
  is drawn black too). The longer side goes in buckets, exact up to 64 px
  and past that rounded up to 16 steps per doubling, the other keeping
  the shape (drawn at most 1/16 smaller,
  bilinearly, below the mip bias: no mip chain), so a size that animates
  draws the SVG again every 1/16. Each image keeps a raster per size (and,
  for an SVG that paints with `currentColor`, color) it shows at, each a
  `raster.Image` of its own (its own version and GPU slot or texture) made
  with the UI's allocator; one goes for a new one only when neither this
  paint nor the one before drew it (the last draw list may point to it;
  `UI.paints` counts paints), and at most 4 (`VECTOR_RASTERS`) stay with
  such ones among them. Under a CSS transform that shrinks it, a raster is sampled from its own mip chain.
  The drawing: an XML reader (elements and attributes; malformed XML is an
  error, as in a browser; entities other than the predefined ones are not
  expanded), properties from presentation attributes and the `style`
  attribute, each shape flattened in user space within
  `raster.PATH_TOLERANCE` device px (`raster.flatten_segment`, clip-path's
  flattening) and filled by `raster.region_mask` with its paint (a color,
  or a linear or radial gradient evaluated per px), source-over in
  premultiplied RGBA8; a stroke is the union of a quad per line, a join
  per vertex (round inside a curve), caps and dashes, filled by the
  nonzero rule. `region_mask` is clip-path's `polygon_coverage` (a one-px
  ramp by the distance to the region's outline, so a stroke's pieces and
  overlapping subpaths leave no seam) at each pixel of a rect, in time
  that grows with the pixels and the edges near them: each row takes its
  winding numbers from where edges cross its center line, and each pixel
  only the edges within half a px of it, the probes' winding numbers from
  those it crosses on the way. A group with
  opacity is drawn into a layer and composited. Damaged or hostile files
  are bounded: elements (65,536) and nesting (128) when read; elements
  drawn (65,536, `use` included), `use` depth (16, self-references not
  drawn), open layers (8), edges (4M), px filled and edge work when
  drawn; past a limit the rest is not drawn. Not read: text, raster
  images, clipPath, mask, filter, pattern, marker, `<style>` sheets,
  scripts, animation and other files (`gler/formats/svg/svg.odin` lists
  what is).
  `add_rgba_image(ui, name, w, h, pixels)` registers straight-alpha RGBA8
  pixels as they are (no PNG round trip; nil: transparent);
  `update_rgba_image(ui, name, x, y, w, h, pixels)` changes a rect of them
  in place (not an SVG's: it is drawn from its file at each size, so it is
  refused with an error that says so). A change in place (`raster.image_changed`) gives the image a
  new `version` (the frame comparison draws what shows it again) but keeps
  its `serial`, which the GPU keys its atlas slot and texture by, makes its
  mip chain again over the rect, and goes into the image's record of its
  last changes (`Image_Changes`: 8 entries, the two oldest merged when
  full). The GPU keeps the version each slot or texture holds and writes
  what changed since (the rect, and each mip level's part of it), or the
  whole image when its version is older than the record.
- **Large images** (`image_tiles.odin`): `add_image`'s `max_side` keeps an
  image with sides of up to 16,384 px whole (in memory, with its mip chain).
  The CPU rasterizer draws it as any; the GPU gets, of the two mip levels
  around the size it shows at, the level whole when that fits a texture of
  2048 px, else the tiles of 1024 texels that show, two texels of their
  neighbors around each. Tiles are textures of their own, kept while a frame
  draws them, and drawn as quads that share their edges to the bit and do not
  grow for an edge ramp (`GPU_IMAGE_TILE`), so nothing is drawn twice under an
  opacity or a rotation. A 15-megapixel photo at its own size in a 300x200 view takes
  under 24 MB of uploads, a smaller view of all of it under 4.
- **Canvases** (`canvas.odin`): images the app draws into, as an HTML
  `<canvas>`: `add_canvas(ui, name, w, h)` makes a transparent w × h image
  and returns a `Canvas` (the UI and the image: valid while the UI lives),
  `canvas(name)` is a node showing it (an `image` node: CSS sizes it,
  object-fit places it, it is sampled from its mip chain when smaller). The
  drawing procedures rasterize at once on the CPU into its pixels with
  `gler/raster` (`canvas_clear`, `canvas_rect` with radius and border,
  `canvas_line`, `canvas_path` with SVG path data flattened as clip-path's,
  `canvas_image` of another image, mip chain and all, `canvas_text` of a line
  of text through the same shaping and glyph masks as a text node's), or the
  app writes
  them itself (`canvas_pixels`, premultiplied, then `canvas_changed`). Each
  is an in-place change as above: the frames after draw again only the boxes
  showing the canvas and upload only the rect it touched, and a canvas
  that does not change costs nothing per frame. Pixels rather than a list of
  draw commands replayed each frame: they keep what was drawn (a sketch, a
  plot drawn point by point), cost nothing to show again, and both
  renderers draw the same image by construction.
- **GPU canvases** (`gpu_canvas.odin`): images the app draws itself with
  `vendor:wgpu` (a 3D view, a map, a video, a shader): `add_gpu_canvas(ui,
  name, draw, &state)`, shown by `canvas(name)` and CSS as any image. Gler
  makes the texture, as large as the largest box it shows at
  (`gpu_canvas_shows`; or the size given), and calls `draw` with a
  `Gpu_Draw` (device, queue, a command encoder, the view) while it encodes a
  frame whose canvas has another version than its texture: when it first
  shows, at a new size, after `redraw_gpu_canvas`, or at the next frame when
  `draw` set `again` (it stops with the clock and while nothing shows it). It
  then is one of the images with a texture of its own (`Gpu_Big_Texture`), so
  corners, filters and what lies over it cost and look as an image's. The
  app's commands are a submission of their own inside an error scope: a
  mistake in them is said on stderr and leaves that canvas empty, not the
  window. A lost device means a new one: `new_device` says to make buffers
  and pipelines again. The CPU rasterizer (`screenshot`, a window without a
  GPU) has the app draw on the window's device, or on one of the app's for
  this (`gpu_offscreen`, about 100 ms once), and reads the pixels back; not in a
  browser, which gives them only later: there a screenshot leaves the canvas
  out. `examples/cube` is one.
- **Disabling** (`set_disabled`, a constructor's `disabled`): a node and all
  that is in it, as an HTML `<fieldset>` does: a form while it is saved, a
  radio group's items, a list's rows, tabs with their panels. The
  `Disabled` flag is what holds; `Disabled_Self` is what the app said of a node itself,
  so enabling the box again leaves what it disabled in there (`disabled_sync`,
  also for what is built in or moved into the box). `:disabled`, `tree` and
  assistive technology show it on the controls and on the box, not on the texts
  between.
- **Checkboxes and toggles** (`checkbox.odin`): a click or Space flips them
  (a Change event); `is_checked`/`set_checked`; `:checked` in CSS, `checked` in
  the tree. A checkbox over several things some of which are checked is neither
  (`set_indeterminate`, `:indeterminate`, "mixed" to assistive technology), until
  a click checks it. The indicator is drawn before the label (in its reading order: at the
  right in right-to-left text, where an on toggle's knob is at the left), filled with an opaque
  `accent-color` when checked.
- **Dropdowns** (`dropdown.odin`): `dropdown(options, selected)`;
  `selected_index`/`set_selected_index`, `get_text` for the option. With
  `selected` -1 none is chosen and it shows its `placeholder`
  (`:placeholder-shown`), until the user, who cannot go back to none, chooses.
  `set_option_disabled` takes an option from the user (also of a radio group or
  tabs, whose items have the state themselves): keys and type-ahead pass it by. Opening one
  builds its popup as real child nodes (flagged `Popup`): `option` nodes,
  their own kind so an app's `button` rules cannot restyle them. CSS styles
  them, `tree` shows them and clicks reach them; layout places the popup
  with its own rule (below, or above when it fits only there or has more room there) instead of
  insets.
  A dropdown without options has no popup to open. While open it acts on
  plain keys only (Tab, with or without Shift, closes it). Popup nodes take
  no focus: the dropdown keeps it, and moving focus or
  pressing outside closes the popup, as does the window losing the focus. It
  opens scrolled to the current option, and the pointer on an option moves the
  highlight there. Leaf nodes measure and place their
  out-of-flow children for this (a displayed one that nothing else places (not
  a popup, absolute or fixed), such as a closed submenu an app sheet shows,
  sits at the leaf's content start at its own size; one that is not
  displayed collapses to that point). What is typed on it (the
  `char` of its keys: any script) finds an option by type-ahead
  (`typeahead_find`, shared with
  menus): the typed prefix (reset after TYPEAHEAD_MS, 1000, of clock time
  between characters) goes to the next option starting with it, case
  ignored (a space only where an option goes on with it: else it is the key), the same letter again to the one after; closed that chooses it
  (a Change event), open it moves the highlight. PageUp/PageDown move the
  open popup's highlight by as many options as its box shows.
- **Sliders** (`slider.odin`): `slider(value, min, max, step)`;
  `slider_value`/`set_slider_value`, `slider_range`/`set_slider_range`
  (keeps the step, re-snaps the value). Values snap to `min` plus a multiple
  of `step` (rounded to the decimals the step and `min` have, so 0.1 steps
  add up exactly and `min = 0.25, step = 1` gives 0.25, 1.25, ...) and keep
  inside the range. The node's text is the formatted value, so
  the tree, `expect` and diffs need nothing slider-specific; the snapshot
  adds the range and step. A press moves the thumb to the pointer (or
  grabs it where it was pressed) and drags it until the release; each move
  that changes the value is a Change event (no separate input/change pair
  as in HTML). `slider_track` says which way it runs: along the longer side of
  its content box, from the left (the right in right-to-left text) or up. A
  finger that moves along it drags it; one that moves across scrolls.
- **Radio groups and tabs** (`choice.odin`): `radio_group(options,
  selected)` builds a `radio` per option; `tabs(labels, panels, selected)`
  a `tab-list` of `tab`s and a `tab-panel` around each panel. Both take
  `disabled`, `tooltip` and `label` like the other controls. The group
  node holds the options and the choice (its text is the chosen option, so
  `expect #size Large` works); the chosen item and panel carry the
  `Checked` flag, which the UA sheet uses to show the panel. A click on an
  item or arrow keys choose it (a Change event on the group);
  `selected_index`/`set_selected_index` and the `choose` command work as for
  dropdowns. Each group is one Tab stop (the chosen item, else the first
  that can take focus); arrows move focus and choice together, as in
  browsers, to the item on that side as layout put them.
- **Dialogs** (`dialog.odin`): `dialog(children)` is hidden until
  `open_dialog`; `close_dialog`, `is_dialog_open`. Open, it has the `Open`
  flag (`:open`, `open` in the tree), which the UA sheet makes a fixed
  layer; layout centers it in the window within its min/max sizes, and
  paint draws its `::backdrop` (UA sheet: black at 40%) under it.
  Modality is enforced in two places: hit testing sends any point outside
  the top dialog (except the title bar) to the dialog itself, so clicks,
  hovers and wheels behind it go nowhere and `click` reports `covered`, and
  scrolling (the wheel, PageUp/PageDown, scrollbars) is not handed on past
  the dialog to what is behind it;
  `focusable` refuses nodes outside it, so Tab cycles inside (a popover opened
  over it is within reach too, wherever it is in the tree, and closes with it:
  an app's one context menu). Opening
  focuses its first control (with its focus ring unless a press led to it, as
  for all the focus an app gives: `by_pointer`) and remembers the focused node
  (that of a popover it closes: what that would have given the focus back to; and whether it
  showed its focus ring) and ends a drag, press or text selection begun
  behind it, without acting on it;
  closing gives focus back as it was, and closing a dialog under the top one
  leaves focus alone and hands its return point to the dialog above. Escape closes the top dialog and reports a `Close` event
  (the app's own `close_dialog` reports none), and so does a press outside
  one made with `light_dismiss = true` (`backdrop_press`; a popup or popover
  open over it goes first, and the release acts on nothing). Open dialogs form a stack,
  and paint in its order: among layers of one z-index an open dialog paints
  above the rest, and open dialogs in the order they opened, whatever their
  order in the tree, so the dialog on top on screen is the one that has
  focus and takes the pointer (dialogs in different stacking contexts stack
  as their contexts do).
  Dropdown popups use `z-index: 3000`, above dialogs (2000), so a
  dropdown in a dialog opens over it.
- **Popovers and menus** (`popover.odin`): `popover(children)` and
  `menu(items)` are hidden until `open_popover(ui, node, anchor, side)`
  (against a node: `Popover_Side` `.Below`, `.Above`, `.Start`, `.End`) or
  `open_popover_at(ui, node, pos)` (at a window point: a context menu, which
  the app opens where its right click was); `close_popover`,
  `is_popover_open`. Open, they have the `Open` flag (`:open`), which the UA
  sheet makes a fixed layer at `z-index: 3000`. Layout skips them while
  arranging their parent and places them once the whole tree is arranged and
  the paragraphs' spans placed (`place_overlays`, from the bottom of the
  stack, then the tooltip), so the anchor's box is final whatever their order
  in the tree, a link's too; the shared rule
  (`anchor_side`, `anchor_align` in `position.odin`, which the dropdown's
  popup and the tooltip use too) puts the box on its side of the anchor
  (4px away; from a point, at it), on the other side when it does not fit
  and that side has more room (as long as that room: it scrolls), aligned
  with the anchor's start across (beside it, its content level with the
  anchor), moved back into the window. A popover anchored in a scroll
  container follows it (`overlays_stale`). Not modal: opening moves focus
  into it (a popover's first control, else focus stays; a menu itself)
  and notes where focus was; with `take_focus = false` (both procs) focus
  stays where it is, for an input's suggestions (a combobox): opened
  against the input, which holds it as its anchor, it stays open while
  the input keeps focus and typing, and a click on a control in it
  focuses that control and reports its Action with it still open. Open
  ones form a stack (`UI.popovers`),
  each holding or anchoring the next; opening one closes those holding
  neither it nor its anchor (the app's doing: no events), as a dialog
  opening closes those outside it. The user closes them: Escape the top
  one (focus goes back), a press outside one and its anchor, or focus
  moving out of both (focus stays where the user put it; Tab goes on from the
  anchor, wherever the popover is in the tree), each with a
  `Close` event on what the app opened (not on submenus). A press on the
  anchor leaves it open, so the button that opened it can close it. A
  removed anchor leaves it where the anchor was.
  Menus hold `menu_item(text, msg)`s (controls: a click, Enter or Space
  report their action after the menus close and focus goes back),
  `separator`s and `submenu(text, items)`s (an item holding a `menu`, which
  opens at its end side). Items are no Tab stops: Up/Down (wrapping),
  Home/End and type-ahead move focus through the items that can take it;
  Right (Left in right-to-left text) or Enter opens a submenu with focus on
  its first item, Left closes it, Tab closes the menus and moves on from
  where they opened; the window losing the focus closes them too. An item that
  goes or is disabled leaves the focus to its menu. The pointer moving on an item focuses it (without
  `:focus-visible`) and opens its submenu at once, so runs stay
  deterministic. Only on the straight way from an item to its open submenu
  (between the lines to the corners of the submenu's near side, `menu_aims`)
  do the items it crosses wait: they count once the pointer turns away or
  rests on one for MENU_AIM_MS (250) on the UI clock; a press inside a menu on what takes no focus leaves focus
  alone. The submenu's arrow is painted in the item's end padding, as the
  dropdown's chevron.
- **Tooltips** (`tooltip.odin`): `set_tooltip`/`get_tooltip`, or the `tooltip`
  parameter of `text` and the control builders. Hover tracking (the end of
  `set_state_chain` for `Hover`) picks the nearest node with a tooltip at
  or above the hovered one and notes the clock; `update` builds a
  `tooltip` node under the window once TOOLTIP_DELAY_MS (500) passed on
  the UI clock, and layout places it under its node (above when it only
  fits there). Hit testing skips it. A press, key or wheel dismisses it
  until the pointer reaches another node, and so does its owner becoming
  hidden or covered by a dialog (checked after each update's styles, like
  focus): a pending tooltip then stops waiting, so it wakes nothing. The wait loop wakes for a
  pending tooltip (`next_tick_ms`); on a paused clock only `clock step`
  shows it, so runs stay deterministic. Keyboard focus shows it too
  (WAI-ARIA's tooltip pattern, `tooltip_focus` from `set_focus`): a node
  focused from the keyboard with a tooltip becomes its owner with the same
  delay, until focus leaves it (the pointer reaching a node without a
  tooltip leaves it be); Escape while one shows only hides it (WCAG 1.4.13).
- **Virtual lists** (`list.odin`): `list(count, row_height)` stands for
  `count` fixed-height rows but holds nodes only for those in view plus
  LIST_OVERSCAN (3) each side. After layout, `update` realizes each list:
  rows that left the view are removed, rows that entered are built as empty
  `row.list-row` nodes (flag `List_Row`, their index in `row_index`) and
  announced with a `Fill` event (`ev.index`); the app adds their content.
  Then the new rows are styled and laid out in the same update. Layout
  places rows at `index × row_height` from the first row built, and the
  scroll shift is relative to it too (a window coordinate of 1e8 px is not
  exact in f32, the offset from the rows in view is), and measures the list
  as all its rows; the scroll range covers them all. `clickable(list(...), msg)`
  makes every row a clickable box: its Action event has the row as `ev.node`
  and its index as `ev.action.data` (the list node itself carries no action),
  and the list one Tab stop (`list_keys.odin`): its current row (the one that
  had the focus last, or that the app selected: `set_row_selected`), from which
  the arrow, Home, End and page keys move the focus to other rows, built as they
  scroll in, and Tab to the row's own controls.
  `set_list_count`, `refresh_list` (rebuild the rows in view, which stay where
  they are), `list_row`, `scroll_to_row`. `insert_rows` and `remove_rows` say
  that rows came or went at an index: the built ones move to their new index with
  their content, and the first row in view stays in its place (`list_place`,
  `list_hold`), so older messages can come in above what is read. `.Follow_End`
  keeps a list that is scrolled to its end there (`list_follows`, from the offset
  and the limit alone), through new rows, taller ones and a smaller view.
  `wait` hands events `update` made to the app before it answers commands,
  so a reply (and the next screenshot) shows filled rows; a row removed
  before the app filled it takes its Fill event along, unless the app is
  already handling the batch that announced it (the event stays in the
  batch; `is_valid(ui, ev.node)` tells). Rows are fixed height unless the list
  has `.Variable` (below). A row that holds keyboard focus is *pinned*: it
  stays (kept after the rows in view, or before them, in index order; the
  snapshot says `pinned=N`) when it scrolls out of the range, until focus
  leaves it (`list_blurred`), so typing in a field of a row is not lost by
  scrolling away.
  `list(..., options = {...})` / `set_list_options`:
  `.Recycle` makes rows that leave the view the rows that enter it, content
  included: the Fill event's row may already hold the previous row's
  children (the app updates them in place: `set_text`, `set_class` ...; the
  row has no children when it is new). The list holds as many rows as the
  view needed at most (`span`), so leaving rows match entering ones; events
  not handled yet for the content that went are dropped, and what the UI
  held of it (a press, the text selection, an open dropdown, the tooltip)
  lets go (`recycle_row`). Nothing is styled again for a row whose content
  keeps its shape (on a 100,000-row list with a label and a button per row, 3
  wheel steps of about 2 rows: cascades per step 7 -> 1). `.Variable` makes
  rows as tall as their content; `row_height` is the estimate for rows not
  measured yet. A row is measured when it has content (`list_content_length`,
  from the layout's measure pass), its height kept in a Fenwick tree over
  (measured - estimate) in the list's state, so a row's offset and the row at
  an offset are O(log n) (`list_offset`, `row_find`); memory is 12 bytes per
  row, only for lists that use it. The first row in view is the anchor: as
  rows above it are measured, the scroll offset moves by the difference so
  what the user looks at stays put. An empty (not yet filled) row holds its
  estimate's place. `scroll_to_row` on a variable list keeps the row's edge at
  the view's edge (`goto_row`) while the rows around it get filled and
  measured, until the user scrolls; with `scroll-behavior: smooth` the glide
  follows the row's edge as it is measured. `list_row_span` reads what is
  known of a row's top and height. Keep the estimate at most the smallest
  row: a larger one leaves the view short of rows until they are measured
  (the layout runs again, and the next update builds more).
- **Actions**: Odin has no closures, so a button stores an enum value
  (`typeid` + integer + name) and an integer payload (`data`: an index, say,
  for many nodes sharing one message; `ev.action.data`).
  `action(ev, Msg) -> (Msg, bool)` decodes it.
  Exhaustive `switch` on the enum makes unhandled messages a compile error.
  Any node can carry one; a `col` or `row` that does (`clickable`) acts as
  a button (`is_clickable_box`): it is operable (`is_operable`: focus,
  `:enabled`, `check`, labeled screenshots, recording by key), Enter and
  Space press it (Space once, however long it is held), it is a Button to accessibility, and `auto` resolves to
  the pointer cursor over it. Clicks go to `actionable`: the nearest node
  with an action at or above the one hit, stopping at a control without
  one, so a button or input inside a clickable box keeps its own clicks. A
  press inside a clickable box focuses the box and starts no text
  selection.
- **Timers** (`timer.odin`): `every`/`after` keep a list on the UI (due
  clock ms, interval, Action with the `data` they were given, as a
  button's); `is_timer_active` tells whether one will fire again; `update`
  turns each due one into an Action event without a node, carrying the
  `Timer` (`ev.timer`), at most once per update (a late or long step
  coalesces; a repeating timer keeps its phase when on time, else counts
  from now). `stop_timer` also cancels the timer's events not yet handled
  (the rest of the batch the app is working through becomes empty Action
  events, later ones are dropped); due times saturate instead of wrapping,
  and the wait is capped at max(i32) ms. `next_tick_ms` wakes the loop for the next one on a running
  clock; on a paused one only `clock step` reaches them. The `clock`
  command's `update` fires them, so `run_step`/`control_process` see events
  and hand them to the app before the next command; the web frame loop and
  `gler_run` dispatch them likewise.
- **Posts** (`post.odin`): `post(ui, msg, data)` is the one procedure any
  thread may call. It appends an Action to a queue under a mutex (the queue
  is on the default allocator, as `ui.allocator` need not be thread-safe)
  and wakes the main thread when the queue was empty: a window by
  `window_wake`, a headless app by a pipe its `poll()` includes
  (`control_wake`), a commands file's `wait` by a condition variable, a
  browser page (where a JavaScript callback posts) by asking for a frame.
  `update` turns what was posted into Action events, in order, about the
  `owner` given or no node. The app must end its posting threads before
  `destroy`.
- **Widgets** (`widget.odin`): what a UI kit composes of the built-in
  controls. `widget(desc, state, on_event, on_remove, on_mount)` puts a pointer in the
  node's `Node_Ext` to one block: the two procedures and a copy of the
  state, made after the children are built, so `ref`s into it are filled in.
  `on_mount` runs once the whole mount is built and its labels resolved
  (`widgets_mounted`, from `build_desc`), parts before what holds them, so it
  may use any procedure of the UI; what it mounts is told before that
  `mount` returns.
  `take_batch` walks from each event's node up to the nearest widget
  (`widget_for`) and on to the ones around it until one consumes the event
  (`widget_dispatch`); what none does is the app's. The order of events
  holds: a batch for the app ends where a widget's event follows, and the
  next one starts after it (but rows to fill come together, or a list in a
  widget would take a batch and an update a row). `raise` reports to the widgets around and the
  app with the app's own enum (`make_action`). A timer or a post with an
  `owner` is about that node, so it reaches its widget and goes when the
  node does. A widget that removes itself in its handler is freed when that
  returns; `destroy` frees all of them first, as `on_remove` is where their
  threads end. An app without widgets (`UI.widgets` is 0) swaps its event
  lists as before. There are no hooks on all events: an app-wide shortcut is
  the app's to handle, so two kits cannot claim the same one.
- **File dialogs** (`file_dialog.odin`): one request at a time
  (`UI.file_request`), answered by the platform's dialog or by the `files`
  command, as an Action event with `files` (`Event_Source.Files`). While a
  command's reply waits, and without a window, no system dialog shows: an
  agent could not reach it. SDL calls back from any thread, maybe after the
  UI is gone: a `File_Call` outlives both and is freed by whichever is last.
  While one shows, the loop wakes every 100 ms, as SDL hears a portal only
  when asked for events.
- **Loop**: the app owns it. `wait` updates dirty stages, runs commands (from
  a commands file or the control socket), draws the window if the
  frame changed, then sleeps until there is input or a command. The events
  raised since the last batch (including those before the first `wait`) are
  the next batch: `wait` returns true with them and `poll` returns exactly
  those, in order, and they do not change or move while the app handles
  them. What the app's own calls raise meanwhile (`focus`, `open_dialog`,
  `click` and the like run `update`, which announces a list's rows and fires
  due timers) is not in that batch and not lost: it is the next one, and
  `wait` hands it over before it answers any command. Timer events and
  posts are the exception: a timer repeats by itself and a thread may post
  without end, so when a batch of only those
  follows a batch `wait` returned straight from `update`, `wait` first gives
  commands, the socket, input (one non-blocking poll) and the frame their
  turn, so a handler slower than its timer cannot starve them or the
  window's close. One that makes other events each time too (a tick that
  scrolls a list, whose rows are to fill) is stopped by a count and a time:
  after 8 such batches in a row that took 100 ms they get their turn
  whatever comes next. (`web_dispatch` does the same between page events.) Without a `wait` (tests that drive the UI
  themselves) `poll` shows the events raised since they were last cleared.
  With no window and no commands, `wait` returns false at once. Closing the
  window ends the loop.
- **Window**: opens by default (SDL3: Wayland and X11 on Linux; macOS and
  Windows through the same code, see "Platforms"). No window
  with `Config.no_window`, `Config.headless` or commands (`run`).
  On Windows an app is a console program, so that `run`, `ctl` and
  `--headless` print to the terminal that waits for them; opening its window
  it lets go of a console that Windows opened for it alone (a double click;
  `sys_console_let_go`), and what it prints then goes nowhere. One started
  from a terminal keeps it. That console shows for a moment: with
  the manifest of `tools/windows.rc` in the program (`-resource:`, as
  `make release` builds), Windows 11 24H2 and later open none.
  `Config.min_size` is the smallest the user (or the `size` command) can
  make it, and the opening size grows to it; `fixed_size` stops the user
  resizing it (no resize edges, no maximize, no maximize button on
  Gler's bar; the `size` command still does) and `maximized` opens it
  maximized. `create` prints why a
  window cannot open (no display, no GPU) and exits; `try_create` returns
  that as an error string instead (also for `headless` with
  `no_control`, and a socket `--control` asked for), with no UI left
  over.
  SDL mouse events feed `pointer_move/down/up`; window size changes resize
  the layout (the `size` command resizes the window, and the window manager
  has the last word). The scale (device px per CSS px) is the pixel density
  where SDL's window coordinates are logical (Wayland, macOS), and the
  window's display scale where they are pixels (X11, Windows: Xft.dpi, the
  scale setting); there the window's size, pointer positions, hit tests
  and the IME's area go between pixels and CSS px by that scale
  (`window_sync_size`). The control socket works with the window open: a
  helper thread, the window's watcher (`fd_watch.odin`), waits on the
  sockets and wakes the event loop; commands run on the main thread. It is
  one thread for every descriptor the app serves (the control socket's
  listener and clients, the accessibility bus), started with the first and
  stopped when none is left: an app without either has none. Woken, the
  main thread serves the sockets at once and the bus in the same turn of
  `wait`, then answers (`watcher_answer`), and the watcher polls the set as
  it is then; unanswered, it wakes the window again every 50 ms (SDL's
  queue may have been full). Before the main thread closes or switches a
  descriptor of the set it holds the watcher out of poll() and lets it go
  with the new set (`watcher_hold`, `watcher_release`), so no thread polls a
  closed descriptor, or another file that got its number.
- **Title bar** (`titlebar.odin`): the window is borderless and Gler draws
  its own bar, as Tern does: `row #titlebar` with `#window-title` and the
  buttons `#window-minimize`, `#window-maximize`, `#window-close`, built as
  the root's first child when the window opens (headless and `run` have
  none). UA rules give it the app's background and text color; app CSS can
  restyle it. Its buttons are handled by Gler (never Action events), take
  no focus and are skipped by Tab. SDL's hit test makes the bar drag the
  window and the 6 px edges resize it, natively on every platform (not a
  `fixed_size` window, whose bar has no maximize button either).
  `Config.titlebar` / `--titlebar`: `gler` (default), `system` (platform
  decorations), `none`. With `none` an app can make its own top row the
  bar: `set_window_handle(ui, node)` has the same hit test drag the window
  there, but for the controls in it, and while a menu, popover or dropdown
  is open a press on it closes that instead. Under an open dialog it still moves the
  window, as Gler's bar does; its controls are the app's and covered like the rest. On Linux SDL is asked for Wayland first: by itself
  it picks Xwayland on compositors without `wp_fifo_v1` (niri), which only
  matters for GL/Vulkan FIFO pacing, not our Mailbox wgpu surface.
- **Input**: `pointer_move/down/up` and `click(ui, node)` go through hit
  testing, so `:hover`/`:active` and covered or disabled targets behave as
  with a real mouse. `pointer_down/up` take a `Mouse_Button` and the `Mods`
  held: the left button presses (an Action carries the modifiers of its
  click; Shift+press extends the selection of the field or text holding
  it), the right one focuses as a press does (a field takes the caret there
  unless the press is on its selection) and raises `Context_Menu`, the
  middle, back and forward ones raise `Aux_Click` when released on the node
  they went down on; only the left one makes `:active`. A press of any
  button outside an open dropdown, popover or menu closes it; the right
  button inside a menu does nothing. Moving `:hover` or `:active` touches only the chain
  that holds it and the new one (`set_state_chain` keeps each chain), not
  every node. A `click` command calls the same `click`. A press, a
  scrollbar, slider or resize drag in progress ends with the node it is on
  (the UI holds them, as selection, focus, the open dropdown and the
  tooltip, by handle): the release acts on nothing, not on a node that took
  the index.
- **Events** (`poll`): `Action` (a button, a clickable box, a timer, a post), `Key`
  (a key nothing in the UI used: shortcuts; `is_key(ev, .S, {PRIMARY_MOD})`; `command`
  is what it does in a field on this system, `Edit_Command`, for an app that edits
  text of its own),
  `Change` (the user changed an input's value), `Submit` (Enter in an
  input), `Close` (the user closed a dialog with Escape, or a popover or
  menu: Escape, a press outside, focus leaving), `Fill` (a
  virtual list row came into view: add its content), `Focus` and `Blur`
  (keyboard focus moved: the node that lost it first), `Double_Click` (the
  second click of a run, after its own Action), `Context_Menu` (the right
  button, the Menu key or Shift+F10: `pos` is where to show a menu),
  `Aux_Click` (`button`: middle, back, forward; not a middle press that pasted
  the primary selection into a field), `Drag_Start` and `Drag_End`
  (something dragged out of the app), `Drop` (`files`, `text`
  dropped at `pos`; text dropped on an editable input or textarea goes in
  where it fell instead, focused and selected, with a Change event:
  `drop_text`) and `Transition_End` (`prop`: a transition of the node
  ran to its end; see `docs/CSS.md`, "Transitions"), `Animation_Iteration`
  and `Animation_End` (`text`: the animation's name; "Animations"),
  `Scroll` (a container `set_track_scroll` watches shows another part of its
  content), `Window_Focus` and `Window_Blur` (the window took or lost the keyboard's
  focus) and `Close_Request` (the user asked to close it). Pointer events name the node under the pointer, or
  the control or clickable box it is in (`event_target`), and carry `pos`
  and `mods`. A `Drop` event's files and text belong to the UI until the
  batch holding it is handled (`clear_events` lets them go, from `wait`,
  `take_batch` and node removal): on the desktop a file is its path
  (`read_file` reads it), in a browser its name and contents (up to
  `MAX_DROP_BYTES`, read by `gler.js` before the drop reaches the
  module). Events carry the node
  (none for timers and posts); the app reads values with `get_text`. Removing a node
  drops the events about it the app was not handed yet (not `Key`,
  `Pointer_Cancel` or `Select` events).
- **Pointer tracking** (`set_track_pointer(ui, node, true)`, a bit in
  `Node_Data.bits`): for what follows the pointer and that the app builds
  (color pads, two-thumb sliders, knobs, split-pane dividers, dragging
  rows). A left press on the node, or on what it holds outside any control
  or clickable box, raises `Pointer_Down` (`mods`; `index`: the clicks in a
  row) instead of clicking: it focuses the node if it can take focus, else
  blurs, drops the text selection, and nothing clicks (no `Action` or
  `Double_Click`, also not of a clickable box around it). The node then
  holds the pointer (`UI.tracking`) until the release: every move while it
  does is a `Pointer_Move`, wherever it is (outside the node, outside the
  window), the release a `Pointer_Up` (`mods`). Each carries `pos` and
  `local` (`pos` in the node's border box, through its transforms, so the
  app needs no layout to place a thumb). `Pointer_Cancel` ends a hold
  without a release: `pointer_cancel` (the platform took the pointer, the
  window lost focus), the node removed (its handle is then stale: the event
  stays, `is_valid` says it went), disabled or no longer tracking, a list row
  holding it recycled, a dialog opening; `pos` is the last point. Moves with
  no button held raise nothing (`:hover` reports them), hover and `:active`
  go by hit testing as before, and Escape is a key like any other (the app
  can revert its drag on its `Key` event). The other buttons keep
  `Context_Menu` and `Aux_Click`. One finger that goes down on such a node
  presses it at once (`touch_down`: no scroll, no tap; with `finger_scrolls` it
  scrolls, and only a tap presses it), so touch, the
  browser and the `click`, `drag`, `down`, `move` and `up` commands all go
  through `pointer_down/move/up`. A recording writes a press on it by its
  point (`click X Y`, or `down` and `up` for a drag: its replay has one
  `Pointer_Move` to the release point).
- **A finger held still** (`touch_hold.odin`, 500 ms): on text it is the left
  button pressed twice (a word, more of them as it moves on) and, lifted, opens
  a menu of what to do with the selection (`#window-edit`, Gler's own like the
  title bar: its choices are the editing keys), elsewhere the right button; so it is on
  the text of a node that tracks the pointer (a row with `finger_scrolls`), whose presses are the left button's.
- **Zooming** (`zoom.odin`, `set_zoomable`): a pinch over a zoomable node, or the
  wheel with Primary held, is a Zoom event (`zoom` the factor since the last,
  `pos` the middle, `moved` how far that came); what it scales is the app's. A
  touchpad's pinch comes from SDL (3.4's events, whose scale runs on from the
  start of the pinch on Wayland and X11), from Windows and browsers as a wheel
  with Ctrl held; a touch screen's from its two fingers
  (`touch_second_down`: over something zoomable the second one calls off what
  the first began). In a browser a touchpad's pinch over anything else zooms the page.
- **Dragging out** (`drag_out.odin`, `set_draggable`): a left press on a
  draggable node that moves 3 px is a `Drag_Start` event instead of a click or a
  selection; the app answers in its handler with `start_drag(ui, text, files,
  image)`, and the system has the mouse from there until `Drag_End` (`dropped`:
  something took it). Always a copy. SDL has no drags, so each system has a file:
  Wayland (`drag_wayland_linux.odin`: a data source, started with the press's
  serial from a `wl_pointer` of our own; a drop on the app's own windows is taken
  from our data device, the only one GNOME tells, not from SDL's; files go without the text beside them,
  which SDL's receiving end mixes up), X11 (`drag_x11_linux.odin`: XDND on a
  connection of its own, without a picture; data up to the server's largest
  request, 16 MB), Windows (`drag_windows.odin`: `SHDoDragDrop`, a loop of OLE's
  during which the window draws nothing new), macOS (`drag_darwin.odin`:
  `NSDraggingSession`) and browsers (the page's `dragstart` asks the core at
  once; no files, an image as a file). On Linux a thread hands the data over: the
  place dropped on may be the window itself, waiting for it. Without a window,
  and for the `drag` command, the release drops it on the node there. A finger
  scrolls as before.
- **Focus**: enabled, visible buttons, clickable boxes, inputs and
  editable paragraphs.
  Tab/Shift+Tab walk them in tree order; a click focuses what it presses
  (or the clickable box around it) and blurs otherwise;
  `focus`/`blur`/`focused`. Keyboard focus matches `:focus-visible` (clicked
  buttons only `:focus`); removing or disabling the focused node blurs, and `update` blurs the
  focused node once styles hide it (`display: none` or `visibility: hidden`
  on it or an ancestor) or an open dialog makes it unreachable, like the
  browsers' focus fixup. `set_tab_stop(ui, node, false)` (the
  `No_Tab_Stop` bit) takes a node out of the Tab order (`is_tab_stop`: Tab
  and a dialog's or popover's first focus pass it by) while a click or
  `focus` still focuses it, for roving focus in a composite (a toolbar,
  tree, grid: one item a Tab stop, arrows move `focus` among the rest).
- **Keys**: `key_down(ui, key, mods)` with layout-independent `Key` names and
  `Mods` (`PRIMARY_MOD` = Cmd on macOS, Ctrl elsewhere). The focused input
  takes editing keys and printable keys (their text arrives separately
  through `text_input`, as SDL and IMEs deliver it); Tab moves focus; Enter
  and Space press the focused button or clickable box; the rest become Key
  events. A printable key with Ctrl+Alt into a field whose text follows
  (`text_input` before the next key or `wait`) is AltGr typing, which
  Windows reports as Ctrl+Alt: the text takes its Key event back
  (`take_back_altgr`) and a recording keeps the text alone; one that types
  nothing stays a key.
- **Inputs**: the value is the node's text; caret and anchor are byte
  offsets at rune boundaries (`selection`, `set_selection`). What a key does
  in a field is `edit_command`'s table, one per system (Linux, Windows, Mac:
  `Edit_State.edit_system`, in a browser the one it runs on): `docs/DRIVING.md`
  lists them. Editing: word
  moves, select all, double click (a word) and triple click (the line up to its
  line break; all of an input), drag selection, undo/redo
  (consecutive typing or deleting is one step; each field has its own
  history, `UI.histories`, kept while others have the focus and freed with
  it; a step holds the part of the text its edit replaced; `set_text` empties it, so undo never brings back the text of another
  record the field showed; it holds the latest 256 steps, all fields'
  together 8 MiB, the fields edited longest ago losing theirs first; the
  app's `replace_text` is a step too, focused or not; with no step left
  the key is the app's), copy,
  cut, paste (system clipboard with a window, an in-memory one without;
  the app's own through `clipboard` and `set_clipboard`; an image there and
  no text makes `primary+v` a Paste_Image event instead, wherever the focus is, and
  `clipboard_image` gives it as PNG: `clipboard_image.odin`; the formatting that other
  programs put beside the text is `clipboard_html`, which Gler's fields do not read: a paste with it
  into an editable paragraph of a document is the app's. `set_clipboard_html` puts text there with
  such formatting),
  IME composition (`set_preedit`) is drawn underlined at the caret (the clause
  the IME converts thicker) and is not part of the value until committed; it
  takes the place of a selection from its start. It ends when the value changes
  under it (an edit, `set_text`), and before the user moves the caret or the
  focus away, or presses the mouse anywhere, with what is composed typed where
  it was (`commit_preedit`: in Korean the last syllable is always composed; an
  IME that still commits it types nothing, `late_commit`); SDL gets the caret
  rect for the candidate window. The caret blinks on the UI clock (`clock.odin`).
  Fields can be password fields, read-only or limited in length
  (`input(password, read_only, max_length)`, `set_password`,
  `set_read_only`, `set_max_length`; `UI.fields` holds them, so other
  fields pay nothing). A password field shows a `PASSWORD_MASK` per
  grapheme (`display_text`; offsets map between the value and the mask:
  `shown_offset`, `value_offset`), which is all that the tree, `dump`,
  `expect`, screenshots and assistive technology (a password role) get;
  copy and cut do nothing, word moves and double clicks take the whole
  value, the IME is off and a recording leaves its typing out. A read-only
  field takes focus, selects and copies, shows no caret, and takes no
  typing, paste, cut, deletion, `fill`, `type` or accessibility edit; keys
  that would type reach the app (CSS `:read-only` / `:read-write`). A max
  length counts graphemes: what the user types, pastes, commits from an
  IME or sets through `fill` and assistive technology is cut to fit
  (`fit_max_length`, in `replace_range`); the app's `set_text` is not.
- **Editable paragraphs** (rich text, `rich_edit.odin`): a `para` built
  with `editable = true` (or `set_editable`) is a field whose value is its
  spans' text (`rich_text`, `rich_spans`; its own text moves into a first
  span without classes). Everything above applies (focus, caret and
  selection in its content's offsets, the keys, typing, IME, undo, the
  clipboard, drops, `type`, `key`, `fill`, `expect`, the tree's caret and
  selection, a text-area role with its value for assistive technology,
  `:read-write`), across span boundaries; `Field_Opts.rich` marks it, so a
  static paragraph pays only a kind check and an empty map lookup.
  Edits work on its spans as a list (`Rich_Seg`: text, classes, kind, a
  link's action, tooltip, label, the node), then put the list back
  (`rich_apply`: spans still in it keep their nodes and handles, the
  others go, new ones are built). Typing takes the style of the character
  before the caret (at the start, after it; a link is not extended: its
  neighbour, or a span with its classes), over a selection its first
  character's; deleting cuts spans, drops the empty ones and merges
  neighbours of one style (no ids); the app styles ranges
  (`rich_set_class`, `rich_has_class`, `rich_set_link`,
  `rich_clear_link`) and replaces them with styled runs (`rich_replace`,
  for splitting and joining paragraphs); a class set at a collapsed caret
  is what typing there takes next (`UI.typing`, until the caret moves).
  An undo step holds the spans (`Undo_Step.spans`). Copying from a
  paragraph with spans keeps the styled runs beside the clipboard's text
  (`UI.rich_clip`): a paste brings them while the clipboard still holds
  that text, else pastes plain text in the caret's style. The IME
  composition shows inside the span typing goes into (`preedit_host`:
  `run_text` and `node_runs` add it); at a caret with a pending style, in
  an empty span of that style made for it (`UI.preedit_span`, gone when
  the composition ends empty or the caret moves). Enter is Submit, Shift+Enter a line
  break; Backspace at the start, Delete at the end, and Up and Down past
  the first and last line are the app's Key events (to join, split or
  leave paragraphs). In a part of a document the app edits as one
  (`set_document_part`, a textarea too) so are Undo, Redo, Tab, Select All
  once all is selected, the arrows and deleting past either end, and pasting
  several lines (dropped, or pasted with the middle button: a Drop event with the
  `text`, the caret where it fell). Links in it are its text (no tab stop,
  a press edits), and a click reports their action too.
  The caret paints on its line (`paint_rich_caret`), and keys and typing
  scroll its clipping ancestors to keep it in view (`bring_into_view`
  with `caret`, as in every field; `caret_rect`, vertical text's mapped from its frame to the
  window, which the IME is told too).
- **Documents** (`document.odin`, `set_document_part(field, box)`): fields that the app
  edits as one text, a page made of paragraphs, name the box they are in, so
  that two documents in a window stay apart. A selection goes on from part to
  part: a drag, Shift with the arrows (Up and Down at the caret's x), with Primary+Home
  and End (the document's ends, without Shift too), a Shift press; `select_document`
  sets one. It is the text selection's model (`ui.selected`, `ui.spread`: each part's
  piece in its own `anchor` and `caret`, so painting, copying, `tree` and assistive
  technology read it as they do any), but the part it began in keeps the focus, so nothing
  changes hands while it is dragged; no caret shows, and an empty part shows a stretch of a
  space's width. Without Shift the arrows take the caret to its start or end. A Select event
  tells the app of each change, of a selection within one part too (`document_part_told`, once an
  update; an app puts a bar beside it with `text_offset_rect`), also when the part it began in is removed (what lies between
  two parts and is none, a picture, is the app's to show). A copy has a line for each part,
  empty ones too, but no password. What would change several parts is the app's: typing is a Replace event
  (`text` for `selection`; what was typed before the app looked comes as one),
  deleting, Enter, Tab, Cut and Paste are Key events (`command`), Copy and Cut having put the text on the
  clipboard. A soft keyboard's deletion in a browser, which comes as the field's new text, is a
  Backspace (`textarea_changed`). An input method that starts to compose over it does so at its start, after a Replace of
  ""; `rich_replace` or `replace_text` after the caret (joining what is left of the last part)
  leaves the composition be. Styling a part (`rich_set_class`) keeps the selection. A control that takes the focus leaves the selection for it to work on
  (`selected_text`, `document_selection`); another field, a press elsewhere, an end that goes, and
  `set_selection` in one of its parts end it; so do dropping text in it and `fill`. A paragraph
  made static is no part any more.
- **A field's menu**: a right press on a field, the Menu key and Shift+F10 raise
  `Context_Menu` as anywhere. When the app opened no popover, menu or dialog by
  the time it handled the event, Gler opens its own (Cut, Copy, Paste, Select
  all: `edit_menu_due`, before the next batch); an app that shows something
  else, or nothing, says `refuse_edit_menu`. The field keeps the focus, so its
  selection shows, but when a key opened the menu: then that is where the focus
  is. Not in a browser, where a page cannot read the clipboard to paste it.
- **Primary selection** (`PRIMARY_SELECTION`: Linux and the BSDs): what the user
  selected last, in a field or a text (never a password), is the system's
  primary selection, and the middle button pastes that where it presses a field;
  without a window Gler keeps its own. A recording holds the press, not what
  another app had selected.
- **Text selection** (`text_select.odin`): pressing a text node (unless
  `user-select: none`) selects within it (drag, double click word, triple
  click all) and removes focus; dragging on goes over the texts between, in
  document order, to the one under the pointer or nearest to it. A Shift
  press takes the selection to where it is. `primary+c` copies it when no
  input takes the key: a line per text, texts beside each
  other with a space between, a table's cells with a tab. One selection at a
  time: `ui.selected`, where it began, and `ui.spread`, where it ends and
  every text of it; each keeps its part in its `anchor` and `caret` (offsets
  in `content_text`: a paragraph's runs across its spans), which painting,
  `tree` and accessibility read. It stays in its dialog, popover or window,
  and passes over what takes presses (controls, clickable boxes, editable
  paragraphs) and `user-select: none`. A text between the ends that changes,
  comes or goes leaves it be (`spread_sync`); an end that changes or goes, or a
  press elsewhere, drops it, but a press on a control that acts (a button, a
  menu's item) leaves it for that to work on (`selected_text`, which
  also gives such a control what is selected in the field its focus came from:
  `ui.left_field`). In a virtual list it reaches the rows that are built:
  scrolling the one it began in away ends it.
- **Highlights** (`highlight.odin`, `set_highlights`): ranges of a text, a
  paragraph or a field shown as `::highlight(name)` styles them, without an
  edit: colors of a source, misspelled words, a search's finds. They change no
  width, so shaping, wrapping and layout never see them: `paint_line` takes a
  glyph's color from the range its letter is in, and backgrounds and
  decorations go under and over it. A name's look is cascaded with its node
  (`highlight_looks`); the ranges are cut where they overlap
  (`highlights_flatten`) and found per line by bisection. An edit moves them
  (`highlights_edited`: what differs between the two texts), so typing keeps
  colors in place until the app answers its Change event; `set_text` drops
  them. 12,000 ranges in a 240 KB textarea add 0.1 ms to a keystroke.
- **Scroll containers** (`overflow` not `visible`): layout places content as
  if unscrolled, then a pass clamps each `scroll` offset to the content's
  extent (the border boxes of everything whose nearest clipping box it is:
  what clipping children hold stays inside them, absolute boxes whose
  containing block is the scroller or a box inside it count, and text wider
  than its box where its lines are placed: right-to-left text to the left,
  centered text both ways) and shifts
  descendants, so rects stay in window coordinates. Paint
  keeps a clip stack (nested clips intersect; renderers see the window
  bounds of the current clip plus its rounded or rotated clip shapes: the
  innermost in `Draw_Clip.shape`, those around it in `outer`, unless one
  holds it whole, `raster.clip_holds`, and both renderers multiply their
  coverages, innermost first). A layer (own clip stack, `paint_layer`)
  starts from `layer_clip`, the bounds of its clip chain, plus each shaped
  clipping ancestor (`layer_clip_shape`, outermost first). Hit testing skips
  clipped content, rounded corners too (layers as well, by each shaped
  clip of their chain), and boxes
  with `pointer-events: none` (their descendants can still be hit). The wheel
  (`pointer_wheel`) scrolls the innermost container under the pointer that
  can move, at once; what it cannot take (it reached its end) goes on to
  the next container around it (scroll chaining), so turns in one direction
  add up and the window, the browser and recordings sum a run of turns at
  one position into one delta (not across a turn back, which an end's
  clamp would make differ). Animation frames come at the display's refresh interval
  (`frame_interval`, read from SDL; 16 ms otherwise) while something moves;
  a transition or animation in its delay wakes the loop at its start
  (`anim_next_ms`), and one inside a `display: none` subtree does not run.
  PageUp/PageDown scroll the one around the focus, and with nothing focused
  they, Up, Down, Home and End the one around the last press, else the
  largest that shows (`key_scroll`), so a page of text without a control
  reads from the keyboard; a key that moves nothing, and arrows on a focused
  control, are the app's Key events; focus and `click`
  scroll their target into view (`bring_into_view`). Programmatic scrolls (the `scroll` command,
  `scroll_to_row`, the app's `scroll_to` and `scroll_into_view`, which
  scrolls a node's clipping ancestors to show it without focusing it, as
  the `scroll` command does; `scroll_offset` reads it, `scroll_range` its
  end) follow `scroll-behavior`: smooth ones are `UI.smooth`
  entries eased along the clock with the transitions; any user scroll of the
  box stops one. The wheel eases too on a container with `scroll-behavior:
  smooth` (its notches only: `pointer_wheel`'s `precise` steps, a touchpad's or a
  finger's, move at once): each notch moves a glide's target on and the glide
  eases out over `WHEEL_SMOOTH_MS` (140), a `UI.smooth` entry with `wheel`
  set (`scroll_wheel_smooth`); the desktop tells a touchpad by its
  steps, which are no whole notches nor, on Linux, 120ths of one as a
  high-resolution wheel's (`wheel_is_fine`; macOS says it), a page by its `wheelDelta` (not a multiple of 120).
  A resizer (`resize.odin`, CSS `resize`) takes presses like
  a scrollbar; the size it is dragged to lives in `Node_Data.resized` and
  the cascade writes it over width and height. Snapshots compare unscrolled rects, so a
  diff reports one `scroll` line instead of every moved descendant.
  `node_at(ui, pos)` is the public hit test.
- **Scrollbars** (`scrollbar.odin`): overlay thumbs drawn after a scroll
  container's (or textarea's) content, not taking layout space. A press on
  one is handled before hit testing reaches the content under it; a thumb
  drag maps the pointer back to the scroll offset; the press is grabbed up to
  `SCROLLBAR_HIT` (12) px from the box's edge, so a thin bar is not a needle.
  A press on the track pages, and held goes on paging (every
  `HOLD_REPEAT_MS` after `HOLD_DELAY_MS`, until the thumb reaches the
  pointer: `track_hold_tick`). An auto bar shows while its box is hovered, a
  thumb dragged, or after either stopped or the box last scrolled (any way:
  `scroll_moved` pokes it) for `BAR_LINGER_MS`, fading out over `BAR_FADE_MS`
  (`bar_level`, painted as the bar's opacity; it appears at once, not
  eased, so a paused clock shows it deterministically). Dragging a selection
  past a scroller's edge scrolls it on each pointer move and, while the pointer
  rests there, on each frame by the clock (`autoscroll_tick`): up to 40 px per
  16 ms, less near the edge.
- **Touch and flicks** (`fling.odin`): one finger (SDL's `FINGER_*` of direct
  touch devices, the touch mouse events SDL adds are ignored; on the web the
  primary touch pointer, `gler_touch`) is a tap (a press and release where
  it went down; two close ones count as a double click) unless it moves 8
  px (`TOUCH_SLOP`): then it scrolls what is under where it went down by
  its steps (never eased), and when it lifts within 100 ms still faster than
  0.1 px/ms the content flicks on, slowing as e^(-t/325 ms) until under 0.02
  px/ms or nothing scrolls. A fling is closed form in the clock (`fling_tick`
  applies what the curve covered since the last frame, so frame timing does
  not change where it ends), asks for frames while it runs (`scroll_next_ms`
  in `anim_next_ms`) and is stopped by any press, wheel turn or finger. On
  Linux a touchpad's scroll also flicks on
  when it stops while still faster than 0.4 px/ms (no step for 45 ms:
  SDL reports no finger lifts; macOS and Windows send their own momentum as
  wheel events and the web page's browser does, so it is off there:
  `set_touchpad_momentum`). A finger never presses a scrollbar
  (`scrollbar_at` finds none for it) nor hovers one (`bar_hovered`).
- **Cursor**: `cursor_at(ui, pos)` resolves CSS `cursor` (auto by content);
  the window sets the SDL system cursor when it changes; `pick` reports it.
- **Positioning** (`position.odin`): absolute/fixed boxes leave the flex flow
  and are placed in their containing block (the nearest positioned or
  transformed ancestor; a fixed box's only a transformed one) after their
  parent's flow. One "clip chain" (`clip_parent`: parent, containing block,
  or none) drives clipping, scrolling (`scrolled`), visibility and hit
  testing, which is what lets a fixed dropdown escape a scroll container.
  `position: sticky` stays in the flow; the scroll pass offsets it (see
  Scrolling), and `scroll_shift`, which places overlays from their anchors
  before that pass, offsets it the same way.
  Stacking contexts nest (CSS 2.1 Appendix E): `scope_layers` lists a
  context's layers (positioned descendants and child contexts up to the next
  context) by z-index; paint and hit testing walk the same order, each layer cut by
  its own clip chain and not by its context's (`hit_layer`: a menu opened in a sticky
  cell shows past the scroll box that cuts the cell, and is hit there). Whether a
  node is a context, a layer, or not displayed is asked of every node by
  every paint and hit test, so it is kept as flags beside the style
  (`stacking_sync`, called where a node's style is stored); tests and
  `-debug` builds check the flags against the styles as they walk. Each
  context's sorted layers are kept between paints and hit tests
  (`Layer_Cache`): found again after a layout or a change of some node's
  stacking flags, and re-sorted when a kept layer's z-index changed (each
  use compares them); tests and `-debug` builds compare them with a fresh
  walk on every use. Sorting takes the UI as an argument (`sort_by_ctx`),
  never through the app's `context.user_ptr`.
- **Transforms** (`transform.odin`): a node's matrix (`node_matrix`: origin,
  translate, rotate, scale, the list) maps its layout box into its parent's
  space; layout never sees it. Paint carries the product down the tree as a
  `Draw_Transform` command (layers start from their ancestors' product);
  ink is the transformed bounds, so culling holds, and a style change that
  only moves ink (transform, shadow, outline) computes the ink again
  without a layout: that node's, then its ancestors' while theirs change
  with it (`ink_update`; the whole tree's past 32 such nodes), so a running
  animation costs what it moves, not a pass over every node. Hit testing
  maps the point through each transformed node's
  inverse; pointer handlers (text, sliders, scrollbars) use `to_local`, and
  `click`/`hover` aim at the transformed center (`to_screen`).
- **Usability checks** (`check_usability`, the `check` command): covered
  controls, small targets, cut-off text, nodes off the window, WCAG AA text
  contrast on the composited background. They read the same layout, styles
  and hit testing the app uses, so a problem found is one a person would hit.
- **Labeled screenshots** (`render(ui, labels = true)`, `screenshot NAME
  --labels`): an overlay drawn after the tree outlines every visible,
  reachable (not behind an open dialog) button and input, where it shows
  (through transforms), and tags it with its key, so an image maps straight to selectors.
- **Recording** (`start_recording`, the `record` command): hooks at the top
  of the public input procs write commands as input arrives (merging runs of
  typing, keys and wheel steps), so window input and API-driven input record
  the same way. While a command runs, its input is not recorded: the command
  line itself is. Buttons and inputs are recorded by node key; node keys are
  accepted wherever a selector is.
- **Replies wait for the app**: an input command records a snapshot, injects
  the input and returns from `wait` with the events; the reply (with the diff)
  goes out at the start of the next `wait`, after the app reacted. What a
  reply says is for a reader who pays per word (`diff_compact`): nodes are
  matched by handle, then by key under a parent that stayed, and what went,
  came or moved with its surroundings is summed up. When that left something
  out, every change is kept for the `diff` command.

An app hands its state and a handler to `gler.loop`, which calls the handler
with each round's events and destroys the UI when the app ends. It runs on
the desktop (a blocking `for wait(ui)` loop) and in the browser (`main`
returns; gler.js calls back in on input and on the animation frames the UI
asks for). An optional `on_quit` runs once as the app ends (the window
closed, which the app can refuse in its Close_Request event, `quit`, the
command of that name, the end of the commands, SIGINT or SIGTERM to an app
started with `--headless`: `end_on_signals`), before
the UI is destroyed, so it can read the nodes and save the app's state; in
a browser also when the page goes away (`pagehide`), where the page may
come back from the back/forward cache and go on:

```odin
gler.loop(ui, App{label = gler.find(ui, "count")}, proc(ui: ^gler.UI, app: ^App, events: []gler.Event) {
	for ev in events {
		msg := gler.action(ev, Msg) or_continue
		switch msg { /* ... */ }
	}
}, proc(ui: ^gler.UI, app: ^App) {
	save_settings(ui, app) // on_quit
})
```

Desktop-only programs and tests can drive the loop themselves:
`for gler.wait(ui) { for ev in gler.poll(ui) {...} }`.

### Windows

An app's windows are UIs of their own (`windows.odin`, `open_window`):
nearly all a `UI` holds (the tree, ids, styles, media queries, layout, focus,
overlays, undo) is one window's by nature, and a second UI costs under 1 ms and
1 MB. One UI with several roots would have put a window in every one of those
instead. So each window is styled, mounted and asked as the first is, and an
app with one window knows nothing of it.

- **Shared**, kept in the main window's UI (`UI.main`; for that one itself):
  the clock, the app value and its handler, what threads posted, the
  clipboard without a window, the control socket, the commands file, `wait`
  commands and the recording. `UI.windows` lists them all, the main one first.
- **One loop**: `wait` brings every window up to date, draws them, and waits
  once, for the nearest deadline of any (`next_tick_ms`, `window_wait_ms`).
  Each window has its own batch; `loop` calls the handler for each that has
  events, with its `ui`. A platform event for a window goes to its UI
  (`window_of_event`).
- **Closing**: a window that is to go has `quit` set (`close_window`, a
  Close_Request not refused) and is freed at the start of the next `wait`
  (`windows_reap`), after the app handled the batch, with the attached ones it
  opened. The main one's `quit` ends the app and frees them all. A close the
  user, `ask_to_close` or `ask_to_quit` asks for goes to the window first
  (`close_request`), then to those that would close with it, which get a
  Close_Request too (`source` .Opener, or .Quit when the app is to end); all
  close once each let it happen, and one `refuse_close` keeps them all
  (`UI.closing`, `close_settle`). Closings may overlap (the app, a document
  and its tool window asked at once): a window answers for one at a time, one
  that agreed counts for every closing it is part of, one that refused is asked
  again for a larger one, and one that goes meanwhile is not waited for.
  `close_window` and `quit` ask nobody.
- **Handles**: the generations of a window's nodes start at a number of its own
  (`gen_base`), so a node used with another window's `ui` is a stale handle
  there, and asserts, rather than another node.
- **GPU** (desktop): a further window takes references to the device, the
  shader and the pipelines the first made (`gpu_share`): 3 ms instead of the
  120 a device takes to start. Buffers, atlases and frame textures are its own.
  A lost device is lost for all (`Gpu_Status`): the first window that finds it
  starts another, which the rest then share.
- Every window joins the accessibility bus by itself on Linux: assistive
  technology sees one application for each.

`window_control.odin` has what an app does with a window (fullscreen,
maximized, hidden, its icon, its placement to open it there again). The core
keeps the state (`Window.fullscreen`, ...) as the platform last reported it;
without a window it changes at once, so tests see it.

## Styling

Real CSS syntax, a deliberate subset. Full reference with every supported
property: `docs/CSS.md`.

- Selectors: type (kind), `*`, `#id`, `.class`, simple pseudo-classes
  (states, structure), functional ones (`:not`, `:is`, `:where`, `:has`,
  `:nth-*`); combinators descendant, child, `+`, `~`; selector lists; a
  final pseudo-element. Matching runs right to left (`match_selector`);
  `:has()` searches the subtree (or later siblings) with the node as the
  anchor its relative selectors start from. A node is matched only against
  the selectors its rightmost compound allows: `Style_Index`
  (style_index.odin) files each selector under its rightmost compound's id,
  else first class, else element kind (`:root`: the root's), else under the
  keys of each selector of an `:is()` / `:where()` in it (`&` with a parent
  of several selectors is one) when each has one, else with those any node
  can match, per pseudo-element, rebuilt when a sheet is added, replaced or
  removed;
  `@media` rules stay filed and matching reads their `active` flag;
  `@container` rules stay filed too and are tested per node after their
  selector matches.
  `collect_matches` tests the node's buckets and keeps cascade order (a rule
  counts once, with its most specific matching selector). Each selector
  records what it reads beyond the node and its ancestors
  (`Selector_Reach`); a change of a class or state that a `:has()` argument
  tests on nodes outside the one it is asked of restyles the whole tree
  (`Invalidation.has_any`), and so does any tree change with such an argument
  in a sheet (`Style_Index.has_any`). An argument that reads only inside it
  (`Invalidation.has`, `.card:has(:checked)`) restyles the changed node's
  ancestors by where the `:has()` stands (`Style_Index.has`). During one
  pass the answer of each `:has()` for a node, and the positions
  `:nth-child(of S)` counts, are kept (`Match_Memo`). So are the
  last 16 kinds of styles computed: a node that matches the same
  declarations under a parent styled the same (the rows of a list) takes the
  style as it is (`Shared_Style`; not with `var()` or container units). A one-compound `:has(> X)`, `:has(+ X)` or
  `:has(~ X)` tests only the children, the next or the later siblings. One `:nth-child` in a sheet used to make every hover restyle
  all the hovered node's siblings, and every row a virtual list built
  restyle the whole list.
- Window input: pointer motion and wheel events that arrive together are
  coalesced (`window_wait`, `Pointer_Batch`) in the order they came: a run
  of motion events acts once, at the last position, and a run of wheel
  events at one position acts once, by the summed delta. Motion between two
  wheel turns, or a turn at another position, ends the run, so each turn
  scrolls what was under the pointer when it turned. All of it is flushed
  before any other event so a press sees the pointer where it is. In a
  browser `gler.js` holds them back the same way until the next frame or
  other input.
- Pseudo-elements: each compiled rule records its selectors'
  pseudo-elements, so a pass for one skips the others' rules. After a
  node's style, `pseudo_styles` cascades the pseudo-elements it can show
  and some rule matches on that node (inheriting from the node) into
  `Node_Data.pseudo`: one entry per pseudo-element some rule styled there
  (`pseudo_els`), so an input styled through `::placeholder` holds one style,
  not six; paint reads them with `pseudo_style`.
- Style storage: a `Style` (636 bytes) keeps its fields ordered by
  alignment, without padding. The values that take many bytes and that most
  nodes leave at their initial value (filters, transforms with
  translate/rotate/scale/origin, box and text shadows, border-image
  slice/width/outset, the text decorations in effect, corner radii,
  object-position) are records in `UI.pools` (style_pool.odin), and the
  style holds a record's index, 0 being the initial value, so the zero
  `Style` still means initial. Records are interned by their bytes: equal
  values share one index, so `same_layout`, `same_ink`, `same_inherited`
  and the byte comparisons of whole styles compare indices; readers take
  the record through the UI (`style_transform`, `style_shadows`...), and
  `style_records` (`computed_records` for a node) gives an app or test what
  a style holds, valid until the next `update`. A change to one
  property of a record (one corner's radius, `rotate`) interns the changed
  copy. Transitions and animations intern a record per frame they move: after
  `update`, a pool that has grown to twice what was in use at its last sweep
  (at least 256 records) is swept (`pools_collect`): the records no node's
  style, stored cascaded style (`anim_base`) or pseudo-element style holds
  go on a free list for reuse, so a running animation and reloaded sheets
  keep the pools bounded. Compiled declaration values (`Value`, 24 bytes)
  hold their large variants (shadow, transform and filter lists,
  border-image sides, object-position) by pointer into the sheet's arena,
  or into the var() parse store, which copies and frees them with the parse.
  The lists a style refers to by ref (backgrounds and masks, transitions and
  animations, grid templates, clip-path shapes, cursor images, content,
  counters, quotes, container names, font features and variations) are
  interned the same way, each kind in its own store with a hash index
  (`list_find`, `list_put`). They are swept (`lists_collect`, list_sweep.odin)
  after the update that follows a change of the sheets, and when they have
  grown to twice what was in use at the last sweep: the lists no style,
  `anim_base` entry, pseudo-element style, sheet value, keyframe, parsed
  `var()` value or variable-font instance refers to are freed and their slots
  reused. A sweep that frees a font-feature list drops the shape cache at
  the next update (its keys hold the ref). Grid line and area names
  (`UI.grid_names`, found through the hash map `grid_name_index`) are
  swept with them: those no style's `grid_lines`, sheet value or `var()`
  parse holds are freed and their slots reused (`grid_names_sweep`).
- Math functions (`calc.odin`): `calc()`, `min()`, `max()` and `clamp()` are
  folded and type-checked before a property parses its value:
  `split_components` (and `parse_grid`, on the raw tokens) replaces each
  outermost one by `fold_calc_tokens` with a single token, the number,
  percentage or dimension an expression that ends in one unit comes to, or,
  for one that mixes units, a dimension of the unit `(calc)` (no stylesheet
  can write it) whose number is the expression's index in
  `UI.pools.calcs` (parse_declaration puts the UI in `context.user_ptr` for
  `parse_length`, which turns the token into `Length{index, .Calc}`). So
  every parser that takes a length takes an expression, and the ones that
  test for `Dimension` need no change. A stored expression is a list of
  nodes (a sum of units' coefficients, `Add`, `Scale` by a number, `Min`,
  `Max`; at most 48). `compute_style` (`resolve_units`) resolves `em`, `rem`
  and the viewport units against the node's font size, the root's and the
  window (`calc_compute`): without a percentage left the result is a px
  length, one `px + %` term a px or a percentage length, anything else a
  new interned `.Calc` expression of px and % that layout resolves with
  `resolve` (`calc_px`, against the percentage's basis). Paddings and
  margins keep a linear expression as their px and % parts, anything else in
  `Style.edge_calc`. The expressions, parsed and computed, are swept with
  the other style records (`pools_sweep` marks the `.Calc` lengths of
  styles, records, sheets' values, `var()` parses and lists). Transitions hold every
  length as its px part and its percentage (`anim_length_parts`,
  `anim_pair`; `calc_from_linear` back), which interpolate apart, and change
  expressions of more than one term at once.
- Generated content (`generated.odin`): after styling, `generate_content`
  walks the tree in document order (element, ::before, children, ::after)
  keeping the counters in scope (an instance per reset, scoped to the
  resetting box's parent, as CSS 2.1: its descendants and later siblings)
  and the quote depth, and resolves `content`. A `display: none` box has no
  generated content and counts for no counter, and neither does anything
  under it: the walk does not enter it, and removes what was generated there
  when it stops displaying (`gen_clear`). While no `content` value reads
  counters or quotes (`Generated_Lists.ordered`), content depends on its
  node alone: the walk is replaced by a pass over the nodes that have
  generated content or ::before / ::after styles, each with its ancestors'
  `display` checked. A container's pseudo-element
  becomes a node of its own flagged `.Generated` (first or last child;
  `append_child` keeps app children before `::after`), styled with the
  pseudo-element's computed style (the style walk skips it); selectors
  (`sibling`, `first_element_child`), the node API, snapshots and checks
  skip such nodes and hit testing maps them to their element
  (`event_node`; only `cursor_spec_at` reads the box's own style). A
  text node's in-flow pseudo-elements become runs of its
  displayed text (`Node_Ext.gen_text`; `field_text` = before + own + after):
  `runs.odin` shapes each run in its style (`run_edges`, logical px with
  each inline box's edges), wraps and measures through `para_edges`, lays
  each line out in a box as tall as the runs on it (`line_boxes`, kept in its
  `Line_Box`), places a line's
  runs in visual order with its hyphen or "…" (`run_pieces`, which paint,
  highlights and hit testing share) and paints run by run
  (`paint_runs_line`); carets and selections offset by the ::before text
  (`gen_shift`).
- Spans (inline formatting context, `runs.odin`): a text node's `span` and
  `link` children are runs after its own text, generalizing the ::before /
  ::after runs from three to N: `node_runs` lists before, own, each
  displayed span, after (`Text_Run.node` and `.kind` name whose text and
  style each is, never a pointer into the node store: `run_style`), so
  wrapping, measuring, the line boxes, painting and hit testing are
  the same code; breaks fall anywhere in the paragraph's text, across span
  boundaries. Spans are real nodes (styled, matched, focused, in `tree` and
  the accessibility tree as links) but never boxes of the flow: measure and
  arrange skip them, `span_style` resets what an inline box cannot have, and
  they are never stacking contexts or layers. A span's text or style change
  marks its paragraph (`mark_layout`), which alone wraps again; arrange
  notes each paragraph it reaches (`UI.lay_paras`) and, once its lines are
  laid out, `place_spans` sets each span's rect to the bounds of its boxes
  (vertical text's mapped to the window), so CHECKED compares span rects
  and ink like any node's. Hit testing goes to `span_at` inside a paragraph
  (the span whose box on the line under the point spans it); `click` aims at
  a span's first box. Paint draws a paragraph a line at a time, as
  browsers paint line boxes (CSS 2.1 appendix E): the line's span boxes,
  the selection's highlight over them, the line's text shadows, then its
  text (`Runs_Part`), so a shadow is under its line's text and a later
  line's box or shadow can cover an earlier line's descenders; a span's own
  paint is only its outline around each box. A box's edge next to a `\n` is on the line the `\n`
  ends (`run_on_line`); an edge after a line's hanging spaces takes room
  in its width (`box_edges_from`).
- Cascade: `!important`, then cascade layer, then specificity, then sheet
  order, then rule order (`Match.key`: the layer's rank sits in the 7 bits
  above specificity, reversed for `!important`, `layer_key`). Layer names
  are shared by all sheets; `layer_order` (cascade_layer.odin) ranks them
  by first mention in an applying block, sublayers before their parent's
  own rules, rules in no layer above all (at most 127 ranks; past them the
  rest share the last, reported). It runs when sheets change and when an
  `@media` condition flips (a layer named only inside it moves). The
  built-in user-agent sheet (`gler:ua`) comes first, its rules (but the
  title bar's) in an anonymous layer, so any app rule beats them.
- The parser flattens nested rules (`&` becomes an `:is()` of the parent's
  selectors) and conditional blocks into one rule list in CSS order; each
  rule keeps the `@media`/`@supports`/`@container` blocks around it and its
  layer. `@supports` is decided when the sheet compiles. `@media`
  conditions carry a `holds` flag and rules an `active` flag, which
  `media_sync` re-evaluates when the environment (window size, pixel
  density, preferences, emulation) changes; a flag that flips restyles the
  tree. `@font-face` blocks load before the sheet's rules compile.
- `@container` conditions are tested per node while matching
  (`container_rule_holds`, container.odin): the nearest ancestor container
  with the name, contained along what the query reads, measured as the
  last layout left it. The cascade notes what it measured each container at
  (`Container_Queries.sizes`); after a layout, `container_sync` compares
  each noted container with its new content box (and font size, window)
  and restyles its subtree when some `@container` condition reads
  otherwise, then `update_stages` restyles and lays out again, at most
  `CONTAINER_ROUNDS` (8) times. A container is size-contained along those
  axes (`size_contained` in `measure`), so its queries cannot change its
  own size there; a cycle through something else (a wrapping column, an
  aspect ratio) stops at the bound. A change of a node's `container-type`
  or `container-name` restyles its subtree. Sheets without `@container`
  rules note nothing and pay nothing. Style queries (`style(--x: 1)`) read
  the container's custom properties from the `Var_Env` chain the cascade
  passes down (each environment knows its node; `container_vars`), so
  `collect_matches` takes the parent's environment; a change of a node's
  custom properties already restyles its subtree. Container units
  (`cqw`...) resolve to px in `compute_style` (`cq_px`): `cascade_matches`
  says where their containers are searched from (`cq_begin`), the cascade
  measures them as for queries and notes that units read them
  (`Container_Size.units`), and `container_sync` restyles a container's
  subtree when its size changes along an axis it contains.
- The lists styles share (backgrounds and masks, grid tracks, clip-path
  shapes) are parsed with their units. One with lengths relative to the
  element (`em`, `rem`, viewport and container units) computes to a copy
  that has them in px (`computed_bg_list` and kin, container.odin), so what
  changes them changes the style: it lays out, transitions and inherits as
  px.
- Custom properties (`--x`) inherit and are read with `var(--x, fallback)`.
  An element substitutes the `var()` references of its own custom properties
  (`resolve_var`, `cascade.odin`) and children inherit the result. A
  declaration with `var()` is substituted per node; its parse is kept by
  declaration and substituted tokens (`var_parse_get`, up to 1024, dropped
  when sheets or font families change), so equal values parse once. The
  list stores (grid, background/mask, transition/animation, clip-path) also
  reuse an equal list instead of appending.
- A node's own custom properties (`set_var`, the inline `style="--x: v"`
  of CSS restricted to custom properties) are kept tokenized in its
  `Node_Ext.vars`, names and tokens on `ui.allocator`, freed with the node.
  `custom_properties` adds them to the node's environment (not its
  pseudo-elements', which inherit them) after the matched normal
  declarations and before the important ones, so they win as inline style
  does, and they enter its `vars_hash`. Setting one marks the node alone
  (`mark_self`): `restyle_node` cascades it, its `vars_hash` changes and
  its subtree is styled again, while `finish_style`'s `same_layout` and
  `same_ink` decide between relayout and repaint as for any restyle.
  Sheets replaced or reloaded leave them alone. A value with `var()` is
  refused: a node's values are final tokens, resolved nowhere.
- The cascade collects each property's winning value by pointer
  (`cascade_matches`): the compiled sheets' values are never copied, and rem
  and viewport units resolve on a copy of the one value that has them
  (`apply_specified`).
- Layout is flexbox and grid. No block/inline flow, floats or tables.
- Errors carry `sheet:line:col`, a message and, for typos, a suggestion. They
  are printed to stderr and available through the `errors` command.

## Layout

Flexbox: `flex-direction`, `flex-wrap`, `justify-content`, `align-items`,
`align-self`, `align-content`, `flex-grow/shrink/basis`, `order`, `gap`,
`width/height`, `min-*`, `max-*`, `padding`, `margin` (with `auto`),
`border-width`, `box-sizing`. Percentages resolve against the parent's
content box (of a height that is not definite, `laid_out_definite`, as
auto); percentage paddings and margins against its width, in the x
pass (measure resets them first, so intrinsic sizes leave them out and
layout stays idempotent). The used paddings and margins (percentages
resolved) are the node's (`Node_Data.edges`), not its style's: the style
keeps the computed px parts and percentages, and storing one with other
paddings or margins starts the used ones over from its px parts. Layout runs one axis
at a time, as Clay does: x bottom-up (preferred and minimum content widths),
x top-down (rows flex, columns align), then every text wraps at its final
width, then y the same way. Flexbox splits cleanly like this because a
container flexes its main axis and only aligns its cross axis. The automatic
minimum size of a flex item is its minimum content size (the longest word of
wrapping text).

Wrapping (`flexwrap.odin`) keeps the split: each item records its line
(`flex_line`). A row breaks into lines in the x top-down pass, by its items'
hypothetical widths, so the y pass sizes the lines from items already
wrapped at their widths. A column needs its lines before x is arranged, so
it breaks them while measuring x, from its items' heights at their
preferred widths (within its own width in px), against a definite height; the y pass then flexes each
line.

Baseline alignment (`baseline.odin`) fits the y pass too: a line (or grid
row) must know its items' baselines to size itself before they are
arranged, so a box's first baseline is computed from what measuring left
(its first text line under its padding, or its first item's, recursively,
at the item's measured size and alignment), and arrange places each
baseline-aligned item from the same function (a wrapping container's
lines' shared baselines in one walk over its items, `line_baselines`).

Grid (`grid.odin`; values in `grid_parse.odin`) fits the same passes.
Placement (`grid_place.odin`: lines, names, areas,
auto-flow into an occupancy map) runs while measuring x and again when x is
arranged (auto-fill needs the width); each item keeps its tracks
(`grid_area`) and the container its track counts. Rows that repeat to fill a
height known only once laid out (a flex item's, a stretched one's; arrange
keeps whether each box's height is definite, from its parent's, and goes
down again where that changes) are placed again when y is arranged; where
that moves items to other columns, the grid's x is arranged again in its
box and its items' heights measured again (measuring y places them back as
the x passes did, so an incremental layout repeats a whole one). Tracks are
sized per axis by `size_tracks` from the items' measured contributions
(CSS Grid 11.5 for items spanning intrinsic tracks): columns in the x
passes, rows in the y passes from items already wrapped at their columns'
widths. Intrinsic sizes run it with an indefinite size; arranging, with the
content box, then content distribution places the tracks and
`place_aligned` each item in its area.

Text layout (`wrap.odin`) breaks each text, button and textarea into lines
(`ui.lines`; a text wrapped again appends its new lines, and the store is
compacted once it holds an eighth, and 1024 lines, more than the nodes use)
at kb_text_shape's Unicode line break opportunities (`line_breaks`,
tailored as Chromium: no break after a slash before a letter); min-content
measures between the same opportunities. Paint, hit testing, selections,
carets and the IME read those same lines, so they never disagree; paint
leaves out the lines wholly above or below what shows (a textarea's, and a
text node's of more than 64 lines).
A text keeps its lines while its
text, style and width stand; a long one (2 KB and more) keeps a copy of
what it was wrapped from, so an edit rewraps only the paragraphs it touched
and moves the lines after them. The fallback faces a text uses (they grow
`line-height: normal`) come from its paragraphs' shapes, which wrapping
made anyway: a face is chosen per grapheme, so the lines are shaped one by
one only under `line-clamp` or when the faces fill the list.

### Invalidation

Layout runs for what changed. A change marks the nodes it touches for the
next layout (`mark_layout`, layout.odin): a node's text, content or
children (`set_text`, typing, `add`, `remove`, a list's rows), its style
where layout reads it (`finish_style`), and up to the root, its ancestors
(marks carry the number of the layout they are for, so they never need
clearing). The passes then run from the root as a whole layout does, with
these shortcuts:

- Measure (both axes) reaches only marked nodes and the children of
  restyled ones (a child reads its parent's direction and height); any
  other node keeps the sizes the last layout gave it.
- Arrange places every child of a node it arranges, and goes down into a
  child only when the child is marked, its box moved or resized, its
  percentage paddings or margins follow its parent, or a box above it
  moved while boxes placed out of the flow (against a containing block,
  an anchor or the window), or sticky ones, are below it (`Out_Below`, set
  by measure).
- A container marked only for something below it measures its marked
  children alone (`measure_marked`): while they ask for the same sizes, its
  own stand and its children keep their places, so neither it nor its
  siblings are gone over (`arrange_marked`). Across a line of its own (a
  column's widths, a row's heights) a child whose size changed is placed
  alone.
- A box the width pass resized is measured again for its height; a text
  whose text and style stand keeps its lines while its width moves no break
  (`wrap_holds`: the lines fit, and none has room for what follows it up to
  its next break).

So a change that leaves a box's size alone stops at that box, and a
window resize re-measures no widths. Each node keeps the box arrange gave
it before scrolling moved it (`box`; `rect` is `box` less `scrolled`), so
what is not laid out again starts from exactly where the last layout left
it. Layout notes the nodes marked and the boxes it moved, and the passes
after arrange follow those notes instead of the tree. The scroll pass
(`scroll_noted`) measures how far a clipping box scrolls again only when the
box itself changed, or when a box of its content that moved was, or now
is, at the edge of what the content reaches (`extent_keeps`; one only
resized keeps what it noted: `extent_stands`); then the noted boxes, and what
a clipping box whose offset changed holds, are shifted. Ink
(`ink_noted`) is computed for them and, while theirs changes, for what they
are in. Past 2,048 notes, or when a change reaches what clips or holds what
(`position`, `overflow`, `display`, a transform that comes or goes), both
passes go over the whole tree. Layouts are
whole when asked (`.Layout`: stylesheets, fonts, images, dialogs and
dropdowns opening), for generated content, and while the tree holds a
box laying out its subtree alone in another writing mode's axes (it sizes
against its ancestors' sizes). A node displayed again is laid out whole: what
changed in it while it was not displayed was never laid out. Under
`CHECKED` every incremental layout is followed by a whole one and every
node's sizes, boxes, scroll, lines and ink are compared bit for bit
(`layout_check`); `tests/incremental_layout_test.odin` drives random
sequences of changes through it, then compares the tree with a fresh UI
built from what it has become.

On the long document (`tools/doc`, 1,500 blocks, 1280x900) a keystroke in
the title went from 23 ms of layout to 0.1 ms, one at the end of the long
draft from 23 ms to 0.1 ms, and a resize step from 92 ms to 4.6 ms; on the
large tree (`tools/scale`, 10,006 nodes) a click that changes one label
from 7.4 ms to 0.9 ms, then, once nothing went over the whole tree any more,
to about 20 µs.

## Text

Fonts are embedded (Inter Regular/SemiBold/Bold, OFL) so headless output is
identical on every machine for the characters Inter has (others come from
the machine's fonts, below). `vendor:kb_text_shape` shapes each line once
per face (cached; `shape.odin`): GSUB ligatures and contextual alternates,
GPOS kerning and mark positioning. Widths, wrapping, caret x and hit testing
read the shaped line's per-byte `edges` (a ligature's advance is split
evenly over the graphemes it covers); carets, arrow keys, Backspace and
Delete move by grapheme cluster (kb_text_shape's segmentation), but
Backspace takes a cluster's last character alone (a Thai vowel, an accent)
unless it is an emoji, a flag or a keycap (`backspace_start`), as browsers
do. Left and Right move through the text, forward to the side the paragraph
goes on to, also through runs of the other direction: so does Chromium on
Linux (earlier versions, and Firefox, move as the line shows, where one
press can pass several letters and Shift+Right can shrink a selection); a
selection collapses to its end on that side. Words (word moves, double
click: `word_runs_over`) are UAX #29's: whole clusters starting with a
letter, digit or `_`, an apostrophe or point between letters or digits
("don't", "1,234.50") in them, an emoji's joiner sequence or a flag none; a
run of CJK ends where its script changes, and a line break is a step of its
own. Where a line wraps with no space (CJK, a long word) one offset is the
end of it and the start of the next: `Edit_State.caret_line_end` says that
the caret is at the end (End, a press past it).
`stb_truetype`'s rasterizer draws the glyphs (outlines Gler reads itself,
below) with 1/4 px horizontal subpixel positioning. The prebuilt kb_text_shape library has no C runtime, so it
allocates through Odin's heap. It computes the key of its shape-config cache
by placing the whole config on every shaping call (a quarter of a
10,000-node tree's startup instructions); the flake builds it again with
`nix/kbts-uid-memo.patch`, which keeps the last key (without Nix the
prebuilt library works the same, slower), and with
`nix/kbts-config-script.patch`, which makes the cache match a config's
script and language, not only its key (the lookups it runs): a face whose
tables are the same for two scripts (Inter has none for Hebrew) otherwise
got the shaper, and so the direction, of the first one it shaped for both
(digits after Hebrew came out right to left; the prebuilt library still
does), and with `nix/kbts-start-direction.patch`: the direction break its
start of text was to force was dropped, so text whose direction is the
paragraph's got no direction break and its run the shaper's default, left
to right but for Arabic and Hebrew (a piece of neutrals alone, or Thaana,
in a right-to-left paragraph came out left to right, brackets unmirrored;
the prebuilt library still does). The web build compiles the same patched header (`make web`).
kb_text_shape drops any table of a font that lies before the end of that
font's table directory, which a collection that shares tables between
its fonts does for every font after the first when each font's directory
precedes its own tables (fontTools writes collections so): such a font is
handed to it as a font of its own made of the tables it reads (layout,
metrics, 'cmap'; `shaper_font_data`), else it shaped without 'cmap' or
'hmtx' and each glyph came out the missing one, half an em wide.
Collections whose directories all come first (Noto CJK's) are handed as
they are. A font is handed so too without what it cannot be trusted with:
layout tables that do not hold together, a second table of one tag, every
variation table and the variation store of 'GDEF' (Gler moves advances
itself, and the shaper checks neither their axes nor their indices), with
the default instance's features in the place of 'GSUB' and 'GPOS' feature
variations (`layout_at_default`), and with the one 'cmap' subtable
Gler reads (for all of Unicode before the BMP's). A run over 1 KB, in
either direction, is shaped in pieces, so that a keystroke in a long text
shapes again only those it changes (`shape_piece`; the others come from the
shape cache). They are cut after a space (`shape_split.odin`),
or where none gives one (text without spaces: CJK, an identifier) before any
letter or digit that starts a grapheme, at a cut where the glyphs around it
are the same shaped whole as shaped apart (kerning, ligatures, contextual
alternates and joining forms rule a cut out); shorter text is shaped whole.
kb_text_shape's streaming break API replaces `BreakEntireString`, which searches every earlier break for each new one.

What the shape cache keeps (`Shaped`): the glyphs (id, face, pen x,
offset, cluster), the per-byte `edges` (and `carets` and directions for
bidi text), the width and the fallback faces the glyphs use (`faces`, the
first ones they show; a node's `text_faces` merge its paragraphs'). Its
key is the face, the text and `Shape_Opts`, whose `font-feature-settings`
is the interned list's ref (`Feature_Ref`: equal lists, equal refs), not
the list. Wrapping shapes each paragraph once, whole, and reads its edges;
painting shapes each line on its own. The lines are never cut out of the
paragraph's glyphs: shaping across a break can differ from shaping the
line alone (kerning, ligatures and contextual alternates at the break, a
hyphen added, a line's own bidi reordering and tab stops), and the glyphs
a line paints are always those of its text shaped alone. So a paragraph
that wraps onto several lines (or, measured for its widths, is wider than
the window while it may wrap) keeps only its measurements
(`shape_drop_glyphs`: edges, carets, width, faces); should it show as one
line again (a wider box), `paint_line` shapes it again. A long document
then keeps the glyphs of the lines it painted, not of every paragraph
(tools/doc: the cache's glyphs 8.3 -> 1.1 MB). Rewrapping (a resize) looks
each paragraph up once in each cache: its shape (edges and faces) and its
segmentation (`Text_Breaks`: grapheme boundaries and word-break normal's
line breaks, both computed once per text).

Bidi: `shape` resolves embedding levels with UAX #9 (`bidi.odin`): the
Unicode 16 bidi classes and paired brackets (`bidi_tables.odin`, written
by `tools/bidi_tables.py` from the UCD), the explicit embeddings,
overrides and isolates (X1-X8: LRE, RLE, LRO, RLO, PDF, LRI, RLI, FSI,
PDI, to depth 125, FSI's direction by P2 and P3 over what it isolates),
X9's removal of embedding controls and boundary neutrals (they take the
level of the character before them for shaping), the isolating run
sequences (X10) with their sos and eos, the weak and neutral rules (W1-W7,
N0-N2) over each, the implicit levels (I1-I2) and L1's white space and
isolate controls at the paragraph's level. It agrees with every case of
the UCD's BidiTest.txt and BidiCharacterTest.txt (861,948;
`tests/bidi_conformance_test.odin` runs the ones with explicit controls
sampled in `tests/data`, all of them with `GLER_UCD_DIR` set to a
directory holding the two files). `bidi_resolve` gives an app the levels
of a line (and P2/P3's paragraph level). It shapes each piece of one face and level in its direction and
reorders the pieces for display (L2). `Shaped.edges` stay logical advances (widths, wrapping and
min-content are unchanged by bidi); `Shaped.carets` are the visual caret
positions (`edges` itself for left-to-right text), which carets, hit
testing and selections (`text_spans`, possibly several spans) read. Each
line is reordered on its own (it is shaped alone), whole: a paragraph's spans
are cut where the line's levels change (`run_pieces`). `direction: rtl` makes
the paragraph right to left, resolves `text-align: start`/`end`, mirrors
a flex or grid container's children (`mirror_children`) and right-aligns
an input's text when it fits.

Vertical writing (`vertical.odin`): a box in a vertical writing mode under
a horizontal parent, or a `horizontal-tb` one under a vertical parent (an
orthogonal root), or a vertical one whose sides are not its vertical
parent's (a parallel root: `vertical-lr` in `vertical-rl`; `frame_key`
counts `sideways-rl` as `vertical-rl`), lays out its subtree on its own,
in a frame of its own (`is_frame_root`). `measure` and `arrange` hand an
orthogonal root to `measure_ortho`/`layout_ortho` and a parallel one (in
its parent's axes) to `measure_parallel`/`arrange_parallel`
(`starts_frame`: in horizontal layout one compare for a horizontal node),
which run the usual passes in logical coordinates (x inline, y block) with
the box as the layout root (`ui.lay_frame`, and `ui.vertical_inner` when
its mode is vertical, else 0) and map the rects into the frame it sits in
(`map_subtree`, `to_outer`: to physical px from the box's corner, then
that frame's logical axes; text sizes swap with each frame), which maps
them on when its own layout ends; the window's frame is physical. Layout reads every style through a `Lay_Box`
(the node's style, used edges and the sides of the writing mode it is
laid out in, `lay_mode`, packed in a word and found once per node) and accessors on it (`size_prop`,
`edge_sum`, `margins`, `insets`, `overflow_along`, `aspect_of`, ...) that
give its sizes, edges, insets, overflow and aspect ratio in that mode's
axes and sides: styles are never changed during layout. Outside vertical
boxes those sides are a constant, so what reads the most boxes (measure's
items and own box, `min_contribution`, `line_sizes`) is built twice,
polymorphic over a compile-time `$H` (`lay_box_in`): its horizontal
instance reads the constant, so what the accessors compute from it folds
away, the other finds the sides per box; callers pick one by
`ui.vertical_inner`, once per node or container; a horizontal frame
inside a vertical one reads the constant too (every box in it, and an
orthogonal root as its item, is read in horizontal-tb), so it takes the
horizontal instance. In a vertical frame every box is read in the frame
root's mode (its descendants share it; an orthogonal root is its parent's
item). The width pass lays it out once, for its sizes,
at its definite size along its parent's block axis, else fitting its
containing block's definite size there; as a flex column's item without
one, at its max-content size (its flex base size); else fitting the
window's size along its inline axis (Chromium's fallback), within its
min-/max-size (`inline_space`, `definite_along`); its block size so laid
out is its minimum there, and laid out again in the available space (when
that is another size) its contribution to its parent's size along its
parent's inline axis. A whole layout (`layout_tree`) runs the passes up to
`ORTHO_RUNS` times: an `Ortho_Record` per orthogonal root keeps the inline
size its parent gave it and the block size a flex row gave it, and a root
laid out at other sizes than its pre-pass took asks for another run
(`ui.lay_redo`), whose pre-pass lays it out at those sizes, so a flex
container's final size wraps its lines (Chromium relays out the same);
as a flex column's item its automatic minimum is its min-content inline
size (`flex_minimum`). `definite_along` walks up the frame it reads
in to the frame's root: one laid out at its final box (`.Frame_Final`)
gives that box, one only being sized what the frame it sits in knows of
it, along the other axis (`set_frame` to `outer_frame` for the walk). It also
tells boxes with an aspect ratio, and images, the height their width follows
from (`ratio_basis`). One that only the height pass finds (a height flexed in
a column) asks for another run likewise (`ratio_heights_laid`, the heights in
`ui.lay_ratio_heights`; an incremental layout that meets such a box is made
whole). The height pass lays it out at its final box, keeping
the percentage paddings and margins its parent resolved (of its parent's
inline size). Images there swap
their natural sizes. Frames nest to any depth: an orthogonal one in its
parent's opposite axes, a parallel one in its parent's axes (its rects
mapped by `to_outer` without swapping text sizes). Scroll containers whose content
starts at the right (`vertical-rl`, `sideways-rl`) or the bottom
(`sideways-lr`) count their offset from there (`scroll_sign`): content
shifts the other way, wheel and scrollbar follow; a virtual list's rows
and a textarea's text scroll along the block axis (x). Text keeps its
geometry logical: `input_content` swaps a vertical text node's content box,
so lines, carets, selections and hit testing need no change; a `V_Frame`
maps the logical frame to the window line by line (`vmap`, `vunmap`;
`vertical-lr` lines keep their over side on the right). `paint_node` paints
a vertical text node's content with `ui.vframe` set and remaps the rects it
emitted (`remap_cmds`); a text shadow paints at the text's frame position
and moves in the window (`V_Frame.shift`, `vshift_cmds`). `paint_line`
places glyphs itself: turned glyphs are their upright masks turned a
quarter turn (`Glyph_Key.turn`, cached; the line's direction carries the
subpixel offset), upright ones center on the primary font's central
baseline. Shaping adds `vert` and gives upright glyphs their vertical
advance (`Shape_Opts.vertical`), so wrapping and painting agree. Arrow keys
map to logical ones (`logical_arrow`), and the IME gets the caret's window
rect.

Fallback (`fallback.odin`): a style's `Font_Id` indexes a resolved
`font-family` list (its available families). `shape` splits a line into
runs of graphemes by the face that draws them: the first face of the list
with the character, else a system font, and an emoji presentation
sequence (U+FE0F, or a default-emoji character) a color font first. Each
run is shaped with its own face; its glyphs carry their face and positions
in the primary face's units, so edges, widths and carets stay in one
space. System fonts (desktop; `Config.no_system_fonts` turns them off):
Linux and the BSDs read the files under fontconfig's `<dir>`s
(from `FONTCONFIG_FILE`, searched in `FONTCONFIG_PATH`, else
`/etc/fonts/fonts.conf`; following `<include>`s, `prefix="xdg"` counting
from `XDG_DATA_HOME` for a `<dir>` and `XDG_CONFIG_HOME` for an `<include>`,
XML comments skipped), as fontconfig does only those; without a
configuration (or one naming no directory) the usual ones
(`XDG_DATA_HOME/fonts`, `~/.fonts`, `/usr/share/fonts`,
`/usr/local/share/fonts`); symlinks to
directories are followed (a directory is walked once); macOS
`/System/Library/Fonts`, `/Library/Fonts` and `~/Library/Fonts`, Windows
`%WINDIR%\Fonts` and `%LOCALAPPDATA%\Microsoft\Windows\Fonts`. The files
are listed on the first missing character and ranked by name, regular sans
faces first (every font of a `.ttc`/`.otc` collection by the file's name
and its own full name), the broadest coverage first among equals (a
pan-script font before one made for a few characters). Their cmaps are read
a rank tier at a time, only as far as a character's search goes, each file
opened once (a collection's font that ranks past its file's name waits for
its own tier): the first fallback reads the best-ranked files only, not
every font. A file that is not an sfnt font, or whose
'cmap' length is over 16 MiB, is skipped (reads never go past the file); the face loads on first use. Faces never move
(each is allocated on its own, `ui.fonts.faces` holds pointers), since
pointers to them are held while shaping loads one. Font files are not trusted (`add_font`, `@font-face` and
system fonts can all hand over a damaged one): `sfnt_parse` (`sfnt.odin`)
checks a font before a face is built from it (signature, table directory,
every table Gler uses inside the file and big enough for the fields read,
`unitsPerEm` 16 to 16384, a usable `cmap` subtable, `loca` monotonic and
inside `glyf`), and a font that fails is a load error: `add_font` returns
false, `@font-face` reports why as a style error, a system font is skipped
and not tried again. Everything else is read by Gler with bounds checks
(codepoint lookup `cmap_glyph`, advances `face_advance`, outlines, bitmaps);
stb_truetype never sees font data, only the outlines Gler converts for its
rasterizer. A glyph whose own data is damaged draws nothing. TrueType
outlines (`glyf`) come from `font_gvar.odin`'s reader (tuple deltas with
IUP, composites, advances from phantom points, applied to
kb_text_shape's default-instance advances), varied at the face's weight
when the font has gvar and fvar, else static; CFF and CFF2 outlines
(`font_cff2.odin`, `font_cff1.odin`: CFF2 variable fonts at the face's
weight through fvar/avar and blend deltas, their advances through 'HVAR')
share one Type 2 charstring interpreter (CFF's arithmetic, storage and
conditional operators included, and CFF's accented glyphs: `endchar` with
seac's arguments draws a base and an accent named by StandardEncoding codes,
found through the charset), which refuses a glyph of more than
65536 vertices (as it does one of more than 65536 operators). A variable
face's vertical advances ('vmtx', upright glyphs of vertical text) are
moved to its instance by 'VVAR' when the font has one, else (TrueType) by
gvar's vertical phantom points. A bold style gets a variable fallback font's weight-700
instance;
CBDT and sbix color bitmaps (`font_cbdt.odin`, `font_sbix.odin`) decode
their largest strike once, are area-averaged to each size and drawn as
images, or as their alpha for text shadows. COLR/CPAL glyphs (`font_colr.odin`)
are rasterized on the CPU per face, glyph and size into the same kind of image
(`color_glyph`, `glyph_raster.odin`; a glyph that paints with the text color
is cached per color, `Glyph_Key.fg`, with an entry at color 0 marking it): the
graph is walked with bounds-checked reads and limits (`colr_walk`), outlines
transformed to canvas px and rasterized by stb_truetype into clip masks that
the leaf paints fill (solid and the three gradients per pixel), composites on
canvases of their own with Porter-Duff and raster's blend modes, so the two
renderers draw the same image and no shader changed. `Font_Face.colors` says
which sources a face has (`glyph_color_source`: COLR, then sbix, then CBDT);
fallback treats any font with one as a color font. With `line-height: normal`, a text node's line box takes
the largest ascent and descent of the faces its text uses (one for all
its lines). The web has no system fonts: only the list's families.

A style's shaping options (`Shape_Opts`: `font-variant-*` and
`font-feature-settings` as OpenType features (the settings last, replacing
the variants' same tags), `letter-spacing`, `word-spacing` and the tab
interval in font units, the fallbacks, the paragraph direction) are part of
the shape cache key, so spacing and tab stops land in `edges` and every
reader agrees. A tab stop counts from
its line's start, across a node's runs too (`Shape_Opts.tab_origin`: how far
the run's text starts from the line's start, through the boxes before it;
`run_pieces` for paint, carets and hit testing, `run_edges` for measuring),
and `wrap_paragraph` shapes a paragraph once and adds each line's stops over
its own span. `font-stretch` is face matching (`family_face`: CSS Fonts 4's
order, stretch, then style (`style_distance`: italic, or an oblique
angle, upright being 0deg), then weight, a face matching every value of
its descriptor ranges; `auto` descriptors take a variable font's own axis
ranges, `face_auto`; a variable face is instanced at the asked values and
the matched angle on its `slnt` axis, `face_instance`, once per weight,
stretch and angle, and per `Face_Axes`: an italic style on an `ital` axis,
the font size on an `opsz` axis (`font-optical-sizing`), and the interned
`font-variation-settings` list, whose settings `variation_coords` applies
last; each instance's line metrics come from hhea, post and OS/2 moved by
'MVAR', `face_metrics`, which is what a font without 'vmtx' synthesizes its
vertical advances from; `font-variation-settings` interpolates in
transitions axis by axis, its lists interned with values to 1/32). `left`
and `right` ask `style_distance` for an italic face of that lean (a face's
`italic_dir`: the descriptor's, else its 'post' italicAngle's). Generic
families (`font_generic.odin`) are resolved when a stylesheet names one:
a registered family of that name, Inter for `sans-serif`/`system-ui`/
`ui-sans-serif`, a system font found by file name (the family's preference
list, then a word in the name), else Inter; `ui.fonts.generics` keeps the
family each group resolved to. Faces of one family with the same descriptors (`auto`
alike) are a composite (`@font-face` unicode-range pieces):
a character is drawn by its last registered face whose range and cmap have
it (`face_for_cluster`, the pieces instanced at the style's weight, which
`Shape_Opts` then carries), else by the next family. A justified line (`Text_Line.justify`, from
`text_lines`) is
shaped with its share added to word-spacing (`line_opts`), so its carets,
hit testing and selections agree with its glyphs. `text-indent` narrows
and shifts a node's first line; `line-clamp` drops the lines past it
(`Clamped` in its bits; the last one ellipsized when painted); `text-transform`
maps a text node's string rune for rune (`field_text`), keeping byte
offsets. Thai, Lao, Khmer and Myanmar are written without spaces between words:
where theirs end takes a word list (`word_list.odin`, `add_word_list`), cut by
ICU's algorithm, so lines break where browsers break them (compared on real
articles: the same but inside a grapheme); word moves and double clicks stop
there too. The lists are data the app opts into (`gler/words`, ICU's, 0.5 to
2 MB), sorted and used in place: a prefix's words are a range of the list, which
each further letter narrows. Hyphenation (`hyphen.odin`) adds break points: after soft hyphens,
and with `hyphens: auto` Liang's algorithm over the TeX patterns of the
text's language (`hyph_lang`: the text node's `lang`, else its nearest
ancestor's, the root's being the document's; `set_lang`, `Desc.lang`; a
span with a `lang` of its own hyphenates its text by that one,
`Text_Run.lang`, `run_hyphen_points`).
US English is bundled and taken where no language is set or it is
English (one trie for the process, about 73 KB, built once on the first
`hyphens: auto` in English under a `sync.Once`, since UIs may run on
several threads, and only read after); other languages are data the app
opts into: `add_hyphenation(ui, lang, patterns, exceptions, left, right)`
builds a trie of hyph-utf8's `.pat.txt` form for the UI (matched by tag,
then by primary subtag: "de-CH" takes "de"), and the `gler/hyphen`
package's `german`, `french`, `spanish` and `turkish` pass it bundled
patterns (assets/hyphen), each linked only into apps that call it. Text
in a language without patterns gets soft hyphens alone, as in browsers. A
trie's alphabet is its patterns' characters (ASCII by a table, the others
by a sorted list; at most 57 and '.'), a node's children are consecutive
and found by a bit mask (a small alphabet's trie, US English's, in a
compact layout: 8 bytes a node, `Hyph_Small_Node`, and a byte a point;
others 16 and 2); a word is a run of letters, combining marks, soft
hyphens and the patterns' other characters (French's apostrophes),
lowercased (Turkish and Azerbaijani: I to ı, İ to i), hyphenated only when
the patterns have all its characters (else, an accented letter English
lacks or a soft hyphen, its author placed the breaks); exceptions are
matched in their text; a text's `auto` points are kept with its
segmentation, `Text_Breaks.hyphens` with their language, so rewrapping a
paragraph does not hyphenate it again, and soft hyphens are found by a
byte scan for their UTF-8 lead; `hyphenate` gives the points to the app;
`wrap_paragraph` takes one only when no plain break fits and the line
with its hyphen does, marking the line (`Line.hyphen`) so paint appends
the hyphen. Italic and oblique
use a matched italic or oblique face, else (an upright one) each glyph's mask is sheared at
rasterization (`slant_glyph`, cached per slant), the same for the CPU and
GPU renderers. Decorations (`decoration.odin`) are rects from the font's
`post`/`OS/2` metrics; a style carries the list in effect, its in-flow
ancestors' plus its own, computed in `compute_style`.

Rich text (`runs.odin`, `rich_edit.odin`): a paragraph's spans are runs of
its text, each shaped in its style, one inline formatting context; an
editable one ("Editable paragraphs" above) is edited as one value across
them, its caret's x found in the piece of the line holding it
(`shown_caret_x`, `runs_offset_at_x` for the way back), so arrow keys, Home
and End, Up and Down, selections and hit testing agree with what paints.

## Rendering

Rasterized glyph masks (`get_glyph`, keyed by face, glyph, size, subpixel
offset, slant, turn and blur step; text painted through a transform that
does more than move by whole px has its outlines mapped through the
transform and rasterized in window px, `get_device_glyph`, keyed by the
transform's linear part and the pen's quarter px on both axes, so a
scaled, rotated or skewed glyph's coverage is that of each window px, as a
browser rasterizes it, not an upright mask resampled: 20px text scaled 2x
had 3.4 times the partly covered px of 40px text, now as many; a blurred
shadow's mask, a color glyph's image and a mask too large for the atlas
are still drawn through the transform) and emoji bitmaps are cached with the frame
that last drew them; when a cache outgrows its budget (`GLYPH_CACHE_BYTES`,
`COLOR_GLYPH_CACHE_BYTES`) the start of the next `update` frees the least
recently drawn down to half of it (`glyph_cache_trim`, beside `shape_cache_trim`),
never one the last frame drew, as the draw list points at them. A font-size
transition therefore does not keep a set of masks per intermediate size.
A shaped line also keeps the masks paint last drew it with (`Line_Masks`):
drawn again at the same pen x, size, slant and blur (an unchanged label in a
repainted frame) its glyphs fall on the same subpixel offsets, so it takes
them from there instead of looking each up. They are valid while the cache
freed nothing since (`atlas_epoch`); horizontal text not drawn through a
transform only. Before a trim
the masks count as drawn when their line last was (`line_masks_mark`), as
the lookups would have marked them.

Glyph masks are linear coverage; they blend through Skia's text contrast
and gamma, as Chromium on Linux draws text (`raster.text_table`, the
shader's `glyph_contrast`): of the ways to keep small text from looking
thin, this one, a per-luminance correction of the mask, is what browsers
apply, and blending in linear light (thin dark text, heavy light text) or
FreeType's stem darkening (CFF outlines only, off in Chromium) would not
look like them. The text color's channels are cut to 3 bits and its
luminance to 3 bits again (8 levels); each level has a table of 256 that
raises coverage by a contrast fading with the luminance (0.2 for black,
0 for white) and corrects it for blending in a gamma-1.1875 space against
a background guessed as the inverse luminance (Skia's SkMaskGamma with
SK_GAMMA_CONTRAST 0.2 and SK_GAMMA_EXPONENT 1.2, as Skia stores them:
51/255 and 76/64; measured against Chromium 158's text in five colors, a
mean difference under 0.4/255 per pixel). Blurred masks (text shadows)
blend linearly, as Skia leaves filtered text. On the same Inter text at
9 to 16px, light text on dark had 3 to 12% less ink than Chromium's and
dark on light about the same; both are now within 5% of Chromium, by the
same amount per size (the rasterizers differ: FreeType hints).

Paint produces a draw list in physical pixels (`Draw_Rect` with
per-corner elliptical radii (`raster.Radii`: x, y per corner), a fill, and
per-side border widths, colors and line styles; `Draw_Glyph` alpha masks; `Draw_Clip`
for scroll containers and an input's content; `Draw_Shadow` for
box-shadows; `Draw_Transform` setting the affine the next commands are
drawn through; `Draw_Group` … `Draw_Group_End` around a stacking context
that composites as one image: opacity, a blend mode, or isolating a
blending child), from the layout times a scale: 1 for screenshots, the
window's pixel density on screen. A group holding a single primitive is
folded into it (its opacity multiplies), so a faded box costs nothing
extra. The CPU draws a group into a transparent buffer that holds its box
(one per nesting depth, reused) and composites it
(`raster.composite_group`, the W3C formulas); where nested groups would
hold more than 64 MB at once it draws in bands (`raster_draw`); the GPU draws it into an offscreen texture per depth and
composites it with one quad (kind 8), whose blend modes read a copy of the
target under it (the frame is drawn into a texture of its own, which can
be copied, unlike a surface). A group's `filters` run before it
composites, over its drawn bounds grown by their reach
(`raster.filter_reach`): on the CPU in a float buffer
(`raster.filter_region`), on the GPU as passes between four scratch
textures that cover the box the filters work in (kind 9: a color matrix, a Gaussian along x or y, a shadow's
alpha, image over shadow, luminance to alpha, content times a mask's
alpha). A blur from about sigma 6.1 px (`raster.blur_plan`) goes through
a pyramid instead, the same steps in both renderers: the image halved
`levels` times by a (1 3 3 1)/8 filter on each axis (four bilinear
samples a texel on the GPU), a Gaussian of at least 3 texels at the top
(`BLUR_TOP_SIGMA`), and the top brought back to the px bilinearly; the
variances of the steps add up to the blur's. Each level covers what the
next one reads, so the image is read past the box as the blur reads it
(transparent or mirrored). The CPU rounds each step to 8 bits as the GPU's
textures store it, so the two stay pixel-equal; the result is within
2/255 of the Gaussian on every channel (1.3/255 measured on edges, thin
lines, dots and fine stripes, sigma 6.2 to 532:
`blur_pyramid_stays_near_the_gaussian`). Its cost hardly grows with
sigma: a 1000x600 `backdrop-filter: blur(60px)` at 1080p took 17.9 ms of
GPU time on an Intel Arc iGPU (Meteor Lake) and now takes about 1 ms
(`blur(20px)` 3.6 ms, now under 1 ms); on the CPU 1,020 ms, now 36 ms. `backdrop-filter` makes the box a group whose first command
(`Draw_Backdrop`) filters a copy of what is under the group (edges
mirrored) and draws it inside the box (kind 10). `clip-path` and masks
make the box a group with a mask: after its content, `Draw_Mask` starts
the mask surface (the box's transform applies), where the mask layers
paint through the background painter (luminance layers in a
luminance-to-alpha group, `mask-composite` as groups blending with
source-out, source-in or xor: `Blend_Mode.Mask_*`) and the clip shape
paints white (a rounded `Draw_Rect`, or a `Draw_Polygon`: closed edges
filled nonzero or even-odd; path data is parsed into lines, cubic curves
and arcs (`Path_Seg`) and flattened where it is painted, by the device px
it spans (the scale and the transform's larger stretch,
`raster.affine_stretch`): each curve takes the lines that keep it within
1/8 px (`PATH_TOLERANCE`; Wang's formula for a cubic, 2·acos(1 − tol/r)
of turn a line for an arc), at least one and at most 256, so a small icon
draws with few edges and a large or magnified shape stays round; both
renderers fill the same edges, the same way (`raster.polygon_coverage`):
inside by the winding number, ramped over a px by the distance to the
nearest edge that separates the inside from the outside there, so
contours that overlap (a path's subpaths by the nonzero rule, a polygon
crossing itself) leave no seam where one runs inside another. Whether an
edge separates them is read at two probes 1/256 px to either side of its
point nearest the pixel (moved 1/32 px in from its ends, where the next
edge meets it): their winding numbers are on either side of the rule
only on the outline. A pixel more than half a px from every edge costs
what it did; one nearer pays a winding number (a pass over the edges)
per probe of each edge nearer than the best so far. Shapes whose
contours do not overlap draw as before, to the bit. GPU kind
11 reads its edges as float texels from the image atlas, rounded to 1/64 of
a window px through the transform), intersected
with the layers when both exist. When the group ends its content is
filtered, multiplied by the mask's alpha (`raster.apply_mask`, kind 9
pass 7), then composited: CSS's filter, clip, mask, opacity order. The
GPU encodes a frame as ops over surfaces (`Gpu_Ref`: frame, a depth's
layer, a backdrop copy, a scratch texture) that `gpu_encode` interprets;
a mask draws into the layer one deeper than its content. Nesting depth is
not limited: layers are created when a frame needs them, and all but the
first four are freed by the next frame. A layer's texture covers what the
groups at its depth draw, not the window: each group has a box (its drawn
bounds within the window, `Gpu_Frame.regions`) whose corner is the texture's
texel (0, 0), each pass gets the texture's size and that corner in its own
slot of the globals uniform (a dynamic offset: the vertex stage subtracts
the corner, the fragment stage adds it back, so instances stay in window
px), and composites and filter passes carry the corner of the texture they
read in `radii` (reads outside a texture are transparent). The texture is
the biggest box at its depth, in steps of 128 px, made again when too small
or four times too large; deep nesting costs the size of what is drawn, not
a window per level. The backdrop copy and the scratch textures cover a box
too (a region of their own: what is copied, the box a filter chain works
in; a blend composite carries the copy's corner in `radii.zw`, a
backdrop-filter's quad its result's in `inner_radii`), sized like a layer
to the biggest such box of the frame; one no frame needs, or needs four
times smaller, is kept for 30 frames (`GPU_IDLE_FRAMES`: a frame drawn only
where something else changed runs no filters), then goes or is made again.
The bind groups that pair the textures a pass reads are made once and kept
until a texture goes, a large image's with its texture, and the passes'
globals reach the GPU in one write per frame.
Hit testing
honors the clip shape (`clip_allows`), not masks. Rects snap
to whole pixels (in their local space), images and backgrounds that do not
repeat too (between pixels an icon would be blurred), border and outline widths to
whole device pixels (at least 1), glyphs are rasterized at the scaled
size. Outlines are border-only rects painted after the node's children.

- **CPU** (`gler/raster`): evaluates rounded-rect coverage analytically at
  pixel centers. Deterministic, needs no GPU; used for every screenshot.
  Under a transform each primitive walks its transformed bounds and samples
  at the pixel center mapped back to local space (glyph masks that were not
  rasterized through it, `Draw_Glyph.device`, bilinearly);
  the anti-aliasing ramp stays one window px wide across every edge,
  whatever the transform's scale on each axis, skew or turn (`raster.Ramp`,
  the inverse's linear part M: a local distance d across an edge of normal
  n is d / |Mᵀn| px; `rounded_px`): exact across a box's sides and at a
  square corner (to the corner, or to the line of the side the point faces
  in px), to first order on an elliptical corner but never nearer than the
  sides' lines, and exact for polygons (their edges mapped to px). One
  isotropic px per unit (sqrt |det|), as before, blurred edges along a
  squeezed axis and stepped them along a stretched one; a box drawn 4x wide
  and 4x flat had 4-px ramps on its sides and quarter-px ones on its top
  and bottom. The untransformed path is unchanged.
- **GPU** (`wgpu`, one renderer for Vulkan and Metal, and WebGPU in browsers):
  the whole frame is one instanced draw. Each box, glyph, image or shadow is
  a 124-byte instance (10 vertex attributes) whose `state` is a place in the
  frame's data texture (`RGBA32Uint`, 2048 texels a row, as tall as the
  frame needs, written again each frame): its clip rect, its affine and the
  shaped clip's (rect, radii, affine), with their inverses computed once on
  the CPU, and the texel of the shaped clips around it,
  each a record of 4 texels linked to the next (vs_main puts the link on
  the kind above `KIND_MOVED`; `shaped_mask` multiplies their coverages,
  so nested rounded and rotated clips cost no pass), one state for each
  clip and transform in effect
  that instances are drawn under (`gpu_state_of`: the last eight made are
  looked up again, so the clip or transform of a box's parent coming back
  takes no new one). A texture, not a storage buffer: every device reads
  one in the vertex stage. Radii travel
  as f16 (x, y) pairs in `Uint32x4` slots; slots some kinds use for floats
  carry their bits, so no packed value passes a float fetch. An instance's
  kind and its flags (`has_border`) are `GPU_*` constants in `gpu.odin`;
  `ui.wgsl` declares each under the same name (and the filter passes,
  border styles and blend modes it reads as numbers), and CHECKED builds
  hold every one of its constants to the Odin value (`gpu_check_shader`,
  where a renderer's CPU side starts). The vertex
  stage transforms the quad (grown by a window px across each edge for the
  edge ramp, `raster.ramp_reach`) and hands
  the inverses to the fragment stage (five entry points, `Gpu_Shader`: `fs_simple` for a
  draw holding only boxes with a uniform border, glyphs and images, the
  common frame; `fs_paint` for one with gradients, shadows or other borders
  too; `fs_polygon`, `fs_layer` and `fs_filter`. A small shader runs faster,
  2,500 rounded, bordered boxes with text by about 30%, and compiles faster:
  a driver takes a second for all of them in one, which a machine's first
  start waited for. A pipeline is made when a frame first needs it), which
  computes the same coverage as the
  CPU, glyphs read an R8 atlas (2048 texels wide and only as tall as its shelves reach: the texture starts at 64 rows and doubles, up to 2048, when a frame's new slots pass its bottom; the larger texture gets the old one's rows copied in before the frame's uploads, and the packer lays its shelves out the same at any height, so no slot moves and nothing uploads again; shelf-packed, reset when full, and reset when the glyph cache frees masks (`atlas_epoch` counts those trims: the atlas keys slots by mask address, which a new mask may reuse); after a reset a texture more than twice as tall as the refilled atlas needs is made again smaller, without a copy (its slots upload again anyway); a frame's new masks go to the texture as one write per shelf they are in (`atlas_regions`: the rectangle over a shelf's new slots holds no other slot in use, and what they leave of it is written clear), and so do new images and polygon edges in the image atlas; a glyph still left over is not drawn on the GPU, the frame is otherwise whole; one whose mask would pass the atlas's size, text of about 2000px and up, is drawn as tiles of its mask: `paint_glyph_tiles` rasterizes, with stb_truetype and only for the part of the window in view (the innermost clip within the window, mapped back through the transform), cells of 127 px of a grid counted from the glyph's pen, and emits each as an ordinary `Draw_Glyph`; the glyph cache keeps them (the cell is in `Glyph_Key`), cells without ink are not drawn and cells of nothing but ink share one mask, so a tile costs the atlas only where the glyph has an edge. A shadow's tiles are rasterized with the blur's reach around them, blurred (three boxes) and cut back, so they join without a seam. The cost follows the outline and the area in view, not the glyph's size). Colors
  are premultiplied and blended as `One, OneMinusSrcAlpha` into a non-sRGB
  `BGRA8Unorm` target, so blending happens on gamma-encoded values like
  browsers and the CPU path. A window surface that does not offer
  `BGRA8Unorm` (some browsers) is configured with `RGBA8Unorm`,
  else another format that does not encode (`surface_format`), and a
  second pipeline of that format draws the frame texture onto it. Present mode Mailbox when available (presenting
  never blocks, and a window the compositor hides still shows the latest
  frame once visible), else FIFO; frames are drawn only when something
  changed, and only where (partial redraws, below). On the desktop one frame is in flight: `gpu_present` waits for
  the previous submission first, so a burst of input (a touchpad, a
  free-spinning wheel) cannot queue frames faster than the GPU draws them;
  the input that arrives meanwhile goes into the next frame. Nor does a window
  draw more often than its display shows frames (`present_due_ms`), whatever a
  mouse that reports 8000 times a second changes. Its frames keep a
  schedule, one display interval after the other (`frame_left_ms`): waiting an
  interval after each frame would add the time that drawing it took. (Except
  after a frame that had to wait for the GPU, which then gets a whole interval:
  `frame_next`.) A present that
  fails (the surface outdated or timed out: it is configured again; lost:
  the GPU starts again, "Platform contract") leaves the frame unpresented,
  and `window_wait` then sleeps at most `PRESENT_RETRY_MS` instead of until
  the next event, twice that after each further failure in a row, up to
  `PRESENT_RETRY_MAX_MS`; so does a window that is not visible (the surface
  gives no texture: minimized, hidden), which looks again every
  `OCCLUDED_RETRY_MS` until it is shown, so the screen then has the current
  frame.
- Partial redraws (`damage.odin`): the frame is drawn into a texture the
  GPU keeps (`Gpu.main`), which a last pass draws onto the surface whole, so
  each frame only has to draw what changed over the one before, on the
  desktop and on the web alike (a canvas or swapchain texture may come back
  empty; this one does not). Beside it the GPU keeps that frame's draw list
  (`Draw_History`: the commands and the paint arena they point into, taken
  over from paint when the frame is drawn, paint getting the list and arena
  they replace for the next frame, so two of each take turns and nothing is
  copied; image versions) and, per command, `Draw_Info`: the window px it can
  change (after its transform and clip, a pixel more for anti-aliasing and,
  under a transform, the whole quad the GPU draws for it, which reaches
  past that at a sharp corner of a skewed box; spread by the filter reach of every group
  it is in), the clip and transform it is drawn through, and for a group the
  box it composites (what it draws plus its filters' reach) on its start,
  end and mask. A new
  list is compared with it command by command (bytes, the data they point
  to, the clip and transform in effect): the same start and end, then, when
  both lists have as many commands (animations, hovers, a caret), the
  commands that differ in place, else all in between. The damage is the
  union of the px of the commands that differ, old and new, kept as up to
  four disjoint rects (`MAX_DAMAGE_RECTS`; overlapping ones merge, one too
  many merges the pair whose union adds least; changes one after another
  that lie together, as a line's glyphs, go in as one: `damage_gather`). A group changed in its
  start, end or mask damages its whole box (a child that blends as a mask:
  also what its parent drew so far, which it changes); a change inside a
  group damages its own px only, spread by the reach of the filters around
  it. A large blur (`raster.blur_plan`) works on a smaller copy laid out from
  the corner of its group's box: one whose box changed damages all of it, a
  change in one spreads by the copy's texels too (`raster.filters_resample`),
  and the GPU blurs the whole box in a partial frame as well. So a partial
  frame equals a whole one: to the bit on the CPU, within 2/255 next to
  filters on the GPU (a small blur works in a smaller box there, whose
  textures sample a little differently). A backdrop-filter that is drawn again reads what is under its
  whole box, so the box joins the damage, spread by the filters of the
  groups around it like its own px (until no other backdrop is reached).
  Two commands draw alike when their field values are equal (not their
  bytes: padding, -0 and +0, and addresses in the paint arena differ), and
  the clip and transform they are drawn through count as none once they
  are ended or the identity. The frame is drawn whole when the damage covers more than half
  of it (`DAMAGE_FULL_SHARE`), when the texture is new (first frame, a new
  size), when the surface was configured again (resize, an outdated or lost
  surface), when the scale changed, and when the atlases were reset for
  freed glyph masks (`gpu_sync_atlas`: a new mask at an old address would
  compare equal). Otherwise `build_pass` leaves out every command whose px
  miss the damage (a group as a whole, going on after its end with the
  clip and transform there), clears the damage to the background with one
  quad per rect, and the passes on the frame load it and draw each step once
  per rect, scissored to it; group textures, filters and copies are not
  scissored, so a group partly in the damage is drawn whole from what
  reaches the damage. Nothing changed: no pass draws, the surface gets the
  texture again only when it must be shown again (exposed). `render_gpu`
  with a `Gpu_Session` draws frames the same way, on one GPU, which tests
  compare to the bit with the frame drawn whole (`partial_test.odin`).
- Polygons (clip-path shapes) send their edges as float texels, four per
  edge, 512 to an atlas row (as many rows as it takes, so a shape has no
  edge limit short of the atlas's size),
  relative to the shape's origin (rounded to 1/64 px), so a scrolled shape
  keeps its atlas entry. A plain box cut by a polygon (an icon: one fill, no
  border or radii, the shape inside the box) paints as that polygon in the
  box's color instead of a masked group (`end_group`): a group costs the GPU
  a layer clear, a mask pass and a composite. The music player's frame went
  from 102 GPU operations (4.2 ms median at 1.8x) to 10 (1.5 ms).
- Both renderers composite a box's fill and border before blending, so the
  seam between them has no background bleed. A border whose sides differ in
  color or style (`raster/border.odin`; GPU kind 7, side colors packed RGBA8
  in `params`) picks each pixel's side by depth relative to the side's width
  (the corner lines), blends the runner-up across a pixel, and draws dashes,
  dots, double lines and the 3D styles with Chromium's geometry and colors;
  uniform solid borders keep the plain path.
- Shadows: a rounded box blurred by a Gaussian, computed per pixel in
  closed form (erf across between the box's edges, 4 samples down within
  3 sigma, after Evan Wallace), the same code in
  `raster.blurred_box` and the shader. Outer shadows multiply by one minus
  the border box's coverage, inset ones by the padding box's; the ink rect
  grows by a shadow's reach so culling keeps it.
- Backgrounds (`background.odin`): each layer becomes a `Draw_Image`
  (repeating on its axes by wrapping the sample point) or a `Draw_Gradient`
  over its painting area. Gradient stops live in a per-paint arena
  (`UI.paint_arena`, reset by `paint_tree`; the window's frame comparison
  compares them, as it does polygon edges and filters, which live there too,
  and an image's `version`: every set of pixels decoded or scaled gets one
  no image had before, so `add_image` replacing an image's pixels in place
  changes it, and the GPU's atlas, which keeps images by address and
  version, never takes new pixels at a freed address for old ones). The CPU evaluates t and the stops per pixel
  (`raster.fill_gradient`); so does the GPU (kinds 4–6), one instance
  per gradient whose stops are in the frame's data texture (their colors,
  then their positions four to a texel), looked up as `raster.gradient_color`
  does. Stops hold their colors in the gradient's interpolation space
  (`raster.Gradient_Space`, `resolve_stops`), premultiplied but for a hue
  whose hue method is applied there (a part whose ends differ from the
  neighbor part's, a powerless hue taken from the other stop or a hue moved
  by a turn, starts with a stop of its own at the same position); both
  renderers interpolate them linearly and convert the result to sRGB per
  pixel (`raster.gradient_srgb`, the shader's `gradient_srgb`; the space in
  the instance's has_border), sRGB costing nothing extra. Before a color is
  rounded to 8 bits it is moved by less than half a step, by its place in an
  8x8 pattern of window px (`raster.dither`, the shader's `dither`; Skia's, as
  Chromium): a slow gradient is a mix of its colors, not bands of them, and
  an exact color stays as it is. `Draw_Image.src` draws part
  of an image, sampled within it (GPU: in `params`).
- Border images (`border_image.odin`): each of the nine slices becomes, per
  tile, a `Draw_Image` of that `src` over the tile, or a `Draw_Gradient`
  laid out in the image's space and mapped onto the tile (tile-relative
  geometry scales per axis), masked to its cell in destination space: no
  transform, so anisotropic scaling cannot blur edge anti-aliasing.
  Repeated and rounded image slices are one `Draw_Image` wrapping its
  sample point, so tiles meeting mid-pixel leave no seam.
- Text shadows: each glyph's mask is blurred on the CPU (`blur_glyph`, a
  separable Gaussian grown by 3 sigma) and cached beside the sharp one
  (`Glyph_Key.blur`, sigma in 1/8 px), then drawn as an ordinary
  `Draw_Glyph`, so neither renderer knows about shadows. All of a text's
  shadows paint before any of its lines. Baselines follow Chromium
  (`line_baseline`: ascent and descent rounded to whole pixels, the
  half-leading floored), and so do decoration positions, so glyphs and lines
  land on the same rows as in a browser.
- Startup: creating a Vulkan instance loads every installed
  driver, which wakes a sleeping discrete GPU on hybrid laptops (~2 s) and brings
  in the software driver's LLVM (25 MB
  resident, 30 ms), so with `Low_Power` on Linux Gler sets
  `VK_LOADER_DRIVERS_SELECT` to the display GPU's driver (`boot_vga`: Intel
  or AMD) while the instance is created, unless the user chose the drivers
  through the loader's variables (`VK_LOADER_DRIVERS_SELECT`,
  `VK_DRIVER_FILES`, `VK_ICD_FILENAMES`, `VK_ADD_DRIVER_FILES`); drivers the
  user only disabled (`VK_LOADER_DRIVERS_DISABLE`) stay disabled. The
  environment is changed only while the process has one thread (getenv in
  another thread could read the array setenv frees) and set back right
  after: the window makes the instance first, before SDL starts its threads.
  A GPU started later (after a lost device, `render_gpu` in tests) loads
  every driver. An instance without an adapter (no driver for it) is passed
  over before a surface is asked of it (wgpu-native aborts on that); when none
  starts, the window draws on the CPU, as does one larger than the GPU's textures may be
  (`Gpu.unfit`; mostly 16,384 px a side), one whose GPU was lost four times
  within a minute of each other, and one whose pipelines cannot be made (with the
  display GPU's driver alone it first starts again with every driver). Pipelines are
  made by threads of their own (`gpu_make`): the two that nearly every frame needs
  from the device's start on, while the app builds and lays out its tree, and those
  a frame is the first to need together. Where the
  driver has them in no cache (an app's first start; a phone) music's first frame
  took 244 ms instead of 452 (Mesa on Intel, its cache off); with Mesa's cache, 35
  either way. Android's drivers keep nothing from one
  start to the next, so Gler does (`pipelines_save`, `android.odin`). On Wayland
  the window asks to be shown before anything is drawn (nothing is on screen
  until its first frame), so the size and scale the compositor gives it are
  known before the app's first layout and one frame is drawn; elsewhere the
  first frame is drawn before the window is mapped, so it never shows empty.
  On a compositor without server-side decorations SDL manages every window
  through libdecor: a borderless window (Gler's title bar, or none) makes
  it run its built-in plugin, which draws and loads nothing; `titlebar =
  .System` gets its Cairo frame. Its GTK plugin is never used (100 ms more,
  and its wait for the first configure hung one launch in five on niri),
  and the two lines libdecor prints about finding no plugins while SDL
  starts are kept off stderr; everything else written there meanwhile (SDL's
  and libwayland's errors) gets through (`window_linux.odin`). From `main`
  to the first frame on screen the music
  example takes about 60 ms (a Meteor Lake laptop, niri, Mesa; the median of
  6 launches of an optimized build): fonts 4, SDL 7, the GPU 16 (instance 6,
  adapter 4, device 5, shader and pipelines 1), the app's tree and
  stylesheet 6, the first update and paint 3, encoding the first frame 8 and
  submitting it 17 (one kernel call, the driver's first execbuffer). Shown
  and idle it keeps about 40 MB resident (17 MB of it its own, the rest
  mapped libraries and drivers) and does not wake.
- wgpu-native: on Linux the flake builds it from source with only what Gler
  uses (Vulkan, taking SPIR-V), link-time optimized at
  opt-level "z", aborting on a panic, and with wgpu's `Manual` memory hint
  patched in (the C API cannot pass one; it reaches a device requested with
  a descriptor, as Gler's are, not one requested with none): the Vulkan
  allocator takes GPU memory in blocks that start at 256 KiB and double with
  each block of a memory type, up to 64 MiB (half that, from 128 KiB, for
  memory the CPU can map, which is all of it on an integrated GPU), instead
  of from 128 MiB. wgpu-hal and gpu-allocator clamp block sizes to 4 MiB and
  up: the flake patches both. Two more patches keep a frame's upload from
  allocating: a request larger than the current block size gets a general
  block of the next power of two (up to the maximum) instead of one of its
  own, and an empty block of up to 2 MiB is kept; with a block per frame
  freed again, a large tree's encoding stage cost 60% more. On an Intel GPU
  (`memory.gpu_kib` of the music example, counter, tools/scale and tools/doc
  as release apps in a window): 6 MiB less than with 8 MiB blocks at a
  usual size (63.9 -> 57.7 MiB), and at 1920x34 px 2 to 18 MiB less (counter
  57.6 -> 47.3, music 65.8 -> 47.3, tools/scale 65.8 -> 51.4, tools/doc 57.6 ->
  55.5), frame times unchanged. The driver's own pools and the swapchain
  are most of a window's memory. As the driver reports it (Intel, Mesa;
  what `memory.gpu_kib` reads): a bare Vulkan device takes 24 MiB (the
  driver's state pools), a wgpu device 30 MiB, with Gler's pipelines 36
  MiB, and the music player drawing 1676×1804 px frames 60 MiB (the frame
  texture 12 MiB of it; the swapchain not counted; measured with 8 MiB
  blocks).
  The prebuilt release (the route without Nix, macOS and Windows) has every
  backend and shader language and keeps the 128 MiB blocks.
- The shader reaches a Linux app compiled: `make shaders` turns `ui.wgsl`
  into `ui.spv` with the compiler (naga) and the options wgpu uses
  (`tools/shader`), shrinks it and checks it with SPIR-V's validator; the
  build fails when `ui.wgsl` changed since (`UI_SPIRV_SOURCE`). wgpu parsed
  and compiled the text on every start, 10 to 25 ms, and naga was most of
  1.3 MB of the binary, with the OpenGL backend that only machines without
  Vulkan used (they draw on the CPU). The flake's wgpu-native takes SPIR-V
  as it is; another one refuses it, and `gpu_shader` gives it the text (`ui.min.wgsl`, without the comments: what
  the other platforms and the web carry).
- SDL3 is linked statically on Linux, built by the flake with only what a
  window needs: no audio, joysticks, renderer or camera, and without its
  table for swapping SDL at run time, which kept every function in the
  binary. nixpkgs' SDL3 links 45 libraries (sound servers, codecs, tray
  icons) that every app loaded at its start: without them `counter` starts
  5 ms sooner and holds 8.5 MB instead of 15.4 (no window), for 0.5 MB more
  binary and no `libSDL3.so` to ship. SDL loads the display's own libraries
  (Wayland's or X11's) when it opens a window. macOS and Windows use the
  SDL3 library.
- CPU frames reach a Wayland window through shared memory
  (`window_shm_linux.odin`: `wl_shm` buffers on SDL's connection, one to
  three of them, each brought up to date with what it missed), since SDL only
  shows them through OpenGL there; elsewhere through SDL's window surface.
  An app drawn on the CPU holds no graphics driver: `counter` with its
  window open is 12 MB, a tenth or so of what a GPU's driver alone can take.
- Size: `make release` links with unused sections dropped and strips
  symbols, debug info and the stack unwinding tables (`tools/release.ld`:
  0.3 MB nothing reads, as Odin has no exceptions and wgpu-native aborts on
  a panic), and packs the relative relocations (0.5 MB; glibc 2.36 or newer
  to run, `RELR=0` for older). A release app is about 6.6 MB (`music`
  7.2 MB): wgpu-native with Rust's runtime about 1.2 MB of code, Gler's own
  about 2.2 MB, Odin's core library about 0.5 MB, the three embedded Inter
  weights about 0.9 MB, kb_text_shape about 0.55 MB (its Unicode tables
  included). Of Gler's own the tooling is about 0.2 MB (0.5 MB with what
  only it uses; `GLER_TOOLING=false`), AT-SPI 92 KB, grid 76 KB,
  transitions and animations 68 KB, COLR, gvar and CFF2 fonts 64 KB,
  filters 38 KB, container queries 20 KB, vertical writing 17 KB: a flag
  for one of those would save under 1% each, so there are none. The two
  heavier Inter weights are 0.6 MB (`GLER_BOLD_FONTS=false`). Sorting in the core goes through one small stable merge sort
  (`sort.odin`) shared by every element type, not a sort compiled per type.
- GPU choice is the app's: `Config.gpu` (`Low_Power`, the zero value, =
  integrated; `High_Performance` = discrete), overridable with `--gpu
  low|high|off`. Gler never wakes the discrete GPU unless asked. `Off`, and a
  machine whose GPU cannot start, draws on the CPU: the same pixels (parity is
  tested), only the damaged rects, no GPU memory. Each system has one GPU API
  (`GPU_BACKENDS`): Vulkan on Linux and Windows, Metal on macOS. Not Direct3D 12: wgpu compiles its shaders
  with FXC, about 20 s for Gler's pipelines, and every GPU vendor's Windows
  driver has Vulkan.
- `render_gpu` draws offscreen and reads back; a test requires it to match
  `render` within 2 levels per channel. With a `Gpu_Session` it keeps its
  GPU between calls and draws partial frames, as a window does.

Native backends can replace wgpu later behind the same
draw list (`gpu.odin` is backend-independent).

## Web

`-target:js_wasm32` builds the same app for a browser (`make
web`: `build/web/`, serve it over HTTP). The page has a `<canvas
id="gler">` sized by its CSS (`Config.canvas` names another: the app tells
`gler.js` which when it opens its window, `gler_canvas`, and a page without
it fails the load); the canvas
backing store follows its CSS size times `devicePixelRatio`: `gler.js`
re-syncs it (`gler_resized`) on a `ResizeObserver` on the canvas and a
`matchMedia` resolution listener, besides the window's `resize`. Platform code
is `web.odin` (input, cursor, clipboard, frames, the WebGPU requests) and
`sys_web.odin` ("Platform contract"); everything above them is shared,
including the WebGPU renderer (`gpu_wgpu.odin`, set up asynchronously:
frames start once the device arrives) and the CPU backend (`present.odin`).

- Loading: `index.html` starts fetching the module before its scripts load;
  `gler.js` compiles it as it downloads (`instantiateStreaming`, when the
  server says `application/wasm`) while the browser looks for a WebGPU
  adapter, and runs the app (`main`: fonts, stylesheets, the app's tree)
  without waiting for one: the adapter's answer (`gler_webgpu`) chooses
  the backend when it comes. Frames before then are skipped, the UI still
  updating and answering commands.
- Backends (`Window_Backend`): with WebGPU the window draws on the GPU as on
  the desktop. Without it (no `navigator.gpu`, no adapter, a device or
  pipelines refused before the canvas took a WebGPU context, or the page's
  `?gpu=off`, `runGler(wasm, {gpu: false})`) it draws on the CPU: the same
  draw list and damage (`present_frame`), rasterized by `gler/raster` (as
  screenshots are, `raster_draw`) into a frame it keeps, and copied to the
  canvas's 2D context with `putImageData`, only the damaged rects of a
  partial frame. Those are also all it rasterizes: each damaged rect in
  turn, from the commands that reach it (`Draw_Info`), a filtered group that
  does in its whole box (its blur reads px around the rect). The canvas then shows exactly what `screenshot` renders
  (`make web-smoke` checks it). At 931x1002 CSS px in headless Chromium a
  whole frame of the music example costs 35 to 60 ms, a hover 0.5 to 2 ms
  and a frame of its running animation 0.2 ms.
- Frames on demand: nothing runs while nothing changes. Every input
  handler, command, resize, media change and the GPU getting ready calls
  `gler_wake`, which asks for one animation frame; the frame
  (`gler_frame`) updates, draws and says when the next is due
  (`web_next_ms`: now while something is left to handle or show or a
  transition or animation runs, else after the next timer, tooltip or caret
  blink, else never), and `gler.js` asks for that frame (a timeout first
  when it is more than a frame away). `window.gler.frames` counts the
  frames run; an idle page runs none. A page nobody sees (another tab is in
  front) gets no animation frames: its turns come by timeouts then, as often
  as the browser allows (about one a second), so timers and posts go on. The media queries Gler reads
  (`prefers-color-scheme` and the rest) are read when the window opens and
  when one fires its `change` event (`gler_media_changed`), not per frame.

- kb_text_shape is compiled from its single header to a wasm32 object by
  clang (`web/kb_text_shape_wasm.c`) and linked in; the same Odin wrapper
  calls it (`shape_kbts_web.odin` declares the foreign procs), so text
  shapes identically on the desktop and the web.
- Size: `make web` links with `-o:size`, then `wasm-opt -Oz`
  (binaryen; repeating its passes until nothing shrinks takes six times as long
  for 0.2%) shrinks each module and strips its names, producers and target-features sections
  (it reads the features before dropping them). An example is about 3.5 MB
  raw, 1.42 MB gzip, 1.04 MB brotli; the three embedded Inter weights are
  about 0.9 MB of that raw (their TrueType hinting removed, as stb_truetype
  never runs it).
- Input: pointer events (mouse, pen, touch) on the canvas, keys and pastes
  of the page that target the
  canvas, the mirror DOM or the IME textarea, or `<body>` while Gler is
  what the user last engaged (`gler_key_ours`; a page's own inputs keep
  their keys: Backspace, Tab, paste, ...; Cmd works as Ctrl). A letter key
  is the letter the user's layout types (`KeyboardEvent.key`, as SDL's
  keycodes are on the desktop: Ctrl+Z is wherever the layout has Z), and so
  are signs and the keys with a name (Enter, the arrows, also of a number pad
  without NumLock); the rest goes by position (`KeyboardEvent.code`): digits,
  signs typed with Shift, letters of other scripts (`web_key`). Text comes through a transparent textarea
  `gler.js` keeps at the focused field's caret (`gler_ime`, synced from
  `ime_area` after each frame and each input event, as the desktop places
  SDL's IME area): its `input` events type text (`gler_text`), its
  composition events show the composition as the preedit and commit it
  (`gler_preedit`; `gler_compose_start` and `gler_commit`, through
  `begin_composition` and `commit_composition`, type nothing once a press or
  a move of the focus ended the composition with what it was by then), so input
  methods, dead keys, emoji pickers and a keyboard's correction of the word before
  the caret (a composition over text that is there) work; a
  composition's keys (`key` "Process") and, while a field has focus, keys
  that type a character are left to it. The app handles the events of each
  DOM event before the next one arrives, so typing stays ordered however
  rarely frames come (browsers throttle hidden pages; each handler frees
  its temp memory when it returns). Browser shortcuts other than editing
  ones stay the browser's (the app still gets them as keys): Ctrl (Cmd)
  with any key but the editing ones, F5, F11, F12 and, outside a Mac,
  Alt+Left/Right. A key that types a character other than a letter
  or digit while Alt is held (AltGr, which reports Ctrl+Alt on Windows; a
  Mac's Option) is text for the textarea, not a key for the app. Fields have
  the editing keys of the system the browser runs on (`gler_system`); on a
  Mac Cmd comes as Ctrl, the primary modifier of an app built for the web,
  and Ctrl as Super. Pointer events come from `gler.js` (`gler_pointer_down`
  and the rest, with the DOM's button and modifiers; a Mac's Ctrl+click is
  the right button), which captures the pointer while the left button is
  pressed (moves and the release keep coming off the canvas); the canvas's
  default actions for the other buttons (middle-button autoscroll, the
  browser's context menu, back and forward) are prevented. Files dragged
  onto the canvas hover what they are over; a drop reads each file
  (`arrayBuffer`, up to `MAX_DROP_BYTES`) and then hands them over
  (`gler_drop_file`, `gler_drop_end`) as one Drop. Mouse and pen press and drag;
  the primary finger is a tap (a press and release where it went down)
  unless it moves 8 px, then it scrolls what is under where it went down
  (as a wheel turned the other way), coasting after a flick with an
  exponential slowdown until it stops or nothing scrolls (the core's
  `touch_*`: gler.js only passes the finger's points to `gler_touch`); the canvas has
  `touch-action: none`. Points go through the canvas's
  box on screen (a CSS transform on the canvas scales them), and a window
  that loses focus (or the browser cancelling the pointer) with the button
  down releases it where the pointer was.
- Several apps can run in one page at once (`runGler(wasm, {canvas})` names
  the canvas an app draws on, an element or an id, instead of the one it
  names itself; `gler_canvas` hands the id in use back to the module, which
  addresses its canvas by id). Everything an app adds to the page that has an
  id (mirror, the options in it, announcer) takes it from a number of its
  own, each has its own listeners, IME textarea and clipboard events, and
  `destroy()` of one leaves the others running. A key or paste that targets
  `<body>` goes to the app the user last engaged; at load, only the first
  app of a page counts as engaged, the others wait for a press or focus on
  theirs. `window.gler` is the latest app still running; use the
  controllers `runGler` resolved to for the others (`make web-smoke`:
  counter and todo side by side).
- An app has JavaScript of its own through `runGler(wasm, {imports})`: a function
  that gets the module's memory and its exports, and returns the modules the app
  imports (`foreign import mine "mine"`).
- `runGler` resolves to a controller (also `window.gler`): `{ run, destroy,
  frames, gpu, audio }`. `destroy()` ends the app as `quit` does (`gler_shutdown`:
  `on_quit`, then the UI is destroyed: its window's listeners, the IME
  and mirror notices, its WebGPU surface unconfigured and its device
  destroyed, not only released, so the browser's GPU memory is free) and
  cleans what `gler.js` added: the pending frame and timer, every listener
  on the window, document and canvas (all added with one `AbortSignal`), the
  `ResizeObserver`, the matchMedia listeners, the IME textarea and password
  input, the mirror container and its style sheet, the audio graph, and the canvas's
  styles (touch-action, cursor, min-width and height); the canvas is
  replaced by a copy of itself (a canvas keeps for good the context, WebGPU
  or 2D, it was first asked for), and `window.gler` is removed. The
  module's instance, memory and import closures are then referenced by
  nothing the page holds (a WebGPU request still in flight is answered and
  released by the old instance, then it is garbage). `runGler` can then
  start an app in the same page, on the same canvas, with any
  backend; a start that fails (a page without the canvas, a module that
  does not load) cleans up the same way before it throws. Calling `destroy`
  again, or after the app quit, only cleans the page. `make web-smoke`
  starts, destroys and starts again (WebGPU, CPU, WebGPU) and compares the
  window's, document's and canvas's listeners, the page's nodes, style
  sheets and canvas style with those of a page that never started, and
  checks that no animation frame is asked for, the device was destroyed and
  the context unconfigured, and no error or console warning came.
- Sound (examples/music; any app can do the same): the module exports
  `gler_audio_fill(frames)`, which returns that many interleaved stereo
  f32 frames at 48 kHz in its memory, and asks `gler.js` for sound
  with `gler_audio_play(rate)` (and `_suspend`, `_running`, `_close`).
  `gler.js` keeps a `ScriptProcessorNode` (4096 frames per callback, about
  85 ms: the module renders on the page's thread, synchronously, from the
  state the app sets, as miniaudio's callback does on the desktop;
  an AudioWorklet would need its own instance of the synthesizer) on an
  `AudioContext` made at 48 kHz. Browsers start audio only after a user
  gesture: before the page's first press or key (`userActivation`) no
  context exists (nothing is logged), the first one makes and starts it,
  and a context that is suspended (the music player suspends it half a
  second after a pause, once the fade is over, so no audio thread stays
  awake) is resumed by the next play. A browser without Web Audio (or
  that cannot give 48 kHz) leaves the app silent, its UI clock
  running. The renderer (`examples/music/render.odin`) is shared with
  the desktop; nothing of this is in a module that does not call
  `gler_audio_play`, and `window.gler.audio()` reports the context's
  state and what its callbacks rendered (the smoke test checks a running
  context and a non-silent track after a real press, a stop after a pause
  and a restart after a play, without sound hardware).
- Closing the window (`destroy`) removes every DOM listener it added and
  frees its cursor images; a WebGPU adapter or device that arrives after
  that is released, not used (`web_window_gen`). A WebGPU adapter or device
  that is refused (or never comes back usable: `requestAdapter` resolves
  null on a blocklisted GPU, which the wgpu.js shim passes on as a success,
  so `gler.js` asks first) makes the window draw on the CPU; the console
  says why. A device the browser takes away (`GPUDevice.lost`) is replaced
  by a new adapter and device, the frame drawn again whole; after
  `WEB_GPU_LOSSES_MAX` (3) lost devices, or a replacement refused, the
  window draws on the CPU, on a fresh copy of the canvas (one that had a
  WebGPU context has no 2D one). `window.gler.gpu(lose)` reports the
  backend and the losses and can take the device away, for tests.
- Clipboard: the page's `paste`, `copy` and `cut` events, so the browser's
  Edit menu, its permission model and non-HTTPS origins work: the keys
  (Ctrl/Cmd+V, +C, +X) are left to the browser (`web_key_down` does not
  take them, nor prevent them), which fires the event on the focused
  element (the IME textarea holds the focused field's selection). A paste
  hands the event's text and HTML over (`gler_paste`); a copy or cut runs the app's
  own (`gler_copy`: Primary+C or +X, whatever is selected, a field or
  static text, as on the desktop) and puts the text it copied into the
  event's `clipboardData` (only for events that target Gler: the canvas,
  the mirror or, with focus nowhere, `<body>`; a page's own inputs keep
  theirs), or leaves the event to the browser when it copied nothing (a
  password field). The `clipboard` command and an app's own `set_clipboard`
  outside an event still write through `navigator.clipboard`, which needs
  a secure context and the page's permission, and fails silently without.
  Reading is the page's paste events' only: `clipboard` returns the text
  Gler last copied or the paste event's, not what other apps copied since.
  A paste of a PNG without text comes through `gler_paste_image`.
- Accessibility (`a11y_web.odin`): screen readers read a mirror DOM
  `gler.js` keeps over the canvas (the element with a `data-gler-a11y`
  attribute; its id, like the options' in it, the announcer's and the style sheet's selectors,
  is made from a number per app, so apps in one page do not clash). After each frame, input
  event and `gler.run` command that recomputed the UI, the tree is diffed
  against the one last published and the changes go to the page as one
  binary batch (`gler_a11y`: removals, then whole records of the new and
  changed nodes, with their children where those changed); nothing goes
  when nothing changed. The container is placed over the canvas (its box
  read) only when Gler's size changes, the canvas's box does
  (`ResizeObserver`) or the page scrolls or resizes, not per batch. The
  mirror has one element per node, nested as the
  tree is, each at its bounds (the container is scaled from Gler's px,
  which are CSS px, to the canvas's CSS box), with its ARIA role (the window
  an `application`, labels `role=none` text, sliders an `<input
  type=range>`, whose value assistive technology can set), `aria-label`,
  `aria-description` and state attributes (`aria-invalid`, `aria-required`,
  `aria-busy`, `aria-level` on headings and tree items given one,
  `aria-live`, `aria-expanded`, `aria-selected` on tree items and selected
  rows, a progress bar's `aria-valuenow`/`-valuemin`/`-valuemax` (none when
  indeterminate); landmarks, alerts, statuses and the kit roles are their
  ARIA roles: `progressbar`, `tree`, `treeitem`, `table`, `row`, `cell`,
  `columnheader`, `toolbar`). A text's own text is the content of its
  element (labels, headings, statuses: a browser announces a live region's
  changes). `announce` puts its message, as a new element, in one of two
  live regions (`role=status`, `role=alert`) the page keeps beside the
  mirror (`data-gler-announcer`, outside it so that an inert subtree
  cannot silence it), which clear after ten seconds; it travels in the
  same batch (record 3). An open dropdown's popup is a
  `listbox` of `option`s: its combo box has `aria-controls` on it and
  `aria-activedescendant` on the option the keyboard is on, while focus
  stays on the combo box. It is transparent and lets the
  mouse through to the canvas, but nothing in it is `display: none` or
  `visibility: hidden`, which would take it out of the page's
  accessibility tree. Focusable nodes get `tabindex=-1` (a slider's
  `<input>` always, so it never joins the page's Tab order, and `disabled`
  while its node is): when Gler's focus moves, DOM focus follows to the
  element, whose keys still reach Gler's key listener. While a modal
  dialog is open, every element outside it (its ancestors aside) is
  `inert`, so assistive technology can neither read nor focus what the
  dialog covers. A focused text field is the IME textarea's instead (a
  password field's is an `<input type=password>` holding its mask, which
  the browser keeps the IME, suggestions and screen readers' echo off; a
  read-only field's textarea is `readOnly`): it
  moves next to the field's element (hidden meanwhile) and takes its role,
  name, text and selection, and goes back to the container when the field
  loses focus; each update brings the mirror up to date before the textarea
  (the focus it takes follows the mirror: into a dialog that just opened,
  out of what went inert). Back the other way, a click on an element (a screen reader's
  activation) runs `a11y_do` Activate (else Focus), focus moving into one
  runs Focus, a slider's `input` event runs `a11y_set_value`, and an edit of
  the textarea other than typing (a replacement, a soft keyboard's deletion,
  a value set by assistive technology) runs `a11y_set_text` with the
  textarea's text and caret. Focus moved while the mirror is being written
  is Gler's own and is not sent back.
- No file system, no control socket, no title bar (the browser frames the
  page). File commands fail with a reason; `screenshot` replies with the PNG
  as a data URL. Agents drive the page with `window.gler.run(command)`, the
  same commands and JSON replies as the socket (`docs/DRIVING.md`).
- The window's `Config`: the page sizes the canvas, so `size` is only what
  the UI lays out to before the canvas has a box, `min_size` becomes the
  canvas's CSS `min-width`/`min-height` (the page scrolls past it rather
  than squeezing the UI), and `fixed_size` and `maximized` are ignored: a
  page has no window to resize or maximize. `try_create` never fails for
  the window (a page without WebGPU draws on the CPU).
- Ending: the app's `on_quit` (`gler.loop`) runs when the app quits (the
  frame that finds `quit` set, before `destroy`) and on the window's
  `pagehide` (the tab closing, a navigation away: the last moment a page
  reliably runs code), registered through odin.js by name since
  `core:sys/wasm/js` has no `pagehide` kind. A page that comes back from
  the back/forward cache goes on running, and `on_quit` may run again.

## Accessibility

`a11y.odin` builds the tree assistive technology sees on demand
(`a11y_tree`): the window first, then every node that shows in
document order, each with a role (from its kind; an open dropdown's popup
is a list box, a popover a dialog that is not modal, a menu's items menu
items, expandable when they open a submenu), a name (`label`, else
the shown text of the node `set_labelled_by` names, else its own shown
text with generated runs; a field's placeholder as a fallback), a
description (its tooltip), a value (a field's text, a combo box's choice, a
slider's or progress bar's value and range), states (focusable, focused,
disabled, checked, selected, expandable/expanded, modal, editable,
multiline, inert, read-only, invalid, required, busy, indeterminate; a
password field has its own role and its mask for a value) and its visible bounds. Bounds are where the node paints and hits: its box through
its and its ancestors' CSS transforms, cut by its clip chain as hit testing
cuts it (`layer_clip`). The items of a disabled radio group or tabs are
disabled (they cannot be chosen). Inert: behind an open modal dialog
(everything but the top dialog's subtree, its ancestors and window
chrome). `set_labelled_by(ui, control, label)` (a click on `label` focuses a field: `labelled_field`) is the relation HTML's
`<label for>` and `aria-labelledby` give: for a control whose label is a
separate node; the label's own `label` or its text and its shown
descendants' text names it. `display: none` and `visibility: hidden` boxes
are left out (their visible descendants hang from the nearest box that
shows); generated boxes are labels. A descendant's own `label` stands for it
in such a name (a labelled control that is typed or slid in gives its value
instead). A group with no children, name or state (a spacer, a bar of an
animated chart) is left out of the tree: it says nothing, and its bounds'
changes would be events for nobody. Actions (`a11y_do`, `a11y_set_value`,
`a11y_set_text`) go through the paths user input takes (a click, keys, the
slider and editing procedures), so the app gets its usual events; a node
that is hidden or behind an open dialog takes none (`a11y_actions` is empty
for it, and the three refuse); Activate
on a clickable box reports that box's own action (not a click at its
centre, which a control inside it could take).
Structure and semantics an app gives its nodes (all of them in a Desc's
constructors, with a `set_*` for each; nodes of another kind keep what their
kind gives them): `set_role(ui, node, role, level)` makes a col, row, text
or paragraph a `.Heading` (with a `level`, 2 when 0), a landmark
(`.Navigation`, `.Main`, `.Banner`, `.Content_Info`, `.Complementary`,
`.Region`, `.Search`, `.Form`: named by `label`) or an `.Alert` or `.Status`
(live regions), and `.None` takes the kind's role back:
`heading(text, level)` is a text that is one, and `col`, `row`, `text` and
`para` take `role =`. A text's own text names a heading; a col or row heading
is named by what it shows. The widgets a UI kit makes of boxes take roles
the same way: `.Progress_Bar`, `.Tree`, `.Tree_Item` (its `level`, 0 for
none given), `.Table`, `.Table_Row`, `.Cell`, `.Column_Header`, `.Toolbar`,
`.Splitter`,
and a document's `.List`, `.List_Item` and `.Block_Quote`;
a virtual list and its rows take them too (a tree or table that scrolls),
and a clickable box takes an item's (tree item, row, cell, column header:
it is a button with any other role). A col or row tree item, row, cell or
column header is named by what it shows, as a heading is.
`set_range_value(ui, node, value, min, max)` gives a progress bar its value,
kept where a slider keeps its own (`Node_Ext.value`, `range`) and read as
one (a value, a range); `nil`, and a progress bar never given one, is
indeterminate (the state; no value on the web). `set_expanded(ui, node,
Maybe(bool))` makes any node but a dropdown or a menu item with a submenu
(which keep their own) expandable and expanded or collapsed, `nil` not
expandable: a disclosure is a button with it, an accordion's header too.
`set_row_selected(ui, node, on)` is a tree item's or row's selected state
(selectable by their role). `set_active_row(ui, field, row)` says which row
the user is on while the focus stays in a field (a palette, a combo box; a
dropdown's open popup has it by itself):
AT-SPI's `ActiveDescendantChanged`, `aria-activedescendant` on the web. A
clickable box with the role `.Splitter` is a divider with a value
(`set_range_value`); `check` holds its length, not its thickness, to the
smallest target. They change no style: no pseudo-class matches
them, a kit toggles a class beside them (`.open`, `.selected`). `tree`
shows them (`role=tree-item level=2 expanded selected`,
`role=progress-bar value=40 min=0 max=100`, `indeterminate`). `set_live(ui, node, .Polite | .Assertive)` (a
`live =` parameter) makes a node a live region whose changes (its text, or
that of what is in it) assistive technology announces; an alert is
assertive and a status polite without it. `announce(ui, message, live)` says
something with no node to hold it (a toast that goes, a count of results, a
finished upload): the backends take what was announced after the update
that follows, and without assistive technology listening it goes nowhere
(at most 16 wait for a backend that has not taken them).
`set_invalid`, `set_required` and `set_busy` (`invalid =` and `required =`
for inputs, textareas and dropdowns) are the states `aria-invalid`,
`aria-required` and `aria-busy` give; they change nothing else.
`a11y_set_text` cleans the text as typing does (`field_value`) and
replaces only the part that differs from the field's text, so the caret
stays where the edit was (or goes where the caller's editor has it, its
`caret`). The package-internal `a11y_diff` compares two trees by node and names what changed
(added, children, role, name, description, value (with range, step, caret and
selection), states, bounds, relations): the platform
backends keep the last tree they published and turn the diff into their
events. What backends share beside the tree is in `a11y_text.odin`:
the copy of it they published (`A11y_Published`) and a node's text by
character, word, line and place. Backends (`A11y_Backend`, `a11y_backend_sync` after every update,
`a11y_backend_poll` in the wait loop): `a11y_atspi*.odin` (Linux),
`a11y_uia*.odin` (Windows), `a11y_ns*.odin` (macOS), `a11y_web.odin` (the
browser), `a11y_other.odin` (none).

On macOS `a11y_ns.odin` answers NSAccessibility, through which VoiceOver and
every other client read an app. SDL made the window, so the backend adds the
three methods AppKit starts from (`accessibilityChildren`,
`accessibilityHitTest:`, `accessibilityFocusedUIElement`) to the class of
its content view, and the last to the window's class, once a window is
open (`GLER_A11Y=0` keeps it off). Nothing else happens until AppKit
calls one of them, which it does when assistive technology looks at the
window: until then no tree is built and nothing is posted. An element is
an object of a class registered at run time (`GlerAccessibilityElement`, a
subclass of NSAccessibilityElement) that holds a node's handle and computes
each answer from the published tree. It answers by attribute name
(`a11y_ns_element.odin`; names, roles, actions and notifications in
`a11y_ns_defs.odin`), the older of AppKit's two protocols, as WebKit and
Chrome do: the newer has no attribute for an invalid field, a live region
or a busy node and no action that scrolls into view. The backend holds one
reference to each element it made; when the node leaves the tree, or the UI
is destroyed, the element lets go of both, posts that it was destroyed and
answers as gone for as long as a client keeps it. Everything runs on the
main thread, where AppKit asks while SDL waits for events; a request that
does something updates the UI, posts what changed, and wakes the loop
(`window_wake`) for the app's events and the frame. What macOS sees differs
from the tree in three ways: a group that says nothing is left out and its
children hang from the element around it; the texts and pictures in a button
(or another control named by its text) are left out, as in native apps; and
while a modal dialog is open the rest of the window is left out, as WebKit
does for `aria-modal`. Roles: a dropdown is a popup button whose open popup
is a menu, a tab a radio button of the subrole AXTabButton in a tab group, a
switch a checkbox of the subrole AXSwitch, tree items and table rows are
rows (of an outline, with their levels and which row discloses which; of a
table, with row and column counts, cells by column and row, and the column
headers; it has no AXColumns), a splitter an AXSplitter with its value;
headings are AXHeading with the level as the value, and landmarks, alerts,
statuses, tab panels and dialogs groups with the subroles WebKit gives them.
A name is AXTitle where it is on the control, AXDescription where it is a
label for it, and for a control `set_labelled_by` names, the element that
does (AXTitleUIElement). Text ranges count UTF-16 units, as NSString does:
fields and labels answer the string, box, line and character for a range,
index or point, a field's selection, selected text and value can be set.
Settable too: the focus, a slider's value, selected (which presses the
item), expanded. Actions: press, increment and decrement, confirm (Enter in
a one-line field), cancel (Escape for a dialog, menu or open popup), show
menu (a dropdown's popup, else the context menu of what can have the focus)
and scroll to visible. The focused element is the active row
(`set_active_row`) while its field has the focus. After each update the
diff becomes notifications (`a11y_ns_events.odin`): the focus, value, title,
selected text, selected rows or children, row count, expanded and
collapsed, invalid, busy, and one layout change for the window naming what
gained or lost children; a value change where the user is goes last, since
VoiceOver says the last one. macOS has no live regions outside web pages: a
changed text in one, an alert that comes, and what `announce` says are
announcement requests (medium priority when polite, high when assertive).
Moves are not posted: clients ask for positions when they need them.

On Linux `a11y_atspi.odin` speaks AT-SPI2 through a small D-Bus client of
its own (`dbus.odin`: Unix transports, EXTERNAL authentication, the wire
format, non-blocking I/O; no libdbus), answering requests in
`a11y_atspi_iface.odin`, sending events from `a11y_atspi_events.odin`, with
the interfaces' names, roles, states and introspection data in
`a11y_atspi_defs.odin`. It connects once a window is open, or
with `GLER_A11Y=1` (`0` keeps it off): the session bus's `org.a11y.Bus`
gives the accessibility bus (`AT_SPI_BUS_ADDRESS` overrides it, and
`Config.a11y_bus`, which also connects without a window, that), where the
app embeds its root under the registry's desktop as GTK and Qt do. Each
step is a message and its reply, driven from the wait loop, so the UI
thread never blocks; any failure leaves the backend off for good. Objects:
the application root, the window (a frame) as its only child, and one
object per Accessible at `/org/a11y/atspi/accessible/INDEX_GEN` (its node
handle), with Component, Action, Value, Text and EditableText as its role
takes them (a combo box's Text is its choice, whose change is a
SelectionChanged too while it is closed; an open one's selected option
is the highlighted one, which Up and Down move, and its active descendant; a label's, heading's or
status's is its name), and its LABELLED_BY / LABEL_FOR relations. Headings
are AT-SPI headings with the object attribute `level` (a tree item with a
level given has it too); progress bars, trees and tree items, tables, table
rows and cells, column headers and toolbars their AT-SPI roles (a progress
bar has the Value interface, read-only, and the indeterminate state without
a value; tree items and rows are selectable); the landmarks are
landmarks with the ARIA role in `xml-roles` (browsers' way), forms forms,
alerts alerts, statuses status bars; a live region has `live` and, with
what is in it, `container-live`; invalid and required are the states
invalid-entry and required, busy busy. Text takes characters: the caret,
the selection (one; `AddSelection`, `SetSelection` and `RemoveSelection` set
and collapse it, the caret going to its end) and `SetCaretOffset` work in
fields (a password field's offsets are its mask's) and in paragraphs the
mouse could select (`user-select`; one selected in the window at a time),
`GetOffsetAtPoint` finds a point in either, `GetCharacterExtents` and
`GetRangeExtents` say where characters show, and `GetText` and the string,
word, line and paragraph queries go by the unit asked for. EditableText's
`CopyText`, `CutText` and `PasteText` use the clipboard (a password field's
text never goes to it). `Component.ScrollTo` (to a corner, an edge, or the
least that shows it) and `ScrollToPoint` scroll the containers around an
object at once, not as `scroll-behavior` says. The cache at
`/org/a11y/atspi/cache` lists every object (`GetItems`: reference,
application, parent, index, child count, interfaces, name, role,
description, states), and `AddAccessible` and `RemoveAccessible` keep
clients' copies right: a node entering the tree is added (before its
parent's ChildrenChanged names it), one leaving is removed (each of its
descendants too). `announce` is the `Announcement` event (politeness in
detail1: 1 polite, 2 assertive; the text the value), and so is a change of a
live region's text, or an alert that comes (`a11y_live_change`): Orca does not
follow the live attributes outside of web pages. A virtual list says how many
rows it has (`setsize`) and a row which it is (`posinset`); on Windows and the
web they have the same. Nodes behind an open dialog are neither enabled nor
sensitive. Requests are
answered from the published tree, rebuilt when the UI frame or the focus
moved; actions run `a11y_do` and friends, then update the UI, so the reply
and later requests see their effect. Events (states, children,
name/description/value, bounds, text and caret, focus, window activation)
come from `a11y_diff` after each update: a StateChanged for every AT-SPI
state bit that flipped, those derived from others too (collapsed,
enabled/sensitive, showing from the bounds, has-tooltip), since clients
cache state sets and update them only from events. Events go only while
the registry reports event listeners, kept with the events each registered
(`Object:StateChanged`; deregistering a pattern drops what it covers, as
the registry does): only signals
whose sender is the registry's unique name count (the sender of its first
reply; the match rules say `sender=` too), since any client of the bus can
send them, and the bus's `NameOwnerChanged` drops a listener that left
(the registry deregisters a client's listeners then, too):
without assistive technology no tree is built until something asks.
BoundsChanged, which every scroll and animation raises and no client
caches, goes only when a listener registered for it (`Object:BoundsChanged`,
`Object:` or every event), as at-spi2-core's bridge decides; screen readers
do not. The tree is built in one walk that carries the transforms down
(the clip chain reads its ancestors' from it) and its children share one
slice; the published tree indexes its nodes by node index, which the diff
reuses. A tree that differs from the published one in nothing (most
frames: an animation, a blinking caret) is not copied again. Rebuilding it
whole is about 55 ns a node (13 µs for 250 nodes, a screen of music's size)
and nothing in the UI says which nodes' names, states or bounds a change
reached (a name reads other nodes through `labelled_by`; focus, dialogs and
popovers move states of nodes far from them), so it is rebuilt whole and
diffed, not patched. Frames that only animate leave it for up to 500 ms, or
until the animations end (`a11y_waits`, the browser's mirror too); a request
gets the tree of its frame. While a
window sleeps in SDL_WaitEvent the window's watcher waits on the bus socket
too, beside the control socket's (one thread); a headless app polls the bus
in `control_io`. The watcher only ever polls a descriptor that is open: it
is held out of poll() while the session connection closes once the
accessibility bus's is open, or while the connections close when the
backend stops; a connection that broke the protocol stays open (`Broken`)
until then.
The client keeps to limits: the handshake's lines are at most 4 KiB, a turn
reads at most 1 MiB, a message (header and body together) at most 64 MiB,
and a connection whose unsent output passes 8 MiB (plus its biggest answer:
the cache of a big tree) is dropped; type 0
messages and lengths that do not fit are malformed (the connection goes).
Method calls with a body that does not hold their arguments are answered with
InvalidArgs, `Properties` takes an empty interface name for all of them, and
`EditableText.InsertText` counts characters (a length that is a byte count
inserts all the text, which is never more characters than bytes).

On Windows `a11y_uia.odin` is a UI Automation provider: Narrator, NVDA and
other clients ask the window for its elements with a message
(`WM_GETOBJECT`, which the backend hears by wrapping the procedure of SDL's
window) and call COM objects. Until that message comes the backend only waits:
no tree, no thread, and `UIAutomationCore.dll` not loaded (its procedures are
looked up by name, so an app starts where one is missing; without the first
ones there is no accessibility, without `UiaRaiseNotificationEvent`, before
Windows 10 1709, no `announce`). `GLER_A11Y=0` keeps it off. The window is
the fragment root (its host's element gives it the title bar and the Window
pattern); each Accessible a client reaches gets one element, kept until its
node leaves the tree, whose automation id is the node's id and whose runtime
id is its handle. A row and a live region without a name are named by what
they show, and plain groups that say nothing are not in the control view.
Requests are in `a11y_uia_iface.odin`, text in `a11y_uia_text.odin`, ids and
the table of roles in `a11y_uia_defs.odin`.

Patterns, by role: Invoke (buttons, links, menu items, clickable tree items,
rows, cells), Toggle (check boxes, switches), Value (fields, set as
`a11y_set_text` does; a dropdown's choice and a slider's shown value to read),
RangeValue (sliders to set; progress bars, spin buttons and splitters to
read), SelectionItem and Selection (options, tabs, radio buttons, tree items,
table rows and what holds them), ExpandCollapse (dropdowns, submenus,
disclosures; for a tree item or row only its state, since what a click on one
does is the app's), ScrollItem (every node), Window (dialogs and popovers:
Close is Escape) and Text, with the caret's Text2, for fields and texts.
Ranges move by grapheme, word (with the spaces after it), laid-out line,
paragraph and document, are found again by their place when the text changes,
and say where they show line by line. Text attributes other than IsReadOnly,
the Grid and Table patterns (a table is its rows and cells by role and name)
and elements inside text (a paragraph's links are its children, not parts of
its ranges) are not provided.

Threads: `UseComThreading` has COM deliver every call to the UI's thread
through its message loop, so a call runs while SDL takes messages
(`window_next` sets `Platform_Window.pumping`) or while clients are told what
changed (UI Automation takes calls as it waits in there): between the app's
turns. There the tree is brought up to date first and an action updates the
UI and wakes the loop, for the app's events. A call that comes at any other
time reads the tree as it was published, and an action is refused with "retry
later". A client in the
app's own process must be on another thread.

Events come from `a11y_diff` of each update, once a client asked and while
`UiaClientsAreListening`: the properties that changed, ChildrenInvalidated,
text and caret, selection, live regions, menus, tooltips and dialogs that
opened, and `announce` as a notification (assertive: ImportantAll, polite:
All). They are noted when the tree is published and told after the update
(`uia_tell`), never from inside a request. Focus is told while the window has
it: the focused node, or its active row (`set_active_row`), whose field keeps
its text events. Bounds are read, not told.

Clients keep objects longer than nodes and UIs live. An object holds its node
handle and a small shared record that outlives the UI (`Uia_Link`), on the
process's heap: once its node or UI is gone every call answers
UIA_E_ELEMENTNOTAVAILABLE, and `UiaDisconnectProvider` has UI Automation drop
what it kept. `tests/uia_windows_test.odin` starts the test program again as
an app with every widget and reads and drives it from outside through
`IUIAutomation`, as a screen reader does.

## Driving

One text command per line in, one JSON line out, two ways in. The control
socket: every app with a window, and every `--headless` app, listens by
default (like Tern), so an agent can drive an app it did not start:
`<runtime dir>/gler/APP-PID.sock` (a `0700` directory of the user, checked before use), readable and writable by the user only.
The same binary is the client (`APP ctl COMMAND`) and finds the running
instance itself. Commands find nodes by selector, key, or what they show and
are (`target.odin`: `:text()`, `:contains()`, `:role()`, over the accessible
name and role, kept out of the CSS parser), a reply lists the events its
command made (`log_event`, called where a batch is handed over and only
while a reply waits), and an app adds commands of its own as Action events
(`app_command.odin`). Off with `--no-control`, `Config.no_control` or
`-define:GLER_CONTROL=false` (`--headless` refuses `--no-control`: nothing
could drive it). A `wait` that does not hold yet (`Waiting`, expect.odin) is
checked again each turn of the loop and holds back only its own client's
commands; its deadline is one of `next_tick_ms`. `-define:GLER_TOOLING=false` removes all of it (socket, `ctl`,
`run`, commands, recording, the web bridge) from the binary, for apps that must
not be drivable (`docs/DRIVING.md`, "Building without tooling"). And `run`: a batch from a file or a pipe (`APP run [FILE]`,
`Config.commands`), replies on stdout, exit status for CI. No MCP server, no
separate CLI. Reference: `docs/DRIVING.md`.

## Determinism rules

- Text metrics come from the bundled fonts and the app's `add_font`s. System
  fonts are only a fallback for characters none of them has (CJK, emoji), so a
  text with such characters measures differently on machines with different
  fonts; `Config.no_system_fonts` removes that dependency (the tests set it).
- No wall-clock time in style, layout or paint: they read the UI clock
  (`clock_ms`), which follows real time only with a window. Without one it
  starts paused at 0 and moves only with `clock step MS` (or `clock
  settle`), so caret blink, transitions and app timers (`every`, `after`)
  run the same on every run.
- Transitions (`transition.odin`) happen in the style pass: each node's new
  computed style is compared with its previous target, and running ones
  write the value for the current clock into the style before children
  inherit it. While any run, each move of the clock (a running clock wakes
  the loop every 16 ms) advances them on the moving nodes' stored cascaded
  styles without a cascade, or restyles those nodes' subtrees when the
  values reach other nodes (see Style above); layout runs only when a new
  value changes something layout reads (a width, a padding), not for
  colors, opacity or transforms. A retargeted transition is CSS's reversing:
  each running transition keeps its reversing-adjusted start value
  (`rasv`) and reversing shortening factor (`rsf`), and a new target equal
  to the running one's `rasv` starts a transition from what shows with
  `rsf = |ease(progress) * old.rsf + 1 - old.rsf|` of the duration (and of a
  negative delay). One that runs to its end (`end_transition`) appends a
  `Transition_End` event; cancelling (`drop_transition`: retargeted, an
  animation took the property, hidden, removed) raises none.
- What leaves (`leave.odin`, CSS `leave-animation`): the node goes at once, so
  that focus, input, `find` and accessibility never see something half gone;
  what animates is a picture of it, the draw commands that show it
  (`paint_alone`, into an arena of its own), kept in `UI.leaving` when it closes,
  gets `display: none` or is removed. The keyframes are sampled then, 16 steps
  of an opacity and a matrix from how it shows, and `paint_leaving` draws the commands
  in a group with both, cut by the clips it was in: when the node's parent has painted its
  children (`Leaving.under`; so sticky headers, open menus and dialogs stay over it, and
  its ancestors' groups, their opacity and filters, hold it), or after the tree for what was a layer
  itself and for a picture whose parent went or does not show. Only what a frame showed leaves one
  (`Node_Bit.Painted`, set by `paint_node`, taken back when `display` changes), never more than
  `FADES_MAX` of one update (then none: `UI.leave_full`), and none under less motion. The glyph
  cache frees no mask while a picture shows, whose commands point at masks without asking for them
  each frame; at twice its budget the pictures go instead (`glyph_cache_trim`). Rejected: CSS's
  own way (`allow-discrete`, `@starting-style`), which keeps the real node
  displayed, and so in layout and `:open`, until the end, and has no answer for removed ones.
- Changes that move (`animate_changes.odin`): `animate_changes(node)` notes where the
  nodes in it are in their parents (`box`, which knows no scrolling) and how far a transform shows
  them from there; the update after the change starts, for each that shows
  elsewhere, a transition of `translate` of Gler's own (`Running_Transition.own`: no
  `transition-*` lists it, no event ends it) from there, so painting, hit testing
  and ink need nothing new. New nodes get one of `opacity` (all, or with more than `FADES_MAX` none), removed ones a
  picture; a list's rows that come into view after sliding ones slide with them. Scrolling is
  no move, but for an offset the layout took back because the change left less to scroll
  (`Changes_Was.scroll`): what was shown there slides from where it was. When a slide ends, and
  after every layout, the hover goes to what is under the pointer now (`refresh_hover`), as after a scroll; not at the steps of the
  app's transitions and animations (a box that its `:hover` moves away would go and come back for ever), and after a layout not for a finger, which is gone, and without a tooltip where the focused node has its own or a press or key hid the last. It is a call,
  not a property: only the app knows a reorder from typing or a resize, which
  must show at once.
- Transitions of lists and records (`transition_lists.odin`): the background
  and mask position and size lists, clip-path shapes, object-position, the
  border-image sizes and aspect-ratio are written into `Anim_Vec`s with
  unit codes in `Anim_Kind.ops` (equal kinds interpolate), layer lists
  repeated to their least common multiple (`pad_lists`). What a frame
  makes of a list or a shape is a record flagged `transient` in `bg_lists`
  or `clip_shapes` (found again by their content, like parsed ones); after
  `update`, once there are twice as many as the last sweep left (at least
  64), `lists_collect` frees those no style, stored cascaded style or
  pseudo-element style holds (they go on a free list) and rebuilds the
  indexes, so a running transition keeps both bounded.
- A color function that reads `currentcolor` (`color-mix()`, `rgb(from
  currentcolor ...)`) cannot resolve when its sheet is parsed: parse_color
  keeps it as CSS text (`Deferred_Color`, a Value variant held by pointer,
  checked against black) in the color properties that read their value
  through `color_value`, and compute_style parses it again against the
  element's color (`eval_deferred_color`). `Exact_Color.wide` keeps the out-of-range hsl and hwb
  values of a relative color's origin.
- Animations (`animation.odin`) run in the same pass, after transitions:
  `@keyframes` blocks are compiled with their sheet (declarations through
  the same `parse_declaration`) into one track of points per property
  (`Keyframe_Track`), and each node's animations (`ui.animations`,
  one per name slot) work out their progress from the clock and write
  keyframe values interpolated with the transition encoders. Finished or
  paused ones stop ticking; `settle` skips endless ones so it always ends.
- Every reply that describes the UI carries the frame number it reflects.

## What may change

From v1 on, code written against these keeps compiling and working: the
constructors, the node and event procedures, `Config`, the commands and their
replies, and the CSS in `docs/CSS.md`. New procedures, parameters with a default
at the end, enum values (events, keys, roles, kinds) and commands may come with
any release: switch over the values with `#partial switch`; a command an app added
keeps its place when Gler gets one of the same name.

Outside that promise, though public: every procedure whose comment ends in
"Internal: may change in any release.", with the types it uses. Only a host or
a test needs those: sockets, `ctl`'s client, `render_gpu`, tables (`PROP_INFO`, `COMMAND_NAMES`), snapshots
(`take_snapshot`), the statistics (`style_records`), `computed_style`. So are the
fields of `UI` and `Style`, and those of `perf`'s reply.

Before v1 a person still has to try what only automatic tests have: a screen
reader (NVDA or Narrator, VoiceOver) and an app in daily use on Windows and
macOS.

## Known simplifications

A scroll shifts every box of the container that
scrolled (`rescroll`). The walks over the tree recurse (up to about 3.5 KB of
stack a level, painting nested stacking contexts), so it nests 200 boxes deep
at most: what an app nests deeper goes beside its parent (`nest_in`), as
browsers do parsing HTML, and `check` reports it. Unicode line breaking
with word lists an app adds (`gler/words`: Thai, Lao, Khmer, Myanmar;
without one they break only at spaces; hyphenation patterns bundled for US English, German, French, Spanish and
Turkish), smooth scrolling
(`scroll-behavior: smooth`) eases programmatic scrolls (the `scroll`
command, `scroll_to`, `scroll_to_row`, `scroll_into_view`) and the wheel's notches; focus reveals
and scrollbar drags move at once and cancel an easing one, there is no
overscroll bounce or `overscroll-behavior`, the frame counter advances on every recompute even when
nothing visible changed. A double click on Gler's title bar does not maximize the
window on Linux, nor does the right button open the system's menu there: a press
on the bar is the window manager's from the start (it moves the window), and SDL
does not tell of it. A second finger pinches (`set_zoomable`); there is no
two-finger scroll.

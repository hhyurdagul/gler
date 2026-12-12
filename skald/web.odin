#+build js
package skald

import "base:runtime"
import "core:encoding/base64"
import "core:fmt"
import "core:math"
import "core:strings"
import js "core:sys/wasm/js"
import "core:unicode/utf8"
import raster "raster"
import "vendor:wgpu"

// The browser: the UI draws on a <canvas> (id "skald", or Config.canvas)
// with WebGPU, takes input from DOM events, and runs from the page's
// animation frames: `main` returns after `sk.loop`, then `step` (exported,
// called by odin.js every frame) updates the UI, hands the app its events and
// draws. web/skald.js loads the module and adds `window.skald.run(command)`,
// which runs a command like the control socket does and returns its reply.
//
// Typing and the IME (compositions, dead keys, emoji pickers) arrive through
// a transparent textarea skald.js keeps at the focused field's caret. Screen
// readers read a mirror DOM skald.js keeps over the canvas (a11y_web.odin).
// Not here (yet): the system clipboard for copying out beyond the page's own
// paste events, files (see sys_web.odin).

foreign import skald_js "skald"

@(default_calling_convention = "contextless")
foreign skald_js {
	// navigator.clipboard.writeText
	skald_clipboard_write :: proc(text: string) ---
	// matchMedia results as bits (see web_sync_media)
	skald_media_prefs :: proc() -> u32 ---
	// Places the IME textarea at the caret of the focused field (canvas
	// px: its content box and the caret's x in it) and focuses it, or
	// blurs it (`active` false).
	skald_ime :: proc(active: bool, x, y, w, h, caret: f64) ---
	// Applies a batch of accessibility changes to the mirror DOM (format:
	// a11y_web.odin); an empty one takes it down.
	skald_a11y :: proc(batch: []byte) ---
	// Whether the keydown being handled is Skald's: it targets the canvas,
	// the mirror DOM or the IME textarea (or nothing, while Skald is what the
	// user last engaged), not the hosting page's own input.
	skald_key_ours :: proc() -> bool ---
	// The id of the canvas the window opens on (see window_open); the page
	// must have it.
	skald_canvas :: proc(id: string) ---
	// Where the wheel event being handled happened (client px): odin.js
	// stores a wheel event's deltas where a mouse event's position goes.
	skald_wheel_at :: proc(at: ^[2]f64) ---
	// Whether the page runs on a Mac (Option and Command are its modifiers).
	skald_is_mac :: proc() -> bool ---
	// Tells the page the window cannot draw (no WebGPU adapter or device),
	// which it shows to the user instead of a blank canvas.
	skald_failed :: proc(message: string) ---
}

Window :: struct {
	open:            bool,
	canvas:          string, // element id
	gpu:             Gpu,
	scale:           f32,    // physical px per logical px (devicePixelRatio)
	pixel_size:      [2]u32,
	presented_frame: u64,
	needs_redraw:    bool,
	cursor:          Cursor,
	cursor_ref:      Cursor_Ref, // its images (0: none loaded)
	cursor_urls:     map[Cursor_Ref]string, // cursor images as PNG data: URLs
	pressed:         bool, // the left button is down (moves and releases follow it off the canvas)
	last_press:      f64,  // ms, for counting clicks
	last_press_at:   [2]f32,
	clicks:          int,
	ime_on:          bool,
	ime_area:        [5]i32, // last area sent to skald_ime
	mac:             bool,   // the page runs on a Mac
}

// The UI `loop` runs (one per page).
@(private)
web_ui: ^UI

@(private)
web_clipboard: string

@(private)
DOUBLE_CLICK_MS :: 500

@(private)
apply_tool_args :: proc(cfg: ^Config) -> Tool_Mode {
	return .None
}

// Which window the asynchronous WebGPU setup (adapter, then device) belongs
// to: bumped when a window opens and again when it closes. The callbacks get
// it back with their results; one that finds it changed is for a window that
// is gone (its UI freed, maybe another UI at the same address), and only
// releases what it was given.
@(private)
web_window_gen: uintptr

@(private)
window_open :: proc(ui: ^UI) -> string {
	w := &ui.window
	w.canvas = ui.config.canvas if ui.config.canvas != "" else "skald"
	w.open = true
	w.scale = 1
	w.mac = skald_is_mac()
	ui.config.titlebar = .None // the browser frames the page
	skald_canvas(w.canvas)

	// Every listener is removed again by window_close (same procedures,
	// same `ui`), so none outlives the UI it holds.
	js.add_event_listener(w.canvas, .Mouse_Down, ui, web_mouse_down)
	js.add_event_listener(w.canvas, .Mouse_Out, ui, web_mouse_out)
	js.add_event_listener(w.canvas, .Wheel, ui, web_wheel)
	js.add_event_listener(w.canvas, .Context_Menu, ui, web_context_menu)
	js.add_window_event_listener(.Mouse_Move, ui, web_mouse_move)
	js.add_window_event_listener(.Mouse_Up, ui, web_mouse_up)
	js.add_window_event_listener(.Key_Down, ui, web_key_down)
	js.add_window_event_listener(.Resize, ui, web_resize)
	js.add_window_event_listener(.Blur, ui, web_blur)
	window_sync_size(ui)

	// WebGPU answers asynchronously: until the device is ready, frames are
	// skipped (the UI still updates and answers commands).
	web_window_gen += 1
	g := &w.gpu
	g.allocator = ui.allocator
	g.instance = wgpu.CreateInstance(nil)
	selector := fmt.tprintf("#%s", w.canvas)
	g.surface = wgpu.InstanceCreateSurface(g.instance, &{
		nextInChain = &wgpu.SurfaceSourceCanvasHTMLSelector{chain = {sType = .SurfaceSourceCanvasHTMLSelector}, selector = selector},
	})
	power: wgpu.PowerPreference = .LowPower if ui.config.gpu == .Low_Power else .HighPerformance
	wgpu.InstanceRequestAdapter(g.instance, &{compatibleSurface = g.surface, powerPreference = power}, {callback = web_on_adapter, userdata1 = ui, userdata2 = rawptr(web_window_gen)})
	return ""
}

@(private)
web_on_adapter :: proc "c" (status: wgpu.RequestAdapterStatus, adapter: wgpu.Adapter, message: string, userdata1, userdata2: rawptr) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := (^UI)(userdata1)
	live := uintptr(userdata2) == web_window_gen // else `ui` may be freed: touch nothing of it
	if status != .Success {
		if live do web_gpu_failed(fmt.tprintf("no WebGPU adapter: %s", message))
		return
	}
	if !live {
		wgpu.AdapterRelease(adapter)
		return
	}
	ui.window.gpu.adapter = adapter
	wgpu.AdapterRequestDevice(adapter, &{
		uncapturedErrorCallbackInfo = {
			callback = proc "c" (device: ^wgpu.Device, type: wgpu.ErrorType, message: string, userdata1, userdata2: rawptr) {
				context = runtime.default_context()
				fmt.eprintfln("skald: WebGPU %v error: %s", type, message)
			},
		},
	}, {callback = web_on_device, userdata1 = ui, userdata2 = userdata2})
}

@(private)
web_on_device :: proc "c" (status: wgpu.RequestDeviceStatus, device: wgpu.Device, message: string, userdata1, userdata2: rawptr) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := (^UI)(userdata1)
	live := uintptr(userdata2) == web_window_gen
	if status != .Success {
		if live do web_gpu_failed(fmt.tprintf("no WebGPU device: %s", message))
		return
	}
	if !live {
		wgpu.DeviceRelease(device)
		return
	}
	w := &ui.window
	w.gpu.device = device
	gpu_setup(&w.gpu)
	gpu_configure(&w.gpu, w.pixel_size)
	w.needs_redraw = true
}

// The window cannot draw: the console has it, and so does the page, which
// would show a blank canvas otherwise.
@(private)
web_gpu_failed :: proc(message: string) {
	fmt.eprintfln("skald: %s", message)
	skald_failed(message)
}

@(private)
window_close :: proc(ui: ^UI) {
	w := &ui.window
	if !w.open do return
	web_window_gen += 1 // a pending adapter or device is for nobody now
	js.remove_event_listener(w.canvas, .Mouse_Down, ui, web_mouse_down)
	js.remove_event_listener(w.canvas, .Mouse_Out, ui, web_mouse_out)
	js.remove_event_listener(w.canvas, .Wheel, ui, web_wheel)
	js.remove_event_listener(w.canvas, .Context_Menu, ui, web_context_menu)
	js.remove_window_event_listener(.Mouse_Move, ui, web_mouse_move)
	js.remove_window_event_listener(.Mouse_Up, ui, web_mouse_up)
	js.remove_window_event_listener(.Key_Down, ui, web_key_down)
	js.remove_window_event_listener(.Resize, ui, web_resize)
	js.remove_window_event_listener(.Blur, ui, web_blur)
	if web_ui == ui do web_ui = nil // the page's exports find no UI
	if w.ime_on do skald_ime(false, 0, 0, 0, 0, 0)
	if w.gpu.instance != nil do gpu_destroy(&w.gpu)
	for _, url in w.cursor_urls do delete(url, ui.allocator)
	delete(w.cursor_urls)
	w^ = {}
}

// True while the app shows a window: false for headless apps, command runs
// (`run FILE`) and tests, which have no screen (and a paused clock).
window_is_open :: proc(ui: ^UI) -> bool {
	return ui.window.open
}

// The canvas's CSS size is the UI's size; its drawing buffer gets the
// device's pixels.
@(private)
window_sync_size :: proc(ui: ^UI) {
	w := &ui.window
	r := js.get_bounding_client_rect(w.canvas)
	w.scale = f32(js.device_pixel_ratio())
	if w.scale <= 0 do w.scale = 1
	size := [2]f32{f32(r.width), f32(r.height)}
	if size.x <= 0 || size.y <= 0 do size = ui.size
	pixels := [2]u32{u32(math.round(size.x * w.scale)), u32(math.round(size.y * w.scale))}
	if pixels != w.pixel_size {
		w.pixel_size = pixels
		js.set_element_key_f64(w.canvas, "width", f64(pixels.x))
		js.set_element_key_f64(w.canvas, "height", f64(pixels.y))
		if w.gpu.ready do gpu_configure(&w.gpu, pixels)
	}
	set_window_size(ui, size)
	w.needs_redraw = true
}

// The `size` command: sets the canvas's CSS size.
@(private)
window_resize :: proc(ui: ^UI, size: [2]f32) {
	w := &ui.window
	js.set_element_style(w.canvas, "width", fmt.tprintf("%vpx", math.round(size.x)))
	js.set_element_style(w.canvas, "height", fmt.tprintf("%vpx", math.round(size.y)))
	window_sync_size(ui)
}

@(private)
window_present :: proc(ui: ^UI) {
	w := &ui.window
	if ui.pointer.x >= 0 {
		c, ref := cursor_spec_at(ui, ui.pointer)
		img, _, hot, has_img := cursor_image(ui, ref)
		if !has_img do ref = 0
		if c != w.cursor || ref != w.cursor_ref {
			w.cursor, w.cursor_ref = c, ref
			value := CURSOR_NAMES[c] if c != .Auto else "default"
			if has_img {
				url, made := w.cursor_urls[ref]
				if !made {
					canvas := raster.Canvas{w = img.w, h = img.h, pixels = img.pixels}
					if png, ok := raster.encode_png(&canvas, context.temp_allocator); ok {
						url = strings.concatenate({"data:image/png;base64,", base64.encode(png, allocator = context.temp_allocator)}, ui.allocator)
					}
					if w.cursor_urls == nil do w.cursor_urls = make(map[Cursor_Ref]string, ui.allocator)
					w.cursor_urls[ref] = url
				}
				if url != "" do value = fmt.tprintf("url(%s) %d %d, %s", url, hot.x, hot.y, value)
			}
			js.set_element_style(w.canvas, "cursor", value)
		}
	}
	if w.gpu.ready do present_frame(ui)
}

// `sk.wait` refuses to run in a browser, so this is never reached.
@(private)
window_wait :: proc(ui: ^UI, block: bool) -> bool {
	return false
}

@(private)
window_wake :: proc "contextless" (data: rawptr) {}

@(private)
window_minimize :: proc(ui: ^UI) {}

@(private)
window_toggle_maximize :: proc(ui: ^UI) {}

@(private)
window_clipboard_get :: proc() -> string {
	return web_clipboard
}

@(private)
window_clipboard_set :: proc(text: string) {
	delete(web_clipboard)
	web_clipboard = strings.clone(text)
	skald_clipboard_write(text)
}

// --- Input ---
//
// Every handler below runs from the browser's event loop, not from `step`:
// its temp allocations (a handler's own, the update's, the app's) are
// released when it returns, whatever the page's frames do (browsers stop
// them in a hidden tab).

// Where a client point is in the UI's px. The canvas's box on screen is what
// the pointer is in: scaled back when a CSS transform (or a zoom) changed it
// since the UI last sized itself, which nothing announces.
@(private)
web_point :: proc(ui: ^UI, client: [2]f64) -> [2]f32 {
	r := js.get_bounding_client_rect(ui.window.canvas)
	scale := [2]f64{1, 1}
	if r.width > 0 && r.height > 0 do scale = {f64(ui.size.x) / r.width, f64(ui.size.y) / r.height}
	return {f32((client.x - r.x) * scale.x), f32((client.y - r.y) * scale.y)}
}

@(private)
web_mouse_point :: proc(ui: ^UI, e: js.Event) -> [2]f32 {
	return web_point(ui, {f64(e.mouse.client.x), f64(e.mouse.client.y)})
}

@(private)
web_mouse_down :: proc(e: js.Event) {
	ui := (^UI)(e.user_data)
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	if e.mouse.button != 0 do return
	w := &ui.window
	p := web_mouse_point(ui, e)
	d := p - w.last_press_at
	if e.timestamp - w.last_press < DOUBLE_CLICK_MS && d.x * d.x + d.y * d.y < 16 {
		w.clicks += 1
	} else {
		w.clicks = 1
	}
	w.last_press, w.last_press_at = e.timestamp, p
	w.pressed = true
	js.event_prevent_default() // no text selection or focus change on the page
	pointer_down(ui, p, w.clicks)
	web_handle_events(ui)
}

@(private)
web_mouse_move :: proc(e: js.Event) {
	ui := (^UI)(e.user_data)
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	p := web_mouse_point(ui, e)
	inside := p.x >= 0 && p.y >= 0 && p.x < ui.size.x && p.y < ui.size.y
	if inside || ui.window.pressed do pointer_move(ui, p)
}

@(private)
web_mouse_up :: proc(e: js.Event) {
	ui := (^UI)(e.user_data)
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	if e.mouse.button != 0 || !ui.window.pressed do return
	ui.window.pressed = false
	pointer_up(ui, web_mouse_point(ui, e))
	web_handle_events(ui)
}

@(private)
web_mouse_out :: proc(e: js.Event) {
	ui := (^UI)(e.user_data)
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	if !ui.window.pressed do pointer_move(ui, {-1, -1})
}

// The window lost the focus (another window or tab came to the front) with
// the button down: the release goes to that other place, so it is made here,
// where the pointer last was, or the press would stay for good (moves would
// go on dragging, the pointer's captured state never ending).
@(private)
web_blur :: proc(e: js.Event) {
	ui := (^UI)(e.user_data)
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	if !ui.window.pressed do return
	ui.window.pressed = false
	pointer_up(ui, ui.pointer)
	web_handle_events(ui)
}

@(private)
web_context_menu :: proc(e: js.Event) {
	js.event_prevent_default()
}

@(private)
web_resize :: proc(e: js.Event) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	window_sync_size((^UI)(e.user_data))
}

@(private)
web_wheel :: proc(e: js.Event) {
	ui := (^UI)(e.user_data)
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	js.event_prevent_default() // the UI scrolls, not the page
	scale: f64 = 1
	#partial switch e.wheel.delta_mode {
	case .Line: scale = WHEEL_STEP
	case .Page: scale = f64(ui.size.y)
	}
	// The wheel turns where the pointer is, which odin.js does not say (it
	// stores a wheel event's deltas where a mouse event's position goes):
	// skald.js noted it. `ui.pointer` is where a mouse last moved, which is
	// nowhere before it moved at all.
	at: [2]f64
	skald_wheel_at(&at)
	pointer_wheel(ui, web_point(ui, at), {f32(e.wheel.delta.x * scale), f32(e.wheel.delta.y * scale)})
	web_handle_events(ui)
}

@(private)
web_key_down :: proc(e: js.Event) {
	ui := (^UI)(e.user_data)
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	// The page's other elements keep their keys (a hosting page's inputs).
	if !skald_key_ours() do return
	k := e.key
	// A composition's keys are the IME's (KeyboardEvent.key "Process"); a
	// dead key waits for the character it makes.
	if k.key == "Process" || k.key == "Dead" do return
	mac := ui.window.mac
	// AltGr (which reports Ctrl+Alt on Windows) and, on a Mac, Option make
	// characters: that is typed text, which the IME textarea types
	// (skald_text), not a shortcut for the app.
	if k.alt && !k.meta && (k.ctrl || mac) && web_makes_text(k.key) do return
	key := web_key(k.code, k.key)
	mods: Mods
	if k.ctrl || k.meta do mods += {.Ctrl} // Cmd works as the primary modifier on a Mac
	if k.shift do mods += {.Shift}
	if k.alt do mods += {.Alt}
	if mac {
		// Where a Mac's editing keys differ: Option moves and deletes by word
		// (Ctrl, here: WORD_MOD), Cmd+Left and Right go to the line's ends.
		switch {
		case k.alt && !k.ctrl && !k.meta && key in bit_set[Key]{.Left, .Right, .Backspace, .Delete}:
			mods = mods - {.Alt} + {.Ctrl}
		case k.meta && !k.ctrl && !k.alt && (key == .Left || key == .Right):
			key = .Home if key == .Left else .End
			mods -= {.Ctrl}
		}
	}
	// Paste comes from the page's paste event (skald.js calls skald_paste),
	// which has the system clipboard's text.
	if key == .V && mods == {.Ctrl} do return
	if key != .None {
		// Browser shortcuts (reload, new tab, ...) stay the browser's, and a
		// character typed into a field stays the IME textarea's, which types
		// it (skald_text): composed and picked text comes the same way.
		shortcut := .Ctrl in mods && key not_in bit_set[Key]{.A, .C, .X, .Z, .Y, .Left, .Right, .Up, .Down, .Home, .End, .Backspace, .Delete, .Enter}
		typed := ui.window.ime_on && (.Ctrl not_in mods || k.alt) && utf8.rune_count_in_string(k.key) == 1
		if !shortcut && !typed do js.event_prevent_default()
		key_down(ui, key, mods)
	}
	web_handle_events(ui)
}

// A key that types a character other than a letter or digit: with Alt held
// that is AltGr's or Option's, not a shortcut's (which names a letter or
// digit, whatever the layout puts on it).
@(private)
web_makes_text :: proc(key: string) -> bool {
	if utf8.rune_count_in_string(key) != 1 do return false
	c := key[0]
	return !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9'))
}

// The app handles the events of each input event before the next one
// arrives (as each `wait` round on the desktop): typing "a", Enter, "b"
// faster than frames come must submit "a", not "ab". The mirror DOM and the
// IME textarea catch up as well, so screen readers follow input however
// rarely frames come, and skald.js can put an element it let change back to
// what Skald took. The mirror goes first: it is what moves the textarea
// (into a dialog that opens, out of a subtree gone inert) and the textarea
// takes focus where it ended up.
@(private)
web_handle_events :: proc(ui: ^UI) {
	if len(ui.events) > 0 do web_dispatch(ui)
	update(ui)
	a11y_backend_sync(ui)
	web_sync_ime(ui)
}

// The key a KeyboardEvent is. A letter is the one the user's layout types
// (`key`), so that shortcuts are Ctrl+Z wherever the layout puts Z (it is
// what SDL's keycodes do on the desktop); every other key goes by its
// position (`code`), as do letters of another script (a Cyrillic layout's
// keys have no Latin letter to name).
@(private)
web_key :: proc(code, key: string) -> Key {
	if len(key) == 1 && !strings.has_prefix(code, "Numpad") {
		switch c := key[0]; c {
		case 'a' ..= 'z': return Key(int(Key.A) + int(c - 'a'))
		case 'A' ..= 'Z': return Key(int(Key.A) + int(c - 'A'))
		}
	}
	if len(code) == 4 && strings.has_prefix(code, "Key") && code[3] >= 'A' && code[3] <= 'Z' do return Key(int(Key.A) + int(code[3] - 'A'))
	if len(code) == 6 && strings.has_prefix(code, "Digit") do return Key(int(Key.Num_0) + int(code[5] - '0'))
	if len(code) >= 2 && code[0] == 'F' {
		n := 0
		for c in code[1:] {
			if c < '0' || c > '9' do return .None
			n = n * 10 + int(c - '0')
		}
		if n >= 1 && n <= 12 do return Key(int(Key.F1) + n - 1)
	}
	switch code {
	case "Enter", "NumpadEnter": return .Enter
	case "Escape":       return .Escape
	case "Backspace":    return .Backspace
	case "Tab":          return .Tab
	case "Space":        return .Space
	case "Delete":       return .Delete
	case "Insert":       return .Insert
	case "Home":         return .Home
	case "End":          return .End
	case "PageUp":       return .Page_Up
	case "PageDown":     return .Page_Down
	case "ArrowLeft":    return .Left
	case "ArrowRight":   return .Right
	case "ArrowUp":      return .Up
	case "ArrowDown":    return .Down
	case "Minus":        return .Minus
	case "Equal":        return .Equals
	case "Comma":        return .Comma
	case "Period":       return .Period
	case "Slash":        return .Slash
	case "Semicolon":    return .Semicolon
	case "Quote":        return .Quote
	case "Backquote":    return .Backquote
	case "BracketLeft":  return .Bracket_Left
	case "BracketRight": return .Bracket_Right
	case "Backslash":    return .Backslash
	}
	return .None
}

// --- The frame loop ---

@(private)
web_start :: proc(ui: ^UI) {
	web_ui = ui
}

// Called by odin.js on every animation frame.
@(export)
step :: proc(dt: f64) -> bool {
	ui := web_ui
	if ui == nil do return false
	defer free_all(context.temp_allocator)
	web_sync_media(ui)
	web_dispatch(ui)
	if ui.quit {
		destroy(ui)
		web_ui = nil
		return false
	}
	window_present(ui)
	a11y_backend_sync(ui)
	web_sync_ime(ui) // after the mirror: see web_handle_events
	return true
}

// The browser's media preferences (prefers-color-scheme and the like),
// read every frame: they change while the page runs.
@(private)
web_sync_media :: proc(ui: ^UI) {
	bits := skald_media_prefs()
	p := Media_Prefs {
		color_scheme         = .Dark if bits & 1 != 0 else .Light,
		reduced_motion       = bits & 2 != 0,
		reduced_transparency = bits & 4 != 0,
		forced_colors        = bits & 32 != 0,
		hover                = bits & 64 == 0,
		pointer              = .Coarse if bits & 128 != 0 else .None if bits & 256 != 0 else .Fine,
	}
	p.contrast = .More if bits & 8 != 0 else .Less if bits & 16 != 0 else .No_Preference
	if p == ui.media_system do return
	ui.media_system = p
	media_sync(ui)
}

// What `wait` does between returns, without blocking: brings the UI up to
// date, runs the commands of a commands file, hands the app its events, and
// then answers the commands that waited for it.
@(private)
web_dispatch :: proc(ui: ^UI) {
	update(ui)
	run_step(ui)
	// What the app's own calls raise while it handles a batch (a list's Fill
	// events come from update) is the next batch: keep going until the app
	// has none left, a few rounds at most.
	for _ in 0 ..< 8 {
		if len(ui.events) == 0 do break
		ui.app_handle(ui, ui.app, take_batch(ui))
		clear(&ui.batch)
		update(ui)
	}
	finish_pending(ui)
}

// --- The JS bridge (web/skald.js) ---

@(private)
bridge_input: [dynamic]byte

// A buffer for the next command (or pasted text) of `n` bytes.
@(export)
skald_input :: proc "c" (n: i32) -> [^]byte {
	context = runtime.default_context()
	resize(&bridge_input, max(int(n), 0))
	return raw_data(bridge_input)
}

// The first `n` bytes of the input buffer: what the page filled in. A length
// the buffer does not have (a page that asks for more than it put there, or
// less than nothing) is no input.
@(private)
bridge_text :: proc(n: i32) -> (string, bool) {
	if n < 0 || int(n) > len(bridge_input) do return "", false
	return string(bridge_input[:n]), true
}

// Runs the command in the input buffer and returns its reply's length; the
// reply is at `skald_reply()`. Input the page delivered since the last frame
// is handled first, so the command sees the UI as the user does (frames can
// be far apart: browsers throttle hidden pages). Commands that wait for the
// app (click, type, ...) are answered after it handled their events, as over
// the socket.
@(export)
skald_run :: proc "c" (n: i32) -> i32 {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := web_ui
	line, ok := bridge_text(n)
	if ui == nil || !ok do return 0
	web_dispatch(ui)
	reply, deferred := execute(ui, line, FROM_BRIDGE)
	if !deferred do deliver(ui, FROM_BRIDGE, reply)
	// The app handles what the command caused (input; the timers `clock
	// step` fired) before the reply returns; a deferred reply goes out then.
	web_dispatch(ui)
	update(ui)
	a11y_backend_sync(ui)
	return i32(strings.builder_len(ui.bridge_reply))
}

@(export)
skald_reply :: proc "c" () -> [^]byte {
	if web_ui == nil do return nil
	return raw_data(web_ui.bridge_reply.buf)
}

// The canvas's CSS box or the device pixel ratio changed (skald.js watches
// both: the window's resize event does not cover them all).
@(export)
skald_resized :: proc "c" () {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := web_ui
	if ui == nil || !ui.window.open do return
	window_sync_size(ui)
}

// The page's paste event: the system clipboard's text, pasted like
// Primary+V.
@(export)
skald_paste :: proc "c" (n: i32) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := web_ui
	text, ok := bridge_text(n)
	if ui == nil || !ok do return
	delete(web_clipboard)
	web_clipboard = strings.clone(text)
	key_down(ui, .V, {PRIMARY_MOD})
	web_handle_events(ui)
}

// Keeps the IME textarea at the focused field's caret (blurred with none).
@(private)
web_sync_ime :: proc(ui: ^UI) {
	w := &ui.window
	area, active := ime_area(ui)
	if active == w.ime_on && (!active || area == w.ime_area) do return
	w.ime_on, w.ime_area = active, area
	skald_ime(active, f64(area[0]), f64(area[1]), f64(area[2]), f64(area[3]), f64(area[4]))
}

// Text the IME textarea received (typed, composed, picked), typed into the
// focused field.
@(export)
skald_text :: proc "c" (n: i32) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := web_ui
	text, ok := bridge_text(n)
	if ui == nil || !ok do return
	text_input(ui, text)
	web_handle_events(ui)
}

// The IME's composition so far ("" when it ends); `cursor` is a byte offset
// into it (-1: its end).
@(export)
skald_preedit :: proc "c" (n, cursor: i32) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := web_ui
	text, ok := bridge_text(n)
	if ui == nil || !ok do return
	set_preedit(ui, text, int(cursor))
}

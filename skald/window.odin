#+build !js
package skald

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:strings"
import "core:time"
import raster "raster"
import SDL "vendor:sdl3"
import "vendor:wgpu"
import "vendor:wgpu/sdl3glue"

// The on-screen window: SDL3 for the window and input, wgpu for drawing.
// Frames are drawn only when something changed; when idle the app sleeps in
// SDL_WaitEvent (control socket activity wakes it through a user event).

// A cursor made from a `cursor: url()` image, and what it was made from: it is
// made again when the image is replaced or the display scale changes.
@(private)
Image_Cursor :: struct {
	cursor:  ^SDL.Cursor,
	image:   ^raster.Image,
	version: u32,
	scale:   f32,
}

Window :: struct {
	handle:          ^SDL.Window,
	gpu:             Gpu,
	scale:           f32,    // physical px per logical px
	pixel_size:      [2]u32,
	presented_frame: u64,
	needs_redraw:    bool,
	shown:           bool,
	wake_event:      u32,
	text_input_on:   bool,
	ime_area:        [5]i32, // last input area and cursor sent to the IME
	cursor:          Cursor, // shown now (Auto = not set yet)
	cursor_ref:      Cursor_Ref, // ...and its images (0: none loaded)
	cursors:         [Cursor]^SDL.Cursor, // system cursors, created on first use
	image_cursors:   map[Cursor_Ref]Image_Cursor, // cursor url() images, created on first use
	pressed:         bool, // the left button is down (SDL reports its motion and release outside the window too)
	left:            bool, // the pointer left the window while it was down: it leaves the UI when released
}

@(private)
window_open :: proc(ui: ^UI) -> string {
	w := &ui.window
	// SDL picks X11 (Xwayland) over Wayland when the compositor lacks
	// wp_fifo_v1, to protect GL/Vulkan FIFO frame pacing; our wgpu surface
	// presents in Mailbox mode, so native Wayland is the better choice. A
	// user's SDL_VIDEO_DRIVER still wins (env beats a normal-priority hint).
	SDL.SetHint(SDL.HINT_VIDEO_DRIVER, "wayland,x11,cocoa,windows")
	// On a compositor without server-side decorations (niri, GNOME) SDL
	// manages every window through libdecor, and shows one by waiting for its
	// first configure inside libdecor's dispatch, without a timeout. With
	// libdecor's GTK plugin that wait sometimes never returned on niri, about
	// one launch in five (the main thread in poll() under
	// libdecor_plugin_gtk_dispatch: no window, no reply on the control
	// socket; why is not known), and starting GTK took over 100 ms. Without
	// GTK, SDL starts libdecor off the main thread, where the GTK plugin
	// refuses to run, and libdecor takes its Cairo plugin or its built-in one
	// (window_linux.odin): no hang in 80 launches. Skald uses nothing else of
	// SDL's GTK side. (SDL_VIDEO_WAYLAND_ALLOW_LIBDECOR only counts in SDL
	// builds that load libdecor at run time; one linked against it, as on
	// NixOS, ignores the hint.)
	SDL.SetHint("SDL_ENABLE_GTK", "0")
	decor := window_decor_begin(ui.config.titlebar != .System)
	started := SDL.Init({.VIDEO})
	window_decor_end(decor)
	if !started do return fmt.tprintf("SDL_Init: %s", SDL.GetError())
	title := strings.clone_to_cstring(ui.config.title if ui.config.title != "" else "Skald", context.temp_allocator)
	flags: SDL.WindowFlags = {.RESIZABLE, .HIGH_PIXEL_DENSITY, .HIDDEN}
	if ui.config.titlebar != .System do flags += {.BORDERLESS}
	w.handle = SDL.CreateWindow(title, i32(ui.size.x), i32(ui.size.y), flags)
	if w.handle == nil do return fmt.tprintf("SDL_CreateWindow: %s", SDL.GetError())
	// Borderless: our bar moves the window, our edges resize it.
	if ui.config.titlebar != .System do SDL.SetWindowHitTest(w.handle, window_hit_test, ui)
	w.wake_event = SDL.RegisterEvents(1)
	// On Wayland a window has nothing on screen before its first frame, and
	// the compositor says which size and scale it gets only once the window
	// asks to be shown (a tiling one rarely gives the size asked for). So the
	// handshake comes first: the app's first layout and frame are then the
	// final ones, and the swapchain is made once, at that size. (Drawing a
	// frame first cost a layout, a frame and a swapchain at the size asked
	// for, none of which was ever shown: SDL detaches the surface's buffer
	// before it gives the surface its role.) Elsewhere showing a window maps
	// it at once, empty, so there the first frame is drawn before it shows
	// (window_present).
	if SDL.GetCurrentVideoDriver() == "wayland" {
		SDL.ShowWindow(w.handle)
		w.shown = true
	}

	surface_for_window :: proc(instance: wgpu.Instance, data: rawptr) -> wgpu.Surface {
		return sdl3glue.GetSurface(instance, (^SDL.Window)(data))
	}
	gpu_mark := time.tick_now()
	if err := gpu_start(&w.gpu, ui.config.gpu, surface_for_window, w.handle, ui.allocator); err != "" {
		return fmt.tprintf("wgpu: %s", err)
	}
	ui.perf.startup.gpu = time.tick_since(gpu_mark)
	window_sync_size(ui)
	window_sync_theme(ui)
	w.needs_redraw = true
	return ""
}

@(private)
window_close :: proc(ui: ^UI) {
	w := &ui.window
	if w.handle == nil do return
	when ODIN_OS == .Linux do a11y_watch_stop(ui) // its thread wakes us through SDL
	gpu_destroy(&w.gpu)
	for c in w.cursors do if c != nil do SDL.DestroyCursor(c)
	for _, c in w.image_cursors do if c.cursor != nil do SDL.DestroyCursor(c.cursor)
	delete(w.image_cursors)
	SDL.DestroyWindow(w.handle)
	SDL.Quit()
	w^ = {}
}

// True while the app shows a window: false for headless apps, command runs
// (`run FILE`) and tests, which have no screen (and a paused clock).
window_is_open :: proc(ui: ^UI) -> bool {
	return ui.window.handle != nil
}

// Reads the window's logical size, pixel size and density after a change.
@(private)
window_sync_size :: proc(ui: ^UI) {
	w := &ui.window
	lw, lh, pw, ph: i32
	SDL.GetWindowSize(w.handle, &lw, &lh)
	SDL.GetWindowSizeInPixels(w.handle, &pw, &ph)
	scale := SDL.GetWindowPixelDensity(w.handle)
	if scale <= 0 do scale = 1
	// Animate at the display's refresh rate (a 120 Hz panel gets 8 ms frames).
	if mode := SDL.GetCurrentDisplayMode(SDL.GetDisplayForWindow(w.handle)); mode != nil && mode.refresh_rate > 0 {
		ui.frame_ms = clamp(i64(1000 / mode.refresh_rate), 4, FRAME_MS)
	}
	// One change can come as several events (resized, pixel size, display
	// scale): only the first has anything to draw again.
	pixels := [2]u32{u32(pw), u32(ph)}
	if pixels != w.pixel_size || scale != w.scale do w.needs_redraw = true
	w.scale = scale
	if pixels != w.pixel_size {
		w.pixel_size = pixels
		gpu_configure(&w.gpu, w.pixel_size)
	}
	set_window_size(ui, {f32(lw), f32(lh)})
	media_sync(ui) // the pixel density may have changed alone
}

// Reads the system's light or dark theme (prefers-color-scheme).
@(private)
window_sync_theme :: proc(ui: ^UI) {
	ui.media_system.color_scheme = .Dark if SDL.GetSystemTheme() == .DARK else .Light
	media_sync(ui)
}

// Resizes the window (the `size` command); the layout follows the window.
@(private)
window_resize :: proc(ui: ^UI, size: [2]f32) {
	SDL.SetWindowSize(ui.window.handle, i32(math.round(size.x)), i32(math.round(size.y)))
	SDL.SyncWindow(ui.window.handle)
	window_sync_size(ui)
}

// Shows the cursor of whatever is under the pointer (CSS `cursor`).
@(private)
window_sync_cursor :: proc(ui: ^UI) {
	w := &ui.window
	if ui.pointer.x < 0 do return // outside the window
	c, ref := cursor_spec_at(ui, ui.pointer)
	img, _, hot, has_img := cursor_image(ui, ref)
	if !has_img do ref = 0
	cached: Image_Cursor
	made: bool
	if has_img do cached, made = w.image_cursors[ref]
	stale := made && (cached.image != img || cached.version != img.version || cached.scale != w.scale)
	if c == w.cursor && ref == w.cursor_ref && !stale do return
	w.cursor, w.cursor_ref = c, ref
	if has_img {
		if !made || stale {
			if w.image_cursors == nil do w.image_cursors = make(map[Cursor_Ref]Image_Cursor, ui.allocator)
			w.image_cursors[ref] = Image_Cursor{image_cursor(img, hot, w.scale), img, img.version, w.scale}
		}
		if cur := w.image_cursors[ref].cursor; cur != nil {
			_ = SDL.SetCursor(cur)
			_ = SDL.ShowCursor()
			// (SDL switches to the default cursor if the one it shows is destroyed.)
			if stale && cached.cursor != nil do SDL.DestroyCursor(cached.cursor)
			return
		}
		if stale && cached.cursor != nil do SDL.DestroyCursor(cached.cursor)
	}
	if c == .None {
		_ = SDL.HideCursor()
		return
	}
	if w.cursors[c] == nil do w.cursors[c] = SDL.CreateSystemCursor(SYSTEM_CURSORS[c])
	_ = SDL.SetCursor(w.cursors[c])
	_ = SDL.ShowCursor()
}

// The system cursor for each keyword (the closest one SDL has).
@(private)
SYSTEM_CURSORS := [Cursor]SDL.SystemCursor {
	.Auto          = .DEFAULT,
	.Default       = .DEFAULT,
	.None          = .DEFAULT,
	.Context_Menu  = .DEFAULT,
	.Help          = .DEFAULT,
	.Pointer       = .POINTER,
	.Progress      = .PROGRESS,
	.Wait          = .WAIT,
	.Cell          = .CROSSHAIR,
	.Crosshair     = .CROSSHAIR,
	.Text          = .TEXT,
	.Vertical_Text = .TEXT,
	.Alias         = .DEFAULT,
	.Copy          = .DEFAULT,
	.Move          = .MOVE,
	.No_Drop       = .NOT_ALLOWED,
	.Not_Allowed   = .NOT_ALLOWED,
	.Grab          = .MOVE,
	.Grabbing      = .MOVE,
	.All_Scroll    = .MOVE,
	.Col_Resize    = .EW_RESIZE,
	.Row_Resize    = .NS_RESIZE,
	.N_Resize      = .N_RESIZE,
	.E_Resize      = .E_RESIZE,
	.S_Resize      = .S_RESIZE,
	.W_Resize      = .W_RESIZE,
	.Ne_Resize     = .NE_RESIZE,
	.Nw_Resize     = .NW_RESIZE,
	.Se_Resize     = .SE_RESIZE,
	.Sw_Resize     = .SW_RESIZE,
	.Ew_Resize     = .EW_RESIZE,
	.Ns_Resize     = .NS_RESIZE,
	.Nesw_Resize   = .NESW_RESIZE,
	.Nwse_Resize   = .NWSE_RESIZE,
	.Zoom_In       = .DEFAULT,
	.Zoom_Out      = .DEFAULT,
}

// A color cursor from `img` (1 image px = 1 logical px), with a copy scaled
// up to the display's whole scale factor for SDL to pick on HiDPI screens.
@(private)
image_cursor :: proc(img: ^raster.Image, hot: [2]i32, scale: f32) -> ^SDL.Cursor {
	surface_of :: proc(img: ^raster.Image, k: int) -> ^SDL.Surface {
		s := SDL.CreateSurface(i32(img.w * k), i32(img.h * k), .RGBA32)
		if s == nil do return nil
		dst := ([^]u8)(s.pixels)
		for y in 0 ..< img.h * k do for x in 0 ..< img.w * k {
			p := raster.unpremultiply(img.pixels[(y / k) * img.w + x / k])
			o := int(s.pitch) * y + x * 4
			copy(dst[o:o + 4], p[:])
		}
		return s
	}
	base := surface_of(img, 1)
	if base == nil do return nil
	defer SDL.DestroySurface(base)
	if k := int(math.round(scale)); k >= 2 {
		if alt := surface_of(img, k); alt != nil {
			_ = SDL.AddSurfaceAlternateImage(base, alt)
			SDL.DestroySurface(alt) // the base keeps a reference
		}
	}
	return SDL.CreateColorCursor(base, hot.x, hot.y)
}

// Draws the current frame if it changed since the last one on screen.
@(private)
window_present :: proc(ui: ^UI) {
	w := &ui.window
	window_sync_text_input(ui)
	window_sync_cursor(ui)
	present_frame(ui)
	if !w.shown {
		SDL.ShowWindow(w.handle)
		w.shown = true
	}
}

// Text input (and the IME) is on while an input has focus; the IME places its
// candidate window at the caret.
@(private)
window_sync_text_input :: proc(ui: ^UI) {
	w := &ui.window
	area, active := ime_area(ui)
	if active != w.text_input_on {
		w.text_input_on = active
		if active {
			_ = SDL.StartTextInput(w.handle)
		} else {
			_ = SDL.StopTextInput(w.handle)
			w.ime_area = {}
		}
	}
	if !active || area == w.ime_area do return
	w.ime_area = area
	rect := SDL.Rect{area[0], area[1], area[2], area[3]}
	_ = SDL.SetTextInputArea(w.handle, &rect, area[4])
}

// The pointer motion or wheel input `window_wait` holds back to merge with
// the input that follows. Public only so tests can drive it without SDL.
Pointer_Batch :: struct {
	pending: enum u8 {
		None,
		Move,
		Wheel,
	},
	pos:     [2]f32, // Move: the pointer's last position; Wheel: where the wheel turned
	delta:   [2]f32, // Wheel: logical px, positive y scrolls down
}

// Takes pointer motion to `pos`. Moves in a row merge into the last one; a
// wheel input held back goes out first, so it scrolls what was under the
// pointer when it turned.
pointer_batch_move :: proc(ui: ^UI, b: ^Pointer_Batch, pos: [2]f32) {
	if b.pending == .Wheel do pointer_batch_flush(ui, b)
	b.pending, b.pos = .Move, pos
}

// Takes a wheel turn of `delta` at `pos`. Turns in a row at the same position
// merge into their sum (they hit the same scroller); one anywhere else, or
// after motion, goes out after what came before it.
pointer_batch_wheel :: proc(ui: ^UI, b: ^Pointer_Batch, pos, delta: [2]f32) {
	if b.pending == .Wheel && b.pos == pos {
		b.delta += delta
		return
	}
	pointer_batch_flush(ui, b)
	b.pending, b.pos, b.delta = .Wheel, pos, delta
}

// Acts on the held-back input, if any.
pointer_batch_flush :: proc(ui: ^UI, b: ^Pointer_Batch) {
	switch b.pending {
	case .None:
	case .Move: pointer_move(ui, b.pos)
	case .Wheel: pointer_wheel(ui, b.pos, b.delta)
	}
	b^ = {}
}

// Sleeps until window input, a control socket wake-up, the next caret blink
// or the next stylesheet reload check, then handles every pending event; with
// `block` false it only handles what is pending now. Returns true when the
// app has events to handle.
//
// Pointer motion and wheel events that arrive together are coalesced, as
// browsers do per frame (`Pointer_Batch`): a run of motion events moves the
// pointer once, to the last position, and a run of wheel events at one
// position scrolls once by their sum. A touchpad or a fast wheel sends many
// per frame, and each one costs an update (hover restyles, scrolling). They
// act in the order they came and before any other event, so a press or key
// sees the pointer where it is.
@(private)
window_wait :: proc(ui: ^UI, block: bool) -> bool {
	e: SDL.Event
	if !block {
		if !SDL.PollEvent(&e) do return len(ui.events) > 0
	} else {
		next := caret_next_blink(ui)
		if r := next_tick_ms(ui); r >= 0 && (next < 0 || r < next) do next = r
		// A frame that did not reach the screen (a failed present) is tried
		// again soon, not when the next event happens to come. A window
		// without pixels (minimized) has no surface to try.
		if ui.window.pixel_size.x > 0 && ui.window.pixel_size.y > 0 {
			if r := present_retry_ms(ui); r >= 0 && (next < 0 || r < next) do next = r
		}
		if next >= 0 {
			if !SDL.WaitEventTimeout(&e, i32(min(next, i64(max(i32))))) do return false // time to blink, animate or check
		} else if !SDL.WaitEvent(&e) {
			return false
		}
	}
	batch: Pointer_Batch
	for {
		#partial switch e.type {
		case .MOUSE_MOTION:
			pointer_batch_move(ui, &batch, {e.motion.x, e.motion.y})
		case .MOUSE_WHEEL:
			// y > 0 is away from the user: scroll up. Natural scrolling is
			// already applied by the system (`direction` only reports it).
			pointer_batch_wheel(ui, &batch, {e.wheel.mouse_x, e.wheel.mouse_y}, {e.wheel.x * WHEEL_STEP, -e.wheel.y * WHEEL_STEP})
		case:
			pointer_batch_flush(ui, &batch)
			window_handle_event(ui, &e)
		}
		if !SDL.PollEvent(&e) do break
	}
	pointer_batch_flush(ui, &batch)
	return len(ui.events) > 0
}

@(private)
window_handle_event :: proc(ui: ^UI, e: ^SDL.Event) {
	w := &ui.window
	if u32(e.type) == w.wake_event {
		when SKALD_TOOLING && SKALD_CONTROL do control_wake(ui)
		return
	}
	#partial switch e.type {
	case .QUIT, .WINDOW_CLOSE_REQUESTED:
		ui.quit = true
	case .MOUSE_BUTTON_DOWN:
		if e.button.button == SDL.BUTTON_LEFT {
			w.pressed = true
			pointer_down(ui, {e.button.x, e.button.y}, int(e.button.clicks))
		}
	case .MOUSE_BUTTON_UP:
		if e.button.button == SDL.BUTTON_LEFT {
			w.pressed = false
			pointer_up(ui, {e.button.x, e.button.y})
			if w.left {
				w.left = false
				pointer_move(ui, {-1, -1})
			}
		}
	case .WINDOW_MOUSE_ENTER:
		w.left = false
	case .WINDOW_MOUSE_LEAVE:
		// A drag (slider, scrollbar, selection, resize) goes on outside the
		// window while the button is held: the pointer leaves when it is let go.
		if w.pressed {
			w.left = true
		} else {
			pointer_move(ui, {-1, -1})
		}
	case .WINDOW_FOCUS_LOST:
		// The release will go to another window: end the press here, over
		// nothing, so it acts on nothing (a resize keeps the size it has).
		if w.pressed {
			w.pressed, w.left = false, false
			pointer_up(ui, ui.pointer if ui.resizing.node != 0 else [2]f32{-1, -1})
		}
	case .KEY_DOWN:
		mods := sdl_mods(e.key.mod)
		key := sdl_key(e.key.key)
		// A shortcut on a layout without Latin letters (Cyrillic, Greek, ...)
		// has that alphabet's letter as its keycode; the key's place on the
		// keyboard still names the shortcut (Ctrl+C is where C is on a US one).
		if key == .None && mods & {.Ctrl, .Super} != {} do key = scancode_key(e.key.scancode)
		if key != .None do key_down(ui, key, mods)
	case .TEXT_INPUT:
		text_input(ui, string(e.text.text))
	case .TEXT_EDITING:
		text := string(e.edit.text)
		set_preedit(ui, text, rune_offset(text, int(e.edit.start)))
	case .WINDOW_RESIZED, .WINDOW_PIXEL_SIZE_CHANGED, .WINDOW_DISPLAY_SCALE_CHANGED, .WINDOW_DISPLAY_CHANGED:
		window_sync_size(ui)
		record_size(ui)
	case .SYSTEM_THEME_CHANGED:
		window_sync_theme(ui)
	case .WINDOW_EXPOSED:
		w.needs_redraw = true
	}
}

// Byte offset of the `n`th rune of `s` (-1 and out of range: the end).
@(private)
rune_offset :: proc(s: string, n: int) -> int {
	if n < 0 do return len(s)
	k := 0
	for _, off in s {
		if k == n do return off
		k += 1
	}
	return len(s)
}

@(private)
sdl_mods :: proc(m: SDL.Keymod) -> Mods {
	mods: Mods
	if m & SDL.KMOD_CTRL != {} do mods += {.Ctrl}
	if m & SDL.KMOD_SHIFT != {} do mods += {.Shift}
	if m & SDL.KMOD_ALT != {} do mods += {.Alt}
	if m & SDL.KMOD_GUI != {} do mods += {.Super}
	return mods
}

@(private)
sdl_key :: proc(k: SDL.Keycode) -> Key {
	switch k {
	case SDL.K_A ..= SDL.K_Z: return Key(int(Key.A) + int(k - SDL.K_A))
	case SDL.K_0 ..= SDL.K_9: return Key(int(Key.Num_0) + int(k - SDL.K_0))
	case SDL.K_F1 ..= SDL.K_F12: return Key(int(Key.F1) + int(k - SDL.K_F1))
	case SDL.K_RETURN, SDL.K_KP_ENTER: return .Enter
	case SDL.K_ESCAPE:       return .Escape
	case SDL.K_BACKSPACE:    return .Backspace
	case SDL.K_TAB:          return .Tab
	case SDL.K_SPACE:        return .Space
	case SDL.K_DELETE:       return .Delete
	case SDL.K_INSERT:       return .Insert
	case SDL.K_HOME:         return .Home
	case SDL.K_END:          return .End
	case SDL.K_PAGEUP:       return .Page_Up
	case SDL.K_PAGEDOWN:     return .Page_Down
	case SDL.K_LEFT:         return .Left
	case SDL.K_RIGHT:        return .Right
	case SDL.K_UP:           return .Up
	case SDL.K_DOWN:         return .Down
	case SDL.K_MINUS:        return .Minus
	case SDL.K_EQUALS:       return .Equals
	case SDL.K_COMMA:        return .Comma
	case SDL.K_PERIOD:       return .Period
	case SDL.K_SLASH:        return .Slash
	case SDL.K_SEMICOLON:    return .Semicolon
	case SDL.K_APOSTROPHE:   return .Quote
	case SDL.K_GRAVE:        return .Backquote
	case SDL.K_LEFTBRACKET:  return .Bracket_Left
	case SDL.K_RIGHTBRACKET: return .Bracket_Right
	case SDL.K_BACKSLASH:    return .Backslash
	}
	return .None
}

// The letter or digit key at a physical place, named for a US keyboard.
@(private)
scancode_key :: proc(sc: SDL.Scancode) -> Key {
	switch n := int(sc); {
	case n >= int(SDL.Scancode.A) && n <= int(SDL.Scancode.Z):
		return Key(int(Key.A) + n - int(SDL.Scancode.A))
	case n >= int(SDL.Scancode._1) && n <= int(SDL.Scancode._9):
		return Key(int(Key.Num_0) + 1 + n - int(SDL.Scancode._1))
	case sc == ._0:
		return .Num_0
	}
	return .None
}

@(private)
window_clipboard_get :: proc() -> string {
	p := SDL.GetClipboardText()
	if p == nil do return ""
	defer SDL.free(p)
	return strings.clone(string(cstring(rawptr(p))), context.temp_allocator)
}

@(private)
window_clipboard_set :: proc(text: string) {
	_ = SDL.SetClipboardText(strings.clone_to_cstring(text, context.temp_allocator))
}

// Wakes `window_wait` from another thread (the control socket watcher). The
// event can fail to queue (SDL's queue is full): the watcher asks again until
// the main thread answers (`control_wake`).
@(private)
window_wake :: proc "contextless" (data: rawptr) {
	ui := (^UI)(data)
	e: SDL.Event
	e.type = SDL.EventType(ui.window.wake_event)
	_ = SDL.PushEvent(&e)
}

@(private)
window_minimize :: proc(ui: ^UI) {
	if window_is_open(ui) do SDL.MinimizeWindow(ui.window.handle)
}

@(private)
window_toggle_maximize :: proc(ui: ^UI) {
	if !window_is_open(ui) do return
	if .MAXIMIZED in SDL.GetWindowFlags(ui.window.handle) {
		SDL.RestoreWindow(ui.window.handle)
	} else {
		SDL.MaximizeWindow(ui.window.handle)
	}
}

// SDL asks, for a point in the window, whether the platform should treat it as
// a window edge (resize) or the bar (move). Runs on the main thread while SDL
// handles events.
@(private)
window_hit_test :: proc "c" (win: ^SDL.Window, area: ^SDL.Point, data: rawptr) -> SDL.HitTestResult {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD() // hit tests allocate; nobody frees this turn's temp memory but us
	ui := (^UI)(data)
	p := [2]f32{f32(area.x), f32(area.y)}
	if SDL.GetWindowFlags(win) & {.MAXIMIZED, .FULLSCREEN} == {} {
		e := f32(RESIZE_EDGE)
		left, right := p.x < e, p.x >= ui.size.x - e
		top, bottom := p.y < e, p.y >= ui.size.y - e
		switch {
		case top && left:     return .RESIZE_TOPLEFT
		case top && right:    return .RESIZE_TOPRIGHT
		case bottom && left:  return .RESIZE_BOTTOMLEFT
		case bottom && right: return .RESIZE_BOTTOMRIGHT
		case top:             return .RESIZE_TOP
		case bottom:          return .RESIZE_BOTTOM
		case left:            return .RESIZE_LEFT
		case right:           return .RESIZE_RIGHT
		}
	}
	// The bar moves the window, except where its buttons are.
	if hit := hit_test(ui, p); hit != 0 && in_titlebar(ui, hit) && ui.nodes[hit].kind != .Button do return .DRAGGABLE
	return .NORMAL
}

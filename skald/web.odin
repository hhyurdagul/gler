#+build js
package skald

import "base:runtime"
import "core:encoding/base64"
import "core:fmt"
import "core:math"
import "core:strings"
import js "core:sys/wasm/js"
import "core:time"
import "core:unicode/utf8"
import raster "raster"
import "vendor:wgpu"

// The browser: the UI draws on a <canvas> (id "skald", or Config.canvas)
// with WebGPU, or with the CPU rasterizer where the browser has no WebGPU
// (`Web_Backend`), takes input from DOM events, and draws on demand: `main`
// returns after `sk.loop`, then skald.js asks for an animation frame
// whenever something changed (input, a command, a resize, a media query)
// and calls `skald_frame`, which updates the UI, hands the app its events,
// draws, and says when the UI needs the next frame (a transition, a timer,
// the caret's blink), if ever: an idle page runs no frames at all.
// web/skald.js loads the module and adds `window.skald.run(command)`, which
// runs a command like the control socket does and returns its reply.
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
	// matchMedia results as bits (see web_sync_media), read when one of the
	// queries changes (skald_media_changed) and when a window opens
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
	// Whether the page runs on a Mac (Option and Command are its modifiers).
	skald_is_mac :: proc() -> bool ---
	// Something changed that the screen must show, or that needs the app's
	// next frame: skald.js asks for an animation frame (once; during a frame,
	// skald_frame's answer says when the next one is due).
	skald_wake :: proc() ---
	// Puts the part (x, y, w, h) of the RGBA pixels (`size` px, opaque) on
	// the canvas with putImageData: the CPU backend's frames.
	skald_blit :: proc(pixels: rawptr, size_x, size_y, x, y, w, h: i32) ---
}

Window :: struct {
	open:            bool,
	canvas:          string, // element id
	backend:         Web_Backend,
	gpu:             Gpu, // with the CPU backend only `history` and `atlas_epoch` (present_frame's)
	cpu_frame:       raster.Canvas, // the CPU backend's frame, kept for partial redraws
	backend_start:   time.Tick, // when the backend was chosen (perf startup gpu_us)
	scale:           f32,    // physical px per logical px (devicePixelRatio)
	pixel_size:      [2]u32,
	presented_frame: u64,
	needs_redraw:    bool,
	cursor:          Cursor,
	cursor_ref:      Cursor_Ref, // its images (0: none loaded)
	cursor_urls:     map[Cursor_Ref]string, // cursor images as PNG data: URLs
	pressed:         bool, // the left button (a pen's tip, a tapping finger) is down: moves and releases follow it off the canvas
	last_press:      f64,  // ms, for counting clicks
	last_press_at:   [2]f32,
	clicks:          int,
	ime_on:          bool,
	ime_area:        [5]i32, // last area sent to skald_ime
	mac:             bool,   // the page runs on a Mac
}

// How a window draws. skald.js asks the browser for a WebGPU adapter while
// the module loads and the app starts, and says what it got
// (`skald_webgpu`); until then (`Pending`) frames are skipped, the UI still
// updating and answering commands. With WebGPU a window draws on the GPU,
// once the module's own adapter and device have come (asynchronously too);
// without it (no `navigator.gpu`, no adapter, a device or pipeline refused,
// or the page's `?gpu=off`) it rasterizes its frames on the CPU
// (`skald/raster`, as screenshots do) and puts them on the canvas through
// its 2D context, only the damaged rects of a partial frame.
Web_Backend :: enum u8 {
	Pending,
	Gpu,
	Cpu,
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

// The open window's UI (nil: none), whose backend `skald_webgpu` starts.
@(private)
web_window: ^UI

// What skald.js found (`skald_webgpu`): Pending until it has said.
@(private)
web_webgpu: Web_Backend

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
	// same `ui`), so none outlives the UI it holds. Pointer input (mouse,
	// pen, touch) comes from skald.js (skald_pointer_down and the rest).
	js.add_window_event_listener(.Key_Down, ui, web_key_down)
	js.add_window_event_listener(.Resize, ui, web_resize)
	js.add_window_event_listener(.Blur, ui, web_blur)
	window_sync_size(ui)
	web_sync_media(ui)

	web_window_gen += 1
	web_window = ui
	if web_webgpu != .Pending do web_backend_start(ui)
	return ""
}

// skald.js knows whether the browser has a WebGPU adapter (`available`): the
// open window starts drawing with it, or on the CPU.
@(export)
skald_webgpu :: proc "c" (available: bool) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	web_webgpu = .Gpu if available else .Cpu
	if ui := web_window; ui != nil && ui.window.backend == .Pending do web_backend_start(ui)
}

// WebGPU answers asynchronously: until the device is ready, frames are
// skipped (the UI still updates and answers commands).
@(private)
web_backend_start :: proc(ui: ^UI) {
	w := &ui.window
	w.backend_start = time.tick_now()
	if web_webgpu == .Cpu {
		web_use_cpu(ui, "no WebGPU")
		return
	}
	w.backend = .Gpu
	g := &w.gpu
	g.allocator = ui.allocator
	g.instance = wgpu.CreateInstance(nil)
	selector := fmt.tprintf("#%s", w.canvas)
	g.surface = wgpu.InstanceCreateSurface(g.instance, &{
		nextInChain = &wgpu.SurfaceSourceCanvasHTMLSelector{chain = {sType = .SurfaceSourceCanvasHTMLSelector}, selector = selector},
	})
	power: wgpu.PowerPreference = .LowPower if ui.config.gpu == .Low_Power else .HighPerformance
	wgpu.InstanceRequestAdapter(g.instance, &{compatibleSurface = g.surface, powerPreference = power}, {callback = web_on_adapter, userdata1 = ui, userdata2 = rawptr(web_window_gen)})
}

// Whether a WebGPU callback is for the window that asked: still open (see
// web_window_gen; else `ui` may be freed: touch nothing of it) and still
// setting WebGPU up, not drawing on the CPU since (wgpu.js may answer a
// failed request twice: an error, then a success).
@(private)
web_gpu_live :: proc(ui: ^UI, gen: rawptr) -> bool {
	return uintptr(gen) == web_window_gen && ui.window.backend == .Gpu && !ui.window.gpu.ready
}

@(private)
web_on_adapter :: proc "c" (status: wgpu.RequestAdapterStatus, adapter: wgpu.Adapter, message: string, userdata1, userdata2: rawptr) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := (^UI)(userdata1)
	if !web_gpu_live(ui, userdata2) || ui.window.gpu.adapter != nil {
		if status == .Success && adapter != nil do wgpu.AdapterRelease(adapter)
		return
	}
	if status != .Success || adapter == nil {
		web_use_cpu(ui, fmt.tprintf("no WebGPU adapter: %s", message))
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
	if !web_gpu_live(ui, userdata2) || ui.window.gpu.device != nil {
		if status == .Success && device != nil do wgpu.DeviceRelease(device)
		return
	}
	if status != .Success || device == nil {
		web_use_cpu(ui, fmt.tprintf("no WebGPU device: %s", message))
		return
	}
	w := &ui.window
	w.gpu.device = device
	if err := gpu_setup(&w.gpu); err != "" {
		web_use_cpu(ui, err)
		return
	}
	gpu_configure(&w.gpu, w.pixel_size)
	ui.perf.startup.gpu = time.tick_since(w.backend_start)
	w.needs_redraw = true
	skald_wake()
}

// The window draws on the CPU from now on (`why` it cannot with WebGPU goes
// to the console). What WebGPU setup there was is released; the canvas has
// no WebGPU context yet (that comes with the device), so it takes a 2D one.
@(private)
web_use_cpu :: proc(ui: ^UI, why: string) {
	w := &ui.window
	fmt.printfln("skald: %s; drawing on the CPU", why)
	if w.gpu.instance != nil do gpu_destroy(&w.gpu)
	w.backend = .Cpu
	draw_history_init(&w.gpu.history, ui.allocator)
	w.gpu.atlas_epoch = ui.fonts.atlas_epoch
	ui.perf.startup.gpu = time.tick_since(w.backend_start)
	w.needs_redraw = true
	skald_wake()
}

// Draws the painted frame (`ui.draw`, with `damage` against the frame on the
// canvas) with the CPU rasterizer into `cpu_frame`, which keeps the frame
// the canvas shows, and puts what changed on the canvas. A partial frame is
// rasterized only in its damaged rects (each a clip every clip of the list
// is cut to) and only they are copied out, unless the list has a filter or
// backdrop-filter, whose blur reads px from outside: then it is rasterized
// whole (as screenshots are) and still only the damage copied. `encode`
// times the rasterizing, `submit` the copies (perf).
@(private)
web_cpu_present :: proc(ui: ^UI, damage: Damage) -> bool {
	w := &ui.window
	size := [2]int{int(w.pixel_size.x), int(w.pixel_size.y)}
	if size.x == 0 || size.y == 0 do return true // nothing to show
	c := &w.cpu_frame
	t := time.tick_now()
	if c.w != size.x || c.h != size.y {
		raster.destroy_canvas(c, ui.allocator)
		c^ = raster.make_canvas(size.x, size.y, {255, 255, 255, 255}, ui.allocator)
	}
	// What changes, in whole px (x0, y0, x1, y1): the damage, or all of it
	// (none: the canvas must show the frame again).
	parts: [MAX_DAMAGE_RECTS + 1][4]int
	n := 0
	if !damage.full {
		damage := damage
		for r in damage.rects[:damage.count] {
			x0, y0 := clamp(int(r.x), 0, size.x), clamp(int(r.y), 0, size.y)
			x1, y1 := clamp(int(r.x + r.w), x0, size.x), clamp(int(r.y + r.h), y0, size.y)
			if x1 > x0 && y1 > y0 {
				parts[n] = {x0, y0, x1, y1}
				n += 1
			}
		}
	}
	if n == 0 {
		parts[0] = {0, 0, size.x, size.y}
		n = 1
	}
	whole := n == 1 && parts[0] == {0, 0, size.x, size.y}
	local := !whole && web_raster_local(ui.draw[:])
	cut: []Draw_Cmd // the list with its clips cut to the part drawn
	if local {
		cut = make([]Draw_Cmd, len(ui.draw), context.temp_allocator)
		copy(cut, ui.draw[:])
	}
	for p, k in parts[:n] {
		if !local && k > 0 do break
		x0, y0, x1, y1 := p[0], p[1], p[2], p[3]
		if !local do x0, y0, x1, y1 = 0, 0, size.x, size.y
		for y in y0 ..< y1 do for &px in c.pixels[y * size.x + x0:y * size.x + x1] do px = {255, 255, 255, 255}
		raster.clear_clip_shape(c)
		raster.set_transform(c, raster.IDENTITY)
		if !local {
			raster.clear_clip(c)
			raster_draw(c, ui.draw[:])
			continue
		}
		part := Rect{f32(x0), f32(y0), f32(x1 - x0), f32(y1 - y0)}
		for cmd, i in ui.draw do if clip, is_clip := cmd.(Draw_Clip); is_clip {
			if clip.on {
				clip.rect = intersect(clip.rect, part)
			} else {
				clip = Draw_Clip{rect = part, on = true}
			}
			cut[i] = clip
		}
		raster.set_clip(c, raster.Rect(part))
		raster_draw(c, cut)
	}
	draw_history_keep(&w.gpu.history, &ui.draw, &ui.paint_arena)
	perf_add(&ui.perf, .Encode, t)
	t = time.tick_now()
	for p in parts[:n] do skald_blit(raw_data(c.pixels), i32(size.x), i32(size.y), i32(p[0]), i32(p[1]), i32(p[2] - p[0]), i32(p[3] - p[1]))
	perf_add(&ui.perf, .Submit, t)
	w.gpu.frame.damage = damage
	perf_drawn(&ui.perf, &w.gpu.frame, w.pixel_size)
	return true
}

// Whether every px of the frame `draw` depends only on what is drawn at that
// px, so that a part of it can be rasterized alone: no filter (a blur, a
// drop shadow) and no backdrop-filter, which read px around them.
@(private)
web_raster_local :: proc(draw: []Draw_Cmd) -> bool {
	for cmd in draw {
		#partial switch d in cmd {
		case Draw_Group: if d.filters != nil do return false
		case Draw_Backdrop: return false
		}
	}
	return true
}

@(private)
window_close :: proc(ui: ^UI) {
	w := &ui.window
	if !w.open do return
	web_window_gen += 1 // a pending adapter or device is for nobody now
	if web_window == ui do web_window = nil
	js.remove_window_event_listener(.Key_Down, ui, web_key_down)
	js.remove_window_event_listener(.Resize, ui, web_resize)
	js.remove_window_event_listener(.Blur, ui, web_blur)
	if web_ui == ui do web_ui = nil // the page's exports find no UI
	if w.ime_on do skald_ime(false, 0, 0, 0, 0, 0)
	if w.gpu.instance != nil do gpu_destroy(&w.gpu)
	if w.backend == .Cpu {
		draw_history_destroy(&w.gpu.history)
		raster.destroy_canvas(&w.cpu_frame, ui.allocator)
	}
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
	skald_wake()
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
	if w.backend == .Cpu || w.gpu.ready do present_frame(ui)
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
// Every handler below runs from the browser's event loop, not from a frame:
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

// The window UI the page's pointer input is for, if any.
@(private)
web_pointer_ui :: proc() -> ^UI {
	ui := web_ui
	if ui == nil || !ui.window.open do return nil
	return ui
}

// Pointer input from skald.js, at client px. It takes the canvas's pointer
// events (mouse, pen, touch) and captures the pointer while pressed, so
// moves and the release keep coming off the canvas. It holds motion and
// wheel turns back until the next frame or the next other input, as the
// desktop's Pointer_Batch does: a run of moves goes out as the last one, a
// run of wheel turns at one place as their sum. A touch is a tap (a press
// and a release where it began) unless it moves: then it scrolls what is
// under the finger (skald_wheel), going on for a while after a flick.
@(export)
skald_pointer_down :: proc "c" (x, y, timestamp: f64) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := web_pointer_ui()
	if ui == nil do return
	w := &ui.window
	p := web_point(ui, {x, y})
	d := p - w.last_press_at
	if timestamp - w.last_press < DOUBLE_CLICK_MS && d.x * d.x + d.y * d.y < 16 {
		w.clicks += 1
	} else {
		w.clicks = 1
	}
	w.last_press, w.last_press_at = timestamp, p
	w.pressed = true
	pointer_down(ui, p, w.clicks)
	web_handle_events(ui)
}

@(export)
skald_pointer_move :: proc "c" (x, y: f64) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := web_pointer_ui()
	if ui == nil do return
	p := web_point(ui, {x, y})
	inside := p.x >= 0 && p.y >= 0 && p.x < ui.size.x && p.y < ui.size.y
	if inside || ui.window.pressed do pointer_move(ui, p)
	skald_wake()
}

@(export)
skald_pointer_up :: proc "c" (x, y: f64) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := web_pointer_ui()
	if ui == nil || !ui.window.pressed do return
	ui.window.pressed = false
	pointer_up(ui, web_point(ui, {x, y}))
	web_handle_events(ui)
}

// The pointer left the canvas (not while pressed: it is captured then).
@(export)
skald_pointer_leave :: proc "c" () {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := web_pointer_ui()
	if ui == nil || ui.window.pressed do return
	pointer_move(ui, {-1, -1})
	skald_wake()
}

// The browser took the pressed pointer away (pointercancel, a lost
// capture).
@(export)
skald_pointer_cancel :: proc "c" () {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	if ui := web_pointer_ui(); ui != nil do web_cancel_press(ui)
}

// The window lost the focus (another window or tab came to the front).
@(private)
web_blur :: proc(e: js.Event) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	web_cancel_press((^UI)(e.user_data))
}

// The press that is down will see no release (it goes to another place, or
// nowhere): it is made here, where the pointer last was, or the press would
// stay for good (moves would go on dragging, the pointer's captured state
// never ending).
@(private)
web_cancel_press :: proc(ui: ^UI) {
	if !ui.window.pressed do return
	ui.window.pressed = false
	pointer_up(ui, ui.pointer)
	web_handle_events(ui)
}

// A wheel turn (or a touch drag's) at client point (x, y) by `delta` in
// WheelEvent.deltaMode `mode` units (0 px, 1 lines, 2 pages). Returns
// whether something scrolled (a flick's momentum stops where nothing does).
@(export)
skald_wheel :: proc "c" (x, y, dx, dy: f64, mode: i32) -> bool {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := web_pointer_ui()
	if ui == nil do return false
	scale: f64 = 1
	switch mode {
	case 1: scale = WHEEL_STEP
	case 2: scale = f64(ui.size.y)
	}
	moved := pointer_wheel(ui, web_point(ui, {x, y}), {f32(dx * scale), f32(dy * scale)})
	web_handle_events(ui)
	return moved
}

@(private)
web_resize :: proc(e: js.Event) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	window_sync_size((^UI)(e.user_data))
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
	skald_wake()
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

// Called by skald.js on the animation frames it asks for (see skald_wake):
// brings the UI up to date, hands the app its events and draws. Returns the
// ms until the UI needs the next frame: 0 for the next animation frame, more
// for a timer, a tooltip or the caret's next blink, -1 for none (until
// something wakes the page), -2 once the app has quit.
@(export)
skald_frame :: proc "c" () -> f64 {
	context = runtime.default_context()
	ui := web_ui
	if ui == nil do return -2
	defer free_all(context.temp_allocator)
	web_dispatch(ui)
	if ui.quit {
		destroy(ui)
		web_ui = nil
		return -2
	}
	window_present(ui)
	a11y_backend_sync(ui)
	web_sync_ime(ui) // after the mirror: see web_handle_events
	return f64(web_next_ms(ui))
}

// Real ms until the UI needs a frame (-1: not until something happens), as
// `wait` sleeps on the desktop: what is left to handle or show now, else the
// next transition or animation step, timer, tooltip or caret blink.
@(private)
web_next_ms :: proc(ui: ^UI) -> i64 {
	w := &ui.window
	if len(ui.events) > 0 || len(ui.pending) > 0 || run_ready(ui) do return 0
	drawing := w.open && (w.backend == .Cpu || w.gpu.ready)
	if drawing && (w.presented_frame != ui.frame || w.needs_redraw) do return 0 // (a present that failed)
	next := caret_next_blink(ui)
	if t := next_tick_ms(ui); t >= 0 && (next < 0 || t < next) do next = t
	return next
}

// The browser's media preferences (prefers-color-scheme and the like): read
// when the window opens and whenever one changes (skald_media_changed).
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

// One of the media queries skald.js watches changed.
@(export)
skald_media_changed :: proc "c" () {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := web_pointer_ui()
	if ui == nil do return
	web_sync_media(ui)
	web_handle_events(ui)
}

// What `wait` does between returns, without blocking: brings the UI up to
// date, runs the commands of a commands file, hands the app its events, and
// then answers the commands that waited for it.
@(private)
web_dispatch :: proc(ui: ^UI) {
	update(ui)
	when SKALD_TOOLING do run_step(ui)
	// What the app's own calls raise while it handles a batch (a list's Fill
	// events come from update) is the next batch: keep going until the app
	// has none left, a few rounds at most.
	for _ in 0 ..< 8 {
		if len(ui.events) == 0 do break
		ui.app_handle(ui, ui.app, take_batch(ui))
		clear(&ui.batch)
		update(ui)
	}
	when SKALD_TOOLING do finish_pending(ui)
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

// The commands bridge (`window.skald.run`) is tooling: -define:SKALD_TOOLING=false
// leaves it out, and skald.js then refuses `run`.
when SKALD_TOOLING {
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
		frame := ui.frame
		reply, deferred := execute(ui, line, FROM_BRIDGE)
		if !deferred do deliver(ui, FROM_BRIDGE, reply)
		// The app handles what the command caused (input; the timers `clock
		// step` fired) before the reply returns; a deferred reply goes out then.
		web_dispatch(ui)
		update(ui)
		a11y_backend_sync(ui)
		// A command that changed the UI or the caret (`clock step` past a
		// blink), or left something to happen (`clock run`), needs frames; one
		// that only looked (tree, perf) does not.
		if caret_tick(ui) do ui.window.needs_redraw = true
		if ui.frame != frame || ui.window.needs_redraw || web_next_ms(ui) >= 0 do skald_wake()
		return i32(strings.builder_len(ui.bridge_reply))
	}

	@(export)
	skald_reply :: proc "c" () -> [^]byte {
		if web_ui == nil do return nil
		return raw_data(web_ui.bridge_reply.buf)
	}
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
	skald_wake()
}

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

// The browser platform (platform.odin has the contract): the UI draws on a
// <canvas> (id "skald", or Config.canvas) with WebGPU, or with the CPU
// rasterizer where the browser has no WebGPU (`Window_Backend`), takes input
// from DOM events, and draws on demand: `main` returns after `sk.loop`, then
// skald.js asks for an animation frame whenever something changed (input, a
// command, a resize, a media query) and calls `skald_frame`, which updates
// the UI, hands the app its events, draws, and says when the UI needs the
// next frame (a transition, a timer, the caret's blink), if ever: an idle
// page runs no frames at all. web/skald.js loads the module and adds
// `window.skald.run(command)`, which runs a command like the control socket
// does and returns its reply.
//
// Typing and the IME (compositions, dead keys, emoji pickers) arrive through
// a transparent textarea skald.js keeps at the focused field's caret. Screen
// readers read a mirror DOM skald.js keeps over the canvas (a11y_web.odin).
// The clipboard is the page's copy, cut and paste events (skald_copy,
// skald_paste). Not here: files (see sys_web.odin).

foreign import skald_js "skald"

// odin.js's window listeners by event name: core:sys/wasm/js names only the
// events of its Event_Kind, and `pagehide` is not one (`web_page_hide`).
foreign import odin_dom "odin_dom"

@(default_calling_convention = "contextless")
foreign odin_dom {
	@(link_name = "add_window_event_listener")
	web_add_window_listener :: proc(name: string, name_code: js.Event_Kind, user_data: rawptr, callback: proc "odin" (e: js.Event), use_capture: bool) -> bool ---
	@(link_name = "remove_window_event_listener")
	web_remove_window_listener :: proc(name: string, user_data: rawptr, callback: proc "odin" (e: js.Event), use_capture: bool) -> bool ---
}

@(default_calling_convention = "contextless")
foreign skald_js {
	// What a drag that begins now (the page's dragstart) carries: text, a PNG,
	// and the picture under the pointer (w x h px RGBA; the
	// pointer at x, y in it, `scale` px to a CSS px).
	skald_drag_data :: proc(text: string, png: []byte, picture: rawptr, w, h, x, y: i32, scale: f64) -> bool ---
	// navigator.clipboard.writeText
	skald_clipboard_write :: proc(text: string) ---
	// matchMedia results as bits (see web_sync_media), read when one of the
	// queries changes (skald_media_changed) and when a window opens
	skald_media_prefs :: proc() -> u32 ---
	// Places the IME element at the caret of the focused field (canvas px:
	// its content box and the caret's x in it) and focuses it, or blurs it
	// (`mode` 0, Text_Input.Off). A password field's is an <input
	// type=password> (mode 2: no IME, no suggestions), a read-only field's a
	// read-only textarea (mode 3).
	skald_ime :: proc(mode: i32, x, y, w, h, caret: f64) ---
	// Applies a batch of accessibility changes to the mirror DOM (format:
	// a11y_web.odin); an empty one takes it down.
	skald_a11y :: proc(batch: []byte) ---
	// Whether the keydown being handled is Skald's: it targets the canvas,
	// the mirror DOM or the IME textarea (or nothing, while Skald is what the
	// user last engaged), not the hosting page's own input.
	skald_key_ours :: proc() -> bool ---
	// Opens the window on the canvas with this id, or the one the page chose
	// for this app (a page with several): the page must have it. Writes the
	// id of the canvas in use into `out` and returns its length (see
	// window_open).
	skald_canvas :: proc(id: string, out: []byte) -> i32 ---
	// Whether the page runs on a Mac (Option and Command are its modifiers).
	skald_is_mac :: proc() -> bool ---
	// Something changed that the screen must show, or that needs the app's
	// next frame: skald.js asks for an animation frame (once; during a frame,
	// skald_frame's answer says when the next one is due).
	skald_wake :: proc() ---
	// Puts the part (x, y, w, h) of the RGBA pixels (`size` px, opaque) on
	// the canvas with putImageData: the CPU backend's frames. A canvas
	// WebGPU drew on has no 2D context: skald.js puts a new canvas in its
	// place first.
	skald_blit :: proc(pixels: rawptr, size_x, size_y, x, y, w, h: i32) ---
	// Shows the browser's file picker for request `id`; its files (none when
	// cancelled) come back as a drop's do, then skald_files_end. `accept`:
	// ".png,.jpg".
	skald_pick_files :: proc(id: u32, many: bool, accept: string) ---
	// A download of `data` named `name`.
	skald_download :: proc(name: string, data: []byte) ---
	// Makes the canvas fill the screen, or ends that.
	skald_fullscreen :: proc(on: bool) ---
	// Puts a PNG on the system's clipboard (navigator.clipboard).
	skald_copy_image :: proc(png: []byte) ---
	// document.title
	skald_set_title :: proc(title: string) ---
	// window.open in a new tab; false when the browser blocked it.
	skald_open_url :: proc(url: string) -> bool ---
}

// `loop` returns at once and the page calls back (`window_host_loop`).
@(private)
WINDOW_LOOP_HOSTED :: true

// After this many lost WebGPU devices the window draws on the CPU instead of
// asking for another.
@(private)
WEB_GPU_LOSSES_MAX :: 3

// What the browser keeps of its window (`Window.os`).
@(private)
Platform_Window :: struct {
	canvas:        string,    // element id
	backend_start: time.Tick, // when the backend was chosen (perf startup gpu_us)
	cursor:        Cursor,
	cursor_ref:    Cursor_Ref, // its images (0: none loaded)
	cursor_urls:   map[Cursor_Ref]Web_Cursor_Url, // cursor images as PNG data: URLs
	pressed:       bool, // the left button (a pen's tip, a tapping finger) is down: moves and releases follow it off the canvas
	last_press:    f64,  // ms, for counting clicks
	last_press_at: [2]f32,
	clicks:        int,
	mac:           bool, // the page runs on a Mac
	drop_files:    [dynamic]User_File, // a drop's files so far (skald_drop_file; owned, on the UI's allocator)
	file_pick:     u32, // the file picker request the page answers (skald_files_end); an older one's answer is for nobody
}

// The UI `loop` runs (one per page).
@(private)
web_ui: ^UI

@(private)
web_clipboard: string

@(private)
web_clip_png: []byte // an image on it instead

// A copy or cut event is being handled (skald_copy): the text goes into the
// event's clipboardData, not through navigator.clipboard (which needs a
// secure context and the page's permission); `web_copied` says the app
// put some on the clipboard.
@(private)
web_clip_event, web_copied: bool

@(private)
DOUBLE_CLICK_MS :: 500

@(private)
apply_tool_args :: proc(cfg: ^Config) -> (Tool_Mode, []string) {
	return .None, nil
}

// Which window the asynchronous WebGPU setup (adapter, then device) and the
// device's lost callback belong to: bumped when a window opens, when it
// starts its GPU (again) and when it closes. The callbacks get it back with
// their results; one that finds it changed is for a window that is gone
// (its UI freed, maybe another UI at the same address) or a device given up
// since, and only releases what it was given.
@(private)
web_window_gen: uintptr

// The open window's UI (nil: none), whose backend `skald_webgpu` starts.
@(private)
web_window: ^UI

// What skald.js found (`skald_webgpu`): Pending until it has said. How a
// window draws: skald.js asks the browser for a WebGPU adapter while the
// module loads and the app starts, and says what it got; until then frames
// are skipped. With WebGPU a window draws on the GPU, once the module's own
// adapter and device have come (asynchronously too); without it (no
// `navigator.gpu`, no adapter, a device or pipeline refused, a device lost
// WEB_GPU_LOSSES_MAX times, or the page's `?gpu=off`) it rasterizes its
// frames on the CPU (`skald/raster`, as screenshots do) and puts them on
// the canvas through its 2D context, only the damaged rects of a partial
// frame.
@(private)
web_webgpu: Window_Backend

@(private)
window_open :: proc(ui: ^UI) -> string {
	w := &ui.window
	name: [128]byte
	w.os.canvas = ui.config.canvas if ui.config.canvas != "" else "skald"
	w.open = true
	w.scale = 1
	w.os.mac = skald_is_mac()
	ui.config.titlebar = .None // the browser frames the page
	w.os.canvas = strings.clone(string(name[:skald_canvas(w.os.canvas, name[:])]), ui.allocator) // the page's choice

	// Every listener is removed again by window_close (same procedures,
	// same `ui`), so none outlives the UI it holds. Pointer input (mouse,
	// pen, touch) comes from skald.js (skald_pointer_down and the rest).
	js.add_window_event_listener(.Key_Down, ui, web_key_down)
	js.add_window_event_listener(.Resize, ui, web_resize)
	js.add_window_event_listener(.Focus, ui, web_focus)
	js.add_window_event_listener(.Blur, ui, web_blur)
	web_add_window_listener("pagehide", .Unload, ui, web_page_hide, false)
	// The page sizes the canvas (CSS): Config.min_size keeps it from
	// getting smaller (fixed_size and maximized are the page's to decide).
	if m := ui.config.min_size; m.x > 0 || m.y > 0 {
		if m.x > 0 do js.set_element_style(w.os.canvas, "min-width", fmt.tprintf("%dpx", m.x))
		if m.y > 0 do js.set_element_style(w.os.canvas, "min-height", fmt.tprintf("%dpx", m.y))
	}
	window_sync_size(ui)
	web_sync_media(ui)

	web_window_gen += 1
	web_window = ui
	if web_webgpu != .Pending {
		w.os.backend_start = time.tick_now()
		_ = window_gpu_start(ui)
	}
	return ""
}

// skald.js knows whether the browser has a WebGPU adapter (`available`): the
// open window starts drawing with it, or on the CPU.
@(export)
skald_webgpu :: proc "c" (available: bool) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	web_webgpu = .Gpu if available else .Cpu
	if ui := web_window; ui != nil && ui.window.backend == .Pending {
		ui.window.os.backend_start = time.tick_now()
		_ = window_gpu_start(ui)
	}
}

// Starts WebGPU on the window: an adapter, then a device, both answered
// asynchronously (web_on_adapter, web_on_device); until the device is ready
// frames are skipped, the UI still updating and answering commands. Also
// how a lost device is replaced (window_gpu_recover); a browser without
// WebGPU, or one that lost WEB_GPU_LOSSES_MAX devices, draws on the CPU
// instead. Never fails here: a refusal comes later and means the CPU.
@(private)
window_gpu_start :: proc(ui: ^UI) -> string {
	w := &ui.window
	if web_webgpu == .Cpu || ui.config.gpu == .Off {
		web_use_cpu(ui, "no WebGPU" if web_webgpu == .Cpu else "the app asked for it")
		return ""
	}
	if w.gpu_losses >= WEB_GPU_LOSSES_MAX {
		web_use_cpu(ui, fmt.tprintf("the WebGPU device was lost %d times", w.gpu_losses))
		return ""
	}
	web_window_gen += 1 // what an earlier start still has coming is for nobody
	w.backend = .Gpu
	g := &w.gpu
	g.allocator = ui.allocator
	g.instance = wgpu.CreateInstance(nil)
	selector := fmt.tprintf("#%s", w.os.canvas)
	g.surface = wgpu.InstanceCreateSurface(g.instance, &{
		nextInChain = &wgpu.SurfaceSourceCanvasHTMLSelector{chain = {sType = .SurfaceSourceCanvasHTMLSelector}, selector = selector},
	})
	power: wgpu.PowerPreference = .LowPower if ui.config.gpu == .Low_Power else .HighPerformance
	wgpu.InstanceRequestAdapter(g.instance, &{compatibleSurface = g.surface, powerPreference = power}, {callback = web_on_adapter, userdata1 = ui, userdata2 = rawptr(web_window_gen)})
	return ""
}

// Whether a WebGPU callback is for the window that asked: still open (see
// web_window_gen; else `ui` may be freed: touch nothing of it) and still
// setting WebGPU up, not drawing on the CPU since (wgpu.js may answer a
// failed request twice: an error, then a success).
@(private)
web_gpu_live :: proc(ui: ^UI, gen: rawptr) -> bool {
	return uintptr(gen) == web_window_gen && ui.window.backend == .Gpu && ui.window.gpu.instance != nil && !ui.window.gpu.ready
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
			// A pipeline the browser refuses, or no memory: frames would not
			// show, so the CPU draws from here on (Gpu.unfit).
			callback = proc "c" (device: ^wgpu.Device, type: wgpu.ErrorType, message: string, userdata1, userdata2: rawptr) {
				context = runtime.default_context()
				fmt.eprintfln("skald: WebGPU %v error: %s", type, message)
				if uintptr(userdata2) != web_window_gen do return
				w := &(^UI)(userdata1).window
				if w.backend != .Gpu || w.gpu.device == nil do return
				w.gpu.unfit = true
				w.needs_redraw = true
				skald_wake()
			},
			userdata1 = ui,
			userdata2 = userdata2,
		},
		deviceLostCallbackInfo = {callback = web_on_device_lost, userdata1 = ui, userdata2 = userdata2},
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
	w.gpu.max_side = 8192 // the limit a device asked for without any has
	if err := gpu_setup(&w.gpu); err != "" {
		web_use_cpu(ui, err)
		return
	}
	gpu_configure(&w.gpu, w.pixel_size)
	if w.gpu_losses == 0 do ui.perf.startup.gpu = time.tick_since(w.os.backend_start)
	w.needs_redraw = true
	skald_wake()
}

// The browser took the window's device away (a GPU process that crashed or
// restarted, a driver update; the promise `GPUDevice.lost`). Skald never
// destroys a device it still draws with, so whatever the reason it is a
// loss: the next frame starts WebGPU again (window_gpu_recover). Callbacks
// for a device the window no longer has (released, replaced) do nothing.
@(private)
web_on_device_lost :: proc "c" (device: ^wgpu.Device, reason: wgpu.DeviceLostReason, message: string, userdata1, userdata2: rawptr) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	if uintptr(userdata2) != web_window_gen do return
	ui := (^UI)(userdata1)
	w := &ui.window
	if w.backend != .Gpu || device == nil || device^ != w.gpu.device do return
	fmt.printfln("skald: the WebGPU device was lost (%v): %s", reason, message)
	w.gpu.lost = true
	skald_wake()
}

// The window draws on the CPU from now on (`why` it cannot with WebGPU goes
// to the console).
@(private)
web_use_cpu :: proc(ui: ^UI, why: string) {
	fmt.printfln("skald: %s; drawing on the CPU", why)
	window_use_cpu(ui)
	if ui.window.gpu_losses == 0 do ui.perf.startup.gpu = time.tick_since(ui.window.os.backend_start)
	skald_wake()
}

// The CPU backend's frame `c`, its `parts` (x, y, w, h) on the canvas.
@(private)
window_blit :: proc(ui: ^UI, c: ^raster.Canvas, parts: [][4]int) -> bool {
	for r in parts do skald_blit(raw_data(c.pixels), i32(c.w), i32(c.h), i32(r[0]), i32(r[1]), i32(r[2]), i32(r[3]))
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
	js.remove_window_event_listener(.Focus, ui, web_focus)
	js.remove_window_event_listener(.Blur, ui, web_blur)
	web_remove_window_listener("pagehide", ui, web_page_hide, false)
	if web_ui == ui do web_ui = nil // the page's exports find no UI
	if w.text_input != .Off do skald_ime(0, 0, 0, 0, 0, 0)
	// The browser's device and the canvas's context go with the window: the
	// references released below only count, the device lives until it is
	// destroyed (a lost one is gone already).
	if w.gpu.device != nil {
		if w.gpu.ready do wgpu.SurfaceUnconfigure(w.gpu.surface)
		wgpu.DeviceDestroy(w.gpu.device)
	}
	window_backend_destroy(ui)
	for _, c in w.os.cursor_urls do delete(c.url, ui.allocator)
	delete(w.os.cursor_urls)
	web_drop_reset(ui)
	delete(w.os.drop_files)
	delete(w.os.canvas, ui.allocator)
	w^ = {}
}

// The canvas's CSS size is the UI's size; its drawing buffer gets the
// device's pixels.
@(private)
window_sync_size :: proc(ui: ^UI) {
	w := &ui.window
	r := js.get_bounding_client_rect(w.os.canvas)
	w.scale = f32(js.device_pixel_ratio())
	if w.scale <= 0 do w.scale = 1
	size := [2]f32{f32(r.width), f32(r.height)}
	if size.x <= 0 || size.y <= 0 do size = ui.size
	pixels := [2]u32{u32(math.round(size.x * w.scale)), u32(math.round(size.y * w.scale))}
	if pixels != w.pixel_size {
		w.pixel_size, w.surface_size = pixels, pixels
		js.set_element_key_f64(w.os.canvas, "width", f64(pixels.x))
		js.set_element_key_f64(w.os.canvas, "height", f64(pixels.y))
		if w.gpu.ready do gpu_configure(&w.gpu, pixels)
	}
	window_sized(ui, size)
	w.needs_redraw = true
	skald_wake()
}

// The `size` command: sets the canvas's CSS size.
@(private)
window_resize :: proc(ui: ^UI, size: [2]f32) {
	w := &ui.window
	js.set_element_style(w.os.canvas, "width", fmt.tprintf("%vpx", math.round(size.x)))
	js.set_element_style(w.os.canvas, "height", fmt.tprintf("%vpx", math.round(size.y)))
	window_sync_size(ui)
}

// A cursor image as the canvas shows it, and what it was made from: the
// image (which `add_image` can replace in place: a new version) and the
// hotspot, which change with the image a cursor list resolves to.
@(private)
Web_Cursor_Url :: struct {
	url:     string,
	image:   ^raster.Image,
	version: u32,
	hot:     [2]i32,
}

// The canvas's CSS cursor: the keyword, after the image as a PNG data: URL
// when it has one (made once per image version, as the desktop's cursors).
@(private)
window_set_cursor :: proc(ui: ^UI, c: Cursor, ref: Cursor_Ref, img: ^raster.Image, hot: [2]i32) {
	w := &ui.window
	cached: Web_Cursor_Url
	made: bool
	if img != nil do cached, made = w.os.cursor_urls[ref]
	stale := made && (cached.image != img || cached.version != img.version || cached.hot != hot)
	if c == w.os.cursor && ref == w.os.cursor_ref && !stale do return
	w.os.cursor, w.os.cursor_ref = c, ref
	value := CURSOR_NAMES[c] if c != .Auto else "default"
	if img != nil {
		if !made || stale {
			delete(cached.url, ui.allocator) // superseded
			url: string
			canvas := raster.Canvas{w = img.w, h = img.h, pixels = img.pixels}
			if png, ok := raster.encode_png(&canvas, context.temp_allocator); ok {
				url = strings.concatenate({"data:image/png;base64,", base64.encode(png, allocator = context.temp_allocator)}, ui.allocator)
			}
			if w.os.cursor_urls == nil do w.os.cursor_urls = make(map[Cursor_Ref]Web_Cursor_Url, ui.allocator)
			w.os.cursor_urls[ref] = Web_Cursor_Url{url, img, img.version, hot}
		}
		if url := w.os.cursor_urls[ref].url; url != "" do value = fmt.tprintf("url(%s) %d %d, %s", url, hot.x, hot.y, value)
	}
	js.set_element_style(w.os.canvas, "cursor", value)
}

// Keeps the IME element at the focused field's caret (blurred with none);
// text_input_sync calls it on a change.
@(private)
window_set_text_input :: proc(ui: ^UI, mode: Text_Input, area: [5]i32) {
	skald_ime(i32(mode), f64(area[0]), f64(area[1]), f64(area[2]), f64(area[3]), f64(area[4]))
}

// The page shows the canvas from the start.
@(private)
window_shown :: proc(ui: ^UI) {}

// `sk.wait` refuses to run in a browser (WINDOW_LOOP_HOSTED), so this is
// never reached.
@(private)
window_wait :: proc(ui: ^UI, timeout_ms: i64) -> bool {
	return false
}

// Nothing waits in a browser: the page calls back, on the frame this asks for.
@(private)
window_wake :: proc "contextless" (data: rawptr) {
	skald_wake()
}

// The browser frames the page: the title bar's buttons (which the web does
// not build) have nothing to do.
@(private)
window_minimize :: proc(ui: ^UI) {}

@(private)
window_set_title :: proc(ui: ^UI, title: string) {
	skald_set_title(title)
}

@(private)
window_set_maximized :: proc(ui: ^UI, on: bool) {}

@(private)
window_set_fullscreen :: proc(ui: ^UI, on: bool) {
	skald_fullscreen(on)
}

// The browser's fullscreen began or ended (fullscreenchange).
@(export)
skald_fullscreen_changed :: proc "c" (on: bool) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := web_ui
	if ui == nil do return
	window_state_changed(ui, on, false)
	skald_wake()
}

// (The page shows and hides its canvas, and has its own icon.)
@(private)
window_set_hidden :: proc(ui: ^UI, hidden: bool) {
	js.set_element_style(ui.window.os.canvas, "visibility", "hidden" if hidden else "")
}

@(private)
window_set_icon :: proc(ui: ^UI, img: ^raster.Image) {}

@(private)
window_normal :: proc(ui: ^UI) -> (size: [2]f32, position: [2]int, positioned: bool) {
	return ui.size, {}, false
}

@(private)
window_clipboard_get :: proc() -> string {
	return web_clipboard
}

@(private)
window_clipboard_set :: proc(text: string) {
	delete(web_clip_png)
	web_clip_png = nil
	delete(web_clipboard)
	web_clipboard = strings.clone(text)
	web_copied = true
	if !web_clip_event do skald_clipboard_write(text)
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
	r := js.get_bounding_client_rect(ui.window.os.canvas)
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
// under the finger, going on for a while after a flick (`skald_touch`, the
// core's touch_down and the rest).
//
// `button` is the DOM's (0 left, 1 middle, 2 right, 3 back, 4 forward; a
// Mac's Ctrl+click comes as the right button), `mods` the modifiers held as
// bits (1 Ctrl, 2 Shift, 4 Alt, 8 Meta: web_mods).
@(export)
skald_pointer_down :: proc "c" (x, y, timestamp: f64, button, mods: i32) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := web_pointer_ui()
	if ui == nil do return
	b, known := web_button(button)
	if !known do return
	w := &ui.window.os
	p := web_point(ui, {x, y})
	if b != .Left {
		pointer_down(ui, p, 1, b, web_mods(mods))
		web_handle_events(ui)
		return
	}
	d := p - w.last_press_at
	if timestamp - w.last_press < DOUBLE_CLICK_MS && d.x * d.x + d.y * d.y < 16 {
		w.clicks += 1
	} else {
		w.clicks = 1
	}
	w.last_press, w.last_press_at = timestamp, p
	w.pressed = true
	pointer_down(ui, p, w.clicks, .Left, web_mods(mods))
	web_handle_events(ui)
}

// A DOM MouseEvent.button.
@(private)
web_button :: proc(b: i32) -> (Mouse_Button, bool) {
	switch b {
	case 0: return .Left, true
	case 1: return .Middle, true
	case 2: return .Right, true
	case 3: return .Back, true
	case 4: return .Forward, true
	}
	return .Left, false
}

// Modifier bits from skald.js (1 Ctrl, 2 Shift, 4 Alt, 8 Meta): Cmd is the
// primary modifier on a Mac, so Meta counts as Ctrl, as for keys
// (web_key_down).
@(private)
web_mods :: proc(bits: i32) -> Mods {
	mods: Mods
	if bits & (1 | 8) != 0 do mods += {.Ctrl}
	if bits & 2 != 0 do mods += {.Shift}
	if bits & 4 != 0 do mods += {.Alt}
	return mods
}

@(export)
skald_pointer_move :: proc "c" (x, y: f64) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := web_pointer_ui()
	if ui == nil do return
	p := web_point(ui, {x, y})
	inside := p.x >= 0 && p.y >= 0 && p.x < ui.size.x && p.y < ui.size.y
	if inside || ui.window.os.pressed do pointer_move(ui, p)
	skald_wake()
}

@(export)
skald_pointer_up :: proc "c" (x, y: f64, button, mods: i32) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := web_pointer_ui()
	if ui == nil do return
	b, known := web_button(button)
	if !known do return
	if b != .Left {
		pointer_up(ui, web_point(ui, {x, y}), b, web_mods(mods))
		web_handle_events(ui)
		return
	}
	if !ui.window.os.pressed do return
	ui.window.os.pressed = false
	pointer_up(ui, web_point(ui, {x, y}), .Left, web_mods(mods))
	web_handle_events(ui)
}

// A drop on the canvas, from skald.js, which reads its files (the DOM gives
// their contents asynchronously) and then hands them over in one go: each
// file (skald_drop_file), then the drop itself (skald_drop_end).
//
// The input buffer holds the file's name (`name_len` bytes) and then its
// contents (`data_len` bytes; none for a file larger than MAX_DROP_BYTES,
// whose `size` says how large it is).
@(export)
skald_drop_file :: proc "c" (name_len, data_len: i32, size: f64) {
	context = runtime.default_context()
	ui := web_pointer_ui()
	all, ok := bridge_text(name_len + data_len)
	if ui == nil || !ok || name_len < 0 || data_len < 0 do return
	w := &ui.window.os
	if w.drop_files == nil do w.drop_files = make([dynamic]User_File, 0, 4, ui.allocator)
	data := transmute([]byte)all[name_len:]
	append(&w.drop_files, User_File{name = clone(all[:name_len], ui.allocator), data = clone_slice(data, ui.allocator), size = int(size)})
}

// The drop at client point (x, y) with the files given so far and the text
// in the input buffer (`text_len` bytes): a Drop event.
@(export)
skald_drop_end :: proc "c" (x, y: f64, text_len: i32) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := web_pointer_ui()
	if ui == nil do return
	text, ok := bridge_text(text_len)
	if !ok do text = ""
	pointer_drop(ui, web_point(ui, {x, y}), ui.window.os.drop_files[:], text)
	web_drop_reset(ui)
	web_handle_events(ui)
}

// The picker of request `id` closed: the files given so far (skald_drop_file)
// are what the user picked, none when they cancelled.
@(export)
skald_files_end :: proc "c" (id: u32) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := web_pointer_ui()
	if ui == nil do return
	if id == ui.window.os.file_pick && ui.file_request.active {
		record_files(ui, ui.window.os.drop_files[:])
		file_dialog_end(ui, ui.window.os.drop_files[:])
	}
	web_drop_reset(ui)
	web_handle_events(ui)
	skald_wake()
}

@(private)
window_file_dialog :: proc(ui: ^UI) -> string {
	r := &ui.file_request
	switch r.kind {
	case .Folder: return "a browser has no folders to pick"
	case .Save:   file_dialog_end(ui, {{name = r.name if r.name != "" else "download"}}) // the browser asks, or not, when it downloads
	case .Open:
		b := strings.builder_make(context.temp_allocator)
		for f in r.filters {
			rest := f.extensions
			for ext in strings.split_iterator(&rest, ";") {
				if strings.builder_len(b) > 0 do strings.write_byte(&b, ',')
				strings.write_byte(&b, '.')
				strings.write_string(&b, ext)
			}
		}
		ui.window.os.file_pick += 1
		skald_pick_files(ui.window.os.file_pick, r.many, strings.to_string(b))
	}
	return ""
}

// Whether the press just made is on something draggable: the canvas is then, for
// the page to begin a drag.
@(export)
skald_draggable :: proc "c" () -> bool {
	return web_ui != nil && web_ui.drag_out.phase == .Pressed
}

// The page begins a drag: whether the app has something to give it.
@(export)
skald_drag_start :: proc "c" () -> bool {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := web_ui
	if ui == nil || ui.drag_out.phase != .Pressed do return false
	drag_out_begin(ui)
	web_handle_events(ui) // the app answers with `start_drag`, here and now
	return ui.drag_out.phase == .Going
}

@(export)
skald_drag_end :: proc "c" (dropped: bool) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	if web_ui == nil do return
	drag_out_ended(web_ui, dropped)
	web_handle_events(web_ui)
}

@(private)
window_drag_start :: proc(ui: ^UI, out: ^Drag_Out) -> string {
	if out.text == "" && out.png == nil do return "a browser gives no files to other programs"
	scale := ui.window.scale
	pic, at := drag_picture(ui, scale)
	for &p in pic.pixels do p = raster.unpremultiply(p)
	if !skald_drag_data(out.text, out.png, raw_data(pic.pixels), i32(pic.w), i32(pic.h), i32(at.x), i32(at.y), f64(scale)) do return "a browser takes what is dragged only while the Drag_Start event is handled"
	return ""
}

// (A browser makes pipelines aside by itself.)
@(private)
Gpu_Maker :: struct {}

@(private)
gpu_make :: proc(g: ^Gpu, shader: Gpu_Shader) {
	if g.pipelines[shader] == nil do g.pipelines[shader] = gpu_pipeline(g, shader)
}

@(private)
gpu_made :: proc(g: ^Gpu, shader: Gpu_Shader) {}

// (The page calls skald_drag_end.)
@(private)
window_drag_poll :: proc(ui: ^UI) {}

// (The page calls skald_files_end: nothing to ask for, or to forget.)
@(private)
window_file_poll :: proc(ui: ^UI) {}

@(private)
window_file_forget :: proc(ui: ^UI) {}

@(private)
window_raise :: proc(ui: ^UI) {}

@(private)
window_download :: proc(name: string, data: []byte) -> string {
	skald_download(name, data)
	return ""
}

@(private)
window_open_url :: proc(ui: ^UI, url: string) -> bool {
	return skald_open_url(url)
}

// Lets go of the files a drop gathered.
@(private)
web_drop_reset :: proc(ui: ^UI) {
	for f in ui.window.os.drop_files {
		delete(f.name, ui.allocator)
		delete(f.data, ui.allocator)
	}
	clear(&ui.window.os.drop_files)
}

// The pointer left the canvas (not while pressed: it is captured then).
@(export)
skald_pointer_leave :: proc "c" () {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := web_pointer_ui()
	if ui == nil || ui.window.os.pressed do return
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

// The page is going away (the tab closes, it navigates elsewhere), maybe
// into the back/forward cache: the app's last chance to save (loop's
// `on_quit`). A page that comes back goes on as it was.
@(private)
web_page_hide :: proc(e: js.Event) {
	ui := (^UI)(e.user_data)
	if web_ui == ui do app_quit(ui)
}

// The window lost the focus (another window or tab came to the front).
@(private)
web_blur :: proc(e: js.Event) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := (^UI)(e.user_data)
	web_cancel_press(ui)
	window_focus_moved(ui, false)
	web_handle_events(ui)
}

@(private)
web_focus :: proc(e: js.Event) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := (^UI)(e.user_data)
	window_focus_moved(ui, true)
	web_handle_events(ui)
}

// The user is about to leave the page (skald.js hears `beforeunload`): the
// app gets its Close_Request at once. Returns whether it refused, for the
// browser to ask the user. An app that did not refuse is not over: if the
// page goes, `web_page_hide` comes; if the user stays after all (another
// script asked), it goes on.
@(export)
skald_close_request :: proc "c" () -> (refused: bool) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := web_ui
	if ui == nil || ui.quit do return false
	close_request(ui)
	web_dispatch(ui)
	refused = !ui.quit
	ui.quit = false
	web_handle_events(ui)
	return
}

// The press that is down will see no release (it goes to another place, or
// nowhere): it ends here without acting (pointer_cancel), or the press would
// stay for good (moves would go on dragging, the pointer's captured state
// never ending).
@(private)
web_cancel_press :: proc(ui: ^UI) {
	if !ui.window.os.pressed do return
	ui.window.os.pressed = false
	pointer_cancel(ui)
	web_handle_events(ui)
}

// A wheel turn at client point (x, y) by `delta` in WheelEvent.deltaMode
// `mode` units (0 px, 1 lines, 2 pages); `precise`: a touchpad's (small
// steps in px), which never eases (pointer_wheel). Returns whether something
// scrolled.
@(export)
skald_wheel :: proc "c" (x, y, dx, dy: f64, mode: i32, precise: bool) -> bool {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := web_pointer_ui()
	if ui == nil do return false
	scale: f64 = 1
	switch mode {
	case 1: scale = WHEEL_STEP
	case 2: scale = f64(ui.size.y)
	}
	moved := pointer_wheel(ui, web_point(ui, {x, y}), {f32(dx * scale), f32(dy * scale)}, precise)
	web_handle_events(ui)
	return moved
}

// A touchpad's pinch, or the wheel with Primary held, at client point (x, y).
// False when nothing there zooms: the page may do it then.
@(export)
skald_zoom :: proc "c" (x, y, factor: f64) -> bool {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := web_pointer_ui()
	if ui == nil do return false
	took := pointer_zoom(ui, web_point(ui, {x, y}), f32(factor))
	if took do web_handle_events(ui)
	return took
}

// The page's one finger (a touch pointer): `kind` 0 went down, 1 moved, 2
// lifted, 3 was taken away, at client point (x, y); 4, 5, 6: a second one went
// down, moved, lifted. The core tells a tap
// from a scroll and flicks on (fling.odin).
@(export)
skald_touch :: proc "c" (kind: i32, x, y: f64) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := web_pointer_ui()
	if ui == nil do return
	p := web_point(ui, {x, y})
	switch kind {
	case 0: touch_down(ui, p)
	case 1: touch_move(ui, p)
	case 2: touch_up(ui, p)
	case 3: touch_cancel(ui)
	case 4: touch_second_down(ui, p)
	case 5: touch_second_move(ui, p)
	case 6: touch_second_up(ui)
	}
	web_handle_events(ui)
	skald_wake() // a flick goes on from here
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
	mac := ui.window.os.mac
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
	// Paste, copy and cut come from the page's events (skald.js calls
	// skald_paste and skald_copy), so the keys are left alone: the browser
	// turns them into those events, as its Edit menu does.
	if (key == .V || key == .C || key == .X) && mods == {.Ctrl} do return
	if key != .None {
		// Browser shortcuts (reload, new tab, ...) stay the browser's, and a
		// character typed into a field stays the IME textarea's, which types
		// it (skald_text): composed and picked text comes the same way.
		// Without Ctrl, the browser's own keys: reload, full screen and its
		// tools (F5, F11, F12), and Alt+Left/Right for back and forward
		// (outside a Mac, where Option+arrows move by word: WORD_MOD).
		browser_key := (mods == {} && key in bit_set[Key]{.F5, .F11, .F12}) || (!mac && k.alt && !k.ctrl && !k.meta && !k.shift && (key == .Left || key == .Right))
		shortcut := browser_key || .Ctrl in mods && key not_in bit_set[Key]{.A, .C, .X, .Z, .Y, .Left, .Right, .Up, .Down, .Home, .End, .Backspace, .Delete, .Enter}
		typed := (ui.window.text_input == .Text || ui.window.text_input == .Password) && (.Ctrl not_in mods || k.alt) && utf8.rune_count_in_string(k.key) == 1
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
	text_input_sync(ui)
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
	case "ContextMenu":  return .Menu
	}
	return .None
}

// --- The frame loop ---

// `loop` hands the UI to the page, which calls back (skald_frame, the input
// exports): `main` returns.
@(private)
window_host_loop :: proc(ui: ^UI) {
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
		web_end(ui)
		return -2
	}
	// The mirror goes before the IME textarea (window_present syncs it):
	// see web_handle_events.
	a11y_backend_sync(ui)
	window_present(ui)
	return f64(web_next_ms(ui))
}

// The app is over (it quit, or the page destroyed it): `on_quit`, then the
// UI and its window go.
@(private)
web_end :: proc(ui: ^UI) {
	app_quit(ui)
	destroy(ui)
	web_ui = nil
}

// The page's `destroy()`: ends the app as a `quit` command does, at once,
// and closes the window (its listeners, WebGPU device and canvas context).
@(export)
skald_shutdown :: proc "c" () {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	if ui := web_ui; ui != nil do web_end(ui)
}

// Real ms until the UI needs a frame (-1: not until something happens), as
// `wait` sleeps on the desktop: what is left to handle or show now, else the
// next transition or animation step, timer, tooltip or caret blink.
@(private)
web_next_ms :: proc(ui: ^UI) -> i64 {
	w := &ui.window
	// A quit (`quit`, the command of that name) is carried out by the next
	// frame (skald_frame): it comes at once, not with whatever wakes the
	// page next.
	if ui.quit || len(ui.events) > 0 || posts_waiting(ui) || len(ui.pending) > 0 || run_ready(ui) do return 0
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
	// What update made (a list's Fill events) is the app's before a command
	// runs, as `wait` does on the desktop: a command reads filled rows.
	web_app_events(ui)
	when SKALD_TOOLING do run_step(ui)
	// A `key` command's keys after one that made events are pressed once
	// the app handled those (finish_pending): a few keys per frame, the
	// rest in the next ones (web_next_ms asks for them while a reply waits).
	for _ in 0 ..< 16 {
		web_app_events(ui)
		when SKALD_TOOLING {
			if finish_pending(ui) do continue
			finish_waiting(ui) // a commands file's
			told_drop(ui)
		}
		break
	}
}

// Hands the app its events. What the app's own calls raise while it handles
// a batch (a list's Fill events come from update) is the next batch: keep
// going until the app has none left, a few rounds at most, or it quit (as
// `wait`, which hands out nothing then).
@(private)
web_app_events :: proc(ui: ^UI) {
	for _ in 0 ..< 8 {
		if ui.quit || len(ui.events) == 0 do break
		if take_batch(ui) do ui.app_handle(ui, ui.app, ui.batch[:])
		close_settle(ui)
		clear_events(ui, &ui.batch)
		update(ui)
	}
}

// --- The JS bridge (web/skald.js) ---

@(private)
bridge_input: [dynamic]byte

// What the buffer keeps for the next input: a dropped file can be 64 MiB.
@(private)
BRIDGE_KEEP :: 256 * 1024

@(private)
bridge_resize :: proc(n: int) {
	if n == len(bridge_input) do return // the page reads what is there (skald_copy)
	if n <= BRIDGE_KEEP && cap(bridge_input) > BRIDGE_KEEP {
		delete(bridge_input)
		bridge_input = nil
	}
	resize(&bridge_input, n)
}

// A buffer for the next command (or pasted text) of `n` bytes.
@(export)
skald_input :: proc "c" (n: i32) -> [^]byte {
	context = runtime.default_context()
	bridge_resize(max(int(n), 0))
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
		// After `quit` no command runs, though the frame that ends the app
		// has not come yet ("no app is running").
		if ui == nil || !ok || ui.quit do return 0
		web_dispatch(ui)
		frame := ui.frame
		reply, deferred := execute(ui, line, FROM_BRIDGE)
		if !deferred do deliver(ui, FROM_BRIDGE, reply)
		// The app handles what the command caused (input; the timers `clock
		// step` fired) before the reply returns; a deferred reply goes out then.
		// (A `key` command of many keys takes more than one round of it.)
		web_dispatch(ui)
		for len(ui.pending) > 0 do web_dispatch(ui)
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

	// For tests of device-lost recovery (`window.skald.gpu`,
	// tools/web_smoke.py): how the window draws, as the devices lost so far
	// times 8, plus 4 when the canvas shows the current frame (a lost
	// device's replacement has drawn), plus 0 (not drawing yet: no backend,
	// or a device still coming), 1 (WebGPU, ready) or 2 (the CPU); with
	// `lose`, a ready device is then destroyed, as a crashed GPU process
	// takes it away (web_on_device_lost).
	@(export)
	skald_gpu_probe :: proc "c" (lose: bool) -> i32 {
		ui := web_ui
		if ui == nil || !ui.window.open do return 0
		w := &ui.window
		state: i32 = 2 if w.backend == .Cpu else 1 if w.backend == .Gpu && w.gpu.ready && !w.gpu.lost else 0
		if w.presented_frame == ui.frame && !w.needs_redraw do state += 4
		if lose && state & 3 == 1 do wgpu.DeviceDestroy(w.gpu.device)
		return i32(w.gpu_losses) * 8 + state
	}

	// Frames that reached the canvas through WebGPU (`window.skald.gpu`):
	// a GPU run proves it drew on the GPU, a CPU one that it did not.
	@(export)
	skald_gpu_frames :: proc "c" () -> i32 {
		ui := web_ui
		if ui == nil do return 0
		return i32(min(ui.window.gpu_frames, u32(max(i32))))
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
	delete(web_clip_png)
	web_clip_png = nil
	key_down(ui, .V, {PRIMARY_MOD})
	web_handle_events(ui)
}

// The page's paste event with an image and no text: its PNG in the input
// buffer (`n` bytes), pasted like Primary+V.
@(export)
skald_paste_image :: proc "c" (n: i32) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := web_ui
	png, ok := bridge_text(n)
	if ui == nil || !ok do return
	delete(web_clipboard)
	web_clipboard = ""
	delete(web_clip_png)
	web_clip_png = clone_slice(transmute([]byte)png)
	key_down(ui, .V, {PRIMARY_MOD})
	web_handle_events(ui)
}

@(private)
window_clipboard_has_image :: proc() -> bool {
	return web_clip_png != nil
}

@(private)
window_clipboard_image :: proc(allocator: runtime.Allocator) -> (png: []byte, err: string) {
	if web_clip_png == nil do return nil, NO_CLIPBOARD_IMAGE
	return clone_slice(web_clip_png, allocator), ""
}

@(private)
window_clipboard_set_image :: proc(png: []byte, img: ^raster.Image) -> string {
	delete(web_clipboard)
	web_clipboard = ""
	delete(web_clip_png)
	web_clip_png = clone_slice(png)
	skald_copy_image(png)
	return ""
}

// The page's copy or cut event (`cut`): runs the app's copy or cut (Primary+C
// or +X) and returns the length of the text it put on the clipboard, which
// is in the input buffer (-1: it copied nothing, the event is the browser's).
@(export)
skald_copy :: proc "c" (cut: bool) -> i32 {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := web_ui
	if ui == nil do return -1
	web_clip_event, web_copied = true, false
	key_down(ui, .X if cut else .C, {PRIMARY_MOD})
	web_clip_event = false
	web_handle_events(ui)
	if !web_copied do return -1
	bridge_resize(len(web_clipboard))
	copy(bridge_input[:], web_clipboard)
	return i32(len(web_clipboard))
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

// The textarea's compositionstart: a composition begins in the focused
// field, which alone its commit may type into (begin_composition).
@(export)
skald_compose_start :: proc "c" () {
	context = runtime.default_context()
	ui := web_ui
	if ui == nil do return
	begin_composition(ui)
}

// The textarea's compositionend with its text: the composition ends and the
// text goes into its field if that kept focus (commit_composition).
@(export)
skald_commit :: proc "c" (n: i32) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui := web_ui
	text, ok := bridge_text(n)
	if ui == nil || !ok do return
	commit_composition(ui, text)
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

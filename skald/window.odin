package skald

import "core:fmt"
import "core:math"
import "core:strings"
import SDL "vendor:sdl3"
import "vendor:wgpu/sdl3glue"

// The on-screen window: SDL3 for the window and input, wgpu for drawing.
// Frames are drawn only when something changed; when idle the app sleeps in
// SDL_WaitEvent (control socket activity wakes it through a user event).

Window :: struct {
	handle:          ^SDL.Window,
	gpu:             Gpu,
	scale:           f32,    // physical px per logical px
	pixel_size:      [2]u32,
	presented_frame: u64,
	needs_redraw:    bool,
	shown:           bool,
	wake_event:      u32,
}

@(private)
window_open :: proc(ui: ^UI) -> string {
	w := &ui.window
	if !SDL.Init({.VIDEO}) do return fmt.tprintf("SDL_Init: %s", SDL.GetError())
	title := strings.clone_to_cstring(ui.config.title if ui.config.title != "" else "Skald", context.temp_allocator)
	w.handle = SDL.CreateWindow(title, i32(ui.size.x), i32(ui.size.y), {.RESIZABLE, .HIGH_PIXEL_DENSITY, .HIDDEN})
	if w.handle == nil do return fmt.tprintf("SDL_CreateWindow: %s", SDL.GetError())
	w.wake_event = SDL.RegisterEvents(1)

	err := "no GPU backend could start"
	for backends in GPU_BACKENDS {
		instance := gpu_instance(backends)
		if instance == nil do continue
		err = gpu_init(&w.gpu, instance, sdl3glue.GetSurface(instance, w.handle), ui.allocator)
		if err == "" do break
		gpu_destroy(&w.gpu)
	}
	if err != "" do return fmt.tprintf("wgpu: %s", err)
	window_sync_size(ui)
	w.needs_redraw = true
	return ""
}

@(private)
window_close :: proc(ui: ^UI) {
	w := &ui.window
	if w.handle == nil do return
	gpu_destroy(&w.gpu)
	SDL.DestroyWindow(w.handle)
	SDL.Quit()
	w^ = {}
}

@(private)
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
	w.scale = SDL.GetWindowPixelDensity(w.handle)
	if w.scale <= 0 do w.scale = 1
	pixels := [2]u32{u32(pw), u32(ph)}
	if pixels != w.pixel_size {
		w.pixel_size = pixels
		gpu_configure(&w.gpu, w.pixel_size)
	}
	set_window_size(ui, {f32(lw), f32(lh)})
	w.needs_redraw = true
}

// Resizes the window (the `size` command); the layout follows the window.
@(private)
window_resize :: proc(ui: ^UI, size: [2]f32) {
	SDL.SetWindowSize(ui.window.handle, i32(math.round(size.x)), i32(math.round(size.y)))
	SDL.SyncWindow(ui.window.handle)
	window_sync_size(ui)
}

// Draws the current frame if it changed since the last one on screen.
@(private)
window_present :: proc(ui: ^UI) {
	w := &ui.window
	if w.presented_frame == ui.frame && !w.needs_redraw do return
	paint_tree(ui, w.scale, &ui.draw)
	if gpu_present(&w.gpu, ui.draw[:]) {
		w.presented_frame = ui.frame
		w.needs_redraw = false
	}
	if !w.shown {
		SDL.ShowWindow(w.handle)
		w.shown = true
	}
}

// Sleeps until window input or a control socket wake-up, then handles every
// pending event. Returns true when the app has events to handle.
@(private)
window_wait :: proc(ui: ^UI) -> bool {
	e: SDL.Event
	if !SDL.WaitEvent(&e) do return false
	window_handle_event(ui, &e)
	for SDL.PollEvent(&e) do window_handle_event(ui, &e)
	return len(ui.events) > 0
}

@(private)
window_handle_event :: proc(ui: ^UI, e: ^SDL.Event) {
	w := &ui.window
	if u32(e.type) == w.wake_event {
		control_wake(ui)
		return
	}
	#partial switch e.type {
	case .QUIT, .WINDOW_CLOSE_REQUESTED:
		ui.quit = true
	case .MOUSE_MOTION:
		pointer_move(ui, {e.motion.x, e.motion.y})
	case .MOUSE_BUTTON_DOWN:
		if e.button.button == SDL.BUTTON_LEFT do pointer_down(ui, {e.button.x, e.button.y})
	case .MOUSE_BUTTON_UP:
		if e.button.button == SDL.BUTTON_LEFT do pointer_up(ui, {e.button.x, e.button.y})
	case .WINDOW_MOUSE_LEAVE:
		pointer_move(ui, {-1, -1})
	case .WINDOW_RESIZED, .WINDOW_PIXEL_SIZE_CHANGED, .WINDOW_DISPLAY_SCALE_CHANGED:
		window_sync_size(ui)
	case .WINDOW_EXPOSED:
		w.needs_redraw = true
	}
}

// Wakes `window_wait` from another thread (the control socket watcher).
@(private)
window_wake :: proc "contextless" (data: rawptr) {
	ui := (^UI)(data)
	e: SDL.Event
	e.type = SDL.EventType(ui.window.wake_event)
	_ = SDL.PushEvent(&e) // fails only when the queue is full, which already wakes the loop
}

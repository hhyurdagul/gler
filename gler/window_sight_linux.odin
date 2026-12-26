#+build linux:default
package gler

import "core:time"
import SDL "vendor:sdl3"

// Whether a Wayland compositor still shows the window. Some say so (SDL's
// OCCLUDED); every one stops asking for frames of what is on another workspace or
// covered: each frame asks to be told when the next is wanted (wl_surface.frame),
// and an answer that stays out tells. (An event queue of its own, as
// window_shm_linux.odin has.)

@(private)
Frame_Watch :: struct {
	tried:    bool,
	lib:      ^SDL.SharedObject,
	wl:       Wl_Api,
	queue:    rawptr,
	display:  rawptr,
	surface:  rawptr, // SDL's, whose callbacks come on our queue
	callback: rawptr, // asked for, not answered yet
	since:    time.Tick,
	listener: [1]rawptr,
}

@(private = "file")
FRAME_LATE :: 500 * time.Millisecond

// A frame is about to go to the screen: the compositor is asked to say when it
// wants the next.
@(private)
frame_watch :: proc(ui: ^UI) {
	f := &ui.window.os.frame
	if !f.tried {
		f.tried = true
		props := SDL.GetWindowProperties(ui.window.os.handle)
		surface := SDL.GetPointerProperty(props, SDL.PROP_WINDOW_WAYLAND_SURFACE_POINTER, nil)
		f.display = SDL.GetPointerProperty(props, SDL.PROP_WINDOW_WAYLAND_DISPLAY_POINTER, nil)
		if surface == nil || f.display == nil do return // (X11)
		f.lib = SDL.LoadObject("libwayland-client.so.0")
		if f.lib == nil || !wl_load(f.lib, &f.wl) do return
		f.queue = f.wl.display_create_queue(f.display)
		if f.queue == nil do return
		f.surface = f.wl.proxy_create_wrapper(surface)
		f.wl.proxy_set_queue(f.surface, f.queue)
		f.listener = {rawptr(on_frame)}
	}
	if f.surface == nil || f.callback != nil do return
	args := [1]Wl_Arg{}
	f.callback = f.wl.proxy_marshal_array_flags(f.surface, 3, f.wl.callback_interface, f.wl.proxy_get_version(f.surface), 0, raw_data(args[:])) // frame
	f.wl.proxy_add_listener(f.callback, raw_data(f.listener[:]), f)
	f.since = time.tick_now()
}

@(private = "file")
on_frame :: proc "c" (data, callback: rawptr, ms: u32) {
	f := (^Frame_Watch)(data)
	f.wl.proxy_destroy(callback)
	f.callback = nil
}

@(private)
frame_watch_late :: proc(ui: ^UI) -> bool {
	f := &ui.window.os.frame
	if f.callback == nil do return false
	f.wl.display_dispatch_queue_pending(f.display, f.queue)
	return f.callback != nil && time.tick_since(f.since) > FRAME_LATE
}

// The window is shown (again): the answer has its time anew.
@(private)
frame_watch_anew :: proc(ui: ^UI) {
	ui.window.os.frame.since = time.tick_now()
}

// Before the window goes.
@(private)
frame_watch_close :: proc(ui: ^UI) {
	f := &ui.window.os.frame
	if f.callback != nil do f.wl.proxy_destroy(f.callback)
	if f.surface != nil do f.wl.proxy_wrapper_destroy(f.surface)
	if f.queue != nil do f.wl.event_queue_destroy(f.queue)
	if f.lib != nil do SDL.UnloadObject(f.lib)
	f^ = {}
}

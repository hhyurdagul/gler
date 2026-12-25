#+build linux:default
package skald

import "base:intrinsics"
import "core:sys/posix"
import "core:thread"
import SDL "vendor:sdl3"

// Dragging out of a window on Linux: Wayland's data devices (drag_wayland_linux.odin) or
// X11's XDND (drag_x11_linux.odin), whichever SDL is on. Either way what is dragged is handed over
// by a thread of the drag's own: the place it is dropped on may be this very window, whose thread then
// waits for the data.

@(private)
Drag_Window :: struct {
	ui:      ^UI,
	thread:  ^thread.Thread, // nil: no drag
	over:    bool, // atomic: the drag ended (`dropped` is set), or is to
	dropped: bool,
	data:    Drag_Data, // the UI's, which keeps it until the thread ended
	wl:      Drag_Wayland,
	x11:     Drag_X11,
}

@(private)
window_drag_start :: proc(ui: ^UI, out: ^Drag_Out) -> string {
	d := &ui.window.os.drag
	if d.thread != nil do return "a drag is going on"
	d.wl.own_drop = false
	d.ui, d.data, d.over, d.dropped = ui, out.data, false, false
	run: proc(d: ^Drag_Window)
	if SDL.GetCurrentVideoDriver() == "wayland" {
		if err := wayland_drag_begin(ui, d); err != "" do return err
		run = wayland_drag_run
	} else {
		if err := x11_drag_begin(ui, d); err != "" do return err
		run = x11_drag_run
	}
	d.thread = thread.create_and_start_with_poly_data2(d, run, proc(d: ^Drag_Window, run: proc(d: ^Drag_Window)) {
		// (A place that stops reading must not end the app.)
		pipe: posix.sigset_t
		posix.sigemptyset(&pipe)
		posix.sigaddset(&pipe, .SIGPIPE)
		posix.pthread_sigmask(.BLOCK, &pipe, nil)
		run(d)
		intrinsics.atomic_store(&d.over, true)
		window_wake(d.ui.main)
	})
	return ""
}

// Takes the end of a drag, once there.
@(private)
window_drag_poll :: proc(ui: ^UI) {
	d := &ui.window.os.drag
	if d.thread == nil || !intrinsics.atomic_load(&d.over) do return
	if d.wl.own_drop do return // (window_drag_woken's)
	drag_join(d)
	drag_out_ended(ui, d.dropped)
}

@(private)
drag_join :: proc(d: ^Drag_Window) {
	thread.destroy(d.thread) // (joins it)
	d.thread = nil
	wayland_drag_end(d)
	x11_drag_end(d)
}

// Each turn of the window's loop once something can be dragged: Wayland starts a
// drag with the number of the press it began with, which SDL keeps to itself.
@(private)
window_drag_watch :: proc(ui: ^UI) {
	if ui.window.os.drag.thread == nil && SDL.GetCurrentVideoDriver() == "wayland" do wayland_drag_watch(ui)
}

// The loop was woken while a drag goes on.
@(private)
window_drag_woken :: proc(ui: ^UI) {
	if SDL.GetCurrentVideoDriver() == "wayland" do wayland_drag_own(ui)
}

// Whether SDL's events of a drop are of a drag that is handled here.
@(private)
window_drag_is_own :: proc(ui: ^UI) -> bool {
	for w in ui.main.windows do if w.drag_out.phase == .Going && w.window.os.drag.wl.source != nil do return true
	return false
}

// Before the window goes.
@(private)
window_drag_close :: proc(ui: ^UI) {
	d := &ui.window.os.drag
	if d.thread != nil {
		intrinsics.atomic_store(&d.over, true)
		wayland_drag_wake(d)
		drag_join(d)
	}
	wayland_drag_close(d)
}

// What is asked for as MIME type `type` (or an X11 name); ok false for a form
// that is not there. `uris`: drag_uris.
@(private)
drag_bytes :: proc(d: ^Drag_Data, type: string) -> (bytes: []byte, ok: bool) {
	switch type {
	case "text/uri-list":
		return transmute([]byte)drag_uris(d.files), len(d.files) > 0
	case "image/png":
		return d.png, d.png != nil
	case "text/plain;charset=utf-8", "text/plain", "UTF8_STRING":
		return transmute([]byte)d.text, d.text != ""
	}
	return nil, false
}

@(private)
drag_types :: proc(d: ^Drag_Data) -> []cstring {
	out := make([dynamic]cstring, context.temp_allocator)
	if len(d.files) > 0 do append(&out, "text/uri-list")
	if d.png != nil do append(&out, "image/png")
	if d.text != "" do append(&out, "text/plain;charset=utf-8", "text/plain", "UTF8_STRING")
	return out[:]
}

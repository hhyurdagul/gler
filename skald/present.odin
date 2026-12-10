package skald

import "core:hash"
import "core:slice"

// Draws the current frame on the window's GPU surface when it changed since
// the one on screen. Shared by the platforms (window.odin, web.odin), whose
// Window structs have these fields.
@(private)
present_frame :: proc(ui: ^UI) {
	w := &ui.window
	if caret_tick(ui) do w.needs_redraw = true
	if w.presented_frame == ui.frame && !w.needs_redraw do return
	paint_tree(ui, w.scale, &ui.draw)
	// A new frame that draws the same (a hover without hover styles, ...)
	// leaves the screen as it is. Gradient stops live outside the list.
	h := hash.fnv64a(slice.to_bytes(ui.draw[:]))
	for cmd in ui.draw do if g, ok := cmd.(Draw_Gradient); ok do h = hash.fnv64a(slice.to_bytes(g.stops), h)
	if h == w.presented_hash && !w.needs_redraw {
		w.presented_frame = ui.frame
	} else if gpu_present(&w.gpu, ui.draw[:]) {
		w.presented_frame = ui.frame
		w.presented_hash = h
		w.needs_redraw = false
	}
}

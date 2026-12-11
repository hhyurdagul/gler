package skald

import "core:hash"
import "core:mem"
import "core:slice"

// Draws the current frame on the window's GPU surface when it changed since
// the one on screen. Shared by the platforms (window.odin, web.odin), whose
// Window structs have these fields.
@(private)
present_frame :: proc(ui: ^UI) {
	w := &ui.window
	if caret_tick(ui) do w.needs_redraw = true
	if ui.fonts.atlas_stale {
		// Masks and bitmaps freed by the glyph cache: a new one may sit at
		// the address of one the atlases still hold, so they start over.
		atlas_reset(&w.gpu.atlas)
		atlas_reset(&w.gpu.images)
		ui.fonts.atlas_stale = false
		w.needs_redraw = true
	}
	if w.presented_frame == ui.frame && !w.needs_redraw do return
	paint_tree(ui, w.scale, &ui.draw)
	// A new frame that draws the same (a hover without hover styles, ...)
	// leaves the screen as it is.
	h := draw_hash(ui.draw[:])
	if h == w.presented_hash && !w.needs_redraw {
		w.presented_frame = ui.frame
	} else if gpu_present(&w.gpu, ui.draw[:]) {
		w.presented_frame = ui.frame
		w.presented_hash = h
		w.needs_redraw = false
	}
}

// How soon (real ms) a window tries again to show a frame that could not be
// presented (the surface was outdated, lost or timed out; it is configured
// again, but nothing else would make the window draw until an event came).
PRESENT_RETRY_MS :: 20

// Real ms until the window should try again to show the current frame,
// PRESENT_RETRY_MS when the screen does not show it yet (a failed present),
// -1 when it does; `sk.wait` sleeps no longer than this.
present_retry_ms :: proc(ui: ^UI) -> i64 {
	w := &ui.window
	if w.presented_frame == ui.frame && !w.needs_redraw do return -1
	return PRESENT_RETRY_MS
}

// What the next frame's pixels depend on, as a hash: the commands, and the
// data they point to (which later frames overwrite in place: gradient stops,
// polygon edges and filters live in the paint arena, which hands out the
// same addresses every paint, and an image's slot keeps its address when
// add_image replaces its pixels, so its version stands for them).
@(private)
draw_hash :: proc(draw: []Draw_Cmd) -> u64 {
	h := hash.fnv64a(slice.to_bytes(draw))
	for cmd in draw {
		switch d in cmd {
		case Draw_Gradient:
			h = hash.fnv64a(slice.to_bytes(d.stops), h)
		case Draw_Polygon:
			h = hash.fnv64a(slice.to_bytes(d.edges), h)
		case Draw_Image:
			version := d.image.version
			h = hash.fnv64a(mem.ptr_to_bytes(&version), h)
		case Draw_Group:
			if d.filters != nil do h = hash.fnv64a(mem.ptr_to_bytes(d.filters), h)
		case Draw_Backdrop:
			if d.filters != nil do h = hash.fnv64a(mem.ptr_to_bytes(d.filters), h)
		case Draw_Rect, Draw_Glyph, Draw_Clip, Draw_Transform, Draw_Shadow, Draw_Group_End, Draw_Mask:
		}
	}
	return h
}

// The hash a window would compare to decide whether the frame at `scale`
// physical px per logical px changed since the one it shows (the frame is
// laid out, as `update` leaves it). Public for hosts that skip identical
// frames, and for tests of what the hash follows.
frame_hash :: proc(ui: ^UI, scale: f32 = 1) -> u64 {
	draw := make([dynamic]Draw_Cmd, context.temp_allocator)
	paint_tree(ui, scale, &draw)
	return draw_hash(draw[:])
}

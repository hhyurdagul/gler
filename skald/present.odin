package skald

import "core:time"

// Draws the current frame on the window's GPU surface when it changed since
// the one on screen, drawing again only where it changed (damage.odin); a
// browser without WebGPU rasterizes it on the CPU instead (web.odin).
// Shared by the platforms (window.odin, web.odin), whose Window structs have
// these fields.
@(private)
present_frame :: proc(ui: ^UI) {
	w := &ui.window
	if caret_tick(ui) do w.needs_redraw = true
	if gpu_sync_atlas(&w.gpu, &ui.fonts) do w.needs_redraw = true
	if w.presented_frame == ui.frame && !w.needs_redraw do return
	t := time.tick_now()
	paint_tree(ui, w.scale, &ui.draw)
	perf_add(&ui.perf, .Paint, t)
	ui.perf.draw_cmds = len(ui.draw)
	size := [2]u32{w.gpu.config.width, w.gpu.config.height}
	when ODIN_OS == .JS do if w.backend == .Cpu do size = w.pixel_size
	t = time.tick_now()
	damage := draw_damage(&w.gpu.history, ui.draw[:], size, w.scale)
	perf_add(&ui.perf, .Damage, t)
	// A new frame that draws the same (a hover without hover styles, ...)
	// leaves the screen as it is; one the screen must show again (exposed)
	// shows the frame texture again.
	if !damage.full && damage.count == 0 && !w.needs_redraw {
		w.presented_frame = ui.frame
		ui.perf.skipped += 1
	} else if window_draw(ui, damage) {
		w.presented_frame = ui.frame
		w.needs_redraw = false
	}
}

// Draws the frame painted into `ui.draw` with `damage`: on the GPU, or in a
// browser without WebGPU with the CPU rasterizer. Returns false when the
// frame is not on the screen (see gpu_present).
@(private)
window_draw :: proc(ui: ^UI, damage: Damage) -> bool {
	w := &ui.window
	when ODIN_OS == .JS {
		if w.backend == .Cpu do return web_cpu_present(ui, damage)
	}
	return gpu_present(&w.gpu, &ui.draw, &ui.paint_arena, damage, &ui.perf)
}

// Starts the GPU's atlases over when the glyph cache freed masks or bitmaps
// since they were filled: a new one may sit at the address of one they hold
// (and that a draw list compares). The frame is then drawn whole. Returns
// whether it did.
@(private)
gpu_sync_atlas :: proc(g: ^Gpu, fonts: ^Fonts) -> bool {
	if g.atlas_epoch == fonts.atlas_epoch do return false
	atlas_reset(&g.atlas)
	atlas_reset(&g.images)
	g.history.valid = false
	g.atlas_epoch = fonts.atlas_epoch
	return true
}

// How soon (real ms) a window tries again to show a frame that could not be
// presented (the surface was outdated, lost or timed out; it is configured
// again, but nothing else would make the window draw until an event came).
PRESENT_RETRY_MS :: 20

// The same for a window that is not visible (minimized, hidden: the surface
// gives no texture): it looks again now and then, so the screen shows the
// current frame once the window is, without a wake-up every few ms meanwhile.
OCCLUDED_RETRY_MS :: 250

// Real ms until the window should try again to show the current frame,
// PRESENT_RETRY_MS (OCCLUDED_RETRY_MS while the window is not visible) when
// the screen does not show it yet (a failed present), -1 when it does;
// `sk.wait` sleeps no longer than this.
present_retry_ms :: proc(ui: ^UI) -> i64 {
	w := &ui.window
	if w.presented_frame == ui.frame && !w.needs_redraw do return -1
	return OCCLUDED_RETRY_MS if w.gpu.occluded else PRESENT_RETRY_MS
}

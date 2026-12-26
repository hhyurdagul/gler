package gler

import "core:fmt"
import "core:time"
import raster "raster"
@(require) import "vendor:wgpu"

// Draws the current frame on the window's GPU surface when it changed since
// the one on screen, drawing again only where it changed (damage.odin); with
// the CPU backend it rasterizes it instead and hands it to the platform
// (`window_blit`). Shared by the platforms (platform.odin). A GPU that was
// lost is started again here first (window_gpu_recover); frames are skipped
// while the backend is not ready or the app is in the background.
@(private)
present_frame :: proc(ui: ^UI) {
	w := &ui.window
	// The schedule moves on with every frame, and with every turn something moves
	// in (its next is due then, whether this one could be shown or not).
	start, shown, drawn := time.tick_now(), w.presented_frame, w.presented_at
	w.gpu.waited = 0
	due := frame_left_ms(ui) == 0
	defer if due && (w.presented_frame != shown || w.presented_at != drawn || anim_next_ms(ui) >= 0) do frame_next(ui, start)
	if w.suspended || w.hidden do return
	if w.backend == .Gpu && (gpu_lost(&w.gpu) || (w.gpu.instance == nil && time.duration_milliseconds(time.tick_since(w.gpu_failed)) >= f64(present_retry_ms(ui)))) {
		window_gpu_recover(ui)
	}
	if w.gpu.unfit do window_use_cpu(ui)
	if w.backend == .Pending || (w.backend == .Gpu && !w.gpu.ready) do return
	if caret_tick(ui) do w.needs_redraw = true
	if gpu_sync_atlas(&w.gpu, &ui.fonts) do w.needs_redraw = true
	if w.presented_frame == ui.frame && !w.needs_redraw do return
	if present_due_ms(ui) != 0 do return // (present_retry_ms says when)
	t := time.tick_now()
	paint_tree(ui, w.scale, &ui.draw)
	perf_add(&ui.perf, .Paint, t)
	ui.perf.draw_cmds = len(ui.draw)
	size := w.pixel_size
	w.gpu.place, w.gpu.frame_size, w.gpu.margin = w.place, size, root_color(ui)
	when MOBILE do window_bars(ui, w.gpu.margin)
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
		w.present_failures = 0
		w.presented_at = time.tick_now()
		if w.backend == .Gpu do w.gpu_frames += 1
	} else if !w.gpu.occluded {
		w.present_failures += 1 // (a hidden window is not failing: OCCLUDED_RETRY_MS)
	}
}

// Draws the frame painted into `ui.draw` with `damage`: on the GPU, or with
// the CPU backend with the CPU rasterizer. Returns false when the frame is
// not on the screen (see gpu_present).
@(private)
window_draw :: proc(ui: ^UI, damage: Damage) -> bool {
	w := &ui.window
	window_frame_begins(ui)
	if w.backend == .Cpu {
		gpu_canvases_read(ui)
		return cpu_present(ui, damage)
	}
	return gpu_present(&w.gpu, &ui.draw, &ui.paint_arena, damage, &ui.perf)
}

// A GPU lost more often than this, each time within a minute of the last,
// will not stay: the window draws on the CPU.
@(private)
GPU_LOSSES_MAX :: 3

// The window's GPU device or surface was lost (`Gpu.lost`), or the GPU is
// not running (a start that failed, a resume): what there was goes and the
// platform starts it again (`window_gpu_start`, which may answer later:
// frames are skipped until the device is ready). The next frame is drawn
// whole, with the atlases filled again from the glyph cache and the images,
// which keep their pixels on the CPU side. A start that fails is tried again
// at the next frame, which `present_retry_ms` spaces out.
@(private)
window_gpu_recover :: proc(ui: ^UI) {
	w := &ui.window
	if gpu_lost(&w.gpu) {
		w.gpu_losses += 1
		w.gpu_recent = w.gpu_recent + 1 if time.tick_since(w.gpu_lost_at) < time.Minute else 1
		w.gpu_lost_at = time.tick_now()
		if w.gpu_recent > GPU_LOSSES_MAX {
			fmt.eprintfln("gler: the GPU was lost %d times in a row; drawing on the CPU", w.gpu_recent)
			window_use_cpu(ui)
			return
		}
		fmt.eprintln("gler: the GPU device or the window's surface was lost; starting the GPU again")
		gpu_destroy(&w.gpu)
	}
	w.needs_redraw = true
	if err := window_gpu_start(ui); err != "" {
		if !w.gpu_error do fmt.eprintfln("gler: cannot start the GPU again: %s (trying again)", err)
		w.gpu_error = true
		w.gpu_failed = time.tick_now()
		w.present_failures += 1
		return
	}
	w.gpu_error = false
}

// The window draws on the CPU from now on: what GPU there was goes, and the
// next frame is drawn whole.
@(private)
window_use_cpu :: proc(ui: ^UI) {
	w := &ui.window
	when ODIN_OS == .JS {
		// The canvas's context and the device go too (window_close).
		if w.gpu.ready do wgpu.SurfaceUnconfigure(w.gpu.surface)
		if w.gpu.device != nil do wgpu.DeviceDestroy(w.gpu.device)
	}
	if w.gpu.instance != nil do gpu_destroy(&w.gpu)
	w.backend = .Cpu
	draw_history_init(&w.gpu.history, ui.allocator)
	w.gpu.atlas_epoch = ui.fonts.atlas_epoch
	w.needs_redraw = true
}

// Frees what the window's backend holds (window_close).
@(private)
window_backend_destroy :: proc(ui: ^UI) {
	w := &ui.window
	if w.gpu.instance != nil do gpu_destroy(&w.gpu)
	if w.backend == .Cpu {
		draw_history_destroy(&w.gpu.history)
		raster.destroy_canvas(&w.cpu_frame, ui.allocator)
	}
}

// Draws the painted frame (`ui.draw`, with `damage` against the frame on
// screen) with the CPU rasterizer into `cpu_frame`, which keeps the frame the
// screen shows, and hands what changed to the platform (`window_blit`). A
// partial frame is rasterized only in its damaged rects, from the commands
// that reach them (raster_draw), and only they are copied out.
// `encode` times the rasterizing, `submit` the copies (perf).
@(private)
cpu_present :: proc(ui: ^UI, damage: Damage) -> bool {
	w := &ui.window
	size := [2]int{int(w.pixel_size.x), int(w.pixel_size.y)}
	if size.x == 0 || size.y == 0 do return true // nothing to show
	c := &w.cpu_frame
	t := time.tick_now()
	if c.w != size.x || c.h != size.y {
		raster.destroy_canvas(c, ui.allocator)
		c^ = raster.make_canvas(size.x, size.y, {255, 255, 255, 255}, ui.allocator)
		if c.w == 0 do return false // no memory for it now
	}
	// What changes, in whole px (x0, y0, x1, y1): the damage, or all of it
	// (none: the screen must show the frame again).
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
	for p in parts[:n] {
		for y in p[1] ..< p[3] do for &px in c.pixels[y * size.x + p[0]:y * size.x + p[2]] do px = {255, 255, 255, 255}
		raster_draw(c, ui.draw[:], w.gpu.history.next[:], p)
	}
	draw_history_keep(&w.gpu.history, &ui.draw, &ui.paint_arena)
	perf_add(&ui.perf, .Encode, t)
	t = time.tick_now()
	if w.exposed { // not only what changed
		parts[0] = {0, 0, size.x, size.y}
		n = 1
		w.exposed = false
	}
	for &p in parts[:n] do p = {p[0], p[1], p[2] - p[0], p[3] - p[1]}
	shown := window_blit(ui, c, parts[:n])
	perf_add(&ui.perf, .Submit, t)
	if !shown do w.needs_redraw = true // whole: the history has this frame already
	w.gpu.frame.damage = damage
	perf_drawn(&ui.perf, &w.gpu.frame, w.pixel_size)
	return shown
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
// Each failure in a row doubles the wait, up to PRESENT_RETRY_MAX_MS, so a
// GPU that will not come back is not asked again every few ms.
PRESENT_RETRY_MS :: 20
@(private)
PRESENT_RETRY_MAX_MS :: 1000

// The same for a window that is not visible (minimized, hidden: the surface
// gives no texture): it looks again now and then, so the screen shows the
// current frame once the window is, without a wake-up every few ms meanwhile.
@(private)
OCCLUDED_RETRY_MS :: 250

// How the platform sees the window (window_sight).
@(private)
Window_Sight :: enum u8 {
	Shown,
	Doubtful, // the system has not asked for another frame for a while: it seems out of sight
	Hidden,   // minimized, or all covered, as the system says; it says when that ends
}

// How often a window that seems out of sight draws.
@(private)
DOUBTFUL_FRAME_MS :: 1000

// How long the window's display shows a frame.
@(private = "file")
frame_length :: proc(ui: ^UI) -> time.Duration {
	return ui.frame_len if ui.frame_len > 0 else FRAME_MS * time.Millisecond
}

// Real ms until the window's next frame is due, 0 for now (and within the ms that
// waits are counted in). Frames keep a schedule, one display interval after the
// other: an interval after the last one was drawn would add the time drawing took,
// and leave some of the display's frames without a new one.
@(private)
frame_left_ms :: proc(ui: ^UI) -> i64 {
	left := time.tick_diff(time.tick_now(), ui.window.frame_due)
	return max(i64(left / time.Millisecond), 0)
}

// The frame drawn in the turn that began at `start` had its place in the schedule:
// the next is an interval later. It begins anew after a pause. A frame that had to
// wait for the GPU, which still drew the one before, is followed by a whole
// interval for the GPU: without one the next only waits again, and a phone (an
// S24+, measured) then takes three times as long for everything.
@(private = "file")
frame_next :: proc(ui: ^UI, start: time.Tick) {
	w := &ui.window
	now := time.tick_now()
	next := time.tick_add(w.frame_due, frame_length(ui))
	if time.tick_diff(start, next) <= 0 do next = time.tick_add(start, frame_length(ui))
	if w.gpu.waited >= time.Millisecond do next = time.tick_add(now, frame_length(ui))
	w.frame_due = next
}

// Real ms until the window may draw a new frame, 0 for now, -1 while nobody can
// see it. No more often than the display shows one, however often a mouse or a
// touchpad changes something; what comes meanwhile goes into the next. (A
// browser paces its frames itself.)
@(private)
present_due_ms :: proc(ui: ^UI) -> i64 {
	when WINDOW_LOOP_HOSTED {
		return 0
	} else {
		w := &ui.window
		if !w.open || w.presented_at == {} do return 0
		switch window_sight(ui) {
		case .Shown:
		case .Doubtful: return max(DOUBTFUL_FRAME_MS - i64(time.duration_milliseconds(time.tick_since(w.presented_at))), 0)
		case .Hidden:   return -1
		}
		return frame_left_ms(ui)
	}
}

// Real ms until the window should try again to show the current frame,
// PRESENT_RETRY_MS and more after failures in a row (OCCLUDED_RETRY_MS while
// the window is not visible) when the screen does not show it yet (a failed
// present), -1 when it does or while the app is in the background; `gler.wait`
// sleeps no longer than this.
// Internal: may change in any release.
present_retry_ms :: proc(ui: ^UI) -> i64 {
	w := &ui.window
	if w.suspended || w.hidden || (w.presented_frame == ui.frame && !w.needs_redraw) do return -1
	if due := present_due_ms(ui); due != 0 do return due
	if w.gpu.occluded do return OCCLUDED_RETRY_MS
	return min(i64(PRESENT_RETRY_MS) << min(max(w.present_failures, 1) - 1, 6), PRESENT_RETRY_MAX_MS)
}

// Real ms the desktop's `window_wait` may sleep while nothing happens: until
// the caret's next blink, the next timed check (next_tick_ms) or the retry of
// a frame that did not reach the screen; -1 for as long as it takes. A window
// without pixels (minimized) has no surface to try. Events already waiting
// for the app (presenting the frame can make some: its cursor lookup brings
// the UI up to date, which fires a timer that came due) wait for nothing:
// 0, a look at the window's queue and back to the app.
@(private)
window_wait_ms :: proc(ui: ^UI) -> i64 {
	if any_events(ui) do return 0
	next := next_tick_ms(ui)
	for w in ui.windows {
		if r := caret_next_blink(w); r >= 0 && (next < 0 || r < next) do next = r
		if w.window.pixel_size.x > 0 && w.window.pixel_size.y > 0 {
			if r := present_retry_ms(w); r >= 0 && (next < 0 || r < next) do next = r
		}
	}
	return next
}

// The color around the UI where it does not fill its window (Window.place): the
// root's, as a page's reaches past its box.
@(private)
root_color :: proc(ui: ^UI) -> [4]u8 {
	c := ui.nodes[ui.root].style.background
	return c if c.a == 255 else {255, 255, 255, 255}
}

package skald

import "core:fmt"
import "core:strings"
import "core:time"

// The frame profiler, always on and read with the `perf` command
// (docs/DRIVING.md): how long each stage of `update` and of a window frame
// took, and what the frames did, since the last `perf reset`. A timed stage
// costs two tick reads; nothing allocates until `perf` is asked.

// What `update` and a window frame spend their time on.
Perf_Stage :: enum u8 {
	Update, // an `update` that changed the frame, whole
	Style,  // style_tree / restyle_nodes, with generated content
	Layout, // relayout, with the rows virtual lists realize (also after a rescroll)
	Scroll, // rescroll alone
	Paint,  // paint_tree
	Damage, // draw_damage
	Encode, // build_instances up to the finished command buffer (gpu_encode)
	Wait,   // waiting for the window's previous frame in flight
	Submit, // queue submit and present
}

@(private)
PERF_STAGE_NAMES := [Perf_Stage]string {
	.Update = "update",
	.Style  = "style",
	.Layout = "layout",
	.Scroll = "scroll",
	.Paint  = "paint",
	.Damage = "damage",
	.Encode = "encode",
	.Wait   = "wait",
	.Submit = "submit",
}

// One stage's runs since the last reset.
Perf_Time :: struct {
	calls:            u64,
	total, max, last: time.Duration,
}

Perf :: struct {
	stages:    [Perf_Stage]Perf_Time,
	since:     time.Tick, // the last reset
	cascades:  u64,       // `UI.cascades` at the last reset
	frames:    u64,       // updates that changed the frame
	presented: u64,       // frames drawn (on the window, or windowless)
	skipped:   u64,       // frames painted that drew the same as the one before: nothing to draw
	partial:   u64,       // frames drawn only where they changed
	drawn_px:  u64,       // px the drawn frames drew again
	instances: int,       // GPU instances of the last frame drawn
	draw_cmds: int,       // commands of the last frame painted (on the window, or windowless)
	// Windowless frames (`perf frames on [SCALE]`): a GPU without a device,
	// whose history, atlases and frame the window path's procs fill.
	scale:     f32,
	offscreen: ^Gpu,
	painted:   u64, // `UI.frame` the last windowless frame painted
	startup:   Perf_Startup, // never reset
}

// How long the app took to start, from `create`: the parts of `create` and
// the first frame drawn (on the window, or windowless).
Perf_Startup :: struct {
	start:       time.Tick,
	fonts:       time.Duration, // fonts_init: the bundled faces and shapers
	stylesheet:  time.Duration, // the user-agent stylesheet
	window:      time.Duration, // window_open, GPU included (0 without a window)
	gpu:         time.Duration, // the GPU's adapter, device, surface and pipelines
	first_frame: time.Duration, // from `create` to the first frame drawn; 0 before
}

// Adds a run of `stage` that started at `start`.
@(private)
perf_add :: proc(p: ^Perf, stage: Perf_Stage, start: time.Tick) {
	d := time.tick_since(start)
	t := &p.stages[stage]
	t.calls += 1
	t.total += d
	t.last = d
	t.max = max(t.max, d)
}

// An update that changed the frame, started at `start`.
@(private)
perf_updated :: proc(ui: ^UI, start: time.Tick) {
	perf_add(&ui.perf, .Update, start)
	ui.perf.frames += 1
}

// Draws the frame windowless when that is on and it changed since the last
// one painted: before each command and before an app without a window waits,
// where a window shows its frame (a window draws once per turn of `wait`,
// not after each of the updates a command or the app's handler makes on the
// way: a click's move, press and release).
@(private)
perf_present :: proc(ui: ^UI) {
	if ui.perf.offscreen != nil && ui.perf.painted != ui.frame do perf_frame(ui)
}

// A frame `f` of `size` px was drawn.
@(private)
perf_drawn :: proc(p: ^Perf, f: ^Gpu_Frame, size: [2]u32) {
	if p.startup.first_frame == 0 do p.startup.first_frame = time.tick_since(p.startup.start)
	p.presented += 1
	p.instances = len(f.instances)
	if f.damage.full {
		p.drawn_px += u64(size.x) * u64(size.y)
		return
	}
	p.partial += 1
	for r in f.damage.rects[:f.damage.count] do p.drawn_px += u64(max(r.w, 0)) * u64(max(r.h, 0)) // (an int product wraps on 32 bits)
}

@(private)
perf_reset :: proc(ui: ^UI) {
	p := &ui.perf
	p.stages = {}
	p.frames, p.presented, p.skipped, p.partial, p.drawn_px = 0, 0, 0, 0, 0
	p.cascades = ui.cascades
	p.since = time.tick_now()
}

// The CPU side of a window frame at `ui.perf.scale` without a window, as
// present_frame and gpu_encode do it: paint, damage against the last frame
// drawn, the GPU instances, and the frame kept as the history.
@(private)
perf_frame :: proc(ui: ^UI) {
	p := &ui.perf
	g := p.offscreen
	p.painted = ui.frame
	_ = gpu_sync_atlas(g, &ui.fonts)
	size := [2]u32{max(u32(ui.size.x * p.scale), 1), max(u32(ui.size.y * p.scale), 1)}
	t := time.tick_now()
	paint_tree(ui, p.scale, &ui.draw)
	perf_add(p, .Paint, t)
	p.draw_cmds = len(ui.draw)
	t = time.tick_now()
	damage := draw_damage(&g.history, ui.draw[:], size, p.scale)
	perf_add(p, .Damage, t)
	if !damage.full && damage.count == 0 {
		p.skipped += 1
		return
	}
	t = time.tick_now()
	build_instances(ui.draw[:], g.history.next[:], damage, &g.atlas, &g.images, &g.frame, size)
	validate_ops(g.frame.ops[:], len(g.frame.instances))
	draw_history_keep(&g.history, &ui.draw, &ui.paint_arena)
	perf_add(p, .Encode, t)
	perf_drawn(p, &g.frame, size)
}

// Turns windowless frames on at `scale` and draws the current frame, as a
// window that opens does.
@(private)
perf_frames_on :: proc(ui: ^UI, scale: f32) {
	p := &ui.perf
	if p.offscreen != nil && p.scale == scale do return
	p.scale = scale
	if p.offscreen == nil {
		g := new(Gpu, ui.allocator)
		g.allocator = ui.allocator
		g.atlas.slots = make(map[u64][2]i32, ui.allocator)
		g.images.slots = make(map[u64][2]i32, ui.allocator)
		g.frame.instances = make([dynamic]Gpu_Instance, ui.allocator)
		g.frame.data = make([dynamic][4]u32, ui.allocator)
		g.frame.ops = make([dynamic]Gpu_Op, ui.allocator)
		g.frame.regions = make([dynamic][4]u32, ui.allocator)
		g.frame.uploads = make([dynamic]Atlas_Upload, ui.allocator)
		g.frame.image_uploads = make([dynamic]Image_Upload, ui.allocator)
		g.frame.big = make([dynamic]Gpu_Big_Image, ui.allocator)
		draw_history_init(&g.history, ui.allocator)
		g.atlas_epoch = ui.fonts.atlas_epoch
		p.offscreen = g
	}
	perf_frame(ui)
}

// Turns windowless frames off and frees what they kept.
@(private)
perf_frames_off :: proc(ui: ^UI) {
	p := &ui.perf
	g := p.offscreen
	if g == nil do return
	delete(g.atlas.slots)
	delete(g.images.slots)
	delete(g.frame.instances)
	delete(g.frame.data)
	delete(g.frame.ops)
	delete(g.frame.regions)
	delete(g.frame.uploads)
	delete(g.frame.image_uploads)
	delete(g.frame.big)
	draw_history_destroy(&g.history)
	free(g, ui.allocator)
	p.offscreen, p.scale = nil, 0
}

// The `perf` reply's fields.
@(private)
write_perf :: proc(b: ^strings.Builder, ui: ^UI) {
	p := &ui.perf
	from, scale := "none", f32(0)
	if window_is_open(ui) {
		from, scale = "window", ui.window.scale
	} else if p.offscreen != nil {
		from, scale = "windowless", p.scale
	}
	us :: proc(d: time.Duration) -> f64 {
		return f64(d) / 1e3
	}
	fmt.sbprintf(b, `,"frame":%d,"perf":{{"since_ms":%.1f,"frames_from":"%s","scale":%v,"stages":{{`, ui.frame, time.duration_milliseconds(time.tick_since(p.since)), from, scale)
	for t, s in p.stages {
		if s != .Update do strings.write_byte(b, ',')
		avg := us(t.total) / f64(t.calls) if t.calls > 0 else 0
		fmt.sbprintf(b, `"%s":{{"calls":%d,"avg_us":%.2f,"max_us":%.2f,"last_us":%.2f}}`, PERF_STAGE_NAMES[s], t.calls, avg, us(t.max), us(t.last))
	}
	fmt.sbprintf(b, `}},"counters":{{"frames":%d,"presented":%d,"skipped":%d,"partial":%d,"drawn_px":%d,"cascades":%d}}`, p.frames, p.presented, p.skipped, p.partial, p.drawn_px, ui.cascades - p.cascades)
	// Since the process started, not since `perf reset`: memory is not given
	// back. The GPU's is what the process holds now.
	fmt.sbprintf(b, `,"memory":{{"peak_kib":%d,"gpu_kib":%d}}`, sys_peak_memory_kib(), gpu_memory_kib())
	st := &p.startup
	fmt.sbprintf(b, `,"startup":{{"fonts_us":%.1f,"stylesheet_us":%.1f,"window_us":%.1f,"gpu_us":%.1f,"first_frame_us":%.1f}}`, us(st.fonts), us(st.stylesheet), us(st.window), us(st.gpu), us(st.first_frame))
	f := &ui.fonts
	fmt.sbprintf(b, `,"gauges":{{"nodes":%d,"draw_cmds":%d,"gpu_instances":%d,"lines":%d,"shapes":%d,"text_breaks":%d,"text_break_bytes":%d,"glyphs":%d,"glyph_bytes":%d,"color_glyphs":%d,"color_glyph_bytes":%d,"images":%d}}}}`, len(ui.nodes) - 1 - len(ui.free_list), p.draw_cmds, p.instances, len(ui.lines), len(f.shaped), len(f.breaks), f.break_bytes, len(f.glyphs), f.glyph_bytes, len(f.color_glyphs), f.color_bytes, len(ui.images))
}

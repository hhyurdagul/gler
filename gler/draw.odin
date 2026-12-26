package gler

import "base:runtime"
import "core:math"
import "core:slice"
import raster "raster"

// Draw commands are in physical pixels: logical layout times the target's
// scale (1 for screenshots, the window's pixel density on screen).

@(private)
Draw_Rect :: struct {
	rect:          Rect,
	radii:         raster.Radii,
	border:        [4]f32,
	fill:          Color,
	border_colors: [4]Color, // top, right, bottom, left
	border_styles: [4]raster.Line_Style,
	opacity:       f32,
}

// The same color on all four sides.
@(private)
all_sides :: proc(c: Color) -> [4]Color {
	return {c, c, c, c}
}

// One glyph's alpha mask placed at integer pixel coordinates.
@(private)
Draw_Glyph :: struct {
	x, y:    i32,
	w, h:    i32,
	alpha:   []u8, // owned by the glyph cache; stable while the UI lives
	color:   Color,
	opacity: f32,
	blurred: bool, // a text shadow's blurred mask: blended linearly, without the text contrast (raster.text_table)
	device:  bool, // rasterized through the transform in effect (get_device_glyph): x, y in window px, drawn as they are
}

// Clips the commands after it until the next Draw_Clip: to `rect` (window
// bounds, whole physical px), and with `shaped` also to the rounded rect
// `shape` in the space `xf` maps to the window (a rounded or rotated scroll
// container) and to each of `outer` (the shaped clips around it that do not
// hold it: nested rounded or rotated containers cut by all their shapes;
// in the paint arena). `on = false` ends clipping.
@(private)
Draw_Clip :: struct {
	rect:   Rect,
	on:     bool,
	shaped: bool,
	shape:  Rect,
	radii:  raster.Radii,
	xf:     Affine,
	outer:  []raster.Round_Clip,
}

// Whether two clips cut alike (their outer shapes compared by value).
@(private)
same_clip :: proc(a, b: Draw_Clip) -> bool {
	if a.rect != b.rect || a.on != b.on || a.shaped != b.shaped || a.shape != b.shape || a.radii != b.radii || a.xf != b.xf || len(a.outer) != len(b.outer) do return false
	for o, k in a.outer do if o != b.outer[k] do return false
	return true
}

// Maps the commands after it from local coordinates to window physical px
// (CSS transforms) until the next Draw_Transform.
@(private)
Draw_Transform :: struct {
	m: Affine,
}

// An image stretched over `dest`, drawn inside the rounded box `mask`; on
// `repeat` axes `dest` is one tile of a pattern (background-repeat). With
// `src` (image px) only that part of the image is drawn, sampled within it.
@(private)
Draw_Image :: struct {
	image:   ^raster.Image, // owned by the UI's image table; stable while it lives
	dest:    Rect,
	mask:    Rect,
	radii:   raster.Radii,
	opacity: f32,
	repeat:  [2]bool,
	src:     Rect, // zero: the whole image
}

// A box-shadow: `shape` blurred with `sigma` (0 = sharp) in `color`. An
// outer shadow is cut out under `box` (the border box); an inset one fills
// `box` (the padding box) outside the blurred shape.
@(private)
Draw_Shadow :: struct {
	shape:     Rect,
	radii:     raster.Radii,
	sigma:     f32,
	color:     Color,
	opacity:   f32,
	inset:     bool,
	box:       Rect,
	box_radii: raster.Radii,
}

// Begins a group: what is drawn until the matching Draw_Group_End is
// composited as one image at `opacity`, run through `filters` (in the paint
// arena; nil: none) and blended with what is under it by `blend` (a stacking
// context with opacity, a filter, mix-blend-mode, or isolating a blending
// layer).
@(private)
Draw_Group :: struct {
	opacity: f32,
	blend:   raster.Blend_Mode,
	filters: ^raster.Filters,
}

@(private)
Draw_Group_End :: struct {}

// backdrop-filter, first in the box's group: what is painted under the group
// within the rounded box `rect` (local space), run through `filters`, drawn
// inside the box (the group's opacity then applies to it too).
@(private)
Draw_Backdrop :: struct {
	rect:    Rect,
	radii:   raster.Radii,
	filters: ^raster.Filters,
}

// Switches the open group to its mask: what is drawn until the group ends
// is the mask its content is multiplied by (by alpha) before it composites
// (clip-path, mask).
@(private)
Draw_Mask :: struct {}

// The region bounded by `edges` (x0, y0, x1, y1 each; closed contours, local
// space) filled with `color`, by the nonzero rule or even-odd; `edges` live
// in the paint arena.
@(private)
Draw_Polygon :: struct {
	edges:   [][4]f32,
	evenodd: bool,
	color:   Color,
	opacity: f32,
}

@(private)
Draw_Cmd :: union {
	Draw_Rect,
	Draw_Glyph,
	Draw_Clip,
	Draw_Image,
	Draw_Shadow,
	Draw_Transform,
	Draw_Gradient,
	Draw_Group,
	Draw_Group_End,
	Draw_Backdrop,
	Draw_Mask,
	Draw_Polygon,
}

// Rasterizes the current frame on the CPU at 1 physical px per logical px.
// With `labels`, buttons and inputs are outlined and tagged with their keys.
// The pixels are allocated with `allocator` (`context.allocator` by default:
// the caller frees them).
render :: proc(ui: ^UI, allocator := context.allocator, labels := false) -> raster.Canvas {
	return render_at(ui, 1, allocator, labels)
}

// The same at `scale` physical px per logical px.
@(private)
render_at :: proc(ui: ^UI, scale: f32, allocator: runtime.Allocator, labels := false) -> raster.Canvas {
	update(ui)
	caret_tick(ui)
	draw := make([dynamic]Draw_Cmd, context.temp_allocator)
	paint_tree(ui, scale, &draw)
	if labels do paint_labels(ui, &draw)
	gpu_canvases_read(ui)
	canvas := raster.make_canvas(int(math.ceil(ui.size.x * scale)), int(math.ceil(ui.size.y * scale)), {255, 255, 255, 255}, allocator)
	if canvas.w > 0 {
		info := make([dynamic]Draw_Info, context.temp_allocator)
		backdrops := make([dynamic]int, context.temp_allocator)
		draw_info(draw[:], {u32(canvas.w), u32(canvas.h)}, &info, &backdrops)
		raster_draw(&canvas, draw[:], info[:], {0, 0, canvas.w, canvas.h})
	}
	return canvas
}

// Rasterizes the part `part` (px: x0, y0, x1, y1) of the draw list `draw`
// (canvas px; `info`: draw_info's) onto `canvas` as the GPU draws it. What
// cannot change the part is skipped, and nothing outside it is touched, so a
// frame can be drawn over the last one where it changed. A part must hold
// what each backdrop-filter in it reads (draw_damage).
@(private)
raster_draw :: proc(canvas: ^raster.Canvas, draw: []Draw_Cmd, info: []Draw_Info, part: [4]int) {
	// Deeply nested groups each hold their box at once: past
	// MAX_GROUP_PX the part is drawn in bands, whose buffers are as much
	// lower.
	bands := min((group_px(draw, info, part) + MAX_GROUP_PX - 1) / MAX_GROUP_PX, part[3] - part[1])
	if bands <= 1 {
		raster_part(canvas, draw, info, part)
		return
	}
	h := part[3] - part[1]
	for k in 0 ..< bands {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		raster_part(canvas, draw, info, {part[0], part[1] + h * k / bands, part[2], part[1] + h * (k + 1) / bands})
	}
}

// The most px of group buffers held at once (64 MB) before raster_draw
// draws in bands.
@(private = "file")
MAX_GROUP_PX :: 1 << 24

// The px of the buffers raster_part holds at once for groups in `part` that
// drawing less of it makes smaller: 0 when a backdrop-filter needs the part
// whole; a filtered group's do not shrink, nor those in it.
@(private = "file")
group_px :: proc(draw: []Draw_Cmd, info: []Draw_Info, part: [4]int) -> (most: int) {
	open := make([dynamic]int, context.temp_allocator)
	held := 0
	view := Rect{f32(part[0]), f32(part[1]), f32(part[2] - part[0]), f32(part[3] - part[1])}
	for k := 0; k < len(draw); k += 1 {
		#partial switch d in draw[k] {
		case Draw_Group:
			box := intersect(info[k].box, view)
			if d.filters != nil || box.w <= 0 || box.h <= 0 {
				for c in draw[k:info[k].end] do if _, is_backdrop := c.(Draw_Backdrop); is_backdrop do return 0
				k = int(info[k].end)
				continue
			}
			append(&open, int(box.w * box.h))
			held += open[len(open) - 1]
		case Draw_Mask:
			held += open[len(open) - 1]
			open[len(open) - 1] *= 2
		case Draw_Group_End:
			held -= pop(&open)
		case Draw_Backdrop:
			return 0
		}
		most = max(most, held)
	}
	return
}

// Rasterizes one part (raster_draw).
@(private = "file")
raster_part :: proc(canvas: ^raster.Canvas, draw: []Draw_Cmd, info: []Draw_Info, part: [4]int) {
	Px :: [4]int // x0, y0, x1, y1
	// Groups draw into transparent buffers that hold their box, or what the
	// part needs of it, then composite onto what is under them; a group's
	// mask draws into a buffer of its own the same way. One buffer per depth,
	// reused.
	Frame :: struct {
		group:       Draw_Group,
		under:       raster.Canvas, // what the group draws over, with the clip it began in
		clip_at:     i32, // (which these set)
		xf_at:       i32,
		content:     raster.Canvas, // once its mask is drawn: the group's content
		masked:      bool,
	}
	frames := make([dynamic]Frame, context.temp_allocator)
	buffers := make([dynamic][][4]u8, context.temp_allocator)
	depth := 0 // the buffers in use
	cut :: proc(a, b: Px) -> Px {
		return {max(a[0], b[0]), max(a[1], b[1]), min(a[2], b[2]), min(a[3], b[3])}
	}
	some :: proc(p: Px) -> bool {
		return p[0] < p[2] && p[1] < p[3]
	}
	pixels :: proc(r: Rect) -> Px {
		return {raster.px_floor(r.x), raster.px_floor(r.y), raster.px_ceil(r.x + r.w), raster.px_ceil(r.y + r.h)} if r.w > 0 && r.h > 0 else {}
	}
	// A clear buffer for `area`, which `canvas` draws in from now on.
	open_layer :: proc(canvas: ^raster.Canvas, buffers: ^[dynamic][][4]u8, depth: ^int, area: Px) {
		n := (area[2] - area[0]) * (area[3] - area[1])
		if depth^ == len(buffers) do append(buffers, nil)
		b := &buffers[depth^]
		if len(b) < n {
			b^ = make([][4]u8, n, context.temp_allocator) // (clear)
		} else {
			slice.zero(b[:n])
		}
		raster.set_layer(canvas, b^, area)
		depth^ += 1
	}
	raster.clear_clip(canvas)
	raster.clear_clip_shape(canvas)
	raster.set_transform(canvas, raster.IDENTITY)
	canvas.area = part
	defer canvas.area = {}
	window := Rect{0, 0, f32(canvas.w), f32(canvas.h)}
	clip_at, xf_at := i32(-1), i32(-1) // the state commands in effect on the canvas
	for k := 0; k < len(draw); k += 1 {
		inf := &info[k]
		// The part of the window drawn in, and whether the command reaches it.
		if !some(cut(pixels(inf.bounds), canvas.area)) {
			#partial switch d in draw[k] {
			case Draw_Group: if !raster.is_mask_op(d.blend) {
				k = int(inf.end)
				continue
			}
			case Draw_Group_End, Draw_Mask:
			case: continue
			}
		}
		if inf.clip != clip_at {
			clip_at = inf.clip
			raster.clear_clip(canvas)
			raster.clear_clip_shape(canvas)
			if clip_at >= 0 {
				d := draw[clip_at].(Draw_Clip)
				raster.set_clip(canvas, raster.Rect(d.rect))
				if d.shaped do raster.set_clip_shape(canvas, raster.Rect(d.shape), d.radii, d.xf, d.outer)
			}
		}
		if inf.xf != xf_at {
			xf_at = inf.xf
			raster.set_transform(canvas, draw[xf_at].(Draw_Transform).m if xf_at >= 0 else raster.IDENTITY)
		}
		switch d in draw[k] {
		case Draw_Clip, Draw_Transform:
		case Draw_Rect:
			raster.fill_box(canvas, raster.Box {
				rect = raster.Rect{d.rect.x, d.rect.y, d.rect.w, d.rect.h},
				radii = d.radii,
				border = d.border,
				fill = d.fill,
				border_colors = d.border_colors,
				border_styles = d.border_styles,
				opacity = d.opacity,
			})
		case Draw_Glyph:
			raster.blend_mask(canvas, int(d.x), int(d.y), int(d.w), int(d.h), d.alpha, d.color, d.opacity, d.blurred, d.device)
		case Draw_Image:
			raster.draw_image(canvas, d.image, raster.Rect{d.dest.x, d.dest.y, d.dest.w, d.dest.h}, raster.Rect{d.mask.x, d.mask.y, d.mask.w, d.mask.h}, d.radii, d.opacity, d.repeat, raster.Rect(d.src))
		case Draw_Gradient:
			raster.fill_gradient(canvas, raster.Gradient(d))
		case Draw_Shadow:
			raster.fill_shadow(canvas, raster.Shadow_Box {
				shape = raster.Rect{d.shape.x, d.shape.y, d.shape.w, d.shape.h},
				radii = d.radii,
				sigma = d.sigma,
				color = d.color,
				opacity = d.opacity,
				inset = d.inset,
				box = raster.Rect{d.box.x, d.box.y, d.box.w, d.box.h},
				box_radii = d.box_radii,
			})
		case Draw_Polygon:
			raster.fill_polygon(canvas, d.edges, d.evenodd, d.color, d.opacity)
		case Draw_Group:
			// What it draws in: its box within the part; all of the box and its
			// filters' reach for those, which read px around the ones they make
			// (and start from the box); all of its parent's for a mask
			// operator, which changes what is under it everywhere.
			area := cut(pixels(inf.box), canvas.area)
			if raster.is_mask_op(d.blend) {
				area = canvas.area
			} else if d.filters != nil && inf.box.w > 0 {
				area = pixels(reached(inf.box, raster.filter_reach(d.filters), window))
			}
			if !some(area) {
				k = int(inf.end)
				continue
			}
			append(&frames, Frame{group = d, under = canvas^, clip_at = clip_at, xf_at = xf_at})
			open_layer(canvas, &buffers, &depth, area)
		case Draw_Mask:
			top := &frames[len(frames) - 1]
			top.content, top.masked = canvas^, true
			open_layer(canvas, &buffers, &depth, canvas.area)
		case Draw_Group_End:
			f := pop(&frames)
			layer := canvas^
			if f.masked do layer = f.content
			area := layer.area
			if f.group.filters != nil {
				runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
				raster.filter_region(&layer, area, f.group.filters)
				// What the filters spread past the clip the group was
				// drawn in is cut by it, as that clip cut the content.
				raster.clip_region(&layer, area, &f.under)
			}
			if f.masked do raster.apply_mask(&layer, canvas, area)
			raster.composite_group(&f.under, &layer, cut(area, f.under.area), f.group.opacity, f.group.blend)
			canvas^, clip_at, xf_at = f.under, f.clip_at, f.xf_at
			depth -= 2 if f.masked else 1
		case Draw_Backdrop:
			// (In a filtered group, drawn whole for what it spreads into the
			// part, one that does not reach it: what is under it is not here.)
			if !some(cut(pixels(inf.bounds), part)) do continue
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
			raster.filter_backdrop(canvas, &frames[len(frames) - 1].under, raster.Rect{d.rect.x, d.rect.y, d.rect.w, d.rect.h}, d.radii, d.filters)
		}
	}
}

// `r` grown by `reach` (left, top, right, bottom) within `within`: by its
// edges, not its size, which a huge reach on one side (a drop-shadow far
// off) would round the other side's edge into.
@(private)
reached :: proc(r: Rect, reach: [4]f32, within: Rect) -> Rect {
	x0, y0 := max(r.x - reach[0], within.x), max(r.y - reach[1], within.y)
	x1, y1 := min(r.x + r.w + reach[2], within.x + within.w), min(r.y + r.h + reach[3], within.y + within.h)
	return Rect{x0, y0, max(0, x1 - x0), max(0, y1 - y0)}
}

// The window pixels a drawing command can touch through transform `xf`,
// within `clip` (empty for state changes).
@(private)
cmd_bounds :: proc(cmd: Draw_Cmd, xf: Affine, clip: Rect) -> Rect {
	r: Rect
	xf := xf
	switch d in cmd {
	case Draw_Rect:     r = d.rect
	case Draw_Glyph:
		r = Rect{f32(d.x), f32(d.y), f32(d.w), f32(d.h)}
		if d.device do xf = raster.IDENTITY
	case Draw_Image:    r = d.mask
	case Draw_Gradient: r = Rect(d.area)
	case Draw_Backdrop: r = d.rect
	case Draw_Polygon:
		b := raster.edges_bounds(d.edges)
		r = Rect{b.x - 1, b.y - 1, b.w + 2, b.h + 2}
	case Draw_Shadow:
		r = d.box
		if !d.inset {
			g := 3 * d.sigma + 1
			r = Rect{d.shape.x - g, d.shape.y - g, d.shape.w + 2 * g, d.shape.h + 2 * g}
		}
	case Draw_Clip, Draw_Transform, Draw_Group, Draw_Group_End, Draw_Mask:
		return {}
	}
	if xf != raster.IDENTITY {
		// A transformed primitive is drawn as its box grown by a window px
		// across each edge (raster.ramp_reach, ui.wgsl vs_main), where its
		// anti-aliasing ramp runs; mapped, that reaches past a window px
		// around the mapped box at a sharp corner of a skewed box, so the
		// box grows before it is mapped; a window px around the mapped box
		// as well, as before.
		plain := xf_bounds(xf, r)
		plain = Rect{plain.x - 1, plain.y - 1, plain.w + 2, plain.h + 2}
		if inv, ok := raster.affine_invert(xf); ok {
			m := raster.ramp_reach(raster.ramp_of(inv))
			r = union_rect(plain, xf_bounds(xf, Rect{r.x - m.x, r.y - m.y, r.w + 2 * m.x, r.h + 2 * m.y}))
		} else {
			r = plain
		}
	}
	return intersect(r, clip)
}

// PNG of the whole window, or of `node`'s border box when `node` is valid;
// `labels` as in `render`. The bytes are allocated with `allocator`
// (`context.allocator` by default: the caller frees them).
screenshot_png :: proc(ui: ^UI, node := Node{}, allocator := context.allocator, labels := false) -> (data: []byte, ok: bool) {
	canvas := render(ui, context.temp_allocator, labels)
	if canvas.w == 0 && ui.size.x >= 1 && ui.size.y >= 1 do return nil, false // no memory for its pixels
	if is_valid(ui, node) {
		r := snap(ui.nodes[node.index].rect)
		canvas = raster.crop(&canvas, raster.Rect{r.x, r.y, r.w, r.h}, context.temp_allocator)
	}
	return raster.encode_png(&canvas, allocator)
}

// Writes a PNG of the whole window, or of `node` when valid, to `path`.
// Returns why it could not, "" when it did.
@(require_results)
screenshot :: proc(ui: ^UI, path: string, node := Node{}) -> string {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	data, ok := screenshot_png(ui, node, context.temp_allocator)
	return sys_write_file(path, data) if ok else "no memory for its pixels"
}

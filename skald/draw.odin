package skald

import "base:runtime"
import "core:math"
import raster "raster"

// Draw commands are in physical pixels: logical layout times the target's
// scale (1 for screenshots, the window's pixel density on screen).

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
Draw_Transform :: struct {
	m: Affine,
}

// An image stretched over `dest`, drawn inside the rounded box `mask`; on
// `repeat` axes `dest` is one tile of a pattern (background-repeat). With
// `src` (image px) only that part of the image is drawn, sampled within it.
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
Draw_Group :: struct {
	opacity: f32,
	blend:   raster.Blend_Mode,
	filters: ^raster.Filters,
}

Draw_Group_End :: struct {}

// backdrop-filter, first in the box's group: what is painted under the group
// within the rounded box `rect` (local space), run through `filters`, drawn
// inside the box (the group's opacity then applies to it too).
Draw_Backdrop :: struct {
	rect:    Rect,
	radii:   raster.Radii,
	filters: ^raster.Filters,
}

// Switches the open group to its mask: what is drawn until the group ends
// is the mask its content is multiplied by (by alpha) before it composites
// (clip-path, mask).
Draw_Mask :: struct {}

// The region bounded by `edges` (x0, y0, x1, y1 each; closed contours, local
// space) filled with `color`, by the nonzero rule or even-odd; `edges` live
// in the paint arena.
Draw_Polygon :: struct {
	edges:   [][4]f32,
	evenodd: bool,
	color:   Color,
	opacity: f32,
}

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
	update(ui)
	caret_tick(ui)
	draw := make([dynamic]Draw_Cmd, context.temp_allocator)
	paint_tree(ui, 1, &draw)
	if labels do paint_labels(ui, &draw)
	canvas := raster.make_canvas(int(math.ceil(ui.size.x)), int(math.ceil(ui.size.y)), {255, 255, 255, 255}, allocator)
	if canvas.w > 0 do raster_draw(&canvas, draw[:])
	return canvas
}

// Rasterizes the draw list `draw` (canvas px) onto `canvas` as the GPU draws
// it: `render`'s, and the browser's frames where it has no WebGPU (web.odin).
@(private)
raster_draw :: proc(canvas: ^raster.Canvas, draw: []Draw_Cmd) {
	w, h := canvas.w, canvas.h
	// Groups draw into transparent buffers (one per nesting depth, cleared
	// where composited), then composite onto what is under them; a group's
	// mask draws into the next depth's buffer (`under` is the content).
	Frame :: struct {
		under:   [][4]u8,
		bounds:  Rect,
		opacity: f32,
		blend:   raster.Blend_Mode,
		filters: ^raster.Filters,
		mask:    bool,
		clip:    raster.Canvas, // the clip (rect and shape) the group began in
	}
	frames := make([dynamic]Frame, context.temp_allocator)
	buffers := make([dynamic][][4]u8, context.temp_allocator)
	grow :: proc(frames: []Frame, r: Rect) {
		if len(frames) == 0 || r.w <= 0 || r.h <= 0 do return
		top := &frames[len(frames) - 1]
		top.bounds = r if top.bounds.w <= 0 else union_rect(top.bounds, r)
	}
	// The pixels of `b` (rounded out, within the canvas).
	pixels :: proc(b: Rect, w, h: int) -> (x0, y0, x1, y1: int) {
		x0, y0 = clamp(raster.px_floor(b.x), 0, w), clamp(raster.px_floor(b.y), 0, h)
		x1, y1 = clamp(raster.px_ceil(b.x + b.w), 0, w), clamp(raster.px_ceil(b.y + b.h), 0, h)
		return
	}
	for cmd in draw {
		if len(frames) > 0 {
			clip := Rect{0, 0, f32(w), f32(h)}
			if canvas.clipped do clip = intersect(clip, Rect{f32(canvas.clip[0]), f32(canvas.clip[1]), f32(canvas.clip[2] - canvas.clip[0]), f32(canvas.clip[3] - canvas.clip[1])})
			grow(frames[:], cmd_bounds(cmd, canvas.xf, clip))
		}
		switch d in cmd {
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
		case Draw_Clip:
			if d.on {
				raster.set_clip(canvas, raster.Rect{d.rect.x, d.rect.y, d.rect.w, d.rect.h})
				if d.shaped {
					raster.set_clip_shape(canvas, raster.Rect{d.shape.x, d.shape.y, d.shape.w, d.shape.h}, d.radii, d.xf, d.outer)
				} else {
					raster.clear_clip_shape(canvas)
				}
			} else {
				raster.clear_clip(canvas)
				raster.clear_clip_shape(canvas)
			}
		case Draw_Transform:
			raster.set_transform(canvas, d.m)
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
		case Draw_Group, Draw_Mask:
			depth := len(frames)
			if depth == len(buffers) do append(&buffers, make([][4]u8, w * h, context.temp_allocator))
			if g, is_group := d.(Draw_Group); is_group {
				append(&frames, Frame{under = canvas.pixels, opacity = g.opacity, blend = g.blend, filters = g.filters, clip = canvas^})
			} else {
				append(&frames, Frame{under = canvas.pixels, mask = true})
			}
			canvas.pixels = buffers[depth]
		case Draw_Group_End:
			mask: [][4]u8
			mask_bounds: Rect
			if frames[len(frames) - 1].mask {
				m := pop(&frames)
				mask, mask_bounds = canvas.pixels, m.bounds
				canvas.pixels = m.under
			}
			f := pop(&frames)
			group := canvas.pixels
			canvas.pixels = f.under
			b := f.bounds
			if f.filters != nil && b.w > 0 {
				// The filters' reach: blurs and shadows go past what was drawn.
				b = reached(b, raster.filter_reach(f.filters), Rect{0, 0, f32(w), f32(h)})
			}
			if raster.is_mask_op(f.blend) && len(frames) > 0 {
				// It changes what is under it everywhere that was drawn.
				pb := frames[len(frames) - 1].bounds
				if pb.w > 0 do b = pb if b.w <= 0 else union_rect(b, pb)
			}
			x0, y0, x1, y1 := pixels(b, w, h)
			if x1 > x0 && y1 > y0 {
				if f.filters != nil {
					raster.filter_region(group, w, x0, y0, x1, y1, f.filters)
					// What the filters spread past the clip the group was
					// drawn in is cut by it, as that clip cut the content.
					raster.clip_region(group, w, x0, y0, x1, y1, &f.clip)
				}
				if mask != nil do raster.apply_mask(group, mask, w, x0, y0, x1, y1)
				raster.composite_group(canvas.pixels, group, w, x0, y0, x1, y1, f.opacity, f.blend)
				grow(frames[:], Rect{f32(x0), f32(y0), f32(x1 - x0), f32(y1 - y0)})
			}
			if mask != nil {
				// Leave the mask's buffer clear for the next group.
				mx0, my0, mx1, my1 := pixels(mask_bounds, w, h)
				for y in my0 ..< my1 do for x in mx0 ..< mx1 do mask[y * w + x] = {}
			}
		case Draw_Backdrop:
			raster.filter_backdrop(canvas, frames[len(frames) - 1].under, raster.Rect{d.rect.x, d.rect.y, d.rect.w, d.rect.h}, d.radii, d.filters)
		case Draw_Polygon:
			raster.fill_polygon(canvas, d.edges, d.evenodd, d.color, d.opacity)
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
	if valid(ui, node) {
		r := snap(ui.nodes[node.index].rect)
		canvas = raster.crop(&canvas, raster.Rect{r.x, r.y, r.w, r.h}, context.temp_allocator)
	}
	return raster.encode_png(&canvas, allocator)
}

// Writes a PNG of the whole window, or of `node` when valid, to `path`.
screenshot :: proc(ui: ^UI, path: string, node := Node{}) -> bool {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	data, ok := screenshot_png(ui, node, context.temp_allocator)
	return ok && sys_write_file(path, data) == ""
}

package gler_svg

import "core:math"
import "core:slice"
import "core:strings"
import raster "../../raster"

// Drawing a parsed document into premultiplied RGBA8 pixels: each shape's
// fill and stroke flattened into edges in device px (raster.flatten_segment
// with raster.PATH_TOLERANCE over the px a user unit spans) and filled by
// raster.region_mask (Gler's polygon coverage, without seams where
// contours overlap), times its paint, source-over. A group with opacity is
// drawn into a layer of its own and composited.
//
// Limits keep damaged or hostile files bounded: at most MAX_DRAWN elements
// drawn (a `use` draws what it references again), `use` nested
// MAX_USE_DEPTH deep (one that references itself is not drawn), MAX_LAYERS
// layers open at once (deeper groups multiply their opacity into what they
// draw), MAX_READ bytes of attributes read (a `use` reads those of what it
// draws again), MAX_EDGES edges, MAX_ALL_DASHES dashes, MAX_FILL_PX px filled
// and MAX_EDGE_WORK px of edges (the rows and columns each spans) in all;
// past a limit the rest is not drawn. A detailed illustration (600 elements,
// 14,000 edges) drawn at 2048 px fills a fifth of MAX_FILL_PX and does a
// 50th of the edge work.

MAX_DRAWN :: 1 << 16
MAX_USE_DEPTH :: 16
MAX_LAYERS :: 8
MAX_READ :: 1 << 26
MAX_EDGES :: 1 << 22
MAX_FILL_PX :: 1 << 27
MAX_EDGE_WORK :: 1 << 24
MAX_DASHES :: 1 << 16 // of one subpath
MAX_ALL_DASHES :: 1 << 21
MAX_GRADIENT_LINKS :: 16

// How far from the image (device px) a shape's points are kept.
MAX_PX :: 1e9

@(private)
Ctx :: struct {
	doc:        ^Doc,
	ids:        map[string]i32,
	w, h:       int,
	target:     [][4]u8, // the layer being drawn into
	box:        [4]int, // what was drawn into it (x0, y0, x1, y1)
	layers:     int,
	alpha:      f32, // opacity of groups past MAX_LAYERS
	clip:       [4]int, // device px drawn within
	color:      [4]u8,
	uses_color: bool,
	drawn:      int,
	read:       int, // bytes of attributes (read_attrs)
	dashes:     int,
	edges:      int,
	fill_px:    int,
	edge_work:  int,
	stopped:    bool,
	uses:       [MAX_USE_DEPTH]i32,
	use_depth:  int,
	pool:       [MAX_LAYERS][][4]u8, // the layers, by depth
	stops:      map[i32][]Stop, // each gradient's stops, read once
	// Scratch, reused shape to shape.
	mask:       []f32,
	out:        [dynamic][4]f32,
	pts:        [dynamic][2]f32,
	corners:    [dynamic]bool,
	poly:       [dynamic][2]f32,
	dash_pts:   [dynamic][2]f32,
	dash_flags: [dynamic]bool,
	dash_lens:  [dynamic]f32, // the dashes of a shape with a pathLength
	shape:      Shape,
}

// Counts element `e`'s attributes as read once more. Every path of the
// drawing that parses them does first: what a small file can repeat (a `use`
// of a long path, shapes sharing a gradient) is bounded by them. False past
// MAX_READ (the drawing stops).
@(private)
read_attrs :: proc(ctx: ^Ctx, e: ^Element) -> bool {
	n := 16
	for a in e.attrs do n += 16 + len(a.name) + len(a.value)
	ctx.read += n
	if ctx.read > MAX_READ do ctx.stopped = true
	return !ctx.stopped
}

// Elements drawn only through a reference, or not at all (out of scope:
// text, images, clipping, masking, filters, markers, patterns, scripts).
@(private)
is_skipped :: proc(name: string) -> bool {
	switch name {
	case "defs", "linearGradient", "radialGradient", "stop", "symbol", "clipPath", "mask", "pattern", "marker", "filter", "style", "script", "title", "desc", "metadata", "text", "image", "foreignObject", "view", "cursor":
		return true
	}
	return false
}

@(private)
is_shape :: proc(name: string) -> bool {
	switch name {
	case "path", "rect", "circle", "ellipse", "line", "polyline", "polygon":
		return true
	}
	return false
}

@(private)
draw_children :: proc(ctx: ^Ctx, e: i32, st: ^Style, xf: raster.Affine, vp: [2]f32, only_first := false) {
	for c := ctx.doc.elements[e].first; c >= 0 && !ctx.stopped; c = ctx.doc.elements[c].next {
		name := ctx.doc.elements[c].name
		if only_first && (is_skipped(name) || !(is_shape(name) || name == "g" || name == "svg" || name == "use" || name == "a" || name == "switch")) do continue
		draw_element(ctx, c, st, xf, vp)
		if only_first do return
	}
}

// Opens a group of opacity `o`: a layer when it is below 1 (or, past
// MAX_LAYERS, its opacity multiplied into what it draws).
@(private)
Group :: struct {
	target: [][4]u8,
	box:    [4]int,
	alpha:  f32,
	layer:  bool,
}

@(private)
begin_group :: proc(ctx: ^Ctx, o: f32) -> (g: Group) {
	g = {ctx.target, ctx.box, ctx.alpha, false}
	if o >= 1 do return
	if ctx.layers >= MAX_LAYERS {
		ctx.alpha *= o
		return
	}
	// Each depth's layer is made once and reused, clear again after each group.
	if ctx.pool[ctx.layers] == nil do ctx.pool[ctx.layers] = make([][4]u8, ctx.w * ctx.h, context.temp_allocator)
	ctx.target = ctx.pool[ctx.layers]
	ctx.box = {ctx.w, ctx.h, 0, 0}
	ctx.layers += 1
	g.layer = true
	return
}

@(private)
end_group :: proc(ctx: ^Ctx, g: Group, o: f32) {
	if g.layer {
		b := ctx.box
		if b[2] > b[0] && b[3] > b[1] {
			ctx.fill_px += (b[2] - b[0]) * (b[3] - b[1])
			if ctx.fill_px > MAX_FILL_PX do ctx.stopped = true
			under, layer := raster.Canvas{w = ctx.w, h = ctx.h, pixels = g.target}, raster.Canvas{w = ctx.w, h = ctx.h, pixels = ctx.target}
			raster.composite_group(&under, &layer, b, o, .Normal)
			for y in b[1] ..< b[3] do slice.zero(ctx.target[y * ctx.w + b[0]:y * ctx.w + b[2]])
		}
		ctx.layers -= 1
		ctx.box = {min(g.box[0], b[0]), min(g.box[1], b[1]), max(g.box[2], b[2]), max(g.box[3], b[3])}
	} else {
		ctx.box = {min(g.box[0], ctx.box[0]), min(g.box[1], ctx.box[1]), max(g.box[2], ctx.box[2]), max(g.box[3], ctx.box[3])}
	}
	ctx.target, ctx.alpha = g.target, g.alpha
}

@(private)
draw_element :: proc(ctx: ^Ctx, i: i32, parent: ^Style, xf: raster.Affine, vp: [2]f32) {
	if ctx.stopped do return
	ctx.drawn += 1
	if ctx.drawn > MAX_DRAWN {
		ctx.stopped = true
		return
	}
	e := &ctx.doc.elements[i]
	if is_skipped(e.name) || !read_attrs(ctx, e) do return
	st := element_style(e, parent, vp)
	if st.display_none do return
	m := xf
	if t, has := attr(e, "transform"); has {
		if tm, ok := parse_transform(t); ok do m = raster.affine_mul(xf, tm)
	}
	switch e.name {
	case "g", "a", "switch":
		g := begin_group(ctx, st.opacity)
		draw_children(ctx, i, &st, m, vp, e.name == "switch")
		end_group(ctx, g, st.opacity)
	case "svg":
		draw_viewport(ctx, i, i, &st, m, vp, {0, 0}, true)
	case "use":
		draw_use(ctx, i, &st, m, vp)
	case "path", "rect", "circle", "ellipse", "line", "polyline", "polygon":
		painted := int(st.fill.kind != .None) + int(st.stroke.kind != .None && st.stroke_width > 0)
		if st.hidden || painted == 0 do return
		sh := &ctx.shape
		shape_of(sh, e, vp)
		if len(sh.segs) == 0 do return
		// One paint cannot overlap itself: its opacity goes into it.
		if painted <= 1 {
			saved := ctx.alpha
			ctx.alpha *= st.opacity
			draw_shape(ctx, sh, &st, m, vp)
			ctx.alpha = saved
		} else {
			g := begin_group(ctx, st.opacity)
			draw_shape(ctx, sh, &st, m, vp)
			end_group(ctx, g, st.opacity)
		}
	}
}

// A new viewport: a nested `svg` (`el`), or a `symbol` or `svg` (`el`) a
// `use` (`at`) draws, as wide and high as `at` says, else `el`, else 100%, at
// its x and y, its content mapped by `el`'s viewBox and preserveAspectRatio,
// and cut to it (in whole device px, where it stays a rect).
@(private)
draw_viewport :: proc(ctx: ^Ctx, el, at: i32, st: ^Style, xf: raster.Affine, vp: [2]f32, origin: [2]f32, nested: bool) {
	e, a := &ctx.doc.elements[el], &ctx.doc.elements[at]
	length :: proc(e: ^Element, name: string, ref, def: f32) -> f32 {
		if v, has := attr(e, name); has {
			if l, ok := parse_length(v, ref); ok do return l
		}
		return def
	}
	x, y := origin.x, origin.y
	if nested {
		x += length(a, "x", vp.x, 0)
		y += length(a, "y", vp.y, 0)
	}
	w := length(a, "width", vp.x, length(e, "width", vp.x, vp.x))
	h := length(a, "height", vp.y, length(e, "height", vp.y, vp.y))
	if !(w > 0) || !(h > 0) do return
	m := raster.affine_mul(xf, raster.affine_translate(x, y))
	inner := [2]f32{w, h}
	if vb, ok := view_box(e); ok {
		m = raster.affine_mul(m, view_box_transform(vb, {w, h}, attr_or(e, "preserveAspectRatio")))
		inner = {vb[2], vb[3]}
	} else if has_view_box(e) {
		return // a viewBox of no area: nothing drawn
	}
	saved := ctx.clip
	if raster.affine_axis_aligned(xf) {
		r := raster.affine_bounds(raster.affine_mul(xf, raster.affine_translate(x, y)), {0, 0, w, h})
		c := [4]int{raster.px_round(r.x), raster.px_round(r.y), raster.px_round(r.x + r.w), raster.px_round(r.y + r.h)}
		ctx.clip = {max(c[0], saved[0]), max(c[1], saved[1]), min(c[2], saved[2]), min(c[3], saved[3])}
	}
	g := begin_group(ctx, st.opacity)
	draw_children(ctx, el, st, m, inner)
	end_group(ctx, g, st.opacity)
	ctx.clip = saved
}

@(private)
attr_or :: proc(e: ^Element, name: string) -> string {
	v, _ := attr(e, name)
	return v
}

@(private)
has_view_box :: proc(e: ^Element) -> bool {
	_, has := attr(e, "viewBox")
	return has
}

// The viewBox (x, y, w, h) when it has one with an area.
@(private)
view_box :: proc(e: ^Element) -> (vb: [4]f32, ok: bool) {
	v := attr(e, "viewBox") or_return
	l := parse_list(v, 0, false, 4) or_return
	if len(l) != 4 || !(l[2] > 0) || !(l[3] > 0) do return
	return {l[0], l[1], l[2], l[3]}, true
}

// The transform that maps viewBox `vb` into a viewport of `size` as
// preserveAspectRatio `par` says (xMidYMid meet by default).
@(private)
view_box_transform :: proc(vb: [4]f32, size: [2]f32, par: string) -> raster.Affine {
	sx, sy := size.x / vb[2], size.y / vb[3]
	words := strings.fields(par, context.temp_allocator)
	align := "xMidYMid"
	slice := false
	for w in words {
		switch w {
		case "slice": slice = true
		case "meet", "defer":
		case: align = w
		}
	}
	tx, ty: f32
	if align != "none" {
		s := max(sx, sy) if slice else min(sx, sy)
		sx, sy = s, s
		free := [2]f32{size.x - vb[2] * s, size.y - vb[3] * s}
		if strings.has_prefix(align, "xMid") do tx = free.x / 2
		if strings.has_prefix(align, "xMax") do tx = free.x
		if strings.has_suffix(align, "YMid") do ty = free.y / 2
		if strings.has_suffix(align, "YMax") do ty = free.y
	}
	return {sx, 0, 0, sy, tx - vb[0] * sx, ty - vb[1] * sy}
}

// A `use`: what its href (#id, in this file) references, drawn under
// its style, moved by its x and y.
@(private)
draw_use :: proc(ctx: ^Ctx, i: i32, st: ^Style, xf: raster.Affine, vp: [2]f32) {
	e := &ctx.doc.elements[i]
	href, has := attr(e, "href")
	if !has do href, has = attr(e, "xlink:href")
	href = strings.trim_space(href)
	if !has || !strings.has_prefix(href, "#") do return
	target, found := ctx.ids[href[1:]]
	if !found || ctx.use_depth >= MAX_USE_DEPTH do return
	for u in ctx.uses[:ctx.use_depth] do if u == target do return // it references itself
	for p := ctx.doc.elements[i].parent; p >= 0; p = ctx.doc.elements[p].parent do if p == target do return
	length :: proc(e: ^Element, name: string, ref: f32) -> f32 {
		if v, ok := attr(e, name); ok {
			if l, ok2 := parse_length(v, ref); ok2 do return l
		}
		return 0
	}
	at := [2]f32{length(e, "x", vp.x), length(e, "y", vp.y)}
	ctx.uses[ctx.use_depth] = target
	ctx.use_depth += 1
	defer ctx.use_depth -= 1
	t := &ctx.doc.elements[target]
	if t.name == "symbol" || t.name == "svg" {
		ctx.drawn += 1
		if !read_attrs(ctx, t) do return
		tst := element_style(t, st, vp)
		if tst.display_none do return
		g := begin_group(ctx, st.opacity)
		draw_viewport(ctx, target, i, &tst, xf, vp, at + ({} if t.name == "symbol" else [2]f32{length(t, "x", vp.x), length(t, "y", vp.y)}), false)
		end_group(ctx, g, st.opacity)
		return
	}
	g := begin_group(ctx, st.opacity)
	draw_element(ctx, target, st, raster.affine_mul(xf, raster.affine_translate(at.x, at.y)), vp)
	end_group(ctx, g, st.opacity)
}

// The geometry of a basic shape or path element, in user units, into `sh`
// (what it held goes).
@(private)
shape_of :: proc(sh: ^Shape, e: ^Element, vp: [2]f32) {
	shape_clear(sh)
	num :: proc(e: ^Element, name: string, ref: f32) -> (l: f32, ok: bool) {
		v := attr(e, name) or_return
		return parse_length(v, ref)
	}
	get :: proc(e: ^Element, name: string, ref: f32) -> f32 {
		v, _ := num(e, name, ref)
		return v
	}
	diag := diagonal(vp)
	if l, ok := parse_number(attr_or(e, "pathLength")); ok do sh.path_length = l
	switch e.name {
	case "path":
		if d, ok := attr(e, "d"); ok do parse_path_data(sh, d)
	case "rect":
		x, y := get(e, "x", vp.x), get(e, "y", vp.y)
		w, h := get(e, "width", vp.x), get(e, "height", vp.y)
		if !(w > 0) || !(h > 0) do return
		rx, has_rx := num(e, "rx", vp.x)
		ry, has_ry := num(e, "ry", vp.y)
		if !has_rx || rx < 0 do has_rx, rx = false, 0
		if !has_ry || ry < 0 do has_ry, ry = false, 0
		if !has_rx do rx = ry
		if !has_ry do ry = rx
		rx, ry = min(rx, w / 2), min(ry, h / 2)
		if rx > 0 && ry > 0 {
			move_to(sh, {x + rx, y})
			line_to(sh, {x + w - rx, y})
			arc_to(sh, {x + w, y + ry}, rx, ry, 0, false, true)
			line_to(sh, {x + w, y + h - ry})
			arc_to(sh, {x + w - rx, y + h}, rx, ry, 0, false, true)
			line_to(sh, {x + rx, y + h})
			arc_to(sh, {x, y + h - ry}, rx, ry, 0, false, true)
			line_to(sh, {x, y + ry})
			arc_to(sh, {x + rx, y}, rx, ry, 0, false, true)
		} else {
			move_to(sh, {x, y})
			line_to(sh, {x + w, y})
			line_to(sh, {x + w, y + h})
			line_to(sh, {x, y + h})
		}
		close_path(sh)
	case "circle", "ellipse":
		cx, cy := get(e, "cx", vp.x), get(e, "cy", vp.y)
		rx, ry: f32
		if e.name == "circle" {
			rx = get(e, "r", diag)
			ry = rx
		} else {
			has_rx, has_ry: bool
			rx, has_rx = num(e, "rx", vp.x)
			ry, has_ry = num(e, "ry", vp.y)
			if !has_rx do rx = ry
			if !has_ry do ry = rx
		}
		if !(rx > 0) || !(ry > 0) do return
		move_to(sh, {cx + rx, cy})
		arc_to(sh, {cx, cy + ry}, rx, ry, 0, false, true)
		arc_to(sh, {cx - rx, cy}, rx, ry, 0, false, true)
		arc_to(sh, {cx, cy - ry}, rx, ry, 0, false, true)
		arc_to(sh, {cx + rx, cy}, rx, ry, 0, false, true)
		close_path(sh)
	case "line":
		move_to(sh, {get(e, "x1", vp.x), get(e, "y1", vp.y)})
		line_to(sh, {get(e, "x2", vp.x), get(e, "y2", vp.y)})
	case "polyline", "polygon":
		v, _ := attr(e, "points")
		// Up to the first error; an odd number drops the last.
		s := v
		first := true
		for {
			skip_space(&s)
			x, ok := scan_number(&s)
			if !ok do break
			skip_space(&s)
			y, ok2 := scan_number(&s)
			if !ok2 do break
			if first do move_to(sh, {x, y})
			else do line_to(sh, {x, y})
			first = false
			if sh.full do break
		}
		if e.name == "polygon" && !first do close_path(sh)
	}
}

// Counts the points a subpath was flattened to, also when nothing of it
// comes to be drawn; false past the work a drawing may cost.
@(private)
flattened :: proc(ctx: ^Ctx) -> bool {
	ctx.edge_work += len(ctx.pts)
	if ctx.edge_work > MAX_EDGE_WORK do ctx.stopped = true
	return !ctx.stopped
}

// Fills and strokes shape `sh` under `xf`.
@(private)
draw_shape :: proc(ctx: ^Ctx, sh: ^Shape, st: ^Style, xf: raster.Affine, vp: [2]f32) {
	k := raster.affine_stretch(xf)
	if !(k > 0) || math.is_inf(k) do return
	tol := raster.PATH_TOLERANCE / k
	// The fill's points (each subpath closed), and the bounding box of the
	// shape in user units (objectBoundingBox paints).
	clear(&ctx.out)
	lo, hi := [2]f32{max(f32), max(f32)}, [2]f32{-max(f32), -max(f32)}
	dash_scaled := sh.path_length > 0 && len(st.dash) > 0
	length: f32
	for sp in sh.subs {
		if sp.count == 0 do continue
		clear(&ctx.pts)
		append(&ctx.pts, sp.start)
		for s in sh.segs[sp.first:][:sp.count] {
			raster.flatten_segment(&ctx.pts, s, tol)
			if len(ctx.pts) + len(ctx.out) > MAX_EDGES {
				ctx.stopped = true
				return
			}
		}
		if !flattened(ctx) do return
		for p in ctx.pts {
			lo = {min(lo.x, p.x), min(lo.y, p.y)}
			hi = {max(hi.x, p.x), max(hi.y, p.y)}
		}
		if dash_scaled {
			for p, n in ctx.pts[1:] do length += math.hypot(p.x - ctx.pts[n].x, p.y - ctx.pts[n].y)
			if last := ctx.pts[len(ctx.pts) - 1]; sp.closed do length += math.hypot(last.x - sp.start.x, last.y - sp.start.y)
		}
		if st.fill.kind == .None do continue
		prev := raster.affine_apply(xf, ctx.pts[len(ctx.pts) - 1].x, ctx.pts[len(ctx.pts) - 1].y)
		for p in ctx.pts {
			q := raster.affine_apply(xf, p.x, p.y)
			if q != prev do append(&ctx.out, [4]f32{prev.x, prev.y, q.x, q.y})
			prev = q
		}
	}
	if lo.x > hi.x do return
	bbox := raster.Rect{lo.x, lo.y, hi.x - lo.x, hi.y - lo.y}
	if st.fill.kind != .None && len(ctx.out) > 0 {
		fill_edges(ctx, ctx.out[:], st.evenodd, st.fill, st.fill_opacity, st, bbox, xf, vp)
	}
	if st.stroke.kind != .None && st.stroke_width > 0 {
		clear(&ctx.out)
		stroked := st^
		if dash_scaled {
			scale := length / sh.path_length
			clear(&ctx.dash_lens)
			for d in st.dash do append(&ctx.dash_lens, d * scale)
			stroked.dash, stroked.dash_offset = ctx.dash_lens[:], st.dash_offset * scale
		}
		stroke_edges(ctx, sh, &stroked, xf, tol)
		fill_edges(ctx, ctx.out[:], false, st.stroke, st.stroke_opacity, st, bbox, xf, vp)
	}
}

// Fills the region `edges` (device px) bound with `paint` at `opacity`,
// for an element of style `st`.
@(private)
fill_edges :: proc(ctx: ^Ctx, edges: [][4]f32, evenodd: bool, paint: Paint, opacity: f32, st: ^Style, bbox: raster.Rect, xf: raster.Affine, vp: [2]f32) {
	if len(edges) == 0 || ctx.stopped do return
	// Far past the image, coordinates are held at ±MAX_PX (their squares
	// stay finite); one that is not a number takes 0.
	for &e in edges do for &v in e do v = clamp(v, -MAX_PX, MAX_PX) if v == v else 0
	ctx.edges += len(edges)
	if ctx.edges > MAX_EDGES {
		ctx.stopped = true
		return
	}
	b := raster.edges_bounds(edges)
	x0 := max(raster.px_floor(b.x) - 1, ctx.clip[0])
	y0 := max(raster.px_floor(b.y) - 1, ctx.clip[1])
	x1 := min(raster.px_ceil(b.x + b.w) + 1, ctx.clip[2])
	y1 := min(raster.px_ceil(b.y + b.h) + 1, ctx.clip[3])
	if x1 <= x0 || y1 <= y0 do return
	bw, bh := x1 - x0, y1 - y0
	// The work: each px, and each edge per row and column it spans.
	ctx.fill_px += bw * bh
	for e in edges do ctx.edge_work += int(min(abs(e[3] - e[1]), f32(bh)) + min(abs(e[2] - e[0]), f32(bw))) + 2
	if ctx.fill_px > MAX_FILL_PX || ctx.edge_work > MAX_EDGE_WORK {
		ctx.stopped = true
		return
	}
	src, ok := resolve_paint(ctx, paint, opacity * ctx.alpha, st, bbox, xf, vp)
	if !ok do return
	if len(ctx.mask) < bw * bh do ctx.mask = make([]f32, max(bw * bh, 2 * len(ctx.mask)), context.temp_allocator)
	for &e in edges do e -= {f32(x0), f32(y0), f32(x0), f32(y0)}
	raster.region_mask(edges, evenodd, ctx.mask, bw, {0, 0, bw, bh})
	for y in 0 ..< bh {
		row := ctx.target[(y0 + y) * ctx.w + x0:][:bw]
		for &d, x in row {
			cov := ctx.mask[y * bw + x]
			if cov <= 0 do continue
			c := src.color
			if src.gradient do c = gradient_at(&src.grad, {f32(x0 + x) + 0.5, f32(y0 + y) + 0.5}) * src.opacity
			over(&d, c, cov)
		}
	}
	ctx.box = {min(ctx.box[0], x0), min(ctx.box[1], y0), max(ctx.box[2], x1), max(ctx.box[3], y1)}
}

// Source-over of premultiplied `src` (0..1) at coverage `cov`.
@(private)
over :: #force_inline proc(dst: ^[4]u8, src: [4]f32, cov: f32) {
	s := src * cov
	inv := 1 - s[3]
	for k in 0 ..< 4 do dst[k] = u8(clamp(s[k] * 255 + f32(dst[k]) * inv + 0.5, 0, 255))
}

// What a paint draws with: a color (premultiplied, 0..1) or a gradient.
@(private)
Source :: struct {
	color:    [4]f32,
	gradient: bool,
	grad:     Gradient,
	opacity:  f32,
}

@(private)
resolve_paint :: proc(ctx: ^Ctx, p: Paint, opacity: f32, st: ^Style, bbox: raster.Rect, xf: raster.Affine, vp: [2]f32) -> (src: Source, ok: bool) {
	if opacity <= 0 do return
	switch p.kind {
	case .None:
		return
	case .Color:
		return {color = raster.premultiply(p.color, opacity)}, true
	case .Current:
		ctx.uses_color ||= st.given_color
		return {color = raster.premultiply(st.color, opacity)}, true
	case .Url:
		if id, found := ctx.ids[p.url]; found {
			g, painted, solid, sc := gradient_of(ctx, id, bbox, xf, vp)
			if painted {
				if solid do return {color = sc * opacity}, true
				return {gradient = true, grad = g, opacity = opacity}, true
			}
			if g.found do return // a gradient that paints nothing (no stops, an empty box)
		}
		switch p.fallback {
		case .None:
		case .Color: return {color = raster.premultiply(p.color, opacity)}, true
		case .Current:
			ctx.uses_color ||= st.given_color
			return {color = raster.premultiply(st.color, opacity)}, true
		}
	}
	return
}

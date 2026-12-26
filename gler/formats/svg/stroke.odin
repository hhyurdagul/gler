package gler_svg

import "core:math"
import raster "../../raster"

// Strokes as the union of small polygons in user space: a quad per
// flattened line, a join at each vertex (miter, round or bevel; round
// inside a curve), caps at an open subpath's ends (round, square, butt)
// and dots for zero-length subpaths and dashes with round or square caps.
// Each polygon goes clockwise, so the nonzero rule fills their union and
// raster.region_mask ramps only its outline.

// Appends the stroke of `sh` (device px edges) to ctx.out.
@(private)
stroke_edges :: proc(ctx: ^Ctx, sh: ^Shape, st: ^Style, xf: raster.Affine, tol: f32) {
	hw := st.stroke_width / 2
	for sp in sh.subs {
		if sp.count == 0 do continue
		clear(&ctx.pts)
		clear(&ctx.corners)
		append(&ctx.pts, sp.start)
		append(&ctx.corners, true)
		for s in sh.segs[sp.first:][:sp.count] {
			n := len(ctx.pts)
			raster.flatten_segment(&ctx.pts, s, tol)
			for k in n ..< len(ctx.pts) do append(&ctx.corners, k == len(ctx.pts) - 1)
			if len(ctx.pts) + len(ctx.out) > MAX_EDGES {
				ctx.stopped = true
				return
			}
		}
		if !flattened(ctx) do return
		// Repeated points go (a corner stays one).
		kept := 1
		for k in 1 ..< len(ctx.pts) {
			if ctx.pts[k] == ctx.pts[kept - 1] {
				ctx.corners[kept - 1] ||= ctx.corners[k]
				continue
			}
			ctx.pts[kept], ctx.corners[kept] = ctx.pts[k], ctx.corners[k]
			kept += 1
		}
		closed := sp.closed
		if closed && kept > 1 && ctx.pts[kept - 1] == ctx.pts[0] do kept -= 1
		pts, corners := ctx.pts[:kept], ctx.corners[:kept]
		if len(st.dash) > 0 && kept > 1 {
			if dash_polyline(ctx, pts, corners, closed, st, hw, xf, tol) do continue
		}
		polyline(ctx, pts, corners, closed, st, hw, xf, tol, {1, 0})
		if ctx.stopped do return
	}
}

// The stroke of the polyline `pts` (distinct points in a row); `dir` the
// direction of a dot (a single point).
@(private)
polyline :: proc(ctx: ^Ctx, pts: [][2]f32, corners: []bool, closed: bool, st: ^Style, hw: f32, xf: raster.Affine, tol: f32, dir: [2]f32) {
	n := len(pts)
	if n == 0 do return
	if n == 1 {
		cap_at(ctx, pts[0], dir, st.cap, hw, xf, tol)
		cap_at(ctx, pts[0], -dir, st.cap, hw, xf, tol)
		return
	}
	segs := n if closed else n - 1
	for k in 0 ..< segs {
		a, b := pts[k], pts[(k + 1) % n]
		d := unit(b - a)
		nrm := [2]f32{-d.y, d.x} * hw
		poly(ctx, {a + nrm, b + nrm, b - nrm, a - nrm}, xf)
	}
	if closed {
		for k in 0 ..< n do join(ctx, pts[(k + n - 1) % n], pts[k], pts[(k + 1) % n], corners[k], st, hw, xf, tol)
	} else {
		for k in 1 ..< n - 1 do join(ctx, pts[k - 1], pts[k], pts[k + 1], corners[k], st, hw, xf, tol)
		cap_at(ctx, pts[0], unit(pts[0] - pts[1]), st.cap, hw, xf, tol)
		cap_at(ctx, pts[n - 1], unit(pts[n - 1] - pts[n - 2]), st.cap, hw, xf, tol)
	}
}

@(private)
unit :: proc(v: [2]f32) -> [2]f32 {
	l := math.sqrt(v.x * v.x + v.y * v.y)
	return v / l if l > 0 else {1, 0}
}

// The join at `v` between the lines from `a` and to `b`: the stroke's
// style at a corner of the path, round where a curve was flattened (as
// the curve's own offset).
@(private)
join :: proc(ctx: ^Ctx, a, v, b: [2]f32, corner: bool, st: ^Style, hw: f32, xf: raster.Affine, tol: f32) {
	d0, d1 := unit(v - a), unit(b - v)
	cross := d0.x * d1.y - d0.y * d1.x
	dot := d0.x * d1.x + d0.y * d1.y
	if abs(cross) < 1e-6 && dot > 0 do return
	// The outer side: away from where the path turns.
	on0, on1 := [2]f32{-d0.y, d0.x}, [2]f32{-d1.y, d1.x}
	if cross > 0 do on0, on1 = -on0, -on1
	o0, o1 := v + on0 * hw, v + on1 * hw
	kind := st.join if corner else .Round
	switch kind {
	case .Round:
		// A bevel strays hw·(1 − cos(θ/2)) from the arc over a turn of θ.
		turn := math.atan2(abs(cross), dot)
		if hw * (1 - math.cos(turn / 2)) > tol {
			circle(ctx, v, hw, xf, tol)
			return
		}
	case .Miter:
		m := unit(on0 + on1)
		cos_half := m.x * on0.x + m.y * on0.y
		if cos_half > 1e-6 && 1 / cos_half <= st.miter_limit {
			poly(ctx, {v, o0, v + m * (hw / cos_half), o1}, xf)
			return
		}
	case .Bevel:
	}
	poly(ctx, {v, o0, o1}, xf)
}

// A cap at end `p` of a line going out along `d`.
@(private)
cap_at :: proc(ctx: ^Ctx, p, d: [2]f32, cap: Cap, hw: f32, xf: raster.Affine, tol: f32) {
	switch cap {
	case .Butt:
	case .Round:
		circle(ctx, p, hw, xf, tol)
	case .Square:
		n := [2]f32{-d.y, d.x} * hw
		poly(ctx, {p + n, p + n + d * hw, p - n + d * hw, p - n}, xf)
	}
}

@(private)
circle :: proc(ctx: ^Ctx, c: [2]f32, r: f32, xf: raster.Affine, tol: f32) {
	step := 2 * math.acos(max(1 - tol / r, -1))
	n := 8
	if step > 0 do n = clamp(int(math.ceil(2 * math.PI / step)), 8, raster.PATH_MAX_LINES)
	clear(&ctx.poly)
	for k in 0 ..< n {
		t := 2 * math.PI * f32(k) / f32(n)
		append(&ctx.poly, c + [2]f32{math.cos(t), math.sin(t)} * r)
	}
	poly(ctx, ctx.poly[:], xf)
}

// The polygon `pts` (user units), clockwise, as edges in device px.
@(private)
poly :: proc(ctx: ^Ctx, pts: [][2]f32, xf: raster.Affine) {
	if len(ctx.out) + len(pts) > MAX_EDGES {
		ctx.stopped = true
		return
	}
	area: f32
	for p, k in pts {
		q := pts[(k + 1) % len(pts)]
		area += p.x * q.y - q.x * p.y
	}
	if area == 0 do return
	n := len(pts)
	at :: #force_inline proc(pts: [][2]f32, k: int, rev: bool) -> [2]f32 {
		return pts[len(pts) - 1 - k] if rev else pts[k]
	}
	rev := area < 0
	prev := at(pts, n - 1, rev)
	pa := raster.affine_apply(xf, prev.x, prev.y)
	for k in 0 ..< n {
		p := at(pts, k, rev)
		q := raster.affine_apply(xf, p.x, p.y)
		append(&ctx.out, [4]f32{pa.x, pa.y, q.x, q.y})
		pa = q
	}
}

// The dashes of the polyline (stroke-dasharray, stroke-dashoffset), each
// stroked with caps at its ends. False (stroke it whole) for a pattern
// of no length or one too fine for the line: more than MAX_DASHES.
@(private)
dash_polyline :: proc(ctx: ^Ctx, pts: [][2]f32, corners: []bool, closed: bool, st: ^Style, hw: f32, xf: raster.Affine, tol: f32) -> bool {
	// One with an odd number of lengths goes round twice before it repeats.
	at :: #force_inline proc(dash: []f32, k: int) -> f32 {
		return dash[k if k < len(dash) else k - len(dash)]
	}
	count := len(st.dash) * (1 + len(st.dash) % 2)
	sum: f32
	for k in 0 ..< count do sum += at(st.dash, k)
	if !(sum > 0) do return false
	n := len(pts)
	segs := n if closed else n - 1
	total: f32
	for k in 0 ..< segs {
		d := pts[(k + 1) % n] - pts[k]
		total += math.sqrt(d.x * d.x + d.y * d.y)
	}
	if !(total / sum * f32(count) < MAX_DASHES) do return false
	phase := st.dash_offset - sum * math.floor(st.dash_offset / sum)
	idx := 0
	for phase > 0 && phase >= at(st.dash, idx) { // (at 0 a dash of no length is a dot)
		phase -= at(st.dash, idx)
		idx = (idx + 1) % count
	}
	rem := at(st.dash, idx) - phase
	on := idx % 2 == 0
	dash, flags := &ctx.dash_pts, &ctx.dash_flags
	clear(dash)
	clear(flags)
	if on {
		append(dash, pts[0])
		append(flags, true)
	}
	emit :: proc(ctx: ^Ctx, dash: ^[dynamic][2]f32, flags: ^[dynamic]bool, st: ^Style, hw: f32, xf: raster.Affine, tol: f32, dir: [2]f32) {
		// Points in a row may meet where a dash ends at a vertex.
		kept := 0
		for p, k in dash {
			if kept > 0 && p == dash[kept - 1] do continue
			dash[kept], flags[kept] = p, flags[k]
			kept += 1
		}
		polyline(ctx, dash[:kept], flags[:kept], false, st, hw, xf, tol, dir)
		clear(dash)
		clear(flags)
	}
	for k in 0 ..< segs {
		a, b := pts[k], pts[(k + 1) % n]
		d := b - a
		l := math.sqrt(d.x * d.x + d.y * d.y)
		dir := d / l
		pos: f32 = 0
		for l - pos > rem {
			pos += rem
			p := a + dir * pos
			append(dash, p)
			append(flags, false)
			if on do emit(ctx, dash, flags, st, hw, xf, tol, dir)
			ctx.dashes += 1
			if ctx.dashes > MAX_ALL_DASHES do ctx.stopped = true
			if ctx.stopped do return true
			on = !on
			idx = (idx + 1) % count
			rem = at(st.dash, idx)
		}
		rem -= l - pos
		if on {
			append(dash, b)
			append(flags, corners[(k + 1) % n])
		}
	}
	if on && len(dash) > 0 do emit(ctx, dash, flags, st, hw, xf, tol, unit(pts[segs % n] - pts[segs - 1]))
	return true
}

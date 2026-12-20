package skald_raster

import "core:math"

// Coverage of the region bounded by `edges` (x0, y0, x1, y1 each, closed
// contours) at point `p` (local units, under ramp `m`): inside by the
// nonzero or even-odd rule, ramped over one pixel by the distance to the
// nearest edge in canvas px (the edges and the point mapped there, so the
// distance is exact under any transform).
polygon_coverage :: proc(edges: [][4]f32, evenodd: bool, p: [2]f32, m: Ramp) -> f32 {
	// The local → px linear map: m's inverse.
	det := m[0] * m[3] - m[1] * m[2]
	if det == 0 do return 0
	a := Ramp{m[3] / det, -m[1] / det, -m[2] / det, m[0] / det}
	to_px :: #force_inline proc(a: Ramp, v: [2]f32) -> [2]f32 {
		return {a[0] * v.x + a[2] * v.y, a[1] * v.x + a[3] * v.y}
	}
	winding := 0
	dmin := max(f32)
	pp := to_px(a, p)
	for e in edges {
		ea, eb := [2]f32{e[0], e[1]}, [2]f32{e[2], e[3]}
		pa := to_px(a, ea)
		ab := to_px(a, eb) - pa
		l := ab.x * ab.x + ab.y * ab.y
		t: f32 = 0
		if l > 0 do t = clamp(((pp.x - pa.x) * ab.x + (pp.y - pa.y) * ab.y) / l, 0, 1)
		q := pp - (pa + ab * t)
		dmin = min(dmin, q.x * q.x + q.y * q.y)
		e_ab := eb - ea
		cross := e_ab.x * (p.y - ea.y) - e_ab.y * (p.x - ea.x)
		if ea.y <= p.y {
			if eb.y > p.y && cross > 0 do winding += 1
		} else if eb.y <= p.y && cross < 0 {
			winding -= 1
		}
	}
	inside := winding & 1 != 0 if evenodd else winding != 0
	d := math.sqrt(dmin)
	return clamp(0.5 + d, 0, 1) if inside else clamp(0.5 - d, 0, 1)
}

// The bounds of `edges` (an empty rect for none).
edges_bounds :: proc(edges: [][4]f32) -> Rect {
	if len(edges) == 0 do return {}
	lo, hi := [2]f32{edges[0][0], edges[0][1]}, [2]f32{edges[0][0], edges[0][1]}
	for e in edges {
		lo = {min(lo.x, e[0], e[2]), min(lo.y, e[1], e[3])}
		hi = {max(hi.x, e[0], e[2]), max(hi.y, e[1], e[3])}
	}
	return {lo.x, lo.y, hi.x - lo.x, hi.y - lo.y}
}

// Fills the region bounded by `edges` (local coordinates) with `color`.
fill_polygon :: proc(c: ^Canvas, edges: [][4]f32, evenodd: bool, color: [4]u8, opacity: f32) {
	if len(edges) < 2 || c.singular do return
	b := edges_bounds(edges)
	x0, y0, x1, y1 := span(c, Rect{b.x - 1, b.y - 1, b.w + 2, b.h + 2})
	col := premultiply(color, opacity)
	for y in y0 ..< y1 do for x in x0 ..< x1 {
		px, py := f32(x) + 0.5, f32(y) + 0.5
		cov := polygon_coverage(edges, evenodd, local(c, px, py), ramp_of(c.inv)) * clip_mask(c, px, py)
		if cov > 0 do blend(&c.pixels[y * c.w + x], col, cov)
	}
}

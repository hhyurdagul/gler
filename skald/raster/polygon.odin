package skald_raster

import "core:math"

// Coverage of the region bounded by `edges` (x0, y0, x1, y1 each, closed
// contours) at point `p` (local units, `k` px per unit): inside by the
// nonzero or even-odd rule, ramped over one pixel by the distance to the
// nearest edge (as boxes' edges are).
polygon_coverage :: proc(edges: [][4]f32, evenodd: bool, p: [2]f32, k: f32) -> f32 {
	winding := 0
	dmin := max(f32)
	for e in edges {
		a, b := [2]f32{e[0], e[1]}, [2]f32{e[2], e[3]}
		ab := b - a
		l := ab.x * ab.x + ab.y * ab.y
		t: f32 = 0
		if l > 0 do t = clamp(((p.x - a.x) * ab.x + (p.y - a.y) * ab.y) / l, 0, 1)
		q := p - (a + ab * t)
		dmin = min(dmin, math.sqrt(q.x * q.x + q.y * q.y))
		cross := ab.x * (p.y - a.y) - ab.y * (p.x - a.x)
		if a.y <= p.y {
			if b.y > p.y && cross > 0 do winding += 1
		} else if b.y <= p.y && cross < 0 {
			winding -= 1
		}
	}
	inside := winding & 1 != 0 if evenodd else winding != 0
	d := dmin * k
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
		cov := polygon_coverage(edges, evenodd, local(c, px, py), c.k) * clip_mask(c, px, py)
		if cov > 0 do blend(&c.pixels[y * c.w + x], col, cov)
	}
}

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

// Regions bounded by edges that may overlap (an SVG path whose subpaths
// overlap, a stroke made of pieces): coverage as polygon_coverage gives it
// (a one-px ramp by the distance to the nearest edge), but measured to the
// region's outline only: the parts of edges with the inside on one side
// and the outside on the other. An edge inside the region (where contours
// overlap, by the nonzero rule) leaves no seam. For contours that do not
// overlap it is polygon_coverage itself.

// How far past an edge (px) the far side is looked at.
@(private)
REGION_EPS :: 1e-3

// Where a point is measured from, off the point by a fraction of a px:
// edges that pass through pixel centers (x.5 coordinates, common) would
// leave the side the center is on undecided.
@(private)
REGION_NUDGE :: [2]f32{1.0 / 4093, 1.0 / 6421}

// The most edges within half a px of a pixel that region_mask crosses one
// by one; past it (a pixel's worth of tangled edges) each edge's side
// alone says whether the region is on both its sides.
@(private)
REGION_NEAR_MAX :: 32

@(private)
inside_rule :: #force_inline proc(w: int, evenodd: bool) -> bool {
	return w & 1 != 0 if evenodd else w != 0
}

// The winding number of `edges` at `p` (as polygon_coverage counts it).
@(private)
winding_at :: proc(edges: [][4]f32, p: [2]f32) -> int {
	w := 0
	for e in edges {
		cross := (e[2] - e[0]) * (p.y - e[1]) - (e[3] - e[1]) * (p.x - e[0])
		if e[1] <= p.y {
			if e[3] > p.y && cross > 0 do w += 1
		} else if e[3] <= p.y && cross < 0 {
			w -= 1
		}
	}
	return w
}

// The point of edge `e` nearest `p`, and its squared distance.
@(private)
nearest_on :: #force_inline proc(e: [4]f32, p: [2]f32) -> (x: [2]f32, d2: f32) {
	ab := [2]f32{e[2] - e[0], e[3] - e[1]}
	l := ab.x * ab.x + ab.y * ab.y
	t: f32 = 0
	if l > 0 do t = clamp(((p.x - e[0]) * ab.x + (p.y - e[1]) * ab.y) / l, 0, 1)
	x = [2]f32{e[0], e[1]} + ab * t
	q := p - x
	return x, q.x * q.x + q.y * q.y
}

// Just past `x` (an edge's point nearest `p`), away from `p`: where the
// other side of the edge is looked at.
@(private)
far_side :: #force_inline proc(p, x: [2]f32, d2: f32) -> [2]f32 {
	return x + (x - p) * (REGION_EPS / math.sqrt(d2))
}

// Coverage of the region bounded by `edges` (closed contours, canvas px) at
// point `p`: inside by the nonzero or even-odd rule, ramped over one px by
// the distance to the region's outline (above).
region_coverage :: proc(edges: [][4]f32, evenodd: bool, point: [2]f32) -> f32 {
	p := point + REGION_NUDGE
	in_p := inside_rule(winding_at(edges, p), evenodd)
	dmin := max(f32)
	for e in edges {
		x, d2 := nearest_on(e, p)
		if d2 >= dmin || d2 >= 0.25 do continue // past half a px the ramp is flat
		if d2 > 0 && inside_rule(winding_at(edges, far_side(p, x, d2)), evenodd) == in_p do continue
		dmin = d2
	}
	d := math.sqrt(dmin)
	return clamp(0.5 + d, 0, 1) if in_p else clamp(0.5 - d, 0, 1)
}

// region_coverage at each pixel center of `bounds` (x0, y0, x1, y1) into
// `out` (`stride` to a row: out[y * stride + x] is pixel x, y), in time
// that grows with the pixels and the edges near each, not their product: a
// row takes its winding numbers from where the edges cross its center line
// (a running sum, no sort); a pixel looks only at the edges within half a
// px of it, and finds the winding past one from those it crosses on the
// way there.
region_mask :: proc(edges: [][4]f32, evenodd: bool, out: []f32, stride: int, bounds: [4]int) {
	x0, y0, x1, y1 := bounds[0], bounds[1], bounds[2], bounds[3]
	if x1 <= x0 || y1 <= y0 do return
	n := x1 - x0
	EPS :: 2 * REGION_EPS // a margin past what a pixel's far sides reach
	winding := make([]int, n + 1, context.temp_allocator)
	// Edges by the first row they reach (counting, no sort), then a list
	// of those that reach the row at hand.
	rows := y1 - y0
	first_row :: proc(e: [4]f32, y0, rows: int) -> int {
		return clamp(px_ceil(min(e[1], e[3]) - 1 - EPS) - y0, 0, rows)
	}
	starts := make([]i32, rows + 2, context.temp_allocator)
	for e in edges do starts[first_row(e, y0, rows) + 1] += 1
	for r in 1 ..< len(starts) do starts[r] += starts[r - 1]
	order := make([]i32, len(edges), context.temp_allocator)
	fill := make([]i32, rows + 1, context.temp_allocator)
	copy(fill, starts[:rows + 1])
	for e, k in edges {
		r := first_row(e, y0, rows)
		order[fill[r]] = i32(k)
		fill[r] += 1
	}
	active := make([dynamic]i32, 0, 64, context.temp_allocator)
	// The edges near each pixel of the row: (pixel, edge) pairs, then by
	// pixel (counting).
	pairs := make([dynamic][2]i32, 0, 256, context.temp_allocator)
	near := make([dynamic]i32, 0, 256, context.temp_allocator)
	at := make([]i32, n + 1, context.temp_allocator)
	for y in y0 ..< y1 {
		fy := f32(y)
		r := y - y0
		for k in order[starts[r]:starts[r + 1]] do append(&active, k)
		// Keep the edges that reach this row (within half a px of its
		// center line, and a little more) and drop those that end above.
		kept := 0
		for k in active do if max(edges[k][1], edges[k][3]) >= fy - EPS {
			active[kept] = k
			kept += 1
		}
		resize(&active, kept)
		line := out[y * stride:]
		if len(active) == 0 {
			for x in x0 ..< x1 do line[x] = 0
			continue
		}
		// Winding numbers: an edge crossing the center line at xc counts
		// (+1 down the page, -1 up) for the centers left of xc.
		py := fy + 0.5 + REGION_NUDGE.y
		for &w in winding do w = 0
		for k in active {
			e := edges[k]
			up := e[1] <= py && e[3] > py
			if !up && !(e[3] <= py && e[1] > py) do continue
			xc := e[0] + (py - e[1]) * (e[2] - e[0]) / (e[3] - e[1])
			end := clamp(px_ceil(xc - 0.5 - REGION_NUDGE.x), x0, x1) - x0
			d := 1 if up else -1
			winding[0] += d
			winding[end] -= d
		}
		for x in 1 ..< n do winding[x] += winding[x - 1]
		// Each edge near the pixels it comes within half a px of (its
		// part within the row's reach, and their centers within half a px
		// of its x span).
		clear(&pairs)
		for &c in at do c = 0
		for k in active {
			e := edges[k]
			xa, xb := e[0], e[2]
			if dy := e[3] - e[1]; dy != 0 {
				ta := clamp((fy - EPS - e[1]) / dy, 0, 1)
				tb := clamp((fy + 1 + EPS - e[1]) / dy, 0, 1)
				xa, xb = e[0] + (e[2] - e[0]) * ta, e[0] + (e[2] - e[0]) * tb
			}
			lo := max(px_ceil(min(xa, xb) - 1 - EPS), x0)
			hi := min(px_floor(max(xa, xb) + EPS), x1 - 1)
			for x in lo ..= hi {
				append(&pairs, [2]i32{i32(x - x0), k})
				at[x - x0 + 1] += 1
			}
		}
		for x in 1 ..= n do at[x] += at[x - 1]
		resize(&near, len(pairs))
		for pr in pairs {
			near[at[pr[0]]] = pr[1]
			at[pr[0]] += 1
		}
		// (`at` now holds each pixel's end: its start is the one before.)
		for x in x0 ..< x1 {
			i := x - x0
			w := winding[i]
			in_p := inside_rule(w, evenodd)
			list := near[at[i - 1] if i > 0 else 0:at[i]]
			p := [2]f32{f32(x) + 0.5 + REGION_NUDGE.x, py}
			dmin := max(f32)
			for k in list {
				xp, d2 := nearest_on(edges[k], p)
				if d2 >= dmin || d2 >= 0.25 do continue
				if len(list) > REGION_NEAR_MAX {
					// Too many edges this near to cross each: the side of the
					// edge's line p is on says which way the winding goes.
					e := edges[k]
					cross := (e[2] - e[0]) * (p.y - e[1]) - (e[3] - e[1]) * (p.x - e[0])
					if cross != 0 && inside_rule(w - 1 if cross > 0 else w + 1, evenodd) == in_p do continue
				} else if d2 > 0 {
					// The winding past the edge: p's, and the edges crossed
					// on the way (all near p).
					q := far_side(p, xp, d2)
					wq := w
					for f in list do wq += crossing(edges[f], p, q)
					if inside_rule(wq, evenodd) == in_p do continue
				}
				dmin = d2
			}
			d := math.sqrt(dmin)
			line[x] = clamp(0.5 + d, 0, 1) if in_p else clamp(0.5 - d, 0, 1)
		}
	}
}

// How the winding number changes from `p` to `q` across edge `e`: +1 into
// its left (where cross > 0), -1 out of it, 0 when the segment does not
// cross it (an end on the segment counts on one side only, so a contour
// through it counts once).
@(private)
crossing :: #force_inline proc(e: [4]f32, p, q: [2]f32) -> int {
	pq := q - p
	sa := pq.x * (e[1] - p.y) - pq.y * (e[0] - p.x)
	sb := pq.x * (e[3] - p.y) - pq.y * (e[2] - p.x)
	if (sa >= 0) == (sb >= 0) do return 0
	ab := [2]f32{e[2] - e[0], e[3] - e[1]}
	cp := ab.x * (p.y - e[1]) - ab.y * (p.x - e[0])
	cq := ab.x * (q.y - e[1]) - ab.y * (q.x - e[0])
	if cp < 0 && cq > 0 do return 1
	if cp > 0 && cq < 0 do return -1
	return 0
}

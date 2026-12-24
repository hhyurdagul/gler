package skald_raster

import "base:runtime"
import "core:math"

// Coverage of the region bounded by `edges` (x0, y0, x1, y1 each, closed
// contours) at point `p` (local units, under ramp `m`): inside by the
// nonzero or even-odd rule, ramped over one pixel by the distance in canvas
// px (the edges and the point mapped there, so the distance is exact under
// any transform) to the region's outline: the nearest edge that has the
// inside on one side and the outside on the other where it comes nearest
// (`separates`). An edge with the region on both its sides (where contours
// overlap: a path's subpaths by the nonzero rule, a polygon crossing
// itself, a stroke's pieces) leaves no seam; for contours that do not
// overlap every edge is on the outline, so the ramp is by the nearest
// edge. ui.wgsl computes the same.
polygon_coverage :: proc(edges: [][4]f32, evenodd: bool, p: [2]f32, m: Ramp) -> f32 {
	// The local → px linear map: m's inverse.
	det := m[0] * m[3] - m[1] * m[2]
	if det == 0 do return 0
	a := Ramp{m[3] / det, -m[1] / det, -m[2] / det, m[0] / det}
	to_px :: #force_inline proc(a: Ramp, v: [2]f32) -> [2]f32 {
		return {a[0] * v.x + a[2] * v.y, a[1] * v.x + a[3] * v.y}
	}
	inside := inside_rule(winding_at(edges, p), evenodd)
	dmin := max(f32)
	pp := to_px(a, p)
	for e in edges {
		pa := to_px(a, {e[0], e[1]})
		ab := to_px(a, {e[2], e[3]}) - pa
		l := ab.x * ab.x + ab.y * ab.y
		t: f32 = 0
		if l > 0 do t = clamp(((pp.x - pa.x) * ab.x + (pp.y - pa.y) * ab.y) / l, 0, 1)
		q := pp - (pa + ab * t)
		d2 := q.x * q.x + q.y * q.y
		// Past half a px the ramp is flat; a nearer edge was found already.
		if d2 >= dmin || d2 >= 0.25 do continue
		lo, hi := probes(e, t, ab, l, m)
		if inside_rule(winding_at(edges, lo), evenodd) == inside_rule(winding_at(edges, hi), evenodd) do continue
		dmin = d2
	}
	d := math.sqrt(dmin)
	return clamp(0.5 + d, 0, 1) if inside else clamp(0.5 - d, 0, 1)
}

// Whether an edge separates inside from outside where it comes nearest a
// point is read at two probes (local units): its point there (parameter
// `t`, kept 1/POLYGON_PROBE_ALONG px from its ends, where another edge
// meets it), 1/POLYGON_PROBE_ACROSS px to either side. `ab` is the edge in
// px, `l` its squared length, `m` the ramp (px → local). ui.wgsl takes the
// same.
POLYGON_PROBE_ALONG :: 32
POLYGON_PROBE_ACROSS :: 256

@(private)
probes :: #force_inline proc(e: [4]f32, t: f32, ab: [2]f32, l: f32, m: Ramp) -> (lo, hi: [2]f32) {
	if !(l > 0) do return {e[0], e[1]}, {e[0], e[1]} // a point: on no outline of its own
	k := math.sqrt(l)
	s := min(1 / (POLYGON_PROBE_ALONG * k), 0.5)
	ts := clamp(t, s, 1 - s)
	x := [2]f32{e[0] + (e[2] - e[0]) * ts, e[1] + (e[3] - e[1]) * ts}
	n := [2]f32{-ab.y, ab.x} / (POLYGON_PROBE_ACROSS * k)
	off := [2]f32{m[0] * n.x + m[2] * n.y, m[1] * n.x + m[3] * n.y}
	return x - off, x + off
}

@(private)
inside_rule :: #force_inline proc(w: int, evenodd: bool) -> bool {
	return w & 1 != 0 if evenodd else w != 0
}

// The winding number of `edges` at `p`: an edge crossing the horizontal
// through p (its lower end in, its upper out) right of p counts +1 going
// down the page, -1 going up.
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
	if x1 <= x0 || y1 <= y0 do return
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	// Their distances are in canvas px, under any transform; from the span's
	// corner, where the mask starts.
	moved := make([][4]f32, len(edges), context.temp_allocator)
	for e, k in edges {
		p, q := affine_apply(c.xf, e[0], e[1]), affine_apply(c.xf, e[2], e[3])
		moved[k] = {p.x - f32(x0), p.y - f32(y0), q.x - f32(x0), q.y - f32(y0)}
	}
	n := x1 - x0
	mask := make([]f32, n * (y1 - y0), context.temp_allocator)
	region_mask(moved, evenodd, mask, n, {0, 0, n, y1 - y0})
	col := premultiply(color, opacity)
	for y in y0 ..< y1 {
		row := c.pixels[px_at(c, x0, y):][:n]
		for cov, x in mask[(y - y0) * n:][:n] {
			if cov <= 0 do continue
			if m := cov * clip_mask(c, f32(x0 + x) + 0.5, f32(y) + 0.5); m > 0 do blend(&row[x], col, m)
		}
	}
}

// The most edges within half a px of a pixel that region_mask crosses one
// by one; past it (a pixel's worth of tangled edges) the side of each
// edge's line the pixel is on says what is past it.
@(private)
REGION_NEAR_MAX :: 32

// Where region_mask measures a pixel from: its center, off by a fraction of
// a px, so that no edge's end (x.5 coordinates are common) lies on the way
// to a probe.
@(private)
REGION_NUDGE :: [2]f32{1.0 / 4093, 1.0 / 6421}

// polygon_coverage (canvas px, no transform) at each pixel center of
// `bounds` (x0, y0, x1, y1) into `out` (`stride` to a row: out[y * stride +
// x] is pixel x, y), in time that grows with the pixels and the edges near
// each, not their product: a row takes its winding numbers from where the
// edges cross its center line (a running sum, no sort); a pixel looks only
// at the edges within half a px of it, and finds the winding at an edge's
// probes from those it crosses on the way there. The same coverage (to
// within REGION_NUDGE) but where more than REGION_NEAR_MAX edges come
// within half a px of a pixel.
region_mask :: proc(edges: [][4]f32, evenodd: bool, out: []f32, stride: int, bounds: [4]int) {
	x0, y0, x1, y1 := bounds[0], bounds[1], bounds[2], bounds[3]
	if x1 <= x0 || y1 <= y0 do return
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD() // (thousands of shapes in an SVG share its memory)
	n := x1 - x0
	EPS :: 1.0 / 16 // a margin past what a pixel's probes reach (half a px, and the probes' offsets)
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
				e := edges[k]
				ab := [2]f32{e[2] - e[0], e[3] - e[1]}
				l := ab.x * ab.x + ab.y * ab.y
				t: f32 = 0
				if l > 0 do t = clamp(((p.x - e[0]) * ab.x + (p.y - e[1]) * ab.y) / l, 0, 1)
				q := p - ([2]f32{e[0], e[1]} + ab * t)
				d2 := q.x * q.x + q.y * q.y
				if d2 >= dmin || d2 >= 0.25 do continue
				if len(list) > REGION_NEAR_MAX {
					// Too many edges this near to cross each: the side of the
					// edge's line p is on says which way the winding goes.
					cross := ab.x * (p.y - e[1]) - ab.y * (p.x - e[0])
					if cross != 0 && inside_rule(w - 1 if cross > 0 else w + 1, evenodd) == in_p do continue
				} else {
					// The winding at each probe: p's, and the edges crossed
					// on the way there (all near p).
					lo, hi := probes(e, t, ab, l, RAMP_NONE)
					wl, wh := w, w
					for f in list {
						wl += crossing(edges[f], p, lo)
						wh += crossing(edges[f], p, hi)
					}
					if inside_rule(wl, evenodd) == inside_rule(wh, evenodd) do continue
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
// through it counts once). A point on the edge's line is where winding_at
// puts it: just right of it, and below a level edge.
@(private)
crossing :: #force_inline proc(e: [4]f32, p, q: [2]f32) -> int {
	pq := q - p
	sa := pq.x * (e[1] - p.y) - pq.y * (e[0] - p.x)
	sb := pq.x * (e[3] - p.y) - pq.y * (e[2] - p.x)
	if (sa >= 0) == (sb >= 0) do return 0
	ab := [2]f32{e[2] - e[0], e[3] - e[1]}
	side :: #force_inline proc(c: f32, ab: [2]f32) -> f32 {
		if c != 0 do return c
		return -ab.y if ab.y != 0 else ab.x // nudged right, then down
	}
	cp := side(ab.x * (p.y - e[1]) - ab.y * (p.x - e[0]), ab)
	cq := side(ab.x * (q.y - e[1]) - ab.y * (q.x - e[0]), ab)
	if cp < 0 && cq > 0 do return 1
	if cp > 0 && cq < 0 do return -1
	return 0
}

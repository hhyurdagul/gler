package skald_raster

import "core:math"

// Paths: segments as SVG path data gives them (CSS path(), clip-path, a
// canvas's paths, SVG images), flattened into lines where they are drawn,
// by the device px they span there.

// A segment of a path: a line, a cubic curve (quadratic ones raised to
// cubic) or an elliptical arc (by its center: path_arc).
Path_Seg :: struct {
	kind: enum u8 {
		Line,
		Cubic,
		Arc,
	},
	p:    [4][2]f32, // line: from, to; cubic: its points; arc: from, to, its center, its radii
	arc:  [3]f32, // arc: its rotation, the angle it starts at and the angle it turns (radians)
}

// How far (device px) a flattened curve may stray from the curve: an arc
// of radius r takes a line per 2·acos(1 − PATH_TOLERANCE / r) of turn, a
// cubic the lines Wang's formula gives (its second differences); a curve
// takes at most PATH_MAX_LINES.
PATH_TOLERANCE :: 0.125
PATH_MAX_LINES :: 256

// An SVG elliptical arc from `a` to `b` as a segment by its center (the SVG
// implementation notes' endpoint to center conversion), a line when a
// radius is 0, nothing when the ends are the same point.
path_arc :: proc(out: ^[dynamic]Path_Seg, a, b: [2]f32, rx_in, ry_in, rotation: f32, large, sweep: bool) {
	if a == b do return
	if rx_in == 0 || ry_in == 0 {
		append(out, Path_Seg{kind = .Line, p = {a, b, {}, {}}})
		return
	}
	// In f64: the squares and products of coordinates up to MAX_LENGTH
	// overflow f32.
	phi := f64(rotation) * math.PI / 180
	cs, sn := math.cos(phi), math.sin(phi)
	h := [2]f64{f64(a.x - b.x) / 2, f64(a.y - b.y) / 2}
	x1 := cs * h.x + sn * h.y
	y1 := -sn * h.x + cs * h.y
	rx, ry := f64(rx_in), f64(ry_in)
	lambda := (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
	if lambda > 1 {
		rx *= math.sqrt(lambda)
		ry *= math.sqrt(lambda)
	}
	// The center offset's scale: sqrt(1 / lambda - 1) for the radii as scaled
	// (0 when they were just grown to fit).
	k := 0.0
	if lam := (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry); lam > 0 do k = math.sqrt(max(0, 1 / lam - 1))
	if large == sweep do k = -k
	cx1, cy1 := k * rx * y1 / ry, -k * ry * x1 / rx
	m := [2]f64{f64(a.x + b.x) / 2, f64(a.y + b.y) / 2}
	c := [2]f64{cs * cx1 - sn * cy1 + m.x, sn * cx1 + cs * cy1 + m.y}
	angle :: proc(u, v: [2]f64) -> f64 {
		return math.atan2(u.x * v.y - u.y * v.x, u.x * v.x + u.y * v.y)
	}
	u := [2]f64{(x1 - cx1) / rx, (y1 - cy1) / ry}
	w := [2]f64{(-x1 - cx1) / rx, (-y1 - cy1) / ry}
	t0 := angle({1, 0}, u)
	dt := angle(u, w)
	if !sweep && dt > 0 do dt -= 2 * math.PI
	if sweep && dt < 0 do dt += 2 * math.PI
	append(out, Path_Seg{kind = .Arc, p = {a, b, {f32(c.x), f32(c.y)}, {f32(rx), f32(ry)}}, arc = {f32(phi), f32(t0), f32(dt)}})
}

// Appends the points segment `s` is flattened into, after its first
// (s.p[0]), to `out`: its last is its end; a curve's stray at most `tol`
// from it (in the path's units: PATH_TOLERANCE over the device px a unit
// spans where it is drawn).
flatten_segment :: proc(out: ^[dynamic][2]f32, s: Path_Seg, tolerance: f32) {
	tol := tolerance if tolerance > 0 else PATH_TOLERANCE
	switch s.kind {
	case .Line:
		append(out, s.p[1])
	case .Cubic:
		// Wang's formula: n lines keep within tol of a cubic whose
		// second differences are at most d long when n² >= 3d / (4 tol).
		p0, p1, p2, p3 := s.p[0], s.p[1], s.p[2], s.p[3]
		d1, d2 := p0 - 2 * p1 + p2, p1 - 2 * p2 + p3
		d := math.sqrt(max(d1.x * d1.x + d1.y * d1.y, d2.x * d2.x + d2.y * d2.y))
		n := lines_for(math.sqrt(0.75 * d / tol))
		for k in 1 ..= n {
			t := f32(k) / f32(n)
			u := 1 - t
			append(out, u * u * u * p0 + 3 * u * u * t * p1 + 3 * u * t * t * p2 + t * t * t * p3 if k < n else p3)
		}
	case .Arc:
		// A chord of a turn of h strays r·(1 − cos(h / 2)) from a circle
		// of radius r: the larger radius bounds an ellipse's.
		b, c, rad := s.p[1], s.p[2], s.p[3]
		r := max(rad.x, rad.y)
		dt := f64(s.arc[2])
		// (In f64: in f32 the cosine of a radius past 2 million px is 1.)
		step := 2 * math.acos(max(1 - f64(tol) / f64(r), -1))
		n := lines_for(f32(abs(dt) / step) if step > 0 else PATH_MAX_LINES)
		cs, sn := math.cos(f64(s.arc[0])), math.sin(f64(s.arc[0]))
		for k in 1 ..= n {
			t := f64(s.arc[1]) + dt * f64(k) / f64(n)
			ex, ey := f64(rad.x) * math.cos(t), f64(rad.y) * math.sin(t)
			append(out, [2]f32{f32(cs * ex - sn * ey + f64(c.x)), f32(sn * ex + cs * ey + f64(c.y))} if k < n else b)
		}
	}
}

// The edges (x0, y0, x1, y1) of `path` moved by `at`, its curves flattened
// within `tolerance` (flatten_segment), temp-allocated. The same edges go to
// both renderers.
flatten_path :: proc(path: []Path_Seg, at: [2]f32, tolerance: f32) -> [][4]f32 {
	out := make([dynamic][4]f32, 0, len(path), context.temp_allocator)
	points := make([dynamic][2]f32, 0, 16, context.temp_allocator)
	for s in path {
		clear(&points)
		flatten_segment(&points, s, tolerance)
		prev := s.p[0]
		for p in points {
			if prev != p do append(&out, [4]f32{prev.x + at.x, prev.y + at.y, p.x + at.x, p.y + at.y})
			prev = p
		}
	}
	return out[:]
}

// The lines for a curve that needs `x` of them: at least 1, at most
// PATH_MAX_LINES (NaN: the most).
@(private)
lines_for :: proc(x: f32) -> int {
	if !(x < PATH_MAX_LINES) do return PATH_MAX_LINES
	return max(1, int(math.ceil(x)))
}

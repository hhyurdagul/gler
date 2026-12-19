package skald_raster

import "core:math"

// A 2D affine transform: (x, y) maps to (a*x + c*y + e, b*x + d*y + f).
Affine :: struct {
	a, b, c, d, e, f: f32,
}

IDENTITY :: Affine{1, 0, 0, 1, 0, 0}

// m ∘ n: n first, then m.
affine_mul :: proc(m, n: Affine) -> Affine {
	return {
		m.a * n.a + m.c * n.b,
		m.b * n.a + m.d * n.b,
		m.a * n.c + m.c * n.d,
		m.b * n.c + m.d * n.d,
		m.a * n.e + m.c * n.f + m.e,
		m.b * n.e + m.d * n.f + m.f,
	}
}

affine_apply :: #force_inline proc(m: Affine, x, y: f32) -> [2]f32 {
	return {m.a * x + m.c * y + m.e, m.b * x + m.d * y + m.f}
}

// The inverse; ok = false for a singular transform (it draws nothing).
affine_invert :: proc(m: Affine) -> (inv: Affine, ok: bool) {
	det := m.a * m.d - m.b * m.c
	if abs(det) < 1e-12 do return {}, false
	k := 1 / det
	return {
		m.d * k,
		-m.b * k,
		-m.c * k,
		m.a * k,
		(m.c * m.f - m.d * m.e) * k,
		(m.b * m.e - m.a * m.f) * k,
	}, true
}

affine_translate :: proc(x, y: f32) -> Affine {
	return {1, 0, 0, 1, x, y}
}

// Axis-aligned bounds of `r` transformed by `m`.
affine_bounds :: proc(m: Affine, r: Rect) -> Rect {
	if m == IDENTITY do return r
	p := [4][2]f32{affine_apply(m, r.x, r.y), affine_apply(m, r.x + r.w, r.y), affine_apply(m, r.x, r.y + r.h), affine_apply(m, r.x + r.w, r.y + r.h)}
	x0, y0, x1, y1 := p[0].x, p[0].y, p[0].x, p[0].y
	for q in p[1:] {
		x0, y0 = min(x0, q.x), min(y0, q.y)
		x1, y1 = max(x1, q.x), max(y1, q.y)
	}
	return {x0, y0, x1 - x0, y1 - y0}
}

// Whether `m` only scales and translates (keeps rects axis-aligned).
affine_axis_aligned :: proc(m: Affine) -> bool {
	return m.b == 0 && m.c == 0
}

// Canvas px per local unit (the anti-aliasing ramp is one canvas px wide).
affine_scale :: proc(m: Affine) -> f32 {
	return math.sqrt(abs(m.a * m.d - m.b * m.c))
}

// The most canvas px a local unit spans in any direction (the larger
// singular value of `m`'s linear part).
affine_stretch :: proc(m: Affine) -> f32 {
	s := m.a * m.a + m.b * m.b + m.c * m.c + m.d * m.d
	det := m.a * m.d - m.b * m.c
	return math.sqrt(0.5 * (s + math.sqrt(max(s * s - 4 * det * det, 0))))
}

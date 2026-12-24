package skald_raster

import "core:math"

// Borders whose sides differ in color or style. Sides meet on the lines
// from each outer corner to its inner corner, blended over a pixel; dashes
// and dots are fitted to each side's outer length, and the 3D styles use
// Blink's dark and lit faces (shaders/ui.wgsl, kind 7, computes the same).

// Whether a box's border is one solid color all round (fill_box's plain
// path).
uniform_border :: proc(b: Box) -> bool {
	for k in 1 ..< 4 do if b.border_colors[k] != b.border_colors[0] do return false
	for s in b.border_styles do if s != .Solid do return false
	return true
}

// A dash or dot pattern along a side: `count` dashes of `dash` every
// `period` (dots: round ones that wide); count 0 = solid.
Dash :: struct {
	dash, period, count: f32,
	round:               bool,
}

// Chromium's fit: dashes 2w long with w gaps (3w and 2w under 3px), dots w
// with w gaps, round from 4px; the gap stretches or shrinks so the side
// starts and ends on one. Two dashes shrink with their gap to fit; a side
// too short for them is solid, one too short for two dots has one.
dash_pattern :: proc(style: Line_Style, w, length: f32) -> Dash {
	dash, gap: f32
	#partial switch style {
	case .Dashed:
		dash, gap = 2 * w, w
		if w < 3 do dash, gap = 3 * w, 2 * w
	case .Dotted:
		dash, gap = w, w
	case:
		return {}
	}
	if w <= 0 do return {}
	if style == .Dashed {
		if length <= 2 * dash do return {}
		if length <= 2 * dash + gap {
			fit := length / (2 * dash + gap)
			return Dash{dash = dash * fit, period = (dash + gap) * fit, count = 2}
		}
	}
	round := style == .Dotted && w > 3
	if length < 2 * dash do return Dash{dash = dash, period = 2 * dash, count = 1, round = round}
	// The count whose gap is nearer to the wanted one.
	n := math.floor((length + gap) / (dash + gap))
	if less, more := length - n * dash, length - (n + 1) * dash; more >= 0 && (n < 2 || abs(less / (n - 1) - gap) >= abs(more / n - gap)) do n += 1
	return Dash{dash = dash, period = dash + (length - n * dash) / (n - 1), count = n, round = round}
}

// What fill_box needs per box for a border of differing sides.
Border_Sides :: struct {
	rect:    Rect,
	w:       [4]f32,
	styles:  [4]Line_Style,
	colors:  [4][2][4]f32, // premultiplied: the side's color (groove/ridge: outer half), inner half
	pattern: [4]Dash,
	shapes:  [3]Rect,      // double: the outer line's inner edge, the inner line's outer edge; groove/ridge: the middle
	radii:   [3]Radii,
}

border_sides :: proc(b: Box, g: Box_Geometry) -> Border_Sides {
	s := Border_Sides{rect = b.rect, w = b.border, styles = b.border_styles}
	thirds, rest, halves: [4]f32
	rounded := g.outer_radii != {}
	for k in 0 ..< 4 {
		w := b.border[k]
		thirds[k] = math.round(w / 3)
		rest[k] = w - thirds[k]
		// (An odd width's middle pixel is on the lower right: the inner line's
		// there, the outer's at the top and left; the inner's all around a
		// rounded box. As Chromium.)
		halves[k] = math.floor(w / 2) if rounded || k == 1 || k == 2 else math.ceil(w / 2)
		if s.styles[k] == .Double && w < 3 do s.styles[k] = .Solid
		if (s.styles[k] == .Groove || s.styles[k] == .Ridge) && w < 2 do s.styles[k] = .Solid
		length := b.rect.w if k % 2 == 0 else b.rect.h
		s.pattern[k] = dash_pattern(s.styles[k], w, length)
		c := b.border_colors[k]
		top_left := k == 0 || k == 3
		#partial switch s.styles[k] {
		case .Inset, .Outset:
			dark, lit := bevel(c)
			c = dark if top_left == (s.styles[k] == .Inset) else lit
			s.colors[k][0] = premultiply(c, b.opacity)
		case .Groove, .Ridge:
			dark, lit := bevel(c)
			outer_dark := top_left == (s.styles[k] == .Groove)
			s.colors[k][0] = premultiply(dark if outer_dark else lit, b.opacity)
			s.colors[k][1] = premultiply(lit if outer_dark else dark, b.opacity)
		case:
			s.colors[k][0] = premultiply(c, b.opacity)
		}
	}
	for d, j in ([3][4]f32{thirds, rest, halves}) {
		s.shapes[j] = inset_rect(b.rect, d)
		s.radii[j] = inset_radii(g.outer_radii, d)
	}
	return s
}

// The border's premultiplied color at local point p, times its coverage
// (edges ramped under `m`).
border_at :: proc(s: ^Border_Sides, p: [2]f32, m: Ramp, cov_out, cov_in: f32) -> [4]f32 {
	r := s.rect
	edge := [4]f32{p.y - r.y, r.x + r.w - p.x, r.y + r.h - p.y, p.x - r.x}
	// The side p is deepest in (relative to its width) wins; the runner-up
	// blends in across the corner line.
	a, b := -1, -1
	da, db := max(f32), max(f32)
	for i in 0 ..< 4 {
		if s.w[i] <= 0 do continue
		d := edge[i] / s.w[i]
		if d < da {
			b, db = a, da
			a, da = i, d
		} else if d < db {
			b, db = i, d
		}
	}
	if a < 0 do return {}
	col := side_paint(s, a, p, edge[a], m, cov_out, cov_in)
	if b >= 0 {
		// Across the corner line: (db - da) grows along g.
		g := side_depth[b] / s.w[b] - side_depth[a] / s.w[a]
		l := math.sqrt(g.x * g.x + g.y * g.y)
		t := 1 - ramp((db - da) / l, g / l, m) if l > 0 else 1
		if t < 1 do col = col * t + side_paint(s, b, p, edge[b], m, cov_out, cov_in) * (1 - t)
	}
	return col
}

// Each side's directions (local): inward (its depth grows) and along it,
// clockwise.
@(private, rodata)
side_depth := [4][2]f32{{0, 1}, {-1, 0}, {0, -1}, {1, 0}}
@(private, rodata)
side_along := [4][2]f32{{1, 0}, {0, 1}, {-1, 0}, {0, -1}}

// Side i's color at p, `depth` px in from its outer edge.
@(private)
side_paint :: proc(s: ^Border_Sides, i: int, p: [2]f32, depth: f32, m: Ramp, cov_out, cov_in: f32) -> [4]f32 {
	ring := max(cov_out - cov_in, 0)
	c := s.colors[i]
	switch s.styles[i] {
	case .Solid, .Inset, .Outset:
		return c[0] * ring
	case .Double:
		c1 := min(coverage_m(s.shapes[0], s.radii[0], p.x, p.y, m), cov_out)
		c2 := min(coverage_m(s.shapes[1], s.radii[1], p.x, p.y, m), cov_out)
		return c[0] * (cov_out - c1 + max(c2 - cov_in, 0))
	case .Groove, .Ridge:
		mid := clamp(coverage_m(s.shapes[2], s.radii[2], p.x, p.y, m), cov_in, cov_out)
		return c[0] * (cov_out - mid) + c[1] * (mid - cov_in)
	case .Dashed, .Dotted:
		pt := s.pattern[i]
		if pt.count == 0 do return c[0] * ring
		r := s.rect
		u: f32 // along the side, clockwise
		switch i {
		case 0: u = p.x - r.x
		case 1: u = p.y - r.y
		case 2: u = r.x + r.w - p.x
		case:   u = r.y + r.h - p.y
		}
		if pt.round {
			j := clamp(math.round((u - pt.dash / 2) / pt.period), 0, pt.count - 1)
			du, dd := u - pt.dash / 2 - j * pt.period, depth - s.w[i] / 2
			v := side_along[i] * du + side_depth[i] * dd // from the dot's center
			l := math.sqrt(v.x * v.x + v.y * v.y)
			return c[0] * (ramp(l - pt.dash / 2, v / l if l > 0 else side_along[i], m) * cov_out)
		}
		at := u - math.floor(u / pt.period) * pt.period
		sd := -min(at, pt.dash - at) if at < pt.dash else min(at - pt.dash, pt.period - at)
		return c[0] * (ring * ramp(sd, side_along[i], m))
	}
	return {}
}

// The dark and lit faces of groove, ridge, inset and outset, as Blink
// computes them: very dark colors lighten for both, very light ones keep
// their lit face.
bevel :: proc(c: [4]u8) -> (dark, lit: [4]u8) {
	l := luminance(c)
	if l <= luminance({0x20, 0x20, 0x20, 255}) {
		dark = lighten(c)
		return dark, lighten(dark)
	}
	return darken(c), c if l > luminance({0xeb, 0xeb, 0xeb, 255}) else lighten(c)
}

// Blink's Color::Light and Color::Dark.
@(private)
BEVEL_SCALE :: f32(255.99998)

lighten :: proc(c: [4]u8) -> [4]u8 {
	if c.rgb == 0 do return {0x54, 0x54, 0x54, c[3]}
	r, g, b := f32(c[0]) / 255, f32(c[1]) / 255, f32(c[2]) / 255
	v := max(r, g, b)
	m := min(1, v + 0.33) / v
	return {u8(m * r * BEVEL_SCALE), u8(m * g * BEVEL_SCALE), u8(m * b * BEVEL_SCALE), c[3]}
}

darken :: proc(c: [4]u8) -> [4]u8 {
	if c.rgb == 0 do return {0xab, 0xab, 0xab, c[3]}
	r, g, b := f32(c[0]) / 255, f32(c[1]) / 255, f32(c[2]) / 255
	v := max(r, g, b)
	m := max(0, (v - 0.33) / v)
	return {u8(m * r * BEVEL_SCALE), u8(m * g * BEVEL_SCALE), u8(m * b * BEVEL_SCALE), c[3]}
}

// Relative luminance of an sRGB color.
luminance :: proc(c: [4]u8) -> f32 {
	lin :: proc(v: u8) -> f32 {
		x := f32(v) / 255
		return x / 12.92 if x <= 0.04045 else math.pow((x + 0.055) / 1.055, 2.4)
	}
	return 0.2126 * lin(c[0]) + 0.7152 * lin(c[1]) + 0.0722 * lin(c[2])
}

package skald_raster

import "core:math"

// Gradients (CSS background images). The GPU shader computes the same t
// and colors (one quad per gradient, its stops in the frame's data).

Gradient_Kind :: enum u8 {
	Linear,
	Radial,
	Conic,
}

// A resolved stop: premultiplied color (0..1), position along the line.
Gradient_Stop :: struct {
	color: [4]f32,
	pos:   f32,
}

// A gradient filling one tile (repeated on `repeat` axes) inside the rounded
// box `area`. Geometry is relative to the tile's top-left: linear (cx, cy,
// dx, dy): t = dot(q - c, d) + 0.5; radial (cx, cy, 1/rx, 1/ry):
// t = |(q - c) * (1/r)|; conic (cx, cy, from in turns, 0): t = the turn
// clockwise from the top, less `from`.
Gradient :: struct {
	area:      Rect,
	radii:     Radii,
	tile:      Rect,
	repeat:    [2]bool,
	kind:      Gradient_Kind,
	geom:      [4]f32,
	stops:     []Gradient_Stop,
	repeating: bool,
	opacity:   f32,
}

// t at tile point q.
gradient_t :: proc(kind: Gradient_Kind, geom: [4]f32, q: [2]f32) -> f32 {
	d := q - [2]f32{geom[0], geom[1]}
	switch kind {
	case .Linear:
		return d.x * geom[2] + d.y * geom[3] + 0.5
	case .Radial:
		x, y := d.x * geom[2], d.y * geom[3]
		return math.sqrt(x * x + y * y)
	case .Conic:
		// At the center there is no angle (atan2(0, 0) is not defined in
		// WGSL): the start's, as the shader takes it.
		turn := -geom[2] if d == {} else math.atan2(d.x, -d.y) / (2 * f32(math.PI)) - geom[2]
		return turn - math.floor(turn)
	}
	return 0
}

// The color at `t`: stops interpolated, clamped at the ends; a repeating
// gradient first wraps t into its first..last stop span.
gradient_color :: proc(stops: []Gradient_Stop, t: f32, repeating: bool) -> [4]f32 {
	t := t
	first, period := stops[0].pos, stops[len(stops) - 1].pos - stops[0].pos
	if repeating && period > 1e-6 do t = first + (t - first) - math.floor((t - first) / period) * period
	if t < stops[0].pos do return stops[0].color
	for k in 1 ..< len(stops) {
		if t < stops[k].pos {
			a, b := stops[k - 1], stops[k]
			return a.color + (b.color - a.color) * ((t - a.pos) / (b.pos - a.pos))
		}
	}
	return stops[len(stops) - 1].color
}

fill_gradient :: proc(c: ^Canvas, g: Gradient) {
	if len(g.stops) < 2 || g.opacity <= 0 || c.singular || g.tile.w <= 0 || g.tile.h <= 0 do return
	radii := clamp_radii(g.radii, g.area.w, g.area.h)
	// The tile clips on axes that do not repeat.
	tb := g.tile
	e := tile_reach(c.k)
	if g.repeat.x do tb.x, tb.w = g.area.x - e, g.area.w + 2 * e
	if g.repeat.y do tb.y, tb.h = g.area.y - e, g.area.h + 2 * e
	x0, y0, x1, y1 := span(c, g.area)
	for y in y0 ..< y1 {
		py := f32(y) + 0.5
		for x in x0 ..< x1 {
			px := f32(x) + 0.5
			p := local(c, px, py)
			cov := coverage_k(g.area, radii, p.x, p.y, c.k) * coverage_k(tb, {}, p.x, p.y, c.k)
			if cov <= 0 do continue
			q := p - [2]f32{g.tile.x, g.tile.y}
			if g.repeat.x do q.x -= math.floor(q.x / g.tile.w) * g.tile.w
			if g.repeat.y do q.y -= math.floor(q.y / g.tile.h) * g.tile.h
			col := gradient_color(g.stops, gradient_t(g.kind, g.geom, q), g.repeating) * g.opacity
			if col[3] > 0 do blend(&c.pixels[y * c.w + x], col, cov * clip_mask(c, px, py))
		}
	}
}

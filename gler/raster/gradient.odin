package gler_raster

import "core:math"
import "core:math/linalg"

// Gradients (CSS background images). The GPU shader computes the same t
// and colors (one quad per gradient, its stops in the frame's data).

Gradient_Kind :: enum u8 {
	Linear,
	Radial,
	Conic,
}

// The color space a gradient's stops interpolate in (CSS Color 4 §12, CSS
// Images 4 `in <space>`). Stops hold their colors in it, premultiplied by
// their alpha but for a hue: sRGB, linear sRGB, Display P3 (gamma-encoded,
// 0..1), XYZ, Lab (lightness 0..100), LCH (lightness, chroma, hue in
// degrees), Oklab (lightness 0..1), OkLCh, HSL (hue, saturation,
// lightness 0..1), HWB (hue, whiteness, blackness).
Gradient_Space :: enum u8 {
	Srgb,
	Srgb_Linear,
	Display_P3,
	Xyz_D65,
	Xyz_D50,
	Lab,
	Lch,
	Oklab,
	Oklch,
	Hsl,
	Hwb,
}

// A resolved stop: its color in the gradient's space (0..1 premultiplied
// sRGB in Srgb; Gradient_Space), position along the line.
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
	space:     Gradient_Space,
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

// A color interpolated in `space` (as gradient_color gives it) as
// premultiplied sRGB: unpremultiplied (but for the hue), converted, clipped
// to sRGB's gamut channel by channel, premultiplied again. The shader's
// gradient_srgb is the same.
gradient_srgb :: proc(space: Gradient_Space, c: [4]f32) -> [4]f32 {
	if space == .Srgb do return c
	a := c[3]
	if a <= 0 do return {}
	hue := 2 if space == .Lch || space == .Oklch else 0 if space == .Hsl || space == .Hwb else -1
	v: [3]f32
	for k in 0 ..< 3 do v[k] = c[k] if k == hue else c[k] / a
	row :: #force_inline proc(m: [3][3]f32, v: [3]f32) -> [3]f32 {
		return {m[0][0] * v[0] + m[0][1] * v[1] + m[0][2] * v[2], m[1][0] * v[0] + m[1][1] * v[1] + m[1][2] * v[2], m[2][0] * v[0] + m[2][1] * v[1] + m[2][2] * v[2]}
	}
	polar :: #force_inline proc(v: [3]f32) -> [3]f32 {
		r := v[2] * (math.PI / 180)
		return {v[0], v[1] * math.cos(r), v[1] * math.sin(r)}
	}
	lab_linear :: proc(lab: [3]f32) -> [3]f32 {
		f1 := (lab[0] + 16) / 116
		f0 := lab[1] / 500 + f1
		f2 := f1 - lab[2] / 200
		cube :: #force_inline proc(f: f32) -> f32 {
			return f * f * f if f * f * f > LAB_EPSILON else (116 * f - 16) / LAB_KAPPA
		}
		y := f1 * f1 * f1 if lab[0] > 8 else lab[0] / LAB_KAPPA
		return row(XYZ_D50_TO_LINEAR, {cube(f0) * D50_WHITE.x, y, cube(f2) * D50_WHITE.z})
	}
	oklab_linear :: proc(lab: [3]f32) -> [3]f32 {
		lms := row(OKLAB_TO_LMS, lab)
		return row(LMS_TO_LINEAR, lms * lms * lms)
	}
	rgb: [3]f32
	linear := true // rgb is linear light (encoded below), else gamma-encoded
	switch space {
	case .Srgb:        rgb, linear = v, false
	case .Srgb_Linear: rgb = v
	case .Display_P3:  rgb = row(P3_TO_LINEAR, {srgb_decode(v[0]), srgb_decode(v[1]), srgb_decode(v[2])})
	case .Xyz_D65:     rgb = row(XYZ_D65_TO_LINEAR, v)
	case .Xyz_D50:     rgb = row(XYZ_D50_TO_LINEAR, v)
	case .Lab:         rgb = lab_linear(v)
	case .Lch:         rgb = lab_linear(polar(v))
	case .Oklab:       rgb = oklab_linear(v)
	case .Oklch:       rgb = oklab_linear(polar(v))
	case .Hsl:         rgb, linear = hsl_rgb(v[0], v[1], v[2]), false
	case .Hwb:
		linear = false
		w, b := v[1], v[2]
		if w + b >= 1 {
			g := w / (w + b)
			rgb = {g, g, g}
		} else {
			rgb = hsl_rgb(v[0], 1, 0.5) * (1 - w - b) + w
		}
	}
	out: [4]f32
	for k in 0 ..< 3 {
		x := clamp(rgb[k], 0, 1)
		if linear do x = 12.92 * x if x <= 0.0031308 else 1.055 * math.pow(x, 1 / 2.4) - 0.055
		out[k] = x * a
	}
	out[3] = a
	return out
}

// The sRGB transfer function's inverse (encoded to linear light), for 0..1.
@(private)
srgb_decode :: #force_inline proc(x: f32) -> f32 {
	return x / 12.92 if x <= 0.04045 else math.pow((max(x, 0) + 0.055) / 1.055, 2.4)
}

// CSS Color 4's hsl to rgb (gamma-encoded), any hue.
@(private)
hsl_rgb :: proc(hue, s, l: f32) -> [3]f32 {
	h := hue - 360 * math.floor(hue / 360)
	f :: #force_inline proc(n, h, s, l: f32) -> f32 {
		k := n + h / 30
		k -= 12 * math.floor(k / 12)
		return l - s * min(l, 1 - l) * max(-1, min(k - 3, 9 - k, 1))
	}
	return {f(0, h, s, l), f(8, h, s, l), f(4, h, s, l)}
}

// Color 4's conversions, composed (gler/color.odin has their parts).
@(private)
XYZ_D65_TO_LINEAR :: [3][3]f32{{3.24096994, -1.53738318, -0.49861076}, {-0.969243636, 1.8759675, 0.0415550574}, {0.0556300797, -0.203976959, 1.05697151}}
@(private)
XYZ_D50_TO_LINEAR :: [3][3]f32{{3.13413585, -1.617386, -0.490662218}, {-0.978795477, 1.91625438, 0.0334428734}, {0.0719553926, -0.22897676, 1.40538604}}
@(private)
P3_TO_LINEAR :: [3][3]f32{{1.22494018, -0.224940176, 0}, {-0.0420569547, 1.04205695, 0}, {-0.0196375546, -0.0786360456, 1.0982736}}
@(private)
OKLAB_TO_LMS :: [3][3]f32{{1, 0.396337777, 0.215803757}, {1, -0.105561346, -0.0638541728}, {1, -0.0894841775, -1.29148555}}
@(private)
LMS_TO_LINEAR :: [3][3]f32{{4.07674164, -3.30771154, 0.230969903}, {-1.26843797, 2.60975735, -0.341319376}, {-0.00419607614, -0.703418618, 1.70761469}}
@(private)
D50_WHITE :: [3]f32{0.964295676, 1, 0.825104603}
@(private)
LAB_KAPPA :: 24389.0 / 27.0
@(private)
LAB_EPSILON :: 216.0 / 24389.0

// What a gradient's colors are moved by at canvas px (x, y) before they are
// rounded to 8 bits, less than half a step either way: a slow gradient (a dark
// window's background) is a mix of two colors where it would be bands of one.
// Skia's 8x8 pattern, as Chromium draws gradients; a color that is a whole
// step stays it. The shader's `dither` is the same.
@(private)
dither :: #force_inline proc(x, y: int) -> f32 {
	v := x ~ y
	m := (v & 1) << 5 | (x & 1) << 4 | (v & 2) << 2 | (x & 2) << 1 | (v & 4) >> 1 | (x & 4) >> 2
	return (f32(m) / 64 - 63.0 / 128) / 255
}

fill_gradient :: proc(c: ^Canvas, g: Gradient) {
	if len(g.stops) < 2 || g.opacity <= 0 || c.singular || g.tile.w <= 0 || g.tile.h <= 0 do return
	m := ramp_of(c.inv)
	tb := pattern_box(g.tile, g.area, g.repeat, m)
	// A tile that does not repeat covers nothing outside it.
	left, top := max(g.area.x, tb.x), max(g.area.y, tb.y)
	x0, y0, x1, y1 := span(c, {left, top, max(min(g.area.x + g.area.w, tb.x + tb.w) - left, 0), max(min(g.area.y + g.area.h, tb.y + tb.h) - top, 0)})
	for y in y0 ..< y1 {
		py := f32(y) + 0.5
		for x in x0 ..< x1 {
			px := f32(x) + 0.5
			p := local(c, px, py)
			cov := coverage_m(g.area, g.radii, p.x, p.y, m) * coverage_m(tb, {}, p.x, p.y, m)
			if cov <= 0 do continue
			q := tile_point(p, g.tile, g.area, g.repeat)
			col := gradient_srgb(g.space, gradient_color(g.stops, gradient_t(g.kind, g.geom, q), g.repeating)) * g.opacity
			if col[3] > 0 do col.rgb = linalg.clamp(col.rgb + dither(x, y), 0, col[3])
			if col[3] > 0 do blend(&c.pixels[px_at(c, x, y)], col, cov * clip_mask(c, px, py))
		}
	}
}

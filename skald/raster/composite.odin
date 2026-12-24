package skald_raster

import "core:math"

// How a group's colors mix with what is under it (CSS mix-blend-mode; the
// formulas of Compositing and Blending Level 1, plus-lighter of Level 2).
// The Mask_ modes are mask-composite's Porter-Duff operators between mask
// layers (subtract: source-out, intersect: source-in, exclude: xor); they
// change the backdrop where the source is transparent too.
Blend_Mode :: enum u8 {
	Normal,
	Multiply,
	Screen,
	Overlay,
	Darken,
	Lighten,
	Color_Dodge,
	Color_Burn,
	Hard_Light,
	Soft_Light,
	Difference,
	Exclusion,
	Hue,
	Saturation,
	Color,
	Luminosity,
	Plus_Lighter,
	Mask_Subtract,
	Mask_Intersect,
	Mask_Exclude,
}

// A mode that changes the backdrop where the source is transparent.
is_mask_op :: proc(m: Blend_Mode) -> bool {
	return m == .Mask_Subtract || m == .Mask_Intersect || m == .Mask_Exclude
}

// B(cb, cs) of a separable mode for one channel (0..1, not premultiplied).
@(private)
blend_channel :: proc(m: Blend_Mode, cb, cs: f32) -> f32 {
	#partial switch m {
	case .Multiply:
		return cb * cs
	case .Screen:
		return cb + cs - cb * cs
	case .Overlay:
		return blend_channel(.Hard_Light, cs, cb)
	case .Darken:
		return min(cb, cs)
	case .Lighten:
		return max(cb, cs)
	case .Color_Dodge:
		if cb <= 0 do return 0
		if cs >= 1 do return 1
		return min(1, cb / (1 - cs))
	case .Color_Burn:
		if cb >= 1 do return 1
		if cs <= 0 do return 0
		return 1 - min(1, (1 - cb) / cs)
	case .Hard_Light:
		if cs <= 0.5 do return cb * 2 * cs
		s := 2 * cs - 1
		return cb + s - cb * s
	case .Soft_Light:
		if cs <= 0.5 do return cb - (1 - 2 * cs) * cb * (1 - cb)
		d := ((16 * cb - 12) * cb + 4) * cb if cb <= 0.25 else math.sqrt(cb)
		return cb + (2 * cs - 1) * (d - cb)
	case .Difference:
		return abs(cb - cs)
	case .Exclusion:
		return cb + cs - 2 * cb * cs
	}
	return cs
}

@(private)
lum :: proc(c: [3]f32) -> f32 {
	return 0.3 * c.r + 0.59 * c.g + 0.11 * c.b
}

@(private)
set_lum :: proc(c: [3]f32, l: f32) -> [3]f32 {
	out := c + (l - lum(c))
	// Clip back into gamut, keeping the luminosity (a gray a rounding past
	// an end has no chroma to scale: it is that end).
	m := lum(out)
	n, x := min(out.r, out.g, out.b), max(out.r, out.g, out.b)
	if n < 0 do out = m + (out - m) * m / (m - n) if m != n else {}
	if x > 1 do out = m + (out - m) * (1 - m) / (x - m) if x != m else {1, 1, 1}
	return out
}

@(private)
sat :: proc(c: [3]f32) -> f32 {
	return max(c.r, c.g, c.b) - min(c.r, c.g, c.b)
}

@(private)
set_sat :: proc(c: [3]f32, s: f32) -> [3]f32 {
	n, x := min(c.r, c.g, c.b), max(c.r, c.g, c.b)
	if x <= n do return {}
	return (c - n) * s / (x - n)
}

// B(Cb, Cs) for any mode but normal and plus-lighter.
@(private)
blend_rgb :: proc(m: Blend_Mode, cb, cs: [3]f32) -> [3]f32 {
	#partial switch m {
	case .Hue:        return set_lum(set_sat(cs, sat(cb)), lum(cb))
	case .Saturation: return set_lum(set_sat(cb, sat(cs)), lum(cb))
	case .Color:      return set_lum(cs, lum(cb))
	case .Luminosity: return set_lum(cb, lum(cs))
	}
	return {blend_channel(m, cb.r, cs.r), blend_channel(m, cb.g, cs.g), blend_channel(m, cb.b, cs.b)}
}

// Source `s` composited over backdrop `b` (premultiplied, 0..1) with mode
// `m`: the blended color where both are present, each alone elsewhere.
blend_pixel :: proc(m: Blend_Mode, s, b: [4]f32) -> [4]f32 {
	#partial switch m {
	case .Normal:         return s + b * (1 - s.a)
	case .Plus_Lighter:   return {min(1, s.r + b.r), min(1, s.g + b.g), min(1, s.b + b.b), min(1, s.a + b.a)}
	case .Mask_Subtract:  return s * (1 - b.a)
	case .Mask_Intersect: return s * b.a
	case .Mask_Exclude:   return s * (1 - b.a) + b * (1 - s.a)
	}
	if s.a <= 0 do return b
	cs := s.rgb / s.a
	cb := b.rgb / b.a if b.a > 0 else [3]f32{}
	mixed := (1 - b.a) * cs + b.a * blend_rgb(m, cb, cs)
	rgb := s.a * mixed + (1 - s.a) * b.rgb
	return {rgb.r, rgb.g, rgb.b, s.a + b.a * (1 - s.a)}
}

// Composites the group pixels of `src` onto `dst`'s (both premultiplied, and
// holding the region) within `r` (x0, y0, x1, y1) at `opacity` with mode `m`.
composite_group :: proc(dst, src: ^Canvas, r: [4]int, opacity: f32, m: Blend_Mode) {
	mask_op := is_mask_op(m)
	for y in r[1] ..< r[3] {
		from := src.pixels[px_at(src, r[0], y):][:r[2] - r[0]]
		to := dst.pixels[px_at(dst, r[0], y):][:r[2] - r[0]]
		for sp, x in from {
			// Elsewhere a transparent source leaves the backdrop as it is.
			if sp.a == 0 && !mask_op do continue
			if sp.a == 255 && opacity == 1 && m == .Normal {
				to[x] = sp
				continue
			}
			s := [4]f32{f32(sp.r), f32(sp.g), f32(sp.b), f32(sp.a)} * (opacity / 255)
			dp := to[x]
			b := [4]f32{f32(dp.r), f32(dp.g), f32(dp.b), f32(dp.a)} / 255
			o := s + b * (1 - s.a) if m == .Normal else blend_pixel(m, s, b)
			to[x] = {u8(clamp(o.r, 0, 1) * 255 + 0.5), u8(clamp(o.g, 0, 1) * 255 + 0.5), u8(clamp(o.b, 0, 1) * 255 + 0.5), u8(clamp(o.a, 0, 1) * 255 + 0.5)}
		}
	}
}

// Multiplies the pixels of `layer` (premultiplied) within `r` (x0, y0, x1,
// y1) by how much the clip of `c` lets through at each: none outside its
// clip rect, its shaped clip's coverage inside. A filtered group's result is
// cut so by the clip it was drawn in (its blur or shadow reaches past what
// was drawn, which that clip cut already).
clip_region :: proc(layer: ^Canvas, r: [4]int, c: ^Canvas) {
	cx0, cy0, cx1, cy1 := drawable(c)
	px := layer.pixels
	for y in r[1] ..< r[3] do for x in r[0] ..< r[2] {
		k := px_at(layer, x, y)
		if px[k].a == 0 do continue
		if x < cx0 || y < cy0 || x >= cx1 || y >= cy1 {
			px[k] = {}
			continue
		}
		if !c.shaped do continue
		m := clip_mask(c, f32(x) + 0.5, f32(y) + 0.5)
		if m >= 1 do continue
		p := px[k]
		px[k] = {u8(f32(p.r) * m + 0.5), u8(f32(p.g) * m + 0.5), u8(f32(p.b) * m + 0.5), u8(f32(p.a) * m + 0.5)}
	}
}

// Multiplies the pixels of `content` by the alpha of `mask`'s (both
// premultiplied) within `r` (x0, y0, x1, y1).
apply_mask :: proc(content, mask: ^Canvas, r: [4]int) {
	for y in r[1] ..< r[3] {
		by := mask.pixels[px_at(mask, r[0], y):][:r[2] - r[0]]
		for &p, x in content.pixels[px_at(content, r[0], y):][:r[2] - r[0]] {
			a := u32(by[x].a)
			if a == 255 do continue
			p = {u8((u32(p.r) * a + 127) / 255), u8((u32(p.g) * a + 127) / 255), u8((u32(p.b) * a + 127) / 255), u8((u32(p.a) * a + 127) / 255)}
		}
	}
}

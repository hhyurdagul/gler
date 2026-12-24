// CPU rasterizer: rounded rectangles with borders and alpha masks, composited
// in premultiplied sRGB (like browsers). Deterministic and GPU-free, used for
// headless screenshots.
package skald_raster

import "core:image"
import "core:image/png"
import "core:math"
import "core:sync"

Rect :: struct {
	x, y, w, h: f32,
}

// Pixels are premultiplied RGBA8, row-major, top-left origin. Drawing is
// limited to the clip rectangle when one is set, and to the shaped clip (a
// rounded rect in its own space, and the ones around it in `outer`) when
// one is set. Shapes are given in local coordinates that `xf` maps to
// canvas pixels.
Canvas :: struct {
	w, h:        int,
	pixels:      [][4]u8,
	clip:        [4]int, // x0, y0, x1, y1 (exclusive)
	clipped:     bool,
	xf, inv:     Affine, // local → canvas px, and back
	moved:       bool,   // xf is not the identity
	singular:    bool,   // xf flattens everything: nothing draws
	shaped:      bool,
	shape:       Rect,
	shape_radii: Radii,
	shape_inv:   Affine,
	outer:       []Clip_Ready, // the shaped clips around the shape, which cut too
	area:        [4]int, // drawing is limited to it too (as clip); zero: all of the canvas
	stride:      int,    // of `pixels` where they hold a part of the canvas (a group's buffer); 0: all of it, `w` to a row
	offset:      int,    // the part's first pixel's index, had it all of the canvas at that stride
}

// Where the canvas pixel (x, y) is in `pixels`.
px_at :: #force_inline proc(c: ^Canvas, x, y: int) -> int {
	return y * (c.stride if c.stride > 0 else c.w) + x - c.offset
}

// Makes `buffer` (at least the area's px) the pixels of the canvas in `area`,
// what drawing is limited to now.
set_layer :: proc(c: ^Canvas, buffer: [][4]u8, area: [4]int) {
	c.pixels, c.area, c.stride = buffer, area, area[2] - area[0]
	c.offset = area[1] * c.stride + area[0]
}

// A rounded rect in the space `xf` maps to canvas px: a shaped clip.
Round_Clip :: struct {
	rect:  Rect,
	radii: Radii,
	xf:    Affine,
}

// A shaped clip as clip_mask reads it: its rect, radii clamped and the
// transform from canvas px into its space.
Clip_Ready :: struct {
	rect:  Rect,
	radii: Radii,
	inv:   Affine,
}

// Anti-aliasing under a transform: the linear part (a, b, c, d) of the map
// from canvas px to local units (the transform's inverse). A local distance
// d along the unit normal n spans d / |Mᵀn| px, Mᵀn = (a nx + b ny,
// c nx + d ny): the ramp is a px wide across every edge, whatever the
// transform's scale on each axis, skew or turn (one isotropic px per unit,
// sqrt |det|, would blur edges along a squeezed axis and step them along
// a stretched one). The identity measures in px.
Ramp :: distinct [4]f32

RAMP_NONE :: Ramp{1, 0, 0, 1}

ramp_of :: #force_inline proc(inv: Affine) -> Ramp {
	return {inv.a, inv.b, inv.c, inv.d}
}

// The local units one px spans across normal n (|Mᵀn|; 0: singular).
@(private)
across :: #force_inline proc(m: Ramp, n: [2]f32) -> f32 {
	x, y := m[0] * n.x + m[1] * n.y, m[2] * n.x + m[3] * n.y
	return math.sqrt(x * x + y * y)
}

// The local units one px spans across an edge of normal x and of normal y:
// how far a box grows (on each axis) to hold its anti-aliasing ramp.
ramp_reach :: proc(m: Ramp) -> [2]f32 {
	return {math.sqrt(m[0] * m[0] + m[2] * m[2]), math.sqrt(m[1] * m[1] + m[3] * m[3])}
}

// The coverage of a pixel whose center is local distance d (negative
// inside) from an edge of local unit normal n: a ramp one px wide.
ramp :: #force_inline proc(d: f32, n: [2]f32, m: Ramp) -> f32 {
	if m == RAMP_NONE do return clamp(0.5 - d, 0, 1)
	l := across(m, n)
	if !(l > 0) do return 0
	return clamp(0.5 - d / l, 0, 1)
}

// The largest pixel coordinate the rasterizer works with: far past any canvas,
// small enough that row arithmetic cannot wrap.
MAX_COORD :: 1 << 28

// Pixel coordinate of `x` rounded down, limited to ±MAX_COORD (NaN is 0): a
// huge rect never turns into a wrapped integer.
px_floor :: #force_inline proc(x: f32) -> int {
	if x != x do return 0
	return int(clamp(math.floor(x), -MAX_COORD, MAX_COORD))
}

// `px_floor` rounding up.
px_ceil :: #force_inline proc(x: f32) -> int {
	if x != x do return 0
	return int(clamp(math.ceil(x), -MAX_COORD, MAX_COORD))
}

// `px_floor` rounding to nearest.
px_round :: #force_inline proc(x: f32) -> int {
	if x != x do return 0
	return int(clamp(math.round(x), -MAX_COORD, MAX_COORD))
}

// Maps what is drawn next from local coordinates to canvas pixels.
set_transform :: proc(c: ^Canvas, m: Affine) {
	inv, ok := affine_invert(m)
	c.xf, c.inv, c.singular = m, inv, !ok
	c.moved = m != IDENTITY
}

// Also limits drawing to the rounded rect `r` in the space `xf` maps to
// canvas pixels (anti-aliased like a box's edge), and to each of `outer`
// (the shaped clips around it: what is drawn is their intersection).
set_clip_shape :: proc(c: ^Canvas, r: Rect, radii: Radii, xf: Affine, outer: []Round_Clip = nil) {
	first := clip_ready({r, radii, xf})
	c.shaped, c.shape, c.shape_radii, c.shape_inv = true, first.rect, first.radii, first.inv
	c.outer = nil
	if len(outer) > 0 {
		c.outer = make([]Clip_Ready, len(outer), context.temp_allocator)
		for o, k in outer do c.outer[k] = clip_ready(o)
	}
}

clear_clip_shape :: proc(c: ^Canvas) {
	c.shaped, c.outer = false, nil
}

// `r` as clip_mask reads it (a singular transform maps every px far
// away in a space with no px per unit, where nothing is covered: as the
// GPU's).
@(private)
clip_ready :: proc(r: Round_Clip) -> Clip_Ready {
	inv, ok := affine_invert(r.xf)
	if !ok do inv = SINGULAR_INVERSE
	return {r.rect, r.radii, inv}
}

// What a singular transform's inverse is taken as (gpu.odin's too).
SINGULAR_INVERSE :: Affine{0, 0, 0, 0, -1e9, -1e9}

// Whether shaped clip `outer` lets all of `inner` through (each of
// `inner`'s rect's corners at least a canvas px inside `outer`: it is
// convex, so the rect is, and the AA ramp is past it), so that `inner`
// alone cuts as both do. False when either transform is singular.
clip_holds :: proc(outer, inner: Round_Clip) -> bool {
	_, inner_ok := affine_invert(inner.xf)
	_, outer_ok := affine_invert(outer.xf)
	if !inner_ok || !outer_ok do return false
	o := clip_ready(outer)
	r := inner.rect
	for corner in ([4][2]f32{{r.x, r.y}, {r.x + r.w, r.y}, {r.x, r.y + r.h}, {r.x + r.w, r.y + r.h}}) {
		w := affine_apply(inner.xf, corner.x, corner.y)
		p := affine_apply(o.inv, w.x, w.y)
		if !(rounded_px(o.rect, o.radii, p.x, p.y, ramp_of(o.inv)) <= -1) do return false
	}
	return true
}

// The local point drawn at canvas point (px, py).
@(private)
local :: #force_inline proc(c: ^Canvas, px, py: f32) -> [2]f32 {
	if !c.moved do return {px, py}
	return affine_apply(c.inv, px, py)
}

// How much of canvas point (px, py) the shaped clip lets through: the
// product of its shapes' coverages, innermost first (the GPU's order).
@(private)
clip_mask :: #force_inline proc(c: ^Canvas, px, py: f32) -> f32 {
	if !c.shaped do return 1
	p := affine_apply(c.shape_inv, px, py)
	m := coverage_m(c.shape, c.shape_radii, p.x, p.y, ramp_of(c.shape_inv))
	for &o in c.outer {
		if m <= 0 do break
		q := affine_apply(o.inv, px, py)
		m *= coverage_m(o.rect, o.radii, q.x, q.y, ramp_of(o.inv))
	}
	return m
}

// The canvas pixels local rect `r` may touch, within the drawable area. A
// transformed rect grows by what the GPU's quad does (a canvas px across
// each edge, ramp_reach, and one px more for rounding), where its
// anti-aliasing ramp can still be seen.
@(private)
span :: proc(c: ^Canvas, r: Rect) -> (x0, y0, x1, y1: int) {
	b := r
	if c.moved {
		m := ramp_reach(ramp_of(c.inv))
		b = affine_bounds(c.xf, Rect{r.x - m.x, r.y - m.y, r.w + 2 * m.x, r.h + 2 * m.y})
		b = Rect{b.x - 1, b.y - 1, b.w + 2, b.h + 2}
	}
	cx0, cy0, cx1, cy1 := drawable(c)
	return max(px_floor(b.x), cx0), max(px_floor(b.y), cy0), min(px_ceil(b.x + b.w), cx1), min(px_ceil(b.y + b.h), cy1)
}

// Limits drawing to `r`, rounded out to whole pixels.
set_clip :: proc(c: ^Canvas, r: Rect) {
	c.clip = {px_floor(r.x), px_floor(r.y), px_ceil(r.x + r.w), px_ceil(r.y + r.h)}
	c.clipped = true
}

clear_clip :: proc(c: ^Canvas) {
	c.clipped = false
}

// Drawable area: the canvas (or `area`), or its intersection with the clip.
@(private)
drawable :: proc(c: ^Canvas) -> (x0, y0, x1, y1: int) {
	a := c.area if c.area != {} else {0, 0, c.w, c.h}
	if !c.clipped do return a[0], a[1], a[2], a[3]
	return max(c.clip[0], a[0]), max(c.clip[1], a[1]), min(c.clip[2], a[2]), min(c.clip[3], a[3])
}

// Corner radii, (x, y) each: top-left, top-right, bottom-right, bottom-left.
Radii :: [4][2]f32

// How a border side is drawn (none and hidden have no width).
Line_Style :: enum u8 {
	Solid,
	Dotted,
	Dashed,
	Double,
	Groove,
	Ridge,
	Inset,
	Outset,
}

// Rounded rectangle with an optional inside border, its sides in their own
// colors and styles.
Box :: struct {
	rect:          Rect,
	radii:         Radii,
	border:        [4]f32,      // top, right, bottom, left
	fill:          [4]u8,       // straight alpha
	border_colors: [4][4]u8,    // per side, straight alpha
	border_styles: [4]Line_Style,
	opacity:       f32,
}

make_canvas :: proc(w, h: int, clear: [4]u8 = {0, 0, 0, 0}, allocator := context.allocator) -> Canvas {
	// Memory that cannot be had (a size past what the machine holds) makes an
	// empty canvas, not one whose pixels are not there.
	pixels, err := make([][4]u8, max(w, 0) * max(h, 0), allocator)
	if err != nil do return Canvas{xf = IDENTITY, inv = IDENTITY}
	c := Canvas{w = w, h = h, pixels = pixels, xf = IDENTITY, inv = IDENTITY}
	p := premultiply(clear, 1)
	px := [4]u8{u8(p[0] * 255 + 0.5), u8(p[1] * 255 + 0.5), u8(p[2] * 255 + 0.5), u8(p[3] * 255 + 0.5)}
	for &dst in c.pixels do dst = px
	return c
}

destroy_canvas :: proc(c: ^Canvas, allocator := context.allocator) {
	delete(c.pixels, allocator)
	c^ = {}
}

// Geometry every renderer uses for a box: radii clamped so corners never
// overlap, the inner (padding) edge inside the border and its radii.
Box_Geometry :: struct {
	outer_radii: Radii,
	inner:       Rect,
	inner_radii: Radii,
}

box_geometry :: proc(b: Box) -> Box_Geometry {
	g: Box_Geometry
	g.outer_radii = clamp_radii(b.radii, b.rect.w, b.rect.h)
	g.inner = inset_rect(b.rect, b.border)
	g.inner_radii = inset_radii(g.outer_radii, b.border)
	return g
}

// `r` inset by `d` (top, right, bottom, left).
inset_rect :: proc(r: Rect, d: [4]f32) -> Rect {
	return Rect{r.x + d[3], r.y + d[0], r.w - d[1] - d[3], r.h - d[0] - d[2]}
}

// The radii of a box inset by `d` (top, right, bottom, left): each corner's
// radii less the insets beside it, per axis (CSS), not below 0.
inset_radii :: proc(r: Radii, d: [4]f32) -> Radii {
	return Radii {
		{max(0, r[0].x - d[3]), max(0, r[0].y - d[0])},
		{max(0, r[1].x - d[1]), max(0, r[1].y - d[0])},
		{max(0, r[2].x - d[1]), max(0, r[2].y - d[2])},
		{max(0, r[3].x - d[3]), max(0, r[3].y - d[2])},
	}
}

// The radii of a box grown by `d` (top, right, bottom, left; negative:
// inset), as CSS's margin box and shadow spread grow them: by all of the
// outset from a radius as large, less for a smaller one, and a sharp corner
// stays sharp.
outset_radii :: proc(r: Radii, d: [4]f32) -> Radii {
	grown :: proc(r, d: f32) -> f32 {
		if d <= 0 || r >= d do return max(0, r + d)
		short := 1 - r / d
		return r + d * (1 - short * short * short)
	}
	return Radii {
		{grown(r[0].x, d[3]), grown(r[0].y, d[0])},
		{grown(r[1].x, d[1]), grown(r[1].y, d[0])},
		{grown(r[2].x, d[1]), grown(r[2].y, d[2])},
		{grown(r[3].x, d[3]), grown(r[3].y, d[2])},
	}
}

fill_box :: proc(c: ^Canvas, b: Box) {
	r := b.rect
	if r.w <= 0 || r.h <= 0 || b.opacity <= 0 || c.singular do return
	has_border := false
	for col, k in b.border_colors do has_border ||= b.border[k] > 0 && col[3] > 0
	if b.fill[3] == 0 && !has_border do return

	geo := box_geometry(b)
	outer_r, inner, inner_r := geo.outer_radii, geo.inner, geo.inner_radii
	sides: Border_Sides
	complex := has_border && !uniform_border(b)
	if complex do sides = border_sides(b, geo)

	fill := premultiply(b.fill, b.opacity)
	border := premultiply(b.border_colors[0], b.opacity)

	x0, y0, x1, y1 := span(c, r)
	m := ramp_of(c.inv)
	// The pixels well inside the fill (past its corners and its edges' ramp,
	// and those of the border's inner edge) take the fill as is: the same as
	// the coverage math gives there, without it.
	fx0, fy0, fx1, fy1 := solid_span(c, r, outer_r, x0, y0, x1, y1)
	if has_border do fx0, fy0, fx1, fy1 = solid_span(c, inner, inner_r, fx0, fy0, fx1, fy1)
	if complex || fill[3] <= 0 do fx0, fx1 = 0, 0
	// An opaque fill is written: what blend makes of it over anything.
	solid := [4]u8{u8(clamp(fill[0] * 255 + 0.5, 0, 255)), u8(clamp(fill[1] * 255 + 0.5, 0, 255)), u8(clamp(fill[2] * 255 + 0.5, 0, 255)), 255}
	for y in y0 ..< y1 {
		py := f32(y) + 0.5
		inside := y >= fy0 && y < fy1 && fx0 < fx1
		for x := x0; x < x1; x += 1 {
			if inside && x == fx0 {
				row := c.pixels[px_at(c, fx0, y):][:fx1 - fx0]
				if fill[3] >= 1 {
					for &p in row do p = solid
				} else {
					for &p in row do blend(&p, fill, 1)
				}
				x = fx1 - 1
				continue
			}
			px := f32(x) + 0.5
			p := local(c, px, py)
			cov_out := coverage_m(r, outer_r, p.x, p.y, m)
			if cov_out <= 0 do continue
			cov_in := cov_out
			if has_border {
				cov_in = 0
				if inner.w > 0 && inner.h > 0 do cov_in = min(coverage_m(inner, inner_r, p.x, p.y, m), cov_out)
			}
			// Fill and border meet without a seam: composite them first, then
			// blend once (the GPU shader does the same).
			src := fill * cov_in
			if complex {
				src += border_at(&sides, p, m, cov_out, cov_in)
			} else {
				src += border * (cov_out - cov_in)
			}
			if src[3] > 0 do blend(&c.pixels[px_at(c, x, y)], src, clip_mask(c, px, py))
		}
	}
}

// The pixels within x0..x1, y0..y1 whose coverage by the rounded box `r`
// (radii `radii`) is whole, as coverage_k computes it: centers past the
// largest radius and the half-pixel ramp from every edge, with a margin for
// rounding at large coordinates. Empty (x0 == x1) under a transform or a
// shaped clip, where coverage is taken per pixel.
@(private)
solid_span :: proc(c: ^Canvas, r: Rect, radii: Radii, x0, y0, x1, y1: int) -> (sx0, sy0, sx1, sy1: int) {
	if c.moved || c.shaped do return x0, y0, x0, y0
	inset: f32 = 0.5
	for corner in radii do inset = max(inset, corner.x, corner.y)
	inset += 1 + 1e-6 * (abs(r.x) + abs(r.y) + abs(r.w) + abs(r.h))
	if !(inset < 1e30) do return x0, y0, x0, y0 // (NaN or huge)
	sx0, sy0 = max(px_ceil(r.x + inset - 0.5), x0), max(px_ceil(r.y + inset - 0.5), y0)
	sx1, sy1 = min(px_floor(r.x + r.w - inset - 0.5) + 1, x1), min(px_floor(r.y + r.h - inset - 0.5) + 1, y1)
	if sx1 <= sx0 || sy1 <= sy0 do return x0, y0, x0, y0
	return
}

// Text contrast and gamma, as Skia (and so Chromium on Linux) applies them
// to a glyph mask before blending it: the coverage is raised by a contrast
// that fades as the text gets lighter, then corrected for blending in a
// space of gamma TEXT_GAMMA against a background guessed as the text's
// luminance inverted; dark text on light comes out heavier than linear
// blending would make it, light text on dark less thin. Skia's tables:
// the text color's channels cut to 3 bits, its luminance (Rec. 709
// weights, 8-bit) cut to 3 bits again (`text_level`), one table of 256 per
// level (SkMaskGamma, SK_GAMMA_CONTRAST 0.2 and SK_GAMMA_EXPONENT 1.2 as
// Skia stores them: 51/255 and 76/64). Blurred masks (text shadows) stay
// linear, as Skia leaves filtered text. The shader applies the same
// function (glyph_contrast) from `text_gamma`'s values.
TEXT_CONTRAST :: f32(51) / 255
TEXT_GAMMA :: f32(76) / 64

// A level's luminance and what its table is made from: the text's
// luminance (0..1) and its gamma-space value, the background's (1 - src),
// and the contrast there.
Text_Gamma :: struct {
	src, lin_src, lin_dst, contrast: f32,
}

// A level (0..7) of 3 bits as 8 (Skia's sk_t_scale255<3>).
@(private)
level_255 :: #force_inline proc(l: int) -> int {
	b := l << 5
	return b | b >> 3 | b >> 6
}

// The table level of text in `color` (its alpha aside).
text_level :: proc(color: [4]u8) -> int {
	r, g, b := level_255(int(color.r) >> 5), level_255(int(color.g) >> 5), level_255(int(color.b) >> 5)
	return ((r * 54 + g * 183 + b * 19) >> 8) >> 5
}

text_gamma :: proc(level: int) -> Text_Gamma {
	src := f32(level_255(level)) / 255
	lin_src, lin_dst := math.pow(src, TEXT_GAMMA), math.pow(1 - src, TEXT_GAMMA)
	return {src, lin_src, lin_dst, TEXT_CONTRAST * lin_dst}
}

// Coverage `raw` (0..1) of text at level `g` as it blends (0..1, before
// rounding to the table's 8 bits). No level is within 1/256 of half
// luminance, where Skia's formula has a special case.
text_coverage :: #force_inline proc(g: Text_Gamma, raw: f32) -> f32 {
	srca := raw + (1 - raw) * g.contrast * raw
	out := math.pow(g.lin_src * srca + (1 - srca) * g.lin_dst, 1 / TEXT_GAMMA)
	dst := 1 - g.src
	return (out - dst) / (g.src - dst)
}

@(private)
text_tables: [8][256]u8
@(private)
text_gammas: [8]Text_Gamma
@(private)
text_tables_made: sync.Once

// The table of `level`: the coverage each mask value blends with.
text_table :: proc(level: int) -> ^[256]u8 {
	sync.once_do(&text_tables_made, proc() {
		for &t, l in text_tables {
			g := text_gamma(l)
			text_gammas[l] = g
			for &v, i in t do v = u8(clamp(math.round(255 * text_coverage(g, f32(i) / 255)), 0, 255))
		}
	})
	return &text_tables[level]
}

// text_gamma, looked up.
text_gamma_of :: proc(level: int) -> Text_Gamma {
	_ = text_table(level)
	return text_gammas[level]
}

// Composites an 8-bit alpha mask tinted with `color` at integer local
// position (x, y), through the text contrast of `color` (text_table)
// unless `linear` (a blurred mask); a transformed mask is sampled
// bilinearly, after the contrast, unless it is in canvas px already
// (`device`: rasterized through the transform).
blend_mask :: proc(c: ^Canvas, x, y: int, w, h: int, mask: []u8, color: [4]u8, opacity: f32, linear := false, device := false) {
	if c.singular && !device do return
	col := premultiply(color, opacity)
	lut := text_table(text_level(color)) if !linear else nil
	if c.moved && !device {
		x0, y0, x1, y1 := span(c, Rect{f32(x), f32(y), f32(w), f32(h)})
		texel :: proc(mask: []u8, w, h, mx, my: int, lut: ^[256]u8) -> f32 {
			if mx < 0 || my < 0 || mx >= w || my >= h do return 0
			v := mask[my * w + mx]
			return f32(lut[v] if lut != nil else v)
		}
		for cy in y0 ..< y1 {
			for cx in x0 ..< x1 {
				p := local(c, f32(cx) + 0.5, f32(cy) + 0.5)
				u, v := p.x - f32(x) - 0.5, p.y - f32(y) - 0.5
				ux, vy := math.floor(u), math.floor(v)
				fx, fy := u - ux, v - vy
				mx, my := int(ux), int(vy)
				top := texel(mask, w, h, mx, my, lut) * (1 - fx) + texel(mask, w, h, mx + 1, my, lut) * fx
				bottom := texel(mask, w, h, mx, my + 1, lut) * (1 - fx) + texel(mask, w, h, mx + 1, my + 1, lut) * fx
				a := (top * (1 - fy) + bottom * fy) / 255
				if a > 0 do blend(&c.pixels[px_at(c, cx, cy)], col, a * clip_mask(c, f32(cx) + 0.5, f32(cy) + 0.5))
			}
		}
		return
	}
	cx0, cy0, cx1, cy1 := drawable(c)
	for my in max(0, cy0 - y) ..< min(h, cy1 - y) {
		row := px_at(c, x, y + my)
		for mx in max(0, cx0 - x) ..< min(w, cx1 - x) {
			a := mask[my * w + mx]
			if lut != nil do a = lut[a]
			if a == 0 do continue
			blend(&c.pixels[row + mx], col, f32(a) / 255 * clip_mask(c, f32(x + mx) + 0.5, f32(y + my) + 0.5))
		}
	}
}

// Draws `img` stretched over `dest`, inside the rounded box `mask` (radii
// clamped like a box's), times `opacity`; on `repeat` axes `dest` is one
// tile of a pattern filling the mask. With `src` (image px) only that part
// is drawn and sampled. Bilinear between pixel centers, edges clamped; an
// image drawn smaller is sampled from the two mip levels around its level
// (image_lod) and those mixed. The GPU shader samples the same way.
draw_image :: proc(c: ^Canvas, img: ^Image, dest, mask: Rect, radii: Radii, opacity: f32, repeat := [2]bool{}, src := Rect{}) {
	if img.w == 0 || img.h == 0 || len(img.pixels) < img.w * img.h || dest.w <= 0 || dest.h <= 0 || mask.w <= 0 || mask.h <= 0 || opacity <= 0 || c.singular do return
	m := ramp_of(c.inv)
	db := pattern_box(dest, mask, repeat, m)
	lx, ly := max(db.x, mask.x), max(db.y, mask.y)
	x0, y0, x1, y1 := span(c, Rect{lx, ly, min(db.x + db.w, mask.x + mask.w) - lx, min(db.y + db.h, mask.y + mask.h) - ly})
	sub := src if src.w > 0 && src.h > 0 else Rect{0, 0, f32(img.w), f32(img.h)}
	sx, sy := sub.w / dest.w, sub.h / dest.h
	lod := image_lod(img, dest, sub, c.xf)
	level := int(lod)
	mix := lod - f32(level)
	m0, m1 := mip_of(img, level), mip_of(img, level + 1 if mix > 0 else level)
	o := clamp(opacity, 0, 1) / 255
	for y in y0 ..< y1 {
		py := f32(y) + 0.5
		for x in x0 ..< x1 {
			px := f32(x) + 0.5
			p := local(c, px, py)
			cov := coverage_m(mask, radii, p.x, p.y, m) * coverage_m(db, {}, p.x, p.y, m)
			if cov <= 0 do continue
			q := tile_point(p, dest, mask, repeat)
			col := sample_level(&m0, level, {q.x * sx, q.y * sy}, sub)
			if mix > 0 do col += (sample_level(&m1, level + 1, {q.x * sx, q.y * sy}, sub) - col) * mix
			col *= o
			if col[3] > 0 do blend(&c.pixels[px_at(c, x, y)], col, cov * clip_mask(c, px, py))
		}
	}
}

// Mip level `l` (pixels `m`) sampled at `t`, a point of the image part
// `sub` (image px from its corner): bilinear at t / 2^l, staying half a
// texel inside the part (at its middle when it is thinner than a texel)
// and inside the level whatever `sub` is.
@(private)
sample_level :: #force_inline proc(m: ^Mip, l: int, t: [2]f32, sub: Rect) -> [4]f32 {
	s := 1 / f32(int(1) << uint(l))
	sw, sh := sub.w * s, sub.h * s
	half := [2]f32{min(0.5, sw * 0.5), min(0.5, sh * 0.5)}
	u := clamp(clamp(t.x * s, half.x, sw - half.x) + sub.x * s, 0.5, f32(m.w) - 0.5) - 0.5
	v := clamp(clamp(t.y * s, half.y, sh - half.y) + sub.y * s, 0.5, f32(m.h) - 0.5) - 0.5
	return sample(m, u, v)
}

// How far past a repeating pattern's mask its tile box is taken to reach on
// each axis, in local units (a canvas px, at least one unit): the box's own
// anti-aliasing ramp must not reach pixels the mask covers. The GPU shader
// computes the same.
@(private)
tile_reach :: #force_inline proc(m: Ramp) -> [2]f32 {
	r := ramp_reach(m)
	return {max(1, r.x), max(1, r.y)}
}

// The box that clips a pattern of `tile`s in `area`: a tile's own edges, but
// past the area's where the pattern repeats or the tile reaches them, for the
// area alone to cut (an edge both have is not anti-aliased twice).
@(private)
pattern_box :: proc(tile, area: Rect, repeat: [2]bool, m: Ramp) -> Rect {
	side :: #force_inline proc(t, tw, a, aw: f32, repeat: bool, e: f32) -> (f32, f32) {
		lo := a - e if repeat || t <= a + TILE_NEAR else t
		hi := a + aw + e if repeat || t + tw >= a + aw - TILE_NEAR else t + tw
		return lo, hi - lo
	}
	e := tile_reach(m)
	x, w := side(tile.x, tile.w, area.x, area.w, repeat.x, e.x)
	y, h := side(tile.y, tile.h, area.y, area.h, repeat.y, e.y)
	return {x, y, w, h}
}

// Where in its tile a pattern shows at the local point `p`. The center of an
// edge pixel can lie outside `area`: it shows what is just inside, not the
// other end of the next tile.
@(private)
tile_point :: #force_inline proc(p: [2]f32, tile, area: Rect, repeat: [2]bool) -> [2]f32 {
	q := p - [2]f32{tile.x, tile.y}
	if repeat.x {
		in_x := min(TILE_NEAR, area.w / 2)
		q.x = clamp(p.x, area.x + in_x, area.x + area.w - in_x) - tile.x
		q.x -= math.floor(q.x / tile.w) * tile.w
	}
	if repeat.y {
		in_y := min(TILE_NEAR, area.h / 2)
		q.y = clamp(p.y, area.y + in_y, area.y + area.h - in_y) - tile.y
		q.y -= math.floor(q.y / tile.h) * tile.h
	}
	return q
}

// Edges closer than this (local units) are one.
@(private)
TILE_NEAR :: 1.0 / 64

// Bilinear sample of mip level `m` at its coordinates (u, v), pixel centers
// at integers.
@(private)
sample :: #force_inline proc(m: ^Mip, u, v: f32) -> [4]f32 {
	ux, vy := math.floor(u), math.floor(v)
	fx, fy := u - ux, v - vy
	x0, y0 := int(ux), int(vy)
	x1, y1 := min(x0 + 1, m.w - 1), min(y0 + 1, m.h - 1)
	p00 := to_f32(m.pixels[y0 * m.stride + x0])
	p10 := to_f32(m.pixels[y0 * m.stride + x1])
	p01 := to_f32(m.pixels[y1 * m.stride + x0])
	p11 := to_f32(m.pixels[y1 * m.stride + x1])
	top := p00 + (p10 - p00) * fx
	bottom := p01 + (p11 - p01) * fx
	return top + (bottom - top) * fy
}

@(private)
to_f32 :: #force_inline proc(p: [4]u8) -> [4]f32 {
	return {f32(p[0]), f32(p[1]), f32(p[2]), f32(p[3])}
}

// Copies `r` (in pixels, clipped to the canvas) into a new canvas.
crop :: proc(c: ^Canvas, r: Rect, allocator := context.allocator) -> Canvas {
	x0 := clamp(px_floor(r.x), 0, c.w)
	y0 := clamp(px_floor(r.y), 0, c.h)
	x1 := clamp(px_ceil(r.x + r.w), x0, c.w)
	y1 := clamp(px_ceil(r.y + r.h), y0, c.h)
	out := Canvas{w = x1 - x0, h = y1 - y0}
	out.pixels = make([][4]u8, out.w * out.h, allocator)
	for y in 0 ..< out.h do copy(out.pixels[y * out.w:][:out.w], c.pixels[(y0 + y) * c.w + x0:][:out.w])
	return out
}

// Encodes the canvas as PNG (straight alpha).
encode_png :: proc(c: ^Canvas, allocator := context.allocator) -> (data: []byte, ok: bool) {
	img := image.Image{width = c.w, height = c.h, channels = 4, depth = 8}
	img.pixels = make([dynamic]byte, c.w * c.h * 4, context.temp_allocator)
	for p, i in c.pixels {
		s := unpremultiply(p)
		copy(img.pixels[i * 4:][:4], s[:])
	}
	buf := make([dynamic]byte, allocator)
	if err := png.save_to_buffer(&buf, &img, allocator = context.temp_allocator); err != nil {
		delete(buf)
		return nil, false
	}
	return buf[:], true
}

// Straight-alpha color at (x, y).
pixel :: proc(c: ^Canvas, x, y: int) -> [4]u8 {
	return unpremultiply(c.pixels[y * c.w + x])
}

// Straight-alpha color times opacity, as premultiplied floats in 0..1.
premultiply :: proc(col: [4]u8, opacity: f32) -> [4]f32 {
	a := f32(col[3]) / 255 * clamp(opacity, 0, 1)
	return {f32(col[0]) / 255 * a, f32(col[1]) / 255 * a, f32(col[2]) / 255 * a, a}
}

// Straight-alpha RGBA8 from premultiplied.
unpremultiply :: proc(p: [4]u8) -> [4]u8 {
	a := u32(p[3])
	if a == 0 do return {}
	if a == 255 do return p
	return {u8(min(u32(p[0]) * 255 / a, 255)), u8(min(u32(p[1]) * 255 / a, 255)), u8(min(u32(p[2]) * 255 / a, 255)), p[3]}
}

// Source-over with premultiplied source `src` scaled by coverage `cov`.
@(private)
blend :: #force_inline proc(dst: ^[4]u8, src: [4]f32, cov: f32) {
	sa := src[3] * cov
	inv := 1 - sa
	for i in 0 ..< 3 do dst[i] = u8(clamp(src[i] * cov * 255 + f32(dst[i]) * inv + 0.5, 0, 255))
	dst[3] = u8(clamp(sa * 255 + f32(dst[3]) * inv + 0.5, 0, 255))
}

// Scales radii down so adjacent corners never overlap (CSS rule).
clamp_radii :: proc(r: Radii, w, h: f32) -> Radii {
	f: f32 = 1
	if s := r[0].x + r[1].x; s > w do f = min(f, w / s)
	if s := r[3].x + r[2].x; s > w do f = min(f, w / s)
	if s := r[0].y + r[3].y; s > h do f = min(f, h / s)
	if s := r[1].y + r[2].y; s > h do f = min(f, h / s)
	return r * f
}

// Pixel coverage of a rounded box at sample point (px, py): signed distance
// mapped to a 1px anti-aliasing ramp.
@(private)
coverage :: #force_inline proc(r: Rect, radii: Radii, px, py: f32) -> f32 {
	return clamp(0.5 - rounded_distance(r, radii, px, py), 0, 1)
}

// The same at local point (px, py) under a transform (`m`).
@(private)
coverage_m :: #force_inline proc(r: Rect, radii: Radii, px, py: f32, m: Ramp) -> f32 {
	if m == RAMP_NONE do return coverage(r, radii, px, py)
	return clamp(0.5 - rounded_px(r, radii, px, py, m), 0, 1)
}

// rounded_px without a transform, the common case, in fewer steps.
@(private)
rounded_distance :: #force_inline proc(r: Rect, radii: Radii, px, py: f32) -> f32 {
	hw, hh := r.w / 2, r.h / 2
	qx := px - (r.x + hw)
	qy := py - (r.y + hh)
	k := corner_at(qx, qy)
	rad := radii[k]
	dx, dy := past(r.x, r.w, px), past(r.y, r.h, py)
	ex, ey := dx + rad.x, dy + rad.y
	d: f32
	if ex > 0 && ey > 0 && rad.x > 0 && rad.y > 0 {
		d = max(ellipse_distance({ex, ey}, rad), dx, dy)
	} else {
		d = math.sqrt(max(dx, 0) * max(dx, 0) + max(dy, 0) * max(dy, 0)) + min(max(dx, dy), 0)
	}
	if e := beside_x(radii[k ~ 1], hw, qx, dy); e.x > 0 && e.y > 0 do d = max(d, ellipse_distance(e, radii[k ~ 1]))
	if e := beside_y(radii[3 - k], hh, qy, dx); e.x > 0 && e.y > 0 do d = max(d, ellipse_distance(e, radii[3 - k]))
	return d
}

// How far p is out of a side at `at`, `size` long (negative inside). From its
// ends, not its middle: a middle 10,000,000 px away is whole px off.
@(private)
past :: #force_inline proc(at, size, p: f32) -> f32 {
	return max(at - p, p - (at + size))
}

// The corner whose quarter of the box the offset from its center is in. The
// one across x is it ~ 1, the one across y 3 less it.
@(private)
corner_at :: #force_inline proc(qx, qy: f32) -> int {
	if qx < 0 do return 0 if qy < 0 else 3
	return 1 if qy < 0 else 2
}

// Where a point stands in the corner across x (y) of its own, from that
// ellipse's center outward: inside it (both > 0) only where its radius
// reaches past the box's middle, as one next to smaller ones can.
@(private)
beside_x :: #force_inline proc(rad: [2]f32, hw, qx, dy: f32) -> [2]f32 {
	return {rad.x - hw - abs(qx), dy + rad.y if rad.y > 0 else 0}
}
@(private)
beside_y :: #force_inline proc(rad: [2]f32, hh, qy, dx: f32) -> [2]f32 {
	return {dx + rad.x if rad.x > 0 else 0, rad.y - hh - abs(qy)}
}

// The distance, to first order, from the ellipse of radii `rad` around the
// origin to `e`.
@(private)
ellipse_distance :: #force_inline proc(e, rad: [2]f32) -> f32 {
	u := e / rad
	l := math.sqrt(u.x * u.x + u.y * u.y)
	g := u / rad
	return (l - 1) * l / math.sqrt(g.x * g.x + g.y * g.y)
}

// The signed distance in canvas px (negative inside) from local point
// (px, py) to the rounded box's edge, under `m` (Ramp). Across a side,
// exact under any transform: the local distance over the px that side's
// normal spans. Past a square corner, exact too: to the corner, unless the
// point (in px, where a skew turns the corner's angle) faces one of its two
// sides, then to that side's line. On an elliptical corner, the distance
// to first order (by the gradient of the ellipse's equation, exact for
// circles in px), but never nearer than the sides' lines, which the box
// lies within (a first-order distance can be far off where the corner is
// squeezed flat); a corner beside the point's own quarter counts where its
// radius reaches past the middle. A singular transform puts everything far
// outside.
@(private)
rounded_px :: proc(r: Rect, radii: Radii, px, py: f32, m: Ramp) -> f32 {
	hw, hh := r.w / 2, r.h / 2
	qx := px - (r.x + hw)
	qy := py - (r.y + hh)
	k := corner_at(qx, qy)
	rad := radii[k]
	sx: f32 = -1 if qx < 0 else 1
	sy: f32 = -1 if qy < 0 else 1
	dx, dy := past(r.x, r.w, px), past(r.y, r.h, py)
	nx, ny := across(m, {1, 0}), across(m, {0, 1})
	if !(nx > 0 && ny > 0) do return max(f32)
	hx, hy := dx / nx, dy / ny // to the sides' lines, px
	d := max(hx, hy)
	if e := beside_x(radii[k ~ 1], hw, qx, dy); e.x > 0 && e.y > 0 do d = max(d, ellipse_px(e, radii[k ~ 1], {-sx, sy}, m))
	if e := beside_y(radii[3 - k], hh, qy, dx); e.x > 0 && e.y > 0 do d = max(d, ellipse_px(e, radii[3 - k], {sx, -sy}, m))
	ex, ey := dx + rad.x, dy + rad.y
	if ex > 0 && ey > 0 && rad.x > 0 && rad.y > 0 do return max(d, ellipse_px({ex, ey}, rad, {sx, sy}, m))
	if dx > 0 && dy > 0 {
		// v: from the corner to the point, the sides from the corner along
		// -x and -y: all in px (times det m, which keeps the signs of their
		// products and scales v's length).
		det := m[0] * m[3] - m[1] * m[2]
		vx, vy := sx * dx, sy * dy
		v := [2]f32{m[3] * vx - m[2] * vy, m[0] * vy - m[1] * vx}
		if v.x * (-sx * m[3]) + v.y * (sx * m[1]) > 0 do return hy
		if v.x * (sy * m[2]) + v.y * (-sy * m[0]) > 0 do return hx
		return math.sqrt(v.x * v.x + v.y * v.y) / abs(det)
	}
	return d
}

// ellipse_distance in canvas px, the quarter of the ellipse towards `sign`.
@(private)
ellipse_px :: proc(e, rad, sign: [2]f32, m: Ramp) -> f32 {
	u := e / rad
	l := math.sqrt(u.x * u.x + u.y * u.y)
	return (l - 1) * l / across(m, sign * u / rad)
}

// A box-shadow (see fill_shadow).
Shadow_Box :: struct {
	shape:     Rect,   // the shadow's box before blurring
	radii:     Radii,
	sigma:     f32,    // Gaussian sigma; 0 = sharp
	color:     [4]u8,  // straight alpha
	opacity:   f32,
	inset:     bool,
	box:       Rect,   // outer: the border box, cut out; inset: the padding box, filled
	box_radii: Radii,
}

// Draws a blurred rounded box: outside `box` for an outer shadow, inside it
// (where the blurred shape is not) for an inset one. The GPU shader
// computes the same function.
fill_shadow :: proc(c: ^Canvas, s: Shadow_Box) {
	col := premultiply(s.color, s.opacity)
	if col[3] <= 0 || c.singular do return
	area := s.box
	if !s.inset {
		g := 3 * s.sigma + 1
		area = Rect{s.shape.x - g, s.shape.y - g, s.shape.w + 2 * g, s.shape.h + 2 * g}
	}
	x0, y0, x1, y1 := span(c, area)
	m := ramp_of(c.inv)
	for y in y0 ..< y1 {
		py := f32(y) + 0.5
		for x in x0 ..< x1 {
			px := f32(x) + 0.5
			p := local(c, px, py)
			a := blurred_box(s.shape, s.radii, s.sigma, p.x, p.y, m)
			if s.inset {
				a = (1 - a) * coverage_m(s.box, s.box_radii, p.x, p.y, m)
			} else {
				a *= 1 - coverage_m(s.box, s.box_radii, p.x, p.y, m)
			}
			if a > 0 do blend(&c.pixels[px_at(c, x, y)], col, a * clip_mask(c, px, py))
		}
	}
}

// Coverage of rounded box `r` blurred by a Gaussian of `sigma` at (px, py):
// exact along x (erf) between the box's edges, 4 samples within 3 sigma
// along y (after Evan Wallace's rounded-box shadow). A sharp one has a
// box's edge ramp under `m`.
blurred_box :: proc(r: Rect, radii: Radii, sigma, px, py: f32, m := RAMP_NONE) -> f32 {
	if r.w <= 0 || r.h <= 0 do return 0
	if sigma < 0.01 do return coverage_m(r, radii, px, py, m)
	x, y := px - r.x, py - r.y
	lo := clamp(y - 3 * sigma, 0, r.h)
	hi := clamp(y + 3 * sigma, 0, r.h)
	step := (hi - lo) / 4
	at := lo + step / 2
	k := math.sqrt(f32(0.5)) / sigma
	value: f32
	for _ in 0 ..< 4 {
		left := max(corner_cut(radii[0], at), corner_cut(radii[3], r.h - at))
		right := r.w - max(corner_cut(radii[1], at), corner_cut(radii[2], r.h - at))
		if left < right do value += 0.5 * (erf((x - left) * k) - erf((x - right) * k)) * gaussian(y - at, sigma) * step
		at += step
	}
	return clamp(value, 0, 1)
}

// How much a corner of radii `rad` takes off the row `y` in from its side.
@(private)
corner_cut :: #force_inline proc(rad: [2]f32, y: f32) -> f32 {
	if y >= rad.y do return 0
	v := 1 - y / rad.y
	return rad.x * (1 - math.sqrt(max(0, 1 - v * v)))
}

@(private)
gaussian :: #force_inline proc(x, sigma: f32) -> f32 {
	return math.exp(-(x * x) / (2 * sigma * sigma)) / (math.sqrt(f32(2 * math.PI)) * sigma)
}

// erf to about 5e-4, the approximation the shader uses too.
@(private)
erf :: #force_inline proc(x: f32) -> f32 {
	s: f32 = 1 if x >= 0 else -1
	a := abs(x)
	y := 1 + (0.278393 + (0.230389 + 0.078108 * (a * a)) * a) * a
	y *= y
	return s - s / (y * y)
}

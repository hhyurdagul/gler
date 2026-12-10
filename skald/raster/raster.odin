// CPU rasterizer: rounded rectangles with borders and alpha masks, composited
// in premultiplied sRGB (like browsers). Deterministic and GPU-free, used for
// headless screenshots.
package skald_raster

import "core:image"
import "core:image/png"
import "core:math"

Rect :: struct {
	x, y, w, h: f32,
}

// Pixels are premultiplied RGBA8, row-major, top-left origin. Drawing is
// limited to the clip rectangle when one is set.
Canvas :: struct {
	w, h:    int,
	pixels:  [][4]u8,
	clip:    [4]int, // x0, y0, x1, y1 (exclusive)
	clipped: bool,
}

// Limits drawing to `r`, rounded out to whole pixels.
set_clip :: proc(c: ^Canvas, r: Rect) {
	c.clip = {int(math.floor(r.x)), int(math.floor(r.y)), int(math.ceil(r.x + r.w)), int(math.ceil(r.y + r.h))}
	c.clipped = true
}

clear_clip :: proc(c: ^Canvas) {
	c.clipped = false
}

// Drawable area: the canvas, or its intersection with the clip.
@(private)
drawable :: proc(c: ^Canvas) -> (x0, y0, x1, y1: int) {
	if !c.clipped do return 0, 0, c.w, c.h
	return max(c.clip[0], 0), max(c.clip[1], 0), min(c.clip[2], c.w), min(c.clip[3], c.h)
}

// Rounded rectangle with an optional inside border.
Box :: struct {
	rect:         Rect,
	radii:        [4]f32, // top-left, top-right, bottom-right, bottom-left
	border:       [4]f32, // top, right, bottom, left
	fill:         [4]u8,  // straight alpha
	border_color: [4]u8,  // straight alpha
	opacity:      f32,
}

make_canvas :: proc(w, h: int, clear: [4]u8 = {0, 0, 0, 0}, allocator := context.allocator) -> Canvas {
	c := Canvas{w = w, h = h, pixels = make([][4]u8, w * h, allocator)}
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
	outer_radii: [4]f32,
	inner:       Rect,
	inner_radii: [4]f32,
}

box_geometry :: proc(b: Box) -> Box_Geometry {
	r := b.rect
	g: Box_Geometry
	g.outer_radii = clamp_radii(b.radii, r.w, r.h)
	g.inner = Rect{r.x + b.border[3], r.y + b.border[0], r.w - b.border[1] - b.border[3], r.h - b.border[0] - b.border[2]}
	o := g.outer_radii
	g.inner_radii = [4]f32 {
		max(0, o[0] - max(b.border[3], b.border[0])),
		max(0, o[1] - max(b.border[1], b.border[0])),
		max(0, o[2] - max(b.border[1], b.border[2])),
		max(0, o[3] - max(b.border[3], b.border[2])),
	}
	if g.inner.w > 0 && g.inner.h > 0 do g.inner_radii = clamp_radii(g.inner_radii, g.inner.w, g.inner.h)
	return g
}

fill_box :: proc(c: ^Canvas, b: Box) {
	r := b.rect
	if r.w <= 0 || r.h <= 0 || b.opacity <= 0 do return
	has_border := b.border != {} && b.border_color[3] > 0
	if b.fill[3] == 0 && !has_border do return

	geo := box_geometry(b)
	outer_r, inner, inner_r := geo.outer_radii, geo.inner, geo.inner_radii

	fill := premultiply(b.fill, b.opacity)
	border := premultiply(b.border_color, b.opacity)

	cx0, cy0, cx1, cy1 := drawable(c)
	x0 := max(int(math.floor(r.x)), cx0)
	y0 := max(int(math.floor(r.y)), cy0)
	x1 := min(int(math.ceil(r.x + r.w)), cx1)
	y1 := min(int(math.ceil(r.y + r.h)), cy1)
	for y in y0 ..< y1 {
		py := f32(y) + 0.5
		for x in x0 ..< x1 {
			px := f32(x) + 0.5
			cov_out := coverage(r, outer_r, px, py)
			if cov_out <= 0 do continue
			cov_in := cov_out
			if has_border {
				cov_in = 0
				if inner.w > 0 && inner.h > 0 do cov_in = min(coverage(inner, inner_r, px, py), cov_out)
			}
			// Fill and border meet without a seam: composite them first, then
			// blend once (the GPU shader does the same).
			src := fill * cov_in + border * (cov_out - cov_in)
			if src[3] > 0 do blend(&c.pixels[y * c.w + x], src, 1)
		}
	}
}

// Composites an 8-bit alpha mask tinted with `color` at integer position (x, y).
blend_mask :: proc(c: ^Canvas, x, y: int, w, h: int, mask: []u8, color: [4]u8, opacity: f32) {
	col := premultiply(color, opacity)
	cx0, cy0, cx1, cy1 := drawable(c)
	for my in max(0, cy0 - y) ..< min(h, cy1 - y) {
		row := (y + my) * c.w
		for mx in max(0, cx0 - x) ..< min(w, cx1 - x) {
			a := mask[my * w + mx]
			if a == 0 do continue
			blend(&c.pixels[row + x + mx], col, f32(a) / 255)
		}
	}
}

// Decoded image: premultiplied RGBA8, row-major, top-left origin.
Image :: struct {
	w, h:   int,
	pixels: [][4]u8,
}

// Draws `img` stretched over `dest`, inside the rounded box `mask` (radii
// clamped like a box's), times `opacity`. Bilinear between pixel centers,
// edges clamped; the GPU shader samples the same way.
draw_image :: proc(c: ^Canvas, img: ^Image, dest, mask: Rect, radii: [4]f32, opacity: f32) {
	if img.w == 0 || img.h == 0 || dest.w <= 0 || dest.h <= 0 || mask.w <= 0 || mask.h <= 0 || opacity <= 0 do return
	rad := clamp_radii(radii, mask.w, mask.h)
	cx0, cy0, cx1, cy1 := drawable(c)
	x0 := max(int(math.floor(max(dest.x, mask.x))), cx0)
	y0 := max(int(math.floor(max(dest.y, mask.y))), cy0)
	x1 := min(int(math.ceil(min(dest.x + dest.w, mask.x + mask.w))), cx1)
	y1 := min(int(math.ceil(min(dest.y + dest.h, mask.y + mask.h))), cy1)
	iw, ih := f32(img.w), f32(img.h)
	sx, sy := iw / dest.w, ih / dest.h
	o := clamp(opacity, 0, 1) / 255
	for y in y0 ..< y1 {
		py := f32(y) + 0.5
		v := clamp((py - dest.y) * sy, 0.5, ih - 0.5) - 0.5
		for x in x0 ..< x1 {
			px := f32(x) + 0.5
			cov := coverage(mask, rad, px, py) * coverage(dest, {}, px, py)
			if cov <= 0 do continue
			u := clamp((px - dest.x) * sx, 0.5, iw - 0.5) - 0.5
			src := sample(img, u, v) * o
			if src[3] > 0 do blend(&c.pixels[y * c.w + x], src, cov)
		}
	}
}

// Bilinear sample at image coordinates (u, v), pixel centers at integers.
@(private)
sample :: #force_inline proc(img: ^Image, u, v: f32) -> [4]f32 {
	ux, vy := math.floor(u), math.floor(v)
	fx, fy := u - ux, v - vy
	x0, y0 := int(ux), int(vy)
	x1, y1 := min(x0 + 1, img.w - 1), min(y0 + 1, img.h - 1)
	p00 := to_f32(img.pixels[y0 * img.w + x0])
	p10 := to_f32(img.pixels[y0 * img.w + x1])
	p01 := to_f32(img.pixels[y1 * img.w + x0])
	p11 := to_f32(img.pixels[y1 * img.w + x1])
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
	x0 := clamp(int(math.floor(r.x)), 0, c.w)
	y0 := clamp(int(math.floor(r.y)), 0, c.h)
	x1 := clamp(int(math.ceil(r.x + r.w)), x0, c.w)
	y1 := clamp(int(math.ceil(r.y + r.h)), y0, c.h)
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

@(private)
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
clamp_radii :: proc(r: [4]f32, w, h: f32) -> [4]f32 {
	f: f32 = 1
	if s := r[0] + r[1]; s > w do f = min(f, w / s)
	if s := r[3] + r[2]; s > w do f = min(f, w / s)
	if s := r[0] + r[3]; s > h do f = min(f, h / s)
	if s := r[1] + r[2]; s > h do f = min(f, h / s)
	return r * f
}

// Pixel coverage of a rounded box at sample point (px, py): signed distance
// mapped to a 1px anti-aliasing ramp.
@(private)
coverage :: #force_inline proc(r: Rect, radii: [4]f32, px, py: f32) -> f32 {
	hw, hh := r.w / 2, r.h / 2
	qx := px - (r.x + hw)
	qy := py - (r.y + hh)
	rad: f32
	if qx < 0 {
		rad = radii[0] if qy < 0 else radii[3]
	} else {
		rad = radii[1] if qy < 0 else radii[2]
	}
	dx := abs(qx) - hw + rad
	dy := abs(qy) - hh + rad
	outside := math.sqrt(max(dx, 0) * max(dx, 0) + max(dy, 0) * max(dy, 0))
	d := min(max(dx, dy), 0) + outside - rad
	return clamp(0.5 - d, 0, 1)
}

// A box-shadow (see fill_shadow).
Shadow_Box :: struct {
	shape:     Rect,   // the shadow's box before blurring
	radii:     [4]f32,
	sigma:     f32,    // Gaussian sigma; 0 = sharp
	color:     [4]u8,  // straight alpha
	opacity:   f32,
	inset:     bool,
	box:       Rect,   // outer: the border box, cut out; inset: the padding box, filled
	box_radii: [4]f32,
}

// Draws a blurred rounded box: outside `box` for an outer shadow, inside it
// (where the blurred shape is not) for an inset one. The GPU shader
// computes the same function.
fill_shadow :: proc(c: ^Canvas, s: Shadow_Box) {
	col := premultiply(s.color, s.opacity)
	if col[3] <= 0 do return
	area := s.box
	if !s.inset {
		g := 3 * s.sigma + 1
		area = Rect{s.shape.x - g, s.shape.y - g, s.shape.w + 2 * g, s.shape.h + 2 * g}
	}
	shape_r := clamp_radii(s.radii, max(s.shape.w, 0), max(s.shape.h, 0))
	box_r := clamp_radii(s.box_radii, s.box.w, s.box.h)
	cx0, cy0, cx1, cy1 := drawable(c)
	x0 := max(int(math.floor(area.x)), cx0)
	y0 := max(int(math.floor(area.y)), cy0)
	x1 := min(int(math.ceil(area.x + area.w)), cx1)
	y1 := min(int(math.ceil(area.y + area.h)), cy1)
	for y in y0 ..< y1 {
		py := f32(y) + 0.5
		for x in x0 ..< x1 {
			px := f32(x) + 0.5
			a := blurred_box(s.shape, shape_r, s.sigma, px, py)
			if s.inset {
				a = (1 - a) * coverage(s.box, box_r, px, py)
			} else {
				a *= 1 - coverage(s.box, box_r, px, py)
			}
			if a > 0 do blend(&c.pixels[y * c.w + x], col, a)
		}
	}
}

// Coverage of rounded box `r` blurred by a Gaussian of `sigma` at (px, py):
// exact along x (erf), 4 samples within 3 sigma along y, the corner radius
// of the quadrant the point is in (Evan Wallace's rounded-box shadow).
blurred_box :: proc(r: Rect, radii: [4]f32, sigma, px, py: f32) -> f32 {
	if r.w <= 0 || r.h <= 0 do return 0
	if sigma < 0.01 do return coverage(r, radii, px, py)
	hw, hh := r.w / 2, r.h / 2
	qx := px - (r.x + hw)
	qy := py - (r.y + hh)
	corner: f32
	if qx < 0 {
		corner = radii[0] if qy < 0 else radii[3]
	} else {
		corner = radii[1] if qy < 0 else radii[2]
	}
	corner = min(corner, min(hw, hh))
	lo := clamp(-3 * sigma, qy - hh, qy + hh)
	hi := clamp(3 * sigma, qy - hh, qy + hh)
	step := (hi - lo) / 4
	y := lo + step / 2
	value: f32
	for _ in 0 ..< 4 {
		value += shadow_x(qx, qy - y, sigma, corner, hw, hh) * gaussian(y, sigma) * step
		y += step
	}
	return clamp(value, 0, 1)
}

@(private)
shadow_x :: #force_inline proc(x, y, sigma, corner, hw, hh: f32) -> f32 {
	delta := min(hh - corner - abs(y), 0)
	curved := hw - corner + math.sqrt(max(0, corner * corner - delta * delta))
	k := math.sqrt(f32(0.5)) / sigma
	return 0.5 * (erf((x + curved) * k) - erf((x - curved) * k))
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

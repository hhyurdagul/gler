package skald_raster

import "core:math"

// CSS filter functions (Filter Effects Level 1), applied in order to a
// premultiplied image. Color functions work on unpremultiplied sRGB values
// and clamp after each function.
Filter_Kind :: enum u8 {
	Blur,
	Brightness,
	Contrast,
	Drop_Shadow,
	Grayscale,
	Hue_Rotate,
	Invert,
	Opacity,
	Saturate,
	Sepia,
	Luminance_To_Alpha, // mask-mode: luminance (not a CSS function)
}

Filter_Op :: struct {
	kind:   Filter_Kind,
	amount: f32,    // blur and drop-shadow: Gaussian sigma (px); hue-rotate: degrees; else the factor
	offset: [2]f32, // drop-shadow (px)
	color:  [4]u8,  // drop-shadow, straight alpha
}

MAX_FILTERS :: 8

Filters :: struct {
	ops:   [MAX_FILTERS]Filter_Op,
	count: u8,
}

// How far the filters can move ink past what was drawn, per side (left, top,
// right, bottom), in px: a blur by 3 sigma, a shadow by its offset too.
filter_reach :: proc(f: ^Filters) -> [4]f32 {
	r: [4]f32
	for op in f.ops[:f.count] {
		#partial switch op.kind {
		case .Blur:
			r += 3 * op.amount
		case .Drop_Shadow:
			g := 3 * op.amount
			// The shadow sits under the image: what is already there keeps
			// its reach, the shadow adds its own.
			r = {max(r[0], r[0] + g - op.offset.x), max(r[1], r[1] + g - op.offset.y), max(r[2], r[2] + g + op.offset.x), max(r[3], r[3] + g + op.offset.y)}
		}
	}
	return {math.ceil(r[0]), math.ceil(r[1]), math.ceil(r[2]), math.ceil(r[3])}
}

// The 3x3 matrix and offsets (row-major: 3 rows of m0 m1 m2 offset) and the
// alpha factor of a color function.
color_matrix :: proc(op: Filter_Op) -> (m: [3][4]f32, alpha: f32) {
	a := op.amount
	alpha = 1
	switch op.kind {
	case .Grayscale:
		b := 1 - min(a, 1)
		m = {{0.2126 + 0.7874 * b, 0.7152 - 0.7152 * b, 0.0722 - 0.0722 * b, 0}, {0.2126 - 0.2126 * b, 0.7152 + 0.2848 * b, 0.0722 - 0.0722 * b, 0}, {0.2126 - 0.2126 * b, 0.7152 - 0.7152 * b, 0.0722 + 0.9278 * b, 0}}
	case .Sepia:
		b := 1 - min(a, 1)
		m = {{0.393 + 0.607 * b, 0.769 - 0.769 * b, 0.189 - 0.189 * b, 0}, {0.349 - 0.349 * b, 0.686 + 0.314 * b, 0.168 - 0.168 * b, 0}, {0.272 - 0.272 * b, 0.534 - 0.534 * b, 0.131 + 0.869 * b, 0}}
	case .Saturate:
		m = {{0.213 + 0.787 * a, 0.715 - 0.715 * a, 0.072 - 0.072 * a, 0}, {0.213 - 0.213 * a, 0.715 + 0.285 * a, 0.072 - 0.072 * a, 0}, {0.213 - 0.213 * a, 0.715 - 0.715 * a, 0.072 + 0.928 * a, 0}}
	case .Hue_Rotate:
		r := a * math.PI / 180
		c, s := math.cos(r), math.sin(r)
		m = {
			{0.213 + c * 0.787 - s * 0.213, 0.715 - c * 0.715 - s * 0.715, 0.072 - c * 0.072 + s * 0.928, 0},
			{0.213 - c * 0.213 + s * 0.143, 0.715 + c * 0.285 + s * 0.140, 0.072 - c * 0.072 - s * 0.283, 0},
			{0.213 - c * 0.213 - s * 0.787, 0.715 - c * 0.715 + s * 0.715, 0.072 + c * 0.928 + s * 0.072, 0},
		}
	case .Invert:
		k := min(a, 1)
		m = {{1 - 2 * k, 0, 0, k}, {0, 1 - 2 * k, 0, k}, {0, 0, 1 - 2 * k, k}}
	case .Brightness:
		m = {{a, 0, 0, 0}, {0, a, 0, 0}, {0, 0, a, 0}}
	case .Contrast:
		o := 0.5 - 0.5 * a
		m = {{a, 0, 0, o}, {0, a, 0, o}, {0, 0, a, o}}
	case .Opacity:
		m = {{1, 0, 0, 0}, {0, 1, 0, 0}, {0, 0, 1, 0}}
		alpha = min(a, 1)
	case .Blur, .Drop_Shadow, .Luminance_To_Alpha:
		m = {{1, 0, 0, 0}, {0, 1, 0, 0}, {0, 0, 1, 0}}
	}
	return
}

// A color function on one premultiplied pixel.
apply_color :: proc(p: [4]f32, m: [3][4]f32, alpha: f32) -> [4]f32 {
	if p.a <= 0 do return {}
	c := p.rgb / p.a
	out: [3]f32
	for row, k in m do out[k] = clamp(row[0] * c.r + row[1] * c.g + row[2] * c.b + row[3], 0, 1)
	a := p.a * alpha
	return {out.r * a, out.g * a, out.b * a, a}
}

@(private)
gaussian_kernel :: proc(sigma: f32, allocator := context.temp_allocator) -> []f32 {
	r := int(math.ceil(3 * sigma))
	k := make([]f32, 2 * r + 1, allocator)
	sum: f32
	for &v, j in k {
		d := f32(j - r)
		v = math.exp(-d * d / (2 * sigma * sigma))
		sum += v
	}
	for &v in k do v /= sum
	return k
}

// Index `i` reflected back into 0 ..< n, the edge pixel repeated (-1 is 0).
@(private)
mirror :: proc(i, n: int) -> int {
	m := i
	if m < 0 do m = -m - 1
	if m >= n do m = 2 * n - m - 1
	return clamp(m, 0, n - 1)
}

// Blurs `buf` (w x h, premultiplied) with a Gaussian of `sigma`; outside it
// is transparent, or (`mirror_edges`) its reflection.
@(private)
blur_buffer :: proc(buf: [][4]f32, w, h: int, sigma: f32, mirror_edges: bool) {
	if sigma < 0.01 do return
	k := gaussian_kernel(sigma)
	r := len(k) / 2
	tmp := make([][4]f32, w * h, context.temp_allocator)
	for y in 0 ..< h do for x in 0 ..< w {
		acc: [4]f32
		for v, j in k {
			sx := x + j - r
			if sx < 0 || sx >= w {
				if !mirror_edges do continue
				sx = mirror(sx, w)
			}
			acc += buf[y * w + sx] * v
		}
		tmp[y * w + x] = acc
	}
	for y in 0 ..< h do for x in 0 ..< w {
		acc: [4]f32
		for v, j in k {
			sy := y + j - r
			if sy < 0 || sy >= h {
				if !mirror_edges do continue
				sy = mirror(sy, h)
			}
			acc += tmp[sy * w + x] * v
		}
		buf[y * w + x] = acc
	}
}

// Applies `f` to `buf` (w x h, premultiplied, 0..1) in place.
filter_buffer :: proc(buf: [][4]f32, w, h: int, f: ^Filters, mirror_edges := false) {
	for op in f.ops[:f.count] {
		switch op.kind {
		case .Blur:
			blur_buffer(buf, w, h, op.amount, mirror_edges)
		case .Drop_Shadow:
			// The image's alpha, moved, blurred and colored, under the image.
			dx, dy := int(math.round(op.offset.x)), int(math.round(op.offset.y))
			shadow := make([][4]f32, w * h, context.temp_allocator)
			for y in 0 ..< h do for x in 0 ..< w {
				sx, sy := x - dx, y - dy
				if sx >= 0 && sx < w && sy >= 0 && sy < h do shadow[y * w + x].a = buf[sy * w + sx].a
			}
			blur_buffer(shadow, w, h, op.amount, false)
			ca := f32(op.color.a) / 255
			col := [3]f32{f32(op.color.r), f32(op.color.g), f32(op.color.b)} / 255
			for &p, k in buf {
				a := shadow[k].a * ca
				s := [4]f32{col.r * a, col.g * a, col.b * a, a}
				p = p + s * (1 - p.a)
			}
		case .Brightness, .Contrast, .Grayscale, .Hue_Rotate, .Invert, .Opacity, .Saturate, .Sepia:
			m, alpha := color_matrix(op)
			for &p in buf do p = apply_color(p, m, alpha)
		case .Luminance_To_Alpha:
			// feColorMatrix luminanceToAlpha, on premultiplied values: the
			// luminance times the alpha.
			for &p in buf {
				l := 0.2125 * p.r + 0.7154 * p.g + 0.0721 * p.b
				p = {l, l, l, l}
			}
		}
	}
}

// Filters the pixels of `c` within x0..x1, y0..y1 in place (the region must
// hold the filters' reach; outside it counts as transparent).
filter_region :: proc(px: [][4]u8, w: int, x0, y0, x1, y1: int, f: ^Filters) {
	rw, rh := x1 - x0, y1 - y0
	if rw <= 0 || rh <= 0 do return
	buf := make([][4]f32, rw * rh, context.temp_allocator)
	for y in 0 ..< rh do for x in 0 ..< rw {
		p := px[(y0 + y) * w + x0 + x]
		buf[y * rw + x] = {f32(p.r), f32(p.g), f32(p.b), f32(p.a)} / 255
	}
	filter_buffer(buf, rw, rh, f)
	for y in 0 ..< rh do for x in 0 ..< rw {
		o := buf[y * rw + x]
		px[(y0 + y) * w + x0 + x] = {u8(clamp(o.r, 0, 1) * 255 + 0.5), u8(clamp(o.g, 0, 1) * 255 + 0.5), u8(clamp(o.b, 0, 1) * 255 + 0.5), u8(clamp(o.a, 0, 1) * 255 + 0.5)}
	}
}

// backdrop-filter: `under` (the pixels under the box's group) within the
// rounded box `r` (local space under the canvas's transform), filtered with
// its edges mirrored, drawn into the canvas (the group) inside the box,
// anti-aliased.
filter_backdrop :: proc(c: ^Canvas, under: [][4]u8, r: Rect, radii: Radii, f: ^Filters) {
	b := affine_bounds(c.xf, r) if c.moved else r
	cx0, cy0, cx1, cy1 := drawable(c)
	x0, y0 := max(int(math.floor(b.x)), cx0), max(int(math.floor(b.y)), cy0)
	x1, y1 := min(int(math.ceil(b.x + b.w)), cx1), min(int(math.ceil(b.y + b.h)), cy1)
	rw, rh := x1 - x0, y1 - y0
	if rw <= 0 || rh <= 0 do return
	buf := make([][4]f32, rw * rh, context.temp_allocator)
	for y in 0 ..< rh do for x in 0 ..< rw {
		p := under[(y0 + y) * c.w + x0 + x]
		buf[y * rw + x] = {f32(p.r), f32(p.g), f32(p.b), f32(p.a)} / 255
	}
	filter_buffer(buf, rw, rh, f, true)
	cr := clamp_radii(radii, r.w, r.h)
	for y in 0 ..< rh do for x in 0 ..< rw {
		px, py := f32(x0 + x) + 0.5, f32(y0 + y) + 0.5
		l := local(c, px, py)
		cov := coverage_k(r, cr, l.x, l.y, c.k) * clip_mask(c, px, py)
		if cov <= 0 do continue
		k := (y0 + y) * c.w + x0 + x
		p := c.pixels[k]
		o := [4]f32{f32(p.r), f32(p.g), f32(p.b), f32(p.a)} / 255
		n := o + (buf[y * rw + x] - o) * cov
		c.pixels[k] = {u8(clamp(n.r, 0, 1) * 255 + 0.5), u8(clamp(n.g, 0, 1) * 255 + 0.5), u8(clamp(n.b, 0, 1) * 255 + 0.5), u8(clamp(n.a, 0, 1) * 255 + 0.5)}
	}
}

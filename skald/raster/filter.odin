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
			r += 3 * blur_sigma(op.amount)
		case .Drop_Shadow:
			g := 3 * blur_sigma(op.amount)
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

// The largest Gaussian sigma a blur uses, in device px; bigger ones blur by
// this much (Skia, and so Chromium, limits its blur image filter to 532). The
// GPU gets the clamped value too.
MAX_BLUR_SIGMA :: 532

// `sigma` limited to 0 ..= MAX_BLUR_SIGMA (NaN is 0).
blur_sigma :: #force_inline proc(sigma: f32) -> f32 {
	if sigma != sigma do return 0
	return clamp(sigma, 0, MAX_BLUR_SIGMA)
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

// One blur pass along lines of `n` pixels (`step` apart, `lines` of them,
// `line_step` apart; premultiplied colors, or alphas alone) with kernel `k`
// (2r+1 taps, `prefix` its running sums).
// Outside the line it is transparent, or (`mirror_edges`) its reflection.
// Only taps that land on the line are visited, so a kernel wider than the
// line costs no more than the line; with mirrored edges the taps are first
// folded into one weight per pixel of the line (the taps that all reflect to
// the same pixel, the far ones, are summed in one go), shared by every line.
@(private)
blur_pass :: proc(src, dst: []$T, n, lines, step, line_step: int, k, prefix: []f32, mirror_edges: bool) {
	r := len(k) / 2
	folded: []f32
	if mirror_edges do folded = make([]f32, n, context.temp_allocator)
	for x in 0 ..< n {
		// Tap j reads pixel x + j - r.
		j0, j1 := max(r - x, 0), min(n - 1 - x + r, 2 * r)
		w := k[j0:j1 + 1] if j1 >= j0 else nil
		first := x + j0 - r // the pixel of w[0]
		if mirror_edges {
			// Taps left of the line reflect (-n..-1 to n-1..0, -2n..-n-1 back
			// to 0..n-1), those further out all land on pixel 0; taps right of
			// it reflect (n..2n-1 to n-1..0), the rest land on 0.
			slice_sum :: proc(prefix: []f32, a, b: int) -> f32 {
				return prefix[b + 1] - prefix[a] if b >= a else 0
			}
			for &f in folded do f = 0
			for v, j in w do folded[first + j] = v
			hi := 2 * r
			if x - r < 0 {
				left_end := min(r - x - 1, hi) // sx <= -1
				beyond := min(r - x - 2 * n - 1, hi) // sx <= -2n-1
				second := min(r - x - n - 1, hi) // sx <= -n-1
				if beyond >= 0 do folded[0] += slice_sum(prefix, 0, beyond)
				for j in max(beyond + 1, 0) ..= second do folded[2 * n + (x + j - r)] += k[j]
				for j in max(second + 1, 0) ..= left_end do folded[-(x + j - r) - 1] += k[j]
			}
			if x + r > n - 1 {
				right_start := max(n - x + r, 0) // first sx >= n
				near_end := min(2 * n - 1 - x + r, hi) // sx <= 2n-1
				for j in right_start ..= near_end do folded[2 * n - (x + j - r) - 1] += k[j]
				if near_end + 1 <= hi do folded[0] += slice_sum(prefix, max(near_end + 1, 0), hi)
			}
			w, first = folded, 0
		}
		for l in 0 ..< lines {
			at := l * line_step + first * step
			acc: T
			for v, j in w do acc += src[at + j * step] * v
			dst[l * line_step + x * step] = acc
		}
	}
}

// Blurs `buf` (w x h, premultiplied colors, or alphas alone) with a
// Gaussian of `sigma` (at most MAX_BLUR_SIGMA); outside it is transparent,
// or (`mirror_edges`) its reflection.
@(private)
blur_buffer :: proc(buf: []$T, w, h: int, sigma_px: f32, mirror_edges: bool) {
	sigma := blur_sigma(sigma_px)
	if sigma < 0.01 do return
	k := gaussian_kernel(sigma)
	prefix := make([]f32, len(k) + 1, context.temp_allocator)
	for v, j in k do prefix[j + 1] = prefix[j] + v
	tmp := make([]T, w * h, context.temp_allocator)
	blur_pass(buf, tmp, w, h, 1, w, k, prefix, mirror_edges)
	blur_pass(tmp, buf, h, w, w, 1, k, prefix, mirror_edges)
}

// Applies `f` to `buf` (w x h, premultiplied, 0..1) in place.
filter_buffer :: proc(buf: [][4]f32, w, h: int, f: ^Filters, mirror_edges := false) {
	for op in f.ops[:f.count] {
		switch op.kind {
		case .Blur:
			blur_buffer(buf, w, h, op.amount, mirror_edges)
		case .Drop_Shadow:
			// The image's alpha, moved, blurred and colored, under the image.
			dx, dy := px_round(op.offset.x), px_round(op.offset.y)
			shadow := make([]f32, w * h, context.temp_allocator)
			for y in 0 ..< h do for x in 0 ..< w {
				sx, sy := x - dx, y - dy
				if sx >= 0 && sx < w && sy >= 0 && sy < h do shadow[y * w + x] = buf[sy * w + sx].a
			}
			blur_buffer(shadow, w, h, op.amount, false)
			ca := f32(op.color.a) / 255
			col := [3]f32{f32(op.color.r), f32(op.color.g), f32(op.color.b)} / 255
			for &p, k in buf {
				a := shadow[k] * ca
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
	if c.singular do return
	b := affine_bounds(c.xf, r) if c.moved else r
	cx0, cy0, cx1, cy1 := drawable(c)
	x0, y0 := max(px_floor(b.x), cx0), max(px_floor(b.y), cy0)
	x1, y1 := min(px_ceil(b.x + b.w), cx1), min(px_ceil(b.y + b.h), cy1)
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

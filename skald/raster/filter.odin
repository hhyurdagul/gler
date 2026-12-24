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

// How far past their reach (filter_reach) the filters take pixels in: what
// blurs on a smaller copy (blur_plan) reads whole texels of it, whose place
// follows from where the box it works in starts. 0: nothing does.
filters_resample :: proc(f: ^Filters) -> (px: f32) {
	for op in f.ops[:f.count] do if op.kind == .Blur || op.kind == .Drop_Shadow {
		// The top's Gaussian out to a whole texel, then one more to bring it
		// back to the px and the halvings' (under 1.5 of them).
		if p := blur_plan(op.amount, 1, 1); p.levels > 0 do px += 4 * f32(int(1) << uint(p.levels))
	}
	return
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
// With `shift` the image is taken moved along the line by as many pixels:
// what that moves past the line's ends is still read from there.
// Only taps that land on the line are visited, so a kernel wider than the
// line costs no more than the line; with mirrored edges the taps are first
// folded into one weight per pixel of the line (the taps that all reflect to
// the same pixel, the far ones, are summed in one go), shared by every line,
// and only the pixels they reach are read.
@(private)
blur_pass :: proc(src, dst: []$T, n, lines, step, line_step: int, k, prefix: []f32, mirror_edges: bool, shift := 0) {
	r := len(k) / 2
	folded: []f32
	if mirror_edges do folded = make([]f32, n, context.temp_allocator)
	for at in 0 ..< n {
		x := at - shift
		// Tap j reads pixel x + j - r.
		j0, j1 := max(r - x, 0), min(n - 1 - x + r, 2 * r)
		w := k[j0:j1 + 1] if j1 >= j0 else nil
		first := x + j0 - r // the pixel of w[0]
		if mirror_edges {
			// Taps left of the line reflect (-n..-1 to n-1..0, -2n..-n-1 back
			// to 0..n-1), those further out all land on pixel 0; taps right of
			// it reflect (n..2n-1 to n-1..0), the rest land on 0. `folded`
			// is all zeros but for lo ..= hi.
			slice_sum :: proc(prefix: []f32, a, b: int) -> f32 {
				return prefix[b + 1] - prefix[a] if b >= a else 0
			}
			lo, hi := first, first + len(w) - 1
			for v, j in w do folded[first + j] = v
			add :: #force_inline proc(folded: []f32, at: int, v: f32, lo, hi: ^int) {
				folded[at] += v
				lo^, hi^ = min(lo^, at), max(hi^, at)
			}
			last := 2 * r
			if x - r < 0 {
				left_end := min(r - x - 1, last) // sx <= -1
				beyond := min(r - x - 2 * n - 1, last) // sx <= -2n-1
				second := min(r - x - n - 1, last) // sx <= -n-1
				if beyond >= 0 do add(folded, 0, slice_sum(prefix, 0, beyond), &lo, &hi)
				for j in max(beyond + 1, 0) ..= second do add(folded, 2 * n + (x + j - r), k[j], &lo, &hi)
				for j in max(second + 1, 0) ..= left_end do add(folded, -(x + j - r) - 1, k[j], &lo, &hi)
			}
			if x + r > n - 1 {
				right_start := max(n - x + r, 0) // first sx >= n
				near_end := min(2 * n - 1 - x + r, last) // sx <= 2n-1
				for j in right_start ..= near_end do add(folded, 2 * n - (x + j - r) - 1, k[j], &lo, &hi)
				if near_end + 1 <= last do add(folded, 0, slice_sum(prefix, max(near_end + 1, 0), last), &lo, &hi)
			}
			w, first = folded[lo:hi + 1], lo
		}
		for l in 0 ..< lines {
			from := l * line_step + first * step
			acc: T
			for v, j in w do acc += src[from + j * step] * v
			dst[l * line_step + at * step] = acc
		}
		if mirror_edges do for &f in w do f = 0
	}
}

// Blurs `buf` (w x h, premultiplied colors, or alphas alone) with a
// Gaussian of `sigma` (at most MAX_BLUR_SIGMA); outside it is transparent,
// or (`mirror_edges`) its reflection. A large one goes through a pyramid
// (blur_plan). With `shift` (not with mirrored edges) the image is moved by
// as many px first: what that moves out of the buffer still blurs into it.
@(private)
blur_buffer :: proc(buf: []$T, w, h: int, sigma_px: f32, mirror_edges: bool, shift := [2]int{}) {
	sigma := blur_sigma(sigma_px)
	if sigma < 0.01 {
		if shift == {} do return
		src := make([]T, w * h, context.temp_allocator)
		copy(src, buf)
		for y in 0 ..< h do for x in 0 ..< w {
			sx, sy := x - shift.x, y - shift.y
			buf[y * w + x] = src[sy * w + sx] if sx >= 0 && sx < w && sy >= 0 && sy < h else {}
		}
		return
	}
	if p := blur_plan(sigma, w, h); p.levels > 0 {
		blur_pyramid(buf, w, h, p, mirror_edges, shift)
		return
	}
	k := gaussian_kernel(sigma)
	prefix := make([]f32, len(k) + 1, context.temp_allocator)
	for v, j in k do prefix[j + 1] = prefix[j] + v
	tmp := make([]T, w * h, context.temp_allocator)
	blur_pass(buf, tmp, w, h, 1, w, k, prefix, mirror_edges, shift.x)
	blur_pass(tmp, buf, h, w, w, 1, k, prefix, mirror_edges, shift.y)
}

// Large blurs (both renderers, the same steps): the image is halved
// `levels` times, each texel of a level the 4x4 texels under it weighted
// (1 3 3 1)/8 on each axis (a filter of variance 3/4 texel², so a level
// adds 3/4 · 4^(l-1) px²; it lets through little that could alias), then
// blurred there by the Gaussian `sigma` (its own texels), then brought back
// to the px bilinearly (which blurs by 1/6 of a top texel² on average).
// The variances add up to the blur's sigma². The top's Gaussian is at least
// BLUR_TOP_SIGMA texels, where linear interpolation is close to exact: the
// result is within 2/255 of the Gaussian (`blur_pass`'s, 3 sigma wide) on
// every channel, measured on edges, thin lines, dots and stripes (sigma 6
// to 532: tests/filter_test.odin). Each level covers what the next reads, so
// past the box the image is read as the blur reads it (transparent or
// mirrored) and nothing at a level's edge reaches the px.
//
// Level l's texel i (from its corner) is centered over texel 2i + 1.5 of
// level l - 1, so it reads that level's texels 2i ..< 2i + 4; level 1
// reads the px from `first` (the box's corner is px 0); a px x is level
// `levels`' (x + 0.5 + 2^levels (r + 1)) / 2^levels - 0.5, r the reach of
// the top's Gaussian (ceil(3 sigma)).
Blur_Plan :: struct {
	levels: int, // 0: a Gaussian on the px
	sigma:  f32, // the top level's Gaussian, in its texels
	first:  [2]int, // the first px level 1 reads, from the box's corner
	size:   [MAX_BLUR_LEVELS + 1][2]int, // the texels of each level (x, y); [0]: the px level 1 reads
}

MAX_BLUR_LEVELS :: 8
BLUR_TOP_SIGMA :: 3

// The pyramid for a blur of `sigma` px over a box of w x h px.
blur_plan :: proc(sigma: f32, w, h: int) -> (p: Blur_Plan) {
	s2 := f64(blur_sigma(sigma))
	s2 *= s2
	for l in 1 ..= MAX_BLUR_LEVELS {
		f := f64(int(1) << uint(2 * l))
		v := (s2 - (f - 1) / 4) / f - 1.0 / 6
		if v < BLUR_TOP_SIGMA * BLUR_TOP_SIGMA do break
		p.levels, p.sigma = l, f32(math.sqrt(v))
	}
	if p.levels == 0 do return
	step := 1 << uint(p.levels)
	r := int(math.ceil(3 * p.sigma))
	for n, axis in ([2]int{w, h}) {
		// The top covers what the px read (bilinear) and its Gaussian's reach.
		top := &p.size[p.levels][axis]
		top^ = int(math.floor((f64(n) - 0.5) / f64(step) + f64(r) + 0.5)) + r + 2
		for l := p.levels; l > 0; l -= 1 do p.size[l - 1][axis] = 2 * p.size[l][axis] + 2
		p.first[axis] = -(step - 1) - step * (r + 1)
	}
	return
}

// Where a blur reads px x of a line of n: x itself, its reflection
// (`mirror_edges`, as the GPU's filter_src: once off each edge, then
// clamped), or -1 (transparent) past the line.
@(private)
blur_source :: proc(x, n: int, mirror_edges: bool) -> int {
	if !mirror_edges do return x if x >= 0 && x < n else -1
	m := x
	if m < 0 do m = -m - 1
	if m > n - 1 do m = 2 * n - 1 - m
	return clamp(m, 0, n - 1)
}

// Values (0..1) rounded to 8 bits, as the GPU stores each step of a
// pyramid in its textures: the two renderers' results stay pixel-equal.
@(private)
as_texels :: proc(buf: []$T) {
	for &v in buf {
		when T == f32 {
			v = math.round(clamp(v, 0, 1) * 255) / 255
		} else {
			for &c in v do c = math.round(clamp(c, 0, 1) * 255) / 255
		}
	}
}

// `buf` moved by `shift` and blurred by plan `p` (blur_plan), in place.
@(private)
blur_pyramid :: proc(buf: []$T, w, h: int, p: Blur_Plan, mirror_edges: bool, shift := [2]int{}) {
	W :: [4]f32{0.125, 0.375, 0.375, 0.125}
	// Level 1 from the px, along x then y.
	n0, n1 := p.size[0], p.size[1]
	cols := make([]int, n0.x, context.temp_allocator)
	for &c, i in cols do c = blur_source(p.first.x + i - shift.x, w, mirror_edges)
	half := make([]T, n1.x * n0.y, context.temp_allocator)
	for y in 0 ..< n0.y {
		sy := blur_source(p.first.y + y - shift.y, h, mirror_edges)
		if sy < 0 do continue
		src := buf[sy * w:][:w]
		out := half[y * n1.x:][:n1.x]
		for &o, j in out {
			acc: T
			for wk, k in W do if c := cols[2 * j + k]; c >= 0 do acc += src[c] * wk
			o = acc
		}
	}
	// Halves `half` (cols x 2 rows + 2) along y.
	down_y :: proc(half: []$T, cols, rows: int, allocator := context.temp_allocator) -> []T {
		out := make([]T, cols * rows, allocator)
		for i in 0 ..< rows {
			o := out[i * cols:][:cols]
			for wk, k in W {
				row := half[(2 * i + k) * cols:][:cols]
				for &v, j in o do v += row[j] * wk
			}
		}
		return out
	}
	level := down_y(half, n1.x, n1.y)
	as_texels(level)
	for l in 2 ..= p.levels {
		n, m := p.size[l], p.size[l - 1]
		half = make([]T, n.x * m.y, context.temp_allocator)
		for y in 0 ..< m.y {
			src := level[y * m.x:][:m.x]
			for &o, j in half[y * n.x:][:n.x] {
				acc: T
				for wk, k in W do acc += src[2 * j + k] * wk
				o = acc
			}
		}
		level = down_y(half, n.x, n.y)
		as_texels(level)
	}
	// The Gaussian at the top, transparent past it.
	top := p.size[p.levels]
	k := gaussian_kernel(p.sigma)
	prefix := make([]f32, len(k) + 1, context.temp_allocator)
	for v, j in k do prefix[j + 1] = prefix[j] + v
	tmp := make([]T, top.x * top.y, context.temp_allocator)
	blur_pass(level, tmp, top.x, top.y, 1, top.x, k, prefix, false)
	as_texels(tmp)
	blur_pass(tmp, level, top.y, top.x, top.x, 1, k, prefix, false)
	as_texels(level)
	// Back to the px, bilinearly (as the GPU's FILTER_UP).
	step := f32(int(1) << uint(p.levels))
	off := step * f32(len(k) / 2 + 1)
	at :: #force_inline proc(x: int, step, off: f32) -> (int, f32) {
		u := (f32(x) + 0.5 + off) / step - 0.5
		i := math.floor(u)
		return int(i), u - i
	}
	xs := make([]int, w, context.temp_allocator)
	fxs := make([]f32, w, context.temp_allocator)
	for x in 0 ..< w do xs[x], fxs[x] = at(x, step, off)
	for y in 0 ..< h {
		i, fy := at(y, step, off)
		r0, r1 := level[i * top.x:][:top.x], level[(i + 1) * top.x:][:top.x]
		out := buf[y * w:][:w]
		for &o, x in out {
			j, fx := xs[x], fxs[x]
			a := r0[j] * (1 - fx) + r0[j + 1] * fx
			b := r1[j] * (1 - fx) + r1[j + 1] * fx
			o = a * (1 - fy) + b * fy
		}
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
			shadow := make([]f32, w * h, context.temp_allocator)
			for p, k in buf do shadow[k] = p.a
			blur_buffer(shadow, w, h, op.amount, false, {px_round(op.offset.x), px_round(op.offset.y)})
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

// Filters the pixels of `c` within `r` (x0, y0, x1, y1) in place (the region
// must hold the filters' reach; outside it counts as transparent).
filter_region :: proc(c: ^Canvas, r: [4]int, f: ^Filters) {
	x0, y0, x1, y1 := r[0], r[1], r[2], r[3]
	rw, rh := x1 - x0, y1 - y0
	if rw <= 0 || rh <= 0 do return
	buf := make([][4]f32, rw * rh, context.temp_allocator)
	for y in 0 ..< rh do for x in 0 ..< rw {
		p := c.pixels[px_at(c, x0 + x, y0 + y)]
		buf[y * rw + x] = {f32(p.r), f32(p.g), f32(p.b), f32(p.a)} / 255
	}
	filter_buffer(buf, rw, rh, f)
	for y in 0 ..< rh do for x in 0 ..< rw {
		o := buf[y * rw + x]
		c.pixels[px_at(c, x0 + x, y0 + y)] = {u8(clamp(o.r, 0, 1) * 255 + 0.5), u8(clamp(o.g, 0, 1) * 255 + 0.5), u8(clamp(o.b, 0, 1) * 255 + 0.5), u8(clamp(o.a, 0, 1) * 255 + 0.5)}
	}
}

// backdrop-filter: `under` (the pixels under the box's group) within the
// rounded box `r` (local space under the canvas's transform), filtered with
// its edges mirrored, drawn into the canvas (the group) inside the box,
// anti-aliased.
filter_backdrop :: proc(c, under: ^Canvas, r: Rect, radii: Radii, f: ^Filters) {
	if c.singular do return
	b := affine_bounds(c.xf, r) if c.moved else r
	cx0, cy0, cx1, cy1 := drawable(c)
	x0, y0 := max(px_floor(b.x), cx0), max(px_floor(b.y), cy0)
	x1, y1 := min(px_ceil(b.x + b.w), cx1), min(px_ceil(b.y + b.h), cy1)
	rw, rh := x1 - x0, y1 - y0
	if rw <= 0 || rh <= 0 do return
	buf := make([][4]f32, rw * rh, context.temp_allocator)
	for y in 0 ..< rh do for x in 0 ..< rw {
		p := under.pixels[px_at(under, x0 + x, y0 + y)]
		buf[y * rw + x] = {f32(p.r), f32(p.g), f32(p.b), f32(p.a)} / 255
	}
	filter_buffer(buf, rw, rh, f, true)
	for y in 0 ..< rh do for x in 0 ..< rw {
		px, py := f32(x0 + x) + 0.5, f32(y0 + y) + 0.5
		l := local(c, px, py)
		cov := coverage_m(r, radii, l.x, l.y, ramp_of(c.inv)) * clip_mask(c, px, py)
		if cov <= 0 do continue
		k := px_at(c, x0 + x, y0 + y)
		p := c.pixels[k]
		o := [4]f32{f32(p.r), f32(p.g), f32(p.b), f32(p.a)} / 255
		n := o + (buf[y * rw + x] - o) * cov
		c.pixels[k] = {u8(clamp(n.r, 0, 1) * 255 + 0.5), u8(clamp(n.g, 0, 1) * 255 + 0.5), u8(clamp(n.b, 0, 1) * 255 + 0.5), u8(clamp(n.a, 0, 1) * 255 + 0.5)}
	}
}

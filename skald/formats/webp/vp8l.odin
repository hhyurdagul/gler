package skald_webp

import "base:runtime"
import prefix "../prefix"

// WebP lossless (VP8L, RFC 9649 section 3): ARGB pixels, transformed, then
// coded with LZ77 references, a color cache and prefix codes that change
// across the image.

@(private)
Lossless :: struct {
	r:          prefix.Bit_Reader,
	allocator:  runtime.Allocator,
	transforms: [4]Transform,
	ntrans:     int,
	seen:       bit_set[0 ..< 4],
}

@(private)
Transform :: struct {
	kind:  int, // 0 predictor, 1 color, 2 subtract green, 3 color indexing
	bits:  uint,
	xsize: int, // the width it applies to
	data:  []u32, // its sub-image, or the color table (256 entries, or as many as the packing allows)
}

// A prefix code group: green (with the length and cache codes), red,
// blue, alpha and distance.
@(private)
Group :: [5]prefix.Code

@(private)
ALPHABET := [5]int{256 + 24, 256, 256, 256, 40}

@(private)
DISTANCE_MAP := [120][2]i8 {
	{0, 1}, {1, 0}, {1, 1}, {-1, 1}, {0, 2}, {2, 0}, {1, 2}, {-1, 2},
	{2, 1}, {-2, 1}, {2, 2}, {-2, 2}, {0, 3}, {3, 0}, {1, 3}, {-1, 3},
	{3, 1}, {-3, 1}, {2, 3}, {-2, 3}, {3, 2}, {-3, 2}, {0, 4}, {4, 0},
	{1, 4}, {-1, 4}, {4, 1}, {-4, 1}, {3, 3}, {-3, 3}, {2, 4}, {-2, 4},
	{4, 2}, {-4, 2}, {0, 5}, {3, 4}, {-3, 4}, {4, 3}, {-4, 3}, {5, 0},
	{1, 5}, {-1, 5}, {5, 1}, {-5, 1}, {2, 5}, {-2, 5}, {5, 2}, {-5, 2},
	{4, 4}, {-4, 4}, {3, 5}, {-3, 5}, {5, 3}, {-5, 3}, {0, 6}, {6, 0},
	{1, 6}, {-1, 6}, {6, 1}, {-6, 1}, {2, 6}, {-2, 6}, {6, 2}, {-6, 2},
	{4, 5}, {-4, 5}, {5, 4}, {-5, 4}, {3, 6}, {-3, 6}, {6, 3}, {-6, 3},
	{0, 7}, {7, 0}, {1, 7}, {-1, 7}, {5, 5}, {-5, 5}, {7, 1}, {-7, 1},
	{4, 6}, {-4, 6}, {6, 4}, {-6, 4}, {2, 7}, {-2, 7}, {7, 2}, {-7, 2},
	{3, 7}, {-3, 7}, {7, 3}, {-7, 3}, {5, 6}, {-5, 6}, {6, 5}, {-6, 5},
	{8, 0}, {4, 7}, {-4, 7}, {7, 4}, {-7, 4}, {8, 1}, {8, 2}, {6, 6},
	{-6, 6}, {8, 3}, {5, 7}, {-5, 7}, {7, 5}, {-7, 5}, {8, 4}, {6, 7},
	{-6, 7}, {7, 6}, {-7, 6}, {8, 5}, {7, 7}, {-7, 7}, {8, 6}, {8, 7},
}

@(private)
CODE_LENGTH_ORDER := [19]u8{17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15}

@(private)
div_up :: #force_inline proc(n: int, bits: uint) -> int {
	return (n + 1 << bits - 1) >> bits
}

// A VP8L chunk's image (its 5-byte header first) as ARGB pixels on
// `allocator`; the rest of its memory is temporary.
@(private)
decode_vp8l :: proc(data: []u8, allocator: runtime.Allocator) -> (argb: []u32, w, h: int, err: string) {
	if len(data) < 5 || data[0] != 0x2f do return nil, 0, 0, "damaged WebP image (not a lossless bitstream)"
	d := Lossless{r = prefix.reader(data[1:]), allocator = context.temp_allocator}
	w = int(prefix.read(&d.r, 14)) + 1
	h = int(prefix.read(&d.r, 14)) + 1
	prefix.skip(&d.r, 1) // alpha is used: a hint
	if prefix.read(&d.r, 3) != 0 do return nil, 0, 0, "damaged WebP image (unknown lossless version)"
	argb, err = decode_lossless_stream(&d, w, h, allocator)
	return argb, w, h, err
}

// An image stream of w × h ARGB pixels (an ALPH chunk's is one without a
// header) on `allocator`, its transforms undone.
@(private)
decode_lossless_stream :: proc(d: ^Lossless, w, h: int, allocator: runtime.Allocator) -> ([]u32, string) {
	if w * h > MAX_PIXELS do return nil, "WebP image too large"
	xsize := w
	for prefix.read(&d.r, 1) == 1 {
		kind := int(prefix.read(&d.r, 2))
		if kind in d.seen do return nil, "damaged WebP image (a transform twice)"
		d.seen += {kind}
		t := Transform{kind = kind, xsize = xsize}
		switch kind {
		case 0, 1:
			t.bits = uint(prefix.read(&d.r, 3)) + 2
			sub, err := decode_entropy_image(d, div_up(xsize, t.bits), div_up(h, t.bits))
			if err != "" do return nil, err
			t.data = sub
		case 3:
			n := int(prefix.read(&d.r, 8)) + 1
			t.bits = 3 if n <= 2 else 2 if n <= 4 else 1 if n <= 16 else 0
			table, err := decode_entropy_image(d, n, 1)
			if err != "" do return nil, err
			// Delta-coded; the table is padded with transparent black for
			// any index the packing can give.
			full, merr := make([]u32, 1 << (8 >> t.bits), d.allocator)
			if merr != nil do return nil, "WebP image too large"
			full[0] = table[0]
			for k in 1 ..< n do full[k] = add_pixels(full[k - 1], table[k])
			t.data = full
			xsize = div_up(xsize, t.bits)
		}
		d.transforms[d.ntrans] = t
		d.ntrans += 1
	}
	// Color indexing makes the pixels wider: until then they sit at the end
	// of the image, where undoing it reads each before writing over it.
	pixels, merr := make([]u32, w * h, allocator)
	if merr != nil do return nil, "WebP image too large"
	packed := pixels[w * h - xsize * h:]
	if _, err := decode_entropy_image(d, xsize, h, packed); err != "" {
		delete(pixels, allocator)
		return nil, err
	}
	// Undone last first.
	for k := d.ntrans - 1; k >= 0; k -= 1 {
		t := &d.transforms[k]
		switch t.kind {
		case 0: inverse_predictor(t, packed, h)
		case 1: inverse_color(t, packed, h)
		case 2:
			for &p in packed {
				g := p >> 8 & 0xff
				p = p & 0xff00ff00 | ((p >> 16 & 0xff + g) & 0xff) << 16 | (p & 0xff + g) & 0xff
			}
		case 3:
			inverse_indexing(t, packed, pixels, h)
			packed = pixels
		}
	}
	return pixels, ""
}

// Per channel sum, modulo 256.
@(private)
add_pixels :: #force_inline proc(a, b: u32) -> u32 {
	ag := (a & 0xff00ff00) + (b & 0xff00ff00)
	rb := (a & 0x00ff00ff) + (b & 0x00ff00ff)
	return ag & 0xff00ff00 | rb & 0x00ff00ff
}

// An entropy-coded image of xsize × ysize: with a color cache maybe, and (the
// ARGB image, decoded into `main`) prefix code groups that change across it.
@(private)
decode_entropy_image :: proc(d: ^Lossless, xsize, ysize: int, main: []u32 = nil) -> ([]u32, string) {
	r := &d.r
	cache_bits: uint
	if prefix.read(r, 1) == 1 {
		cache_bits = uint(prefix.read(r, 4))
		if cache_bits < 1 || cache_bits > 11 do return nil, "damaged WebP image (color cache size)"
	}
	// Which group each block of 1 << meta_bits pixels uses.
	meta: []u32
	meta_bits: uint
	meta_w := 1
	ngroups := 1
	mapping: []i32
	if main != nil && prefix.read(r, 1) == 1 {
		meta_bits = uint(prefix.read(r, 3)) + 2
		meta_w = div_up(xsize, meta_bits)
		err: string
		meta, err = decode_entropy_image(d, meta_w, div_up(ysize, meta_bits))
		if err != "" do return nil, err
		most := 0
		for &m in meta {
			m = m >> 8 & 0xffff
			most = max(most, int(m))
		}
		ngroups = most + 1
		// Only the groups some block uses are kept (the others are read past).
		merr: runtime.Allocator_Error
		mapping, merr = make([]i32, ngroups, d.allocator)
		if merr != nil do return nil, "WebP image too large"
		for &m in mapping do m = -1
		used: i32
		for &m in meta {
			if mapping[m] < 0 {
				mapping[m] = used
				used += 1
			}
			m = u32(mapping[m])
		}
	}
	if r.past_end do return nil, "damaged WebP image (truncated)"
	nused := ngroups
	if mapping != nil {
		nused = 0
		for m in mapping do if m >= 0 do nused += 1
	}
	groups, gerr := make([]Group, nused, d.allocator)
	if gerr != nil do return nil, "WebP image too large"
	lengths := make([]u8, ALPHABET[0] + (1 << cache_bits if cache_bits > 0 else 0), context.temp_allocator)
	skipped: Group
	for g in 0 ..< ngroups {
		into := &skipped
		if mapping == nil do into = &groups[g]
		else if mapping[g] >= 0 do into = &groups[mapping[g]]
		for k in 0 ..< 5 {
			size := ALPHABET[k]
			if k == 0 && cache_bits > 0 do size += 1 << cache_bits
			if err := read_code(r, &into[k], lengths[:size], d.allocator); err != "" do return nil, err
		}
	}
	return decode_pixels(d, xsize, ysize, main, groups, meta, meta_bits, meta_w, cache_bits)
}

// Reads a prefix code's lengths (RFC 9649, 3.7.2.1) and builds it.
@(private)
read_code :: proc(r: ^prefix.Bit_Reader, c: ^prefix.Code, lengths: []u8, allocator: runtime.Allocator) -> string {
	for &l in lengths do l = 0
	if prefix.read(r, 1) == 1 { // simple: one or two symbols
		two := prefix.read(r, 1) == 1
		s0 := int(prefix.read(r, 8 if prefix.read(r, 1) == 1 else 1))
		// A symbol past the alphabet is left out (as libwebp does).
		if s0 < len(lengths) do lengths[s0] = 1
		if two {
			s1 := int(prefix.read(r, 8))
			if s1 < len(lengths) do lengths[s1] = 1
		}
	} else {
		cl_lengths: [19]u8
		ncodes := int(prefix.read(r, 4)) + 4 // (a range's end is evaluated each time round)
		for k in 0 ..< ncodes do cl_lengths[CODE_LENGTH_ORDER[k]] = u8(prefix.read(r, 3))
		cl: prefix.Code
		if !prefix.build(&cl, cl_lengths[:], context.temp_allocator) do return "damaged WebP image (prefix code)"
		max_symbol := len(lengths)
		if prefix.read(r, 1) == 1 {
			max_symbol = 2 + int(prefix.read(r, 2 + 2 * uint(prefix.read(r, 3))))
			if max_symbol > len(lengths) do return "damaged WebP image (prefix code)"
		}
		prev := u8(8)
		for s := 0; s < len(lengths); {
			if max_symbol == 0 do break
			max_symbol -= 1
			l := prefix.decode(r, &cl)
			if l < 16 {
				lengths[s] = u8(l)
				s += 1
				if l != 0 do prev = u8(l)
				continue
			}
			repeat: int
			fill := u8(0)
			switch l {
			case 16: repeat, fill = 3 + int(prefix.read(r, 2)), prev
			case 17: repeat = 3 + int(prefix.read(r, 3))
			case:    repeat = 11 + int(prefix.read(r, 7))
			}
			if s + repeat > len(lengths) do return "damaged WebP image (prefix code)"
			for _ in 0 ..< repeat {
				lengths[s] = fill
				s += 1
			}
		}
	}
	if r.past_end || !prefix.build(c, lengths, allocator) do return "damaged WebP image (prefix code)"
	return ""
}

// The LZ77-coded pixels of an entropy-coded image, in `into` if given.
@(private)
decode_pixels :: proc(d: ^Lossless, xsize, ysize: int, into: []u32, groups: []Group, meta: []u32, meta_bits: uint, meta_w: int, cache_bits: uint) -> ([]u32, string) {
	r := &d.r
	n := xsize * ysize
	out := into
	if out == nil {
		merr: runtime.Allocator_Error
		out, merr = make([]u32, n, d.allocator)
		if merr != nil do return nil, "WebP image too large"
	}
	cache: []u32
	if cache_bits > 0 do cache = make([]u32, 1 << cache_bits, context.temp_allocator)
	cached := 0 // pixels before this one are in the cache
	shift := 32 - cache_bits
	group := &groups[0]
	for p := 0; p < n; {
		x, y := p % xsize, p / xsize
		if meta != nil && (x & (1 << meta_bits - 1)) == 0 do group = &groups[meta[(y >> meta_bits) * meta_w + x >> meta_bits]]
		s := prefix.decode(r, &group[0])
		switch {
		case s < 256:
			red := u32(prefix.decode(r, &group[1]))
			blue := u32(prefix.decode(r, &group[2]))
			alpha := u32(prefix.decode(r, &group[3]))
			out[p] = alpha << 24 | red << 16 | u32(s) << 8 | blue
			p += 1
		case s < 256 + 24:
			length := prefix_value(r, s - 256)
			dist := prefix_value(r, prefix.decode(r, &group[4]))
			if dist <= 120 {
				o := DISTANCE_MAP[dist - 1]
				dist = max(int(o[0]) + int(o[1]) * xsize, 1)
			} else {
				dist -= 120
			}
			if dist > p || length > n - p do return nil, "damaged WebP image (a reference out of the image)"
			for k in 0 ..< length do out[p + k] = out[p + k - dist]
			p += length
			if meta != nil && p < n {
				// The block the copy ended in: the next pixel looks it up.
				px, py := p % xsize, p / xsize
				group = &groups[meta[(py >> meta_bits) * meta_w + px >> meta_bits]]
			}
		case:
			k := s - 256 - 24
			if k >= len(cache) do return nil, "damaged WebP image (color cache)"
			out[p] = cache[k]
			p += 1
		}
		if r.past_end do return nil, "damaged WebP image (truncated)"
		if cache != nil do for ; cached < p; cached += 1 do cache[(0x1e35a7bd * out[cached]) >> shift] = out[cached]
	}
	return out, ""
}

// A length or distance from its prefix code and extra bits (3.6.2.2).
@(private)
prefix_value :: proc(r: ^prefix.Bit_Reader, code: int) -> int {
	if code < 4 do return code + 1
	extra := uint(code - 2) >> 1
	offset := (2 + code & 1) << extra
	return offset + int(prefix.read(r, extra)) + 1
}

@(private)
inverse_predictor :: proc(t: ^Transform, px: []u32, h: int) {
	w := t.xsize
	tiles := div_up(w, t.bits)
	for y in 0 ..< h {
		row := px[y * w:][:w]
		if y == 0 {
			row[0] = add_pixels(row[0], 0xff000000)
			for x in 1 ..< w do row[x] = add_pixels(row[x], row[x - 1])
			continue
		}
		up := px[(y - 1) * w:]
		row[0] = add_pixels(row[0], up[0])
		modes := t.data[(y >> t.bits) * tiles:]
		for x in 1 ..< w {
			l, tp, tl := row[x - 1], up[x], up[x - 1]
			tr := up[x + 1] // past the row's end: the row's first pixel (the next in memory)
			pred: u32
			switch modes[x >> t.bits] >> 8 & 0xf {
			case 0:  pred = 0xff000000
			case 1:  pred = l
			case 2:  pred = tp
			case 3:  pred = tr
			case 4:  pred = tl
			case 5:  pred = average2(average2(l, tr), tp)
			case 6:  pred = average2(l, tl)
			case 7:  pred = average2(l, tp)
			case 8:  pred = average2(tl, tp)
			case 9:  pred = average2(tp, tr)
			case 10: pred = average2(average2(l, tl), average2(tp, tr))
			case 11: pred = select(l, tp, tl)
			case 12: pred = clamp_add_subtract_full(l, tp, tl)
			case 13: pred = clamp_add_subtract_half(average2(l, tp), tl)
			case:    pred = 0xff000000 // 14 and 15 are not used; read as 0
			}
			row[x] = add_pixels(row[x], pred)
		}
	}
}

@(private)
average2 :: #force_inline proc(a, b: u32) -> u32 {
	return ((a ~ b) & 0xfefefefe) >> 1 + (a & b)
}

@(private)
channel :: #force_inline proc(p: u32, k: uint) -> int {
	return int(p >> (8 * k) & 0xff)
}

@(private)
@(require_results)
select :: proc(l, t, tl: u32) -> u32 {
	pl, pt := 0, 0
	for k in uint(0) ..< 4 {
		est := channel(l, k) + channel(t, k) - channel(tl, k)
		pl += abs(est - channel(l, k))
		pt += abs(est - channel(t, k))
	}
	return l if pl < pt else t
}

@(private)
clamp_add_subtract_full :: proc(a, b, c: u32) -> u32 {
	out: u32
	for k in uint(0) ..< 4 do out |= u32(clamp(channel(a, k) + channel(b, k) - channel(c, k), 0, 255)) << (8 * k)
	return out
}

@(private)
clamp_add_subtract_half :: proc(a, b: u32) -> u32 {
	out: u32
	for k in uint(0) ..< 4 {
		ca := channel(a, k)
		out |= u32(clamp(ca + (ca - channel(b, k)) / 2, 0, 255)) << (8 * k)
	}
	return out
}

@(private)
inverse_color :: proc(t: ^Transform, px: []u32, h: int) {
	w := t.xsize
	tiles := div_up(w, t.bits)
	delta :: #force_inline proc(t: u32, c: u32) -> i32 {
		return (i32(i8(t)) * i32(i8(c))) >> 5
	}
	for y in 0 ..< h {
		row := px[y * w:][:w]
		elems := t.data[(y >> t.bits) * tiles:]
		for &p, x in row {
			e := elems[x >> t.bits]
			g2r, g2b, r2b := e & 0xff, e >> 8 & 0xff, e >> 16 & 0xff
			g := p >> 8 & 0xff
			red := i32(p >> 16 & 0xff) + delta(g2r, g)
			blue := i32(p & 0xff) + delta(g2b, g)
			blue += delta(r2b, u32(red) & 0xff)
			p = p & 0xff00ff00 | (u32(red) & 0xff) << 16 | u32(blue) & 0xff
		}
	}
}

@(private)
inverse_indexing :: proc(t: ^Transform, packed, out: []u32, h: int) {
	w := t.xsize
	pw := div_up(w, t.bits)
	bpp := uint(8) >> t.bits
	mask := u32(1) << bpp - 1
	for y in 0 ..< h {
		src := packed[y * pw:][:pw]
		dst := out[y * w:][:w]
		for &o, x in dst {
			g := src[x >> t.bits] >> 8 & 0xff
			o = t.data[g >> (uint(x & (1 << t.bits - 1)) * bpp) & mask]
		}
	}
}

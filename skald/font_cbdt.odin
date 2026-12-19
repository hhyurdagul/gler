package skald

// Reader for color bitmap glyphs in CBLC/CBDT (e.g. Noto Color Emoji), which
// stb_truetype cannot render. It only locates each glyph's PNG and metrics;
// decoding the PNG is left to the caller.

// The CBLC (strike and index) and CBDT (image data) tables.
@(private)
Cbdt :: struct {
	cblc:      []byte,
	cbdt:      []byte,
	num_sizes: int, // BitmapSize records, all within `cblc`
}

// A color glyph's PNG at one strike.
@(private)
Cbdt_Glyph :: struct {
	png:       []byte, // slice into the CBDT table (not copied)
	ppem:      f32, // the strike's ppem: the bitmap's px per em
	width:     i32, // bitmap size in strike px
	height:    i32,
	bearing_x: i32, // left edge from the pen, strike px
	bearing_y: i32, // top edge above the baseline, strike px (y up)
	advance:   i32, // strike px
	// An 'sbix' glyph (font_sbix.odin): `bearing_y` is the bitmap's bottom
	// edge above the baseline, as the table gives it (color_glyph moves it
	// to the top edge once the image is decoded), the image a PNG or JPEG.
	sbix:      bool,
}

@(private)
CBLC_SIZE_RECORD :: 48

// `cblc` and `cbdt` are the whole CBLC and CBDT tables (slices of the font file).
@(private)
cbdt_init :: proc(cblc, cbdt: []byte) -> (Cbdt, bool) {
	major, ok_major := sfnt_u16(cblc, 0)
	count, ok_count := sfnt_u32(cblc, 4)
	if !ok_major || !ok_count || (major != 2 && major != 3) || len(cbdt) < 4 {
		return {}, false
	}
	// Compared in u64 so a huge count cannot overflow the size check.
	if 8 + u64(count) * CBLC_SIZE_RECORD > u64(len(cblc)) {
		return {}, false
	}
	return Cbdt{cblc = cblc, cbdt = cbdt, num_sizes = int(count)}, true
}

// Glyph `glyph` from the strike best for `ppem` (the smallest strike with
// ppemY >= ppem, else the largest), or false when no strike has it.
@(private)
cbdt_glyph :: proc(c: ^Cbdt, glyph: int, ppem: f32) -> (Cbdt_Glyph, bool) {
	best: Cbdt_Glyph
	found := false
	for i in 0 ..< c.num_sizes {
		g, ok := cbdt_strike_glyph(c, i, glyph)
		if !ok {
			continue
		}
		better: bool
		if !found {
			better = true
		} else if (g.ppem >= ppem) != (best.ppem >= ppem) {
			better = g.ppem >= ppem
		} else if g.ppem >= ppem {
			better = g.ppem < best.ppem
		} else {
			better = g.ppem > best.ppem
		}
		if better {
			best, found = g, true
		}
	}
	return best, found
}

// Whether any strike has `glyph`.
@(private)
cbdt_has :: proc(c: ^Cbdt, glyph: int) -> bool {
	for i in 0 ..< c.num_sizes {
		if _, ok := cbdt_strike_glyph(c, i, glyph); ok {
			return true
		}
	}
	return false
}

// Glyph `glyph` in strike `strike`: finds its index subtable, then decodes the
// image record it points to (formats 17, 18 and 19, the PNG ones).
@(private)
cbdt_strike_glyph :: proc(c: ^Cbdt, strike, glyph: int) -> (Cbdt_Glyph, bool) {
	if glyph < 0 || glyph > 0xffff {
		return {}, false
	}
	rec := 8 + strike * CBLC_SIZE_RECORD
	start, _ := sfnt_u16(c.cblc, rec + 40)
	end, _ := sfnt_u16(c.cblc, rec + 42)
	if glyph < int(start) || glyph > int(end) {
		return {}, false
	}
	ppem_y, _ := sfnt_u8(c.cblc, rec + 45)
	if ppem_y == 0 {
		return {}, false // a strike of no size: paint divides by its ppem
	}
	array_off, _ := sfnt_u32(c.cblc, rec)
	num_subtables, _ := sfnt_u32(c.cblc, rec + 8)
	// Offsets are checked against the table before becoming ints, which are
	// 32-bit on wasm.
	if u64(array_off) >= u64(len(c.cblc)) {
		return {}, false
	}
	arr := int(array_off)

	for i in 0 ..< int(num_subtables) {
		entry := arr + i * 8
		first, ok_first := sfnt_u16(c.cblc, entry)
		last, ok_last := sfnt_u16(c.cblc, entry + 2)
		add, ok_add := sfnt_u32(c.cblc, entry + 4)
		if !ok_first || !ok_last || !ok_add {
			return {}, false
		}
		if glyph < int(first) || glyph > int(last) {
			continue
		}
		if u64(arr) + u64(add) >= u64(len(c.cblc)) {
			return {}, false
		}
		sub := arr + int(add)
		image_format, _ := sfnt_u16(c.cblc, sub + 2)
		img, size, metrics, has_metrics, ok := cbdt_locate(c.cblc, sub, glyph, int(first), int(last))
		if !ok {
			return {}, false
		}
		g: Cbdt_Glyph
		g, ok = cbdt_image(c.cbdt, img, size, image_format, metrics, has_metrics)
		g.ppem = f32(ppem_y)
		return g, ok
	}
	return {}, false
}

// Big glyph metrics: height, width, horiBearingX, horiBearingY, horiAdvance
// (the vertical ones are unused).
@(private)
Cbdt_Metrics :: struct {
	height, width:        i32,
	bearing_x, bearing_y: i32,
	advance:              i32,
}

// The image record of `glyph` in the index subtable at `sub` (offset in CBLC):
// its offset and size in CBDT, plus the subtable's shared metrics when the
// index format carries them (2 and 5). Offsets are u64 so that malformed
// values cannot wrap.
@(private)
cbdt_locate :: proc(cblc: []byte, sub, glyph, first, last: int) -> (offset, size: u64, metrics: Cbdt_Metrics, has_metrics, ok: bool) {
	index_format, ok_index := sfnt_u16(cblc, sub)
	data_off, ok_data := sfnt_u32(cblc, sub + 4)
	if !ok_index || !ok_data {
		return
	}
	base := u64(data_off)
	body := sub + 8
	switch index_format {
	case 1, 3:
		// Offsets per glyph from `first`; the next one gives the size.
		i := glyph - first
		a, b: u64
		if index_format == 1 {
			a32, ok_a := sfnt_u32(cblc, body + i * 4)
			b32, ok_b := sfnt_u32(cblc, body + (i + 1) * 4)
			if !ok_a || !ok_b {
				return
			}
			a, b = u64(a32), u64(b32)
		} else {
			a16, ok_a := sfnt_u16(cblc, body + i * 2)
			b16, ok_b := sfnt_u16(cblc, body + (i + 1) * 2)
			if !ok_a || !ok_b {
				return
			}
			a, b = u64(a16), u64(b16)
		}
		// An empty range marks a glyph absent from this strike.
		if b <= a {
			return
		}
		return base + a, b - a, {}, false, true
	case 2:
		image_size, ok_size := sfnt_u32(cblc, body)
		m, ok_m := cbdt_big_metrics(cblc, body + 4)
		if !ok_size || !ok_m || image_size == 0 {
			return
		}
		return base + u64(glyph - first) * u64(image_size), u64(image_size), m, true, true
	case 4:
		// Sparse (glyphID, offset) pairs sorted by glyph id, plus one end pair.
		n32, ok_n := sfnt_u32(cblc, body)
		if !ok_n || u64(n32) > u64(last - first + 1) {
			return
		}
		n := int(n32)
		pairs := body + 4
		lo, hi := 0, n
		for lo < hi {
			mid := (lo + hi) / 2
			id, ok_id := sfnt_u16(cblc, pairs + mid * 4)
			if !ok_id {
				return
			}
			if int(id) < glyph {
				lo = mid + 1
			} else {
				hi = mid
			}
		}
		id, ok_id := sfnt_u16(cblc, pairs + lo * 4)
		a, ok_a := sfnt_u16(cblc, pairs + lo * 4 + 2)
		b, ok_b := sfnt_u16(cblc, pairs + (lo + 1) * 4 + 2)
		if lo >= n || !ok_id || !ok_a || !ok_b || int(id) != glyph || b <= a {
			return
		}
		return base + u64(a), u64(b - a), {}, false, true
	case 5:
		// Fixed-size images for a sorted list of glyph ids.
		image_size, ok_size := sfnt_u32(cblc, body)
		m, ok_m := cbdt_big_metrics(cblc, body + 4)
		n32, ok_n := sfnt_u32(cblc, body + 12)
		if !ok_size || !ok_m || !ok_n || image_size == 0 || u64(n32) > 0x10000 {
			return
		}
		ids := body + 16
		lo, hi := 0, int(n32)
		for lo < hi {
			mid := (lo + hi) / 2
			id, ok_id := sfnt_u16(cblc, ids + mid * 2)
			if !ok_id {
				return
			}
			if int(id) < glyph {
				lo = mid + 1
			} else {
				hi = mid
			}
		}
		id, ok_id := sfnt_u16(cblc, ids + lo * 2)
		if lo >= int(n32) || !ok_id || int(id) != glyph {
			return
		}
		return base + u64(lo) * u64(image_size), u64(image_size), m, true, true
	}
	return
}

// Decodes the image record at `cbdt[offset:][:size]`. Image format 19 has no
// metrics of its own and takes them from the index subtable.
@(private)
cbdt_image :: proc(cbdt: []byte, offset, size: u64, image_format: int, metrics: Cbdt_Metrics, has_metrics: bool) -> (Cbdt_Glyph, bool) {
	if size == 0 || offset > u64(len(cbdt)) || size > u64(len(cbdt)) - offset {
		return {}, false
	}
	rec := cbdt[offset:][:size]
	m: Cbdt_Metrics
	at: int
	switch image_format {
	case 17:
		small, ok := sfnt_slice(rec, 0, 5)
		if !ok {
			return {}, false
		}
		m = cbdt_metrics(small)
		at = 5
	case 18:
		ok: bool
		m, ok = cbdt_big_metrics(rec, 0)
		if !ok {
			return {}, false
		}
		at = 8
	case 19:
		if !has_metrics {
			return {}, false
		}
		m = metrics
	case:
		return {}, false
	}
	data_len, ok_len := sfnt_u32(rec, at)
	at += 4
	if !ok_len || data_len == 0 || u64(data_len) > u64(len(rec) - at) {
		return {}, false
	}
	return Cbdt_Glyph {
			png = rec[at:][:data_len],
			width = m.width,
			height = m.height,
			bearing_x = m.bearing_x,
			bearing_y = m.bearing_y,
			advance = m.advance,
		},
		true
}

@(private)
cbdt_big_metrics :: proc(b: []byte, at: int) -> (Cbdt_Metrics, bool) {
	big, ok := sfnt_slice(b, at, 8)
	if !ok {
		return {}, false
	}
	return cbdt_metrics(big), true
}

// Small metrics (5 bytes) or the start of big ones (8): height, width,
// horiBearingX, horiBearingY, horiAdvance; `m` holds at least 5 bytes.
@(private)
cbdt_metrics :: proc(m: []byte) -> Cbdt_Metrics {
	return {height = i32(m[0]), width = i32(m[1]), bearing_x = i32(i8(m[2])), bearing_y = i32(i8(m[3])), advance = i32(m[4])}
}

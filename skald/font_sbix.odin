package skald

// Reader for 'sbix' color bitmaps (Apple's emoji and others): each strike
// has a ppem and per glyph a PNG (or JPEG) with its origin offset. Like
// font_cbdt.odin it only locates the image; decoding is the caller's
// (glyph_raster.odin's color_glyph), and the glyph then draws like a CBDT
// one.

@(private)
Sbix :: struct {
	data:      []byte, // the 'sbix' table; nil: none
	strikes:   int, // strike count, their offsets all within `data`
	glyphs:    int, // the font's glyph count (maxp)
}

// `data` is the whole 'sbix' table, `glyphs` the font's glyph count.
@(private)
sbix_init :: proc(data: []byte, glyphs: int) -> (s: Sbix, ok: bool) {
	version := sfnt_u16(data, 0) or_return
	count := sfnt_offset(data, 4) or_return
	if version != 1 || count < 1 || u64(count) * 4 > u64(len(data)) do return
	sfnt_slice(data, 8, 4 * count) or_return
	return Sbix{data = data, strikes = count, glyphs = glyphs}, true
}

// The sbix glyph record of strike `strike` for glyph `g` (a 'dupe' followed
// to the glyph it names): the image's bytes and kind, and the strike's ppem
// and the origin offset.
@(private)
sbix_strike_glyph :: proc(s: ^Sbix, strike, g: int) -> (rec: Cbdt_Glyph, ok: bool) {
	if g < 0 || g >= s.glyphs do return
	at, _ := sfnt_offset(s.data, 8 + 4 * strike)
	if at >= len(s.data) do return
	st := s.data[at:]
	ppem := sfnt_u16(st, 0) or_return
	if ppem == 0 do return
	glyph := g
	for _ in 0 ..< 2 {
		// glyphDataOffset[g] and [g + 1]: the record lies between.
		from := sfnt_offset(st, 4 + 4 * glyph) or_return
		to := sfnt_offset(st, 8 + 4 * glyph) or_return
		if to < from + 8 do return // no image in this strike
		data := sfnt_slice(st, from, to - from) or_return
		kind := string(data[4:8])
		switch kind {
		case "png ", "jpg ":
			ox, _ := sfnt_i16(data, 0)
			oy, _ := sfnt_i16(data, 2)
			if len(data) == 8 do return
			return Cbdt_Glyph{png = data[8:], ppem = f32(ppem), bearing_x = i32(ox), bearing_y = i32(oy), sbix = true}, true
		case "dupe":
			// The glyph whose image this one is.
			glyph = sfnt_u16(data, 8) or_return
			if glyph >= s.glyphs do return
		case:
			return
		}
	}
	return
}

// The strike best for `ppem` (the smallest with ppem >= it, else the
// largest) that has glyph `g`.
@(private)
sbix_glyph :: proc(s: ^Sbix, g: int, ppem: f32) -> (best: Cbdt_Glyph, ok: bool) {
	for i in 0 ..< s.strikes {
		cand, has := sbix_strike_glyph(s, i, g)
		if !has do continue
		better: bool
		if !ok {
			better = true
		} else if (cand.ppem >= ppem) != (best.ppem >= ppem) {
			better = cand.ppem >= ppem
		} else if cand.ppem >= ppem {
			better = cand.ppem < best.ppem
		} else {
			better = cand.ppem > best.ppem
		}
		if better do best, ok = cand, true
	}
	return
}

@(private)
sbix_has :: proc(s: ^Sbix, g: int) -> bool {
	for i in 0 ..< s.strikes do if _, has := sbix_strike_glyph(s, i, g); has do return true
	return false
}

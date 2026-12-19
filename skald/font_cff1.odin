package skald

// Outlines from an OpenType 'CFF ' table (CFF version 1: OTF fonts such as
// Noto Sans CJK). Its Type 2 charstrings are the ones `cff2_run` interprets
// (a glyph's width operand, `endchar`, its accented glyphs (`cff1_seac`),
// `return` and the arithmetic, storage and conditional operators included:
// `cff2_arith`); the table
// around them differs: INDEXes count with 16 bits, the Top DICT sits in an
// INDEX after the Name INDEX, and a font without FDArray keeps its Private
// DICT (local subroutines) in the Top DICT. Every read is bounds-checked, so
// a damaged table fails to load or draws nothing.

@(private)
cff1_init :: proc(table: []byte) -> (c: Cff2, ok: bool) {
	major := cff2_read(table, 0, 1) or_return
	header := cff2_read(table, 2, 1) or_return
	if major != 1 || header < 4 {
		return
	}
	c.data, c.count_size = table, 2
	names := cff2_index(table, header, 2) or_return
	tops := cff2_index(table, header + names.size, 2) or_return
	strings := cff2_index(table, header + names.size + tops.size, 2) or_return
	c.gsubrs = cff2_index(table, header + names.size + tops.size + strings.size, 2) or_return
	c.top = cff2_index_get(tops, 0) or_return

	v: [1]int
	if n, found := cff2_dict_get(&c, c.top, 1206, v[:]); found && (n != 1 || v[0] != 2) {
		return // CharstringType: only Type 2
	}
	if n, found := cff2_dict_get(&c, c.top, 17, v[:]); !found || n != 1 {
		return
	}
	c.charstrings = cff2_index(table, v[0], 2) or_return
	if c.charstrings.count == 0 {
		return
	}
	if n, found := cff2_dict_get(&c, c.top, 1236, v[:]); found && n == 1 {
		c.fd_array = cff2_index(table, v[0], 2) or_return
	}
	if n, found := cff2_dict_get(&c, c.top, 1237, v[:]); found && n == 1 && c.fd_array.count > 0 {
		c.fd_select = cff2_slice(table, v[0], len(table) - v[0]) or_return
	}
	// seac names its glyphs by StandardEncoding codes, found through the
	// charset's SIDs: not in a CID-keyed font (ROS), whose charset holds
	// CIDs, nor through the predefined Expert charsets (1, 2), which hold
	// none of StandardEncoding's accented letters' parts.
	ros: [3]int
	_, cid := cff2_dict_get(&c, c.top, 1230, ros[:])
	charset := 0
	if n, found := cff2_dict_get(&c, c.top, 15, v[:]); found && n == 1 do charset = v[0]
	switch {
	case cid || charset == 1 || charset == 2:
	case charset == 0: c.seac = true
	case:              c.charset, c.seac = cff2_slice(table, charset, len(table) - charset)
	}
	return c, true
}

// The glyph whose charset SID is `sid`; false when there is none.
@(private)
cff1_glyph_of_sid :: proc(c: ^Cff2, sid: int) -> (glyph: int, ok: bool) {
	if sid <= 0 do return
	if c.charset == nil {
		// ISOAdobe: glyph i is SID i (to SID 228).
		return sid, sid <= 228 && sid < c.charstrings.count
	}
	// From glyph 1 on (.notdef has no entry): format 0 one SID each, formats
	// 1 and 2 ranges of a first SID and a count left (1 or 2 bytes).
	format := cff2_read(c.charset, 0, 1) or_return
	glyphs := c.charstrings.count
	switch format {
	case 0:
		for g in 1 ..< glyphs {
			v := cff2_read(c.charset, 1 + 2 * (g - 1), 2) or_return
			if v == sid do return g, true
		}
	case 1, 2:
		left_size := format
		at := 1
		for g := 1; g < glyphs; {
			first := cff2_read(c.charset, at, 2) or_return
			left := cff2_read(c.charset, at + 2, left_size) or_return
			if sid >= first && sid <= first + left do return g + sid - first, g + sid - first < glyphs
			g += left + 1
			at += 2 + left_size
		}
	}
	return
}

// StandardEncoding (CFF, Appendix B): the SID of each code from 161 up; codes
// 32 to 126 are SIDs 1 to 95, the others none.
@(private = "file")
CFF1_STANDARD_HIGH := [95]u8{
	96, 97, 98, 99, 100, 101, 102, 103, 104, 105, 106, 107, 108, 109, 110, 0, // 161..176
	111, 112, 113, 114, 0, 115, 116, 117, 118, 119, 120, 121, 122, 0, 123, 0, // 177..192
	124, 125, 126, 127, 128, 129, 130, 131, 0, 132, 133, 0, 134, 135, 136, 137, // 193..208
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, // 209..224
	138, 0, 139, 0, 0, 0, 0, 140, 141, 142, 143, 0, 0, 0, 0, 0, // 225..240
	144, 0, 0, 0, 145, 0, 0, 146, 147, 148, 149, 0, 0, 0, 0, // 241..255
}

// The glyph of StandardEncoding code `code` in the font; false when it has
// none.
@(private = "file")
cff1_standard_glyph :: proc(c: ^Cff2, code: int) -> (glyph: int, ok: bool) {
	sid: int
	switch code {
	case 32 ..= 126:  sid = code - 31
	case 161 ..= 255: sid = int(CFF1_STANDARD_HIGH[code - 161])
	}
	return cff1_glyph_of_sid(c, sid)
}

// endchar's accented glyph (Type 2 charstrings, Appendix C; Type 1's seac):
// base glyph `bchar` at the origin, accent `achar` (both StandardEncoding
// codes) with its origin at (adx, ady), each run as a charstring of its own
// (its own hints, its width ignored) into `r`'s outline. False when the
// font cannot have accents, a code names no glyph or a glyph does not run.
@(private)
cff1_seac :: proc(r: ^Cff2_Run, adx, ady: f32, bchar, achar, depth: int) -> bool {
	c := r.cff
	if !c.seac do return false
	base := cff1_standard_glyph(c, bchar) or_return
	accent := cff1_standard_glyph(c, achar) or_return
	cff2_close(r)
	for part in ([2]struct {
		glyph:  int,
		dx, dy: f32,
	}{{base, 0, 0}, {accent, adx, ady}}) {
		cs := cff2_index_get(c.charstrings, part.glyph) or_return
		local, vsindex := cff2_private(c, part.glyph) or_return
		r.local, r.vsindex = local, vsindex
		r.x, r.y, r.sp, r.stems = part.dx, part.dy, 0, 0
		if cff2_run(r, cs, depth + 1) == .Fail do return false
		cff2_close(r)
	}
	return true
}

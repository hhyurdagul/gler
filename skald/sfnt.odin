package skald

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"

// Reading font files that cannot be trusted: a font comes from `add_font`, a
// stylesheet's `@font-face` or a file in the system's font directories, and a
// corrupt or hostile one must be refused, not crash the app. Skald parses
// every font table it uses itself, through the bounds-checked reads below
// (`sfnt_u16`, `sfnt_slice`, ...); stb_truetype only rasterizes outlines
// Skald hands it.
// `sfnt_parse` checks the file before any face is built from it: its
// signature, table directory, the tables it needs and their sizes, the
// 'cmap' subtable it looks codepoints up in, and 'loca' against 'glyf'.
// kb_text_shape reads 'GSUB', 'GPOS' and 'GDEF' itself, trusting them: one
// that does not hold together is hidden from it (shaper_font_data). What
// it cannot check cheaply (the data inside one glyph, one charstring, one
// bitmap) is read with bounds checks when the glyph is drawn, and a glyph
// that does not parse draws nothing.

// unitsPerEm limits (OpenType 'head', and what browsers accept).
@(private)
SFNT_MIN_UPEM :: 16
@(private)
SFNT_MAX_UPEM :: 16384

@(private)
Sfnt_Table :: enum u8 {
	Cmap,
	Head,
	Hhea,
	Hmtx,
	Maxp,
	Glyf,
	Loca,
	Cff,
	Cff2,
	Cblc,
	Cbdt,
}

// A checked font: its tables (each inside the file) and the numbers read
// from them.
@(private)
Sfnt :: struct {
	start:     int, // the font's table directory (non-zero in a collection)
	tables:    [Sfnt_Table][]byte,
	has:       bit_set[Sfnt_Table],
	upem:      int,
	ascent:    int, // hhea, font units
	descent:   int,
	line_gap:  int,
	glyphs:    int, // maxp.numGlyphs
	h_metrics: int, // hhea.numberOfHMetrics
	cmap:      []byte, // the codepoint subtable to the end of 'cmap'
	long_loca: bool, // TrueType outlines: head.indexToLocFormat
}

// --- Reading font data ----------------------------------------------------------

// Every font parser reads through these. A table is cut out of the file once,
// its offset and length checked against it (sfnt_parse, sfnt_table); each
// field is then read from the table's slice: big-endian, its type's size
// checked against the slice, `ok` false (and the value 0) when the field is
// not wholly inside it. Values come as `int` but for sfnt_u32, which keeps
// the whole unsigned range; a 32-bit offset or count is read with
// sfnt_offset, which refuses values from 2^31 so that it stays positive in
// a 32-bit `int` (wasm).

@(private)
sfnt_u8 :: #force_inline proc(b: []byte, pos: int) -> (v: int, ok: bool) {
	if pos < 0 || pos >= len(b) do return
	return int(b[pos]), true
}

@(private)
sfnt_i8 :: #force_inline proc(b: []byte, pos: int) -> (v: int, ok: bool) {
	if pos < 0 || pos >= len(b) do return
	return int(i8(b[pos])), true
}

@(private)
sfnt_u16 :: #force_inline proc(b: []byte, pos: int) -> (v: int, ok: bool) {
	if pos < 0 || pos > len(b) - 2 do return
	return int(b[pos]) << 8 | int(b[pos + 1]), true
}

@(private)
sfnt_i16 :: #force_inline proc(b: []byte, pos: int) -> (v: int, ok: bool) {
	if pos < 0 || pos > len(b) - 2 do return
	return int(i16(u16(b[pos]) << 8 | u16(b[pos + 1]))), true
}

@(private)
sfnt_u32 :: #force_inline proc(b: []byte, pos: int) -> (v: u32, ok: bool) {
	if pos < 0 || pos > len(b) - 4 do return
	return u32(b[pos]) << 24 | u32(b[pos + 1]) << 16 | u32(b[pos + 2]) << 8 | u32(b[pos + 3]), true
}

@(private)
sfnt_i32 :: #force_inline proc(b: []byte, pos: int) -> (v: int, ok: bool) {
	u := sfnt_u32(b, pos) or_return
	return int(i32(u)), true
}

// A 32-bit offset or count: false from 2^31 up.
@(private)
sfnt_offset :: #force_inline proc(b: []byte, pos: int) -> (v: int, ok: bool) {
	u := sfnt_u32(b, pos) or_return
	if u >= 0x8000_0000 do return
	return int(u), true
}

// An unsigned value of `size` bytes (1 to 4, as CFF's offset sizes vary), 4
// bytes read as sfnt_offset.
@(private)
sfnt_uint :: proc(b: []byte, pos, size: int) -> (v: int, ok: bool) {
	switch size {
	case 1: return sfnt_u8(b, pos)
	case 2: return sfnt_u16(b, pos)
	case 3:
		if pos < 0 || pos > len(b) - 3 do return
		return int(b[pos]) << 16 | int(b[pos + 1]) << 8 | int(b[pos + 2]), true
	case 4: return sfnt_offset(b, pos)
	}
	return
}

// F2DOT14: a signed 2.14 fixed-point number.
@(private)
sfnt_f2dot14 :: #force_inline proc(b: []byte, pos: int) -> (v: f32, ok: bool) {
	n := sfnt_i16(b, pos) or_return
	return f32(n) / 16384, true
}

// Fixed: a signed 16.16 fixed-point number.
@(private)
sfnt_fixed :: #force_inline proc(b: []byte, pos: int) -> (v: f32, ok: bool) {
	n := sfnt_i32(b, pos) or_return
	return f32(n) / 65536, true
}

// `size` bytes of `b` from `start`; false unless they all lie inside it.
@(private)
sfnt_slice :: #force_inline proc(b: []byte, start, size: int) -> ([]byte, bool) {
	if start < 0 || size < 0 || start > len(b) || size > len(b) - start do return nil, false
	return b[start:][:size], true
}

// Table `tag` of the font whose table directory is at `start` in `font` (the
// first record of the tag); false when it has none or it lies outside the file.
@(private)
sfnt_table :: proc(font: []byte, start: int, tag: string) -> (table: []byte, ok: bool) {
	count := sfnt_u16(font, start + 4) or_return
	for i in 0 ..< count {
		rec := sfnt_slice(font, start + 12 + 16 * i, 16) or_return
		if string(rec[:4]) == tag {
			at := sfnt_offset(rec, 8) or_return
			size := sfnt_offset(rec, 12) or_return
			return sfnt_slice(font, at, size)
		}
	}
	return
}

@(private)
sfnt_signature :: proc(tag: string) -> bool {
	switch tag {
	case "\x00\x01\x00\x00", "OTTO", "true":
		return true
	}
	return false
}

// The most fonts read from one collection (a .ttc or .otc file; real ones
// hold a few dozen at most): a damaged count cannot make thousands of faces.
@(private)
SFNT_MAX_COLLECTION :: 256

// How many fonts `data` holds: a collection's count (up to the offsets the
// file holds and SFNT_MAX_COLLECTION), else 1.
@(private)
sfnt_font_count :: proc(data: []byte) -> int {
	if len(data) < 12 || string(data[:4]) != "ttcf" do return 1
	count, _ := sfnt_offset(data, 8)
	return clamp(count, 0, min((len(data) - 12) / 4, SFNT_MAX_COLLECTION))
}

// Where font `index` of `data` starts (its table directory): 0 for a single
// font, a collection's offset for it; `err` when there is no such font.
@(private)
sfnt_font_start :: proc(data: []byte, index: int) -> (start: int, err: string) {
	if len(data) < 12 do return 0, "the file is too short to be a font"
	if string(data[:4]) != "ttcf" {
		if index != 0 do return 0, "the file is a single font, not a collection"
		return 0, ""
	}
	version, _ := sfnt_offset(data, 4)
	count, _ := sfnt_offset(data, 8)
	if version != 0x00010000 && version != 0x00020000 do return 0, "unknown font collection version"
	if count < 1 do return 0, "the font collection has no fonts"
	if index < 0 || index >= count do return 0, fmt.tprintf("the font collection has no font %d", index)
	at, at_ok := sfnt_offset(data, 12 + 4 * index)
	if !at_ok || at > len(data) - 12 do return 0, fmt.tprintf("the font collection's font %d is outside the file", index)
	return at, ""
}

// Checks font `index` of `data` (0: a single font, or a collection's first)
// as an sfnt font. An empty `err` means every table `s` names is inside
// `data` and big enough for the reads Skald makes; otherwise `err` says what
// is wrong (temp-allocated).
@(private)
sfnt_parse :: proc(data: []byte, index := 0) -> (s: Sfnt, err: string) {
	start, start_err := sfnt_font_start(data, index)
	if start_err != "" do return s, start_err
	if !sfnt_signature(string(data[start:][:4])) do return s, "not a TrueType or OpenType font (unknown signature)"
	s.start = start

	count, _ := sfnt_u16(data, start + 4)
	dir, dir_ok := sfnt_slice(data, start + 12, 16 * count)
	if !dir_ok do return s, "the table directory runs past the end of the file"
	for k in 0 ..< count {
		rec := dir[16 * k:][:16]
		which: Sfnt_Table
		switch string(rec[:4]) {
		case "cmap": which = .Cmap
		case "head": which = .Head
		case "hhea": which = .Hhea
		case "hmtx": which = .Hmtx
		case "maxp": which = .Maxp
		case "glyf": which = .Glyf
		case "loca": which = .Loca
		case "CFF ": which = .Cff
		case "CFF2": which = .Cff2
		case "CBLC": which = .Cblc
		case "CBDT": which = .Cbdt
		case:        continue
		}
		if which in s.has do continue // the first record of a tag counts
		at, at_ok := sfnt_offset(rec, 8)
		size, size_ok := sfnt_offset(rec, 12)
		table, in_file := sfnt_slice(data, at, size)
		if !at_ok || !size_ok || !in_file do return s, fmt.tprintf("table '%s' lies outside the file", string(rec[:4]))
		s.tables[which] = table
		s.has += {which}
	}
	need :: bit_set[Sfnt_Table]{.Cmap, .Head, .Hhea, .Hmtx, .Maxp}
	for t in need - s.has do return s, fmt.tprintf("required table '%s' is missing", sfnt_table_tag(t))

	head, hhea, maxp := s.tables[.Head], s.tables[.Hhea], s.tables[.Maxp]
	if len(head) < 54 do return s, "table 'head' is shorter than 54 bytes"
	if len(hhea) < 36 do return s, "table 'hhea' is shorter than 36 bytes"
	if len(maxp) < 6 do return s, "table 'maxp' is shorter than 6 bytes"
	s.upem, _ = sfnt_u16(head, 18)
	if s.upem < SFNT_MIN_UPEM || s.upem > SFNT_MAX_UPEM do return s, fmt.tprintf("unitsPerEm %d is outside %d to %d", s.upem, SFNT_MIN_UPEM, SFNT_MAX_UPEM)
	s.ascent, _ = sfnt_i16(hhea, 4)
	s.descent, _ = sfnt_i16(hhea, 6)
	s.line_gap, _ = sfnt_i16(hhea, 8)
	s.h_metrics, _ = sfnt_u16(hhea, 34)
	s.glyphs, _ = sfnt_u16(maxp, 4)
	if s.glyphs < 1 do return s, "the font has no glyphs"
	if s.h_metrics < 1 do return s, "hhea.numberOfHMetrics is 0"
	if len(s.tables[.Hmtx]) < 4 * s.h_metrics do return s, "table 'hmtx' is shorter than hhea.numberOfHMetrics says"

	cmap_err: string
	s.cmap, cmap_err = sfnt_cmap(s.tables[.Cmap])
	if cmap_err != "" do return s, cmap_err

	switch {
	case .Glyf in s.has:
		if .Loca not_in s.has do return s, "table 'glyf' without 'loca'"
		loca_err: string
		s.long_loca, loca_err = sfnt_check_loca(head, s.tables[.Loca], len(s.tables[.Glyf]), s.glyphs)
		if loca_err != "" do return s, loca_err
	case .Cff in s.has, .Cff2 in s.has:
	case .Cblc in s.has && .Cbdt in s.has:
	case:
		return s, "the font has no outlines Skald can draw (no 'glyf', 'CFF ', 'CFF2' or color bitmaps)"
	}
	return s, ""
}

// The next record of 'name' table `name` with name id `id`, from record `at`
// on (advanced past it), as UTF-8 (temp-allocated): Unicode and Windows
// records are UTF-16, Macintosh Roman ones are read for their ASCII letters;
// other encodings are skipped. `ok` is false when there are no more.
@(private)
sfnt_name_next :: proc(name: []byte, id: int, at: ^int) -> (text: string, ok: bool) {
	count := sfnt_u16(name, 2) or_return
	storage := sfnt_u16(name, 4) or_return
	for ; at^ < count; at^ += 1 {
		rec := sfnt_slice(name, 6 + 12 * at^, 12) or_return
		platform, _ := sfnt_u16(rec, 0)
		encoding, _ := sfnt_u16(rec, 2)
		name_id, _ := sfnt_u16(rec, 6)
		size, _ := sfnt_u16(rec, 8)
		offset, _ := sfnt_u16(rec, 10)
		raw, in_table := sfnt_slice(name, storage + offset, size)
		if name_id != id || !in_table do continue
		b := strings.builder_make(0, len(raw), context.temp_allocator)
		switch {
		case platform == 0, platform == 3 && (encoding == 0 || encoding == 1 || encoding == 10):
			for k := 0; k + 1 < len(raw); k += 2 {
				r := rune(raw[k]) << 8 | rune(raw[k + 1])
				if r >= 0xD800 && r < 0xDC00 && k + 3 < len(raw) {
					lo := rune(raw[k + 2]) << 8 | rune(raw[k + 3])
					if lo >= 0xDC00 && lo < 0xE000 {
						r = 0x10000 + (r - 0xD800) << 10 + (lo - 0xDC00)
						k += 2
					}
				}
				strings.write_rune(&b, r if utf8.valid_rune(r) else utf8.RUNE_ERROR)
			}
		case platform == 1 && encoding == 0:
			for c in raw do if c < 0x80 do strings.write_byte(&b, c)
		case:
			continue
		}
		at^ += 1
		return strings.to_string(b), true
	}
	return
}

// Whether 'name' table `name` gives `family` (ignoring case) as a family name
// of its font: the typographic family (name 16) or the legacy one (name 1,
// which names a style beyond regular, italic, bold and bold italic too).
@(private)
sfnt_names_family :: proc(name: []byte, family: string) -> bool {
	for id in ([2]int{16, 1}) {
		at := 0
		for text in sfnt_name_next(name, id, &at) do if strings.equal_fold(text, family) do return true
	}
	return false
}

// The font of `data` a face of `family` registered with `weights` and
// `italic` reads: in a collection, the font whose 'name' gives that family,
// the nearest in italic then weight ('OS/2' usWeightClass and fsSelection)
// when several do; 0 when none does, and for a single font.
@(private)
collection_font :: proc(data: []byte, family: string, weights: [2]u16, italic: bool) -> int {
	best, best_d := 0, max(int)
	for k in 0 ..< sfnt_font_count(data) {
		start, err := sfnt_font_start(data, k)
		if err != "" do continue
		name, has_name := sfnt_table(data, start, "name")
		if !has_name || !sfnt_names_family(name, family) do continue
		weight, is_italic := 400, false
		if os2, has_os2 := sfnt_table(data, start, "OS/2"); has_os2 {
			if w, ok := sfnt_u16(os2, 4); ok do weight = w
			if sel, ok := sfnt_u16(os2, 62); ok do is_italic = sel & 1 != 0
		}
		d := (0 if is_italic == italic else 10_000) + max(int(weights[0]) - weight, weight - int(weights[1]), 0)
		if d < best_d do best, best_d = k, d
	}
	return best
}

@(private)
sfnt_table_tag :: proc(t: Sfnt_Table) -> string {
	switch t {
	case .Cmap: return "cmap"
	case .Head: return "head"
	case .Hhea: return "hhea"
	case .Hmtx: return "hmtx"
	case .Maxp: return "maxp"
	case .Glyf: return "glyf"
	case .Loca: return "loca"
	case .Cff:  return "CFF "
	case .Cff2: return "CFF2"
	case .Cblc: return "CBLC"
	case .Cbdt: return "CBDT"
	}
	return ""
}

// The Unicode subtable (platform 0, or Windows 1 and 10) in a format
// `cmap_glyph` reads, else the Windows symbol one, from its start to the end of
// 'cmap'. Among several the last record wins: kb_text_shape, which maps the
// codepoints to the glyphs that are drawn, takes the last subtable in a format
// it knows, so coverage (face_covers) must be judged on the same one. A format
// 14 subtable (variation selectors, which maps no codepoint) never shadows
// the one before it.
@(private)
sfnt_cmap :: proc(cmap: []byte) -> (sub: []byte, err: string) {
	unicode, symbol, ok := cmap_subtables(cmap)
	if !ok do return nil, "table 'cmap' is cut off in its encoding records"
	if unicode >= 0 do return cmap[unicode:], ""
	if symbol >= 0 do return cmap[symbol:], ""
	return nil, "table 'cmap' has no Unicode subtable inside it"
}

// Where the Unicode and the symbol subtable start in 'cmap' (-1: none), per
// `sfnt_cmap`'s rules; `ok` is false when the table is cut off in its records.
@(private)
cmap_subtables :: proc(cmap: []byte) -> (unicode, symbol: int, ok: bool) {
	unicode, symbol = -1, -1
	count := sfnt_u16(cmap, 2) or_return
	records := sfnt_slice(cmap, 4, 8 * count) or_return
	for k in 0 ..< count {
		rec := records[8 * k:][:8]
		platform, _ := sfnt_u16(rec, 0)
		encoding, _ := sfnt_u16(rec, 2)
		at, at_ok := sfnt_offset(rec, 4)
		// A subtable starts with its format and length.
		if _, in_table := sfnt_slice(cmap, at, 4); !at_ok || !in_table do continue
		switch format, _ := sfnt_u16(cmap, at); format {
		case 0, 4, 6, 12, 13:
		case:
			continue
		}
		switch {
		case platform == 0, platform == 3 && (encoding == 1 || encoding == 10): unicode = at
		case platform == 3 && encoding == 0:                                    symbol = at
		}
	}
	return unicode, symbol, true
}

// 'loca' for `glyphs` glyphs (one more entry than glyphs): head says its
// entry size, every entry must be at least the one before it and lie in
// 'glyf' (whose length may be rounded up to 4).
@(private)
sfnt_check_loca :: proc(head, loca: []byte, glyf_size, glyphs: int) -> (long: bool, err: string) {
	format, _ := sfnt_u16(head, 50)
	if format > 1 do return false, "head.indexToLocFormat is not 0 or 1"
	long = format == 1
	size := 4 if long else 2
	if len(loca) / size < glyphs + 1 do return long, "table 'loca' has fewer entries than maxp.numGlyphs + 1"
	limit := (glyf_size + 3) &~ 3
	prev := 0
	for i in 0 ..= glyphs {
		v, ok := sfnt_uint(loca, i * size, size)
		if !ok do return long, "table 'loca' has an offset out of range"
		if !long do v *= 2
		if v < prev do return long, "table 'loca' offsets decrease"
		if v > limit do return long, "table 'loca' points past the end of 'glyf'"
		prev = v
	}
	return long, ""
}

// The glyph `cp` maps to in `sub` (a 'cmap' subtable, to the end of the
// table), 0 for none. Formats 0, 4, 6, 12 and 13, as stb_truetype reads
// them; every read is checked, so a damaged subtable finds nothing.
@(private)
cmap_glyph :: proc(sub: []byte, cp: rune) -> int {
	if cp < 0 do return 0
	c := int(cp)
	format, _ := sfnt_u16(sub, 0)
	switch format {
	case 0:
		if c < 256 {
			g, _ := sfnt_u8(sub, 6 + c)
			return g
		}
	case 6:
		first, _ := sfnt_u16(sub, 6)
		count, _ := sfnt_u16(sub, 8)
		if c >= first && c < first + count {
			g, _ := sfnt_u16(sub, 10 + 2 * (c - first))
			return g
		}
	case 4:
		if c > 0xFFFF do return 0
		x2, _ := sfnt_u16(sub, 6)
		segs := x2 / 2
		if segs == 0 || 16 + 8 * segs > len(sub) do return 0
		// endCode[segs], pad, startCode[segs], idDelta[segs], idRangeOffset[segs]
		ends, starts, deltas, offsets := 14, 16 + 2 * segs, 16 + 4 * segs, 16 + 6 * segs
		lo, hi := 0, segs // the first segment whose endCode >= c
		for lo < hi {
			mid := (lo + hi) / 2
			end, _ := sfnt_u16(sub, ends + 2 * mid)
			if end < c {
				lo = mid + 1
			} else {
				hi = mid
			}
		}
		if lo == segs do return 0
		start, _ := sfnt_u16(sub, starts + 2 * lo)
		if c < start do return 0
		delta, _ := sfnt_i16(sub, deltas + 2 * lo)
		offset, _ := sfnt_u16(sub, offsets + 2 * lo)
		if offset == 0 do return (c + delta) & 0xFFFF
		g, ok := sfnt_u16(sub, offsets + 2 * lo + offset + 2 * (c - start))
		if !ok || g == 0 do return 0
		return (g + delta) & 0xFFFF
	case 12, 13:
		n, _ := sfnt_offset(sub, 12)
		n = min(n, max(len(sub) - 16, 0) / 12)
		lo, hi := 0, n
		for lo < hi {
			mid := (lo + hi) / 2
			first, first_ok := sfnt_offset(sub, 16 + 12 * mid)
			last, last_ok := sfnt_offset(sub, 16 + 12 * mid + 4)
			glyph, glyph_ok := sfnt_offset(sub, 16 + 12 * mid + 8)
			if !first_ok || !last_ok || !glyph_ok do return 0
			switch {
			case c < first: hi = mid
			case c > last:  lo = mid + 1
			case:
				// A glyph id is 16 bits: a sum past that (which could also wrap
				// where `int` is 32 bits) names no glyph.
				g := i64(glyph) + i64(c - first) if format == 12 else i64(glyph)
				return int(g) if g <= 0xFFFF else 0
			}
		}
	}
	return 0
}

// The glyph `face` draws for `cp`: 0 (.notdef) when it has none or the
// 'cmap' names a glyph the font does not have.
@(private)
face_glyph :: proc(face: ^Font_Face, cp: rune) -> int {
	if cp >= 0 && int(cp) < len(face.latin) do return int(face.latin[cp]) // most UI text, without the cmap's search
	g := cmap_glyph(face.cmap, cp)
	return g if g >= 0 && g < face.glyphs else 0
}

// Glyph `g`'s horizontal advance in font units: 'hmtx's longHorMetric, the
// last one's for the glyphs after them; 0 outside the font.
@(private)
face_advance :: proc(face: ^Font_Face, g: int) -> int {
	if g < 0 || face.h_metrics < 1 do return 0
	v, _ := sfnt_u16(face.hmtx, 4 * min(g, face.h_metrics - 1))
	return v
}

// Glyph `g`'s horizontal advance in font units at the face's instance: a
// variable face's 'hmtx' advance moved by its gvar advance phantom point
// (TrueType) or its 'HVAR' delta (CFF2).
@(private)
face_h_advance :: proc(face: ^Font_Face, g: int) -> f32 {
	if face.kind == .Variable do return gvar_advance(&face.gvar, g, face.coords)
	advance := f32(face_advance(face, g))
	if face.hvar != nil do advance += advance_var_delta(face.hvar, g, face.coords)
	return advance
}

// --- What the shaper reads ------------------------------------------------------

// The font data kb_text_shape is given: `data`, or a copy in which a 'GSUB',
// 'GPOS' or 'GDEF' table that does not hold together is hidden (its tag in
// the table directory renamed), so the font shapes without that table's
// features. kb_text_shape trusts the offsets, counts and indices in these
// tables; one that points outside its table or names a lookup or feature
// that is not there makes it write past its buffers (found by `make fuzz`).
// Likewise 'fvar' with more axes than it normalizes (SHAPER_MAX_AXES), and
// 'avar' unless it maps as many axes as the 'fvar' it reads: it walks one
// 'avar' segment map per 'fvar' axis.
// A font of a collection (`index`, its directory at `start`) one of whose
// tables the shaper reads lies before the end of its table directory (a
// table it shares with an earlier font, as collection writers lay them out)
// is given to the shaper as a font of its own, made of those tables:
// kb_text_shape drops every table it finds before the font's directory, and
// shaped such a font without its 'cmap' or 'hmtx' (each glyph the missing
// one, half an em wide). A copy is allocated with `allocator`; `copied`
// says so; `font_index` is the font's index in `font`.
@(private)
shaper_font_data :: proc(data: []byte, start, index: int, allocator := context.allocator) -> (font: []byte, font_index: int, copied: bool) {
	font, font_index = data, index
	at := start
	if own, made := shaper_standalone_font(data, start, allocator); made {
		font, font_index, copied, at = own, 0, true, 0
	}
	count, ok := sfnt_u16(font, at + 4)
	if !ok do return
	axes := -1 // of the 'fvar' the shaper reads; -1: none
	if fvar, has_fvar := sfnt_table(font, at, "fvar"); has_fvar {
		if n, n_ok := sfnt_u16(fvar, 8); n_ok && n <= SHAPER_MAX_AXES do axes = n
	}
	for k in 0 ..< count {
		rec, in_file := sfnt_slice(font, at + 12 + 16 * k, 16)
		if !in_file do break
		tag := string(rec[:4])
		switch tag {
		case "GSUB", "GPOS", "GDEF", "fvar", "avar":
		case:
			continue
		}
		offset, offset_ok := sfnt_offset(rec, 8)
		size, size_ok := sfnt_offset(rec, 12)
		table, table_ok := sfnt_slice(font, offset, size)
		good := offset_ok && size_ok && table_ok
		switch tag {
		case "GSUB", "GPOS": good &&= sfnt_layout_ok(table)
		case "GDEF":         good &&= sfnt_gdef_ok(table)
		case "fvar":         good &&= axes >= 0
		case "avar":
			n, n_ok := sfnt_u16(table, 6)
			good &&= n_ok && n == axes
		}
		if good do continue
		if !copied {
			font = make([]byte, len(data), allocator)
			copy(font, data)
			copied = true
		}
		copy(font[at + 12 + 16 * k:][:4], "xxxx") // no table the shaper knows
	}
	return
}

// The tables kb_text_shape reads (kbts_LoadFont).
@(private)
SHAPER_TABLES := [?]string{"head", "cmap", "GDEF", "GSUB", "GPOS", "hhea", "vhea", "hmtx", "vmtx", "maxp", "OS/2", "name", "fvar", "avar", "MVAR", "HVAR", "VVAR"}

// When a table the shaper reads of the font whose directory is at `start`
// lies before that directory's end (only in a collection), a single font
// of those tables, each after its directory (allocated with `allocator`).
@(private)
shaper_standalone_font :: proc(data: []byte, start: int, allocator := context.allocator) -> (font: []byte, made: bool) {
	count, ok := sfnt_u16(data, start + 4)
	if !ok || start == 0 do return // a single font's tables all follow its directory
	dir_end := start + 12 + 16 * count
	Kept :: struct {
		tag:   string,
		table: []byte,
	}
	kept := make([dynamic]Kept, context.temp_allocator)
	before := false
	size := 0
	for k in 0 ..< count {
		rec, in_file := sfnt_slice(data, start + 12 + 16 * k, 16)
		if !in_file do return
		tag := string(rec[:4])
		shaper_reads := false
		for t in SHAPER_TABLES do if t == tag do shaper_reads = true
		if !shaper_reads do continue
		offset, offset_ok := sfnt_offset(rec, 8)
		length, length_ok := sfnt_offset(rec, 12)
		table, table_ok := sfnt_slice(data, offset, length)
		if !offset_ok || !length_ok || !table_ok do continue // the shaper drops it too
		if offset < dir_end do before = true
		append(&kept, Kept{tag, table})
		size += (length + 3) &~ 3
	}
	if !before do return
	n := len(kept)
	head := 12 + 16 * n
	font = make([]byte, head + size, allocator)
	copy(font[:4], data[start:][:4]) // its sfnt version
	font[4], font[5] = u8(n >> 8), u8(n)
	at := head
	for t, k in kept {
		rec := font[12 + 16 * k:][:16]
		copy(rec[:4], t.tag)
		rec[8], rec[9], rec[10], rec[11] = u8(at >> 24), u8(at >> 16), u8(at >> 8), u8(at)
		l := len(t.table)
		rec[12], rec[13], rec[14], rec[15] = u8(l >> 24), u8(l >> 16), u8(l >> 8), u8(l)
		copy(font[at:], t.table)
		at += (l + 3) &~ 3
	}
	return font, true
}

// The most variation axes kb_text_shape normalizes coordinates for
// (KBTS__MAX_VARIATION_AXIS_COUNT: a stack array of this many).
@(private)
SHAPER_MAX_AXES :: 32

// Whether a 'GSUB' or 'GPOS' table holds together as far as the shaper
// trusts it: its script, feature and lookup lists inside it, every offset in
// them inside it, every feature a script names and every lookup a feature
// names there.
@(private)
sfnt_layout_ok :: proc(t: []byte) -> bool {
	major, _ := sfnt_u16(t, 0)
	if major != 1 do return false
	scripts, s_ok := sfnt_u16(t, 4)
	features, f_ok := sfnt_u16(t, 6)
	lookups, l_ok := sfnt_u16(t, 8)
	if !s_ok || !f_ok || !l_ok do return false
	// Lookups: each one's subtables inside the table.
	lookup_count, lc_ok := sfnt_u16(t, lookups)
	if !lc_ok || lookups + 2 + 2 * lookup_count > len(t) do return false
	for k in 0 ..< lookup_count {
		off, _ := sfnt_u16(t, lookups + 2 + 2 * k)
		at := lookups + off
		subs, subs_ok := sfnt_u16(t, at + 4)
		if !subs_ok || at + 6 + 2 * subs > len(t) do return false
		for j in 0 ..< subs {
			sub, _ := sfnt_u16(t, at + 6 + 2 * j)
			if at + sub + 2 > len(t) do return false
		}
	}
	// Features: their lookup indices among the lookups.
	feature_count, fc_ok := sfnt_u16(t, features)
	if !fc_ok || features + 2 + 6 * feature_count > len(t) do return false
	for k in 0 ..< feature_count {
		off, _ := sfnt_u16(t, features + 2 + 6 * k + 4)
		at := features + off
		n, n_ok := sfnt_u16(t, at + 2)
		if !n_ok || at + 4 + 2 * n > len(t) do return false
		for j in 0 ..< n {
			index, _ := sfnt_u16(t, at + 4 + 2 * j)
			if index >= lookup_count do return false
		}
	}
	// Scripts: their language systems' feature indices among the features.
	script_count, sc_ok := sfnt_u16(t, scripts)
	if !sc_ok || scripts + 2 + 6 * script_count > len(t) do return false
	langsys_ok :: proc(t: []byte, at, feature_count: int) -> bool {
		required, r_ok := sfnt_u16(t, at + 2)
		n, n_ok := sfnt_u16(t, at + 4)
		if !r_ok || !n_ok || at + 6 + 2 * n > len(t) do return false
		if required != 0xffff && required >= feature_count do return false
		for j in 0 ..< n {
			index, _ := sfnt_u16(t, at + 6 + 2 * j)
			if index >= feature_count do return false
		}
		return true
	}
	for k in 0 ..< script_count {
		off, _ := sfnt_u16(t, scripts + 2 + 6 * k + 4)
		at := scripts + off
		default_off, d_ok := sfnt_u16(t, at)
		systems, ls_ok := sfnt_u16(t, at + 2)
		if !d_ok || !ls_ok || at + 4 + 6 * systems > len(t) do return false
		if default_off != 0 && !langsys_ok(t, at + default_off, feature_count) do return false
		for j in 0 ..< systems {
			ls, _ := sfnt_u16(t, at + 4 + 6 * j + 4)
			if !langsys_ok(t, at + ls, feature_count) do return false
		}
	}
	return true
}

// Whether a 'GDEF' table's subtables lie inside it, and the ones
// kb_text_shape byte-swaps in place (glyph and mark attachment class
// definitions, mark glyph sets and their coverages, the ItemVariationStore)
// each in bytes of its own: it marks what it has swapped and skips a
// structure that starts there again, so one that begins inside another
// (a damaged offset) is read unswapped and unchecked, its counts and
// offsets sending it outside the font (found by `make fuzz`). The store's
// region indices must name its regions, its regions span at most
// SHAPER_MAX_AXES axes, and its deltas be 8 or 16 bits, as the shaper reads
// them.
@(private)
sfnt_gdef_ok :: proc(t: []byte) -> bool {
	major, m_ok := sfnt_u16(t, 0)
	minor, _ := sfnt_u16(t, 2)
	if !m_ok || major != 1 || len(t) < 12 do return false
	for pos := 4; pos < 12; pos += 2 {
		off, _ := sfnt_u16(t, pos)
		if off != 0 && off + 4 > len(t) do return false
	}
	header := 18 if minor >= 3 else 14 if minor >= 2 else 12
	spans := make([dynamic]Span, 0, 16, context.temp_allocator)
	datas := make([dynamic]int, context.temp_allocator) // ItemVariationData tables
	append(&spans, Span{0, header})
	for pos in ([2]int{4, 10}) {
		at, _ := sfnt_u16(t, pos)
		if at != 0 do append(&spans, sfnt_class_def_span(t, at) or_return)
	}
	if minor >= 2 {
		sets := sfnt_u16(t, 12) or_return
		if sets != 0 {
			// Format 1 only: the shaper swaps no other, and reads its offsets.
			if (sfnt_u16(t, sets) or_return) != 1 do return false
			count := sfnt_u16(t, sets + 2) or_return
			append(&spans, Span{sets, sets + 4 + 4 * count})
			for k in 0 ..< count {
				off := sfnt_offset(t, sets + 4 + 4 * k) or_return
				append(&spans, sfnt_coverage_span(t, sets + off) or_return)
			}
		}
	}
	regions := 0 // in the ItemVariationStore
	if minor >= 3 {
		store := sfnt_offset(t, 14) or_return
		if store != 0 do regions = sfnt_var_store_spans(t, store, &spans, &datas) or_return
	}
	// Inside the table, and disjoint but for the same structure named twice
	// (a shared coverage).
	sort_by(spans[:], proc(a, b: Span) -> bool { return a.start < b.start || a.start == b.start && a.end < b.end })
	for s, k in spans {
		if s.end > len(t) do return false
		if k > 0 && s != spans[k - 1] && s.start < spans[k - 1].end do return false
	}
	// The data tables' region indices, each table once: they do not overlap,
	// so the work is bounded by the table's size.
	sort_by(datas[:], proc(a, b: int) -> bool { return a < b })
	for data, k in datas {
		if k > 0 && data == datas[k - 1] do continue
		indices := sfnt_u16(t, data + 4) or_return
		for j in 0 ..< indices do if (sfnt_u16(t, data + 6 + 2 * j) or_return) >= regions do return false
	}
	return true
}

// A range of bytes of a table, `end` exclusive.
@(private)
Span :: struct {
	start, end: int,
}

// The bytes of the ClassDef table at `at` of `t`.
@(private)
sfnt_class_def_span :: proc(t: []byte, at: int) -> (span: Span, ok: bool) {
	switch sfnt_u16(t, at) or_return {
	case 1: return {at, at + 6 + 2 * (sfnt_u16(t, at + 4) or_return)}, true
	case 2: return {at, at + 4 + 6 * (sfnt_u16(t, at + 2) or_return)}, true
	}
	return
}

// The bytes of the Coverage table at `at` of `t`.
@(private)
sfnt_coverage_span :: proc(t: []byte, at: int) -> (span: Span, ok: bool) {
	switch sfnt_u16(t, at) or_return {
	case 1: return {at, at + 4 + 2 * (sfnt_u16(t, at + 2) or_return)}, true
	case 2: return {at, at + 4 + 6 * (sfnt_u16(t, at + 2) or_return)}, true
	}
	return
}

// Appends the bytes of the ItemVariationStore at `store` of `t` (its header,
// region list and data) to `spans`, and where its data tables start to
// `datas`; not ok when it does not hold together as the shaper reads it (see
// sfnt_gdef_ok). `regions` is the number of regions it has.
@(private)
sfnt_var_store_spans :: proc(t: []byte, store: int, spans: ^[dynamic]Span, datas: ^[dynamic]int) -> (regions: int, ok: bool) {
	list := store + (sfnt_offset(t, store + 2) or_return)
	count := sfnt_u16(t, store + 6) or_return
	append(spans, Span{store, store + 8 + 4 * count})
	axes := sfnt_u16(t, list) or_return
	regions = sfnt_u16(t, list + 2) or_return
	if axes > SHAPER_MAX_AXES do return 0, false
	append(spans, Span{list, list + 4 + 6 * axes * regions})
	for k in 0 ..< count {
		off := sfnt_offset(t, store + 8 + 4 * k) or_return
		if off == 0 do continue
		data := store + off
		items := sfnt_u16(t, data) or_return
		words := sfnt_u16(t, data + 2) or_return
		indices := sfnt_u16(t, data + 4) or_return
		// 32-bit deltas are COLR's, the shaper reads the flag as a count; more
		// 16-bit deltas than regions make its rows overlap.
		if words & 0x8000 != 0 || words > indices do return 0, false
		append(spans, Span{data, data + 6 + 2 * indices + items * (words + indices)})
		append(datas, data)
	}
	return regions, true
}

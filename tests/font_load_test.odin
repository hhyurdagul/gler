package gler_tests

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "../gler"
import raster "../gler/raster"

// Font files that are empty, cut off or damaged are refused when they are
// added (`add_font`, `@font-face`) and never crash the app: Gler checks a
// font's tables before it uses them, reads glyph data with bounds checks, and
// the faces that did load keep drawing text. The fonts are Inter and the
// tiny ones fallback_test.odin builds, with bytes changed.

@(private = "file")
INTER := #load("../assets/fonts/Inter-Regular.ttf")

@(private = "file")
BAD_OFFSET :: 0x7FFFFF00

@(private = "file")
rd16 :: proc(b: []byte, at: int) -> int {
	return int(b[at]) << 8 | int(b[at + 1])
}

@(private = "file")
rd32 :: proc(b: []byte, at: int) -> int {
	return rd16(b, at) << 16 | rd16(b, at + 2)
}

@(private = "file")
wr16 :: proc(b: []byte, at, v: int) {
	b[at], b[at + 1] = byte(v >> 8), byte(v)
}

@(private = "file")
wr32 :: proc(b: []byte, at, v: int) {
	wr16(b, at, v >> 16)
	wr16(b, at + 2, v)
}

// A copy of `font` to change.
@(private = "file")
copy_of :: proc(font: []byte) -> []byte {
	return slice.clone(font, context.temp_allocator)
}

// Where table `tag`'s directory record is in `font`.
@(private = "file")
record_of :: proc(font: []byte, tag: string) -> int {
	for k in 0 ..< rd16(font, 4) {
		rec := 12 + 16 * k
		if string(font[rec:][:4]) == tag do return rec
	}
	assert(false, "table not in the font")
	return -1
}

@(private = "file")
table_at :: proc(font: []byte, tag: string) -> (at, size: int) {
	rec := record_of(font, tag)
	return rd32(font, rec + 8), rd32(font, rec + 12)
}

@(private = "file")
Damaged :: struct {
	name: string,
	font: []byte,
}

// `font` with table `tag`'s record changed: the tag renamed (the table is
// missing), its offset or length set to `v`.
@(private = "file")
damage_record :: proc(out: ^[dynamic]Damaged, font: []byte, tag, how: string, v: int = BAD_OFFSET) {
	f := copy_of(font)
	rec := record_of(f, tag)
	switch how {
	case "missing": f[rec] = 'x'
	case "offset":  wr32(f, rec + 8, v)
	case "length":  wr32(f, rec + 12, v)
	}
	append(out, Damaged{fmt.tprintf("%s %s", tag, how), f})
}

// Every way to damage a font's directory and the tables a face needs that
// the checks must refuse.
@(private = "file")
damaged_fonts :: proc(font: []byte, outlines: string) -> []Damaged {
	out := make([dynamic]Damaged, context.temp_allocator)
	for tag in ([?]string{"cmap", "head", "hhea", "hmtx", "maxp", outlines}) {
		damage_record(&out, font, tag, "missing")
		damage_record(&out, font, tag, "offset")
		damage_record(&out, font, tag, "length")
		damage_record(&out, font, tag, "length", 0)
	}
	// Smaller than the fields Gler reads.
	damage_record(&out, font, "head", "length", 20)
	damage_record(&out, font, "hhea", "length", 20)
	damage_record(&out, font, "maxp", "length", 4)
	damage_record(&out, font, "hmtx", "length", 2)
	damage_record(&out, font, "cmap", "length", 6)

	field :: proc(out: ^[dynamic]Damaged, font: []byte, name, tag: string, at, v: int) {
		f := copy_of(font)
		start, _ := table_at(f, tag)
		wr16(f, start + at, v)
		append(out, Damaged{name, f})
	}
	field(&out, font, "unitsPerEm 0", "head", 18, 0)
	field(&out, font, "unitsPerEm 65535", "head", 18, 0xFFFF)
	field(&out, font, "no glyphs", "maxp", 4, 0)
	field(&out, font, "no horizontal metrics", "hhea", 34, 0)
	field(&out, font, "more horizontal metrics than hmtx holds", "hhea", 34, 0xFFFF)

	// Every encoding record's subtable lies outside 'cmap'.
	f := copy_of(font)
	cmap, _ := table_at(f, "cmap")
	for k in 0 ..< rd16(f, cmap + 2) do wr32(f, cmap + 4 + 8 * k + 4, BAD_OFFSET)
	append(&out, Damaged{"cmap subtables outside", f})

	// A short signature, a collection pointing outside the file.
	append(&out, Damaged{"nil", nil}, Damaged{"empty", []byte{}}, Damaged{"eleven bytes", font[:11]})
	append(&out, Damaged{"text", transmute([]byte)string("this is not a font file, only some text")})
	f = copy_of(font)
	f[0] = 'X'
	append(&out, Damaged{"unknown signature", f})
	append(&out, Damaged{"directory cut off", font[:100]})
	for c in ([2]struct {
			name:  string,
			fonts: int,
			first: int,
		}{{"collection's first font past the file", 1, BAD_OFFSET}, {"collection without fonts", 0, 12}}) {
		coll := make([]byte, 32, context.temp_allocator)
		copy(coll, "ttcf")
		wr32(coll, 4, 0x00010000)
		wr32(coll, 8, c.fonts)
		wr32(coll, 12, c.first)
		append(&out, Damaged{c.name, coll})
	}
	return out[:]
}

// A 400×100 UI.
@(private = "file")
text_ui :: proc() -> ^gler.UI {
	return gler.create({size = {400, 100}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
}

// Styles #a and #b black on white in `family` then Inter (`family`'s fonts
// are added before this), and renders them with `render_ink_b`.
@(private = "file")
ink_of_b :: proc(ui: ^gler.UI, family: string) -> int {
	css := fmt.tprintf("#root {{ background: #ffffff }} #a, #b {{ font-family: %s, Inter; font-size: 24px; color: #000000 }}", family)
	gler.add_stylesheet(ui, "t.css", css)
	return render_ink_b(ui)
}

// Mounts "Wg" as #a and #b, renders, and counts the non-white pixels of #b.
@(private = "file")
render_ink_b :: proc(ui: ^gler.UI) -> int {
	gler.mount(ui, gler.col(id = "root", children = {gler.text("Wg", id = "a"), gler.text("Wg", id = "b")}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	r := gler.rect(ui, gler.find(ui, "b"))
	ink := 0
	for y in int(r.y) ..< int(r.y + r.h) do for x in int(r.x) ..< int(r.x + r.w) {
		if raster.pixel(&c, x, y).rgb != {255, 255, 255} do ink += 1
	}
	return ink
}

@(private = "file")
expect_refused :: proc(t: ^testing.T, ui: ^gler.UI, cases: []Damaged) {
	for c in cases do testing.expectf(t, gler.add_font(ui, "Dmg", c.font) != "", "%s: the font loaded", c.name)
}

// 'loca' damaged: an entry smaller than the one before, the last one past
// 'glyf', too few entries, an unknown format.
@(private = "file")
damage_loca :: proc(out: ^[dynamic]Damaged, font: []byte) {
	_, glyf_size := table_at(font, "glyf")
	loca, loca_size := table_at(font, "loca")
	head, _ := table_at(font, "head")
	maxp, _ := table_at(font, "maxp")
	size := 4 if rd16(font, head + 50) == 1 else 2
	glyphs := rd16(font, maxp + 4)
	entry :: proc(f: []byte, at, size, v: int) {
		if size == 4 {
			wr32(f, at, v)
		} else {
			wr16(f, at, v / 2)
		}
	}

	f := copy_of(font)
	entry(f, loca + (glyphs / 2) * size, size, 0)
	append(out, Damaged{"loca decreases", f})

	f = copy_of(font)
	entry(f, loca + glyphs * size, size, glyf_size + 16)
	append(out, Damaged{"loca points past glyf", f})

	f = copy_of(font)
	wr32(f, record_of(f, "loca") + 12, 8)
	append(out, Damaged{"loca too short", f})

	f = copy_of(font)
	for i in 0 ..< loca_size do f[loca + i] = 0xFF
	wr16(f, head + 50, 2)
	append(out, Damaged{"unknown loca format", f})

	if size == 4 {
		f = copy_of(font)
		for i in 0 ..< loca_size do f[loca + i] = 0xFF
		append(out, Damaged{"loca offsets beyond 2 GB", f})
	}
}

@(test)
font_load_refuses_damaged_truetype :: proc(t: ^testing.T) {
	ui := text_ui()
	defer gler.destroy(ui)
	all := make([dynamic]Damaged, context.temp_allocator)
	append(&all, ..damaged_fonts(INTER, "glyf"))
	damage_loca(&all, INTER)
	expect_refused(t, ui, all[:])
	// The refused fonts left the UI as it was: its Inter text draws.
	testing.expect(t, ink_of_b(ui, "Dmg") > 0)
}

@(test)
font_load_refuses_damaged_color_and_cff2_fonts :: proc(t: ^testing.T) {
	ui := text_ui()
	defer gler.destroy(ui)
	for font, k in ([2][]byte{synthetic_cff2_font(0xE001), synthetic_cbdt_font(0x1F600, {255, 0, 0, 255})}) {
		outlines := "CFF2" if k == 0 else "CBDT"
		cases := make([dynamic]Damaged, context.temp_allocator)
		append(&cases, ..damaged_fonts(font, outlines))
		// The cmap subtable of the first record, outside the table.
		f := copy_of(font)
		cmap, _ := table_at(f, "cmap")
		wr32(f, cmap + 8, BAD_OFFSET)
		append(&cases, Damaged{"first cmap subtable outside", f})
		// hmtx shorter than hhea.numberOfHMetrics (2) asks.
		damage_record(&cases, font, "hmtx", "length", 4)
		if k == 1 do damage_record(&cases, font, "CBLC", "length", 6)
		for c in cases do testing.expectf(t, gler.add_font(ui, "Dmg", c.font) != "", "%s %s: the font loaded", outlines, c.name)
		// The undamaged font loads.
		testing.expectf(t, gler.add_font(ui, "Ok", font) == "", "%s: the intact font did not load", outlines)
	}
	testing.expect(t, ink_of_b(ui, "Ok") > 0)
}

// Cut at every table's last byte or inside the directory, a font is refused;
// cut anywhere else it loads or is refused, and never crashes.
@(test)
font_load_truncated :: proc(t: ^testing.T) {
	ui := text_ui()
	defer gler.destroy(ui)
	for tag in ([?]string{"cmap", "head", "hhea", "hmtx", "maxp", "glyf", "loca"}) {
		at, size := table_at(INTER, tag)
		testing.expectf(t, gler.add_font(ui, "Cut", INTER[:at + size - 1]) != "", "cut inside '%s': the font loaded", tag)
	}
	for n := 0; n < 300; n += 7 do testing.expectf(t, gler.add_font(ui, "Cut", INTER[:n]) != "", "%d bytes loaded", n)
	for k in 1 ..< 64 do _ = gler.add_font(ui, "Cut", INTER[:len(INTER) * k / 64])
	testing.expect(t, ink_of_b(ui, "Cut") > 0)
}

// Glyph data is read with bounds checks: a font whose glyphs are noise loads
// (its directory is sound) and draws nothing or garbage, never crashing, and
// the text of the other faces is unaffected.
@(test)
font_load_damaged_glyph_data :: proc(t: ^testing.T) {
	glyf, glyf_size := table_at(INTER, "glyf")
	for seed in 0 ..< 12 {
		f := copy_of(INTER)
		state := u64(seed) * 0x9E3779B97F4A7C15 + 1
		next :: proc(s: ^u64) -> int {
			s^ = s^ * 6364136223846793005 + 1442695040888963407
			return int(s^ >> 33)
		}
		switch seed % 3 {
		case 0: // all noise
			for i in 0 ..< glyf_size do f[glyf + i] = byte(next(&state))
		case 1: // all ones: composites of glyphs that are composites ...
			for i in 0 ..< glyf_size do f[glyf + i] = 0xFF
		case: // a few thousand bytes changed
			for _ in 0 ..< 3000 do f[glyf + next(&state) % glyf_size] = byte(next(&state))
		}
		ui := text_ui()
		defer gler.destroy(ui)
		testing.expectf(t, gler.add_font(ui, "Dmg", f) == "", "seed %d: the font did not load", seed)
		ink := ink_of_b(ui, "Dmg")
		// Components naming components until the data ends draw nothing.
		if seed % 3 == 1 do testing.expectf(t, ink == 0, "seed %d: %d pixels of ink from unreadable glyphs", seed, ink)
		// The other faces still draw.
		other := text_ui()
		defer gler.destroy(other)
		plain := ink_of_b(other, "Inter")
		testing.expectf(t, plain > 0, "seed %d: Inter drew nothing", seed)
	}
}

// A CFF2 font's charstrings are read with bounds checks too.
@(test)
font_load_damaged_cff2_charstrings :: proc(t: ^testing.T) {
	font := synthetic_cff2_font(0xE001)
	at, size := table_at(font, "CFF2")
	for seed in 0 ..< 16 {
		f := copy_of(font)
		for i in 0 ..< size do if (i * 7 + seed * 13) % 5 == 0 do f[at + i] = byte(i * 31 + seed * 17)
		ui := text_ui()
		defer gler.destroy(ui)
		_ = gler.add_font(ui, "Dmg", f)
		testing.expectf(t, ink_of_b(ui, "Inter") > 0, "seed %d", seed)
	}
}

// A charstring number (operand 28: a 16-bit integer).
@(private = "file")
cs_num :: proc(b: ^[dynamic]byte, v: int) {
	append(b, 28)
	synthetic_put16(b, v)
}

// A 'CFF ' (CFF 1) table with one glyph, the square of the other builders:
// the width operand in front of rmoveto, the outline in a local subroutine
// found through the Top DICT's Private DICT. `glyph`, when given, is glyph
// 1's charstring instead.
@(private = "file")
cff1_table :: proc(glyph: []byte = nil) -> (table: []byte, charstrings_end: int) {
	num :: cs_num
	dict_int :: proc(b: ^[dynamic]byte, v: int) {
		append(b, 29)
		synthetic_put32(b, v)
	}
	cs := synthetic_buf(32)
	num(&cs, 600) // the glyph's width
	num(&cs, 50)
	num(&cs, 0)
	append(&cs, 21) // rmoveto
	num(&cs, -107) // subroutine 0
	append(&cs, 10) // callsubr
	append(&cs, 14) // endchar
	if glyph != nil {
		clear(&cs)
		append(&cs, ..glyph)
	}
	sub := synthetic_buf(32)
	for v in ([6]int{500, 0, 0, 700, -500, 0}) do num(&sub, v)
	append(&sub, 5) // rlineto

	TOP_LEN :: 17
	charstrings := 4 + 6 + (3 + 2 + TOP_LEN) + 2 + 2
	private := charstrings + (2 + 1 + 3 + len(cs)) // the INDEX: count, offSize, 3 offsets, glyph 1's charstring
	b := synthetic_buf(128)
	append(&b, 1, 0, 4, 1) // major, minor, hdrSize, offSize
	synthetic_put16(&b, 1) // Name INDEX: "A"
	append(&b, 1, 1, 2, 'A')
	synthetic_put16(&b, 1) // Top DICT INDEX
	append(&b, 1, 1, 1 + TOP_LEN)
	dict_int(&b, charstrings)
	append(&b, 17) // CharStrings
	dict_int(&b, 6) // Private: size, offset
	dict_int(&b, private)
	append(&b, 18)
	synthetic_put16(&b, 0) // String INDEX
	synthetic_put16(&b, 0) // Global Subr INDEX
	assert(len(b) == charstrings)
	synthetic_put16(&b, 2) // CharStrings INDEX: glyph 0 empty, glyph 1
	append(&b, 1, 1, 1, byte(1 + len(cs)))
	append(&b, ..cs[:])
	assert(len(b) == private)
	dict_int(&b, 6) // Private DICT: Subrs, right after it
	append(&b, 19)
	synthetic_put16(&b, 1) // local Subr INDEX
	append(&b, 1, 1, byte(1 + len(sub)))
	append(&b, ..sub[:])
	return b[:], private
}

@(test)
font_cff1_face :: proc(t: ^testing.T) {
	table, _ := cff1_table()
	check_fallback_square(t, "Cff1", synthetic_font_with(0x4F54544F, 0xE001, "CFF ", table), "A\uE001")
}

// Charstring code: numbers and operators by name (the escaped ones of Type
// 2's arithmetic, storage and conditional operators as `12 x`).
@(private = "file")
charstring :: proc(code: string) -> []byte {
	Op :: struct {
		name:  string,
		bytes: []byte,
	}
	OPS :: [?]Op {
		{"rmoveto", {21}}, {"rlineto", {5}}, {"endchar", {14}},
		{"and", {12, 3}}, {"or", {12, 4}}, {"not", {12, 5}}, {"abs", {12, 9}}, {"add", {12, 10}}, {"sub", {12, 11}},
		{"div", {12, 12}}, {"neg", {12, 14}}, {"eq", {12, 15}}, {"drop", {12, 18}}, {"put", {12, 20}}, {"get", {12, 21}},
		{"ifelse", {12, 22}}, {"random", {12, 23}}, {"mul", {12, 24}}, {"sqrt", {12, 26}}, {"dup", {12, 27}},
		{"exch", {12, 28}}, {"index", {12, 29}}, {"roll", {12, 30}},
	}
	out := synthetic_buf(256)
	words: for word in strings.fields(code, context.temp_allocator) {
		for op in OPS do if op.name == word {
			append(&out, ..op.bytes)
			continue words
		}
		v, _ := strconv.parse_int(word)
		cs_num(&out, v)
	}
	return out[:]
}

// The dark pixels' box of "\uE001" set in `font` at 100px (black on white),
// from its text box's left and top. The square glyph: 5 px into its advance,
// 50 × 70 px, its bottom on the baseline 80 px down.
@(private = "file")
cff1_square_ink :: proc(font: []byte) -> (x0, y0, x1, y1, dark: int) {
	ui := gler.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	if gler.add_font(ui, "Ops", font) != "" do return
	gler.add_stylesheet(ui, "t.css", `#root { background: #ffffff } #t { position: absolute; left: 20px; top: 20px; font-family: Ops; font-size: 100px; line-height: 100px; color: #000000 }`)
	gler.mount(ui, gler.col(id = "root", children = {gler.text("\uE001", id = "t")}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	r := gler.rect(ui, gler.find(ui, "t"))
	x0, y0, x1, y1 = 1 << 30, 1 << 30, -1, -1
	for y in 0 ..< c.h do for x in 0 ..< c.w {
		if raster.pixel(&c, x, y).r >= 128 do continue
		x0, y0, x1, y1 = min(x0, x), min(y0, y), max(x1, x + 1), max(y1, y + 1)
		dark += 1
	}
	return x0 - int(r.x), y0 - int(r.y), x1 - int(r.x), y1 - int(r.y), dark
}

// A CFF glyph whose coordinates are computed with Type 2's arithmetic,
// storage and conditional operators draws the square: each operator's result
// is scaled so that a wrong one moves a corner by 40 px or more, and the
// last coordinate is rolled into place from the bottom of the stack.
@(test)
font_cff1_arithmetic_operators :: proc(t: ^testing.T) {
	glyph := charstring(`
600 150 3 div 0 rmoveto
0 1 or 400 mul 800 exch sub 400 sub
1000 0 put 0 get 500 sub
500 9 random 1 ifelse 500 sub add
0 not 500 mul 500 sub add
7 9 eq 500 mul
5 0 and 500 mul
-7 abs 49 sqrt add 50 mul
3 index neg
6 -1 roll
dup drop
rlineto endchar`)
	table, _ := cff1_table(glyph)
	x0, y0, x1, y1, dark := cff1_square_ink(synthetic_font_with(0x4F54544F, 0xE001, "CFF ", table))
	testing.expect_value(t, [4]int{x0, y0, x1, y1}, [4]int{5, 10, 55, 80})
	testing.expect_value(t, dark, 50 * 70)
}

// A charstring whose arithmetic is malformed (missing operands, a transient
// array index or roll count out of range, a division by zero, the root of a
// negative number, an overflow) draws nothing, and the font still loads.
@(test)
font_cff1_bad_arithmetic_draws_nothing :: proc(t: ^testing.T) {
	SQUARE :: " 50 0 rmoveto 500 0 0 700 -500 0 rlineto endchar"
	for code in ([?]string {
		"add", "1 sub", "div", "1 0 div", "-4 sqrt", "neg", "abs", "not", "1 and", "1 or", "1 eq", "mul",
		"drop", "dup", "exch", "1 exch", "index", "0 index", "1 2 2 index", "roll", "1 2 roll", "1 2 3 4 1 roll",
		"1 -1 put", "1 32 put", "put", "-1 get", "32 get", "get", "1 2 3 ifelse",
		"30000 30000 mul 30000 mul 30000 mul 30000 mul 30000 mul 30000 mul 30000 mul 30000 mul",
	}) {
		table, _ := cff1_table(charstring(strings.concatenate({code, SQUARE}, context.temp_allocator)))
		_, _, _, _, dark := cff1_square_ink(synthetic_font_with(0x4F54544F, 0xE001, "CFF ", table))
		testing.expectf(t, dark == 0, "%q drew %d pixels", code, dark)
	}
}

// A 'CFF ' table of `glyphs` charstrings (no subroutines, no Private DICT)
// and, when given, `charset` (from its format byte; nil: none in the Top
// DICT, the predefined ISOAdobe one, glyph = SID); `cid`: CID-keyed (an ROS
// in the Top DICT, after the charset).
@(private = "file")
cff1_glyphs_table :: proc(glyphs: [][]byte, charset: []byte = nil, cid := false) -> []byte {
	dict_int :: proc(b: ^[dynamic]byte, v: int) {
		append(b, 29)
		synthetic_put32(b, v)
	}
	top_len := (6 if charset == nil else 12) + (17 if cid else 0)
	charstrings := 4 + 6 + (3 + 2 + top_len) + 2 + 2
	data := 0
	for g in glyphs do data += len(g)
	charset_at := charstrings + 2 + 1 + 2 * (len(glyphs) + 1) + data
	b := synthetic_buf(charset_at + len(charset))
	append(&b, 1, 0, 4, 1) // major, minor, hdrSize, offSize
	synthetic_put16(&b, 1) // Name INDEX: "A"
	append(&b, 1, 1, 2, 'A')
	synthetic_put16(&b, 1) // Top DICT INDEX
	append(&b, 1, 1, byte(1 + top_len))
	dict_int(&b, charstrings)
	append(&b, 17) // CharStrings
	if charset != nil {
		dict_int(&b, charset_at)
		append(&b, 15) // charset
	}
	if cid {
		for _ in 0 ..< 3 do dict_int(&b, 0)
		append(&b, 12, 30) // ROS
	}
	synthetic_put16(&b, 0) // String INDEX
	synthetic_put16(&b, 0) // Global Subr INDEX
	assert(len(b) == charstrings)
	synthetic_put16(&b, len(glyphs)) // CharStrings INDEX, 2-byte offsets
	append(&b, 2)
	at := 1
	synthetic_put16(&b, at)
	for g in glyphs {
		at += len(g)
		synthetic_put16(&b, at)
	}
	for g in glyphs do append(&b, ..g)
	assert(len(b) == charset_at)
	append(&b, ..charset)
	return b[:]
}

// An accented glyph made with endchar's seac arguments (Type 2 charstrings,
// Appendix C) draws its base, StandardEncoding's "A" (code 65, SID 34), at
// its origin and its accent, "acute" (code 194, SID 125), with its origin at
// (adx, ady) = (150, 600): the base a 500 x 500 square from (50, 0), the
// accent a 200 x 100 box from its origin, so at 100px the ink is the 50 x 50
// px square from x 5 and, 10 px above it, the 20 x 10 px accent from x 15
// (from the text box's left; the baseline 80 px down). The glyphs are found
// through each kind of charset: SIDs one by one (format 0), ranges (format
// 1 and 2), and the predefined ISOAdobe one (glyph = SID). Codes naming no
// glyph, an Expert charset and a CID-keyed font draw nothing.
@(test)
font_cff1_seac_composes_base_and_accent :: proc(t: ^testing.T) {
	A, ACUTE :: 34, 125
	base := charstring("700 50 0 rmoveto 500 0 0 500 -500 0 rlineto endchar")
	accent := charstring("0 0 0 rmoveto 200 0 0 100 -200 0 rlineto endchar")
	composite :: proc(bchar, achar: int) -> []byte {
		return charstring(fmt.tprintf("700 150 600 %d %d endchar", bchar, achar))
	}
	empty := charstring("endchar")
	// Glyph 1 the composite, 2 the base, 3 the accent; SIDs 300, 34, 125.
	set := [4][]byte{empty, composite(65, 194), base, accent}
	format0 := synthetic_buf(8)
	append(&format0, 0)
	for sid in ([3]int{300, A, ACUTE}) do synthetic_put16(&format0, sid)
	format1 := synthetic_buf(12)
	append(&format1, 1)
	for r in ([3][2]int{{300, 0}, {A, 0}, {ACUTE, 0}}) {
		synthetic_put16(&format1, r[0])
		append(&format1, byte(r[1]))
	}
	format2 := synthetic_buf(12)
	append(&format2, 2)
	for r in ([3][2]int{{300, 0}, {A, 0}, {ACUTE, 0}}) {
		synthetic_put16(&format2, r[0])
		synthetic_put16(&format2, r[1])
	}
	// ISOAdobe: the base and accent at glyphs 34 and 125.
	iso := make([][]byte, 126, context.temp_allocator)
	for &g in iso do g = empty
	iso[1], iso[A], iso[ACUTE] = composite(65, 194), base, accent
	for c in ([?]struct {
		name:    string,
		glyphs:  [][]byte,
		charset: []byte,
	}{{"format 0", set[:], format0[:]}, {"format 1", set[:], format1[:]}, {"format 2", set[:], format2[:]}, {"ISOAdobe", iso, nil}}) {
		font := synthetic_font_with(0x4F54544F, 0xE001, "CFF ", cff1_glyphs_table(c.glyphs, c.charset))
		ink := cff1_ink(font)
		testing.expectf(t, ink.square == {5, 30, 55, 80}, "%s: base square %v", c.name, ink.square)
		testing.expectf(t, ink.accent == {15, 10, 35, 20}, "%s: accent %v", c.name, ink.accent)
		testing.expectf(t, ink.dark == 50 * 50 + 20 * 10, "%s: %d dark pixels", c.name, ink.dark)
	}
	// Nothing to compose: a code without a glyph (StandardEncoding 127; "B",
	// whose SID 35 the charset lacks), an Expert charset, a CID-keyed font.
	for glyphs, k in ([2][4][]byte{{empty, composite(127, 194), base, accent}, {empty, composite(66, 194), base, accent}}) {
		g := glyphs
		font := synthetic_font_with(0x4F54544F, 0xE001, "CFF ", cff1_glyphs_table(g[:], format0[:]))
		testing.expectf(t, cff1_ink(font).dark == 0, "unknown code %d drew", k)
	}
	expert := cff1_glyphs_table(set[:], format0[:])
	wr32(expert, 4 + 6 + 5 + 6 + 1, 1) // the charset operand (after the CharStrings one): Expert
	testing.expect_value(t, cff1_ink(synthetic_font_with(0x4F54544F, 0xE001, "CFF ", expert)).dark, 0)
	cid := cff1_glyphs_table(set[:], format0[:], cid = true)
	testing.expect_value(t, cff1_ink(synthetic_font_with(0x4F54544F, 0xE001, "CFF ", cid)).dark, 0)
}

// The ink of "\uE001" set in `font` at 100px (black on white) from its text
// box's left and top: the box of the rows at or under 30 px from the top
// (`square`), the box of those above (`accent`), and the dark pixels.
@(private = "file")
Cff1_Ink :: struct {
	square, accent: [4]int,
	dark:           int,
}

@(private = "file")
cff1_ink :: proc(font: []byte) -> (ink: Cff1_Ink) {
	ui := gler.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	if gler.add_font(ui, "Seac", font) != "" do return
	gler.add_stylesheet(ui, "t.css", `#root { background: #ffffff } #t { position: absolute; left: 20px; top: 20px; font-family: Seac; font-size: 100px; line-height: 100px; color: #000000 }`)
	gler.mount(ui, gler.col(id = "root", children = {gler.text("\uE001", id = "t")}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	r := gler.rect(ui, gler.find(ui, "t"))
	ink.square, ink.accent = {1 << 30, 1 << 30, -1, -1}, {1 << 30, 1 << 30, -1, -1}
	for y in 0 ..< c.h do for x in 0 ..< c.w {
		if raster.pixel(&c, x, y).r >= 128 do continue
		ink.dark += 1
		px, py := x - int(r.x), y - int(r.y)
		b := &ink.square if py >= 30 else &ink.accent
		b^ = {min(b[0], px), min(b[1], py), max(b[2], px + 1), max(b[3], py + 1)}
	}
	return
}

@(test)
font_load_damaged_cff1 :: proc(t: ^testing.T) {
	table, charstrings_end := cff1_table()
	font := synthetic_font_with(0x4F54544F, 0xE001, "CFF ", table)
	ui := text_ui()
	defer gler.destroy(ui)
	at, size := table_at(font, "CFF ")
	// Cut before the end of the CharStrings, the CFF is refused (cut later,
	// glyphs lose their local subroutines and draw nothing).
	for n in 0 ..< charstrings_end {
		f := copy_of(font)
		wr32(f, record_of(f, "CFF ") + 12, n)
		testing.expectf(t, gler.add_font(ui, "Dmg", f) != "", "'CFF ' cut to %d bytes loaded", n)
	}
	// Bytes changed: loads or not, never a crash.
	for seed in 0 ..< 64 {
		f := copy_of(font)
		for i in 0 ..< size do if (i * 7 + seed * 13) % 9 == 0 do f[at + i] = byte(i * 31 + seed * 17)
		_ = gler.add_font(ui, "Dmg", f)
	}
	testing.expect(t, ink_of_b(ui, "Dmg") > 0)
}

// A 'name' table giving `family` as the font's family (name 1, Windows
// Unicode, UTF-16).
synthetic_name_table :: proc(family: string) -> []byte {
	b := synthetic_buf(64)
	units := 0
	for r in family do units += 2 if r > 0xFFFF else 1
	for v in ([?]int{0, 1, 18, 3, 1, 0x409, 1, 2 * units, 0}) do synthetic_put16(&b, v) // format, count, storage; one record
	for r in family {
		if r > 0xFFFF {
			synthetic_put16(&b, 0xD800 + int(r - 0x10000) >> 10)
			synthetic_put16(&b, 0xDC00 + int(r - 0x10000) & 0x3FF)
		} else {
			synthetic_put16(&b, int(r))
		}
	}
	return b[:]
}

// A collection (.ttc) of `fonts`: the header, then each font, its table
// offsets moved to where it lands.
synthetic_collection :: proc(fonts: [][]byte) -> []byte {
	out := synthetic_buf(4096)
	append(&out, 't', 't', 'c', 'f')
	synthetic_put32(&out, 0x00010000)
	synthetic_put32(&out, len(fonts))
	at := 12 + 4 * len(fonts)
	for f in fonts {
		synthetic_put32(&out, at)
		at += (len(f) + 3) &~ 3
	}
	for f in fonts {
		base := len(out)
		append(&out, ..f)
		for len(out) % 4 != 0 do append(&out, 0)
		for k in 0 ..< rd16(f, 4) do wr32(out[:], base + 12 + 16 * k + 8, rd32(f, 12 + 16 * k + 8) + base)
	}
	return out[:]
}

// The square font mapping `cp` (fallback_test.odin), named `family`, its
// 'OS/2' weight `weight`.
@(private = "file")
named_square_font :: proc(cp: rune, family: string, weight := 400) -> []byte {
	f := synthetic_glyf_font_with(cp, {"name"}, {synthetic_name_table(family)})
	os2, _ := table_at(f, "OS/2")
	wr16(f, os2 + 4, weight)
	return f
}

// A collection's fonts are each a face: `add_font` and `@font-face` read the
// one whose 'name' gives their family (by weight when several do), and the
// first when none does.
@(test)
font_collection_face_by_family :: proc(t: ^testing.T) {
	ttc := synthetic_collection({
		named_square_font(0xE001, "Alpha"),
		named_square_font(0xE060, "Beta"),
		named_square_font(0x263A, "Beta", 700),
	})
	check_fallback_square(t, "Alpha", ttc, "A\uE001")
	check_fallback_square(t, "beta", ttc, "A\uE060") // names match ignoring case
	check_fallback_square(t, "Other", ttc, "A\uE001")

	tmp, _ := os.temp_directory(context.temp_allocator)
	path := fmt.tprintf("%s/gler-collection-%d.ttc", tmp, os.get_pid())
	testing.expect_value(t, os.write_entire_file(path, ttc), nil)
	defer os.remove(path)
	ui := gler.create({size = {400, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "t.css", fmt.tprintf(`
@font-face {{ font-family: Beta; src: url(%s) }}
@font-face {{ font-family: Beta; src: url(%s); font-weight: 700 }}
#root {{ background: #ffffff }}
text {{ position: absolute; left: 20px; font-family: Beta; font-size: 100px; line-height: 100px; color: #000000 }}
#regular {{ top: 0 }}
#bold {{ top: 100px; font-weight: 700 }}
`, path, path))
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "style errors: %v", gler.style_errors(ui))
	gler.mount(ui, gler.col(id = "root", children = {gler.text("\uE060", id = "regular"), gler.text("\u263A", id = "bold")}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	// Each square (fallback_test.odin's glyph, 50 × 70 px at 100px) solid black.
	for id in ([2]string{"regular", "bold"}) {
		r := gler.rect(ui, gler.find(ui, id))
		dark := 0
		for y in int(r.y) ..< int(r.y + r.h) do for x in int(r.x) ..< int(r.x + r.w) do if raster.pixel(&c, x, y).r < 128 do dark += 1
		testing.expectf(t, dark == 50 * 70, "%s: %d dark pixels, want the 50 × 70 square", id, dark)
	}
}

// An `@font-face` whose file does not load is a style error naming why, and
// the page keeps drawing with the fonts it has.
@(test)
font_face_rule_reports_damaged_file :: proc(t: ^testing.T) {
	path := tmp_path("gler-damaged-font-%d.ttf", os.get_pid())
	testing.expect_value(t, os.write_entire_file(path, INTER[:300]), nil)
	defer os.remove(path)
	empty := tmp_path("gler-empty-font-%d.ttf", os.get_pid())
	testing.expect_value(t, os.write_entire_file(empty, ""), nil)
	defer os.remove(empty)

	ui := gler.create({size = {400, 100}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	css := fmt.tprintf(
		`
@font-face {{ font-family: Cut; src: url(%s) }}
@font-face {{ font-family: Nul; src: url(%s) }}
#root {{ background: #ffffff }}
#a, #b {{ font-family: Cut, Nul, Inter; font-size: 24px; color: #000000 }}
`,
		path,
		empty,
	)
	gler.add_stylesheet(ui, "t.css", css)
	errs := gler.style_errors(ui)
	testing.expect_value(t, len(errs), 2)
	for e in errs {
		testing.expectf(t, strings.contains(e.message, "no src loads"), "%s", e.message)
		want := "lies outside the file" if strings.contains(e.message, "Cut") else "too short to be a font"
		testing.expectf(t, strings.contains(e.message, want), "%s", e.message)
	}
	testing.expect(t, render_ink_b(ui) > 0)
}

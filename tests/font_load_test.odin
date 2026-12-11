package skald_tests

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

// Font files that are empty, cut off or damaged are refused when they are
// added (`add_font`, `@font-face`) and never crash the app: Skald checks a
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
	// Smaller than the fields Skald reads.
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
text_ui :: proc() -> ^sk.UI {
	return sk.create({size = {400, 100}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
}

// Styles #a and #b black on white in `family` then Inter (`family`'s fonts
// are added before this), and renders them with `render_ink_b`.
@(private = "file")
ink_of_b :: proc(ui: ^sk.UI, family: string) -> int {
	css := fmt.tprintf("#root {{ background: #ffffff }} #a, #b {{ font-family: %s, Inter; font-size: 24px; color: #000000 }}", family)
	sk.add_stylesheet(ui, "t.css", css)
	return render_ink_b(ui)
}

// Mounts "Wg" as #a and #b, renders, and counts the non-white pixels of #b.
@(private = "file")
render_ink_b :: proc(ui: ^sk.UI) -> int {
	sk.mount(ui, sk.col(id = "root", children = {sk.text("Wg", id = "a"), sk.text("Wg", id = "b")}))
	c := sk.render(ui)
	defer raster.destroy_canvas(&c)
	r := sk.rect(ui, sk.find(ui, "b"))
	ink := 0
	for y in int(r.y) ..< int(r.y + r.h) do for x in int(r.x) ..< int(r.x + r.w) {
		if raster.pixel(&c, x, y).rgb != {255, 255, 255} do ink += 1
	}
	return ink
}

@(private = "file")
expect_refused :: proc(t: ^testing.T, ui: ^sk.UI, cases: []Damaged) {
	for c in cases do testing.expectf(t, !sk.add_font(ui, "Dmg", c.font), "%s: the font loaded", c.name)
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
	defer sk.destroy(ui)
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
	defer sk.destroy(ui)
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
		for c in cases do testing.expectf(t, !sk.add_font(ui, "Dmg", c.font), "%s %s: the font loaded", outlines, c.name)
		// The undamaged font loads.
		testing.expectf(t, sk.add_font(ui, "Ok", font), "%s: the intact font did not load", outlines)
	}
	testing.expect(t, ink_of_b(ui, "Ok") > 0)
}

// Cut at every table's last byte or inside the directory, a font is refused;
// cut anywhere else it loads or is refused, and never crashes.
@(test)
font_load_truncated :: proc(t: ^testing.T) {
	ui := text_ui()
	defer sk.destroy(ui)
	for tag in ([?]string{"cmap", "head", "hhea", "hmtx", "maxp", "glyf", "loca"}) {
		at, size := table_at(INTER, tag)
		testing.expectf(t, !sk.add_font(ui, "Cut", INTER[:at + size - 1]), "cut inside '%s': the font loaded", tag)
	}
	for n := 0; n < 300; n += 7 do testing.expectf(t, !sk.add_font(ui, "Cut", INTER[:n]), "%d bytes loaded", n)
	for k in 1 ..< 64 do sk.add_font(ui, "Cut", INTER[:len(INTER) * k / 64])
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
		defer sk.destroy(ui)
		testing.expectf(t, sk.add_font(ui, "Dmg", f), "seed %d: the font did not load", seed)
		ink := ink_of_b(ui, "Dmg")
		// Components naming components until the data ends draw nothing.
		if seed % 3 == 1 do testing.expectf(t, ink == 0, "seed %d: %d pixels of ink from unreadable glyphs", seed, ink)
		// The other faces still draw.
		other := text_ui()
		defer sk.destroy(other)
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
		defer sk.destroy(ui)
		sk.add_font(ui, "Dmg", f)
		testing.expectf(t, ink_of_b(ui, "Inter") > 0, "seed %d", seed)
	}
}

// A 'CFF ' (CFF 1) table with one glyph, the square of the other builders:
// the width operand in front of rmoveto, the outline in a local subroutine
// found through the Top DICT's Private DICT.
@(private = "file")
cff1_table :: proc() -> (table: []byte, charstrings_end: int) {
	num :: proc(b: ^[dynamic]byte, v: int) {
		append(b, 28)
		synthetic_put16(b, v)
	}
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

@(test)
font_load_damaged_cff1 :: proc(t: ^testing.T) {
	table, charstrings_end := cff1_table()
	font := synthetic_font_with(0x4F54544F, 0xE001, "CFF ", table)
	ui := text_ui()
	defer sk.destroy(ui)
	at, size := table_at(font, "CFF ")
	// Cut before the end of the CharStrings, the CFF is refused (cut later,
	// glyphs lose their local subroutines and draw nothing).
	for n in 0 ..< charstrings_end {
		f := copy_of(font)
		wr32(f, record_of(f, "CFF ") + 12, n)
		testing.expectf(t, !sk.add_font(ui, "Dmg", f), "'CFF ' cut to %d bytes loaded", n)
	}
	// Bytes changed: loads or not, never a crash.
	for seed in 0 ..< 64 {
		f := copy_of(font)
		for i in 0 ..< size do if (i * 7 + seed * 13) % 9 == 0 do f[at + i] = byte(i * 31 + seed * 17)
		sk.add_font(ui, "Dmg", f)
	}
	testing.expect(t, ink_of_b(ui, "Dmg") > 0)
}

// An `@font-face` whose file does not load is a style error naming why, and
// the page keeps drawing with the fonts it has.
@(test)
font_face_rule_reports_damaged_file :: proc(t: ^testing.T) {
	path := fmt.tprintf("/tmp/skald-damaged-font-%d.ttf", posix.getpid())
	testing.expect_value(t, os.write_entire_file(path, INTER[:300]), nil)
	defer os.remove(path)

	ui := sk.create({size = {400, 100}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer sk.destroy(ui)
	css := fmt.tprintf(
		`
@font-face {{ font-family: Cut; src: url(%s) }}
@font-face {{ font-family: Nul; src: url(/dev/null) }}
#root {{ background: #ffffff }}
#a, #b {{ font-family: Cut, Nul, Inter; font-size: 24px; color: #000000 }}
`,
		path,
	)
	sk.add_stylesheet(ui, "t.css", css)
	errs := sk.style_errors(ui)
	testing.expect_value(t, len(errs), 2)
	for e in errs {
		testing.expectf(t, strings.contains(e.message, "no src loads"), "%s", e.message)
		want := "lies outside the file" if strings.contains(e.message, "Cut") else "too short to be a font"
		testing.expectf(t, strings.contains(e.message, want), "%s", e.message)
	}
	testing.expect(t, render_ink_b(ui) > 0)
}

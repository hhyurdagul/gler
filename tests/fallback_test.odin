package gler_tests

import "core:fmt"
import "core:hash"
import "core:slice"
import "core:strings"
import "core:testing"
import "../gler"
import raster "../gler/raster"

// Font fallback against tiny fonts built here: each maps one codepoint to a
// solid square (outline fonts) or a solid-color 20×20 bitmap (CBDT), so the
// tests know exactly where the fallback glyph lands. Inter maps much of the
// BMP private use area (U+E000, U+E002...) and U+2764, so the codepoints are
// ones it lacks: U+E001, U+E060, U+263A, U+1F600 and U+F0000.
//
// Geometry: upem 1000, glyph 1 is x 50..550, y 0..700 with advance 600, so at
// 40px it is 20×28 px, 2px right of its pen, its bottom on the baseline. A
// color glyph is 20 px at ppem 20 with bearingY 16: at 40px, 40×40 px from
// its pen, top 32 px above the baseline. With line-height 50px and Inter
// first (ascent 1984/2048, descent 494/2048 → 39 + 10 px at 40px) the
// baseline is 39 px below the line top.

@(private = "file")
BASELINE :: 39

@(private = "file")
Font :: struct {
	family: string,
	data:   []byte,
}

// A UI of 400×300 px with `fonts` added (all must load) before `css`.
@(private = "file")
fallback_ui :: proc(t: ^testing.T, css: string, fonts: []Font) -> ^gler.UI {
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	for f in fonts do testing.expectf(t, gler.add_font(ui, f.family, f.data) == "", "add_font %s", f.family)
	gler.add_stylesheet(ui, "t.css", css)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "style errors: %v", gler.style_errors(ui))
	return ui
}

// How many pixels of [x0, x1) × [y0, y1) are `want`.
@(private = "file")
count_rgb :: proc(c: ^raster.Canvas, x0, y0, x1, y1: int, want: [3]u8) -> (hit, total: int) {
	for y in y0 ..< y1 do for x in x0 ..< x1 {
		if raster.pixel(c, x, y).rgb == want do hit += 1
		total += 1
	}
	return
}

@(private = "file")
BLACK :: [3]u8{0, 0, 0}
@(private = "file")
WHITE :: [3]u8{255, 255, 255}
@(private = "file")
RED :: [4]u8{255, 0, 0, 255}
@(private = "file")
GREEN :: [4]u8{0, 255, 0, 255}

// "A" then a square only `family`'s face has: the square is drawn after the
// A, from the second family of the list; with Inter alone it is not.
@(private = "file")
expect_fallback_square :: proc(t: ^testing.T, family: string, font: []byte, text: string) {
	css := strings.concatenate({`
#root { background: #ffffff }
.t { position: absolute; left: 20px; font-size: 40px; line-height: 50px; color: #000000 }
#with { top: 20px; font-family: Inter, `, family, ` }
#without { top: 120px; font-family: Inter }
`}, context.temp_allocator)
	ui := fallback_ui(t, css, {{family, font}})
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	gler.add(ui, root, gler.text(text, id = "with", class = "t"))
	gler.add(ui, root, gler.text(text, id = "without", class = "t"))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)

	r := gler.rect(ui, gler.find(ui, "with"))
	// The square: 2..22 px into its 24 px advance, the last in the line.
	sx0, sx1 := int(r.x + r.w) - 22, int(r.x + r.w) - 2
	base := int(r.y) + BASELINE
	hit, total := count_rgb(&c, sx0 + 3, base - 25, sx1 - 3, base - 3, BLACK)
	testing.expectf(t, hit == total, "%s: %d of %d square pixels black", family, hit, total)
	// Above and below it, inside the line box: background.
	mid := (sx0 + sx1) / 2
	testing.expect_value(t, raster.pixel(&c, mid, int(r.y) + 4).rgb, WHITE)
	testing.expect_value(t, raster.pixel(&c, mid, base + 6).rgb, WHITE)

	// Without the family Inter (or a system font) draws something else there.
	other := int(gler.rect(ui, gler.find(ui, "without")).y) + BASELINE
	hit, total = count_rgb(&c, sx0 + 3, other - 25, sx1 - 3, other - 3, BLACK)
	testing.expectf(t, hit < total, "%s: Inter alone drew the square", family)
}

@(test)
fallback_uses_font_family_list :: proc(t: ^testing.T) {
	expect_fallback_square(t, "Box", glyf_font(0xE060), "A\uE060")
}

@(test)
fallback_cff2_face :: proc(t: ^testing.T) {
	expect_fallback_square(t, "Cff", cff2_font(0xE001), "A\uE001")
}

// A color glyph from the list draws its bitmap, not the text color.
@(test)
fallback_color_glyph :: proc(t: ^testing.T) {
	ui := fallback_ui(t, `
#root { background: #ffffff }
#e { position: absolute; left: 20px; top: 20px; font-size: 40px; line-height: 50px; color: #0000ff; font-family: Inter, Emo }
`, {{"Emo", cbdt_font(0x1F600, RED)}})
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	gler.add(ui, root, gler.text("\U0001F600", id = "e"))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	r := gler.rect(ui, gler.find(ui, "e"))
	testing.expect_value(t, r.w, 40) // the advance: one em
	// The bitmap: x 20..60, 32 px above the baseline to 8 below.
	base := int(r.y) + BASELINE
	hit, total := count_rgb(&c, 24, base - 28, 56, base + 4, RED.rgb)
	testing.expectf(t, hit == total, "%d of %d bitmap pixels red", hit, total)
	testing.expect_value(t, raster.pixel(&c, 40, int(r.y) + 3).rgb, WHITE)
	blue, _ := count_rgb(&c, 0, 0, 100, 100, {0, 0, 255})
	testing.expect_value(t, blue, 0)
}

// U+263A is text-presented: alone it takes the first family that has it
// (an outline square in the text color); with U+FE0F the color face of the
// list comes first.
@(test)
fallback_emoji_presentation_prefers_color :: proc(t: ^testing.T) {
	ui := fallback_ui(t, `
#root { background: #ffffff }
.t { position: absolute; left: 20px; font-size: 40px; line-height: 50px; color: #000000; font-family: Inter, Txt, Emo }
#emoji { top: 20px }
#plain { top: 120px }
`, {{"Txt", glyf_font(0x263A)}, {"Emo", cbdt_font(0x263A, GREEN)}})
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	gler.add(ui, root, gler.text("\u263A\uFE0F", id = "emoji", class = "t"))
	gler.add(ui, root, gler.text("\u263A", id = "plain", class = "t"))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)

	e := int(gler.rect(ui, gler.find(ui, "emoji")).y) + BASELINE
	hit, total := count_rgb(&c, 24, e - 28, 56, e + 4, GREEN.rgb)
	testing.expectf(t, hit == total, "emoji: %d of %d bitmap pixels green", hit, total)

	p := int(gler.rect(ui, gler.find(ui, "plain")).y) + BASELINE
	hit, total = count_rgb(&c, 25, p - 25, 39, p - 3, BLACK)
	testing.expectf(t, hit == total, "text: %d of %d square pixels black", hit, total)
	green, _ := count_rgb(&c, 0, p - 39, 100, p + 11, GREEN.rgb)
	testing.expect_value(t, green, 0)
}

// line-height: normal fits the tallest face the text uses.
@(test)
fallback_line_height_grows :: proc(t: ^testing.T) {
	ui := fallback_ui(t, `
#root { background: #ffffff }
.t { position: absolute; left: 20px; font-size: 40px; color: #000000; font-family: Inter, Tall }
#plain { top: 20px }
#tall { top: 100px }
`, {{"Tall", glyf_font(0xF0000, 1500, -500)}})
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	gler.add(ui, root, gler.text("A", id = "plain", class = "t"))
	gler.add(ui, root, gler.text("A\U000F0000", id = "tall", class = "t"))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	plain := gler.rect(ui, gler.find(ui, "plain"))
	tall := gler.rect(ui, gler.find(ui, "tall"))
	// Inter: (1984 + 494) / 2048 em; with Tall: 1.5 em above, 0.5 below.
	testing.expectf(t, abs(plain.h - 2478.0 / 2048 * 40) < 1, "plain line %v", plain.h)
	testing.expectf(t, abs(tall.h - 80) < 1, "tall line %v", tall.h)
	// The square sits on the baseline 60 px down (1.5 em).
	sx0, sx1 := int(tall.x + tall.w) - 22, int(tall.x + tall.w) - 2
	base := int(tall.y) + 60
	hit, total := count_rgb(&c, sx0 + 3, base - 25, sx1 - 3, base - 3, BLACK)
	testing.expectf(t, hit == total, "%d of %d square pixels black", hit, total)
	testing.expect_value(t, raster.pixel(&c, (sx0 + sx1) / 2, base + 6).rgb, WHITE)
}

// A text shadow draws a color glyph's silhouette in the shadow color.
@(test)
fallback_color_glyph_shadow :: proc(t: ^testing.T) {
	ui := fallback_ui(t, `
#root { background: #ffffff }
#e { position: absolute; left: 20px; top: 20px; font-size: 40px; line-height: 50px; color: #0000ff; font-family: Inter, Emo; text-shadow: 30px 0 0 #00ff00 }
`, {{"Emo", cbdt_font(0x1F600, RED)}})
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	gler.add(ui, root, gler.text("\U0001F600", id = "e"))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	base := int(gler.rect(ui, gler.find(ui, "e")).y) + BASELINE
	// The glyph (x 20..60) over its shadow (x 50..90).
	hit, total := count_rgb(&c, 24, base - 28, 46, base + 4, RED.rgb)
	testing.expectf(t, hit == total, "%d of %d glyph pixels red", hit, total)
	hit, total = count_rgb(&c, 64, base - 28, 86, base + 4, GREEN.rgb)
	testing.expectf(t, hit == total, "%d of %d shadow pixels green", hit, total)
	testing.expect_value(t, raster.pixel(&c, 75, base - 37).rgb, WHITE)
	testing.expect_value(t, raster.pixel(&c, 95, base - 12).rgb, WHITE)
}

// Font builders. Every table is big-endian; the result and its parts are
// temp-allocated.

@(private = "file")
Table :: struct {
	tag:  string,
	data: []byte,
}

@(private = "file")
put16 :: proc(b: ^[dynamic]byte, v: int) {
	append(b, byte(v >> 8), byte(v))
}

@(private = "file")
put32 :: proc(b: ^[dynamic]byte, v: int) {
	append(b, byte(v >> 24), byte(v >> 16), byte(v >> 8), byte(v))
}

@(private = "file")
buf :: proc(size: int) -> [dynamic]byte {
	return make([dynamic]byte, 0, size, context.temp_allocator)
}

// An sfnt file: table directory (sorted by tag, with checksums) then the
// tables, each 4-byte aligned.
@(private = "file")
sfnt :: proc(version: int, tables: []Table) -> []byte {
	slice.sort_by(tables, proc(a, b: Table) -> bool {return a.tag < b.tag})
	n := len(tables)
	sel := 0
	for 1 << uint(sel + 1) <= n do sel += 1
	out := buf(1024)
	put32(&out, version)
	put16(&out, n)
	put16(&out, (1 << uint(sel)) * 16)
	put16(&out, sel)
	put16(&out, n * 16 - (1 << uint(sel)) * 16)
	at := 12 + 16 * n
	for tb in tables {
		sum: u32
		for k := 0; k < len(tb.data); k += 4 {
			word: u32
			for j in 0 ..< 4 do word = word << 8 | u32(tb.data[k + j] if k + j < len(tb.data) else 0)
			sum += word
		}
		append(&out, ..transmute([]byte)tb.tag)
		put32(&out, int(sum))
		put32(&out, at)
		put32(&out, len(tb.data))
		at += (len(tb.data) + 3) &~ 3
	}
	for tb in tables {
		append(&out, ..tb.data)
		for len(out) % 4 != 0 do append(&out, 0)
	}
	return out[:]
}

// One codepoint to glyph 1: format 4 for the BMP, else format 12.
@(private = "file")
cmap_table :: proc(cp: rune) -> []byte {
	b := buf(64)
	put16(&b, 0) // version
	put16(&b, 1) // one encoding record
	put16(&b, 3)
	put16(&b, 1 if cp <= 0xFFFF else 10)
	put32(&b, 12)
	c := int(cp)
	if cp <= 0xFFFF {
		put16(&b, 4)
		put16(&b, 32) // length
		put16(&b, 0) // language
		put16(&b, 4) // segCountX2: [cp] and the closing 0xFFFF
		put16(&b, 4) // searchRange
		put16(&b, 1) // entrySelector
		put16(&b, 0) // rangeShift
		put16(&b, c) // endCode
		put16(&b, 0xFFFF)
		put16(&b, 0) // reservedPad
		put16(&b, c) // startCode
		put16(&b, 0xFFFF)
		put16(&b, (1 - c) & 0xFFFF) // idDelta: cp + delta = 1
		put16(&b, 1)
		put16(&b, 0) // idRangeOffset
		put16(&b, 0)
	} else {
		put16(&b, 12)
		put16(&b, 0)
		put32(&b, 28) // length
		put32(&b, 0) // language
		put32(&b, 1) // one group
		put32(&b, c)
		put32(&b, c)
		put32(&b, 1)
	}
	return b[:]
}

@(private = "file")
head_table :: proc(ascent, descent: int) -> []byte {
	b := buf(54)
	put32(&b, 0x00010000) // version
	put32(&b, 0x00010000) // fontRevision
	put32(&b, 0) // checksumAdjustment
	put32(&b, 0x5F0F3CF5) // magicNumber
	put16(&b, 3) // flags: baseline and lsb at 0
	put16(&b, 1000) // unitsPerEm
	for _ in 0 ..< 4 do put32(&b, 0) // created, modified
	put16(&b, 0) // xMin
	put16(&b, descent) // yMin
	put16(&b, 600) // xMax
	put16(&b, ascent) // yMax
	put16(&b, 0) // macStyle
	put16(&b, 8) // lowestRecPPEM
	put16(&b, 2) // fontDirectionHint
	put16(&b, 0) // indexToLocFormat: short
	put16(&b, 0) // glyphDataFormat
	return b[:]
}

@(private = "file")
hhea_table :: proc(ascent, descent, advance: int) -> []byte {
	b := buf(36)
	put32(&b, 0x00010000)
	put16(&b, ascent)
	put16(&b, descent)
	put16(&b, 0) // lineGap
	put16(&b, advance) // advanceWidthMax
	put16(&b, 0) // minLeftSideBearing
	put16(&b, 0) // minRightSideBearing
	put16(&b, advance) // xMaxExtent
	put16(&b, 1) // caretSlopeRise
	put16(&b, 0) // caretSlopeRun
	put16(&b, 0) // caretOffset
	for _ in 0 ..< 4 do put16(&b, 0)
	put16(&b, 0) // metricDataFormat
	put16(&b, 2) // numberOfHMetrics
	return b[:]
}

// Glyphs 0 and 1 both advance `advance`; glyph 1's left side bearing is `lsb`.
@(private = "file")
hmtx_table :: proc(advance, lsb: int) -> []byte {
	b := buf(8)
	put16(&b, advance)
	put16(&b, 0)
	put16(&b, advance)
	put16(&b, lsb)
	return b[:]
}

// Version 1.0 (TrueType outlines) or 0.5 (CFF2, bitmaps), two glyphs.
@(private = "file")
maxp_table :: proc(v1: bool) -> []byte {
	b := buf(32)
	if !v1 {
		put32(&b, 0x00005000)
		put16(&b, 2)
		return b[:]
	}
	put32(&b, 0x00010000)
	put16(&b, 2) // numGlyphs
	put16(&b, 4) // maxPoints
	put16(&b, 1) // maxContours
	put16(&b, 0) // maxCompositePoints
	put16(&b, 0) // maxCompositeContours
	put16(&b, 2) // maxZones
	for _ in 0 ..< 9 do put16(&b, 0) // twilight points .. component depth
	return b[:]
}

@(private = "file")
os2_table :: proc(cp: rune, ascent, descent: int) -> []byte {
	b := buf(96)
	put16(&b, 4) // version
	put16(&b, 600) // xAvgCharWidth
	put16(&b, 400) // usWeightClass
	put16(&b, 5) // usWidthClass
	put16(&b, 0) // fsType
	put16(&b, 650) // ySubscriptXSize
	put16(&b, 600) // ySubscriptYSize
	put16(&b, 0) // ySubscriptXOffset
	put16(&b, 75) // ySubscriptYOffset
	put16(&b, 650) // ySuperscriptXSize
	put16(&b, 600) // ySuperscriptYSize
	put16(&b, 0) // ySuperscriptXOffset
	put16(&b, 350) // ySuperscriptYOffset
	put16(&b, 50) // yStrikeoutSize
	put16(&b, 300) // yStrikeoutPosition
	put16(&b, 0) // sFamilyClass
	for _ in 0 ..< 10 do append(&b, 0) // panose
	for _ in 0 ..< 4 do put32(&b, 0) // ulUnicodeRange1-4
	append(&b, 'N', 'O', 'N', 'E') // achVendID
	put16(&b, 0x40) // fsSelection: REGULAR
	first := min(int(cp), 0xFFFF)
	put16(&b, first) // usFirstCharIndex
	put16(&b, first) // usLastCharIndex
	put16(&b, ascent) // sTypoAscender
	put16(&b, descent) // sTypoDescender
	put16(&b, 0) // sTypoLineGap
	put16(&b, ascent) // usWinAscent
	put16(&b, -descent) // usWinDescent
	put32(&b, 1) // ulCodePageRange1: Latin 1
	put32(&b, 0)
	put16(&b, 500) // sxHeight
	put16(&b, 700) // sCapHeight
	put16(&b, 0) // usDefaultChar
	put16(&b, 32) // usBreakChar
	put16(&b, 0) // usMaxContext
	return b[:]
}

@(private = "file")
post_table :: proc() -> []byte {
	b := buf(32)
	put32(&b, 0x00030000)
	put32(&b, 0) // italicAngle
	put16(&b, -100) // underlinePosition
	put16(&b, 50) // underlineThickness
	for _ in 0 ..< 5 do put32(&b, 0) // isFixedPitch, memory hints
	return b[:]
}

// No records.
@(private = "file")
name_table :: proc() -> []byte {
	b := buf(6)
	put16(&b, 0)
	put16(&b, 0)
	put16(&b, 6)
	return b[:]
}

// The tables every builder shares.
@(private = "file")
base_tables :: proc(cp: rune, ascent, descent, advance, lsb: int, maxp_v1: bool) -> [dynamic]Table {
	tables := make([dynamic]Table, 0, 13, context.temp_allocator)
	append(
		&tables,
		Table{"cmap", cmap_table(cp)},
		Table{"head", head_table(ascent, descent)},
		Table{"hhea", hhea_table(ascent, descent, advance)},
		Table{"hmtx", hmtx_table(advance, lsb)},
		Table{"maxp", maxp_table(maxp_v1)},
		Table{"OS/2", os2_table(cp, ascent, descent)},
		Table{"post", post_table()},
		Table{"name", name_table()},
	)
	return tables
}

// TrueType outlines: glyph 1 is the square (clockwise, on-curve points).
@(private = "file")
glyf_font :: proc(cp: rune, ascent := 800, descent := -200) -> []byte {
	tables := glyf_tables(cp, ascent, descent)
	return sfnt(0x00010000, tables[:])
}

@(private = "file")
glyf_tables :: proc(cp: rune, ascent := 800, descent := -200) -> [dynamic]Table {
	g := buf(36)
	put16(&g, 1) // numberOfContours
	put16(&g, 50) // xMin
	put16(&g, 0) // yMin
	put16(&g, 550) // xMax
	put16(&g, 700) // yMax
	put16(&g, 3) // endPtsOfContours
	put16(&g, 0) // instructionLength
	append(&g, 1, 1, 1, 1) // flags: on curve, 16-bit coordinates
	for dx in ([4]int{50, 0, 500, 0}) do put16(&g, dx)
	for dy in ([4]int{0, 700, 0, -700}) do put16(&g, dy)
	for len(g) % 4 != 0 do append(&g, 0)
	loca := buf(6)
	put16(&loca, 0) // glyph 0: empty
	put16(&loca, 0)
	put16(&loca, len(g) / 2)
	tables := base_tables(cp, ascent, descent, 600, 50, true)
	append(&tables, Table{"glyf", g[:]}, Table{"loca", loca[:]})
	return tables
}

// A CFF2 table: header, Top DICT (CharStrings, FDArray), an empty Global
// Subr INDEX, CharStrings (glyph 0 empty, glyph 1 the square) and one Font
// DICT whose Private DICT is empty. DICT offsets are 5-byte integers so the
// layout is known before it is written.
@(private = "file")
cff2_font :: proc(cp: rune) -> []byte {
	num :: proc(b: ^[dynamic]byte, v: int) {
		append(b, 28)
		put16(b, v)
	}
	dict_int :: proc(b: ^[dynamic]byte, v: int) {
		append(b, 29)
		put32(b, v)
	}
	cs := buf(32)
	num(&cs, 50)
	num(&cs, 0)
	append(&cs, 21) // rmoveto
	for v in ([6]int{500, 0, 0, 700, -500, 0}) do num(&cs, v)
	append(&cs, 5) // rlineto

	TOP_LEN :: 13
	gsubrs := 5 + TOP_LEN
	charstrings := gsubrs + 4
	fd_array := charstrings + 4 + 1 + 3 + len(cs)
	FD_LEN :: 11
	private_at := fd_array + 4 + 1 + 2 + FD_LEN

	b := buf(128)
	append(&b, 2, 0, 5) // major, minor, headerSize
	put16(&b, TOP_LEN)
	dict_int(&b, charstrings)
	append(&b, 17) // CharStrings
	dict_int(&b, fd_array)
	append(&b, 12, 36) // FDArray
	put32(&b, 0) // Global Subr INDEX: empty
	put32(&b, 2) // CharStrings INDEX
	append(&b, 1, 1, 1, byte(1 + len(cs)))
	append(&b, ..cs[:])
	put32(&b, 1) // FDArray INDEX
	append(&b, 1, 1, 1 + FD_LEN)
	dict_int(&b, 0) // Private: size 0
	dict_int(&b, private_at)
	append(&b, 18)
	assert(len(b) == private_at)

	tables := base_tables(cp, 800, -200, 600, 50, false)
	append(&tables, Table{"CFF2", b[:]})
	return sfnt(0x4F54544F, tables[:]) // 'OTTO'
}

// CBLC/CBDT color bitmaps: one strike (ppem 20, 32-bit) holding glyph 1, a
// 20×20 PNG of `color` (index format 1, image format 17). The em advance is
// the strike's 20 px.
@(private = "file")
cbdt_font :: proc(cp: rune, color: [4]u8, glyph := 1, glyphs := 2, cmap: []byte = nil, gsub: []byte = nil) -> []byte {
	png := solid_png(20, 20, color)

	cbdt := buf(16 + len(png))
	put16(&cbdt, 3)
	put16(&cbdt, 0)
	append(&cbdt, 20, 20, 0, 16, 20) // SmallGlyphMetrics: height, width, bearingX, bearingY, advance
	put32(&cbdt, len(png))
	append(&cbdt, ..png)
	record := len(cbdt) - 4

	cblc := buf(80)
	put16(&cblc, 3)
	put16(&cblc, 0)
	put32(&cblc, 1) // numSizes
	// BitmapSize
	put32(&cblc, 56) // indexSubTableArrayOffset
	put32(&cblc, 24) // indexTablesSize
	put32(&cblc, 1) // numberOfIndexSubTables
	put32(&cblc, 0) // colorRef
	for _ in 0 ..< 2 {
		// hori, vert SbitLineMetrics: ascender, descender, widthMax, caret
		// slope numerator/denominator, caret offset, min origin SB, min
		// advance SB, max before BL, min after BL, padding.
		append(&cblc, 16, byte(0x100 - 4), 20, 1, 0, 0, 0, 0, 16, byte(0x100 - 4), 0, 0)
	}
	put16(&cblc, glyph) // startGlyphIndex
	put16(&cblc, glyph) // endGlyphIndex
	append(&cblc, 20, 20, 32, 1) // ppemX, ppemY, bitDepth, flags: horizontal
	// IndexSubTableArray
	put16(&cblc, glyph) // firstGlyphIndex
	put16(&cblc, glyph) // lastGlyphIndex
	put32(&cblc, 8) // additionalOffsetToIndexSubtable
	// IndexSubTable format 1
	put16(&cblc, 1) // indexFormat
	put16(&cblc, 17) // imageFormat: small metrics + PNG
	put32(&cblc, 4) // imageDataOffset: after the CBDT header
	put32(&cblc, 0) // sbitOffsets
	put32(&cblc, record)
	assert(len(cblc) == 80)

	tables := base_tables(cp, 800, -200, 1000, 0, false)
	append(&tables, Table{"CBDT", cbdt[:]}, Table{"CBLC", cblc[:]})
	if cmap != nil do tables[0].data = cmap
	if gsub != nil do append(&tables, Table{"GSUB", gsub})
	maxp := tables[4].data // 0.5: numGlyphs at 4
	maxp[4], maxp[5] = byte(glyphs >> 8), byte(glyphs)
	return sfnt(0x00010000, tables[:])
}

// A w×h RGBA PNG of one color, its zlib stream one stored deflate block.
@(private = "file")
solid_png :: proc(w, h: int, color: [4]u8) -> []byte {
	chunk :: proc(out: ^[dynamic]byte, type: string, data: []byte) {
		put32(out, len(data))
		start := len(out)
		append(out, ..transmute([]byte)type)
		append(out, ..data)
		put32(out, int(hash.crc32(out[start:])))
	}
	raw := buf(h * (1 + 4 * w))
	for _ in 0 ..< h {
		append(&raw, 0) // filter: none
		for _ in 0 ..< w do append(&raw, color[0], color[1], color[2], color[3])
	}
	assert(len(raw) <= 0xFFFF)
	z := buf(len(raw) + 11)
	append(&z, 0x78, 0x01) // deflate, 32K window, no dictionary
	stored := u16(len(raw))
	append(&z, 1, byte(stored), byte(stored >> 8), byte(~stored), byte(~stored >> 8)) // BFINAL, stored; LEN, NLEN
	append(&z, ..raw[:])
	put32(&z, int(hash.adler32(raw[:])))

	ihdr := buf(13)
	put32(&ihdr, w)
	put32(&ihdr, h)
	append(&ihdr, 8, 6, 0, 0, 0) // 8 bits, RGBA, deflate, no filter, no interlace

	out := buf(len(z) + 64)
	append(&out, 0x89, 'P', 'N', 'G', '\r', '\n', 0x1A, '\n')
	chunk(&out, "IHDR", ihdr[:])
	chunk(&out, "IDAT", z[:])
	chunk(&out, "IEND", nil)
	return out[:]
}

// The builders above and the square check, for font_load_test.odin.

synthetic_solid_png :: proc(w, h: int, color: [4]u8) -> []byte {
	return solid_png(w, h, color)
}

synthetic_glyf_font :: proc(cp: rune) -> []byte {
	return glyf_font(cp)
}

synthetic_cff2_font :: proc(cp: rune) -> []byte {
	return cff2_font(cp)
}

synthetic_cbdt_font :: proc(cp: rune, color: [4]u8) -> []byte {
	return cbdt_font(cp, color)
}

// A color font whose bitmap is glyph `glyph` of `glyphs`, with its own 'cmap'
// and, when given, 'GSUB' tables.
synthetic_cbdt_font_with :: proc(color: [4]u8, glyph, glyphs: int, cmap, gsub: []byte) -> []byte {
	return cbdt_font(0, color, glyph, glyphs, cmap, gsub)
}

// The square font of `glyf_font` with the tables named by `tags` replaced
// (or added): `tables[i]` is the table `tags[i]`.
synthetic_glyf_font_with :: proc(cp: rune, tags: []string, tables: [][]byte) -> []byte {
	all := glyf_tables(cp)
	for tag, i in tags {
		replaced := false
		for &tb in all do if tb.tag == tag {
			tb.data, replaced = tables[i], true
		}
		if !replaced do append(&all, Table{tag, tables[i]})
	}
	return sfnt(0x00010000, all[:])
}

// The shared tables (maxp 0.5, glyph 1 maps from `cp`) plus one table, as an
// sfnt file of `version`.
synthetic_font_with :: proc(version: int, cp: rune, tag: string, table: []byte) -> []byte {
	tables := base_tables(cp, 800, -200, 600, 50, false)
	append(&tables, Table{tag, table})
	return sfnt(version, tables[:])
}

// The shared tables (maxp 1.0, glyph 1 maps from `cp`, advance 600, ascent 800,
// descent -200, short 'loca') plus the tables `tags[i]` = `tables[i]`, as a
// TrueType font.
synthetic_truetype_with :: proc(cp: rune, tags: []string, tables: [][]byte) -> []byte {
	all := base_tables(cp, 800, -200, 600, 50, true)
	for tag, i in tags do append(&all, Table{tag, tables[i]})
	return sfnt(0x00010000, all[:])
}

synthetic_buf :: proc(size: int) -> [dynamic]byte {
	return buf(size)
}

synthetic_put16 :: proc(b: ^[dynamic]byte, v: int) {
	put16(b, v)
}

synthetic_put32 :: proc(b: ^[dynamic]byte, v: int) {
	put32(b, v)
}

// "A" then `text`, set in Inter then `family`, shows a black square only
// `font` has (see expect_fallback_square).
check_fallback_square :: proc(t: ^testing.T, family: string, font: []byte, text: string) {
	expect_fallback_square(t, family, font, text)
}

// Adding a stylesheet again (a reload, `css NAME PATH`, a replacing
// add_stylesheet) must not register its @font-face fonts again: faces would
// pile up with every reload.
@(test)
font_face_reload_reuses_the_face :: proc(t: ^testing.T) {
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true})
	defer gler.destroy(ui)
	sheet := `@font-face { font-family: F; src: url(assets/fonts/Inter-Regular.ttf) } #t { font-family: F }`
	gler.mount(ui, gler.col(children = {gler.text("Reload", id = "t")}))
	faces := len(ui.fonts.faces)
	for i in 0 ..< 300 {
		errs := gler.add_stylesheet(ui, "ff.css", sheet)
		if len(errs) != 0 {
			testing.expectf(t, false, "reload %d: %s", i, errs[0].message)
			break
		}
	}
	testing.expect_value(t, len(ui.fonts.faces), faces + 1)
	// Another font, another weight of the same family, and the family's own
	// glyphs still load after the reloads.
	errs := gler.add_stylesheet(ui, "ff2.css", `@font-face { font-family: F; src: url(assets/fonts/Inter-Bold.ttf); font-weight: 700 } @font-face { font-family: F; src: url(assets/fonts/Inter-Regular.ttf) }`)
	testing.expect_value(t, len(errs), 0)
	testing.expect_value(t, len(ui.fonts.faces), faces + 2)
	gler.update(ui)
	testing.expect(t, gler.rect(ui, gler.find(ui, "t")).w > 0)
}

// A UI holds more than 256 faces and families: the 300th font added loads,
// and a style naming its family gets that family (its line height, from
// its own ascent), not the one whose index has the same low 8 bits.
@(test)
fonts_past_256_load_and_keep_their_family :: proc(t: ^testing.T) {
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	for k in 0 ..< 300 {
		if !testing.expectf(t, gler.add_font(ui, fmt.tprintf("F%d", k), glyf_font(0xE001, ascent = 800 + k)) == "", "font %d", k) do return
		free_all(context.temp_allocator)
	}
	gler.add_stylesheet(ui, "t.css", `#t { font-family: F299; font-size: 100px }`)
	gler.mount(ui, gler.col(children = {gler.text("\uE001", id = "t")}))
	gler.update(ui)
	h := gler.rect(ui, gler.find(ui, "t")).h
	testing.expectf(t, abs(h - f32(800 + 299 + 200) / 10) < 0.01, "line height %v", h)
}

// A sheet's @supports (font-family: F) sees the fonts its own @font-face
// rules load: the first add and an identical replacement style alike.
@(test)
supports_sees_the_sheets_own_font_faces :: proc(t: ^testing.T) {
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true})
	defer gler.destroy(ui)
	sheet := `@font-face { font-family: F; src: url(assets/fonts/Inter-Regular.ttf) } #t { font-family: F } @supports (font-family: F) { #t { color: #ff0000 } }`
	gler.mount(ui, gler.col(children = {gler.text("x", id = "t")}))
	for pass in 0 ..< 2 {
		errs := gler.add_stylesheet(ui, "ff.css", sheet)
		testing.expectf(t, len(errs) == 0, "pass %d: %v", pass, errs)
		gler.update(ui)
		testing.expectf(t, gler.computed_style(ui, gler.find(ui, "t")).color == {255, 0, 0, 255}, "pass %d: the @supports rule did not apply", pass)
	}
}

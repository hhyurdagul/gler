package gler_tests

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import "core:time"
import "../gler"
import raster "../gler/raster"
import woff2 "../gler/formats/woff2"

// Damaged and hostile fonts a review of the text code found trouble with, on
// the builders of fallback_test.odin (a square for one character).

@(private = "file")
put :: proc(b: ^[dynamic]byte, values: ..int) {
	for v in values do synthetic_put16(b, v)
}

@(private = "file")
Record :: struct {
	platform, encoding: int,
	sub:                []byte,
}

@(private = "file")
cmap_table_of :: proc(records: []Record) -> []byte {
	b := synthetic_buf(128)
	put(&b, 0, len(records))
	at := 4 + 8 * len(records)
	for r in records {
		put(&b, r.platform, r.encoding)
		synthetic_put32(&b, at)
		at += len(r.sub)
	}
	for r in records do append(&b, ..r.sub)
	return b[:]
}

// Format 12 mapping `cp` to glyph 1, claiming `groups` groups.
@(private = "file")
cmap12_claiming :: proc(cp, groups: int) -> []byte {
	b := synthetic_buf(64)
	put(&b, 12, 0)
	synthetic_put32(&b, 28)
	synthetic_put32(&b, 0)
	synthetic_put32(&b, groups)
	for v in ([3]int{cp, cp, 1}) do synthetic_put32(&b, v)
	return b[:]
}

// Format 4 mapping `cp` to glyph 1.
@(private = "file")
cmap4_one :: proc(cp: int) -> []byte {
	b := synthetic_buf(64)
	put(&b, 4, 32, 0, 4, 4, 1, 0)
	put(&b, cp, 0xFFFF, 0)
	put(&b, cp, 0xFFFF)
	put(&b, (1 - cp) & 0xFFFF, 1)
	put(&b, 0, 0)
	return b[:]
}

// The dark pixels of `text` drawn in `font` at 40px (0 when it is refused).
@(private = "file")
dark_pixels :: proc(font: []byte, text: string) -> (dark: int, loaded: bool) {
	ui := new_ui(`#root { background: #ffffff } #t { font-family: Fnt; font-size: 40px; color: #000000 }`)
	defer gler.destroy(ui)
	loaded = gler.add_font(ui, "Fnt", font) == ""
	if !loaded do return
	gler.add_stylesheet(ui, "again.css", `#t { font-family: Fnt }`)
	gler.mount(ui, gler.col(id = "root", children = {gler.text(text, id = "t")}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	for p in c.pixels do if p.rgb == {0, 0, 0} do dark += 1
	return
}

@(private = "file")
SQUARE :: 20 * 28 // its pixels at 40px

// A format 12 'cmap' whose group count overflows 32 bits when multiplied by a
// group's three values: kb_text_shape's check wraps and its search read
// gigabytes past the font. Such a font is refused, as is any whose
// subtable does not fit its table.
@(test)
review_text_cmap_group_count_past_the_table :: proc(t: ^testing.T) {
	for groups in ([?]int{0x55555556, 2, 0x7FFFFFFF, 0xFFFFFFFF}) {
		cmap := cmap_table_of({{3, 10, cmap12_claiming(0x41, groups)}})
		_, loaded := dark_pixels(synthetic_glyf_font_with(0x41, {"cmap"}, {cmap}), "A")
		testing.expectf(t, !loaded, "%d groups: the font loads", groups)
	}
	dark, _ := dark_pixels(synthetic_glyf_font_with(0x41, {"cmap"}, {cmap_table_of({{3, 10, cmap12_claiming(0x41, 1)}})}), "A")
	testing.expect_value(t, dark, SQUARE)
}

// The subtable for all of Unicode is read before the one for the BMP,
// whichever comes last: a font with (0, 4) and (3, 1) draws its characters
// past U+FFFF, by the shaper too.
@(test)
review_text_cmap_prefers_the_full_unicode_subtable :: proc(t: ^testing.T) {
	cmap := cmap_table_of({{0, 4, cmap12_claiming(0x1F600, 1)}, {3, 1, cmap4_one(0x41)}})
	dark, loaded := dark_pixels(synthetic_glyf_font_with(0x41, {"cmap"}, {cmap}), "\U0001F600")
	testing.expect(t, loaded)
	testing.expect_value(t, dark, SQUARE)
}

// 'fvar' of `axes` axes, 'wght' and nameless ones.
@(private = "file")
fvar_of :: proc(axes: int) -> []byte {
	b := synthetic_buf(16 + 20 * axes)
	put(&b, 1, 0, 16, 2, axes, 20, 0, 0)
	for k in 0 ..< axes {
		if k == 0 do append(&b, 'w', 'g', 'h', 't')
		else do put(&b, 0x6161, 0x6100 + k)
		for v in ([3]int{400, 400, 900}) do synthetic_put32(&b, v << 16)
		put(&b, 0, 256)
	}
	return b[:]
}

// `font` with the directory record of tag `from` renamed `to`.
@(private = "file")
renamed :: proc(font: []byte, from, to: string) -> []byte {
	for k in 0 ..< int(font[4]) << 8 | int(font[5]) {
		rec := font[12 + 16 * k:][:16]
		if string(rec[:4]) == from do copy(rec[:4], to)
	}
	return font
}

// The first record of a table counts, for the shaper too, which takes the
// last: a second 'fvar' of 3000 axes made it write past its stack.
@(test)
review_text_second_fvar_is_not_the_shapers :: proc(t: ^testing.T) {
	font := renamed(synthetic_glyf_font_with(0x41, {"fvar", "fvaz"}, {fvar_of(1), fvar_of(3000)}), "fvaz", "fvar")
	dark, loaded := dark_pixels(font, "A")
	testing.expect(t, loaded)
	testing.expect_value(t, dark, SQUARE)
}

// An 'HVAR' whose data names a region it does not have (kb_text_shape reads
// it for every glyph, checking no index): gigabytes past the font.
@(test)
review_text_hvar_index_outside_its_regions :: proc(t: ^testing.T) {
	hvar := synthetic_buf(64)
	put(&hvar, 1, 0)
	synthetic_put32(&hvar, 20) // ItemVariationStore
	for _ in 0 ..< 3 do synthetic_put32(&hvar, 0) // no mappings: glyph = inner index
	put(&hvar, 1) // store format
	synthetic_put32(&hvar, 12) // region list
	put(&hvar, 1) // one data set
	synthetic_put32(&hvar, 22)
	put(&hvar, 0xFFFF, 0, 0, 0, 0) // 65535 axes, no region
	put(&hvar, 2, 1, 1, 0xFFFF, 0, 0) // two items of one word: region 65535's
	dark, loaded := dark_pixels(synthetic_glyf_font_with(0x41, {"fvar", "HVAR"}, {fvar_of(1), hvar[:]}), "A")
	testing.expect(t, loaded)
	testing.expect_value(t, dark, SQUARE)
}

// Apple's signature for TrueType outlines, 'true', is one the shaper does not
// know: such a font (macOS's older ones) loads and draws.
@(test)
review_text_font_with_apples_signature :: proc(t: ^testing.T) {
	font := synthetic_glyf_font(0x41)
	copy(font[:4], "true")
	dark, loaded := dark_pixels(font, "A")
	testing.expect(t, loaded)
	testing.expect_value(t, dark, SQUARE)
}

// The shaper keeps a bit per glyph for each lookup and subtable: a font of
// 140 KB that names 65535 glyphs and one subtable 30,000 times over took
// 245 MB. It shapes without that table.
@(test)
review_text_layout_table_of_repeated_subtables :: proc(t: ^testing.T) {
	maxp := synthetic_buf(32)
	put(&maxp, 1, 0, 0xFFFF)
	for len(maxp) < 32 do append(&maxp, 0)
	gsub := synthetic_buf(4096)
	put(&gsub, 1, 0, 10, 30, 44)
	put(&gsub, 1)
	append(&gsub, 'D', 'F', 'L', 'T')
	put(&gsub, 8, 4, 0, 0, 0xFFFF, 1, 0) // Script, its default LangSys: feature 0
	put(&gsub, 1)
	append(&gsub, 'l', 'i', 'g', 'a')
	put(&gsub, 8, 0, 1, 0) // Feature: lookup 0
	LOOKUPS, SUBTABLES :: 300, 100
	put(&gsub, LOOKUPS)
	for _ in 0 ..< LOOKUPS do put(&gsub, 2 + 2 * LOOKUPS)
	put(&gsub, 1, 0, SUBTABLES) // single substitution
	for _ in 0 ..< SUBTABLES do put(&gsub, 6 + 2 * SUBTABLES)
	put(&gsub, 1, 6, 0, 1, 1, 1) // format 1: coverage at 6 (glyph 1), delta 0
	loca := make([]byte, 2 * 65536, context.temp_allocator)
	font := synthetic_glyf_font_with(0x41, {"maxp", "loca", "GSUB"}, {maxp[:], loca, gsub[:]})
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	{
		context.allocator = mem.tracking_allocator(&track)
		_, loaded := dark_pixels(font, "A")
		testing.expect(t, loaded)
	}
	testing.expectf(t, track.peak_memory_allocated < 40 << 20, "%d bytes", track.peak_memory_allocated)
}

// A COLR font of the square glyph: `layers` layers, each the square in red
// composited over itself, or (`fills`) the whole canvas in red.
@(private = "file")
layered_font :: proc(layers: int, fills := false) -> []byte {
	b := synthetic_buf(256)
	put(&b, 1, 0)
	synthetic_put32(&b, 34)
	synthetic_put32(&b, 34)
	put(&b, 0)
	synthetic_put32(&b, 34) // BaseGlyphList
	synthetic_put32(&b, 44) // LayerList
	for _ in 0 ..< 3 do synthetic_put32(&b, 0) // no clips, no variations
	rows := (layers + 199) / 200
	paints := 48 + 4 * (rows + 200)
	synthetic_put32(&b, 1) // BaseGlyphList: glyph 1's paint, a PaintColrLayers of `rows`
	put(&b, 1)
	synthetic_put32(&b, paints - 34)
	synthetic_put32(&b, rows + 200) // LayerList: `rows` PaintColrLayers of 200 each, then the 200
	for _ in 0 ..< rows do synthetic_put32(&b, paints + 6 - 44)
	for _ in 0 ..< 200 do synthetic_put32(&b, paints + 12 - 44)
	append(&b, 1, u8(rows))
	synthetic_put32(&b, 0)
	append(&b, 1, 200)
	synthetic_put32(&b, rows)
	if fills {
		append(&b, 2) // PaintSolid: entry 0
		put(&b, 0, 0x4000)
	} else {
		append(&b, 32, 0, 0, 8, 3, 0, 0, 8) // PaintComposite, source over: both the paint 8 on
		append(&b, 10, 0, 0, 6) // PaintGlyph 1, its paint 6 on
		put(&b, 1)
		append(&b, 2) // PaintSolid
		put(&b, 0, 0x4000)
	}
	cpal := synthetic_buf(32)
	put(&cpal, 0, 1, 1, 1)
	synthetic_put32(&cpal, 14)
	put(&cpal, 0)
	append(&cpal, 0, 0, 255, 255) // BGRA: red
	tables := [][]byte{b[:], cpal[:]}
	if !fills do return synthetic_glyf_font_with(0x41, {"COLR", "CPAL"}, tables)
	// A clip box, as a fill alone reaches nothing: the square's.
	at := len(b)
	b[22], b[23], b[24], b[25] = u8(at >> 24), u8(at >> 16), u8(at >> 8), u8(at)
	append(&b, 1)
	synthetic_put32(&b, 1)
	put(&b, 1, 1)
	append(&b, 0, 0, 12)
	append(&b, 1)
	put(&b, 50, 0, 550, 700)
	tables[0] = b[:]
	return synthetic_glyf_font_with(0x41, {"COLR", "CPAL"}, tables)
}

@(private = "file")
red_pixels :: proc(font: []byte) -> (red, temp: int) {
	ui := new_ui(`#root { background: #ffffff } #t { font-family: Fnt; font-size: 100px; color: #000000 }`)
	defer gler.destroy(ui)
	_ = gler.add_font(ui, "Fnt", font)
	gler.add_stylesheet(ui, "again.css", `#t { font-family: Fnt }`)
	gler.mount(ui, gler.col(id = "root", children = {gler.text("A", id = "t")}))
	gler.update(ui)
	before := runtime.global_default_temp_allocator_data.arena.total_used
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	temp = int(runtime.global_default_temp_allocator_data.arena.total_used - before)
	for p in c.pixels do if p == {255, 0, 0, 255} do red += 1
	return
}

// Each paint of a color glyph gives back the canvases, masks and outlines it
// used: a glyph of many composites (200 here, 50 × 70 px) kept two canvases
// of each until the frame's end (hundreds of MB for an emoji drawn large).
@(test)
review_text_color_glyph_gives_its_canvases_back :: proc(t: ^testing.T) {
	red, temp := red_pixels(layered_font(200))
	testing.expect_value(t, red, 50 * 70)
	testing.expectf(t, temp < 4 << 20, "%d bytes of temp memory", temp)
}

// What one color glyph may paint is bounded: 200 fills of its canvas draw,
// 10,000 (a small font can ask for them) draw nothing.
@(test)
review_text_color_glyph_work_is_bounded :: proc(t: ^testing.T) {
	red, _ := red_pixels(layered_font(200, fills = true))
	testing.expect_value(t, red, 50 * 70)
	red, _ = red_pixels(layered_font(10_000, fills = true))
	testing.expect_value(t, red, 0)
}

// Each meta-block of a Brotli stream gives back the codes and maps it read:
// a WOFF2 file of 256 codes for every byte it holds took 600 times its size.
@(test)
review_text_brotli_gives_its_codes_back :: proc(t: ^testing.T) {
	Bits :: struct {
		out: [dynamic]u8,
		n:   uint,
	}
	w := Bits{out = make([dynamic]u8, 0, 64 << 10, context.temp_allocator)}
	bits :: proc(w: ^Bits, value, count: uint) {
		for k in 0 ..< count {
			if w.n % 8 == 0 do append(&w.out, 0)
			w.out[w.n / 8] |= u8(value >> k & 1) << (w.n % 8)
			w.n += 1
		}
	}
	// A prefix code of one symbol, in an alphabet of `size` bits.
	single :: proc(w: ^Bits, symbol, size: uint) {
		bits(w, 1, 2)
		bits(w, 0, 2)
		bits(w, symbol, size)
	}
	BLOCKS :: 100
	bits(&w, 0, 1) // the window
	for k in 0 ..< uint(BLOCKS) {
		bits(&w, 0, 1 + 2 + 16 + 1) // not the last, one byte long, compressed
		bits(&w, 0, 3) // one block type of each kind
		bits(&w, 0, 2 + 4 + 2) // distance parameters, the context mode
		bits(&w, 1 | 7 << 1 | 127 << 4, 11) // 256 literal codes
		bits(&w, 0, 1)
		single(&w, 0, 8) // the context map: all of them the first code
		bits(&w, 0, 1)
		bits(&w, 0, 1) // one distance code
		for j in 0 ..< 256 do single(&w, k if j == 0 else 0, 8)
		single(&w, 8, 10) // insert 1
		single(&w, 0, 6)
	}
	bits(&w, 3, 2) // the last one, empty
	before := runtime.global_default_temp_allocator_data.arena.total_used
	out, ok := woff2.brotli_decompress(w.out[:], BLOCKS, context.allocator)
	defer delete(out)
	used := runtime.global_default_temp_allocator_data.arena.total_used - before
	testing.expect(t, ok)
	for v, k in out do testing.expect_value(t, int(v), k)
	testing.expectf(t, used < 1 << 20, "%d bytes of temp memory for a stream of %d", used, len(w.out))
}

// Names longer than any family's are not read: a 'name' table of a few
// hundred KB whose records all give its 60 KB of text copied it for each.
@(test)
review_text_name_table_of_repeated_long_names :: proc(t: ^testing.T) {
	RECORDS, TEXT :: 200, 60_000
	name := synthetic_buf(6 + 12 * (RECORDS + 1) + TEXT)
	put(&name, 0, RECORDS + 1, 6 + 12 * (RECORDS + 1))
	for _ in 0 ..< RECORDS do put(&name, 3, 1, 0x409, 1, TEXT, 0)
	put(&name, 3, 1, 0x409, 1, 6, 0) // then its family
	letters := [3]int{'F', 'n', 't'}
	for k in 0 ..< TEXT / 2 do put(&name, letters[k % 3])
	font := synthetic_glyf_font_with(0x41, {"name"}, {name[:]})
	ui := new_ui()
	defer gler.destroy(ui)
	before := runtime.global_default_temp_allocator_data.arena.total_used
	testing.expect(t, gler.add_font(ui, "Fnt", font) == "")
	used := runtime.global_default_temp_allocator_data.arena.total_used - before
	testing.expectf(t, used < 1 << 20, "%d bytes of temp memory", used)
}

// A variable font of one glyph of 1980 points, varied by `tuples` tuples for
// every point, the last one moving its advance by 100 units at weight 900.
@(private = "file")
many_tuples_font :: proc(tuples: int) -> []byte {
	POINTS :: 1980 // and 4 phantom points: 31 runs of 64 deltas
	g := synthetic_buf(64)
	put(&g, 1, 0, 0, 0, 0, POINTS - 1, 0)
	for left := POINTS; left > 0; left -= 256 do append(&g, 0x39, u8(min(left, 256) - 1)) // on curve, all at the origin
	for len(g) % 4 != 0 do append(&g, 0)
	loca := synthetic_buf(8)
	put(&loca, 0, 0, len(g) / 2)
	data := synthetic_buf(80 * tuples)
	put(&data, tuples, 4 + 6 * tuples)
	SIZE :: 1 + 31 + 31
	for k in 0 ..< tuples do put(&data, SIZE + (7 if k == tuples - 1 else 0), 0xA000, 0x4000)
	for k in 0 ..< tuples {
		append(&data, 0) // every point
		for _ in 0 ..< 30 do append(&data, 0xBF)
		if k < tuples - 1 {
			append(&data, 0xBF)
		} else {
			append(&data, 0xBC, 0x42) // 61 zeros, then 3 words: the advance's phantom point
			put(&data, 100, 0, 0)
		}
		for _ in 0 ..< 31 do append(&data, 0xBF)
	}
	if len(data) % 2 != 0 do append(&data, 0)
	gvar := synthetic_buf(64)
	put(&gvar, 1, 0, 1, 0)
	synthetic_put32(&gvar, 32)
	put(&gvar, 2, 1) // two glyphs, long offsets
	synthetic_put32(&gvar, 32)
	for at in ([3]int{0, 0, len(data)}) do synthetic_put32(&gvar, at)
	append(&gvar, ..data[:])
	return synthetic_glyf_font_with(0x41, {"glyf", "loca", "fvar", "gvar"}, {g[:], loca[:], fvar_of(1), gvar[:]})
}

// What a glyph's variations may cost is bounded: 2200 tuples over 1984 points
// each (a font of 150 KB; it could ask for 100 times that, for every glyph
// of a text) leave its advance as it is.
@(test)
review_text_gvar_work_is_bounded :: proc(t: ^testing.T) {
	for c in ([?]struct {
		tuples: int,
		width:  f32,
	}{{100, 70}, {2200, 60}}) {
		ui := new_ui(`#root { align-items: start } #t { font-family: Fnt; font-size: 100px; font-weight: 900 }`)
		defer gler.destroy(ui)
		testing.expect(t, gler.add_font(ui, "Fnt", many_tuples_font(c.tuples), 900) == "")
		gler.add_stylesheet(ui, "again.css", `#t { font-family: Fnt }`)
		gler.mount(ui, gler.col(id = "root", children = {gler.text("A", id = "t")}))
		gler.update(ui)
		got := gler.rect(ui, gler.find(ui, "t")).w
		testing.expectf(t, abs(got - c.width) < 0.1, "%d tuples: %v px wide", c.tuples, got)
	}
}

// A 'GSUB' or 'GPOS' of version 1.1 up to its lookups: one feature, `tag`,
// with lookup 0 when `on`, the table's feature variations at byte 72.
@(private = "file")
layout_table :: proc(tag: string, on: bool) -> [dynamic]byte {
	b := synthetic_buf(256)
	put(&b, 1, 1, 14, 34, 48) // version 1.1; scripts, features and lookups at 14, 34, 48
	synthetic_put32(&b, 72)
	put(&b, 1)
	append(&b, 'D', 'F', 'L', 'T')
	put(&b, 8, 4, 0) // Script: default LangSys 4 on
	put(&b, 0, 0xFFFF, 1, 0) // LangSys: feature 0
	put(&b, 1)
	append(&b, ..transmute([]byte)tag)
	put(&b, 8, 0, 1 if on else 0, 0)
	return b
}

// A font's features may vary with its axes. The variation of the default
// instance applies as in browsers: the first one whose conditions all hold
// (the shaper alone takes any of them for enough, and the last).
@(test)
review_text_feature_variations_of_the_default_instance :: proc(t: ^testing.T) {
	Range :: [2]int // of an axis, 2.14
	OFF :: Range{0x2000, 0x4000}
	ON :: Range{0xC000, 0x2000}
	for c in ([?]struct {
		conditions: []Range,
		applies:    bool,
	}{{{ON}, true}, {{OFF}, false}, {{ON, OFF}, false}, {{ON, ON}, true}, {{}, true}}) {
		b := layout_table("ccmp", false)
		put(&b, 1, 4) // LookupList: lookup at 4
		put(&b, 1, 0, 1, 8) // Lookup: single substitution, subtable 8 on
		put(&b, 1, 6, 0xFFFF) // SingleSubst format 1: the glyph before (0, which draws nothing)
		put(&b, 1, 1, 1) // coverage: glyph 1
		testing.expect_value(t, len(b), 72)
		conditions := len(c.conditions)
		put(&b, 1, 0)
		synthetic_put32(&b, 1)
		synthetic_put32(&b, 16) // its conditions...
		synthetic_put32(&b, 16 + 2 + 12 * conditions) // ...and features
		put(&b, conditions)
		for k in 0 ..< conditions do synthetic_put32(&b, 2 + 4 * conditions + 8 * k)
		for r in c.conditions do put(&b, 1, 0, r[0], r[1])
		put(&b, 1, 0, 1, 0) // feature 0...
		synthetic_put32(&b, 12)
		put(&b, 0, 1, 0) // ...has lookup 0
		dark, loaded := dark_pixels(synthetic_glyf_font_with(0x41, {"fvar", "GSUB"}, {fvar_of(1), b[:]}), "A")
		testing.expect(t, loaded)
		testing.expectf(t, dark == (0 if c.applies else SQUARE), "%v: %d dark pixels", c.conditions, dark)
	}
}

// Kerning and marks that vary have their own values at the default instance:
// none of the deltas of their other instances.
@(test)
review_text_varied_kerning_at_the_default_instance :: proc(t: ^testing.T) {
	b := layout_table("kern", true)
	b[10], b[11], b[12], b[13] = 0, 0, 0, 0
	put(&b, 1, 4) // LookupList: lookup at 4
	put(&b, 1, 0, 1, 8) // Lookup: single adjustment, subtable 8 on
	put(&b, 1, 10, 0x44, 100, 16) // SinglePos format 1: advance + 100, varied by the index at 16
	put(&b, 1, 1, 1) // coverage: glyph 1
	put(&b, 0, 0, 0x8000)
	AXES :: 32
	REGIONS :: 2 * AXES // each axis on either side of its default
	gdef := synthetic_buf(16 << 10)
	put(&gdef, 1, 3, 0, 0, 0, 0, 0)
	synthetic_put32(&gdef, 18) // ItemVariationStore
	put(&gdef, 1)
	synthetic_put32(&gdef, 12)
	put(&gdef, 1)
	synthetic_put32(&gdef, 12 + 4 + REGIONS * AXES * 6)
	put(&gdef, AXES, REGIONS)
	for r in 0 ..< REGIONS do for a in 0 ..< AXES {
		if a != r / 2 do put(&gdef, 0, 0, 0)
		else if r % 2 == 0 do put(&gdef, 0, 1, 0x7FFF)
		else do put(&gdef, 0x8000, 0xFFFF, 0)
	}
	put(&gdef, 1, REGIONS, REGIONS) // one item: + 200 in each
	for r in 0 ..< REGIONS do put(&gdef, r)
	for _ in 0 ..< REGIONS do put(&gdef, 200)
	ui := new_ui(`#root { align-items: start } #t { font-family: Fnt; font-size: 100px }`)
	defer gler.destroy(ui)
	testing.expect(t, gler.add_font(ui, "Fnt", synthetic_glyf_font_with(0x41, {"fvar", "GDEF", "GPOS"}, {fvar_of(1), gdef[:], b[:]})) == "")
	gler.add_stylesheet(ui, "again.css", `#t { font-family: Fnt }`)
	gler.mount(ui, gler.col(id = "root", children = {gler.text("", id = "t")}))
	for n in 1 ..= 9 {
		gler.set_text(ui, gler.find(ui, "t"), strings.repeat("A", n, context.temp_allocator))
		gler.update(ui)
		testing.expect_value(t, gler.rect(ui, gler.find(ui, "t")).w, f32(70 * n))
	}
}

// The shaper sorts a feature's lookups in the square of their number: 60,000
// of them (a font of 120 KB) took seconds to load.
@(test)
review_text_feature_of_many_lookups_loads_fast :: proc(t: ^testing.T) {
	b := synthetic_buf(120100)
	put(&b, 1, 0, 10, 30, 44) // version 1.0; scripts, features and lookups at 10, 30, 44
	put(&b, 1)
	append(&b, 'D', 'F', 'L', 'T')
	put(&b, 8, 4, 0) // Script: default LangSys 4 on
	put(&b, 0, 0xFFFF, 1, 0) // LangSys: feature 0
	put(&b, 1)
	append(&b, 'c', 'c', 'm', 'p')
	put(&b, 34, 0, 0, 0) // Feature at 64
	put(&b, 1, 4) // LookupList: lookup at 4
	put(&b, 1, 0, 1, 8) // Lookup: single substitution, subtable 8 on
	put(&b, 1, 6, 0, 0) // SingleSubst format 1
	put(&b, 0, 60000)
	for _ in 0 ..< 60000 do put(&b, 0)
	start := time.tick_now()
	dark, loaded := dark_pixels(synthetic_glyf_font_with(0x41, {"GSUB"}, {b[:]}), "A")
	testing.expect(t, loaded)
	testing.expect_value(t, dark, SQUARE)
	testing.expect(t, time.tick_since(start) < 400 * time.Millisecond)
}

// The height of a line comes from 'OS/2' in a font whose 'hhea' leaves its
// ascent and descent 0 (its text had no height), and a descent of the wrong
// sign counts as one.
@(test)
review_text_line_height_of_odd_metrics :: proc(t: ^testing.T) {
	for c in ([?]struct {
		hhea, typo: [3]int, // ascent, descent, line gap
		win:        [2]int, // ascent, descent
		height:     f32,
	} {
		{{800, -200, 0}, {700, -300, 200}, {900, 400}, 100},
		{{800, 200, 100}, {700, -300, 0}, {900, 400}, 110},
		{{0, 0, 0}, {700, -300, 200}, {900, 400}, 120},
		{{0, 0, 0}, {0, 0, 0}, {900, 400}, 130},
		{{800, -200, -3000}, {0, 0, 0}, {900, 400}, 0},
	}) {
		hhea := synthetic_buf(36)
		put(&hhea, 1, 0, c.hhea[0], c.hhea[1], c.hhea[2], 600, 0, 0, 600, 1, 0, 0, 0, 0, 0, 0, 0, 2)
		os2 := synthetic_buf(96)
		put(&os2, 4)
		resize(&os2, 68)
		put(&os2, c.typo[0], c.typo[1], c.typo[2], c.win[0], c.win[1])
		resize(&os2, 96)
		ui := new_ui(`#root { align-items: start } #t { font-family: Fnt; font-size: 100px }`)
		defer gler.destroy(ui)
		testing.expect(t, gler.add_font(ui, "Fnt", synthetic_glyf_font_with(0x41, {"hhea", "OS/2"}, {hhea[:], os2[:]})) == "")
		gler.add_stylesheet(ui, "again.css", `#t { font-family: Fnt }`)
		gler.mount(ui, gler.col(id = "root", children = {gler.text("A", id = "t")}))
		gler.update(ui)
		testing.expectf(t, abs(gler.rect(ui, gler.find(ui, "t")).h - c.height) < 0.01, "%v: %v px high", c, gler.rect(ui, gler.find(ui, "t")).h)
	}
}

// A CFF2 glyph that draws the square after `calls` calls of a subroutine
// that blends with one set of 500 regions, then with another.
@(private = "file")
cff2_two_sets_table :: proc(calls: int) -> []byte {
	REGIONS :: 500
	num :: proc(b: ^[dynamic]byte, v: int) {
		append(b, 28)
		synthetic_put16(b, v)
	}
	dict_int :: proc(b: ^[dynamic]byte, v: int) {
		append(b, 29)
		synthetic_put32(b, v)
	}
	sub := synthetic_buf(1100)
	for set in 0 ..< 2 {
		append(&sub, 139 + u8(set), 15) // vsindex
		for _ in 0 ..= REGIONS do append(&sub, 139) // a default of 0 and its deltas
		append(&sub, 140, 16) // one value: blend
	}
	append(&sub, 139, 15) // drops it
	cs := synthetic_buf(512)
	for _ in 0 ..< calls do append(&cs, 32, 29) // callgsubr 0
	num(&cs, 50)
	num(&cs, 0)
	append(&cs, 21) // rmoveto
	for v in ([6]int{500, 0, 0, 700, -500, 0}) do num(&cs, v)
	append(&cs, 5) // rlineto

	TOP_LEN :: 19
	FD_LEN :: 11
	gsubrs := 5 + TOP_LEN
	charstrings := gsubrs + 4 + 1 + 2 * 2 + len(sub)
	fd_array := charstrings + 4 + 1 + 3 * 2 + len(cs)
	store := fd_array + 4 + 1 + 2 + FD_LEN
	b := synthetic_buf(8192)
	append(&b, 2, 0, 5) // major, minor, headerSize
	put(&b, TOP_LEN)
	dict_int(&b, charstrings)
	append(&b, 17) // CharStrings
	dict_int(&b, fd_array)
	append(&b, 12, 36) // FDArray
	dict_int(&b, store)
	append(&b, 24) // VariationStore
	synthetic_put32(&b, 1) // Global Subr INDEX: one subroutine
	append(&b, 2)
	put(&b, 1, 1 + len(sub))
	append(&b, ..sub[:])
	synthetic_put32(&b, 2) // CharStrings INDEX: glyph 0 empty, glyph 1
	append(&b, 2)
	put(&b, 1, 1, 1 + len(cs))
	append(&b, ..cs[:])
	synthetic_put32(&b, 1) // FDArray INDEX
	append(&b, 1, 1, 1 + FD_LEN)
	dict_int(&b, 0) // Private: size 0
	dict_int(&b, 0)
	append(&b, 18)
	assert(len(b) == store)
	DATA :: 6 + 2 * REGIONS
	put(&b, 16 + 4 + 6 * REGIONS + 2 * DATA, 1) // length, format
	synthetic_put32(&b, 16)
	put(&b, 2)
	for k in 0 ..< 2 do synthetic_put32(&b, 16 + 4 + 6 * REGIONS + k * DATA)
	put(&b, 1, REGIONS)
	for _ in 0 ..< REGIONS do put(&b, 0, 0x4000, 0x4000)
	for _ in 0 ..< 2 {
		put(&b, 0, 0, REGIONS)
		for r in 0 ..< REGIONS do put(&b, r)
	}
	return b[:]
}

// The regions of a blend are weighed again whenever the set changes: that
// counts toward the bound on a glyph's work (one of 10 KB took seconds), past
// which it draws nothing.
@(test)
review_text_cff2_blend_work_is_bounded :: proc(t: ^testing.T) {
	for c in ([?]struct {
		calls: int,
		draws: bool,
	}{{10, true}, {100, false}}) {
		font := synthetic_truetype_with(0x41, {"CFF2", "fvar"}, {cff2_two_sets_table(c.calls), fvar_of(1)})
		ui := new_ui(`#root { background: #ffffff } #t { font-family: Fnt; font-size: 40px; font-weight: 900; color: #000000 }`)
		defer gler.destroy(ui)
		testing.expect(t, gler.add_font(ui, "Fnt", font, 900) == "")
		gler.add_stylesheet(ui, "again.css", `#t { font-family: Fnt }`)
		gler.mount(ui, gler.col(id = "root", children = {gler.text("A", id = "t")}))
		canvas := gler.render(ui)
		defer raster.destroy_canvas(&canvas)
		dark := 0
		for p in canvas.pixels do if p.rgb == {0, 0, 0} do dark += 1
		testing.expectf(t, (dark > 0) == c.draws, "%d calls: %d dark pixels", c.calls, dark)
	}
}

package gler_tests

import "core:fmt"
import "core:os"
import "core:testing"
import "../gler"
import raster "../gler/raster"

// A TrueType variable font built here (fvar, avar, gvar over a one-glyph
// glyf), the way fallback_test.odin builds CFF2 and CBDT fonts, so the
// gvar path runs without any system font. The bundled Inter faces are
// static.
//
// Glyph 1 is the square of fallback_test.odin's glyf_font (upem 1000, advance
// 600): P0 (50,0), P1 (50,700), P2 (550,700), P3 (550,0), then the four
// phantom points 4..7 (4: origin, 5: advance). Axes: wght 400..900 (default
// 400) and wdth 75..125 (default 100); avar maps wght 0.5 to 0.25. gvar:
//   wght peak 1: every point listed; P1 and P2 up by 200, the advance +100
//   wdth peak 1: only P0, P2 and the advance listed, dx 0, +200, +200; P1 and
//                P3 are the inferred ones (IUP): P1 stays, P3 moves with P2
// At 100 px (0.1 px per unit): default 50×70 px, advance 60; wght 900: 50×90,
// advance 70; wght 650 → avar 0.25: 50×75, advance 62.5; wdth 125: 70×70,
// advance 80.
//
// The wght tuple also moves the vertical phantom points: the top one (6) up
// by 100, the bottom one (7) down by 100. With `vmtx`, 'vhea' and 'vmtx' give
// every glyph a vertical advance of 1000 (so wght 900 makes it 1200, 650
// 1050); with `vvar` too, a 'VVAR' adds 500 to glyph 1's at wght 900 (and
// 125 at 650): where it is, it gives the advance, not the phantom points.

@(private = "file")
CP :: 0xE070

@(private = "file")
put16s :: proc(b: ^[dynamic]byte, values: ..int) {
	for v in values do synthetic_put16(b, v)
}

// `space`: the space maps to glyph 1 too (a 'cmap' of U+0020 and CP).
@(private = "file")
variable_font :: proc(origin := 0, space := false, vmtx := false, vvar := false, mvar := false, colr := false) -> []byte {
	glyf := synthetic_buf(36)
	put16s(&glyf, 1, 50, 0, 550, 700, 3, 0) // contours, bbox, last point, no instructions
	append(&glyf, 1, 1, 1, 1) // on curve, 16-bit coordinates
	put16s(&glyf, 50, 0, 500, 0) // x deltas
	put16s(&glyf, 0, 700, 0, -700) // y deltas
	for len(glyf) % 4 != 0 do append(&glyf, 0)
	loca := synthetic_buf(6)
	put16s(&loca, 0, 0, len(glyf) / 2)

	fvar := synthetic_buf(60)
	put16s(&fvar, 1, 0, 16, 2, 2, 20, 0, 0) // version, axes at 16, reserved, 2 axes of 20 bytes, no instances
	for axis in ([2]struct {
		tag:           string,
		lo, def, hi:   int,
	}{{"wght", 400, 400, 900}, {"wdth", 75, 100, 125}}) {
		append(&fvar, ..transmute([]byte)axis.tag)
		for v in ([3]int{axis.lo, axis.def, axis.hi}) do synthetic_put32(&fvar, v << 16)
		put16s(&fvar, 0, 256) // flags, name id
	}

	avar := synthetic_buf(40)
	put16s(&avar, 1, 0, 0, 2)
	put16s(&avar, 4, 0xC000, 0xC000, 0, 0, 0x2000, 0x1000, 0x4000, 0x4000) // wght: 0.5 → 0.25
	put16s(&avar, 3, 0xC000, 0xC000, 0, 0, 0x4000, 0x4000) // wdth: identity

	// Glyph 1's variations: two tuples with an embedded peak and private points.
	A_SIZE :: 1 + 17 + 17
	B_SIZE :: 5 + 7 + 1
	data := synthetic_buf(80)
	put16s(&data, 2, 4 + 2 * 8) // tuple count, serialized data after the headers
	put16s(&data, A_SIZE, 0xA000, 0x4000, 0) // wght peak 1
	put16s(&data, B_SIZE, 0xA000, 0, 0x4000) // wdth peak 1
	append(&data, 0) // A: every point (phantom points included)
	append(&data, 0x47) // 8 words: x
	put16s(&data, 0, 0, 0, 0, origin, 100 + origin, 0, 0) // the origin phantom point (4) moves by `origin`
	append(&data, 0x47) // 8 words: y
	put16s(&data, 0, 200, 200, 0, 0, 0, 100, -100 & 0xFFFF) // the vertical phantom points (6, 7) apart by 200
	append(&data, 3, 0x02, 0, 2, 3) // B: 3 points, one byte-run: 0, 2, 5
	append(&data, 0x42) // x: 3 words
	put16s(&data, 0, 200, 200)
	append(&data, 0x82) // y: 3 zeros
	assert(len(data) == 4 + 16 + A_SIZE + B_SIZE && len(data) % 2 == 0)

	gvar := synthetic_buf(120)
	put16s(&gvar, 1, 0, 2, 0) // version, 2 axes, no shared tuples
	synthetic_put32(&gvar, 26) // shared tuples (none)
	put16s(&gvar, 2, 0) // glyphs, short offsets
	synthetic_put32(&gvar, 26) // GlyphVariationData array
	put16s(&gvar, 0, 0, len(data) / 2) // glyph 0 has none
	append(&gvar, ..data[:])

	if !space {
		tags := make([dynamic]string, context.temp_allocator)
		tables := make([dynamic][]byte, context.temp_allocator)
		append(&tags, "glyf", "loca", "fvar", "avar", "gvar")
		append(&tables, glyf[:], loca[:], fvar[:], avar[:], gvar[:])
		if vmtx {
			vhea := synthetic_buf(36)
			synthetic_put32(&vhea, 0x00011000)
			put16s(&vhea, 500, -500 & 0xFFFF, 0, 1000, 0, 0, 1000, 1, 0, 0, 0, 0, 0, 0, 0, 2) // ...numOfLongVerMetrics 2
			vm := synthetic_buf(8)
			put16s(&vm, 1000, 0, 1000, 100) // advance height, top side bearing
			append(&tags, "vhea", "vmtx")
			append(&tables, vhea[:], vm[:])
		}
		if vvar {
			v := synthetic_buf(64)
			put16s(&v, 1, 0)
			synthetic_put32(&v, 24) // ItemVariationStore
			for _ in 0 ..< 4 do synthetic_put32(&v, 0) // no mappings: glyph = inner index
			put16s(&v, 1) // store format
			synthetic_put32(&v, 12) // region list
			put16s(&v, 1) // one data set
			synthetic_put32(&v, 28)
			put16s(&v, 2, 1, 0, 0x4000, 0x4000, 0, 0, 0) // 2 axes, 1 region: wght 0, 1, 1; wdth 0, 0, 0
			put16s(&v, 2, 1, 1, 0) // two items, one word delta, one region, region 0
			put16s(&v, 0, 500) // glyph 0: 0; glyph 1: +500
			append(&tags, "VVAR")
			append(&tables, v[:])
		}
		if colr {
			// Glyph 1 in red, moved right by a PaintVarTranslate whose dx
			// grows by 300 units at wght 900 (the glyph's outline varies too).
			c := synthetic_buf(128)
			put16s(&c, 1, 0)
			synthetic_put32(&c, 34)
			synthetic_put32(&c, 34)
			put16s(&c, 0)
			synthetic_put32(&c, 34) // BaseGlyphList
			for _ in 0 ..< 3 do synthetic_put32(&c, 0) // no LayerList, ClipList or index map
			synthetic_put32(&c, 68) // ItemVariationStore
			synthetic_put32(&c, 1) // BaseGlyphList: glyph 1's paint 10 on
			put16s(&c, 1)
			synthetic_put32(&c, 10)
			append(&c, 15, 0, 0, 12) // PaintVarTranslate (at 44): its paint 12 on
			put16s(&c, 0, 0)
			synthetic_put32(&c, 0) // varIndexBase 0: dx, dy
			append(&c, 10, 0, 0, 6) // PaintGlyph (at 56): its paint 6 on
			put16s(&c, 1)
			append(&c, 2) // PaintSolid (at 62): entry 0, alpha 1
			put16s(&c, 0, 0x4000)
			append(&c, 0) // padding to 68
			put16s(&c, 1) // ItemVariationStore
			synthetic_put32(&c, 12)
			put16s(&c, 1)
			synthetic_put32(&c, 28)
			put16s(&c, 2, 1, 0, 0x4000, 0x4000, 0, 0, 0)
			put16s(&c, 2, 1, 1, 0)
			put16s(&c, 300, 0)
			cpal := synthetic_buf(32)
			put16s(&cpal, 0, 1, 1, 1)
			synthetic_put32(&cpal, 14)
			put16s(&cpal, 0)
			append(&cpal, 0, 0, 255, 255) // BGRA: red
			append(&tags, "COLR", "CPAL")
			append(&tables, c[:], cpal[:])
		}
		if mvar {
			// 'MVAR': 'hasc' +100 and 'hdsc' -100 units at wght 900 (the ascent
			// 800 and descent -200 become 900 and -300), 0 at 400.
			m := synthetic_buf(64)
			put16s(&m, 1, 0, 0, 8, 2, 12 + 2 * 8)
			append(&m, 'h', 'a', 's', 'c')
			put16s(&m, 0, 0)
			append(&m, 'h', 'd', 's', 'c')
			put16s(&m, 0, 1)
			put16s(&m, 1) // the ItemVariationStore
			synthetic_put32(&m, 12)
			put16s(&m, 1)
			synthetic_put32(&m, 28)
			put16s(&m, 2, 1, 0, 0x4000, 0x4000, 0, 0, 0)
			put16s(&m, 2, 1, 1, 0)
			put16s(&m, 100, -100 & 0xFFFF)
			append(&tags, "MVAR")
			append(&tables, m[:])
		}
		return synthetic_truetype_with(CP, tags[:], tables[:])
	}
	// Format 4: segments [U+0020], [CP] (each to glyph 1) and the closing 0xFFFF.
	cmap := synthetic_buf(64)
	put16s(&cmap, 0, 1, 3, 1, 0, 12) // version, one record: Windows Unicode BMP at 12
	put16s(&cmap, 4, 40, 0, 6, 4, 1, 2) // format, length, language, segCountX2, searchRange, entrySelector, rangeShift
	put16s(&cmap, 0x20, CP, 0xFFFF, 0) // endCode, reservedPad
	put16s(&cmap, 0x20, CP, 0xFFFF) // startCode
	put16s(&cmap, (1 - 0x20) & 0xFFFF, (1 - CP) & 0xFFFF, 1) // idDelta
	put16s(&cmap, 0, 0, 0) // idRangeOffset
	return synthetic_glyf_font_with(CP, {"cmap", "fvar", "avar", "gvar"}, {cmap[:], fvar[:], avar[:], gvar[:]})
}

@(private = "file")
Ink :: struct {
	x0, y0, x1, y1: int, // the dark pixels' box, [x0, x1) × [y0, y1)
	dark:           int, // dark pixels in it
}

// The dark pixels (black text on white) around text node `id`.
@(private = "file")
ink :: proc(ui: ^gler.UI, c: ^raster.Canvas, id: string) -> (k: Ink, r: gler.Rect) {
	r = gler.rect(ui, gler.find(ui, id))
	k = {x0 = 1 << 30, y0 = 1 << 30, x1 = -1, y1 = -1}
	for y in max(int(r.y) - 30, 0) ..< min(int(r.y + r.h) + 30, c.h) {
		for x in max(int(r.x) - 2, 0) ..< min(int(r.x + r.w) + 2, c.w) {
			if raster.pixel(c, x, y).r >= 128 do continue
			k.x0, k.y0, k.x1, k.y1 = min(k.x0, x), min(k.y0, y), max(k.x1, x + 1), max(k.y1, y + 1)
			k.dark += 1
		}
	}
	return
}

@(private = "file")
variable_ui :: proc(t: ^testing.T) -> ^gler.UI {
	ui := gler.create({size = {500, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	font := variable_font()
	// One family, three instances of the same file (a variable face is
	// instanced at the weight and width it is registered with).
	testing.expect(t, gler.add_font(ui, "V", font, 400) == "")
	testing.expect(t, gler.add_font(ui, "V", font, 650) == "")
	testing.expect(t, gler.add_font(ui, "V", font, 900) == "")
	testing.expect(t, gler.add_font(ui, "W", font, 400, false, 100) == "")
	testing.expect(t, gler.add_font(ui, "W", font, 400, false, 125) == "")
	gler.add_stylesheet(ui, "t.css", `
#root { background: #ffffff }
text { position: absolute; top: 20px; font-size: 100px; line-height: 100px; color: #000000 }
.v { font-family: V }
.w { font-family: W; top: 150px }
#w400 { left: 10px; font-weight: 400 }
#w650 { left: 130px; font-weight: 650 }
#w900 { left: 250px; font-weight: 900 }
#s100 { left: 10px; font-stretch: 100% }
#s125 { left: 130px; font-stretch: 125% }
`)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "style errors: %v", gler.style_errors(ui))
	gler.mount(ui, gler.col(id = "root", children = {
		gler.text("\uE070", id = "w400", class = "v"),
		gler.text("\uE070", id = "w650", class = "v"),
		gler.text("\uE070", id = "w900", class = "v"),
		gler.text("\uE070", id = "s100", class = "w"),
		gler.text("\uE070", id = "s125", class = "w"),
	}))
	return ui
}

// The face for font-weight 400, 650 and 900 draws gvar's outline at its
// weight: the top moves by the wght tuple's deltas (through avar for 650),
// the advance by the phantom point's.
@(test)
variable_font_weight_follows_gvar_deltas :: proc(t: ^testing.T) {
	ui := variable_ui(t)
	defer gler.destroy(ui)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)

	Want :: struct {
		id:      string,
		height:  int, // px
		advance: f32,
	}
	for want in ([?]Want{{"w400", 70, 60}, {"w650", 75, 62.5}, {"w900", 90, 70}}) {
		k, r := ink(ui, &c, want.id)
		testing.expect_value(t, r.w, want.advance)
		testing.expect_value(t, k.x0, int(r.x) + 5)
		testing.expect_value(t, k.x1 - k.x0, 50)
		testing.expectf(t, k.y1 - k.y0 == want.height, "%s: ink is %d px tall, want %d", want.id, k.y1 - k.y0, want.height)
		testing.expectf(t, k.dark == (k.x1 - k.x0) * (k.y1 - k.y0), "%s: the outline is a solid rectangle, got %d dark pixels of %d", want.id, k.dark, (k.x1 - k.x0) * (k.y1 - k.y0))
	}
	// The bottom stays on the baseline whatever the weight.
	_, r4 := ink(ui, &c, "w400")
	k4, _ := ink(ui, &c, "w400")
	k9, r9 := ink(ui, &c, "w900")
	testing.expect_value(t, k9.y1, k4.y1)
	testing.expect_value(t, r9.y, r4.y)
}

// A tab stop is a number of spaces as wide as the face's space shows: at
// wght 900 the space (glyph 1 here) advances 70 px, not its default 60, so
// "\t" then the square measures 140 px.
@(test)
variable_font_space_sets_tab_stops :: proc(t: ^testing.T) {
	ui := gler.create({size = {500, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	font := variable_font(space = true)
	testing.expect(t, gler.add_font(ui, "V", font, 400) == "")
	testing.expect(t, gler.add_font(ui, "V", font, 900) == "")
	gler.add_stylesheet(ui, "t.css", `
#root { align-items: start }
text { font-family: V; font-size: 100px; white-space: pre; tab-size: 1 }
#bold { font-weight: 900 }
`)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "style errors: %v", gler.style_errors(ui))
	gler.mount(ui, gler.col(id = "root", children = {gler.text("\t\uE070", id = "regular"), gler.text("\t\uE070", id = "bold")}))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "regular")).w, 120)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "bold")).w, 140)
}

// An upright glyph of vertical text centers its advance at the face's
// instance on the line: at wght 900 the advance is 70 px (not 60), so the
// 50 px square, 5 px into it, sits 5 px further left than at 400.
@(test)
variable_font_upright_vertical_glyph_centers_its_varied_advance :: proc(t: ^testing.T) {
	ui := gler.create({size = {500, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	font := variable_font()
	testing.expect(t, gler.add_font(ui, "V", font, 400) == "")
	testing.expect(t, gler.add_font(ui, "V", font, 900) == "")
	gler.add_stylesheet(ui, "t.css", `
#root { background: #ffffff }
text { position: absolute; top: 40px; font-family: V; font-size: 100px; line-height: 100px; color: #000000; writing-mode: vertical-rl; text-orientation: upright }
#w400 { left: 20px }
#w900 { left: 250px; font-weight: 900 }
`)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "style errors: %v", gler.style_errors(ui))
	gler.mount(ui, gler.col(id = "root", children = {gler.text("\uE070", id = "w400"), gler.text("\uE070", id = "w900")}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	regular, rr := ink(ui, &c, "w400")
	bold, rb := ink(ui, &c, "w900")
	testing.expect_value(t, rr.w, 100)
	testing.expect_value(t, rb.w, 100)
	testing.expect_value(t, regular.x1 - regular.x0, 50)
	testing.expect_value(t, bold.x1 - bold.x0, 50)
	testing.expect_value(t, regular.x0 - int(rr.x), 25)
	testing.expect_value(t, bold.x0 - int(rb.x), 20)
}

// An @font-face with a weight range serves every weight in it, a variable
// font instanced at the asked weight (clamped to the range): 650 advances
// 62.5 px at 100px, 900 and 1000 70, 300 and 400 60. Unicode-range pieces
// of one family share the asked weight: the variable piece found for its
// character after the static square of another piece is instanced at 900
// too (60 + 70 px).
@(test)
variable_font_face_weight_range :: proc(t: ^testing.T) {
	tmp, _ := os.temp_directory(context.temp_allocator)
	path := fmt.tprintf("%s/gler-%d-weight-range.ttf", tmp, os.get_pid())
	testing.expect_value(t, os.write_entire_file(path, variable_font()), nil)
	defer os.remove(path)
	square := fmt.tprintf("%s/gler-%d-weight-range-square.ttf", tmp, os.get_pid())
	testing.expect_value(t, os.write_entire_file(square, synthetic_glyf_font(0xE001)), nil)
	defer os.remove(square)
	ui := gler.create({size = {500, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "t.css", fmt.tprintf(`
@font-face {{ font-family: V; src: url(%s); font-weight: 400 900 }}
@font-face {{ font-family: P; src: url(%s); font-weight: 900 400; unicode-range: U+E070 }}
@font-face {{ font-family: P; src: url(%s); font-weight: 400 900; unicode-range: U+E001 }}
#root {{ align-items: start }}
text {{ font-family: V; font-size: 100px }}
#w300 {{ font-weight: 300 }}
#w400 {{ font-weight: 400 }}
#w650 {{ font-weight: 650 }}
#w900 {{ font-weight: 900 }}
#w1000 {{ font-weight: 1000 }}
#pieces {{ font-family: P; font-weight: 900 }}
`, path, path, square))
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "style errors: %v", gler.style_errors(ui))
	gler.mount(ui, gler.col(id = "root", children = {
		gler.text("\uE070", id = "w300"),
		gler.text("\uE070", id = "w400"),
		gler.text("\uE070", id = "w650"),
		gler.text("\uE070", id = "w900"),
		gler.text("\uE070", id = "w1000"),
		gler.text("\uE001\uE070", id = "pieces"),
	}))
	gler.update(ui)
	for want in ([?]struct {
		id: string,
		w:  f32,
	}{{"w300", 60}, {"w400", 60}, {"w650", 62.5}, {"w900", 70}, {"w1000", 70}, {"pieces", 130}}) {
		got := gler.rect(ui, gler.find(ui, want.id)).w
		testing.expectf(t, got == want.w, "%s: %v px wide, want %v", want.id, got, want.w)
	}
}

// Every weight and width of a variable face's ranges asked for (as
// transitions ask) leaves room for fonts loaded later: instances are made
// per 10 of weight, past the most instances made a style gets the nearest
// one, and a font added after 2,500 styles still loads and draws.
@(test)
variable_font_instances_leave_room_for_fonts :: proc(t: ^testing.T) {
	ui := gler.create({size = {500, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	tmp, _ := os.temp_directory(context.temp_allocator)
	path := fmt.tprintf("%s/gler-%d-instances.ttf", tmp, os.get_pid())
	testing.expect_value(t, os.write_entire_file(path, variable_font()), nil)
	defer os.remove(path)
	gler.add_stylesheet(ui, "t.css", fmt.tprintf(`@font-face {{ font-family: V; src: url(%s); font-weight: 400 900; font-stretch: 75%% 125%% }} #root {{ align-items: start }} #t {{ font-family: V; font-size: 100px }}`, path))
	root := gler.mount(ui, gler.col(id = "root", children = {gler.text("\uE070", id = "t")}))
	t_node := gler.find(ui, "t")
	for s in ([?]int{100, 80, 90, 110, 120}) do for w in 400 ..= 900 {
		gler.add_stylesheet(ui, "w.css", fmt.tprintf("#t {{ font-weight: %d; font-stretch: %d%% }}", w, s))
		gler.update(ui)
		got := gler.rect(ui, t_node).w
		testing.expectf(t, got >= 50 && got <= 90, "weight %d, stretch %d%%: %v px wide", w, s, got)
	}
	testing.expect(t, gler.add_font(ui, "Square", synthetic_glyf_font(0xE001)) == "")
	gler.add_stylesheet(ui, "w.css", `#t { font-weight: 900 } #s { font-family: Square; font-size: 100px }`)
	gler.add(ui, root, gler.text("\uE001", id = "s"))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, t_node).w, 70)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "s")).w, 60)
}

// kb_text_shape normalizes coordinates for 32 axes at most: a font whose
// 'fvar' gives more (here a damaged count, 49,152) shapes without its
// variation tables instead of writing past the shaper's stack, and draws.
@(test)
variable_font_with_more_axes_than_the_shaper_takes :: proc(t: ^testing.T) {
	ui := gler.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	font := variable_font()
	for k in 0 ..< int(font[4]) << 8 | int(font[5]) {
		rec := font[12 + 16 * k:]
		if string(rec[:4]) != "fvar" do continue
		at := int(rec[8]) << 24 | int(rec[9]) << 16 | int(rec[10]) << 8 | int(rec[11])
		font[at + 8], font[at + 9] = 0xC0, 0 // axisCount
	}
	testing.expect(t, gler.add_font(ui, "V", font) == "")
	gler.add_stylesheet(ui, "t.css", `#root { background: #ffffff } #t { font-family: V; font-size: 100px; line-height: 100px; color: #000000 }`)
	gler.mount(ui, gler.col(id = "root", children = {gler.text("\uE070", id = "t")}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	k, _ := ink(ui, &c, "t")
	testing.expectf(t, k.dark > 0, "no glyph drawn: %v", k)
}

// The width axis moves P2 and the advance; P3, left out of the tuple, is
// inferred between its touched neighbours and moves with P2: a wider
// rectangle, not a skewed quadrilateral.
@(test)
variable_font_width_infers_untouched_points :: proc(t: ^testing.T) {
	ui := variable_ui(t)
	defer gler.destroy(ui)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)

	narrow, rn := ink(ui, &c, "s100")
	wide, rw := ink(ui, &c, "s125")
	testing.expect_value(t, rn.w, 60)
	testing.expect_value(t, narrow.x1 - narrow.x0, 50)
	testing.expect_value(t, narrow.y1 - narrow.y0, 70)
	testing.expect_value(t, rw.w, 80)
	testing.expect_value(t, wide.x0, int(rw.x) + 5)
	testing.expect_value(t, wide.x1 - wide.x0, 70)
	testing.expect_value(t, wide.y1 - wide.y0, 70)
	testing.expectf(t, wide.dark == 70 * 70, "wide outline is a solid rectangle, got %d dark pixels of %d", wide.dark, 70 * 70)
}

// The origin phantom point's delta moves the glyph's origin, so the outline
// shifts the other way (as FreeType translates by -pp1.x): with the origin
// delta +100 units (10 px at 100 px) the advance, the difference of the two
// phantom deltas, still grows by 100, and the square sits 10 px further left.
@(test)
variable_font_origin_phantom_point_shifts_the_outline :: proc(t: ^testing.T) {
	ui := gler.create({size = {500, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	testing.expect(t, gler.add_font(ui, "V", variable_font(), 900) == "")
	testing.expect(t, gler.add_font(ui, "O", variable_font(100), 900) == "")
	gler.add_stylesheet(ui, "t.css", `
#root { background: #ffffff }
text { position: absolute; top: 20px; left: 50px; font-size: 100px; line-height: 100px; color: #000000; font-weight: 900 }
#plain { font-family: V }
#moved { font-family: O; top: 190px }
`)
	gler.mount(ui, gler.col(id = "root", children = {gler.text("\uE070", id = "plain"), gler.text("\uE070", id = "moved")}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	// The dark pixels' columns of the text box's rows (ink() looks only just
	// beside the box, which the shifted square leaves).
	columns :: proc(ui: ^gler.UI, c: ^raster.Canvas, id: string) -> (x0, x1: int, r: gler.Rect) {
		r = gler.rect(ui, gler.find(ui, id))
		x0, x1 = 1 << 30, -1
		for y in int(r.y) ..< int(r.y + r.h) do for x in 0 ..< c.w {
			if raster.pixel(c, x, y).r >= 128 do continue
			x0, x1 = min(x0, x), max(x1, x + 1)
		}
		return
	}
	p0, p1, rp := columns(ui, &c, "plain")
	m0, m1, rm := columns(ui, &c, "moved")
	testing.expect_value(t, rm.w, rp.w)
	testing.expect_value(t, p0, int(rp.x) + 5)
	testing.expect_value(t, m0, int(rm.x) - 5)
	testing.expect_value(t, m1 - m0, p1 - p0)
}

// Upright vertical text advances by the face's vertical advance at its
// instance: 'vmtx' moved by gvar's vertical phantom points, or by 'VVAR'
// where the font has one. Two glyphs at 100px: 200 px tall at wght 400;
// 210 at 650 and 240 at 900 by gvar (1050 and 1200 units each); 225 and 300
// by VVAR (1125 and 1500).
@(test)
variable_font_vertical_advances_follow_vvar_or_gvar :: proc(t: ^testing.T) {
	ui := gler.create({size = {800, 400}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	for w in ([3]u16{400, 650, 900}) {
		testing.expect(t, gler.add_font(ui, "G", variable_font(vmtx = true), w) == "")
		testing.expect(t, gler.add_font(ui, "V", variable_font(vmtx = true, vvar = true), w) == "")
	}
	gler.add_stylesheet(ui, "t.css", `
#root { align-items: start; flex-direction: row }
text { font-size: 100px; line-height: 100px; writing-mode: vertical-rl; text-orientation: upright }
.g { font-family: G }
.v { font-family: V }
.w650 { font-weight: 650 }
.w900 { font-weight: 900 }
`)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "style errors: %v", gler.style_errors(ui))
	gler.mount(ui, gler.col(id = "root", children = {
		gler.text("\uE070\uE070", id = "g400", class = "g"),
		gler.text("\uE070\uE070", id = "g650", class = "g w650"),
		gler.text("\uE070\uE070", id = "g900", class = "g w900"),
		gler.text("\uE070\uE070", id = "v400", class = "v"),
		gler.text("\uE070\uE070", id = "v650", class = "v w650"),
		gler.text("\uE070\uE070", id = "v900", class = "v w900"),
	}))
	gler.update(ui)
	for want in ([?]struct {
		id: string,
		h:  f32,
	}{{"g400", 200}, {"g650", 210}, {"g900", 240}, {"v400", 200}, {"v650", 225}, {"v900", 300}}) {
		got := gler.rect(ui, gler.find(ui, want.id)).h
		testing.expectf(t, abs(got - want.h) < 0.01, "%s: %v px tall, want %v", want.id, got, want.h)
	}
}

// A variable font with a 'slnt' axis (-20 to 0, default 0) over the square
// of variable_font: at slnt -20 (the tuple's peak) its top points (P1, P2)
// are 255 units right of the upright ones, so at slnt -a (a CSS oblique
// angle of a degrees) the square's top edge is 255 a / 20 units right of
// its bottom: 12.75 px at 100px for 10deg. `advance`: the advance phantom
// point's delta at slnt -20 (so the glyph's advance grows with the angle).
@(private = "file")
slant_font :: proc(advance := 0) -> []byte {
	return lean_font("slnt", -20, 0, 0xC000, advance)
}

// The same font over axis `tag` (`lo`, default `lo` or 0, `hi`) whose tuple
// peaks at `peak` (F2Dot14: 0x4000 is 1, 0xC000 is -1): the top points
// move 255 units right at the peak, in proportion before it.
@(private = "file")
lean_font :: proc(tag: string, lo, hi, peak: int, advance := 0) -> []byte {
	glyf := synthetic_buf(36)
	put16s(&glyf, 1, 50, 0, 550, 700, 3, 0)
	append(&glyf, 1, 1, 1, 1)
	put16s(&glyf, 50, 0, 500, 0)
	put16s(&glyf, 0, 700, 0, -700)
	for len(glyf) % 4 != 0 do append(&glyf, 0)
	loca := synthetic_buf(6)
	put16s(&loca, 0, 0, len(glyf) / 2)
	fvar := synthetic_buf(40)
	put16s(&fvar, 1, 0, 16, 2, 1, 20, 0, 0)
	append(&fvar, ..transmute([]byte)tag)
	for v in ([3]int{lo, min(max(0, lo), hi), hi}) do synthetic_put32(&fvar, v << 16)
	put16s(&fvar, 0, 256)
	data := synthetic_buf(32)
	put16s(&data, 1, 4 + 6) // one tuple, its data after the header
	put16s(&data, 1 + 17 + 1, 0xA000, peak) // every point, embedded peak
	append(&data, 0, 0x47) // every point; x: 8 words
	put16s(&data, 0, 255, 255, 0, 0, advance, 0, 0)
	append(&data, 0x87, 0) // y: 8 zeros; padding
	gvar := synthetic_buf(64)
	put16s(&gvar, 1, 0, 1, 0)
	synthetic_put32(&gvar, 26)
	put16s(&gvar, 2, 0)
	synthetic_put32(&gvar, 26)
	put16s(&gvar, 0, 0, len(data) / 2)
	append(&gvar, ..data[:])
	return synthetic_truetype_with(CP, {"glyf", "loca", "fvar", "gvar"}, {glyf[:], loca[:], fvar[:], gvar[:]})
}

// How far right of the bottom row's leftmost dark pixel the top row's is
// in text node `id` (black on white): the square's slant in px.
@(private = "file")
lean :: proc(ui: ^gler.UI, c: ^raster.Canvas, id: string) -> int {
	r := gler.rect(ui, gler.find(ui, id))
	left :: proc(c: ^raster.Canvas, y, x0, x1: int) -> int {
		for x in x0 ..< x1 do if raster.pixel(c, x, y).r < 128 do return x
		return -1
	}
	x0, x1 := max(int(r.x) - 30, 0), min(int(r.x + r.w) + 30, c.w) // the 80 px between the nodes hold no other ink
	top, bottom := -1, -1
	for y in int(r.y) ..< int(r.y + r.h) do if left(c, y, x0, x1) >= 0 {
		if top < 0 do top = y
		bottom = y
	}
	if top < 0 do return -1000
	return left(c, top, x0, x1) - left(c, bottom, x0, x1)
}

// A face instanced at the oblique angle asked for advances as that instance
// does: changing only the angle lays the text out again, as wide as text
// first laid out at the new angle (the angle is not paint alone).
@(test)
variable_font_slnt_angle_change_relayouts :: proc(t: ^testing.T) {
	tmp, _ := os.temp_directory(context.temp_allocator)
	path := fmt.tprintf("%s/gler-%d-slnt-advance.ttf", tmp, os.get_pid())
	testing.expect_value(t, os.write_entire_file(path, slant_font(advance = 400)), nil)
	defer os.remove(path)
	css := fmt.tprintf(`
@font-face {{ font-family: A; src: url(%s) }}
text {{ font-family: A; font-size: 100px; line-height: 100px }}
.o5 {{ font-style: oblique 5deg }}
.o20 {{ font-style: oblique 20deg }}
`, path)
	width :: proc(css, class: string, switch_to := "") -> f32 {
		ui := gler.create({size = {1400, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
		defer gler.destroy(ui)
		gler.add_stylesheet(ui, "t.css", css)
		gler.mount(ui, gler.row(children = {gler.text("\uE070\uE070", id = "t", class = class)}))
		gler.update(ui)
		if switch_to != "" {
			n := gler.find(ui, "t")
			gler.set_class(ui, n, class, false)
			gler.set_class(ui, n, switch_to, true)
			gler.update(ui)
		}
		return gler.rect(ui, gler.find(ui, "t")).w
	}
	w5, w20 := width(css, "o5"), width(css, "o20")
	testing.expectf(t, w20 > w5, "the 20deg instance advances wider: %v vs %v px", w20, w5)
	testing.expect_value(t, width(css, "o5", "o20"), w20)
	testing.expect_value(t, width(css, "o20", "o5"), w5)
}

// A variable font's 'slnt' axis serves oblique styles (CSS Fonts 4 font
// matching, §5.2): `font-style: auto` (the initial value) registers it for
// the oblique angles of its own axis, 0deg to 20deg, and an explicit range
// limits them. The face is instanced at the angle matched: the asked one
// in the range, the range's end past it (30deg: 20), 11deg for italic (the
// smallest angle from 11deg up) and, for an upright style, the smallest
// angle (an explicit 5deg to 15deg: 5) - none slanted again by synthesis.
// Asked for -10deg it has no angle on that side: it draws upright (0deg),
// and paint slants it as it slants upright faces. Slants at 100px: 255
// units at 20deg, so 12.75 px for 10deg, 25.5 for 20, 14.0 for 11, 19.1 for
// 15, 6.4 for 5; synthesized -10deg over the 69 px between the top and
// bottom rows, -12.2.
@(test)
variable_font_slnt_axis_serves_oblique_angles :: proc(t: ^testing.T) {
	tmp, _ := os.temp_directory(context.temp_allocator)
	path := fmt.tprintf("%s/gler-%d-slnt.ttf", tmp, os.get_pid())
	testing.expect_value(t, os.write_entire_file(path, slant_font()), nil)
	defer os.remove(path)
	ui := gler.create({size = {1400, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "t.css", fmt.tprintf(`
@font-face {{ font-family: A; src: url(%s) }}
@font-face {{ font-family: E; src: url(%s); font-style: oblique 5deg 15deg }}
#root {{ background: #ffffff; flex-direction: row; gap: 80px; padding: 40px }}
text {{ font-family: A; font-size: 100px; line-height: 100px; color: #000000 }}
#o10 {{ font-style: oblique 10deg }}
#o30 {{ font-style: oblique 30deg }}
#it {{ font-style: italic }}
#neg {{ font-style: oblique -10deg }}
#e30 {{ font-family: E; font-style: oblique 30deg }}
#enormal {{ font-family: E }}
`, path, path))
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "style errors: %v", gler.style_errors(ui))
	ids := [?]string{"normal", "o10", "o30", "it", "neg", "e30", "enormal"}
	want := [?]f32{0, 12.75, 25.5, 14.025, -12.2, 19.125, 6.375}
	kids := make([dynamic]gler.Desc, context.temp_allocator)
	for id in ids do append(&kids, gler.text("\uE070", id = id))
	gler.mount(ui, gler.row(id = "root", children = kids[:]))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	for id, k in ids {
		got := lean(ui, &c, id)
		testing.expectf(t, abs(f32(got) - want[k]) <= 1.5, "%s: leans %d px, want %v", id, got, want[k])
	}
}

// font-variation-settings sets axes over what font-weight and font-stretch
// ask (CSS Fonts 4): "wght" 900 draws variable_font's 90 px tall square at
// font-weight 400, "wdth" 125 its 70 px wide one, "wght" 400 beats
// font-weight: 900, and an axis named twice takes the last value.
@(test)
variable_font_variation_settings_override_weight_and_width :: proc(t: ^testing.T) {
	ui := gler.create({size = {700, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	testing.expect(t, gler.add_font(ui, "V", variable_font(), 400) == "")
	gler.add_stylesheet(ui, "t.css", `
#root { background: #ffffff }
text { position: absolute; top: 20px; font-family: V; font-size: 100px; line-height: 100px; color: #000000 }
#plain { left: 10px }
#wght { left: 130px; font-variation-settings: "wght" 900 }
#wdth { left: 250px; font-variation-settings: "wdth" 125 }
#beats { left: 370px; font-weight: 900; font-variation-settings: "wght" 400 }
#last { left: 490px; font-variation-settings: "wght" 900, "wght" 400 }
#normal { left: 580px; font-variation-settings: "wght" 900; font-variation-settings: normal }
`)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "style errors: %v", gler.style_errors(ui))
	gler.mount(ui, gler.col(id = "root", children = {
		gler.text("\uE070", id = "plain"), gler.text("\uE070", id = "wght"), gler.text("\uE070", id = "wdth"),
		gler.text("\uE070", id = "beats"), gler.text("\uE070", id = "last"), gler.text("\uE070", id = "normal"),
	}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	for want in ([?]struct {
		id:   string,
		w, h: int,
	}{{"plain", 50, 70}, {"wght", 50, 90}, {"wdth", 70, 70}, {"beats", 50, 70}, {"last", 50, 70}, {"normal", 50, 70}}) {
		k, _ := ink(ui, &c, want.id)
		testing.expectf(t, k.x1 - k.x0 == want.w && k.y1 - k.y0 == want.h, "%s: %d × %d px, want %d × %d", want.id, k.x1 - k.x0, k.y1 - k.y0, want.w, want.h)
	}
}

// font-variation-settings animates axis by axis when the lists name the
// same axes: halfway from "wght" 400 to 900 is 650 (75 px tall through
// avar, as variable_font_weight_follows_gvar_deltas), and the end is the
// target's.
@(test)
variable_font_variation_settings_transition :: proc(t: ^testing.T) {
	ui := gler.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	testing.expect(t, gler.add_font(ui, "V", variable_font(), 400) == "")
	gler.add_stylesheet(ui, "t.css", `
#root { background: #ffffff }
text { position: absolute; top: 20px; left: 10px; font-family: V; font-size: 100px; line-height: 100px; color: #000000 }
#t { font-variation-settings: "wght" 400; transition: font-variation-settings 1000ms linear }
#t.on { font-variation-settings: "wght" 900 }
`)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "style errors: %v", gler.style_errors(ui))
	gler.mount(ui, gler.col(id = "root", children = {gler.text("\uE070", id = "t")}))
	gler.update(ui)
	n := gler.find(ui, "t")
	rows :: proc(ui: ^gler.UI) -> int {
		c := gler.render(ui)
		defer raster.destroy_canvas(&c)
		k, _ := ink(ui, &c, "t")
		return k.y1 - k.y0
	}
	testing.expect_value(t, rows(ui), 70)
	gler.set_class(ui, n, "on", true)
	gler.update(ui)
	testing.expect_value(t, rows(ui), 70)
	gler.step_clock(ui, 500)
	gler.update(ui)
	testing.expect_value(t, rows(ui), 75)
	gler.step_clock(ui, 600)
	gler.update(ui)
	testing.expect_value(t, rows(ui), 90)
}

// What font-variation-settings refuses is reported as a style error, the
// declaration dropped: unquoted or short tags, a missing number, more axes
// than a list holds; `normal` and plain lists are fine.
@(test)
variable_font_variation_settings_errors :: proc(t: ^testing.T) {
	ui := gler.create({size = {100, 100}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	errs := gler.add_stylesheet(ui, "t.css", `
#a { font-variation-settings: wght 400 }
#b { font-variation-settings: "wght" }
#c { font-variation-settings: "wgh" 400 }
#d { font-variation-settings: "wght" 1, "wdth" 2, "slnt" 3, "ital" 4, "opsz" 5, "GRAD" 6, "XOPQ" 7, "XTRA" 8, "YOPQ" 9 }
#e { font-variation-settings: "wght" 1 2 }
#ok1 { font-variation-settings: normal }
#ok2 { font-variation-settings: "wght" 400, "wdth" 87.5, "XOPQ" -3 }
#ok3 { font-optical-sizing: none }
#bad { font-optical-sizing: sometimes }
`)
	testing.expectf(t, len(errs) == 6, "%d style errors: %v", len(errs), errs)
}

// An 'opsz' axis follows the font size (font-optical-sizing: auto, the
// initial value; CSS px) and font-variation-settings overrides it: a font
// whose tuple moves the top 255 units right at opsz 100 (default 10) leans
// 25.5 px at 100px, 5.7 at 50px (opsz 50), none with
// font-optical-sizing: none or "opsz" 10.
@(test)
variable_font_optical_size_follows_font_size :: proc(t: ^testing.T) {
	ui := gler.create({size = {1400, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	testing.expect(t, gler.add_font(ui, "O", lean_font("opsz", 10, 100, 0x4000)) == "")
	gler.add_stylesheet(ui, "t.css", `
#root { background: #ffffff; flex-direction: row; gap: 80px; padding: 40px }
text { font-family: O; font-size: 100px; line-height: 100px; color: #000000 }
#none { font-optical-sizing: none }
#set { font-variation-settings: "opsz" 10 }
#half { font-size: 50px; line-height: 50px }
`)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "style errors: %v", gler.style_errors(ui))
	ids := [?]string{"auto", "none", "set", "half"}
	want := [?]f32{25.5, 0, 0, 5.67}
	kids := make([dynamic]gler.Desc, context.temp_allocator)
	for id in ids do append(&kids, gler.text("\uE070", id = id))
	gler.mount(ui, gler.row(id = "root", children = kids[:]))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	for id, k in ids {
		got := lean(ui, &c, id)
		testing.expectf(t, abs(f32(got) - want[k]) <= 1.5, "%s: leans %d px, want %v", id, got, want[k])
	}
}

// An 'ital' axis is the italic of a variable font: a face registered for
// `font-style: auto` (the initial descriptor) serves normal upright and
// italic both, the italic instance at ital 1 and not slanted again by
// synthesis; an explicit `italic` face is at ital 1 whatever the style asks
// (it is the family's only face); oblique angles, which the font has no axis
// for, are still synthesized.
@(test)
variable_font_ital_axis_is_the_italic :: proc(t: ^testing.T) {
	tmp, _ := os.temp_directory(context.temp_allocator)
	path := fmt.tprintf("%s/gler-%d-ital.ttf", tmp, os.get_pid())
	testing.expect_value(t, os.write_entire_file(path, lean_font("ital", 0, 1, 0x4000)), nil)
	defer os.remove(path)
	ui := gler.create({size = {1400, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "t.css", fmt.tprintf(`
@font-face {{ font-family: A; src: url(%s) }}
@font-face {{ font-family: I; src: url(%s); font-style: italic }}
#root {{ background: #ffffff; flex-direction: row; gap: 80px; padding: 40px }}
text {{ font-family: A; font-size: 100px; line-height: 100px; color: #000000 }}
#italic {{ font-style: italic }}
#only {{ font-family: I }}
#oblique {{ font-style: oblique 10deg }}
`, path, path))
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "style errors: %v", gler.style_errors(ui))
	ids := [?]string{"normal", "italic", "only", "oblique"}
	want := [?]f32{0, 25.5, 25.5, 12.2}
	kids := make([dynamic]gler.Desc, context.temp_allocator)
	for id in ids do append(&kids, gler.text("\uE070", id = id))
	gler.mount(ui, gler.row(id = "root", children = kids[:]))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	for id, k in ids {
		got := lean(ui, &c, id)
		testing.expectf(t, abs(f32(got) - want[k]) <= 1.5, "%s: leans %d px, want %v", id, got, want[k])
	}
}

// font-style: left and right (CSS Fonts 4) ask for an italic face of one
// slant, or an oblique of that sign: with a left face (the italic default
// direction) at weight 400 and a right face at 900, `right` gets the 90 px
// tall one and `left` and `italic` the 70 px one. The keywords are computed
// values (an oblique of ±14deg for synthesis), parse in `font`, and the
// @font-face descriptor takes them (but not with angles).
@(test)
font_style_left_and_right_match_italic_faces_by_slant :: proc(t: ^testing.T) {
	tmp, _ := os.temp_directory(context.temp_allocator)
	path := fmt.tprintf("%s/gler-%d-left-right.ttf", tmp, os.get_pid())
	testing.expect_value(t, os.write_entire_file(path, variable_font()), nil)
	defer os.remove(path)
	ui := gler.create({size = {800, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	errs := gler.add_stylesheet(ui, "t.css", fmt.tprintf(`
@font-face {{ font-family: F; src: url(%s); font-style: left; font-weight: 400 }}
@font-face {{ font-family: F; src: url(%s); font-style: right; font-weight: 900 }}
@font-face {{ font-family: Bad; src: url(%s); font-style: left 10deg }}
#root {{ background: #ffffff }}
text {{ position: absolute; top: 20px; font-family: F; font-size: 100px; line-height: 100px; color: #000000 }}
#left {{ left: 10px; font-style: left }}
#right {{ left: 130px; font-style: right }}
#italic {{ left: 250px; font-style: italic }}
#short {{ left: 370px; font: right 100px/100px F }}
`, path, path, path))
	testing.expectf(t, len(errs) == 1, "%d style errors, want the one for left with an angle: %v", len(errs), errs)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.text("\uE070", id = "left"), gler.text("\uE070", id = "right"), gler.text("\uE070", id = "italic"), gler.text("\uE070", id = "short"),
	}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	for want in ([?]struct {
		id: string,
		h:  int,
	}{{"left", 70}, {"right", 90}, {"italic", 70}, {"short", 90}}) {
		k, _ := ink(ui, &c, want.id)
		testing.expectf(t, k.y1 - k.y0 == want.h, "%s: %d px tall, want %d", want.id, k.y1 - k.y0, want.h)
	}
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "left")).font_style, gler.Font_Style.Left)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "left")).oblique_angle, 14)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "right")).font_style, gler.Font_Style.Right)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "right")).oblique_angle, -14)
}

// A variable font without 'vmtx' has its vertical advance from its ascent
// plus descent at the instance ('MVAR' 'hasc' and 'hdsc' move them): two
// upright glyphs at 100px are 200 px tall at wght 400 (ascent 80, descent
// 20), and with the table 240 at wght 900 (90 + 30 each); without it 200.
@(test)
variable_font_vertical_advance_without_vmtx_follows_mvar :: proc(t: ^testing.T) {
	ui := gler.create({size = {800, 400}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	for w in ([2]u16{400, 900}) {
		testing.expect(t, gler.add_font(ui, "M", variable_font(mvar = true), w) == "")
		testing.expect(t, gler.add_font(ui, "N", variable_font(), w) == "")
	}
	gler.add_stylesheet(ui, "t.css", `
#root { align-items: start; flex-direction: row }
text { font-size: 100px; line-height: 100px; writing-mode: vertical-rl; text-orientation: upright }
.m { font-family: M }
.n { font-family: N }
.w900 { font-weight: 900 }
`)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "style errors: %v", gler.style_errors(ui))
	gler.mount(ui, gler.col(id = "root", children = {
		gler.text("\uE070\uE070", id = "m400", class = "m"),
		gler.text("\uE070\uE070", id = "m900", class = "m w900"),
		gler.text("\uE070\uE070", id = "n900", class = "n w900"),
	}))
	gler.update(ui)
	for want in ([?]struct {
		id: string,
		h:  f32,
	}{{"m400", 200}, {"m900", 240}, {"n900", 200}}) {
		got := gler.rect(ui, gler.find(ui, want.id)).h
		testing.expectf(t, abs(got - want.h) < 0.01, "%s: %v px tall, want %v", want.id, got, want.h)
	}
}

// A COLR version 1 glyph of a variable font follows the face's instance:
// its outline (gvar: 90 instead of 70 px tall at wght 900) and a
// PaintVarTranslate's deltas ('COLR' ItemVariationStore: dx +300 units, 30 px,
// at wght 900).
@(test)
colr_var_paints_and_outlines_follow_the_instance :: proc(t: ^testing.T) {
	ui := gler.create({size = {500, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	font := variable_font(colr = true)
	testing.expect(t, gler.add_font(ui, "V", font, 400) == "")
	testing.expect(t, gler.add_font(ui, "V", font, 900) == "")
	gler.add_stylesheet(ui, "t.css", `
#root { background: #ffffff }
text { position: absolute; top: 20px; font-family: V; font-size: 100px; line-height: 100px; color: #000000 }
#a { left: 20px }
#b { left: 200px; font-weight: 900 }
#c { left: 380px; font-variation-settings: "wght" 900 }
`)
	gler.mount(ui, gler.col(id = "root", children = {gler.text("\uE070", id = "a"), gler.text("\uE070", id = "b"), gler.text("\uE070", id = "c")}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	red :: proc(ui: ^gler.UI, c: ^raster.Canvas, id: string) -> (x0, y0, x1, y1: int) {
		r := gler.rect(ui, gler.find(ui, id))
		x0, y0, x1, y1 = 1 << 30, 1 << 30, -1, -1
		for y in 0 ..< c.h do for x in max(int(r.x) - 45, 0) ..< min(int(r.x) + 100, c.w) {
			if raster.pixel(c, x, y) != {255, 0, 0, 255} do continue
			x0, y0, x1, y1 = min(x0, x), min(y0, y), max(x1, x + 1), max(y1, y + 1)
		}
		return
	}
	ax0, ay0, ax1, ay1 := red(ui, &c, "a")
	testing.expectf(t, ax1 - ax0 == 50 && ay1 - ay0 == 70, "wght 400: %d × %d px of red", ax1 - ax0, ay1 - ay0)
	for id in ([?]string{"b", "c"}) {
		x0, y0, x1, y1 := red(ui, &c, id)
		r := gler.rect(ui, gler.find(ui, id))
		testing.expectf(t, x1 - x0 == 50 && y1 - y0 == 90, "%s: %d × %d px of red, want 50 × 90", id, x1 - x0, y1 - y0)
		// The square starts 5 px into the glyph, and 30 px further with the delta.
		testing.expectf(t, x0 - int(r.x) == 35, "%s: the square starts %d px right of the pen, want 35", id, x0 - int(r.x))
	}
	testing.expect_value(t, ax0 - int(gler.rect(ui, gler.find(ui, "a")).x), 5)
}

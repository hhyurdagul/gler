package skald_tests

import "core:fmt"
import "core:os"
import "core:sys/posix"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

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
variable_font :: proc(origin := 0, space := false, vmtx := false, vvar := false) -> []byte {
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
ink :: proc(ui: ^sk.UI, c: ^raster.Canvas, id: string) -> (k: Ink, r: sk.Rect) {
	r = sk.rect(ui, sk.find(ui, id))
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
variable_ui :: proc(t: ^testing.T) -> ^sk.UI {
	ui := sk.create({size = {500, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	font := variable_font()
	// One family, three instances of the same file (a variable face is
	// instanced at the weight and width it is registered with).
	testing.expect(t, sk.add_font(ui, "V", font, 400))
	testing.expect(t, sk.add_font(ui, "V", font, 650))
	testing.expect(t, sk.add_font(ui, "V", font, 900))
	testing.expect(t, sk.add_font(ui, "W", font, 400, false, 100))
	testing.expect(t, sk.add_font(ui, "W", font, 400, false, 125))
	sk.add_stylesheet(ui, "t.css", `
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
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "style errors: %v", sk.style_errors(ui))
	sk.mount(ui, sk.col(id = "root", children = {
		sk.text("\uE070", id = "w400", class = "v"),
		sk.text("\uE070", id = "w650", class = "v"),
		sk.text("\uE070", id = "w900", class = "v"),
		sk.text("\uE070", id = "s100", class = "w"),
		sk.text("\uE070", id = "s125", class = "w"),
	}))
	return ui
}

// The face for font-weight 400, 650 and 900 draws gvar's outline at its
// weight: the top moves by the wght tuple's deltas (through avar for 650),
// the advance by the phantom point's.
@(test)
variable_font_weight_follows_gvar_deltas :: proc(t: ^testing.T) {
	ui := variable_ui(t)
	defer sk.destroy(ui)
	c := sk.render(ui)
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
	ui := sk.create({size = {500, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer sk.destroy(ui)
	font := variable_font(space = true)
	testing.expect(t, sk.add_font(ui, "V", font, 400))
	testing.expect(t, sk.add_font(ui, "V", font, 900))
	sk.add_stylesheet(ui, "t.css", `
#root { align-items: start }
text { font-family: V; font-size: 100px; white-space: pre; tab-size: 1 }
#bold { font-weight: 900 }
`)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "style errors: %v", sk.style_errors(ui))
	sk.mount(ui, sk.col(id = "root", children = {sk.text("\t\uE070", id = "regular"), sk.text("\t\uE070", id = "bold")}))
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "regular")).w, 120)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "bold")).w, 140)
}

// An upright glyph of vertical text centers its advance at the face's
// instance on the line: at wght 900 the advance is 70 px (not 60), so the
// 50 px square, 5 px into it, sits 5 px further left than at 400.
@(test)
variable_font_upright_vertical_glyph_centers_its_varied_advance :: proc(t: ^testing.T) {
	ui := sk.create({size = {500, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer sk.destroy(ui)
	font := variable_font()
	testing.expect(t, sk.add_font(ui, "V", font, 400))
	testing.expect(t, sk.add_font(ui, "V", font, 900))
	sk.add_stylesheet(ui, "t.css", `
#root { background: #ffffff }
text { position: absolute; top: 40px; font-family: V; font-size: 100px; line-height: 100px; color: #000000; writing-mode: vertical-rl; text-orientation: upright }
#w400 { left: 20px }
#w900 { left: 250px; font-weight: 900 }
`)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "style errors: %v", sk.style_errors(ui))
	sk.mount(ui, sk.col(id = "root", children = {sk.text("\uE070", id = "w400"), sk.text("\uE070", id = "w900")}))
	c := sk.render(ui)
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
	path := fmt.tprintf("%s/skald-%d-weight-range.ttf", tmp, posix.getpid())
	testing.expect_value(t, os.write_entire_file(path, variable_font()), nil)
	defer os.remove(path)
	square := fmt.tprintf("%s/skald-%d-weight-range-square.ttf", tmp, posix.getpid())
	testing.expect_value(t, os.write_entire_file(square, synthetic_glyf_font(0xE001)), nil)
	defer os.remove(square)
	ui := sk.create({size = {500, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer sk.destroy(ui)
	sk.add_stylesheet(ui, "t.css", fmt.tprintf(`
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
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "style errors: %v", sk.style_errors(ui))
	sk.mount(ui, sk.col(id = "root", children = {
		sk.text("\uE070", id = "w300"),
		sk.text("\uE070", id = "w400"),
		sk.text("\uE070", id = "w650"),
		sk.text("\uE070", id = "w900"),
		sk.text("\uE070", id = "w1000"),
		sk.text("\uE001\uE070", id = "pieces"),
	}))
	sk.update(ui)
	for want in ([?]struct {
		id: string,
		w:  f32,
	}{{"w300", 60}, {"w400", 60}, {"w650", 62.5}, {"w900", 70}, {"w1000", 70}, {"pieces", 130}}) {
		got := sk.rect(ui, sk.find(ui, want.id)).w
		testing.expectf(t, got == want.w, "%s: %v px wide, want %v", want.id, got, want.w)
	}
}

// Every weight and width of a variable face's ranges asked for (as
// transitions ask) leaves room for fonts loaded later: instances are made
// per 10 of weight, past the instances' share of faces a style gets the
// nearest instance made, and a font added after 2,500 styles still loads
// and draws.
@(test)
variable_font_instances_leave_room_for_fonts :: proc(t: ^testing.T) {
	ui := sk.create({size = {500, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer sk.destroy(ui)
	tmp, _ := os.temp_directory(context.temp_allocator)
	path := fmt.tprintf("%s/skald-%d-instances.ttf", tmp, posix.getpid())
	testing.expect_value(t, os.write_entire_file(path, variable_font()), nil)
	defer os.remove(path)
	sk.add_stylesheet(ui, "t.css", fmt.tprintf(`@font-face {{ font-family: V; src: url(%s); font-weight: 400 900; font-stretch: 75%% 125%% }} #root {{ align-items: start }} #t {{ font-family: V; font-size: 100px }}`, path))
	root := sk.mount(ui, sk.col(id = "root", children = {sk.text("\uE070", id = "t")}))
	t_node := sk.find(ui, "t")
	for s in ([?]int{100, 80, 90, 110, 120}) do for w in 400 ..= 900 {
		sk.add_stylesheet(ui, "w.css", fmt.tprintf("#t {{ font-weight: %d; font-stretch: %d%% }}", w, s))
		sk.update(ui)
		got := sk.rect(ui, t_node).w
		testing.expectf(t, got >= 50 && got <= 90, "weight %d, stretch %d%%: %v px wide", w, s, got)
	}
	testing.expect(t, sk.add_font(ui, "Square", synthetic_glyf_font(0xE001)))
	sk.add_stylesheet(ui, "w.css", `#t { font-weight: 900 } #s { font-family: Square; font-size: 100px }`)
	sk.add(ui, root, sk.text("\uE001", id = "s"))
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, t_node).w, 70)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "s")).w, 60)
}

// The width axis moves P2 and the advance; P3, left out of the tuple, is
// inferred between its touched neighbours and moves with P2: a wider
// rectangle, not a skewed quadrilateral.
@(test)
variable_font_width_infers_untouched_points :: proc(t: ^testing.T) {
	ui := variable_ui(t)
	defer sk.destroy(ui)
	c := sk.render(ui)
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
	ui := sk.create({size = {500, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer sk.destroy(ui)
	testing.expect(t, sk.add_font(ui, "V", variable_font(), 900))
	testing.expect(t, sk.add_font(ui, "O", variable_font(100), 900))
	sk.add_stylesheet(ui, "t.css", `
#root { background: #ffffff }
text { position: absolute; top: 20px; left: 50px; font-size: 100px; line-height: 100px; color: #000000; font-weight: 900 }
#plain { font-family: V }
#moved { font-family: O; top: 190px }
`)
	sk.mount(ui, sk.col(id = "root", children = {sk.text("\uE070", id = "plain"), sk.text("\uE070", id = "moved")}))
	c := sk.render(ui)
	defer raster.destroy_canvas(&c)
	// The dark pixels' columns of the text box's rows (ink() looks only just
	// beside the box, which the shifted square leaves).
	columns :: proc(ui: ^sk.UI, c: ^raster.Canvas, id: string) -> (x0, x1: int, r: sk.Rect) {
		r = sk.rect(ui, sk.find(ui, id))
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
	ui := sk.create({size = {800, 400}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer sk.destroy(ui)
	for w in ([3]u16{400, 650, 900}) {
		testing.expect(t, sk.add_font(ui, "G", variable_font(vmtx = true), w))
		testing.expect(t, sk.add_font(ui, "V", variable_font(vmtx = true, vvar = true), w))
	}
	sk.add_stylesheet(ui, "t.css", `
#root { align-items: start; flex-direction: row }
text { font-size: 100px; line-height: 100px; writing-mode: vertical-rl; text-orientation: upright }
.g { font-family: G }
.v { font-family: V }
.w650 { font-weight: 650 }
.w900 { font-weight: 900 }
`)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "style errors: %v", sk.style_errors(ui))
	sk.mount(ui, sk.col(id = "root", children = {
		sk.text("\uE070\uE070", id = "g400", class = "g"),
		sk.text("\uE070\uE070", id = "g650", class = "g w650"),
		sk.text("\uE070\uE070", id = "g900", class = "g w900"),
		sk.text("\uE070\uE070", id = "v400", class = "v"),
		sk.text("\uE070\uE070", id = "v650", class = "v w650"),
		sk.text("\uE070\uE070", id = "v900", class = "v w900"),
	}))
	sk.update(ui)
	for want in ([?]struct {
		id: string,
		h:  f32,
	}{{"g400", 200}, {"g650", 210}, {"g900", 240}, {"v400", 200}, {"v650", 225}, {"v900", 300}}) {
		got := sk.rect(ui, sk.find(ui, want.id)).h
		testing.expectf(t, abs(got - want.h) < 0.01, "%s: %v px tall, want %v", want.id, got, want.h)
	}
}

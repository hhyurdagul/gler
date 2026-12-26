package gler_tests

import "core:testing"
import "../gler"
import raster "../gler/raster"

// Bidi (UAX #9): a right-to-left run shows reversed, so in left-to-right
// text ending with one the rightmost caret is the run's start (not the
// text's end); with direction: rtl the paragraph starts at the right.
// Carets do not depend on which font draws the Hebrew.
@(test)
bidi_carets_follow_visual_order :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start }
#ltr { width: 300px; font-size: 20px }
#rtl { width: 300px; font-size: 20px; direction: rtl }
`, {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.input("abc \u05D0\u05D1\u05D2", id = "ltr"),
		gler.input("\u05D0\u05D1\u05D2 abc", id = "rtl"),
	}))
	gler.update(ui)
	click :: proc(ui: ^gler.UI, id: string, x: f32) -> int {
		n := gler.find(ui, id)
		r := gler.rect(ui, n)
		gler.pointer_down(ui, {r.x + x, r.y + r.h / 2})
		gler.pointer_up(ui, {r.x + x, r.y + r.h / 2})
		_, caret := gler.selection(ui, n)
		return caret
	}
	// "abc " then the Hebrew reversed: right of everything is its start (byte 4).
	testing.expect_value(t, click(ui, "ltr", 290), 4)
	testing.expect_value(t, click(ui, "ltr", 2), 0)
	// Right to left: the paragraph's start is at the right end.
	testing.expect_value(t, click(ui, "rtl", 299), 0)
}

// direction: rtl lays a row out from the right and right-aligns start text.
@(test)
direction_rtl_mirrors_layout :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start }
#row { width: 300px; height: 20px; gap: 10px; direction: rtl }
.a { width: 50px; height: 10px }
.b { width: 70px; height: 10px }
#txt { width: 300px; font-size: 20px; color: #000000; direction: rtl }
`, {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.row(id = "row", children = {gler.col(id = "a", class = "a"), gler.col(id = "b", class = "b")}),
		gler.text("Hello", id = "txt"),
	}))
	gler.update(ui)
	row := gler.rect(ui, gler.find(ui, "row"))
	a, b := gler.rect(ui, gler.find(ui, "a")), gler.rect(ui, gler.find(ui, "b"))
	testing.expect_value(t, a.x + a.w, row.x + row.w) // the first item at the right
	testing.expect_value(t, b.x + b.w, a.x - 10)
	// The text sits at the right end of its box.
	txt := gler.rect(ui, gler.find(ui, "txt"))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	ink :: proc(c: ^raster.Canvas, x0, x1, y0, y1: int) -> bool {
		for y in y0 ..< y1 do for x in x0 ..< x1 do if raster.pixel(c, x, y).r < 128 do return true
		return false
	}
	y0, y1 := int(txt.y), int(txt.y + txt.h)
	testing.expect(t, ink(&c, int(txt.x + txt.w) - 30, int(txt.x + txt.w), y0, y1), "ink at the right end")
	testing.expect(t, !ink(&c, int(txt.x), int(txt.x) + 100, y0, y1), "no ink at the left")
}

// A directional mark at the end of a line is a strong character: the
// neutral before it is resolved between two right-to-left characters, not
// taken for a trailing neutral of the paragraph. "א!‏" shows "!" left of the
// letter, so the far left of the line is the end of the run.
@(test)
bidi_trailing_rlm_keeps_its_level :: proc(t: ^testing.T) {
	ui := new_ui(`#root { align-items: start } #a { width: 300px; font-size: 20px }`, {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.input("\u05D0!\u200F", id = "a")}))
	gler.update(ui)
	n := gler.find(ui, "a")
	r := gler.rect(ui, n)
	gler.pointer_down(ui, {r.x + 2, r.y + r.h / 2})
	gler.pointer_up(ui, {r.x + 2, r.y + r.h / 2})
	_, caret := gler.selection(ui, n)
	testing.expect_value(t, caret, len("\u05D0!\u200F"))
}

// Left and Right move the caret through the text, forward to the side the
// paragraph goes on to, as Chromium does: also through text of the other
// direction. Shift extends the same way (never back over what is selected);
// Left and Right collapse a selection to its end on that side; by word they go
// the way a step goes.
@(test)
bidi_arrows_move_in_the_paragraphs_direction :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start }
#ltr, #rtl { width: 300px; font-size: 20px }
#rtl { direction: rtl }
`, {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.input("abc \u05D0\u05D1\u05D2", id = "ltr"), // shows "abc גבא": the Hebrew from byte 4 at the right end
		gler.input("\u05D0\u05D1\u05D2 abc", id = "rtl"), // shows "abc גבא": the paragraph starts at the right
	}))
	gler.update(ui)
	presses :: proc(t: ^testing.T, ui: ^gler.UI, id: string, from: int, key: gler.Key, want: []int, mods := gler.Mods{}) {
		n := gler.find(ui, id)
		testing.expect(t, gler.focus(ui, n))
		gler.set_selection(ui, n, from, from)
		for w, k in want {
			gler.key_down(ui, key, mods)
			anchor, caret := gler.selection(ui, n)
			testing.expectf(t, caret == w, "%s: press %d of %v from %d: caret %d, want %d", id, k + 1, key, from, caret, w)
			testing.expect_value(t, anchor, from if .Shift in mods else caret)
		}
	}
	presses(t, ui, "ltr", 0, .Right, {1, 2, 3, 4, 6, 8, 10, 10})
	presses(t, ui, "ltr", 6, .Left, {4, 3, 2, 1, 0, 0})
	presses(t, ui, "ltr", 3, .Right, {4, 6, 8, 10}, {.Shift})
	// Right to left: the start is at the right end; Left reads on.
	presses(t, ui, "rtl", 0, .Right, {0})
	presses(t, ui, "rtl", 0, .Left, {2, 4, 6, 7, 8, 9, 10, 10})
	presses(t, ui, "rtl", 7, .Right, {6, 4, 2, 0, 0})

	rtl := gler.find(ui, "rtl")
	gler.set_selection(ui, rtl, 0, 6) // the Hebrew word: its start at the right
	gler.key_down(ui, .Left)
	anchor, caret := gler.selection(ui, rtl)
	testing.expect_value(t, caret, 6)
	testing.expect_value(t, anchor, 6)
	gler.set_selection(ui, rtl, 0, 6)
	gler.key_down(ui, .Right)
	_, caret = gler.selection(ui, rtl)
	testing.expect_value(t, caret, 0)

	ui.edit_system = .Linux
	presses(t, ui, "rtl", 0, .Left, {6, 10, 10}, {.Ctrl})
	presses(t, ui, "rtl", 10, .Right, {7, 0, 0}, {.Ctrl})
}

// The space a right-to-left line wraps at hangs at its left: the text starts
// at the right edge of its box on every line, not a space past it (in a
// textarea the first letter was cut).
@(test)
right_to_left_lines_start_at_the_edge :: proc(t: ^testing.T) {
	lines := "\u05D0\u05D1\u05D2 \u05D3\u05D4\u05D5 \u05D6\u05D7\u05D8 \u05D9\u05DB\u05DC \u05DE\u05E0\u05E1 "
	ui := new_ui(`#root { align-items: start } #t, #p, #a { width: 100px; font-size: 20px; direction: rtl; border: none; padding: 0 } #a { height: 100px }`, {400, 400})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.text(lines, id = "t"), gler.para(id = "p", children = {gler.span(lines)}), gler.textarea(lines, id = "a")}))
	gler.update(ui)
	for id in ([]string{"t", "p", "a"}) {
		n := gler.find(ui, id)
		r := gler.rect(ui, n)
		// A press a little inside the right edge is on the line's first letter.
		for y := r.y + 10; y < r.y + 40; y += 24 {
			at := gler.text_offset_at(ui, n, {r.x + r.w - 1, y})
			testing.expectf(t, at == 0 || lines[at - 1] == ' ', "%s: a line starts at the right edge: %d", id, at)
			before := gler.text_offset_at(ui, n, {r.x + r.w - 4, y})
			testing.expectf(t, before == at, "%s: with its letter whole: %d, %d", id, at, before)
		}
	}
}

// In a right-to-left textarea Left goes from a line's left end (its end in
// the text) on to the next line's right end (its start), Right back.
@(test)
bidi_arrows_cross_textarea_lines :: proc(t: ^testing.T) {
	ui := new_ui(`#root { align-items: start } #ta { width: 300px; height: 120px; font-size: 20px; direction: rtl }`, {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.textarea("\u05D0\u05D1\n\u05D2\u05D3", id = "ta")}))
	ta := gler.find(ui, "ta")
	testing.expect(t, gler.focus(ui, ta))
	gler.set_selection(ui, ta, 2, 2)
	want_left := []int{4, 5, 7, 9, 9}
	for w in want_left {
		gler.key_down(ui, .Left)
		_, caret := gler.selection(ui, ta)
		testing.expect_value(t, caret, w)
	}
	want_right := []int{7, 5, 4, 2, 0, 0}
	for w in want_right {
		gler.key_down(ui, .Right)
		_, caret := gler.selection(ui, ta)
		testing.expect_value(t, caret, w)
	}
}

// The caret's window x at byte `at` of input `id`'s text, as the IME is
// told it.
@(private = "file")
caret_x :: proc(ui: ^gler.UI, id: string, at: int) -> int {
	n := gler.find(ui, id)
	gler.focus(ui, n)
	gler.set_selection(ui, n, at, at)
	gler.update(ui)
	area, _ := gler.ime_area(ui)
	return int(area[0] + area[4])
}

@(private = "file")
dark_in :: proc(c: ^raster.Canvas, x0, x1, y0, y1: int) -> int {
	n := 0
	for y in y0 ..< y1 do for x in x0 ..< x1 do if raster.pixel(c, x, y).r < 128 do n += 1
	return n
}

// Numbers among right-to-left text resolve by UAX #9's weak and neutral
// rules, in either paragraph direction: digits read left to right, the
// spaces between a number and a right-to-left letter go with the letter
// (a trailing number sits left of the letter it follows), a terminator
// joins its number, a separator followed by a space does not, and
// brackets around left-to-right text after it stay with it. (Hebrew in
// Inter is a .notdef box: the carets show the order all the same.)
@(test)
bidi_numbers_and_neutrals_resolve_by_uax9 :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start }
.f { width: 300px; font-size: 20px }
.rtl { direction: rtl }
`, {400, 400})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.input("\u05D0 12", id = "trailing", class = "f"), // shows "12 א"
		gler.input("\u05D0 12 34 \u05D1", id = "two", class = "f rtl"), // "ב 34 12 א"
		gler.input("\u05D0 $12 \u05D1", id = "currency", class = "f rtl"), // "ב $12 א"
		gler.input("\u05D0 12, 34 \u05D1", id = "comma", class = "f rtl"), // "ב 34 ,12 א"
		gler.input("a (b) \u05D2", id = "brackets", class = "f rtl"), // "ג a (b)"
	}))
	gler.update(ui)
	x :: proc(ui: ^gler.UI, id: string, at: int) -> int {return caret_x(ui, id, at)}
	// "א 12" in a left-to-right paragraph: the number starts the line, the
	// letter's start (the paragraph's) is its right end.
	testing.expectf(t, x(ui, "trailing", 3) < x(ui, "trailing", 4) && x(ui, "trailing", 4) < x(ui, "trailing", 2), "12 left of the letter: %d %d %d", x(ui, "trailing", 3), x(ui, "trailing", 4), x(ui, "trailing", 2))
	testing.expectf(t, x(ui, "trailing", 0) > x(ui, "trailing", 5), "the letter at the right: %d vs %d", x(ui, "trailing", 0), x(ui, "trailing", 5))
	// Two numbers: each left to right, the second left of the first.
	testing.expectf(t, x(ui, "two", 3) < x(ui, "two", 4) && x(ui, "two", 6) < x(ui, "two", 7), "digits left to right")
	testing.expectf(t, x(ui, "two", 7) < x(ui, "two", 3), "34 left of 12: %d vs %d", x(ui, "two", 7), x(ui, "two", 3))
	// "$12": the dollar before its digits.
	testing.expectf(t, x(ui, "currency", 3) < x(ui, "currency", 4) && x(ui, "currency", 4) < x(ui, "currency", 5), "$ then 12: %d %d %d", x(ui, "currency", 3), x(ui, "currency", 4), x(ui, "currency", 5))
	// "12, 34": the comma before a space is neutral, the numbers apart.
	testing.expectf(t, x(ui, "comma", 9) < x(ui, "comma", 3), "34 left of 12: %d vs %d", x(ui, "comma", 9), x(ui, "comma", 3))
	// "a (b)" left to right, the brackets with it; the letter at the left.
	for at in 0 ..< 4 do testing.expectf(t, x(ui, "brackets", at) < x(ui, "brackets", at + 1), "a (b) left to right at %d", at)
	testing.expectf(t, x(ui, "brackets", 8) < x(ui, "brackets", 0), "ג left of a")
}

// The glyphs of a number between right-to-left letters show in its order,
// though the face shaped Hebrew first (kb_text_shape's config cache gave
// the digits the Hebrew shaper and its direction before
// nix/kbts-config-script.patch): "12", the 2's bar on the baseline right of
// the 1's stem.
@(test)
bidi_number_glyphs_follow_their_carets :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start; background: #ffffff }
#n { width: 300px; font-size: 40px; color: #000000; background: #ffffff; direction: rtl; padding: 0 }
`, {400, 200})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.input("\u05D0 12 \u05D1", id = "n")}))
	gler.update(ui)
	// Right to left, byte 2's caret is the right side of the space after
	// (right of) the number.
	one, two, end := caret_x(ui, "n", 3), caret_x(ui, "n", 4), caret_x(ui, "n", 2)
	gler.blur(ui)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	testing.expectf(t, one < two && two < end, "carets of 12: %d %d %d", one, two, end)
	r := gler.rect(ui, gler.find(ui, "n"))
	bottom := -1
	for y in int(r.y) ..< int(r.y + r.h) do if dark_in(&c, one, end, y, y + 1) > 0 do bottom = y
	testing.expectf(t, bottom >= 0 && dark_in(&c, two, end, bottom, bottom + 1) > 2 * dark_in(&c, one, two, bottom, bottom + 1), "the 2 right of the 1: bottom row %d", bottom)
}

// A font of a base "=" (glyph 1, the square of fallback_test.odin's fonts:
// x 50..550, y 0..700, advance 600) and a combining acute U+0301 (glyph 2,
// x 0..200, y 800..1000, no advance) its 'mark' feature attaches at the
// base's (300, 700) by its own (100, 800): over the base, x 250..450.
@(private = "file")
mark_font :: proc() -> []byte {
	b16 :: proc(b: ^[dynamic]byte, values: ..int) {
		for v in values do synthetic_put16(b, v)
	}
	cmap := synthetic_buf(64)
	b16(&cmap, 0, 1, 3, 1)
	synthetic_put32(&cmap, 12)
	// Format 4: '=' -> 1, U+0301 -> 2, and the closing 0xFFFF.
	b16(&cmap, 4, 16 + 8 * 3, 0, 6, 0, 0, 0)
	b16(&cmap, 0x3D, 0x301, 0xFFFF, 0) // endCode, reservedPad
	b16(&cmap, 0x3D, 0x301, 0xFFFF) // startCode
	b16(&cmap, (1 - 0x3D) & 0xFFFF, (2 - 0x301) & 0xFFFF, 1) // idDelta
	b16(&cmap, 0, 0, 0) // idRangeOffset
	hhea := synthetic_buf(36)
	synthetic_put32(&hhea, 0x00010000)
	b16(&hhea, 800, (-200) & 0xFFFF, 0, 600, 0, 0, 600, 1, 0, 0, 0, 0, 0, 0, 0, 3) // ...numberOfHMetrics 3
	hmtx := synthetic_buf(12)
	b16(&hmtx, 600, 0, 600, 50, 0, 0)
	maxp := synthetic_buf(32)
	synthetic_put32(&maxp, 0x00010000)
	b16(&maxp, 3, 4, 1, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0)
	glyf := synthetic_buf(72)
	square :: proc(g: ^[dynamic]byte, x0, y0, x1, y1: int) {
		b16(g, 1, x0, y0, x1, y1, 3, 0) // one contour, its bounds, its last point, no instructions
		append(g, 1, 1, 1, 1) // on curve, 16-bit coordinates
		b16(g, x0, 0, x1 - x0, 0)
		b16(g, y0, y1 - y0, 0, y0 - y1)
		for len(g) % 4 != 0 do append(g, 0)
	}
	square(&glyf, 50, 0, 550, 700)
	first := len(glyf)
	square(&glyf, 0, 800, 200, 1000)
	loca := synthetic_buf(8)
	b16(&loca, 0, 0, first / 2, len(glyf) / 2)
	gdef := synthetic_buf(22)
	b16(&gdef, 1, 0, 12, 0, 0, 0) // version 1.0, GlyphClassDef at 12
	b16(&gdef, 1, 1, 2, 1, 3) // ClassDef format 1 from glyph 1: base, mark
	gpos := synthetic_buf(102)
	b16(&gpos, 1, 0, 10, 30, 44) // version 1.0; scripts, features and lookups at 10, 30, 44
	b16(&gpos, 1)
	append(&gpos, 'D', 'F', 'L', 'T')
	b16(&gpos, 8, 4, 0) // Script: default LangSys 4 on
	b16(&gpos, 0, 0xFFFF, 1, 0) // LangSys: feature 0
	b16(&gpos, 1)
	append(&gpos, 'm', 'a', 'r', 'k')
	b16(&gpos, 8, 0, 1, 0) // Feature: lookup 0
	b16(&gpos, 1, 4) // LookupList: lookup at 4
	b16(&gpos, 4, 0, 1, 8) // Lookup: mark-to-base, subtable 8 on
	b16(&gpos, 1, 12, 18, 1, 24, 36) // MarkBasePosFormat1: coverages, one class, arrays
	b16(&gpos, 1, 1, 2) // mark coverage: glyph 2
	b16(&gpos, 1, 1, 1) // base coverage: glyph 1
	b16(&gpos, 1, 0, 6, 1, 100, 800) // MarkArray: class 0, its anchor
	b16(&gpos, 1, 4, 1, 300, 700) // BaseArray: the base's anchor
	assert(len(gpos) == 102)
	return synthetic_glyf_font_with(0x3D, {"cmap", "hhea", "hmtx", "maxp", "glyf", "loca", "GDEF", "GPOS"}, {cmap[:], hhea[:], hmtx[:], maxp[:], glyf[:], loca[:], gdef[:], gpos[:]})
}

// Neutrals between right-to-left letters show right to left, a mark on
// one where the font attaches it. A piece of neutrals alone (here in a face
// of its own) shows right to left too (kb_text_shape laid it out left to
// right before nix/kbts-start-direction.patch), each base and its marks
// kept as shaped. "=", then
// "=" with its acute: the acute over the left cell (that cell's ink 36 px
// tall, base and mark; the right one's 28, its base), none over the space
// left of it.
@(test)
bidi_marks_stay_on_their_bases :: proc(t: ^testing.T) {
	ui := gler.create({size = {400, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	testing.expect(t, gler.add_font(ui, "Mk", mark_font()) == "")
	gler.add_stylesheet(ui, "t.css", `
#root { align-items: start; background: #ffffff }
#m { width: 300px; font-size: 40px; color: #000000; background: #ffffff; direction: rtl; padding: 0; font-family: Mk, Inter }
`)
	gler.mount(ui, gler.col(id = "root", children = {gler.input("\u05D0 ==\u0301 \u05D1", id = "m")})) // א 0..2, space 2, "=" 3, "=" 4 and its acute 5..7, space 7, ב 8..10
	gler.update(ui)
	space_left, marked_left, between, plain_right := caret_x(ui, "m", 8), caret_x(ui, "m", 7), caret_x(ui, "m", 4), caret_x(ui, "m", 3)
	gler.blur(ui)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	r := gler.rect(ui, gler.find(ui, "m"))
	testing.expectf(t, space_left < marked_left && between - marked_left == 24 && plain_right - between == 24, "ב, space, =́, = from the left: %d %d %d %d", space_left, marked_left, between, plain_right)
	testing.expectf(t, dark_in(&c, space_left + 1, marked_left - 1, int(r.y), int(r.y + r.h)) == 0, "no ink over the space at %d..%d", space_left, marked_left)
	rows :: proc(c: ^raster.Canvas, x0, x1: int, r: gler.Rect) -> int {
		top, bottom := -1, -1
		for y in int(r.y) ..< int(r.y + r.h) do if dark_in(c, x0, x1, y, y + 1) > 0 {
			if top < 0 do top = y
			bottom = y
		}
		return bottom - top + 1 if top >= 0 else 0
	}
	testing.expectf(t, rows(&c, marked_left, between, r) >= 35, "base and acute in the left cell: %d rows", rows(&c, marked_left, between, r))
	testing.expectf(t, rows(&c, between, plain_right, r) <= 29, "the base alone in the right cell: %d rows", rows(&c, between, plain_right, r))
}

// A font of two bars: "(" (glyph 1, x 50..150) and ")" (glyph 2, x
// 450..550), each y 0..700 of a 600 advance.
@(private = "file")
bracket_font :: proc() -> []byte {
	b16 :: proc(b: ^[dynamic]byte, values: ..int) {
		for v in values do synthetic_put16(b, v)
	}
	cmap := synthetic_buf(48)
	b16(&cmap, 0, 1, 3, 1)
	synthetic_put32(&cmap, 12)
	b16(&cmap, 4, 16 + 8 * 2, 0, 4, 0, 0, 0) // format 4, two segments
	b16(&cmap, 0x29, 0xFFFF, 0) // endCode, reservedPad
	b16(&cmap, 0x28, 0xFFFF) // startCode
	b16(&cmap, (1 - 0x28) & 0xFFFF, 1) // idDelta: "(" to 1, ")" to 2
	b16(&cmap, 0, 0) // idRangeOffset
	hhea := synthetic_buf(36)
	synthetic_put32(&hhea, 0x00010000)
	b16(&hhea, 800, (-200) & 0xFFFF, 0, 600, 0, 0, 600, 1, 0, 0, 0, 0, 0, 0, 0, 3) // ...numberOfHMetrics 3
	hmtx := synthetic_buf(12)
	b16(&hmtx, 600, 0, 600, 50, 600, 450)
	maxp := synthetic_buf(32)
	synthetic_put32(&maxp, 0x00010000)
	b16(&maxp, 3, 4, 1, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0)
	glyf := synthetic_buf(72)
	bar :: proc(g: ^[dynamic]byte, x0, x1: int) {
		b16(g, 1, x0, 0, x1, 700, 3, 0) // one contour, its bounds, its last point, no instructions
		append(g, 1, 1, 1, 1) // on curve, 16-bit coordinates
		b16(g, x0, 0, x1 - x0, 0)
		b16(g, 0, 700, 0, -700)
	}
	bar(&glyf, 50, 150)
	first := len(glyf)
	bar(&glyf, 450, 550)
	loca := synthetic_buf(8)
	b16(&loca, 0, 0, first / 2, len(glyf) / 2)
	return synthetic_glyf_font_with(0x28, {"cmap", "hhea", "hmtx", "maxp", "glyf", "loca"}, {cmap[:], hhea[:], hmtx[:], maxp[:], glyf[:], loca[:]})
}

// A piece of neutrals alone in a right-to-left paragraph (here a bracket in
// a face of its own, the letters in another) is shaped right to left, its
// bracket mirrored as browsers show it (UAX #9 L4): "א(ב" shows "(" as the
// ")" glyph, the bar at the right of its 24 px cell (x 18..22), opening
// toward the ב on its left.
@(test)
bidi_neutral_piece_mirrors_right_to_left :: proc(t: ^testing.T) {
	ui := gler.create({size = {400, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	testing.expect(t, gler.add_font(ui, "Br", bracket_font()) == "")
	testing.expect(t, gler.add_font(ui, "Sq", hebrew_square_font(false)) == "")
	gler.add_stylesheet(ui, "t.css", `
#root { align-items: start; background: #ffffff }
#b { width: 300px; font-size: 40px; color: #000000; background: #ffffff; direction: rtl; padding: 0; font-family: Sq, Br }
`)
	gler.mount(ui, gler.col(id = "root", children = {gler.input("\u05D0(\u05D1", id = "b")})) // א 0..2, "(" 2, ב 3..5
	gler.update(ui)
	left, right := caret_x(ui, "b", 3), caret_x(ui, "b", 2)
	gler.blur(ui)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	r := gler.rect(ui, gler.find(ui, "b"))
	testing.expectf(t, right - left == 24, "the bracket's cell: %d..%d", left, right)
	testing.expectf(t, dark_in(&c, left, left + 12, int(r.y), int(r.y + r.h)) == 0, "no ink in the left half of %d..%d", left, right)
	testing.expectf(t, dark_in(&c, left + 12, right, int(r.y), int(r.y + r.h)) > 0, "the mirrored bar in the right half of %d..%d", left, right)
}

// A font whose Hebrew alef and bet (U+05D0, U+05D1) are both the square of
// fallback_test.odin's fonts (glyph 1: x 50..550 of its 600 advance); with
// `ligature`, its required ligature ('rlig') makes the two one square.
@(private = "file")
hebrew_square_font :: proc(ligature: bool) -> []byte {
	b16 :: proc(b: ^[dynamic]byte, values: ..int) {
		for v in values do synthetic_put16(b, v)
	}
	cmap := synthetic_buf(64)
	b16(&cmap, 0, 1, 3, 1)
	synthetic_put32(&cmap, 12)
	b16(&cmap, 4, 16 + 8 * 3, 0, 6, 0, 0, 0) // format 4, three segments
	b16(&cmap, 0x5D0, 0x5D1, 0xFFFF, 0) // endCode, reservedPad
	b16(&cmap, 0x5D0, 0x5D1, 0xFFFF) // startCode
	b16(&cmap, (1 - 0x5D0) & 0xFFFF, (1 - 0x5D1) & 0xFFFF, 1) // idDelta: both to glyph 1
	b16(&cmap, 0, 0, 0) // idRangeOffset
	if !ligature do return synthetic_glyf_font_with(0x5D0, {"cmap"}, {cmap[:]})
	g := synthetic_buf(80)
	b16(&g, 1, 0, 10, 30, 44) // version 1.0; scripts, features and lookups at 10, 30, 44
	b16(&g, 1)
	append(&g, 'D', 'F', 'L', 'T')
	b16(&g, 8, 4, 0) // Script: default LangSys 4 on
	b16(&g, 0, 0xFFFF, 1, 0) // LangSys: feature 0
	b16(&g, 1)
	append(&g, 'r', 'l', 'i', 'g')
	b16(&g, 8, 0, 1, 0) // Feature: lookup 0
	b16(&g, 1, 4) // LookupList: lookup at 4
	b16(&g, 4, 0, 1, 8) // Lookup: ligature substitution, subtable 8 on
	b16(&g, 1, 8, 1, 14) // LigatureSubstFormat1: coverage at 8, one set at 14
	b16(&g, 1, 1, 1) // Coverage: glyph 1
	b16(&g, 1, 4) // LigatureSet: one ligature at 4
	b16(&g, 1, 2, 1) // Ligature: glyph 1 from 1 + 1
	assert(len(g) == 80)
	return synthetic_glyf_font_with(0x5D0, {"cmap", "GSUB"}, {cmap[:], g[:]})
}

// letter-spacing goes after every grapheme, so right to left on its left:
// a glyph has its own spacing (all of a ligature's graphemes') and that of
// what follows it on its left, the paragraph's start at the right edge as
// its caret is. "אב" in 24 px squares with 10px letter-spacing,
// right-aligned: as two squares, [10][ב][10][א]; as one ligature, [20][אב].
@(test)
bidi_rtl_letter_spacing_on_the_left :: proc(t: ^testing.T) {
	ui := gler.create({size = {400, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	testing.expect(t, gler.add_font(ui, "Sq", hebrew_square_font(false)) == "")
	testing.expect(t, gler.add_font(ui, "Lig", hebrew_square_font(true)) == "")
	gler.add_stylesheet(ui, "t.css", `
#root { align-items: start; background: #ffffff }
.t { width: 300px; font-size: 40px; color: #000000; direction: rtl; letter-spacing: 10px }
#s { font-family: Sq }
#l { font-family: Lig }
`)
	gler.mount(ui, gler.col(id = "root", children = {gler.text("\u05D0\u05D1", id = "s", class = "t"), gler.text("\u05D0\u05D1", id = "l", class = "t")}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	ink :: proc(c: ^raster.Canvas, r: gler.Rect) -> (x0, x1: int) {
		x0, x1 = -1, -1
		for x in int(r.x) ..< int(r.x + r.w) do if dark_in(c, x, x + 1, int(r.y), int(r.y + r.h)) > 0 {
			if x0 < 0 do x0 = x
			x1 = x
		}
		return
	}
	s, l := gler.rect(ui, gler.find(ui, "s")), gler.rect(ui, gler.find(ui, "l"))
	// The squares' ink is 2..22 px of their 24.
	sx0, sx1 := ink(&c, s)
	right := int(s.x + s.w)
	testing.expectf(t, abs(sx1 - (right - 3)) <= 1 && abs(sx0 - (right - 56)) <= 1, "two squares: ink %d..%d, box to %d", sx0, sx1, right)
	lx0, lx1 := ink(&c, l)
	testing.expectf(t, lx0 >= 0 && lx1 - lx0 <= 21, "one square (the ligature): ink %d..%d", lx0, lx1)
	testing.expectf(t, abs(lx1 - (right - 3)) <= 1, "the ligature at the right edge %d: ink to %d", right, lx1)
}

// Explicit controls take effect: a right-to-left override shows Latin
// letters right to left (each caret further left the further in the text),
// a left-to-right isolate keeps a number with its Latin text in a
// right-to-left paragraph (its carets left to right), and the text after a
// PDF or PDI shows as before.
@(test)
bidi_explicit_overrides_and_isolates :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start }
input { width: 300px; font-size: 20px }
#rtl { direction: rtl }
`, {400, 300})
	defer gler.destroy(ui)
	// a b RLO c d PDF e f: bytes a0 b1 RLO2-4 c5 d6 PDF7-9 e10 f11.
	gler.mount(ui, gler.col(id = "root", children = {
		gler.input("ab\u202Ecd\u202Cef", id = "rlo"),
		gler.input("ab\u2067cd\u2069ef", id = "rli"),
		gler.input("\u05D0 \u2066ab 12\u2069", id = "rtl"),
	}))
	gler.update(ui)
	x :: proc(ui: ^gler.UI, id: string, at: int) -> int {return caret_x(ui, id, at)}
	// Overridden: c shows right of d; a, b, e, f in order around them.
	testing.expectf(t, x(ui, "rlo", 6) < x(ui, "rlo", 5), "c then d right to left: %d %d", x(ui, "rlo", 5), x(ui, "rlo", 6))
	testing.expectf(t, x(ui, "rlo", 0) < x(ui, "rlo", 1) && x(ui, "rlo", 10) < x(ui, "rlo", 11), "a b and e f left to right")
	testing.expectf(t, x(ui, "rlo", 1) < x(ui, "rlo", 6) && x(ui, "rlo", 6) < x(ui, "rlo", 11), "the override's run between them")
	// An RLI holding Latin text alone: still left to right inside.
	testing.expectf(t, x(ui, "rli", 5) < x(ui, "rli", 6), "Latin in an RLI: %d %d", x(ui, "rli", 5), x(ui, "rli", 6))
	// Right-to-left paragraph: the LRI's "ab 12" reads left to right, left
	// of the Hebrew letter. Bytes: alef 0-1, space 2, LRI 3-5, a6 b7 space8
	// 1 9 2 10, PDI 11-13.
	testing.expectf(t, x(ui, "rtl", 6) < x(ui, "rtl", 7) && x(ui, "rtl", 9) < x(ui, "rtl", 10), "isolated text left to right")
	testing.expectf(t, x(ui, "rtl", 10) < x(ui, "rtl", 1), "the isolate left of the alef")
}

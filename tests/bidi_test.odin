package skald_tests

import "core:testing"
import sk "../skald"
import raster "../skald/raster"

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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.input("abc \u05D0\u05D1\u05D2", id = "ltr"),
		sk.input("\u05D0\u05D1\u05D2 abc", id = "rtl"),
	}))
	sk.update(ui)
	click :: proc(ui: ^sk.UI, id: string, x: f32) -> int {
		n := sk.find(ui, id)
		r := sk.rect(ui, n)
		sk.pointer_down(ui, {r.x + x, r.y + r.h / 2})
		sk.pointer_up(ui, {r.x + x, r.y + r.h / 2})
		caret, _ := sk.selection(ui, n)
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.row(id = "row", children = {sk.col(id = "a", class = "a"), sk.col(id = "b", class = "b")}),
		sk.text("Hello", id = "txt"),
	}))
	sk.update(ui)
	row := sk.rect(ui, sk.find(ui, "row"))
	a, b := sk.rect(ui, sk.find(ui, "a")), sk.rect(ui, sk.find(ui, "b"))
	testing.expect_value(t, a.x + a.w, row.x + row.w) // the first item at the right
	testing.expect_value(t, b.x + b.w, a.x - 10)
	// The text sits at the right end of its box.
	txt := sk.rect(ui, sk.find(ui, "txt"))
	c := sk.render(ui)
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.input("\u05D0!\u200F", id = "a")}))
	sk.update(ui)
	n := sk.find(ui, "a")
	r := sk.rect(ui, n)
	sk.pointer_down(ui, {r.x + 2, r.y + r.h / 2})
	sk.pointer_up(ui, {r.x + 2, r.y + r.h / 2})
	caret, _ := sk.selection(ui, n)
	testing.expect_value(t, caret, len("\u05D0!\u200F"))
}

// Left and Right move the caret the way they point on screen, as browsers
// do on Linux and Windows: through a right-to-left run backwards in the
// text, Right from its left end in left-to-right text, Left from the start
// in right-to-left text. Shift extends the same way; Left and Right
// collapse a selection to its end on that side; by word they go the way a
// step goes.
@(test)
bidi_arrows_move_visually :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start }
#ltr, #rtl { width: 300px; font-size: 20px }
#rtl { direction: rtl }
`, {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.input("abc \u05D0\u05D1\u05D2", id = "ltr"), // shows "abc גבא": the Hebrew from byte 4 at the right end
		sk.input("\u05D0\u05D1\u05D2 abc", id = "rtl"), // shows "abc גבא": the paragraph starts at the right
	}))
	sk.update(ui)
	presses :: proc(t: ^testing.T, ui: ^sk.UI, id: string, from: int, key: sk.Key, want: []int, mods := sk.Mods{}) {
		n := sk.find(ui, id)
		testing.expect(t, sk.focus(ui, n))
		sk.set_selection(ui, n, from, from)
		for w, k in want {
			sk.key_down(ui, key, mods)
			caret, anchor := sk.selection(ui, n)
			testing.expectf(t, caret == w, "%s: press %d of %v from %d: caret %d, want %d", id, k + 1, key, from, caret, w)
			testing.expect_value(t, anchor, from if .Shift in mods else caret)
		}
	}
	// Left to right: after "abc", Right goes to the run's left end (the
	// text's end), then through it backwards to its start at the far right.
	presses(t, ui, "ltr", 0, .Right, {1, 2, 3, 10, 8, 6, 4, 4})
	presses(t, ui, "ltr", 4, .Left, {6, 8, 10, 3, 2, 1, 0, 0})
	presses(t, ui, "ltr", 3, .Right, {10, 8}, {.Shift})
	// Right to left: the start is at the right end; Left reads on.
	presses(t, ui, "rtl", 0, .Right, {0})
	presses(t, ui, "rtl", 0, .Left, {2, 4, 6, 10, 9, 8, 7, 7})
	presses(t, ui, "rtl", 7, .Right, {8, 9, 10, 6, 4, 2, 0})

	rtl := sk.find(ui, "rtl")
	sk.set_selection(ui, rtl, 0, 6) // the Hebrew word: its start at the right
	sk.key_down(ui, .Left)
	caret, anchor := sk.selection(ui, rtl)
	testing.expect_value(t, caret, 6)
	testing.expect_value(t, anchor, 6)
	sk.set_selection(ui, rtl, 0, 6)
	sk.key_down(ui, .Right)
	caret, _ = sk.selection(ui, rtl)
	testing.expect_value(t, caret, 0)

	word := sk.Mods{.Alt} when ODIN_OS == .Darwin else sk.Mods{.Ctrl}
	presses(t, ui, "rtl", 0, .Left, {6, 7, 7}, word)
	presses(t, ui, "rtl", 7, .Right, {10, 0, 0}, word)
}

// In a right-to-left textarea Left goes from a line's left end (its end in
// the text) on to the next line's right end (its start), Right back.
@(test)
bidi_arrows_cross_textarea_lines :: proc(t: ^testing.T) {
	ui := new_ui(`#root { align-items: start } #ta { width: 300px; height: 120px; font-size: 20px; direction: rtl }`, {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.textarea("\u05D0\u05D1\n\u05D2\u05D3", id = "ta")}))
	ta := sk.find(ui, "ta")
	testing.expect(t, sk.focus(ui, ta))
	sk.set_selection(ui, ta, 2, 2)
	want_left := []int{4, 5, 7, 9, 9}
	for w in want_left {
		sk.key_down(ui, .Left)
		caret, _ := sk.selection(ui, ta)
		testing.expect_value(t, caret, w)
	}
	want_right := []int{7, 5, 4, 2, 0, 0}
	for w in want_right {
		sk.key_down(ui, .Right)
		caret, _ := sk.selection(ui, ta)
		testing.expect_value(t, caret, w)
	}
}

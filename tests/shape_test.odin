package gler_tests

import "core:testing"
import "../gler"
import raster "../gler/raster"

// e + U+0301 (2 bytes), x, 👍 + skin tone (8 bytes), !
@(private = "file")
CLUSTERS :: "e\u0301x\U0001F44D\U0001F3FD!"

@(test)
shape_carets_step_by_grapheme :: proc(t: ^testing.T) {
	ui := new_ui(``, {400, 100})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.input(value = CLUSTERS, id = "f")}))
	f := gler.find(ui, "f")
	gler.focus(ui, f)
	gler.key_down(ui, .Home)
	stops := [?]int{3, 4, 12, 13}
	for want in stops {
		gler.key_down(ui, .Right)
		_, caret := gler.selection(ui, f)
		testing.expect_value(t, caret, want)
	}
	// Backspace removes the whole emoji with its modifier, then the x.
	gler.key_down(ui, .Left)
	gler.key_down(ui, .Backspace)
	testing.expect_value(t, gler.get_text(ui, f), "e\u0301x!")
	gler.key_down(ui, .Backspace)
	gler.key_down(ui, .Backspace) // the accent alone
	testing.expect_value(t, gler.get_text(ui, f), "e!")

	// A click never lands inside a cluster.
	gler.set_text(ui, f, CLUSTERS)
	gler.update(ui)
	r := gler.rect(ui, f)
	for dx in 0 ..< 60 {
		gler.pointer_down(ui, {r.x + 8 + f32(dx), r.y + r.h / 2})
		gler.pointer_up(ui, {r.x + 8 + f32(dx), r.y + r.h / 2})
		_, caret := gler.selection(ui, f)
		testing.expectf(t, caret == 0 || caret == 3 || caret == 4 || caret == 12 || caret == 13, "click at +%d put the caret at %d", dx, caret)
	}
}

// The font's own tables place marks and kern pairs: a decomposed é draws
// exactly like the precomposed one, and AV is kerned.
@(test)
shape_marks_and_kerning :: proc(t: ^testing.T) {
	ui := new_ui(`#root { align-items: flex-start } text { font-size: 40px }`, {300, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.text("e\u0301", id = "decomposed"),
		gler.text("\u00e9", id = "precomposed"),
		gler.text("AV", id = "av"),
		gler.text("A", id = "a"),
		gler.text("V", id = "v"),
	}))
	gler.update(ui)
	d, p := gler.rect(ui, gler.find(ui, "decomposed")), gler.rect(ui, gler.find(ui, "precomposed"))
	testing.expect_value(t, d.w, p.w)
	canvas := gler.render(ui)
	defer raster.destroy_canvas(&canvas)
	diff := 0
	for y in 0 ..< int(d.h) do for x in 0 ..< int(d.w) {
		if raster.pixel(&canvas, int(d.x) + x, int(d.y) + y) != raster.pixel(&canvas, int(p.x) + x, int(p.y) + y) do diff += 1
	}
	testing.expect_value(t, diff, 0)
	av := gler.rect(ui, gler.find(ui, "av")).w
	testing.expect(t, av < gler.rect(ui, gler.find(ui, "a")).w + gler.rect(ui, gler.find(ui, "v")).w - 1)
}

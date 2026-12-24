package skald_tests

import "core:testing"
import sk "../skald"
import raster "../skald/raster"

// e + U+0301 (2 bytes), x, 👍 + skin tone (8 bytes), !
@(private = "file")
CLUSTERS :: "e\u0301x\U0001F44D\U0001F3FD!"

@(test)
shape_carets_step_by_grapheme :: proc(t: ^testing.T) {
	ui := new_ui(``, {400, 100})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.input(value = CLUSTERS, id = "f")}))
	f := sk.find(ui, "f")
	sk.focus(ui, f)
	sk.key_down(ui, .Home)
	stops := [?]int{3, 4, 12, 13}
	for want in stops {
		sk.key_down(ui, .Right)
		_, caret := sk.selection(ui, f)
		testing.expect_value(t, caret, want)
	}
	// Backspace removes the whole emoji with its modifier, then the x.
	sk.key_down(ui, .Left)
	sk.key_down(ui, .Backspace)
	testing.expect_value(t, sk.get_text(ui, f), "e\u0301x!")
	sk.key_down(ui, .Backspace)
	sk.key_down(ui, .Backspace)
	testing.expect_value(t, sk.get_text(ui, f), "!")

	// A click never lands inside a cluster.
	sk.set_text(ui, f, CLUSTERS)
	sk.update(ui)
	r := sk.rect(ui, f)
	for dx in 0 ..< 60 {
		sk.pointer_down(ui, {r.x + 8 + f32(dx), r.y + r.h / 2})
		sk.pointer_up(ui, {r.x + 8 + f32(dx), r.y + r.h / 2})
		_, caret := sk.selection(ui, f)
		testing.expectf(t, caret == 0 || caret == 3 || caret == 4 || caret == 12 || caret == 13, "click at +%d put the caret at %d", dx, caret)
	}
}

// The font's own tables place marks and kern pairs: a decomposed é draws
// exactly like the precomposed one, and AV is kerned.
@(test)
shape_marks_and_kerning :: proc(t: ^testing.T) {
	ui := new_ui(`#root { align-items: flex-start } text { font-size: 40px }`, {300, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.text("e\u0301", id = "decomposed"),
		sk.text("\u00e9", id = "precomposed"),
		sk.text("AV", id = "av"),
		sk.text("A", id = "a"),
		sk.text("V", id = "v"),
	}))
	sk.update(ui)
	d, p := sk.rect(ui, sk.find(ui, "decomposed")), sk.rect(ui, sk.find(ui, "precomposed"))
	testing.expect_value(t, d.w, p.w)
	canvas := sk.render(ui)
	defer raster.destroy_canvas(&canvas)
	diff := 0
	for y in 0 ..< int(d.h) do for x in 0 ..< int(d.w) {
		if raster.pixel(&canvas, int(d.x) + x, int(d.y) + y) != raster.pixel(&canvas, int(p.x) + x, int(p.y) + y) do diff += 1
	}
	testing.expect_value(t, diff, 0)
	av := sk.rect(ui, sk.find(ui, "av")).w
	testing.expect(t, av < sk.rect(ui, sk.find(ui, "a")).w + sk.rect(ui, sk.find(ui, "v")).w - 1)
}

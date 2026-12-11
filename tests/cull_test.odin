package skald_tests

import "core:testing"
import sk "../skald"
import raster "../skald/raster"

// Paint skips subtrees that cannot show, but never one that can: a row cut
// by its scroll container's edge, text overflowing its box, an outline
// outside its box.
@(test)
cull_keeps_everything_visible :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { padding: 20px; gap: 20px; align-items: flex-start }
#list { height: 50px; width: 100px; overflow: auto }
.row { height: 20px; flex-shrink: 0; background: #ff0000 }
#narrow { width: 10px; color: #0000ff; font-size: 20px; white-space: pre }
#ring { width: 20px; height: 20px; outline: 4px solid #00ff00; outline-offset: 6px }
`, {300, 300})
	defer sk.destroy(ui)
	rows := make([]sk.Desc, 40, context.temp_allocator)
	for &r in rows do r = sk.col(class = "row")
	sk.mount(ui, sk.col(id = "root", children = {
		sk.col(id = "list", children = rows),
		sk.text("WWWWWW", id = "narrow"),
		sk.col(id = "ring"),
	}))
	sk.update(ui)
	list := sk.rect(ui, sk.find(ui, "list"))
	sk.pointer_wheel(ui, {list.x + 5, list.y + 5}, {0, 30}) // the third row now straddles the bottom edge
	sk.update(ui)
	canvas := sk.render(ui)
	defer raster.destroy_canvas(&canvas)

	// The bottom pixel row inside the list is red: the cut row was painted.
	testing.expect_value(t, raster.pixel(&canvas, int(list.x + 50), int(list.y + list.h - 1)), [4]u8{255, 0, 0, 255})
	// Glyphs past the 10px box are drawn: some blue far to its right.
	n := sk.rect(ui, sk.find(ui, "narrow"))
	blue := 0
	for x in int(n.x + 40) ..< int(n.x + 80) do for y in int(n.y) ..< int(n.y + n.h) {
		p := raster.pixel(&canvas, x, y)
		if p[2] > 128 && p[0] < 128 do blue += 1
	}
	testing.expect(t, blue > 0)
	// The outline 6px outside the box.
	g := sk.rect(ui, sk.find(ui, "ring"))
	testing.expect_value(t, raster.pixel(&canvas, int(g.x - 8), int(g.y + g.h / 2)), [4]u8{0, 255, 0, 255})
}

// A style change that moves only ink (a shadow: no layout) reaches the ink
// of the node's ancestors: boxes scrolled out of view are painted for the
// shadow that falls back into it.
@(test)
ink_follows_a_shadow_up_the_ancestors :: proc(t: ^testing.T) {
	ui := new_ui(`
#view { height: 100px; width: 100px; overflow: auto }
#a, #b { width: 50px; flex-shrink: 0 }
#c { width: 20px; height: 20px; flex-shrink: 0 }
#c.cast { box-shadow: 0 130px 0 0 #ff0000 }
#tall { height: 400px; flex-shrink: 0 }
`, {300, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "view", children = {
		sk.col(id = "a", children = {sk.col(id = "b", children = {sk.col(id = "c")})}),
		sk.col(id = "tall"),
	}))
	sk.update(ui)
	sk.pointer_wheel(ui, {5, 5}, {0, 100})
	sk.update(ui)
	c := sk.rect(ui, sk.find(ui, "c"))
	testing.expect_value(t, c.y, -100) // scrolled out, and its ancestors with it
	sk.set_class(ui, sk.find(ui, "c"), "cast", true)
	sk.update(ui)
	canvas := sk.render(ui)
	defer raster.destroy_canvas(&canvas)
	testing.expect_value(t, raster.pixel(&canvas, 10, 40), [4]u8{255, 0, 0, 255})
}

// Hit testing skips subtrees by their ink, which holds every box in their
// flow: a box that overflows its ancestors is still hit, and beside it the
// window is.
@(test)
a_box_overflowing_its_ancestors_is_hit :: proc(t: ^testing.T) {
	ui := new_ui(`
#a, #b { width: 50px; height: 30px }
#c { width: 20px; height: 20px; margin-top: 200px; margin-left: 150px; flex-shrink: 0 }
`, {300, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "a", children = {sk.col(id = "b", children = {sk.col(id = "c")})}))
	sk.update(ui)
	c := sk.rect(ui, sk.find(ui, "c"))
	testing.expect(t, c.y >= 200 && c.x >= 150, "c lies outside a and b")
	hit, ok := sk.node_at(ui, {c.x + 10, c.y + 10})
	testing.expect(t, ok && hit == sk.find(ui, "c"), "the overflowing box is hit")
	window, _ := sk.parent(ui, sk.find(ui, "a"))
	hit, ok = sk.node_at(ui, {c.x - 30, c.y + 10})
	testing.expect(t, ok && hit == window, "beside it, the window is")
}

// An ink that overflowed (a tab stop 1e40 spaces wide makes its width NaN)
// skips nothing: the text and its parent are hit as ever.
@(test)
an_overflowed_ink_is_still_hit :: proc(t: ^testing.T) {
	ui := new_ui(`#t { white-space: pre; tab-size: 1e40 }`, {300, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "a", children = {sk.text("a\tb", id = "t")}))
	sk.update(ui)
	r := sk.rect(ui, sk.find(ui, "t"))
	hit, ok := sk.node_at(ui, {r.x + 2, r.y + 2})
	testing.expect(t, ok && hit == sk.find(ui, "t"), "the text is hit")
}

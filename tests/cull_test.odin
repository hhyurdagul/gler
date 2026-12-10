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

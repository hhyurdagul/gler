package skald_tests

import "core:fmt"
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

// Long flows of children in order (a column of rows, reversed or not, a
// wrapping grid) are culled and hit by bisection; one out of order (`order`)
// one by one.
// Either way every row in view paints and is hit, as rows scroll, change
// size, go, come, become layers or stop being displayed. (Checked builds
// assert that each child bisection skips would have been culled, and that
// the indexed children are the flow's.)
@(test)
long_flows_paint_and_hit_every_row_in_view :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { gap: 4px; padding: 3px }
.flow { width: 120px; height: 230px; overflow: auto; flex-shrink: 0 }
#rev { flex-direction: column-reverse }
#mixed .r:nth-child(3n) { order: -1 }
#grid { width: 150px; flex-direction: row; flex-wrap: wrap; align-content: flex-start }
.r { height: 17.5px; width: 50px; flex-shrink: 0; background: #ff0000 }
.r:nth-child(even) { background: #0000ff }
.tall { height: 41px }
.gone { display: none }
.lay { position: relative; left: 60px }
`, {600, 260})
	defer sk.destroy(ui)
	COUNT :: 90
	flows := [?]string{"col", "rev", "grid", "mixed"}
	descs: [len(flows)]sk.Desc
	for f, k in flows {
		rows := make([]sk.Desc, COUNT, context.temp_allocator)
		for &r, j in rows do r = sk.col(id = fmt.tprintf("%s-%d", f, j), class = "r")
		descs[k] = sk.col(id = f, class = "flow", children = rows)
	}
	sk.mount(ui, sk.row(id = "root", children = descs[:]))
	sk.update(ui)

	check :: proc(t: ^testing.T, ui: ^sk.UI, flows: []string, what: string) {
		sk.step_clock(ui, 2000) // the scrollbars that scrolling showed have faded out
		sk.update(ui)
		canvas := sk.render(ui)
		defer raster.destroy_canvas(&canvas)
		for f in flows {
			view := sk.rect(ui, sk.find(ui, f))
			seen := 0
			for j in 0 ..< COUNT {
				n, ok := sk.try_find(ui, fmt.tprintf("%s-%d", f, j))
				if !ok || sk.has_class(ui, n, "gone") do continue
				r := sk.rect(ui, n)
				c := [2]f32{r.x + 10, r.y + r.h / 2}
				if c.y < view.y + 1 || c.y >= view.y + view.h - 1 || c.x >= view.x + view.w do continue
				seen += 1
				hit, _ := sk.node_at(ui, c)
				testing.expectf(t, hit == n, "%s: %s-%d at %v is not hit (%v is)", what, f, j, c, hit)
				want := sk.computed_style(ui, n).background
				testing.expectf(t, raster.pixel(&canvas, int(c.x), int(c.y)) == want, "%s: %s-%d does not paint at %v", what, f, j, c)
			}
			testing.expectf(t, seen > 4, "%s: %s shows rows", what, f)
		}
	}
	check(t, ui, flows[:], "at first")
	for f in flows {
		sk.scroll_to(ui, sk.find(ui, f), {0, 700})
		sk.update(ui)
	}
	check(t, ui, flows[:], "scrolled")
	for f in flows {
		sk.set_class(ui, sk.find(ui, fmt.tprintf("%s-%d", f, 50)), "lay", true)
		sk.set_class(ui, sk.find(ui, fmt.tprintf("%s-%d", f, 51)), "gone", true)
		sk.set_class(ui, sk.find(ui, fmt.tprintf("%s-%d", f, 53)), "tall", true)
		sk.remove(ui, sk.find(ui, fmt.tprintf("%s-%d", f, 47)))
		sk.add(ui, sk.find(ui, f), sk.col(id = fmt.tprintf("%s-x", f), class = "r"))
		sk.update(ui)
	}
	check(t, ui, flows[:], "changed")
	for f in flows {
		sk.scroll_to(ui, sk.find(ui, f), {0, 640.25})
		sk.update(ui)
		v := sk.rect(ui, sk.find(ui, f))
		sk.pointer_wheel(ui, {v.x + 20, v.y + 20}, {0, 37})
	}
	check(t, ui, flows[:], "scrolled again")
}

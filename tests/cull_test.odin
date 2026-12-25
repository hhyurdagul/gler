package gler_tests

import "core:fmt"
import "core:testing"
import "../gler"
import raster "../gler/raster"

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
	defer gler.destroy(ui)
	rows := make([]gler.Desc, 40, context.temp_allocator)
	for &r in rows do r = gler.col(class = "row")
	gler.mount(ui, gler.col(id = "root", children = {
		gler.col(id = "list", children = rows),
		gler.text("WWWWWW", id = "narrow"),
		gler.col(id = "ring"),
	}))
	gler.update(ui)
	list := gler.rect(ui, gler.find(ui, "list"))
	gler.pointer_wheel(ui, {list.x + 5, list.y + 5}, {0, 30}) // the third row now straddles the bottom edge
	gler.update(ui)
	canvas := gler.render(ui)
	defer raster.destroy_canvas(&canvas)

	// The bottom pixel row inside the list is red: the cut row was painted.
	testing.expect_value(t, raster.pixel(&canvas, int(list.x + 50), int(list.y + list.h - 1)), [4]u8{255, 0, 0, 255})
	// Glyphs past the 10px box are drawn: some blue far to its right.
	n := gler.rect(ui, gler.find(ui, "narrow"))
	blue := 0
	for x in int(n.x + 40) ..< int(n.x + 80) do for y in int(n.y) ..< int(n.y + n.h) {
		p := raster.pixel(&canvas, x, y)
		if p[2] > 128 && p[0] < 128 do blue += 1
	}
	testing.expect(t, blue > 0)
	// The outline 6px outside the box.
	g := gler.rect(ui, gler.find(ui, "ring"))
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
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "view", children = {
		gler.col(id = "a", children = {gler.col(id = "b", children = {gler.col(id = "c")})}),
		gler.col(id = "tall"),
	}))
	gler.update(ui)
	gler.pointer_wheel(ui, {5, 5}, {0, 100})
	gler.update(ui)
	c := gler.rect(ui, gler.find(ui, "c"))
	testing.expect_value(t, c.y, -100) // scrolled out, and its ancestors with it
	gler.set_class(ui, gler.find(ui, "c"), "cast", true)
	gler.update(ui)
	canvas := gler.render(ui)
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
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "a", children = {gler.col(id = "b", children = {gler.col(id = "c")})}))
	gler.update(ui)
	c := gler.rect(ui, gler.find(ui, "c"))
	testing.expect(t, c.y >= 200 && c.x >= 150, "c lies outside a and b")
	hit, ok := gler.node_at(ui, {c.x + 10, c.y + 10})
	testing.expect(t, ok && hit == gler.find(ui, "c"), "the overflowing box is hit")
	window, _ := gler.parent(ui, gler.find(ui, "a"))
	hit, ok = gler.node_at(ui, {c.x - 30, c.y + 10})
	testing.expect(t, ok && hit == window, "beside it, the window is")
}

// An ink that overflowed (a tab stop 1e40 spaces wide makes its width NaN)
// skips nothing: the text and its parent are hit as ever.
@(test)
an_overflowed_ink_is_still_hit :: proc(t: ^testing.T) {
	ui := new_ui(`#t { white-space: pre; tab-size: 1e40 }`, {300, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "a", children = {gler.text("a\tb", id = "t")}))
	gler.update(ui)
	r := gler.rect(ui, gler.find(ui, "t"))
	hit, ok := gler.node_at(ui, {r.x + 2, r.y + 2})
	testing.expect(t, ok && hit == gler.find(ui, "t"), "the text is hit")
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
	defer gler.destroy(ui)
	COUNT :: 90
	flows := [?]string{"col", "rev", "grid", "mixed"}
	descs: [len(flows)]gler.Desc
	for f, k in flows {
		rows := make([]gler.Desc, COUNT, context.temp_allocator)
		for &r, j in rows do r = gler.col(id = fmt.tprintf("%s-%d", f, j), class = "r")
		descs[k] = gler.col(id = f, class = "flow", children = rows)
	}
	gler.mount(ui, gler.row(id = "root", children = descs[:]))
	gler.update(ui)

	check :: proc(t: ^testing.T, ui: ^gler.UI, flows: []string, what: string) {
		gler.step_clock(ui, 2000) // the scrollbars that scrolling showed have faded out
		gler.update(ui)
		canvas := gler.render(ui)
		defer raster.destroy_canvas(&canvas)
		for f in flows {
			view := gler.rect(ui, gler.find(ui, f))
			seen := 0
			for j in 0 ..< COUNT {
				n, ok := gler.try_find(ui, fmt.tprintf("%s-%d", f, j))
				if !ok || gler.has_class(ui, n, "gone") do continue
				r := gler.rect(ui, n)
				c := [2]f32{r.x + 10, r.y + r.h / 2}
				if c.y < view.y + 1 || c.y >= view.y + view.h - 1 || c.x >= view.x + view.w do continue
				seen += 1
				hit, _ := gler.node_at(ui, c)
				testing.expectf(t, hit == n, "%s: %s-%d at %v is not hit (%v is)", what, f, j, c, hit)
				want := gler.computed_style(ui, n).background
				testing.expectf(t, raster.pixel(&canvas, int(c.x), int(c.y)) == want, "%s: %s-%d does not paint at %v", what, f, j, c)
			}
			testing.expectf(t, seen > 4, "%s: %s shows rows", what, f)
		}
	}
	check(t, ui, flows[:], "at first")
	for f in flows {
		gler.scroll_to(ui, gler.find(ui, f), {0, 700})
		gler.update(ui)
	}
	check(t, ui, flows[:], "scrolled")
	for f in flows {
		gler.set_class(ui, gler.find(ui, fmt.tprintf("%s-%d", f, 50)), "lay", true)
		gler.set_class(ui, gler.find(ui, fmt.tprintf("%s-%d", f, 51)), "gone", true)
		gler.set_class(ui, gler.find(ui, fmt.tprintf("%s-%d", f, 53)), "tall", true)
		gler.remove(ui, gler.find(ui, fmt.tprintf("%s-%d", f, 47)))
		gler.add(ui, gler.find(ui, f), gler.col(id = fmt.tprintf("%s-x", f), class = "r"))
		gler.update(ui)
	}
	check(t, ui, flows[:], "changed")
	for f in flows {
		gler.scroll_to(ui, gler.find(ui, f), {0, 640.25})
		gler.update(ui)
		v := gler.rect(ui, gler.find(ui, f))
		gler.pointer_wheel(ui, {v.x + 20, v.y + 20}, {0, 37})
	}
	check(t, ui, flows[:], "scrolled again")
}

package gler_tests

import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"
import "../gler"

@(private = "file")
expect_box :: proc(t: ^testing.T, ui: ^gler.UI, id: string, want: [4]f32, loc := #caller_location) {
	r := gler.rect(ui, gler.find(ui, id))
	ok := math.abs(r.x - want[0]) < 0.6 && math.abs(r.y - want[1]) < 0.6 && math.abs(r.w - want[2]) < 0.6 && math.abs(r.h - want[3]) < 0.6
	testing.expectf(t, ok, "%s: got [%v %v %v %v], want %v", id, r.x, r.y, r.w, r.h, want, loc = loc)
}

@(test)
box_sizing_content_box_adds_padding_and_border :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: flex-start }
#a { width: 100px; height: 50px; padding: 10px; border: 2px solid #000000 }
#b { width: 100px; height: 50px; padding: 10px; border: 2px solid #000000; box-sizing: content-box }
#c { box-sizing: content-box; width: 100px; max-width: 60px; min-height: 20px; padding: 5px }
`)
	defer gler.destroy(ui)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
	root := gler.mount(ui, gler.col(id = "root"))
	for id in ([]string{"a", "b", "c"}) do gler.add(ui, root, gler.col(id = id))
	gler.update(ui)
	expect_box(t, ui, "a", {0, 0, 100, 50})
	expect_box(t, ui, "b", {0, 50, 124, 74})
	// max-width and min-height size the content box too: 60 + 10, 20 + 10.
	expect_box(t, ui, "c", {0, 124, 70, 30})
}

@(test)
auto_margins_take_free_space_before_justify :: proc(t: ^testing.T) {
	ui := new_ui(`
#row { width: 300px; height: 100px; justify-content: center }
#r1, #r2, #r3 { width: 50px; height: 20px }
#r2 { margin-left: auto }
#r3 { margin: auto }
#g { display: grid; grid-template-columns: 200px; grid-template-rows: 100px; width: 200px }
#cell { width: 50px; height: 20px; margin: auto }
`)
	defer gler.destroy(ui)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
	root := gler.mount(ui, gler.col(id = "root"))
	row := gler.add(ui, root, gler.row(id = "row"))
	for id in ([]string{"r1", "r2", "r3"}) do gler.add(ui, row, gler.col(id = id))
	g := gler.add(ui, root, gler.col(id = "g"))
	gler.add(ui, g, gler.col(id = "cell"))
	gler.update(ui)
	// 150px free over three auto margins; justify-content gets none.
	expect_box(t, ui, "r1", {0, 0, 50, 20})
	expect_box(t, ui, "r2", {100, 0, 50, 20})
	expect_box(t, ui, "r3", {200, 40, 50, 20}) // auto margins center it across, too
	expect_box(t, ui, "cell", {75, 140, 50, 20})
}

@(test)
auto_margins_stop_stretch_and_give_up_negative_space :: proc(t: ^testing.T) {
	ui := new_ui(`
#row, #row2 { width: 100px; height: 60px }
#s { width: 20px; margin-top: auto; padding-top: 10px }
#wide { width: 150px; flex-shrink: 0; margin-left: auto }
`)
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	row := gler.add(ui, root, gler.row(id = "row"))
	gler.add(ui, row, gler.col(id = "s"))
	row2 := gler.add(ui, root, gler.row(id = "row2"))
	gler.add(ui, row2, gler.col(id = "wide"))
	gler.update(ui)
	// Not stretched (fit-content height 10), pushed to the bottom.
	expect_box(t, ui, "s", {0, 50, 20, 10})
	// Overflowing: the auto margin is 0, the item starts at the line start.
	r := gler.rect(ui, gler.find(ui, "wide"))
	testing.expect_value(t, r.x, 0)
}

@(test)
percentage_padding_and_margin_use_the_containing_width :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: flex-start }
#p { width: 200px }
#k { padding: 10%; margin-left: 5%; margin-top: 2px }
`)
	defer gler.destroy(ui)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
	root := gler.mount(ui, gler.col(id = "root"))
	p := gler.add(ui, root, gler.col(id = "p"))
	gler.add(ui, p, gler.col(id = "k"))
	gler.update(ui)
	// Every side is 10% of 200 (top and bottom too); margin-left 5% = 10.
	expect_box(t, ui, "k", {10, 2, 190, 40})
	s := gler.computed_style(ui, gler.find(ui, "k"))
	testing.expect_value(t, s.padding, [4]f32{20, 20, 20, 20})
	// Layout again (a resize): the percentages do not pile up.
	gler.set_window_size(ui, {500, 300})
	gler.update(ui)
	expect_box(t, ui, "k", {10, 2, 190, 40})
}

@(test)
order_reorders_flex_and_grid_items :: proc(t: ^testing.T) {
	ui := new_ui(`
#row > *, #g > * { width: 10px; height: 10px }
#a, #ga { order: 2 }
#c, #gc { order: -1 }
#g { display: grid; grid-template-columns: repeat(3, 10px); width: 30px }
`)
	defer gler.destroy(ui)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
	root := gler.mount(ui, gler.col(id = "root"))
	row := gler.add(ui, root, gler.row(id = "row"))
	g := gler.add(ui, root, gler.col(id = "g"))
	for id in ([]string{"a", "b", "c"}) {
		gler.add(ui, row, gler.col(id = id))
		gler.add(ui, g, gler.col(id = fmt.tprintf("g%s", id)))
	}
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "c")).x, 0)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "b")).x, 10)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "a")).x, 20)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "gc")).x, 0)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "gb")).x, 10)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "ga")).x, 20)
}

@(test)
font_shorthand_sets_and_resets_longhands :: proc(t: ^testing.T) {
	ui := new_ui(`
text { font-weight: 900; font-style: italic; line-height: 3 }
#a { font: italic bold 20px/1.5 Inter }
#b { font: 12px Inter }
#c { font: oblique 10deg 300 normal 2em/20px "Inter", sans-serif }
#d { font: menu }
`)
	defer gler.destroy(ui)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
	root := gler.mount(ui, gler.col(id = "root"))
	for id in ([]string{"a", "b", "c", "d"}) do gler.add(ui, root, gler.text("x", id = id))
	gler.update(ui)
	a := gler.computed_style(ui, gler.find(ui, "a"))
	testing.expect_value(t, a.font_weight, 700)
	testing.expect_value(t, a.font_size, 20)
	testing.expect_value(t, a.font_style, gler.Font_Style.Italic)
	testing.expect_value(t, a.line_height, gler.Length{1.5, .Em})
	b := gler.computed_style(ui, gler.find(ui, "b"))
	testing.expect_value(t, b.font_weight, 400) // reset, though the kind rule said 900
	testing.expect_value(t, b.font_style, gler.Font_Style.Normal)
	testing.expect_value(t, b.line_height.unit, gler.Length_Unit.Auto)
	c := gler.computed_style(ui, gler.find(ui, "c"))
	testing.expect_value(t, c.font_weight, 300)
	testing.expect_value(t, c.oblique_angle, 10)
	testing.expect_value(t, c.font_size, 2 * gler.computed_style(ui, gler.find(ui, "root")).font_size)
	testing.expect_value(t, c.line_height, gler.Length{20, .Px})
	d := gler.computed_style(ui, gler.find(ui, "d"))
	testing.expect_value(t, d.font_weight, 400)

	errs := gler.add_stylesheet(ui, "bad.css", `#a { font: bold }
#a { font: 12px }
#a { font: lighter 12px Inter }
#a { font: bold bold 12px serif }`)
	want := []string {"'font' needs a size and a family", "'font' needs a family after the size", "'lighter' is not supported in 'font'", "two font weights in 'font'"}
	testing.expect_value(t, len(errs), len(want))
	for w, i in want do if i < len(errs) do testing.expectf(t, strings.contains(errs[i].message, w), "error %d: %q", i, errs[i].message)
}

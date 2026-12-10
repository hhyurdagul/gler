package skald_tests

import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"
import sk "../skald"

@(private = "file")
expect_box :: proc(t: ^testing.T, ui: ^sk.UI, id: string, want: [4]f32, loc := #caller_location) {
	r := sk.rect(ui, sk.find(ui, id))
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
	defer sk.destroy(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	root := sk.mount(ui, sk.col(id = "root"))
	for id in ([]string{"a", "b", "c"}) do sk.add(ui, root, sk.col(id = id))
	sk.update(ui)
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
	defer sk.destroy(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	root := sk.mount(ui, sk.col(id = "root"))
	row := sk.add(ui, root, sk.row(id = "row"))
	for id in ([]string{"r1", "r2", "r3"}) do sk.add(ui, row, sk.col(id = id))
	g := sk.add(ui, root, sk.col(id = "g"))
	sk.add(ui, g, sk.col(id = "cell"))
	sk.update(ui)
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
	defer sk.destroy(ui)
	root := sk.mount(ui, sk.col(id = "root"))
	row := sk.add(ui, root, sk.row(id = "row"))
	sk.add(ui, row, sk.col(id = "s"))
	row2 := sk.add(ui, root, sk.row(id = "row2"))
	sk.add(ui, row2, sk.col(id = "wide"))
	sk.update(ui)
	// Not stretched (fit-content height 10), pushed to the bottom.
	expect_box(t, ui, "s", {0, 50, 20, 10})
	// Overflowing: the auto margin is 0, the item starts at the line start.
	r := sk.rect(ui, sk.find(ui, "wide"))
	testing.expect_value(t, r.x, 0)
}

@(test)
percentage_padding_and_margin_use_the_containing_width :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: flex-start }
#p { width: 200px }
#k { padding: 10%; margin-left: 5%; margin-top: 2px }
`)
	defer sk.destroy(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	root := sk.mount(ui, sk.col(id = "root"))
	p := sk.add(ui, root, sk.col(id = "p"))
	sk.add(ui, p, sk.col(id = "k"))
	sk.update(ui)
	// Every side is 10% of 200 (top and bottom too); margin-left 5% = 10.
	expect_box(t, ui, "k", {10, 2, 190, 40})
	s := sk.computed_style(ui, sk.find(ui, "k"))
	testing.expect_value(t, s.padding, [4]f32{20, 20, 20, 20})
	// Layout again (a resize): the percentages do not pile up.
	sk.set_window_size(ui, {500, 300})
	sk.update(ui)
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
	defer sk.destroy(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	root := sk.mount(ui, sk.col(id = "root"))
	row := sk.add(ui, root, sk.row(id = "row"))
	g := sk.add(ui, root, sk.col(id = "g"))
	for id in ([]string{"a", "b", "c"}) {
		sk.add(ui, row, sk.col(id = id))
		sk.add(ui, g, sk.col(id = fmt.tprintf("g%s", id)))
	}
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "c")).x, 0)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "b")).x, 10)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "a")).x, 20)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "gc")).x, 0)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "gb")).x, 10)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "ga")).x, 20)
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
	defer sk.destroy(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	root := sk.mount(ui, sk.col(id = "root"))
	for id in ([]string{"a", "b", "c", "d"}) do sk.add(ui, root, sk.text("x", id = id))
	sk.update(ui)
	a := sk.computed_style(ui, sk.find(ui, "a"))
	testing.expect_value(t, a.font_weight, 700)
	testing.expect_value(t, a.font_size, 20)
	testing.expect_value(t, a.font_style, sk.Font_Style.Italic)
	testing.expect_value(t, a.line_height, sk.Length{1.5, .Em})
	b := sk.computed_style(ui, sk.find(ui, "b"))
	testing.expect_value(t, b.font_weight, 400) // reset, though the kind rule said 900
	testing.expect_value(t, b.font_style, sk.Font_Style.Normal)
	testing.expect_value(t, b.line_height.unit, sk.Length_Unit.Auto)
	c := sk.computed_style(ui, sk.find(ui, "c"))
	testing.expect_value(t, c.font_weight, 300)
	testing.expect_value(t, c.oblique_angle, 10)
	testing.expect_value(t, c.font_size, 2 * sk.computed_style(ui, sk.find(ui, "root")).font_size)
	testing.expect_value(t, c.line_height, sk.Length{20, .Px})
	d := sk.computed_style(ui, sk.find(ui, "d"))
	testing.expect_value(t, d.font_weight, 400)

	errs := sk.add_stylesheet(ui, "bad.css", `#a { font: bold }
#a { font: 12px }
#a { font: small-caps 12px serif }
#a { font: bold bold 12px serif }`)
	want := []string {"'font' needs a size and a family", "'font' needs a family after the size", "'small-caps' is not supported in 'font'", "two font weights in 'font'"}
	testing.expect_value(t, len(errs), len(want))
	for w, i in want do if i < len(errs) do testing.expectf(t, strings.contains(errs[i].message, w), "error %d: %q", i, errs[i].message)
}

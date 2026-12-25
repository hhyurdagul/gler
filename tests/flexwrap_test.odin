package gler_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "../gler"

WRAP_BASE :: `
#root { align-items: flex-start }
#box { flex-direction: row; flex-wrap: wrap; width: 220px; gap: 10px; align-items: flex-start }
.item { width: 60px; height: 20px; flex-shrink: 0 }
`

@(private = "file")
mount_items :: proc(ui: ^gler.UI) {
	IDS :: [?]string{"i0", "i1", "i2", "i3", "i4"}
	root := gler.mount(ui, gler.col(id = "root"))
	box := gler.add(ui, root, gler.row(id = "box"))
	for id in IDS do gler.add(ui, box, gler.col(id = id, class = "item"))
	gler.update(ui)
}

@(private = "file")
at :: proc(ui: ^gler.UI, id: string) -> [2]f32 {
	r := gler.rect(ui, gler.find(ui, id))
	box := gler.rect(ui, gler.find(ui, "box"))
	return {r.x - box.x, r.y - box.y}
}

@(test)
flex_wrap_breaks_rows_into_lines :: proc(t: ^testing.T) {
	ui := new_ui(WRAP_BASE, {400, 300})
	defer gler.destroy(ui)
	mount_items(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	// 3 × 60 + 2 × 10 = 200 fits 220; the fourth item starts a line.
	testing.expect_value(t, at(ui, "i2"), [2]f32{140, 0})
	testing.expect_value(t, at(ui, "i3"), [2]f32{0, 30})
	testing.expect_value(t, at(ui, "i4"), [2]f32{70, 30})
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "box")).h, 50)
}

@(test)
flex_wrap_grows_each_line_on_its_own :: proc(t: ^testing.T) {
	ui := new_ui(WRAP_BASE + ".item { flex-grow: 1 }", {400, 300})
	defer gler.destroy(ui)
	mount_items(ui)
	testing.expect(t, abs(gler.rect(ui, gler.find(ui, "i0")).w - 200.0 / 3) < 0.01)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "i3")).w, 105)
	testing.expect_value(t, at(ui, "i4"), [2]f32{115, 30})
}

@(test)
align_content_spreads_lines :: proc(t: ^testing.T) {
	Case :: struct {
		css:    string,
		first:  f32, // y of the first line's items
		second: f32, // and the second's
	}
	cases := []Case {
		{"#box { height: 200px }", 0, 105}, // normal = stretch: each line grows by 75
		{"#box { height: 200px; align-content: flex-start }", 0, 30},
		{"#box { height: 200px; align-content: center }", 75, 105},
		{"#box { height: 200px; align-content: end }", 150, 180},
		{"#box { height: 200px; align-content: space-between }", 0, 180},
		{"#box { height: 200px; align-content: space-around }", 37.5, 142.5},
		{"#box { height: 200px; align-content: space-evenly }", 50, 130},
		{"#box { height: 200px; align-content: flex-start; flex-wrap: wrap-reverse }", 180, 150},
		{"#box { height: 200px; align-content: start; flex-wrap: wrap-reverse }", 30, 0}, // the writing mode's start (Chromium)
	}
	for c in cases {
		ui := new_ui(strings.concatenate({WRAP_BASE, c.css}, context.temp_allocator), {400, 300})
		mount_items(ui)
		testing.expectf(t, at(ui, "i0").y == c.first && at(ui, "i3").y == c.second, "%s: lines at %v, %v", c.css, at(ui, "i0").y, at(ui, "i3").y)
		gler.destroy(ui)
	}
}

@(test)
flex_wrap_columns_against_a_definite_height :: proc(t: ^testing.T) {
	ui := new_ui(WRAP_BASE + "#box { flex-flow: column wrap; width: auto; height: 70px }", {400, 300})
	defer gler.destroy(ui)
	mount_items(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	// Two items per 70px column; columns stack across, 10px apart.
	testing.expect_value(t, at(ui, "i1"), [2]f32{0, 30})
	testing.expect_value(t, at(ui, "i2"), [2]f32{70, 0})
	testing.expect_value(t, at(ui, "i4"), [2]f32{140, 0})
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "box")).w, 200)
}

@(test)
flex_wrap_restyle_relays_out :: proc(t: ^testing.T) {
	ui := new_ui(WRAP_BASE + "#box.one { flex-wrap: nowrap }", {400, 300})
	defer gler.destroy(ui)
	mount_items(ui)
	gler.set_class(ui, gler.find(ui, "box"), "one", true)
	gler.update(ui)
	testing.expect_value(t, at(ui, "i3"), [2]f32{210, 0})
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "box")).h, 20)
}

@(private = "file")
mount_wrapped_cards :: proc(ui: ^gler.UI) {
	root := gler.mount(ui, gler.col(id = "root"))
	box := gler.add(ui, root, gler.col(id = "box"))
	for k in 0 ..< 3 {
		card := gler.add(ui, box, gler.col(id = fmt.tprintf("c%d", k), class = "card"))
		inner := gler.add(ui, card, gler.col(id = fmt.tprintf("in%d", k)))
		gler.add(ui, inner, gler.text("aaaa bbbb cccc dddd eeee ffff gggg hhhh"))
	}
	gler.update(ui)
}

// A wrapping column breaks its lines from its items' heights; text nested
// two boxes down wraps at the width the items get, on the first frame as on
// every later one.
@(test)
flex_wrap_column_lines_do_not_depend_on_the_previous_frame :: proc(t: ^testing.T) {
	ui := new_ui(
		"#root { align-items: flex-start } #box { flex-flow: column wrap; width: 300px; height: 100px; gap: 5px; align-items: flex-start } .card { flex-shrink: 0 } #in0 { width: 120px }",
		{400, 300},
	)
	defer gler.destroy(ui)
	mount_wrapped_cards(ui)
	first := [3][2]f32{}
	for id, k in ([3]string{"c0", "c1", "c2"}) {
		r := gler.rect(ui, gler.find(ui, id))
		first[k] = {r.x, r.y}
	}
	gler.set_window_size(ui, {401, 300}) // lays out again
	gler.update(ui)
	for id, k in ([3]string{"c0", "c1", "c2"}) {
		r := gler.rect(ui, gler.find(ui, id))
		testing.expectf(t, first[k] == [2]f32{r.x, r.y}, "%s moved between frames: %v then %v", id, first[k], [2]f32{r.x, r.y})
	}
}

// A wrapped column's lines honor flex-basis and percentage heights.
@(test)
flex_wrap_column_uses_flex_basis_and_percent_heights :: proc(t: ^testing.T) {
	for decl in ([]string{"flex-basis: 40px", "height: 40%"}) {
		ui := new_ui(
			strings.concatenate({"#root { align-items: flex-start } #box { flex-flow: column wrap; height: 100px; gap: 5px; align-items: flex-start } .item { width: 10px; flex-shrink: 0; ", decl, " }"}, context.temp_allocator),
			{400, 300},
		)
		mount_items(ui)
		// Two 40px items fit 100px with the gap; the third starts a column.
		testing.expectf(t, at(ui, "i1") == [2]f32{0, 45}, "%s: i1 at %v", decl, at(ui, "i1"))
		testing.expectf(t, at(ui, "i2").x > 0 && at(ui, "i2").y == 0, "%s: i2 at %v", decl, at(ui, "i2"))
		gler.destroy(ui)
	}
}

// An auto-height wrapping column under a max-height is as tall as its
// longest line, and a flex-basis sizes an auto-sized item.
@(test)
flex_wrap_column_is_as_tall_as_its_longest_line :: proc(t: ^testing.T) {
	ui := new_ui(
		"#root { align-items: flex-start } #box { flex-flow: column wrap; max-height: 100px; gap: 5px; align-items: flex-start } .item { width: 10px; flex: 0 0 40px }",
		{400, 300},
	)
	defer gler.destroy(ui)
	mount_items(ui)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "box")).h, 85)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "i4")).h, 40)
}

// A percentage height is of the container, not of the line the item is in.
@(test)
flex_wrap_percent_height_is_of_the_container :: proc(t: ^testing.T) {
	ui := new_ui(WRAP_BASE + "#box { height: 100px } .item { height: 50% }", {400, 300})
	defer gler.destroy(ui)
	mount_items(ui)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "i0")).h, 50)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "i3")).h, 50)
}

// A wrapped box whose children are all display: none still collapses them
// (their old boxes do not linger).
@(test)
flex_wrap_hides_display_none_children_of_an_empty_wrap :: proc(t: ^testing.T) {
	ui := new_ui(WRAP_BASE + "#box { height: 100px } #gone { height: 20px } #gone.off { display: none }", {400, 300})
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	box := gler.add(ui, root, gler.row(id = "box"))
	gone := gler.add(ui, box, gler.col(id = "gone"))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, gone).h, 20)
	gler.set_class(ui, gone, "off", true)
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, gone).h, 0)
}

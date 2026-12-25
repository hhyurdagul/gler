package gler_tests

import "core:fmt"
import "core:testing"
import "../gler"
import raster "../gler/raster"

// A 200x100 list of ten 30px rows: 300px of content, so it scrolls 200px.
@(private = "file")
bar_ui :: proc(extra := "") -> ^gler.UI {
	ui := new_ui(fmt.tprintf(`
:root {{ background: #ffffff }}
#root {{ align-items: flex-start }}
#list {{ width: 200px; height: 100px; overflow: auto; background: #ffffff }}
.row {{ height: 30px; flex-shrink: 0; background: #ffffff }}
%s`, extra), {300, 200})
	rows := make([]gler.Desc, 10, context.temp_allocator)
	for &r, k in rows do r = gler.button(fmt.tprintf("row %d", k), Msg.Inc, id = fmt.tprintf("row-%d", k), class = "row")
	gler.mount(ui, gler.col(id = "root", children = {gler.col(id = "list", children = rows), gler.input(id = "field")}))
	gler.update(ui)
	return ui
}

// The thumb: 8px wide, 2px from the right edge, its length 96 * 100/300.
@(private = "file")
thumb_pixel :: proc(ui: ^gler.UI, y: f32) -> [4]u8 {
	canvas := gler.render(ui, context.temp_allocator)
	return raster.pixel(&canvas, 200 - 2 - 4, int(y))
}

WHITE :: [4]u8{255, 255, 255, 255}

@(test)
scrollbar_shows_on_hover_and_drags :: proc(t: ^testing.T) {
	ui := bar_ui()
	defer gler.destroy(ui)
	list := gler.find(ui, "list")
	testing.expect_value(t, thumb_pixel(ui, 10), WHITE) // overflow auto: hidden until hovered

	gler.pointer_move(ui, {100, 50})
	testing.expect(t, thumb_pixel(ui, 10) != WHITE)
	testing.expect_value(t, gler.cursor_at(ui, {196, 10}), gler.Cursor.Default)

	// Drag the thumb down 32px: (32 / (96 - 32)) of the 200px range.
	gler.focus(ui, gler.find(ui, "field"))
	row0 := gler.rect(ui, gler.find(ui, "row-0")).y
	gler.pointer_down(ui, {196, 10})
	gler.pointer_move(ui, {196, 42})
	gler.pointer_up(ui, {196, 42})
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "row-0")).y, row0 - 100)
	// The bar took the press: no button pressed, focus kept.
	testing.expect_value(t, len(without_focus(ui)), 0)
	f, ok := gler.focused(ui)
	testing.expect(t, ok && gler.node_id(ui, f) == "field")

	// A press on the track pages toward it (90% of the view).
	gler.pointer_down(ui, {196, 95})
	gler.pointer_up(ui, {196, 95})
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "row-0")).y, row0 - 190)
	_ = list
}

@(test)
scrollbar_styles :: proc(t: ^testing.T) {
	{
		ui := bar_ui(`#list { overflow: scroll; scrollbar-color: #ff0000 #0000ff }`)
		defer gler.destroy(ui)
		// overflow: scroll shows it without hover, in its colors.
		testing.expect_value(t, thumb_pixel(ui, 10), [4]u8{255, 0, 0, 255})
		testing.expect_value(t, thumb_pixel(ui, 80), [4]u8{0, 0, 255, 255}) // the track (y 88+ is the corner: both axes scroll)
	}
	{
		ui := bar_ui(`#list { overflow: scroll; scrollbar-width: none }`)
		defer gler.destroy(ui)
		testing.expect_value(t, thumb_pixel(ui, 10), WHITE)
		testing.expect(t, gler.pointer_wheel(ui, {100, 50}, {0, 40})) // still scrolls
	}
	{
		ui := bar_ui()
		defer gler.destroy(ui)
		errs := gler.add_stylesheet(ui, "bad.css", `#list { scrollbar-color: red }`)
		testing.expect_value(t, len(errs), 1)
	}
}

@(test)
cursor_follows_css_and_content :: proc(t: ^testing.T) {
	ui := new_ui(`
#plain { }
#link { cursor: pointer }
#off { }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.text("Some text", id = "words"),
		gler.button("Plain", Msg.Inc, id = "plain"),
		gler.button("Link", Msg.Inc, id = "link"),
		gler.input(id = "field"),
		gler.input(id = "off", disabled = true),
	}))
	gler.update(ui)
	at :: proc(ui: ^gler.UI, id: string) -> gler.Cursor {
		r := gler.rect(ui, gler.find(ui, id))
		return gler.cursor_at(ui, {r.x + 2, r.y + r.h / 2})
	}
	testing.expect_value(t, at(ui, "words"), gler.Cursor.Text)
	testing.expect_value(t, at(ui, "plain"), gler.Cursor.Default)
	testing.expect_value(t, at(ui, "link"), gler.Cursor.Pointer)
	testing.expect_value(t, at(ui, "field"), gler.Cursor.Text)
	testing.expect_value(t, at(ui, "off"), gler.Cursor.Default)
}

@(test)
selection_drag_scrolls_a_textarea :: proc(t: ^testing.T) {
	ui := new_ui(`#notes { width: 160px; height: 60px }`, {300, 200})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.textarea("one\ntwo\nthree\nfour\nfive\nsix\nseven\neight", id = "notes")}))
	gler.update(ui)
	r := gler.rect(ui, gler.find(ui, "notes"))
	testing.expect(t, !gler.pointer_wheel(ui, {r.x + 10, r.y + 10}, {0, -40})) // at the top
	gler.pointer_down(ui, {r.x + 10, r.y + 10})
	gler.pointer_move(ui, {r.x + 10, r.y + r.h + 30}) // dragged below the box
	gler.pointer_up(ui, {r.x + 10, r.y + r.h + 30})
	testing.expect(t, gler.pointer_wheel(ui, {r.x + 10, r.y + 10}, {0, -40})) // it scrolled down
	anchor, caret := gler.selection(ui, gler.find(ui, "notes"))
	testing.expect(t, caret > anchor) // and selected downward
}

// A textarea's one scrollbar leaves the corner to its resize grip: pressing
// the grip resizes, pressing the bar above it scrolls.
@(test)
scrollbar_leaves_the_corner_to_the_resize_grip :: proc(t: ^testing.T) {
	ui := new_ui(`textarea { width: 120px; height: 80px; line-height: 20px }`, {300, 300})
	defer gler.destroy(ui)
	ta := gler.mount(ui, gler.col(children = {gler.textarea("1\n2\n3\n4\n5\n6\n7\n8\n9\n10", id = "ta")}))
	ta = gler.find(ui, "ta")
	gler.update(ui)
	r := gler.rect(ui, ta)
	gler.pointer_move(ui, {r.x + 20, r.y + 20}) // hovering shows the bar
	grip := [2]f32{r.x + r.w - 5, r.y + r.h - 5}
	gler.pointer_down(ui, grip)
	testing.expect_value(t, ui.resizing.node, ta)
	gler.pointer_up(ui, grip)
}

// A fixed box inside a scroller is not clipped or scrolled by it, so the
// wheel over it does not scroll that scroller.
@(test)
wheel_over_a_fixed_box_skips_the_scroller_it_sits_in :: proc(t: ^testing.T) {
	ui := new_ui(`
#view { width: 100px; height: 100px; overflow: auto; flex-shrink: 0 }
#tall { height: 400px; flex-shrink: 0 }
#pop { position: fixed; left: 150px; top: 0; width: 50px; height: 50px }
`, {300, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "view", children = {gler.col(id = "tall"), gler.col(id = "pop")})}))
	gler.update(ui)
	testing.expect(t, !gler.pointer_wheel(ui, {170, 20}, {0, 50}))
	testing.expect_value(t, gler.scroll_offset(ui, gler.find(ui, "view")), [2]f32{0, 0})
	testing.expect(t, gler.pointer_wheel(ui, {20, 20}, {0, 50})) // over the scroller itself
}

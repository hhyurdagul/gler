package gler_tests

import "core:strings"
import "core:testing"
import "../gler"

expect_rect :: proc(t: ^testing.T, ui: ^gler.UI, id: string, want: gler.Rect, loc := #caller_location) {
	got := gler.rect(ui, gler.find(ui, id))
	testing.expectf(t, got == want, "#%s: got %v, want %v", id, got, want, loc = loc)
}

@(test)
layout_row_padding_gap_and_grow :: proc(t: ^testing.T) {
	ui := new_ui(`
#bar { flex-direction: row; height: 50px; padding: 10px; gap: 5px; border: 1px solid }
#a { width: 40px }
#b { flex: 1 }
#c { flex: 2; max-width: 50px }
#d { width: 30px; margin: 0 4px }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "bar", children = {gler.col(id = "a"), gler.col(id = "b"), gler.col(id = "c"), gler.col(id = "d")}))
	gler.update(ui)
	// content box: x 11..389 (378 wide), y 11..39 (28 tall)
	// fixed: a 40 + d 30 + d margins 8 + gaps 15 = 93 -> 285 free for b:c = 1:2,
	// c clamps at 50, so b takes 235.
	expect_rect(t, ui, "bar", {0, 0, 400, 50})
	expect_rect(t, ui, "a", {11, 11, 40, 28})
	expect_rect(t, ui, "b", {56, 11, 235, 28})
	expect_rect(t, ui, "c", {296, 11, 50, 28})
	expect_rect(t, ui, "d", {355, 11, 30, 28})
}

@(test)
layout_justify_and_align :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { flex: 1; align-items: center; justify-content: center }
#box { width: 100px; height: 40px }
#row { flex-direction: row; width: 300px; height: 20px; justify-content: space-between; align-items: flex-end }
#row > col { width: 50px; height: 10px }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.col(id = "box"),
		gler.row(id = "row", children = {gler.col(id = "r1"), gler.col(id = "r2"), gler.col(id = "r3")}),
	}))
	gler.update(ui)
	expect_rect(t, ui, "root", {0, 0, 400, 300})
	// column of 40 + 20 = 60 tall, centered: starts at y 120.
	expect_rect(t, ui, "box", {150, 120, 100, 40})
	expect_rect(t, ui, "row", {50, 160, 300, 20})
	expect_rect(t, ui, "r1", {50, 170, 50, 10})
	expect_rect(t, ui, "r2", {175, 170, 50, 10})
	expect_rect(t, ui, "r3", {300, 170, 50, 10})
}

@(test)
layout_stretch_percent_and_display_none :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { padding: 20px }
#half { width: 50%; height: 10px }
#full { height: 10px }
#gone { display: none; height: 99px }
#after { height: 5px }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.col(id = "half"), gler.col(id = "full"), gler.col(id = "gone"), gler.col(id = "after")}))
	gler.update(ui)
	expect_rect(t, ui, "half", {20, 20, 180, 10})
	expect_rect(t, ui, "full", {20, 30, 360, 10}) // stretched across the content box
	expect_rect(t, ui, "after", {20, 40, 360, 5})
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "gone")).h, 0)
}

@(test)
layout_text_wraps_or_keeps_its_width :: proc(t: ^testing.T) {
	ui := new_ui(`
#row { flex-direction: row; width: 60px; align-items: flex-start }
#label { font-size: 20px; white-space: pre }
#filler { width: 100px; height: 4px }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.row(id = "row", children = {gler.text("Hello world", id = "label"), gler.col(id = "filler")}))
	gler.update(ui)
	label := gler.rect(ui, gler.find(ui, "label"))
	filler := gler.rect(ui, gler.find(ui, "filler"))
	testing.expectf(t, label.w > 80 && label.w < 140, "label width %v", label.w)
	testing.expectf(t, label.h > 20 && label.h < 30, "label height %v", label.h)
	// white-space: pre: the text keeps its width; the empty box shrinks to its
	// automatic minimum (0).
	testing.expect_value(t, filler.x, label.x + label.w)
	testing.expect_value(t, filler.w, 0)

	before := label.w
	gler.set_text(ui, gler.find(ui, "label"), "Hi")
	gler.update(ui)
	testing.expect(t, gler.rect(ui, gler.find(ui, "label")).w < before)

	// pre-wrap (the initial value): it shrinks to its longest word and wraps
	// onto two lines; the filler gets the rest of the row.
	gler.set_text(ui, gler.find(ui, "label"), "Hello world")
	gler.add_stylesheet(ui, "wrap.css", `#label { white-space: pre-wrap }`)
	gler.update(ui)
	wrapped := gler.rect(ui, gler.find(ui, "label"))
	testing.expectf(t, wrapped.w > 40 && wrapped.w < 60, "wrapped width %v", wrapped.w)
	testing.expectf(t, wrapped.h > 2 * label.h - 1 && wrapped.h < 2 * label.h + 1, "wrapped height %v (one line %v)", wrapped.h, label.h)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "filler")).w, 60 - wrapped.w)
}

// A clipping item with a definite size counts that size in its container's
// minimum, in either axis: a row holding a 220px clipped cover keeps its
// height when the scrolling column around it is short (as in CSS).
@(test)
clipping_items_with_a_size_hold_their_container_open :: proc(t: ^testing.T) {
	ui := new_ui(`#view { height: 300px; overflow: auto } #hero { padding: 56px 28px 24px; align-items: flex-end } .cover { width: 220px; height: 220px; overflow: hidden } #list { height: 120px; overflow: auto } #more { height: 600px }`, {400, 400})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "view", children = {
		gler.row(id = "hero", children = {gler.col(class = "cover"), gler.col(children = {gler.text("Title")})}),
		gler.col(id = "stack", children = {gler.col(id = "list", children = {gler.col(id = "more")})}),
	}))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "hero")).h, 300) // 220 + 56 + 24
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "stack")).h, 120) // a column around a sized scroll container
}

// A box sized by its aspect ratio counts that size, and clipping alone
// (overflow: hidden) keeps its content's minimum: cards of covers in a grid,
// and a clipped title, hold their place in a short scrolling column.
@(test)
ratio_and_clipped_boxes_hold_their_container_open :: proc(t: ^testing.T) {
	ui := new_ui(`
#page { height: 200px; overflow: auto }
#grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(100px, 1fr)); gap: 10px }
.cover { aspect-ratio: 1; overflow: hidden; position: relative; border-radius: 8px }
.art { position: absolute; inset: 0 }
#title { overflow: hidden; white-space: pre; text-overflow: ellipsis; font-size: 40px }
#list { overflow: auto }
#more { height: 600px }
`, {400, 400})
	defer gler.destroy(ui)
	cards := make([]gler.Desc, 6, context.temp_allocator)
	for &c in cards do c = gler.col(class = "card", children = {gler.col(class = "cover", children = {gler.col(class = "art")}), gler.text("Name")})
	gler.mount(ui, gler.col(id = "page", children = {
		gler.col(id = "head", children = {gler.text("A long clipped title", id = "title")}),
		gler.col(id = "body", children = {gler.col(id = "grid", children = cards)}),
		gler.col(id = "stack", children = {gler.col(id = "list", children = {gler.col(id = "more")})}),
	}))
	gler.update(ui)
	cover := gler.children(ui, gler.children(ui, gler.find(ui, "grid"))[0])[0]
	r := gler.rect(ui, cover)
	testing.expect(t, r.w > 100 && r.h == r.w, "a square cover")
	card := gler.rect(ui, gler.parent(ui, cover) or_else {})
	grid := gler.rect(ui, gler.find(ui, "grid"))
	testing.expectf(t, grid.h >= 2 * card.h + 10 && card.h > r.h, "two rows of whole cards: grid %v, card %v", grid, card)
	testing.expectf(t, gler.rect(ui, gler.find(ui, "head")).h >= 40, "the clipped title keeps its line: %v", gler.rect(ui, gler.find(ui, "head")))
	// A scrolling box with no size still adds only its edges.
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "stack")).h, 0)
}

@(test)
layout_flex_factors_below_one_hand_out_a_fraction :: proc(t: ^testing.T) {
	// 300px free, flex-grow 0.5: half of it (Chromium: width 250), not all.
	grow := new_ui("#root { flex-direction: row; align-items: flex-start } #a { width: 100px; height: 10px; flex-grow: 0.5 }", {400, 300})
	defer gler.destroy(grow)
	root := gler.mount(grow, gler.row(id = "root"))
	gler.add(grow, root, gler.col(id = "a"))
	gler.update(grow)
	expect_rect(t, grow, "a", {0, 0, 250, 10})

	// Two items, factors 0.25 and 0.25: half of the 200px free space, 1:1.
	two := new_ui("#root { flex-direction: row; align-items: flex-start; width: 300px } #a, #b { width: 50px; height: 10px; flex-grow: 0.25 }", {400, 300})
	defer gler.destroy(two)
	root = gler.mount(two, gler.row(id = "root", children = {gler.col(id = "a"), gler.col(id = "b")}))
	gler.update(two)
	expect_rect(t, two, "a", {0, 0, 100, 10})
	expect_rect(t, two, "b", {100, 0, 100, 10})

	// flex-shrink 0.5 on a 500px item in 400px: shrinks by half of the 100px (450).
	shrink := new_ui("#root { flex-direction: row; align-items: flex-start } #a { width: 500px; height: 10px; flex-shrink: 0.5 }", {400, 300})
	defer gler.destroy(shrink)
	root = gler.mount(shrink, gler.row(id = "root"))
	gler.add(shrink, root, gler.col(id = "a"))
	gler.update(shrink)
	expect_rect(t, shrink, "a", {0, 0, 450, 10})

	// Factors that add up to 1 still use all of it.
	full := new_ui("#root { flex-direction: row; align-items: flex-start } #a { width: 100px; height: 10px; flex-grow: 1 }", {400, 300})
	defer gler.destroy(full)
	root = gler.mount(full, gler.row(id = "root"))
	gler.add(full, root, gler.col(id = "a"))
	gler.update(full)
	expect_rect(t, full, "a", {0, 0, 400, 10})
}

@(test)
layout_min_width_lowers_the_items_minimum_not_its_containers :: proc(t: ^testing.T) {
	// A flex row in an auto grid track: `min-width` below its clipped item's
	// content lets the item shrink, but the row's own minimum holds the
	// content whole, so the track does too (checked in Chromium).
	for item_css in ([]string{"min-width: 0", "min-width: auto", "min-width: 150px"}) {
		ui := new_ui(strings.concatenate({`#root { align-items: flex-start } #g { display: grid; width: 100px; grid-template-columns: auto }
#r { flex-direction: row; height: 10px } #in { width: 200px; height: 10px; flex-shrink: 0 } #a { overflow: hidden; height: 10px; `, item_css, " }"}, context.temp_allocator))
		defer gler.destroy(ui)
		root := gler.mount(ui, gler.col(id = "root"))
		g := gler.add(ui, root, gler.col(id = "g"))
		r := gler.add(ui, g, gler.row(id = "r"))
		a := gler.add(ui, r, gler.col(id = "a"))
		gler.add(ui, a, gler.col(id = "in"))
		gler.update(ui)
		expect_rect(t, ui, "r", {0, 0, 200, 10})
		expect_rect(t, ui, "a", {0, 0, 200, 10})
	}
	// With `min-width: 0` on the row as well, both shrink.
	ui := new_ui(`#g { display: grid; width: 100px; grid-template-columns: auto } #r { flex-direction: row; min-width: 0 }
#in { width: 200px; height: 10px; flex-shrink: 0 } #a { overflow: hidden; height: 10px; min-width: 0 }`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "g", children = {gler.row(id = "r", children = {gler.col(id = "a", children = {gler.col(id = "in")})})}))
	gler.update(ui)
	expect_rect(t, ui, "a", {0, 0, 100, 10})
}

// A percentage max-width caps the automatic minimum size too: a wide child
// does not hold its item open past the cap.
@(test)
percent_max_width_caps_the_automatic_minimum :: proc(t: ^testing.T) {
	ui := new_ui(`
#row { flex-direction: row; width: 300px; align-items: flex-start }
#a { max-width: 50% }
#inner { width: 200px; height: 10px; flex-shrink: 0 }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "row", children = {gler.col(id = "a", children = {gler.col(id = "inner")})}))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "a")).w, 150)
}

// flex-basis sizes an auto item in the container's measure too.
@(test)
flex_basis_counts_when_the_container_sizes_to_its_content :: proc(t: ^testing.T) {
	ui := new_ui(`
#wrap { align-items: flex-start }
#row { flex-direction: row; gap: 10px; align-items: flex-start }
.it { flex: 0 0 40px; height: 10px }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "wrap", children = {gler.row(id = "row", children = {gler.col(class = "it"), gler.col(class = "it")})}))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "row")).w, 90)
}

// In an rtl row the margins keep their physical sides.
@(test)
rtl_row_keeps_margins_on_their_sides :: proc(t: ^testing.T) {
	ui := new_ui(`
#row { direction: rtl; width: 200px; align-items: flex-start }
#a { width: 50px; height: 10px; margin-left: 10px }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "wrap", children = {gler.row(id = "row", children = {gler.col(id = "a")})}))
	gler.update(ui)
	// The item sits at the right edge with its 10px left margin beside it.
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "a")).x, 150)
}

// An rtl box starts its content at the right and scrolls leftward.
@(test)
rtl_overflow_scrolls :: proc(t: ^testing.T) {
	ui := new_ui(`
#box { direction: rtl; flex-direction: row; width: 100px; height: 20px; overflow-x: auto; align-items: flex-start }
.it { width: 80px; height: 10px; flex-shrink: 0 }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "wrap", children = {gler.row(id = "box", children = {gler.col(id = "a", class = "it"), gler.col(id = "b", class = "it")})}))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "a")).x, 20) // first item at the right edge
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "b")).x, -60)
	gler.scroll_to(ui, gler.find(ui, "box"), {1000, 0})
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, gler.find(ui, "box")).x, 60)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "b")).x, 0)
}

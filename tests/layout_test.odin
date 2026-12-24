package skald_tests

import "core:strings"
import "core:testing"
import sk "../skald"

expect_rect :: proc(t: ^testing.T, ui: ^sk.UI, id: string, want: sk.Rect, loc := #caller_location) {
	got := sk.rect(ui, sk.find(ui, id))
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "bar", children = {sk.col(id = "a"), sk.col(id = "b"), sk.col(id = "c"), sk.col(id = "d")}))
	sk.update(ui)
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.col(id = "box"),
		sk.row(id = "row", children = {sk.col(id = "r1"), sk.col(id = "r2"), sk.col(id = "r3")}),
	}))
	sk.update(ui)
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "half"), sk.col(id = "full"), sk.col(id = "gone"), sk.col(id = "after")}))
	sk.update(ui)
	expect_rect(t, ui, "half", {20, 20, 180, 10})
	expect_rect(t, ui, "full", {20, 30, 360, 10}) // stretched across the content box
	expect_rect(t, ui, "after", {20, 40, 360, 5})
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "gone")).h, 0)
}

@(test)
layout_text_wraps_or_keeps_its_width :: proc(t: ^testing.T) {
	ui := new_ui(`
#row { flex-direction: row; width: 60px; align-items: flex-start }
#label { font-size: 20px; white-space: pre }
#filler { width: 100px; height: 4px }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.row(id = "row", children = {sk.text("Hello world", id = "label"), sk.col(id = "filler")}))
	sk.update(ui)
	label := sk.rect(ui, sk.find(ui, "label"))
	filler := sk.rect(ui, sk.find(ui, "filler"))
	testing.expectf(t, label.w > 80 && label.w < 140, "label width %v", label.w)
	testing.expectf(t, label.h > 20 && label.h < 30, "label height %v", label.h)
	// white-space: pre: the text keeps its width; the empty box shrinks to its
	// automatic minimum (0).
	testing.expect_value(t, filler.x, label.x + label.w)
	testing.expect_value(t, filler.w, 0)

	before := label.w
	sk.set_text(ui, sk.find(ui, "label"), "Hi")
	sk.update(ui)
	testing.expect(t, sk.rect(ui, sk.find(ui, "label")).w < before)

	// pre-wrap (the initial value): it shrinks to its longest word and wraps
	// onto two lines; the filler gets the rest of the row.
	sk.set_text(ui, sk.find(ui, "label"), "Hello world")
	sk.add_stylesheet(ui, "wrap.css", `#label { white-space: pre-wrap }`)
	sk.update(ui)
	wrapped := sk.rect(ui, sk.find(ui, "label"))
	testing.expectf(t, wrapped.w > 40 && wrapped.w < 60, "wrapped width %v", wrapped.w)
	testing.expectf(t, wrapped.h > 2 * label.h - 1 && wrapped.h < 2 * label.h + 1, "wrapped height %v (one line %v)", wrapped.h, label.h)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "filler")).w, 60 - wrapped.w)
}

// A clipping item with a definite size counts that size in its container's
// minimum, in either axis: a row holding a 220px clipped cover keeps its
// height when the scrolling column around it is short (as in CSS).
@(test)
clipping_items_with_a_size_hold_their_container_open :: proc(t: ^testing.T) {
	ui := new_ui(`#view { height: 300px; overflow: auto } #hero { padding: 56px 28px 24px; align-items: flex-end } .cover { width: 220px; height: 220px; overflow: hidden } #list { height: 120px; overflow: auto } #more { height: 600px }`, {400, 400})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "view", children = {
		sk.row(id = "hero", children = {sk.col(class = "cover"), sk.col(children = {sk.text("Title")})}),
		sk.col(id = "stack", children = {sk.col(id = "list", children = {sk.col(id = "more")})}),
	}))
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "hero")).h, 300) // 220 + 56 + 24
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "stack")).h, 120) // a column around a sized scroll container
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
	defer sk.destroy(ui)
	cards := make([]sk.Desc, 6, context.temp_allocator)
	for &c in cards do c = sk.col(class = "card", children = {sk.col(class = "cover", children = {sk.col(class = "art")}), sk.text("Name")})
	sk.mount(ui, sk.col(id = "page", children = {
		sk.col(id = "head", children = {sk.text("A long clipped title", id = "title")}),
		sk.col(id = "body", children = {sk.col(id = "grid", children = cards)}),
		sk.col(id = "stack", children = {sk.col(id = "list", children = {sk.col(id = "more")})}),
	}))
	sk.update(ui)
	cover := sk.children(ui, sk.children(ui, sk.find(ui, "grid"))[0])[0]
	r := sk.rect(ui, cover)
	testing.expect(t, r.w > 100 && r.h == r.w, "a square cover")
	card := sk.rect(ui, sk.parent(ui, cover) or_else {})
	grid := sk.rect(ui, sk.find(ui, "grid"))
	testing.expectf(t, grid.h >= 2 * card.h + 10 && card.h > r.h, "two rows of whole cards: grid %v, card %v", grid, card)
	testing.expectf(t, sk.rect(ui, sk.find(ui, "head")).h >= 40, "the clipped title keeps its line: %v", sk.rect(ui, sk.find(ui, "head")))
	// A scrolling box with no size still adds only its edges.
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "stack")).h, 0)
}

@(test)
layout_flex_factors_below_one_hand_out_a_fraction :: proc(t: ^testing.T) {
	// 300px free, flex-grow 0.5: half of it (Chromium: width 250), not all.
	grow := new_ui("#root { flex-direction: row; align-items: flex-start } #a { width: 100px; height: 10px; flex-grow: 0.5 }", {400, 300})
	defer sk.destroy(grow)
	root := sk.mount(grow, sk.row(id = "root"))
	sk.add(grow, root, sk.col(id = "a"))
	sk.update(grow)
	expect_rect(t, grow, "a", {0, 0, 250, 10})

	// Two items, factors 0.25 and 0.25: half of the 200px free space, 1:1.
	two := new_ui("#root { flex-direction: row; align-items: flex-start; width: 300px } #a, #b { width: 50px; height: 10px; flex-grow: 0.25 }", {400, 300})
	defer sk.destroy(two)
	root = sk.mount(two, sk.row(id = "root", children = {sk.col(id = "a"), sk.col(id = "b")}))
	sk.update(two)
	expect_rect(t, two, "a", {0, 0, 100, 10})
	expect_rect(t, two, "b", {100, 0, 100, 10})

	// flex-shrink 0.5 on a 500px item in 400px: shrinks by half of the 100px (450).
	shrink := new_ui("#root { flex-direction: row; align-items: flex-start } #a { width: 500px; height: 10px; flex-shrink: 0.5 }", {400, 300})
	defer sk.destroy(shrink)
	root = sk.mount(shrink, sk.row(id = "root"))
	sk.add(shrink, root, sk.col(id = "a"))
	sk.update(shrink)
	expect_rect(t, shrink, "a", {0, 0, 450, 10})

	// Factors that add up to 1 still use all of it.
	full := new_ui("#root { flex-direction: row; align-items: flex-start } #a { width: 100px; height: 10px; flex-grow: 1 }", {400, 300})
	defer sk.destroy(full)
	root = sk.mount(full, sk.row(id = "root"))
	sk.add(full, root, sk.col(id = "a"))
	sk.update(full)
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
		defer sk.destroy(ui)
		root := sk.mount(ui, sk.col(id = "root"))
		g := sk.add(ui, root, sk.col(id = "g"))
		r := sk.add(ui, g, sk.row(id = "r"))
		a := sk.add(ui, r, sk.col(id = "a"))
		sk.add(ui, a, sk.col(id = "in"))
		sk.update(ui)
		expect_rect(t, ui, "r", {0, 0, 200, 10})
		expect_rect(t, ui, "a", {0, 0, 200, 10})
	}
	// With `min-width: 0` on the row as well, both shrink.
	ui := new_ui(`#g { display: grid; width: 100px; grid-template-columns: auto } #r { flex-direction: row; min-width: 0 }
#in { width: 200px; height: 10px; flex-shrink: 0 } #a { overflow: hidden; height: 10px; min-width: 0 }`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "g", children = {sk.row(id = "r", children = {sk.col(id = "a", children = {sk.col(id = "in")})})}))
	sk.update(ui)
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "row", children = {sk.col(id = "a", children = {sk.col(id = "inner")})}))
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "a")).w, 150)
}

// flex-basis sizes an auto item in the container's measure too.
@(test)
flex_basis_counts_when_the_container_sizes_to_its_content :: proc(t: ^testing.T) {
	ui := new_ui(`
#wrap { align-items: flex-start }
#row { flex-direction: row; gap: 10px; align-items: flex-start }
.it { flex: 0 0 40px; height: 10px }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "wrap", children = {sk.row(id = "row", children = {sk.col(class = "it"), sk.col(class = "it")})}))
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "row")).w, 90)
}

// In an rtl row the margins keep their physical sides.
@(test)
rtl_row_keeps_margins_on_their_sides :: proc(t: ^testing.T) {
	ui := new_ui(`
#row { direction: rtl; width: 200px; align-items: flex-start }
#a { width: 50px; height: 10px; margin-left: 10px }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "wrap", children = {sk.row(id = "row", children = {sk.col(id = "a")})}))
	sk.update(ui)
	// The item sits at the right edge with its 10px left margin beside it.
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "a")).x, 150)
}

// An rtl box starts its content at the right and scrolls leftward.
@(test)
rtl_overflow_scrolls :: proc(t: ^testing.T) {
	ui := new_ui(`
#box { direction: rtl; flex-direction: row; width: 100px; height: 20px; overflow-x: auto; align-items: flex-start }
.it { width: 80px; height: 10px; flex-shrink: 0 }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "wrap", children = {sk.row(id = "box", children = {sk.col(id = "a", class = "it"), sk.col(id = "b", class = "it")})}))
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "a")).x, 20) // first item at the right edge
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "b")).x, -60)
	sk.scroll_to(ui, sk.find(ui, "box"), {1000, 0})
	sk.update(ui)
	testing.expect_value(t, sk.scroll_offset(ui, sk.find(ui, "box")).x, 60)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "b")).x, 0)
}

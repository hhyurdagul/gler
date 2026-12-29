package gler_tests

import "core:fmt"
import "core:testing"
import "../gler"
import raster "../gler/raster"

// The color at (x, y) of the UI as it shows.
@(private = "file")
shown :: proc(ui: ^gler.UI, x, y: int) -> [4]u8 {
	c := gler.render(ui, context.temp_allocator)
	return c.pixels[y * c.w + x]
}

@(private = "file")
same_picture :: proc(a, b: raster.Canvas) -> bool {
	if len(a.pixels) != len(b.pixels) do return false
	for p, k in a.pixels do if p != b.pixels[k] do return false
	return true
}

@(private = "file")
step :: proc(ui: ^gler.UI, ms: i64) {
	gler.step_clock(ui, ms)
	gler.update(ui)
}

@(private = "file")
WHITE :: [4]u8{255, 255, 255, 255}
@(private = "file")
BLACK :: [4]u8{0, 0, 0, 255}

@(private = "file")
LEAVE_CSS :: `
:root { background: #ffffff }
@keyframes goes { to { opacity: 0 } }
@keyframes slips { to { translate: 40px 0 } }
popover:open, dialog:open, .box { padding: 0; border: none; border-radius: 0; box-shadow: none; background: #000000; width: 60px; height: 40px; flex: none }
popover, dialog, .box { leave-animation: goes 100ms linear }
.hidden { display: none }
`

// A popover that closes is closed at once (the pointer reaches what is under
// it), and its picture fades.
@(test)
leave_popover_fades_after_it_closed :: proc(t: ^testing.T) {
	ui := new_ui(LEAVE_CSS)
	defer gler.destroy(ui)
	pop: gler.Node
	gler.mount(ui, gler.col(id = "under", children = {gler.popover(id = "pop", ref = &pop)}))
	gler.update(ui)
	before := gler.render(ui, context.temp_allocator)
	gler.open_popover_at(ui, pop, {100, 100})
	testing.expect_value(t, shown(ui, 120, 120), BLACK)

	gler.close_popover(ui, pop)
	testing.expect(t, !gler.is_popover_open(ui, pop))
	testing.expect_value(t, shown(ui, 120, 120), BLACK) // from how it showed
	under, _ := gler.node_at(ui, {120, 120})
	testing.expect(t, under != pop)
	step(ui, 50)
	half := shown(ui, 120, 120)
	testing.expectf(t, half.r > 118 && half.r < 138, "half way: %v", half)
	step(ui, 50)
	testing.expect(t, same_picture(gler.render(ui, context.temp_allocator), before))
	testing.expect_value(t, len(ui.leaving), 0)

	// Opened again while it goes: the picture goes at once.
	gler.open_popover_at(ui, pop, {100, 100})
	gler.render(ui, context.temp_allocator)
	gler.close_popover(ui, pop)
	step(ui, 50)
	testing.expect_value(t, len(ui.leaving), 1)
	gler.open_popover_at(ui, pop, {200, 100})
	gler.update(ui)
	testing.expect_value(t, len(ui.leaving), 0)
	testing.expect_value(t, shown(ui, 120, 120), WHITE)
	// `clock settle` ends it, as it ends animations.
	gler.close_popover(ui, pop)
	gler.settle_clock(ui)
	gler.update(ui)
	testing.expect_value(t, len(ui.leaving), 0)
}

// A dialog fades with its backdrop, which does not move with it.
@(test)
leave_dialog_with_its_backdrop :: proc(t: ^testing.T) {
	ui := new_ui(LEAVE_CSS)
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "more", "dialog { leave-animation: slips 100ms linear } dialog::backdrop { background-color: #808080 }")
	d: gler.Node
	gler.mount(ui, gler.col(children = {gler.dialog(id = "d", ref = &d)}))
	gler.open_dialog(ui, d)
	gler.update(ui)
	r := gler.rect(ui, d)
	x, y := int(r.x), int(r.y) + 20
	testing.expect_value(t, shown(ui, x + 5, y), BLACK)
	testing.expect_value(t, shown(ui, 3, 3), [4]u8{128, 128, 128, 255})
	gler.close_dialog(ui, d)
	step(ui, 50)
	testing.expect_value(t, shown(ui, x + 5, y), [4]u8{128, 128, 128, 255}) // 20px on
	testing.expect_value(t, shown(ui, x + 70, y), BLACK)
	testing.expect_value(t, shown(ui, 3, 3), [4]u8{128, 128, 128, 255})
	step(ui, 60)
	testing.expect_value(t, shown(ui, x + 70, y), WHITE)

	// Fading in it comes with the dialog, too.
	gler.add_stylesheet(ui, "in", "@keyframes shows { from { opacity: 0 } } dialog:open { animation: shows 100ms linear }")
	gler.open_dialog(ui, d)
	gler.update(ui)
	testing.expect_value(t, shown(ui, 3, 3), WHITE)
	step(ui, 50)
	half := shown(ui, 3, 3)
	testing.expectf(t, half.r > 185 && half.r < 198, "half way: %v", half)
	step(ui, 50)
	testing.expect_value(t, shown(ui, 3, 3), [4]u8{128, 128, 128, 255})
}

// What is removed or hidden leaves a picture, cut by what cut it; the tree
// is as after the change at once.
@(test)
leave_removed_and_hidden :: proc(t: ^testing.T) {
	ui := new_ui(LEAVE_CSS + "#list { height: 60px; width: 100px; overflow: auto } #inner { width: 60px; height: 30px; flex: none; background: #ff0000 }")
	defer gler.destroy(ui)
	list, a, b: gler.Node
	gler.mount(ui, gler.col(children = {gler.col(id = "list", ref = &list, children = {
		gler.col(class = "box", ref = &a, children = {gler.col(id = "inner")}), gler.col(class = "box", ref = &b),
	})}))
	gler.update(ui)
	testing.expect_value(t, shown(ui, 10, 50), BLACK)
	gler.remove(ui, b)
	testing.expect_value(t, gler.child_count(ui, list), 1)
	testing.expect_value(t, shown(ui, 10, 50), BLACK)
	testing.expect_value(t, shown(ui, 10, 70), WHITE) // (the list cut it there)
	step(ui, 50)
	testing.expect(t, shown(ui, 10, 50) != WHITE)
	step(ui, 50)
	testing.expect_value(t, shown(ui, 10, 50), WHITE)

	gler.set_class(ui, a, "hidden", true)
	gler.update(ui)
	testing.expect_value(t, shown(ui, 10, 10), [4]u8{255, 0, 0, 255})
	step(ui, 50)
	testing.expect(t, shown(ui, 10, 10) != WHITE)
	gler.set_class(ui, a, "hidden", false) // shows again: only itself
	gler.update(ui)
	testing.expect_value(t, len(ui.leaving), 0)
	testing.expect_value(t, shown(ui, 10, 10), [4]u8{255, 0, 0, 255})
}

// Nothing is kept of what never showed, of what is under a dialog, nor an
// image that went; a picture whose text changed in the same moment is made
// of what is known.
@(test)
leave_only_what_showed :: proc(t: ^testing.T) {
	ui := new_ui(LEAVE_CSS + "text { leave-animation: goes 100ms }")
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(children = {gler.dialog(id = "d")}))
	n := gler.add(ui, root, gler.col(class = "box"))
	gler.update(ui)
	gler.remove(ui, n) // no frame was drawn yet
	testing.expect_value(t, len(ui.leaving), 0)
	gler.render(ui, context.temp_allocator)
	n = gler.add(ui, root, gler.col(class = "box"))
	gler.remove(ui, n) // nor was it laid out
	testing.expect_value(t, len(ui.leaving), 0)

	n = gler.add(ui, root, gler.col(class = "box"))
	gler.open_dialog(ui, gler.find(ui, "d"))
	gler.render(ui, context.temp_allocator)
	gler.remove(ui, n)
	testing.expect_value(t, len(ui.leaving), 0)
	gler.close_dialog(ui, gler.find(ui, "d"))
	gler.settle_clock(ui)

	pixels := make([]u8, 16, context.temp_allocator)
	for &p in pixels do p = 255
	testing.expect_value(t, gler.add_rgba_image(ui, "dot", 2, 2, pixels), "")
	n = gler.add(ui, root, gler.col(class = "box", children = {gler.image("dot")}))
	gler.render(ui, context.temp_allocator)
	gler.remove(ui, n)
	testing.expect_value(t, len(ui.leaving), 1)
	gler.remove_image(ui, "dot")
	testing.expect_value(t, len(ui.leaving), 0)

	n = gler.add(ui, root, gler.text("a long text that wraps over several lines of the window, as long as it is the text"))
	gler.render(ui, context.temp_allocator)
	gler.set_text(ui, n, "x")
	gler.remove(ui, n)
	gler.render(ui, context.temp_allocator)
	para := gler.add(ui, root, gler.para(children = {gler.span("Some words "), gler.span("in spans", class = "b")}))
	gler.render(ui, context.temp_allocator)
	last, _ := gler.last_child(ui, para)
	gler.remove(ui, last)
	gler.remove(ui, para)
	gler.render(ui, context.temp_allocator)
}

@(test)
leave_animation_errors :: proc(t: ^testing.T) {
	for v in ([]string{"goes", "goes 100ms, goes 50ms", "goes 100ms 50ms", "100ms", "a b 10ms", "goes -5ms"}) {
		ui := new_ui()
		defer gler.destroy(ui)
		gler.add_stylesheet(ui, "x", fmt.tprintf(".a {{ leave-animation: %s }}", v))
		if v == "goes" do testing.expect_value(t, len(gler.style_errors(ui)), 0) // (no time: none)
		else do testing.expectf(t, len(gler.style_errors(ui)) == 1, "%q: %v", v, gler.style_errors(ui))
	}
}

// Every kind of command a picture holds draws alike on the GPU, moved and scaled.
@(test)
leave_gpu_matches_cpu :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #20242c; color: #e8e8e8 }
@keyframes goes { to { opacity: 0.2; translate: 13px 7px; scale: 0.9 } }
@keyframes slips { to { opacity: 0.5; translate: 20px 10px } }
.card { width: 200px; padding: 10px; gap: 6px; overflow: hidden; border-radius: 12px; background: linear-gradient(30deg, #c33, #36c); box-shadow: 0 4px 12px #000; leave-animation: goes 100ms linear }
.flat { leave-animation: slips 100ms linear }
.star { width: 40px; height: 40px; background: #f0c040; clip-path: polygon(50% 0, 98% 35%, 21% 91%) }
.soft { width: 40px; height: 20px; background: #fff; filter: blur(3px); opacity: 0.8 }
.turned { rotate: 8deg }
.scroll { height: 30px; overflow: auto; border-radius: 8px; background: #303540 }
`, {420, 420})
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col())
	cards: [2]gler.Node
	for &c, k in cards do c = gler.add(ui, root, gler.col(class = "card" if k == 0 else "card flat", children = {
		gler.text("Words that go"), gler.text("turned", class = "turned"), gler.col(class = "star"), gler.col(class = "soft"),
		gler.col(class = "scroll", children = {gler.text("one"), gler.text("two"), gler.text("three")}),
	}))
	gler.render(ui, context.temp_allocator)
	for c in cards do gler.remove(ui, c)
	gler.update(ui)
	gpu_matches_cpu(t, ui, "at the start", tolerance = 3)
	step(ui, 50)
	gpu_matches_cpu(t, ui, "half way", tolerance = 3)
	testing.expect_value(t, len(ui.leaving), 2)
}

// --- animate_changes ---

@(private = "file")
ROWS_CSS :: `
:root { background: #ffffff }
.r { width: 50px; height: 20px; flex: none }
#a { background: #ff0000; width: 80px } #b { background: #00ff00 } #c { background: #0000ff } #n { background: #000000 }
.lane { width: 50px }
`

@(private = "file")
RED :: [4]u8{255, 0, 0, 255}
@(private = "file")
GREEN :: [4]u8{0, 255, 0, 255}
@(private = "file")
BLUE :: [4]u8{0, 0, 255, 255}

@(private = "file")
rows :: proc(ui: ^gler.UI) -> gler.Node {
	return gler.mount(ui, gler.col(id = "rows", children = {gler.col(id = "a", class = "r"), gler.col(id = "b", class = "r"), gler.col(id = "c", class = "r")}))
}

// Moved nodes have their new place at once and are drawn on their way to it.
@(test)
changes_slide_to_their_place :: proc(t: ^testing.T) {
	ui := new_ui(ROWS_CSS)
	defer gler.destroy(ui)
	box := rows(ui)
	gler.render(ui, context.temp_allocator)
	a := gler.find(ui, "a")
	gler.animate_changes(ui, box, 100)
	gler.move_node(ui, a, box, 2)
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, a).y, 40)
	testing.expect_value(t, shown(ui, 10, 10), RED) // where it was
	testing.expect_value(t, shown(ui, 10, 30), GREEN)
	testing.expect_value(t, shown(ui, 10, 50), BLUE)
	step(ui, 20)
	testing.expect_value(t, gler.transitions_running(ui, a), 1)

	// Moved back on the way: from where it shows.
	on_its_way := gler.render(ui, context.temp_allocator)
	gler.animate_changes(ui, box, 100)
	gler.move_node(ui, a, box, 0)
	gler.update(ui)
	now := gler.render(ui, context.temp_allocator)
	for y in 0 ..< 70 do testing.expect_value(t, now.pixels[y * now.w + 70], on_its_way.pixels[y * now.w + 70]) // (where only `a` is)
	step(ui, 100)
	testing.expect_value(t, shown(ui, 10, 10), RED)
	testing.expect_value(t, shown(ui, 10, 30), GREEN)
	testing.expect_value(t, gler.transitions_running(ui, a), 0)
	for ev in gler.poll(ui) do testing.expectf(t, ev.kind != .Transition_End, "%v", ev)

	// Without it a change shows at once; so does one with less motion.
	gler.move_node(ui, a, box, 2)
	gler.update(ui)
	testing.expect_value(t, shown(ui, 10, 50), RED)
	testing.expect_value(t, gler.emulate_media(ui, "prefers-reduced-motion", "reduce"), "")
	gler.animate_changes(ui, box, 100)
	gler.move_node(ui, a, box, 0)
	gler.update(ui)
	testing.expect_value(t, shown(ui, 10, 10), RED)
}

// New nodes fade in, removed ones out, and what is in a moved node comes along.
@(test)
changes_new_gone_and_nested :: proc(t: ^testing.T) {
	ui := new_ui(ROWS_CSS)
	defer gler.destroy(ui)
	box := rows(ui)
	gler.add(ui, gler.find(ui, "b"), gler.col(id = "n", class = "r"))
	gler.render(ui, context.temp_allocator)
	gler.animate_changes(ui, box, 100)
	gler.remove(ui, gler.find(ui, "a"))
	gler.update(ui)
	testing.expect_value(t, shown(ui, 10, 10), RED) // its picture
	testing.expect_value(t, shown(ui, 10, 30), BLACK) // b's child, with b
	testing.expect_value(t, gler.transitions_running(ui, gler.find(ui, "b")), 1)
	testing.expect_value(t, gler.transitions_running(ui, gler.find(ui, "n")), 0)
	gler.settle_clock(ui)
	testing.expect_value(t, shown(ui, 10, 10), BLACK)

	gler.animate_changes(ui, box, 100)
	gler.insert_at(ui, box, 0, gler.col(id = "a", class = "r"))
	gler.update(ui)
	testing.expect_value(t, shown(ui, 10, 10), BLACK) // the new one shows nothing yet, b slides
	gler.settle_clock(ui)
	testing.expect_value(t, shown(ui, 10, 10), RED)
	testing.expect_value(t, shown(ui, 10, 30), BLACK)
}

// A node that goes to another parent comes from where it was; scrolling is
// no move, and a change that never came leaves nothing behind.
@(test)
changes_across_parents_and_scrolling :: proc(t: ^testing.T) {
	ui := new_ui(ROWS_CSS + "#lanes { height: 50px; overflow: auto } #tall { height: 300px; flex: none }")
	defer gler.destroy(ui)
	lanes := gler.mount(ui, gler.col(id = "lanes", children = {
		gler.row(children = {gler.col(id = "l", class = "lane", children = {gler.col(id = "a", class = "r")}), gler.col(id = "r", class = "lane")}), gler.col(id = "tall"),
	}))
	gler.render(ui, context.temp_allocator)
	a := gler.find(ui, "a")
	gler.animate_changes(ui, lanes, 100)
	gler.move_node(ui, a, gler.find(ui, "r"))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, a).x, 50)
	testing.expect_value(t, shown(ui, 10, 10), RED)
	step(ui, 100)
	testing.expect_value(t, shown(ui, 60, 10), RED)

	gler.animate_changes(ui, lanes, 100)
	gler.scroll_to(ui, lanes, {0, 10})
	gler.update(ui)
	testing.expect_value(t, gler.transitions_running(ui, a), 0)
	testing.expect_value(t, shown(ui, 60, 15), WHITE)
	gler.animate_changes(ui, lanes, 100)
	gler.update(ui)
	gler.move_node(ui, a, gler.find(ui, "l")) // (after an update without a change)
	gler.update(ui)
	testing.expect_value(t, gler.transitions_running(ui, a), 0)
}

// Rows that stepped aside with a `translate` (one still on its way) settle
// from where they show, when the change they made room for comes.
@(test)
changes_from_what_a_translate_shows :: proc(t: ^testing.T) {
	ui := new_ui(ROWS_CSS + ".r { transition: translate 100ms linear } .up { translate: 0 -20px } .held { translate: 0 33px; transition: none }")
	defer gler.destroy(ui)
	box := rows(ui)
	gler.render(ui, context.temp_allocator)
	a, b := gler.find(ui, "a"), gler.find(ui, "b")
	gler.set_class(ui, a, "held", true)
	gler.set_class(ui, b, "up", true)
	gler.update(ui)
	step(ui, 50)
	testing.expect_value(t, shown(ui, 10, 12), GREEN) // half way up
	testing.expect_value(t, shown(ui, 10, 8), WHITE)
	testing.expect_value(t, shown(ui, 70, 34), RED)

	gler.animate_changes(ui, box, 100)
	gler.set_class(ui, a, "held", false)
	gler.set_class(ui, b, "up", false)
	gler.move_node(ui, a, box, 1)
	gler.update(ui)
	testing.expect_value(t, shown(ui, 10, 12), GREEN)
	testing.expect_value(t, shown(ui, 10, 8), WHITE)
	testing.expect_value(t, shown(ui, 70, 34), RED)
	testing.expect_value(t, shown(ui, 70, 31), WHITE)
	step(ui, 100)
	testing.expect_value(t, shown(ui, 10, 1), GREEN)
	testing.expect_value(t, shown(ui, 70, 21), RED)
	testing.expect_value(t, gler.transitions_running(ui, a) + gler.transitions_running(ui, b), 0)

	// Let go where it was: it goes back from under the pointer.
	gler.set_class(ui, a, "held", true)
	gler.update(ui)
	testing.expect_value(t, shown(ui, 70, 54), RED)
	gler.animate_changes(ui, box, 100)
	gler.set_class(ui, a, "held", false)
	gler.update(ui)
	testing.expect_value(t, shown(ui, 70, 54), RED)
	testing.expect_value(t, shown(ui, 70, 50), WHITE)
	step(ui, 100)
	testing.expect_value(t, shown(ui, 70, 21), RED)
}

// Rows of a virtual list: the ones after those that went slide up, and so do
// the ones that come into view with them; rows that leave the view leave nothing.
@(test)
changes_in_a_list :: proc(t: ^testing.T) {
	ui := new_ui(ROWS_CSS + "#list { height: 100px; width: 100px } .list-row { background: linear-gradient(#ff0000, #0000ff) }")
	defer gler.destroy(ui)
	list := gler.mount(ui, gler.list(50, 20, id = "list"))
	gler.render(ui, context.temp_allocator)
	_ = gler.poll(ui)
	before := gler.render(ui, context.temp_allocator)
	gler.animate_changes(ui, list, 100)
	gler.remove_rows(ui, list, 1, 3)
	gler.update(ui)
	testing.expect_value(t, len(ui.leaving), 3)
	testing.expect(t, same_picture(gler.render(ui, context.temp_allocator), before))
	gler.settle_clock(ui)
	testing.expect(t, same_picture(gler.render(ui, context.temp_allocator), before)) // (the rows look alike)
	gler.animate_changes(ui, list, 100)
	gler.insert_rows(ui, list, 1, 30)
	gler.update(ui)
	testing.expect_value(t, len(ui.leaving), 0)
}

package gler_tests

import "core:fmt"
import "core:mem"
import "core:strings"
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
	gler.update(ui) // (as opening a popover or a dialog does)
	gler.remove(ui, n) // laid out, and no frame showed it there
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

// --- what the first review found ---

// Fills what is freed with 0xff before it goes back: who draws it afterwards shows it.
@(private = "file")
poisoned_free :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	under := (^mem.Allocator)(data)
	if mode == .Free && old_memory != nil && old_size > 0 do mem.set(old_memory, 0xff, old_size)
	return under.procedure(under.data, mode, size, alignment, old_memory, old_size, loc)
}

// The masks a picture draws are not freed under it while other text fills the
// glyph cache past its budget; at twice the budget the picture goes instead,
// so that pictures without end keep no cache growing.
@(test)
leave_keeps_the_masks_it_draws :: proc(t: ^testing.T) {
	under := context.allocator
	context.allocator = mem.Allocator{poisoned_free, &under}
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, ":root { background: #ffffff } @keyframes stays { to { opacity: 1 } } #root { padding-top: 100px } #gone { position: absolute; left: 0; top: 0; font-size: 40px; color: #000000; leave-animation: stays 100s linear } #big { white-space: nowrap }\n")
	SIZES :: 120
	for k in 0 ..< SIZES do fmt.sbprintf(&b, ".s%d {{ font-size: %dpx }}\n", k, 120 + 3 * k)
	ui := new_ui(strings.to_string(b), {1600, 500})
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	gone := gler.add(ui, root, gler.text("Qqzx", id = "gone"))
	gler.render(ui, context.temp_allocator)
	gler.remove(ui, gone)
	gler.update(ui)
	before := gler.render(ui, context.temp_allocator)
	ink := 0
	for y in 0 ..< 70 do for x in 0 ..< 300 do ink += int(before.pixels[y * before.w + x].r < 128)
	testing.expect(t, ink > 200, "the picture shows its text")
	big := gler.add(ui, root, gler.text("ABCDEFGHIJKLMNOP", id = "big"))
	past, most := false, 0
	for k in 0 ..< SIZES {
		gler.set_class(ui, big, fmt.tprintf("s%d", k), true)
		if k > 0 do gler.set_class(ui, big, fmt.tprintf("s%d", k - 1), false)
		gler.update(ui)
		past ||= ui.fonts.glyph_bytes > gler.GLYPH_CACHE_BYTES
		most = max(most, ui.fonts.glyph_bytes)
		if len(ui.leaving) == 0 do break
		after := gler.render(ui, context.temp_allocator)
		differ := 0
		for y in 0 ..< 70 do for x in 0 ..< 300 do differ += int(after.pixels[y * after.w + x] != before.pixels[y * before.w + x])
		if !testing.expectf(t, differ == 0, "after %d sizes of other text %d px of the picture's text changed: its masks were freed", k + 1, differ) do return
	}
	testing.expect(t, past, "the cache went past its budget while the picture showed")
	testing.expect_value(t, len(ui.leaving), 0) // (at twice the budget)
	testing.expectf(t, most < 3 * gler.GLYPH_CACHE_BYTES && ui.fonts.glyph_bytes <= gler.GLYPH_CACHE_BYTES, "the cache grew to %d bytes and holds %d", most, ui.fonts.glyph_bytes)
}

// The px of `c` that `want` takes: x0, y0, x1, y1.
@(private = "file")
bounds_of :: proc(c: raster.Canvas, want: proc(p: [4]u8) -> bool) -> (r: [4]int) {
	r = {c.w, c.h, -1, -1}
	for y in 0 ..< c.h do for x in 0 ..< c.w do if want(c.pixels[y * c.w + x]) do r = {min(r[0], x), min(r[1], y), max(r[2], x), max(r[3], y)}
	return
}

// Text that was drawn through a transform (here half a px) stays in its box
// while the picture shrinks.
@(test)
leave_scaled_text_stays_in_its_box :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
@keyframes shrinks { to { scale: 0.5 } }
#box { position: absolute; left: 250px; top: 150px; width: 100px; height: 40px; background: #ffff00; color: #000000; font-size: 20px; leave-animation: shrinks 100ms linear; translate: 0.5px 0 }
`)
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col())
	box := gler.add(ui, root, gler.col(id = "box", children = {gler.text("HHHH")}))
	gler.render(ui, context.temp_allocator)
	gler.remove(ui, box)
	step(ui, 0)
	step(ui, 50)
	c := gler.render(ui, context.temp_allocator)
	yellow := bounds_of(c, proc(p: [4]u8) -> bool {return p.r > 200 && p.g > 200 && p.b < 100})
	black := bounds_of(c, proc(p: [4]u8) -> bool {return p.r < 90 && p.g < 90 && p.b < 90})
	testing.expect(t, yellow[2] - yellow[0] > 60 && yellow[2] - yellow[0] < 90, "the box is three quarters its size")
	testing.expectf(t, black[2] > 0 && black[0] >= yellow[0] && black[1] >= yellow[1] && black[2] <= yellow[2] && black[3] <= yellow[3], "the text %v left its box %v", black, yellow)
}

// A picture is where its node was among what is painted: under a sticky
// header, under an open popover, and as faint as a parent made it.
@(test)
leave_in_its_parents_place :: proc(t: ^testing.T) {
	ui := new_ui(LEAVE_CSS + `
#list { height: 100px; width: 100px; overflow: auto }
#head { position: sticky; top: 0; height: 20px; flex: none; background: #00ff00 }
.row { height: 20px; flex: none; background: #ff0000; leave-animation: goes 100ms linear }
#dim { opacity: 0.5; width: 60px; margin-left: 200px }
popover:open { background: #0000ff }
`)
	defer gler.destroy(ui)
	kids: [21]gler.Desc
	kids[0] = gler.col(id = "head")
	for k in 1 ..< 21 do kids[k] = gler.col(class = "row", id = fmt.tprintf("r%d", k))
	pop: gler.Node
	gler.mount(ui, gler.col(children = {gler.col(id = "list", children = kids[:]), gler.col(id = "dim", children = {gler.col(class = "box", id = "in-dim")}), gler.popover(id = "pop", ref = &pop)}))
	gler.update(ui)
	gler.scroll_to(ui, gler.find(ui, "list"), {0, 30})
	gler.update(ui)
	testing.expect_value(t, shown(ui, 5, 15), GREEN)
	gler.remove(ui, gler.find(ui, "r2")) // (shows at 10..30, half under the header)
	gler.update(ui)
	testing.expect_value(t, shown(ui, 5, 15), GREEN)
	testing.expect_value(t, shown(ui, 5, 25), RED)
	gler.settle_clock(ui)

	was := shown(ui, 210, 110)
	testing.expect_value(t, was, [4]u8{128, 128, 128, 255})
	gler.remove(ui, gler.find(ui, "in-dim"))
	gler.update(ui)
	testing.expect_value(t, shown(ui, 210, 110), was)
	gler.settle_clock(ui)

	gler.open_popover_at(ui, pop, {20, 40})
	testing.expect_value(t, shown(ui, 30, 50), BLUE)
	gler.remove(ui, gler.find(ui, "r5")) // (at 50..70, under the popover)
	gler.update(ui)
	testing.expect_value(t, len(ui.leaving), 1)
	testing.expect_value(t, shown(ui, 30, 50), BLUE)
	testing.expect_value(t, shown(ui, 90, 55), RED)
}

// Pictures are over each other as what closed was: a menu's under its
// submenu's, and a dialog that closes under another leaves none.
@(test)
leave_as_they_were_over_each_other :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
@keyframes goes { to { opacity: 0 } }
popover, dialog { padding: 0; border: none; border-radius: 0; box-shadow: none; leave-animation: goes 100ms linear }
dialog::backdrop { background-color: transparent }
#p1:open, #a:open { background: #ff0000; width: 100px; height: 100px }
#p2:open, #b:open { background: #0000ff; width: 60px; height: 60px }
`)
	defer gler.destroy(ui)
	p1, p2, a, b: gler.Node
	gler.mount(ui, gler.col(children = {gler.popover(id = "p1", ref = &p1, children = {gler.popover(id = "p2", ref = &p2)}), gler.dialog(id = "a", ref = &a), gler.dialog(id = "b", ref = &b)}))
	gler.update(ui)
	gler.open_popover_at(ui, p1, {20, 20})
	gler.open_popover_at(ui, p2, {60, 60})
	testing.expect_value(t, shown(ui, 90, 90), BLUE)
	gler.close_popover(ui, p1)
	gler.update(ui)
	testing.expect_value(t, len(ui.leaving), 2)
	testing.expect_value(t, shown(ui, 90, 90), BLUE)
	testing.expect_value(t, shown(ui, 30, 30), RED)
	gler.settle_clock(ui)

	gler.open_dialog(ui, a)
	gler.open_dialog(ui, b)
	testing.expect_value(t, shown(ui, 200, 150), BLUE)
	gler.close_dialog(ui, a)
	gler.update(ui)
	testing.expect_value(t, len(ui.leaving), 0)
	testing.expect_value(t, shown(ui, 200, 150), BLUE)
	gler.close_dialog(ui, b)
	testing.expect_value(t, len(ui.leaving), 1)
}

// Of more nodes than fade at once that go in one update none leaves a
// picture, and none of as many new ones fades in; of fewer all do.
@(test)
leave_all_or_none :: proc(t: ^testing.T) {
	ui := new_ui(":root { background: #ffffff } @keyframes goes { to { opacity: 0 } } #grid { flex-wrap: wrap; width: 400px } .cell { width: 20px; height: 20px; flex: none; background: #000000 } .goes { leave-animation: goes 100ms linear }")
	defer gler.destroy(ui)
	grid := gler.mount(ui, gler.row(id = "grid"))
	cells :: proc(ui: ^gler.UI, grid: gler.Node, n: int, class: string) -> (first: gler.Node) {
		for k in 0 ..< n {
			c := gler.add(ui, grid, gler.col(class = class))
			if k == 0 do first = c
		}
		return
	}
	for n in ([]int{120, 100}) {
		cells(ui, grid, n, "cell goes")
		testing.expect_value(t, shown(ui, 10, 10), BLACK)
		gler.clear_children(ui, grid)
		gler.update(ui)
		testing.expect_value(t, len(ui.leaving), 0 if n > 100 else n)
		testing.expect_value(t, shown(ui, 10, 10), WHITE if n > 100 else BLACK)
		testing.expect_value(t, shown(ui, 390, 90), WHITE if n > 100 else BLACK)
		gler.settle_clock(ui)
		gler.update(ui)
	}
	// The next update's leave again.
	cells(ui, grid, 120, "cell goes")
	gler.render(ui, context.temp_allocator)
	gler.clear_children(ui, grid)
	gler.update(ui)
	one := cells(ui, grid, 1, "cell goes")
	gler.render(ui, context.temp_allocator)
	gler.remove(ui, one)
	testing.expect_value(t, len(ui.leaving), 1)
	gler.settle_clock(ui)
	gler.update(ui)

	for n in ([]int{120, 100}) {
		gler.animate_changes(ui, grid, 100)
		first := cells(ui, grid, n, "cell")
		gler.update(ui)
		testing.expect_value(t, gler.transitions_running(ui, first), 0 if n > 100 else 1)
		gler.settle_clock(ui)
		gler.clear_children(ui, grid)
		gler.update(ui)
	}
}

// With less motion asked for nothing leaves a picture, and the ones there go.
@(test)
leave_with_less_motion :: proc(t: ^testing.T) {
	ui := new_ui(LEAVE_CSS)
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(children = {gler.col(class = "box"), gler.col(class = "box")}))
	gler.render(ui, context.temp_allocator)
	first, _ := gler.first_child(ui, root)
	gler.remove(ui, first)
	gler.update(ui)
	testing.expect_value(t, len(ui.leaving), 1)
	testing.expect_value(t, gler.emulate_media(ui, "prefers-reduced-motion", "reduce"), "")
	gler.update(ui)
	testing.expect_value(t, len(ui.leaving), 0)
	gler.render(ui, context.temp_allocator)
	first, _ = gler.first_child(ui, root)
	gler.remove(ui, first)
	testing.expect_value(t, len(ui.leaving), 0)
	testing.expect_value(t, shown(ui, 10, 10), WHITE)
}

// Where a change leaves less to scroll, and the layout takes the offset back,
// what was shown stays where it was and slides; other scrolling is no move
// (changes_across_parents_and_scrolling).
@(test)
changes_where_the_scroll_was_taken_back :: proc(t: ^testing.T) {
	ui := new_ui(":root { background: #ffffff } #list { height: 100px; width: 100px; overflow: auto } .row { height: 20px; flex: none; background: #ff0000 } .row.b { background: #0000ff } #last { background: #000000 }")
	defer gler.destroy(ui)
	kids: [10]gler.Desc
	for &k, n in kids do k = gler.col(class = "row" if n % 2 == 0 else "row b", id = fmt.tprintf("r%d", n) if n < 9 else "last")
	list := gler.mount(ui, gler.col(id = "list", children = kids[:]))
	gler.update(ui)
	gler.scroll_to(ui, list, {0, 100})
	before := gler.render(ui, context.temp_allocator)
	gler.animate_changes(ui, list, 100)
	gler.remove(ui, gler.find(ui, "last"))
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, list).y, 80)
	now := gler.render(ui, context.temp_allocator)
	for y in 0 ..< 100 do for x in 0 ..< 80 { // (beside the scrollbar, which is another)
		if !testing.expectf(t, now.pixels[y * now.w + x] == before.pixels[y * now.w + x], "(%d,%d) shows %v, not %v as before: the rows stay where they were, the one that went as a picture", x, y, now.pixels[y * now.w + x], before.pixels[y * now.w + x]) do return
	}
	testing.expect_value(t, gler.transitions_running(ui, gler.find(ui, "r5")), 1)
	gler.settle_clock(ui)
	testing.expect_value(t, shown(ui, 10, 90), RED) // r8
	testing.expect_value(t, shown(ui, 10, 10), RED) // r4
}

// What is under a still pointer has the hover after rows moved, at once
// without a slide and when the slide ended with one.
@(test)
changes_leave_the_hover_under_the_pointer :: proc(t: ^testing.T) {
	GREY :: [4]u8{136, 136, 136, 255}
	for slide in ([]bool{false, true}) {
		ui := new_ui(ROWS_CSS + ".r:hover { background: #888888 !important }")
		defer gler.destroy(ui)
		box := rows(ui)
		gler.render(ui, context.temp_allocator)
		gler.pointer_move(ui, {10, 30}) // on b
		testing.expect_value(t, shown(ui, 10, 30), GREY)
		if slide do gler.animate_changes(ui, box, 100)
		gler.remove(ui, gler.find(ui, "a"))
		gler.update(ui)
		if slide {
			// Laid out again on the way, what shows under the pointer is b, which goes on.
			gler.animate_changes(ui, box, 100)
			gler.add(ui, box, gler.col(class = "r"))
			gler.update(ui)
			testing.expect_value(t, shown(ui, 10, 30), GREY)
			step(ui, 100)
		}
		testing.expect_value(t, shown(ui, 10, 10), GREEN) // b, where a was
		testing.expect_value(t, shown(ui, 10, 30), GREY) // c, under the pointer now
	}
}

// So it is when nothing is left in its parent, which then is out of view; and
// what was in a popover leaves none when it opened again before a frame showed it.
@(test)
leave_where_nothing_else_shows :: proc(t: ^testing.T) {
	ui := new_ui(LEAVE_CSS + `
#list { height: 100px; width: 100px; overflow: auto }
#head { position: sticky; top: 0; height: 20px; flex: none; background: #00ff00 }
#dim { opacity: 0.5; flex: none }
#tall { height: 400px; flex: none }
`)
	defer gler.destroy(ui)
	list, pop: gler.Node
	gler.mount(ui, gler.col(children = {
		gler.col(id = "list", ref = &list, children = {gler.col(id = "head"), gler.col(id = "dim", children = {gler.col(class = "box", id = "in-dim")}), gler.col(id = "tall")}),
		gler.popover(id = "pop", ref = &pop, children = {gler.col(class = "box")}),
	}))
	gler.update(ui)
	gler.scroll_to(ui, list, {0, 25})
	header, faint := shown(ui, 5, 10), shown(ui, 5, 25)
	testing.expect_value(t, faint, [4]u8{128, 128, 128, 255})
	gler.remove(ui, gler.find(ui, "in-dim")) // (its parent is 5px over the view now, and empty)
	gler.update(ui)
	testing.expect_value(t, len(ui.leaving), 1)
	testing.expect_value(t, shown(ui, 5, 10), header)
	testing.expect_value(t, shown(ui, 5, 25), faint)
	gler.settle_clock(ui)

	gler.open_popover_at(ui, pop, {200, 10})
	gler.render(ui, context.temp_allocator)
	gler.close_popover(ui, pop)
	gler.settle_clock(ui)
	gler.render(ui, context.temp_allocator)
	gler.open_popover_at(ui, pop, {200, 100})
	gler.clear_children(ui, pop)
	testing.expect_value(t, len(ui.leaving), 0)
}

// A box in a scroll box that is placed in one further out does not scroll with
// it: where the change left less to scroll, it does not slide.
@(test)
changes_leave_what_does_not_scroll :: proc(t: ^testing.T) {
	ui := new_ui(ROWS_CSS + "#list { height: 40px; width: 100px; overflow: auto; flex: none } #pin { position: absolute; left: 60px; top: 5px; width: 10px; height: 10px; background: #000000 }")
	defer gler.destroy(ui)
	list: gler.Node
	gler.mount(ui, gler.col(children = {gler.col(id = "list", ref = &list, children = {
		gler.col(id = "a", class = "r"), gler.col(id = "b", class = "r"), gler.col(id = "c", class = "r"), gler.col(id = "pin"),
	})}))
	gler.update(ui)
	gler.scroll_to(ui, list, {0, 20})
	gler.render(ui, context.temp_allocator)
	gler.animate_changes(ui, list, 100)
	gler.remove(ui, gler.find(ui, "a"))
	gler.update(ui)
	testing.expect_value(t, gler.transitions_running(ui, gler.find(ui, "pin")), 0)
	testing.expect_value(t, shown(ui, 65, 10), BLACK)
}

// A list's rows slide from where they showed, too: when rows above went, which
// the list makes up for by scrolling, and when its end came nearer; what comes
// into view before them comes with them.
@(test)
changes_in_a_scrolled_list :: proc(t: ^testing.T) {
	Case :: struct {
		at, count: int, // the rows that go
		slides:    bool,
	}
	for c in ([]Case{{0, 1, false}, {46, 4, true}}) {
		ui := new_ui(ROWS_CSS + "#list { height: 100px; width: 100px }")
		defer gler.destroy(ui)
		list := gler.mount(ui, gler.list(50, 20, id = "list"))
		gler.update(ui)
		gler.scroll_to(ui, list, {0, 1000} if c.slides else {0, 40})
		gler.render(ui, context.temp_allocator)
		row := 45 if c.slides else 3
		k, _ := gler.first_child(ui, list)
		for {
			if n, _ := gler.list_row(ui, k); n == row do break
			k, _ = gler.next_sibling(ui, k)
		}
		text := gler.add(ui, k, gler.text("x"))
		was := gler.text_offset_rect(ui, text, 0)
		gler.animate_changes(ui, list, 100)
		gler.remove_rows(ui, list, c.at, c.count)
		gler.update(ui)
		now := gler.text_offset_rect(ui, text, 0)
		testing.expectf(t, abs(now.y - was.y) < 0.5, "rows %d to %d went: row %d showed at %v, slides from %v", c.at, c.at + c.count, row, was.y, now.y)
		testing.expect_value(t, gler.transitions_running(ui, k), 1 if c.slides else 0)
		for r in gler.children(ui, list) do testing.expect_value(t, gler.computed_style(ui, r).opacity, 1) // (none fades in)
		gler.settle_clock(ui)
		gler.update(ui)
		testing.expect_value(t, gler.text_offset_rect(ui, text, 0).y - was.y, 80 if c.slides else 0)
	}
}

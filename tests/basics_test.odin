package skald_tests

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

// Sizes Chromium gives (getBoundingClientRect) for the same boxes.
@(test)
aspect_ratio_matches_chromium :: proc(t: ^testing.T) {
	Case :: struct {
		container, item, child: string,
		want:                   [2]f32,
	}
	cases := []Case {
		{"width: 400px; height: 300px; align-items: stretch", "width: 100px; aspect-ratio: 1", "", {100, 300}}, // stretch wins
		{"width: 300px; flex-direction: column", "aspect-ratio: 2", "", {300, 150}},
		{"width: 300px; flex-direction: column; align-items: flex-start", "height: 50px; aspect-ratio: 2", "", {100, 50}},
		{"width: 300px; flex-direction: column; align-items: flex-start", "width: 100px; aspect-ratio: 1", "height: 150px", {100, 150}},
		{"width: 300px; flex-direction: column; align-items: flex-start", "width: 100px; aspect-ratio: 1; overflow: hidden", "height: 150px", {100, 100}},
		{"width: 300px; flex-direction: column; align-items: flex-start", "width: 160px; aspect-ratio: 16 / 9", "", {160, 90}},
		{"width: 300px; flex-direction: column; align-items: flex-start", "width: 100px; aspect-ratio: 1; box-sizing: content-box; padding: 10px", "", {120, 120}},
		{"width: 400px; height: 100px; align-items: flex-start", "aspect-ratio: 1; flex: 1", "", {400, 400}},
		{"width: 400px; height: 300px; align-items: stretch", "aspect-ratio: 2", "", {600, 300}}, // from the stretched height
		{"width: 300px; flex-direction: column; align-items: flex-start", "width: 100px; aspect-ratio: 1; max-height: 40px", "", {100, 40}},
		{"width: 300px; flex-direction: column; align-items: flex-start", "height: 40px; width: 100px; aspect-ratio: 1", "", {100, 40}},
	}
	for cs, k in cases {
		ui := new_ui(fmt.tprintf("#root {{ align-items: flex-start }} #c {{ %s }} #it {{ %s }} #kid {{ %s }}", cs.container, cs.item, cs.child), {800, 600})
		root := sk.mount(ui, sk.col(id = "root"))
		c := sk.add(ui, root, sk.row(id = "c"))
		it := sk.add(ui, c, sk.col(id = "it"))
		if cs.child != "" do sk.add(ui, it, sk.col(id = "kid"))
		sk.update(ui)
		testing.expectf(t, len(sk.style_errors(ui)) == 0, "case %d: %v", k + 1, sk.style_errors(ui))
		r := sk.rect(ui, it)
		testing.expectf(t, r.w == cs.want.x && r.h == cs.want.y, "case %d (%s): %vx%v, want %v", k + 1, cs.item, r.w, r.h, cs.want)
		sk.destroy(ui)
	}
	ui := new_ui()
	defer sk.destroy(ui)
	errs := sk.add_stylesheet(ui, "bad.css", "col { aspect-ratio: 1 / } col { aspect-ratio: -1 } col { aspect-ratio: auto auto }")
	testing.expect_value(t, len(errs), 3)
}

// A w x h PNG: left half red, right half blue.
@(private = "file")
halves :: proc(w, h: int) -> []byte {
	c := raster.make_canvas(w, h, {0, 0, 255, 255}, context.temp_allocator)
	for y in 0 ..< h do for x in 0 ..< w / 2 do c.pixels[y * w + x] = {255, 0, 0, 255}
	data, ok := raster.encode_png(&c, context.temp_allocator)
	assert(ok)
	return data
}

@(test)
object_position_places_the_image :: proc(t: ^testing.T) {
	// A 20x10 image at natural size in a 100x50 box: left/top, then the
	// bottom-right corner 10px in.
	ui := new_ui(`
:root { background: #ffffff }
#root { align-items: flex-start }
image { width: 100px; height: 50px; object-fit: none }
#a { object-position: left top }
#b { object-position: right 10px bottom 10px }
`, {200, 200})
	defer sk.destroy(ui)
	testing.expect_value(t, sk.add_image(ui, "h", halves(20, 10)), "")
	sk.mount(ui, sk.col(id = "root", children = {sk.image("h", id = "a"), sk.image("h", id = "b")}))
	c := sk.render(ui)
	defer raster.destroy_canvas(&c)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	testing.expect_value(t, raster.pixel(&c, 2, 2), [4]u8{255, 0, 0, 255})
	testing.expect_value(t, raster.pixel(&c, 18, 8), [4]u8{0, 0, 255, 255})
	testing.expect_value(t, raster.pixel(&c, 30, 5), [4]u8{255, 255, 255, 255})
	// #b's box starts at y 50: the image spans x 70-90, y 80-90.
	testing.expect_value(t, raster.pixel(&c, 72, 85), [4]u8{255, 0, 0, 255})
	testing.expect_value(t, raster.pixel(&c, 88, 85), [4]u8{0, 0, 255, 255})
	testing.expect_value(t, raster.pixel(&c, 50, 75), [4]u8{255, 255, 255, 255})
}

@(test)
pointer_events_none_lets_hits_through :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: flex-start }
#under { width: 100px; height: 40px }
#veil { position: absolute; left: 0; top: 0; width: 200px; height: 100px; pointer-events: none }
#hole { position: absolute; left: 150px; top: 0; width: 50px; height: 50px; pointer-events: auto }
`)
	defer sk.destroy(ui)
	root := sk.mount(ui, sk.col(id = "root"))
	under := sk.add(ui, root, sk.col(id = "under"))
	veil := sk.add(ui, root, sk.col(id = "veil"))
	hole := sk.add(ui, veil, sk.col(id = "hole"))
	sk.update(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	hit, _ := sk.node_at(ui, {20, 20})
	testing.expect_value(t, hit, under)
	hit, _ = sk.node_at(ui, {160, 20}) // a child can opt back in
	testing.expect_value(t, hit, hole)
}

@(test)
resize_drags_the_corner :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: flex-start }
#box { width: 100px; height: 60px; overflow: auto; resize: both; border: 1px solid #000000 }
#wide { width: 100px; height: 60px; overflow: hidden; resize: horizontal }
`, {400, 300})
	defer sk.destroy(ui)
	root := sk.mount(ui, sk.col(id = "root"))
	box := sk.add(ui, root, sk.col(id = "box"))
	wide := sk.add(ui, root, sk.col(id = "wide"))
	sk.update(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	// The grip is the padding box's bottom-right 12px.
	testing.expect_value(t, sk.cursor_at(ui, {95, 55}), sk.Cursor.Nwse_Resize)
	testing.expect_value(t, sk.cursor_at(ui, {50, 30}), sk.Cursor.Default)
	sk.pointer_down(ui, {95, 55})
	sk.pointer_move(ui, {125, 75})
	testing.expect_value(t, sk.cursor_at(ui, {125, 75}), sk.Cursor.Nwse_Resize) // while dragging
	sk.pointer_up(ui, {125, 75})
	r := sk.rect(ui, box)
	testing.expect_value(t, [2]f32{r.w, r.h}, [2]f32{130, 80})
	// Not below its edges plus the grip.
	sk.pointer_down(ui, {125, 75})
	sk.pointer_up(ui, {-50, -50})
	r = sk.rect(ui, box)
	testing.expect_value(t, [2]f32{r.w, r.h}, [2]f32{14, 14})

	w := sk.rect(ui, wide)
	testing.expect_value(t, sk.cursor_at(ui, {w.x + 95, w.y + 55}), sk.Cursor.Ew_Resize)
	sk.pointer_down(ui, {w.x + 95, w.y + 55})
	sk.pointer_move(ui, {w.x + 135, w.y + 95})
	sk.pointer_up(ui, {w.x + 135, w.y + 95})
	w = sk.rect(ui, wide)
	testing.expect_value(t, [2]f32{w.w, w.h}, [2]f32{140, 60})
}

@(test)
smooth_scroll_behavior_animates_programmatic_scrolls :: proc(t: ^testing.T) {
	ui := new_ui("#log { flex: 1; scroll-behavior: smooth }", {300, 300})
	defer sk.destroy(ui)
	log := sk.mount(ui, sk.list(1000, 30, id = "log"))
	sk.update(ui)
	scroll_y :: proc(ui: ^sk.UI) -> string {
		tree := sk.snapshot_text(ui, context.temp_allocator)
		at := strings.index(tree, "scroll=0,")
		return tree[at + len("scroll=0,"):][:strings.index(tree[at + len("scroll=0,"):], "/")]
	}
	testing.expect(t, sk.scroll_to_row(ui, log, 100)) // row 100 at the bottom: 3030 - 300
	testing.expect_value(t, scroll_y(ui), "0")
	sk.step_clock(ui, 150) // halfway, eased in and out
	sk.update(ui)
	testing.expect_value(t, scroll_y(ui), "1365")
	sk.settle_clock(ui)
	sk.update(ui)
	testing.expect_value(t, scroll_y(ui), "2730")

	// auto: at once.
	sk.add_stylesheet(ui, "auto.css", "#log { scroll-behavior: auto }")
	testing.expect(t, sk.scroll_to_row(ui, log, 0))
	testing.expect_value(t, scroll_y(ui), "0")
}

// An allocator that overwrites what is freed (when the free says its size),
// so a read of freed memory shows as garbage instead of working by luck.
@(private = "file")
poisoning_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	inner := (^mem.Allocator)(data)^
	if mode == .Free && old_memory != nil && old_size > 0 do mem.set(old_memory, 0xAA, old_size)
	return inner.procedure(inner.data, mode, size, alignment, old_memory, old_size, loc)
}

// A UI whose own allocations come from a poisoning allocator over the test's.
@(private = "file")
poisoned_ui :: proc(inner: ^mem.Allocator) -> ^sk.UI {
	inner^ = context.allocator
	return sk.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true}, mem.Allocator{poisoning_proc, inner})
}

// The app trims a field's text with a slice of that text: the new value is
// read before the old one is freed.
@(test)
set_text_and_tooltip_accept_a_slice_of_their_old_value :: proc(t: ^testing.T) {
	inner: mem.Allocator
	ui := poisoned_ui(&inner)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.input("  padded  ", id = "field", tooltip = "  tip  "),
		sk.text("  plain  ", id = "plain"),
	}))
	field, plain := sk.find(ui, "field"), sk.find(ui, "plain")
	sk.set_text(ui, field, strings.trim_space(sk.get_text(ui, field)))
	testing.expect_value(t, sk.get_text(ui, field), "padded")
	sk.set_text(ui, plain, strings.trim_space(sk.get_text(ui, plain)))
	testing.expect_value(t, sk.get_text(ui, plain), "plain")
	sk.set_tooltip(ui, field, strings.trim_space(sk.get_tooltip(ui, field)))
	testing.expect_value(t, sk.get_tooltip(ui, field), "tip")
	sk.focus(ui, field)
	sk.set_preedit(ui, "composing")
	sk.set_preedit(ui, ui.preedit[3:6])
	testing.expect_value(t, ui.preedit, "pos")
}

// Removing a class the node's class list holds twice leaves no empty entry.
@(test)
set_class_off_with_duplicate_classes :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	n := sk.mount(ui, sk.col(class = "a b a"))
	sk.set_class(ui, n, "a", false)
	testing.expect(t, !sk.has_class(ui, n, "a"))
	testing.expect(t, sk.has_class(ui, n, "b"))
	testing.expect_value(t, sk.take_snapshot(ui, context.temp_allocator)[1].classes[0], "b")
	testing.expect_value(t, len(sk.take_snapshot(ui, context.temp_allocator)[1].classes), 1)
}

// An event for a node reports it to the app: a node removed before the app
// handled it takes its action, change, submit and close events along (a key
// press is not about a node and stays).
@(test)
removing_a_node_drops_its_unhandled_events :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.button("Go", Msg.Inc, id = "go"),
		sk.button("Stay", Msg.Dec, id = "stay"),
		sk.input(id = "field"),
	}))
	sk.update(ui)
	for id in ([]string{"go", "stay"}) {
		r := sk.rect(ui, sk.find(ui, id))
		sk.pointer_down(ui, {r.x + 2, r.y + 2})
		sk.pointer_up(ui, {r.x + 2, r.y + 2})
	}
	sk.focus(ui, sk.find(ui, "field"))
	sk.text_input(ui, "x")
	sk.key_down(ui, .F5)
	testing.expect_value(t, len(without_focus(ui)), 4) // two actions, a change, a key
	sk.remove(ui, sk.find(ui, "go"))
	sk.remove(ui, sk.find(ui, "field"))
	kinds: [dynamic]sk.Event_Kind
	defer delete(kinds)
	for ev in without_focus(ui) do append(&kinds, ev.kind)
	testing.expect_value(t, len(kinds), 2)
	testing.expect_value(t, kinds[0], sk.Event_Kind.Action)
	testing.expect_value(t, kinds[1], sk.Event_Kind.Key)
	for ev in sk.poll(ui) do if ev.kind == .Action do testing.expect(t, sk.is_valid(ui, ev.node))
}

// Disabling a node ends the drag or selection in progress on it: enabling it
// again must not resume them.
@(test)
disabling_a_node_ends_its_drag_and_selection :: proc(t: ^testing.T) {
	ui := new_ui("#root { padding: 10px; gap: 10px }", {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.slider(10, 0, 100, 1, id = "vol"),
		sk.input("hello world", id = "field"),
	}))
	sk.update(ui)
	vol, field := sk.find(ui, "vol"), sk.find(ui, "field")
	r := sk.rect(ui, vol)
	sk.pointer_down(ui, {r.x + 10, r.y + r.h / 2})
	before := sk.slider_value(ui, vol)
	sk.set_disabled(ui, vol, true)
	sk.set_disabled(ui, vol, false)
	sk.pointer_move(ui, {r.x + r.w - 10, r.y + r.h / 2})
	testing.expect_value(t, sk.slider_value(ui, vol), before)
	sk.pointer_up(ui, {r.x + r.w - 10, r.y + r.h / 2})

	f := sk.rect(ui, field)
	sk.pointer_down(ui, {f.x + 2, f.y + f.h / 2})
	anchor, caret := sk.selection(ui, field)
	sk.set_disabled(ui, field, true)
	sk.set_disabled(ui, field, false)
	sk.pointer_move(ui, {f.x + f.w - 4, f.y + f.h / 2})
	anchor_after, caret_after := sk.selection(ui, field)
	testing.expect_value(t, caret_after, caret)
	testing.expect_value(t, anchor_after, anchor)
}

// A box resized along a row's main axis takes the size as its flex basis;
// when the parent becomes a column (or a grid), that basis must not stay on
// the old axis: the box is styled as in a full restyle.
@(test)
resized_box_follows_its_parents_axis :: proc(t: ^testing.T) {
	ui := new_ui(`
#row { flex-direction: row; align-items: flex-start; height: 250px }
#row.col { flex-direction: column }
#row.grid { display: grid }
#box { width: 100px; height: 60px; overflow: hidden; resize: horizontal; flex-shrink: 0 }
`, {400, 300})
	defer sk.destroy(ui)
	row := sk.mount(ui, sk.col(id = "row", children = {sk.col(id = "box")}))
	box := sk.find(ui, "box")
	sk.update(ui)
	r := sk.rect(ui, box)
	sk.pointer_down(ui, {r.x + r.w - 5, r.y + r.h - 5})
	sk.pointer_up(ui, {r.x + r.w + 195, r.y + r.h - 5})
	testing.expect_value(t, sk.rect(ui, box).w, 300)

	for step in ([]struct{ class: string, on: bool }{{"col", true}, {"col", false}, {"grid", true}, {"grid", false}}) {
		sk.set_class(ui, row, step.class, step.on)
		sk.update(ui)
		got, got_rect := sk.computed_style(ui, box), sk.rect(ui, box)
		ui.dirty += {.Style} // a full restyle, the resize kept
		sk.update(ui)
		want, want_rect := sk.computed_style(ui, box), sk.rect(ui, box)
		testing.expectf(t, got.flex_basis == want.flex_basis && got.flex_grow == want.flex_grow, "%s %v: basis %v grow %v, %v %v after a full restyle", step.class, step.on, got.flex_basis, got.flex_grow, want.flex_basis, want.flex_grow)
		testing.expectf(t, got_rect == want_rect, "%s %v: %v, %v after a full restyle", step.class, step.on, got_rect, want_rect)
	}
}

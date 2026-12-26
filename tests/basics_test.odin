package gler_tests

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import "../gler"
import raster "../gler/raster"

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
		root := gler.mount(ui, gler.col(id = "root"))
		c := gler.add(ui, root, gler.row(id = "c"))
		it := gler.add(ui, c, gler.col(id = "it"))
		if cs.child != "" do gler.add(ui, it, gler.col(id = "kid"))
		gler.update(ui)
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "case %d: %v", k + 1, gler.style_errors(ui))
		r := gler.rect(ui, it)
		testing.expectf(t, r.w == cs.want.x && r.h == cs.want.y, "case %d (%s): %vx%v, want %v", k + 1, cs.item, r.w, r.h, cs.want)
		gler.destroy(ui)
	}
	ui := new_ui()
	defer gler.destroy(ui)
	errs := gler.add_stylesheet(ui, "bad.css", "col { aspect-ratio: 1 / } col { aspect-ratio: -1 } col { aspect-ratio: auto auto }")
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
	defer gler.destroy(ui)
	testing.expect_value(t, gler.add_image(ui, "h", halves(20, 10)), "")
	gler.mount(ui, gler.col(id = "root", children = {gler.image("h", id = "a"), gler.image("h", id = "b")}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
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
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	under := gler.add(ui, root, gler.col(id = "under"))
	veil := gler.add(ui, root, gler.col(id = "veil"))
	hole := gler.add(ui, veil, gler.col(id = "hole"))
	gler.update(ui)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
	hit, _ := gler.node_at(ui, {20, 20})
	testing.expect_value(t, hit, under)
	hit, _ = gler.node_at(ui, {160, 20}) // a child can opt back in
	testing.expect_value(t, hit, hole)
}

@(test)
resize_drags_the_corner :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: flex-start }
#box { width: 100px; height: 60px; overflow: auto; resize: both; border: 1px solid #000000 }
#wide { width: 100px; height: 60px; overflow: hidden; resize: horizontal }
`, {400, 300})
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	box := gler.add(ui, root, gler.col(id = "box"))
	wide := gler.add(ui, root, gler.col(id = "wide"))
	gler.update(ui)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
	// The grip is the padding box's bottom-right 12px.
	testing.expect_value(t, gler.cursor_at(ui, {95, 55}), gler.Cursor.Nwse_Resize)
	testing.expect_value(t, gler.cursor_at(ui, {50, 30}), gler.Cursor.Default)
	gler.pointer_down(ui, {95, 55})
	gler.pointer_move(ui, {125, 75})
	testing.expect_value(t, gler.cursor_at(ui, {125, 75}), gler.Cursor.Nwse_Resize) // while dragging
	gler.pointer_up(ui, {125, 75})
	r := gler.rect(ui, box)
	testing.expect_value(t, [2]f32{r.w, r.h}, [2]f32{130, 80})
	// Not below its edges plus the grip.
	gler.pointer_down(ui, {125, 75})
	gler.pointer_up(ui, {-50, -50})
	r = gler.rect(ui, box)
	testing.expect_value(t, [2]f32{r.w, r.h}, [2]f32{14, 14})

	w := gler.rect(ui, wide)
	testing.expect_value(t, gler.cursor_at(ui, {w.x + 95, w.y + 55}), gler.Cursor.Ew_Resize)
	gler.pointer_down(ui, {w.x + 95, w.y + 55})
	gler.pointer_move(ui, {w.x + 135, w.y + 95})
	gler.pointer_up(ui, {w.x + 135, w.y + 95})
	w = gler.rect(ui, wide)
	testing.expect_value(t, [2]f32{w.w, w.h}, [2]f32{140, 60})
}

@(test)
smooth_scroll_behavior_animates_programmatic_scrolls :: proc(t: ^testing.T) {
	ui := new_ui("#log { flex: 1; scroll-behavior: smooth }", {300, 300})
	defer gler.destroy(ui)
	log := gler.mount(ui, gler.list(1000, 30, id = "log"))
	gler.update(ui)
	scroll_y :: proc(ui: ^gler.UI) -> string {
		tree := gler.snapshot_text(ui, context.temp_allocator)
		at := strings.index(tree, "scroll=0,")
		return tree[at + len("scroll=0,"):][:strings.index(tree[at + len("scroll=0,"):], "/")]
	}
	testing.expect(t, gler.scroll_to_row(ui, log, 100)) // row 100 at the bottom: 3030 - 300
	testing.expect_value(t, scroll_y(ui), "0")
	gler.step_clock(ui, 150) // halfway, eased in and out
	gler.update(ui)
	testing.expect_value(t, scroll_y(ui), "1365")
	gler.settle_clock(ui)
	gler.update(ui)
	testing.expect_value(t, scroll_y(ui), "2730")

	// auto: at once.
	gler.add_stylesheet(ui, "auto.css", "#log { scroll-behavior: auto }")
	testing.expect(t, gler.scroll_to_row(ui, log, 0))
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
poisoned_ui :: proc(inner: ^mem.Allocator) -> ^gler.UI {
	inner^ = context.allocator
	return gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true}, mem.Allocator{poisoning_proc, inner})
}

// The app trims a field's text with a slice of that text: the new value is
// read before the old one is freed.
@(test)
set_text_and_tooltip_accept_a_slice_of_their_old_value :: proc(t: ^testing.T) {
	inner: mem.Allocator
	ui := poisoned_ui(&inner)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.input("  padded  ", id = "field", tooltip = "  tip  "),
		gler.text("  plain  ", id = "plain"),
	}))
	field, plain := gler.find(ui, "field"), gler.find(ui, "plain")
	gler.set_text(ui, field, strings.trim_space(gler.get_text(ui, field)))
	testing.expect_value(t, gler.get_text(ui, field), "padded")
	gler.set_text(ui, plain, strings.trim_space(gler.get_text(ui, plain)))
	testing.expect_value(t, gler.get_text(ui, plain), "plain")
	gler.set_tooltip(ui, field, strings.trim_space(gler.get_tooltip(ui, field)))
	testing.expect_value(t, gler.get_tooltip(ui, field), "tip")
	gler.focus(ui, field)
	gler.set_preedit(ui, "composing")
	gler.set_preedit(ui, ui.preedit[3:6])
	testing.expect_value(t, ui.preedit, "pos")
}

// Removing a class the node's class list holds twice leaves no empty entry.
@(test)
set_class_off_with_duplicate_classes :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	n := gler.mount(ui, gler.col(class = "a b a"))
	gler.set_class(ui, n, "a", false)
	testing.expect(t, !gler.has_class(ui, n, "a"))
	testing.expect(t, gler.has_class(ui, n, "b"))
	testing.expect_value(t, gler.take_snapshot(ui, context.temp_allocator)[1].classes[0], "b")
	testing.expect_value(t, len(gler.take_snapshot(ui, context.temp_allocator)[1].classes), 1)
}

// An event for a node reports it to the app: a node removed before the app
// handled it takes its action, change, submit and close events along (a key
// press is not about a node and stays).
@(test)
removing_a_node_drops_its_unhandled_events :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.button("Go", Msg.Inc, id = "go"),
		gler.button("Stay", Msg.Dec, id = "stay"),
		gler.input(id = "field"),
	}))
	gler.update(ui)
	for id in ([]string{"go", "stay"}) {
		r := gler.rect(ui, gler.find(ui, id))
		gler.pointer_down(ui, {r.x + 2, r.y + 2})
		gler.pointer_up(ui, {r.x + 2, r.y + 2})
	}
	gler.focus(ui, gler.find(ui, "field"))
	gler.text_input(ui, "x")
	gler.key_down(ui, .F5)
	testing.expect_value(t, len(without_focus(ui)), 4) // two actions, a change, a key
	gler.remove(ui, gler.find(ui, "go"))
	gler.remove(ui, gler.find(ui, "field"))
	kinds: [dynamic]gler.Event_Kind
	defer delete(kinds)
	for ev in without_focus(ui) do append(&kinds, ev.kind)
	testing.expect_value(t, len(kinds), 2)
	testing.expect_value(t, kinds[0], gler.Event_Kind.Action)
	testing.expect_value(t, kinds[1], gler.Event_Kind.Key)
	for ev in gler.poll(ui) do if ev.kind == .Action do testing.expect(t, gler.is_valid(ui, ev.node))
}

// Disabling a node ends the drag or selection in progress on it: enabling it
// again must not resume them.
@(test)
disabling_a_node_ends_its_drag_and_selection :: proc(t: ^testing.T) {
	ui := new_ui("#root { padding: 10px; gap: 10px }", {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.slider(10, 0, 100, 1, id = "vol"),
		gler.input("hello world", id = "field"),
	}))
	gler.update(ui)
	vol, field := gler.find(ui, "vol"), gler.find(ui, "field")
	r := gler.rect(ui, vol)
	gler.pointer_down(ui, {r.x + 10, r.y + r.h / 2})
	before := gler.slider_value(ui, vol)
	gler.set_disabled(ui, vol, true)
	gler.set_disabled(ui, vol, false)
	gler.pointer_move(ui, {r.x + r.w - 10, r.y + r.h / 2})
	testing.expect_value(t, gler.slider_value(ui, vol), before)
	gler.pointer_up(ui, {r.x + r.w - 10, r.y + r.h / 2})

	f := gler.rect(ui, field)
	gler.pointer_down(ui, {f.x + 2, f.y + f.h / 2})
	anchor, caret := gler.selection(ui, field)
	gler.set_disabled(ui, field, true)
	gler.set_disabled(ui, field, false)
	gler.pointer_move(ui, {f.x + f.w - 4, f.y + f.h / 2})
	anchor_after, caret_after := gler.selection(ui, field)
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
	defer gler.destroy(ui)
	row := gler.mount(ui, gler.col(id = "row", children = {gler.col(id = "box")}))
	box := gler.find(ui, "box")
	gler.update(ui)
	r := gler.rect(ui, box)
	gler.pointer_down(ui, {r.x + r.w - 5, r.y + r.h - 5})
	gler.pointer_up(ui, {r.x + r.w + 195, r.y + r.h - 5})
	testing.expect_value(t, gler.rect(ui, box).w, 300)

	for step in ([]struct{ class: string, on: bool }{{"col", true}, {"col", false}, {"grid", true}, {"grid", false}}) {
		gler.set_class(ui, row, step.class, step.on)
		gler.update(ui)
		got, got_rect := gler.computed_style(ui, box), gler.rect(ui, box)
		ui.dirty += {.Style} // a full restyle, the resize kept
		gler.update(ui)
		want, want_rect := gler.computed_style(ui, box), gler.rect(ui, box)
		testing.expectf(t, got.flex_basis == want.flex_basis && got.flex_grow == want.flex_grow, "%s %v: basis %v grow %v, %v %v after a full restyle", step.class, step.on, got.flex_basis, got.flex_grow, want.flex_basis, want.flex_grow)
		testing.expectf(t, got_rect == want_rect, "%s %v: %v, %v after a full restyle", step.class, step.on, got_rect, want_rect)
	}
}

// Disabling a box disables what is in it, now and what comes in later, and
// enabling it again leaves what the app disabled in there itself. The texts in
// it do not say so.
@(test)
disabling_a_box_disables_what_is_in_it :: proc(t: ^testing.T) {
	ui := new_ui("button:disabled, input:disabled { opacity: 0.5 } text:disabled { opacity: 0.1 }", {300, 300})
	defer gler.destroy(ui)
	form, save, off, field, label, other, moved: gler.Node
	gler.mount(ui, gler.col(ref = &form, children = {
		gler.text("Name", ref = &label),
		gler.row(children = {gler.input(ref = &field), gler.button("Save", Msg.Inc, ref = &save)}),
		gler.button("Off", Msg.Inc, disabled = true, ref = &off),
	}))
	gler.mount(ui, gler.row(ref = &other, children = {gler.button("Moved", Msg.Inc, ref = &moved)}))
	gler.focus(ui, field)
	gler.set_disabled(ui, form, true)
	added := gler.add(ui, form, gler.button("Added", Msg.Inc))
	gler.move_node(ui, moved, form)
	gler.update(ui)
	_, focused := gler.focused(ui)
	testing.expect(t, !focused, "the field loses the focus")
	for n in ([]gler.Node{save, off, field, added, moved}) {
		testing.expect(t, gler.is_disabled(ui, n) && !gler.focus(ui, n))
		testing.expect_value(t, gler.computed_style(ui, n).opacity, 0.5)
	}
	testing.expect_value(t, gler.computed_style(ui, label).opacity, 1)
	testing.expect_value(t, gler.click(ui, save), gler.Click_Result.Disabled)
	testing.expect_value(t, strings.count(gler.snapshot_text(ui, context.temp_allocator), " disabled"), 6)
	gler.move_node(ui, moved, other)
	testing.expect(t, !gler.is_disabled(ui, moved), "out of it, it is enabled")
	gler.set_disabled(ui, save, true)
	gler.set_disabled(ui, form, false)
	gler.update(ui)
	testing.expect(t, gler.is_disabled(ui, off) && gler.is_disabled(ui, save) && !gler.is_disabled(ui, field) && !gler.is_disabled(ui, added))
	testing.expect_value(t, gler.computed_style(ui, field).opacity, 1)
}

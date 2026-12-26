package gler_tests

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import "../gler"

// What the public API promises where it once surprised.

@(test)
selection_goes_back_as_it_came :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.input("hello", id = "f"))
	f := gler.find(ui, "f")
	gler.set_selection(ui, f, 4, 1)
	anchor, caret := gler.selection(ui, f)
	testing.expect_value(t, [2]int{anchor, caret}, [2]int{4, 1})
	gler.set_selection(ui, f, gler.selection(ui, f))
	anchor, caret = gler.selection(ui, f)
	testing.expect_value(t, [2]int{anchor, caret}, [2]int{4, 1})
}

@(private = "file")
Api_Msg :: enum {Undo}

@(private = "file")
Owner :: struct {
	name: string,
}

// A widget frees its state with the allocator of whoever destroys the UI,
// not the UI's own, as when it is removed; and an action keeps its data.
@(test)
widget_ends_with_the_callers_allocator :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	track.bad_free_callback = mem.tracking_allocator_bad_free_callback_add_to_array
	ui := gler.create({size = {200, 100}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true}, mem.tracking_allocator(&track))
	owner :: proc(ref: ^gler.Node) -> gler.Desc {
		o := new(Owner, context.temp_allocator)
		o.name = strings.clone("owned by the widget")
		return gler.widget(gler.col(ref = ref), o, proc(ui: ^gler.UI, node: gler.Node, o: ^Owner, ev: gler.Event) -> bool {return false}, proc(o: ^Owner) {delete(o.name)})
	}
	a, b: gler.Node
	gler.mount(ui, owner(&a))
	gler.mount(ui, owner(&b))
	gler.raise(ui, a, gler.make_action(Api_Msg.Undo, 7))
	gler.raise(ui, a, gler.make_action(Api_Msg.Undo, 7), 0)
	events := gler.poll(ui)
	testing.expect_value(t, len(events), 2)
	if len(events) == 2 do testing.expect_value(t, [2]int{events[0].action.data, events[1].action.data}, [2]int{7, 0})
	gler.remove(ui, a)
	gler.destroy(ui)
	testing.expect_value(t, len(track.bad_free_array), 0)
	testing.expect_value(t, len(track.allocation_map), 0)
}

@(test)
choices_past_the_options_are_the_nearest :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.dropdown({"A", "B", "C"}, id = "d"), gler.radio_group({"A", "B"}, id = "r")}))
	d, r := gler.find(ui, "d"), gler.find(ui, "r")
	gler.set_selected_index(ui, d, 9)
	testing.expect_value(t, gler.selected_index(ui, d), 2)
	gler.set_selected_index(ui, d, -4)
	testing.expect_value(t, gler.selected_index(ui, d), -1)
	gler.set_selected_index(ui, r, -1)
	testing.expect_value(t, gler.selected_index(ui, r), -1)
}

// Why a font did not load is told, not only that.
@(test)
add_font_says_why_not :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	junk := [?]byte{1, 2, 3, 4, 5, 6, 7, 8}
	testing.expect(t, gler.add_font(ui, "Junk", junk[:]) != "")
}

// A bordered box whose text fits does not scroll.
@(test)
bordered_text_that_fits_does_not_scroll :: proc(t: ^testing.T) {
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "a.css", "#t { overflow: auto; border: 4px solid #000; width: 100px; height: 60px }")
	n: gler.Node
	gler.mount(ui, gler.col(children = {gler.text("ab", id = "t", ref = &n)}))
	gler.update(ui)
	testing.expect_value(t, gler.scroll_range(ui, n), [2]f32{})
}

// The shapes of a long text go some frames after it did.
@(test)
shapes_out_of_use_go_after_a_long_text :: proc(t: ^testing.T) {
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "a.css", "#t { white-space: pre-wrap }")
	b := strings.builder_make(context.temp_allocator)
	for k in 0 ..< 400 {
		for w in 0 ..< 120 do fmt.sbprintf(&b, "word%d ", k * 7 + w)
		strings.write_string(&b, "\n")
	}
	doc, note: gler.Node
	gler.mount(ui, gler.col(children = {gler.text("0", ref = &note), gler.text(strings.to_string(b), id = "t", ref = &doc)}))
	gler.update(ui)
	gler.set_text(ui, note, "1")
	gler.update(ui) // looks for what to free while all of it is in use
	held := ui.fonts.shape_bytes
	gler.set_text(ui, doc, "gone")
	for k in 0 ..< 80 {
		gler.set_text(ui, note, fmt.tprint(k))
		gler.update(ui)
	}
	testing.expectf(t, held > 8 << 20 && ui.fonts.shape_bytes < 5 << 20, "%d bytes, then %d", held, ui.fonts.shape_bytes)
}

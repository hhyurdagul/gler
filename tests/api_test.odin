package skald_tests

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import sk "../skald"

// What the public API promises where it once surprised.

@(test)
selection_goes_back_as_it_came :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.input("hello", id = "f"))
	f := sk.find(ui, "f")
	sk.set_selection(ui, f, 4, 1)
	anchor, caret := sk.selection(ui, f)
	testing.expect_value(t, [2]int{anchor, caret}, [2]int{4, 1})
	sk.set_selection(ui, f, sk.selection(ui, f))
	anchor, caret = sk.selection(ui, f)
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
	ui := sk.create({size = {200, 100}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true}, mem.tracking_allocator(&track))
	owner :: proc(ref: ^sk.Node) -> sk.Desc {
		o := new(Owner, context.temp_allocator)
		o.name = strings.clone("owned by the widget")
		return sk.widget(sk.col(ref = ref), o, proc(ui: ^sk.UI, node: sk.Node, o: ^Owner, ev: sk.Event) -> bool {return false}, proc(o: ^Owner) {delete(o.name)})
	}
	a, b: sk.Node
	sk.mount(ui, owner(&a))
	sk.mount(ui, owner(&b))
	sk.raise(ui, a, sk.make_action(Api_Msg.Undo, 7))
	sk.raise(ui, a, sk.make_action(Api_Msg.Undo, 7), 0)
	events := sk.poll(ui)
	testing.expect_value(t, len(events), 2)
	if len(events) == 2 do testing.expect_value(t, [2]int{events[0].action.data, events[1].action.data}, [2]int{7, 0})
	sk.remove(ui, a)
	sk.destroy(ui)
	testing.expect_value(t, len(track.bad_free_array), 0)
	testing.expect_value(t, len(track.allocation_map), 0)
}

@(test)
choices_past_the_options_are_the_nearest :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.dropdown({"A", "B", "C"}, id = "d"), sk.radio_group({"A", "B"}, id = "r")}))
	d, r := sk.find(ui, "d"), sk.find(ui, "r")
	sk.set_selected_index(ui, d, 9)
	testing.expect_value(t, sk.selected_index(ui, d), 2)
	sk.set_selected_index(ui, d, -4)
	testing.expect_value(t, sk.selected_index(ui, d), 0)
	sk.set_selected_index(ui, r, -1)
	testing.expect_value(t, sk.selected_index(ui, r), -1)
}

// Why a font did not load is told, not only that.
@(test)
add_font_says_why_not :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	junk := [?]byte{1, 2, 3, 4, 5, 6, 7, 8}
	testing.expect(t, sk.add_font(ui, "Junk", junk[:]) != "")
}

// A bordered box whose text fits does not scroll.
@(test)
bordered_text_that_fits_does_not_scroll :: proc(t: ^testing.T) {
	ui := sk.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer sk.destroy(ui)
	sk.add_stylesheet(ui, "a.css", "#t { overflow: auto; border: 4px solid #000; width: 100px; height: 60px }")
	n: sk.Node
	sk.mount(ui, sk.col(children = {sk.text("ab", id = "t", ref = &n)}))
	sk.update(ui)
	testing.expect_value(t, sk.scroll_range(ui, n), [2]f32{})
}

// The shapes of a long text go some frames after it did.
@(test)
shapes_out_of_use_go_after_a_long_text :: proc(t: ^testing.T) {
	ui := sk.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer sk.destroy(ui)
	sk.add_stylesheet(ui, "a.css", "#t { white-space: pre-wrap }")
	b := strings.builder_make(context.temp_allocator)
	for k in 0 ..< 400 {
		for w in 0 ..< 120 do fmt.sbprintf(&b, "word%d ", k * 7 + w)
		strings.write_string(&b, "\n")
	}
	doc, note: sk.Node
	sk.mount(ui, sk.col(children = {sk.text("0", ref = &note), sk.text(strings.to_string(b), id = "t", ref = &doc)}))
	sk.update(ui)
	sk.set_text(ui, note, "1")
	sk.update(ui) // looks for what to free while all of it is in use
	held := ui.fonts.shape_bytes
	sk.set_text(ui, doc, "gone")
	for k in 0 ..< 80 {
		sk.set_text(ui, note, fmt.tprint(k))
		sk.update(ui)
	}
	testing.expectf(t, held > 8 << 20 && ui.fonts.shape_bytes < 5 << 20, "%d bytes, then %d", held, ui.fonts.shape_bytes)
}

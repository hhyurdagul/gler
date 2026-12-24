package skald_tests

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
	sk.set_selected(ui, d, 9)
	testing.expect_value(t, sk.selected_index(ui, d), 2)
	sk.set_selected(ui, d, -4)
	testing.expect_value(t, sk.selected_index(ui, d), 0)
	sk.set_selected(ui, r, -1)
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

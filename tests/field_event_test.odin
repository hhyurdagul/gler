package skald_tests

import "core:testing"
import sk "../skald"

// What a control was built with comes back with its Change and Submit
// events, so a page of like controls needs no table of nodes.
@(test)
field_events_carry_their_data :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.checkbox("Task", id = "box", data = 7),
		sk.input(id = "name", data = 8),
		sk.textarea(id = "notes", data = 9),
		sk.slider(id = "size", data = 10),
		sk.dropdown({"A", "B"}, id = "pick", data = 11),
		sk.tabs({"T", "U"}, id = "tabs", data = 12),
		sk.radio_group({"R", "S"}, id = "radio", data = 13),
		sk.toggle("On", id = "on", data = 14),
		sk.checkbox("Plain", id = "plain"),
	}))
	one :: proc(t: ^testing.T, ui: ^sk.UI, id: string, kind: sk.Event_Kind, data: int, loc := #caller_location) {
		found := false
		for ev in sk.poll(ui) do if ev.kind == kind && ev.node == sk.find(ui, id) {
			testing.expect_value(t, ev.action.data, data, loc)
			testing.expect(t, ev.action.type == nil, "a Change is no Action", loc = loc)
			found = true
		}
		testing.expectf(t, found, "%s: no %v event", id, kind, loc = loc)
		clear(&ui.events)
	}
	sk.click(ui, sk.find(ui, "box"))
	one(t, ui, "box", .Change, 7)
	sk.click(ui, sk.find(ui, "on"))
	one(t, ui, "on", .Change, 14)
	sk.click(ui, sk.find(ui, "plain"))
	one(t, ui, "plain", .Change, 0)
	sk.focus(ui, sk.find(ui, "name"))
	sk.text_input(ui, "x")
	one(t, ui, "name", .Change, 8)
	sk.key_down(ui, .Enter)
	one(t, ui, "name", .Submit, 8)
	sk.focus(ui, sk.find(ui, "notes"))
	sk.text_input(ui, "x")
	one(t, ui, "notes", .Change, 9)
	sk.focus(ui, sk.find(ui, "size"))
	sk.key_down(ui, .Right)
	one(t, ui, "size", .Change, 10)
	sk.focus(ui, sk.find(ui, "pick"))
	sk.key_down(ui, .Space)
	sk.key_down(ui, .Down)
	sk.key_down(ui, .Enter)
	one(t, ui, "pick", .Change, 11)
	sk.click(ui, sk.children(ui, sk.children(ui, sk.find(ui, "tabs"))[0])[1])
	one(t, ui, "tabs", .Change, 12)
	sk.click(ui, sk.children(ui, sk.find(ui, "radio"))[1])
	one(t, ui, "radio", .Change, 13)
}

// How far a box or a textarea scrolls, and which text a point is at.
@(test)
scroll_range_and_the_text_at_a_point :: proc(t: ^testing.T) {
	ui := new_ui("#notes { height: 100px; line-height: 20px; font-size: 14px; padding: 0; border: 0 } #box { height: 60px; overflow: auto } #tall { height: 200px; flex: none }", {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.textarea("aa\nbb\ncc\ndd\nee\nff\ngg\nhh\nii\njj", id = "notes"),
		sk.col(id = "box", children = {sk.col(id = "tall")}),
	}))
	notes, box := sk.find(ui, "notes"), sk.find(ui, "box")
	testing.expect_value(t, sk.scroll_range(ui, box), [2]f32{0, 140})
	testing.expect_value(t, sk.scroll_range(ui, notes), [2]f32{0, 100})
	sk.scroll_to(ui, notes, {0, max(f32)})
	testing.expect_value(t, sk.scroll_offset(ui, notes), sk.scroll_range(ui, notes))
	r := sk.rect(ui, notes)
	testing.expect_value(t, sk.text_offset_at(ui, notes, {r.x + 1, r.y + 1}), 15) // line 6, "ff"
	sk.scroll_to(ui, notes, {})
	testing.expect_value(t, sk.text_offset_at(ui, notes, {r.x + 1, r.y + 21}), 3) // "bb"
	testing.expect_value(t, sk.text_offset_at(ui, box, {}), 0)
}

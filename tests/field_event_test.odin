package gler_tests

import "core:testing"
import "../gler"

// What a control was built with comes back with its Change and Submit
// events, so a page of like controls needs no table of nodes.
@(test)
field_events_carry_their_data :: proc(t: ^testing.T) {
	ui := new_ui(size = {400, 400})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.checkbox("Task", id = "box", data = 7),
		gler.input(id = "name", data = 8),
		gler.textarea(id = "notes", data = 9),
		gler.slider(id = "size", data = 10),
		gler.dropdown({"A", "B"}, id = "pick", data = 11),
		gler.tabs({"T", "U"}, id = "tabs", data = 12),
		gler.radio_group({"R", "S"}, id = "radio", data = 13),
		gler.toggle("On", id = "on", data = 14),
		gler.checkbox("Plain", id = "plain"),
	}))
	one :: proc(t: ^testing.T, ui: ^gler.UI, id: string, kind: gler.Event_Kind, data: int, loc := #caller_location) {
		found := false
		for ev in gler.poll(ui) do if ev.kind == kind && ev.node == gler.find(ui, id) {
			testing.expect_value(t, ev.action.data, data, loc)
			testing.expect(t, ev.action.type == nil, "a Change is no Action", loc = loc)
			found = true
		}
		testing.expectf(t, found, "%s: no %v event", id, kind, loc = loc)
		clear(&ui.events)
	}
	gler.click(ui, gler.find(ui, "box"))
	one(t, ui, "box", .Change, 7)
	gler.click(ui, gler.find(ui, "on"))
	one(t, ui, "on", .Change, 14)
	gler.click(ui, gler.find(ui, "plain"))
	one(t, ui, "plain", .Change, 0)
	gler.focus(ui, gler.find(ui, "name"))
	gler.text_input(ui, "x")
	one(t, ui, "name", .Change, 8)
	gler.key_down(ui, .Enter)
	one(t, ui, "name", .Submit, 8)
	gler.focus(ui, gler.find(ui, "notes"))
	gler.text_input(ui, "x")
	one(t, ui, "notes", .Change, 9)
	gler.focus(ui, gler.find(ui, "size"))
	gler.key_down(ui, .Right)
	one(t, ui, "size", .Change, 10)
	gler.focus(ui, gler.find(ui, "pick"))
	gler.key_down(ui, .Space)
	gler.key_down(ui, .Down)
	gler.key_down(ui, .Enter)
	one(t, ui, "pick", .Change, 11)
	gler.click(ui, gler.children(ui, gler.children(ui, gler.find(ui, "tabs"))[0])[1])
	one(t, ui, "tabs", .Change, 12)
	gler.click(ui, gler.children(ui, gler.find(ui, "radio"))[1])
	one(t, ui, "radio", .Change, 13)
}

// How far a box or a textarea scrolls, and which text a point is at.
@(test)
scroll_range_and_the_text_at_a_point :: proc(t: ^testing.T) {
	ui := new_ui("#notes { height: 100px; line-height: 20px; font-size: 14px; padding: 0; border: 0 } #box { height: 60px; overflow: auto } #tall { height: 200px; flex: none }", {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.textarea("aa\nbb\ncc\ndd\nee\nff\ngg\nhh\nii\njj", id = "notes"),
		gler.col(id = "box", children = {gler.col(id = "tall")}),
	}))
	notes, box := gler.find(ui, "notes"), gler.find(ui, "box")
	testing.expect_value(t, gler.scroll_range(ui, box), [2]f32{0, 140})
	testing.expect_value(t, gler.scroll_range(ui, notes), [2]f32{0, 100})
	gler.scroll_to(ui, notes, {0, max(f32)})
	testing.expect_value(t, gler.scroll_offset(ui, notes), gler.scroll_range(ui, notes))
	r := gler.rect(ui, notes)
	testing.expect_value(t, gler.text_offset_at(ui, notes, {r.x + 1, r.y + 1}), 15) // line 6, "ff"
	gler.scroll_to(ui, notes, {})
	testing.expect_value(t, gler.text_offset_at(ui, notes, {r.x + 1, r.y + 21}), 3) // "bb"
	testing.expect_value(t, gler.text_offset_at(ui, box, {}), 0)
}

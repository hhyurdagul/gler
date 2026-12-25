package gler_tests

import "core:os"
import "core:strings"
import "core:testing"
import "../gler"

// A finger held still on a touch screen (gler/touch_hold.odin).

@(private = "file")
Msg :: enum {Row}

@(private = "file")
setup :: proc() -> ^gler.UI {
	ui := new_ui("#in { width: 200px; height: 40px; } #t { height: 30px; } #row { height: 40px; }", {300, 300})
	gler.mount(ui, gler.col(children = {
		gler.input("hello world", id = "in"),
		gler.text("plain words", id = "t"),
		gler.clickable(gler.row(id = "row", children = {gler.text("a row")}), Msg.Row),
	}))
	gler.update(ui)
	return ui
}

@(private = "file")
at :: proc(ui: ^gler.UI, id: string, dx: f32) -> [2]f32 {
	r := gler.rect(ui, gler.find(ui, id))
	return {r.x + dx, r.y + r.h / 2}
}

@(private = "file")
hold :: proc(ui: ^gler.UI, pos: [2]f32) {
	gler.touch_down(ui, pos)
	gler.step_clock(ui, 600)
	gler.update(ui)
}

@(private = "file")
tap :: proc(ui: ^gler.UI, n: gler.Node) {
	r := gler.rect(ui, n)
	gler.touch_down(ui, {r.x + r.w / 2, r.y + r.h / 2})
	gler.touch_up(ui, {r.x + r.w / 2, r.y + r.h / 2})
	gler.update(ui)
}

@(private = "file")
menu_there :: proc(ui: ^gler.UI) -> bool {
	found, _ := gler.find_all(ui, "#window-edit")
	return len(found) > 0
}

@(private = "file")
item :: proc(ui: ^gler.UI, text: string) -> gler.Node {
	found, _ := gler.find_all(ui, "#window-edit menu-item")
	for n in found do if gler.get_text(ui, n) == text do return n
	return {}
}

@(test)
holding_a_field_offers_to_edit :: proc(t: ^testing.T) {
	ui := setup()
	defer gler.destroy(ui)
	in_ := gler.find(ui, "in")
	p := at(ui, "in", 20)
	hold(ui, p)
	a, b := gler.selection(ui, in_)
	testing.expect_value(t, gler.get_text(ui, in_)[a:b], "hello")
	// On it goes by words, and the menu comes when it lifts.
	gler.touch_move(ui, p + {60, 0})
	a, b = gler.selection(ui, in_)
	testing.expect_value(t, gler.get_text(ui, in_)[a:b], "hello world")
	gler.touch_move(ui, p)
	testing.expect(t, !menu_there(ui))
	gler.touch_up(ui, p)
	gler.update(ui)
	items, _ := gler.find_all(ui, "#window-edit menu-item")
	testing.expect_value(t, len(items), 3) // nothing to paste yet
	tap(ui, item(ui, "Cut"))
	testing.expect_value(t, gler.get_text(ui, in_), " world")
	testing.expect_value(t, gler.clipboard(ui), "hello")
	focus, _ := gler.focused(ui)
	testing.expect_value(t, focus, in_)
	testing.expect(t, !menu_there(ui)) // gone with the choice
	hold(ui, at(ui, "in", 30))
	gler.touch_up(ui, at(ui, "in", 30))
	gler.update(ui)
	tap(ui, item(ui, "Select all"))
	testing.expect(t, gler.is_valid(ui, item(ui, "Copy"))) // offers again, for all of it
	tap(ui, item(ui, "Paste"))
	testing.expect_value(t, gler.get_text(ui, in_), "hello")
	for ev in ui.events do testing.expect(t, ev.kind != .Action && ev.kind != .Double_Click) // the app hears of none
}

@(test)
holding_text_and_the_rest :: proc(t: ^testing.T) {
	ui := setup()
	defer gler.destroy(ui)
	p := at(ui, "t", 10)
	hold(ui, p)
	gler.touch_up(ui, p)
	testing.expect_value(t, gler.selected_text(ui), "plain")
	clear(&ui.events)
	p = at(ui, "row", 10)
	hold(ui, p)
	gler.touch_up(ui, p)
	n := 0
	for ev in ui.events {
		testing.expect(t, ev.kind != .Action)
		if ev.kind == .Context_Menu do n += 1
	}
	testing.expect_value(t, n, 1)
	// One that moves scrolls, however long it stays down after.
	clear(&ui.events)
	gler.touch_down(ui, p)
	gler.touch_move(ui, p + {0, 30})
	gler.step_clock(ui, 600)
	gler.update(ui)
	gler.touch_up(ui, p + {0, 30})
	for ev in ui.events do testing.expect(t, ev.kind != .Context_Menu)
}

// The menu works over a dialog and leaves a popover with the field open, and
// goes when what it is about changes.
@(test)
the_menu_goes_with_its_field :: proc(t: ^testing.T) {
	ui := setup()
	defer gler.destroy(ui)
	d := gler.mount(ui, gler.dialog(id = "d", children = {gler.input("some name", id = "name")}))
	pop := gler.mount(ui, gler.popover(id = "p", children = {gler.input("other name", id = "other")}))
	gler.add_stylesheet(ui, "d.css", "#name, #other { width: 200px; height: 40px; }")
	offer :: proc(ui: ^gler.UI, id: string) {
		p := at(ui, id, 20)
		hold(ui, p)
		gler.touch_up(ui, p)
		gler.update(ui)
	}
	gler.open_popover(ui, pop, gler.find(ui, "t"))
	gler.update(ui)
	offer(ui, "other")
	testing.expect(t, menu_there(ui) && (.Open in ui.nodes[pop.index].flags))
	tap(ui, item(ui, "Cut"))
	testing.expect_value(t, gler.get_text(ui, gler.find(ui, "other")), " name")
	testing.expect(t, (.Open in ui.nodes[pop.index].flags))
	gler.close_popover(ui, pop)

	gler.open_dialog(ui, d)
	gler.update(ui)
	offer(ui, "name")
	tap(ui, item(ui, "Paste"))
	testing.expect_value(t, gler.get_text(ui, gler.find(ui, "name")), "other name")
	offer(ui, "name")
	testing.expect(t, menu_there(ui))
	gler.text_input(ui, "x")
	gler.update(ui)
	testing.expect(t, !menu_there(ui))
	offer(ui, "name")
	testing.expect(t, menu_there(ui))
	gler.remove(ui, d)
	gler.update(ui)
	testing.expect(t, !menu_there(ui))
}

@(test)
a_hold_is_recorded_as_its_selection :: proc(t: ^testing.T) {
	path := tmp_path("gler-record-hold-%d.txt", os.get_pid())
	defer os.remove(path)
	ui := setup()
	defer gler.destroy(ui)
	testing.expect_value(t, gler.start_recording(ui, path), "")
	p := at(ui, "in", 20)
	hold(ui, p)
	gler.touch_up(ui, p)
	gler.update(ui)
	tap(ui, item(ui, "Cut"))
	_, _, _ = gler.stop_recording(ui)
	data, _ := os.read_entire_file(path, context.temp_allocator)
	testing.expectf(t, strings.contains(string(data), "select \"#in\" 0 5\nkey ") && !strings.contains(string(data), "click"), "%s", string(data))
}

// Two fingers on what does not zoom hold nothing, however long they stay.
@(test)
two_fingers_hold_nothing :: proc(t: ^testing.T) {
	ui := setup()
	defer gler.destroy(ui)
	p := at(ui, "row", 10)
	gler.touch_down(ui, p)
	gler.touch_second_down(ui, p + {60, 0})
	gler.step_clock(ui, 2000)
	gler.update(ui)
	for ev in ui.events do testing.expect(t, ev.kind != .Context_Menu)
}

// A phone's keyboard moves the field a finger was held on: its menu goes along. A
// tap in the field closes it, where the caret does not move too.
@(test)
the_menu_moves_with_its_field :: proc(t: ^testing.T) {
	ui := new_ui("#gap { flex: 1; } #in { width: 200px; height: 40px; }", {300, 500})
	defer gler.destroy(ui)
	gler.set_clipboard(ui, "x")
	root := gler.mount(ui, gler.col(children = {gler.col(id = "gap"), gler.input("", id = "in")}))
	gler.add_stylesheet(ui, "root.css", "window > col { flex: 1; }")
	_ = root
	gler.update(ui)
	p := at(ui, "in", 20)
	hold(ui, p)
	gler.touch_up(ui, p)
	gler.update(ui)
	testing.expect(t, menu_there(ui))
	menu := gler.find(ui, "window-edit")
	y := gler.rect(ui, menu).y
	gler.set_window_size(ui, {300, 300})
	gler.update(ui)
	testing.expect(t, menu_there(ui))
	gler.update(ui)
	testing.expect(t, abs(gler.rect(ui, menu).y - (y - 200)) < 1)
	tap(ui, gler.find(ui, "in"))
	testing.expect(t, !menu_there(ui))
}

package skald_tests

import "core:testing"
import sk "../skald"

// A finger held still on a touch screen (skald/touch_hold.odin).

@(private = "file")
Msg :: enum {Row}

@(private = "file")
setup :: proc() -> ^sk.UI {
	ui := new_ui("#in { width: 200px; height: 40px; } #t { height: 30px; } #row { height: 40px; }", {300, 300})
	sk.mount(ui, sk.col(children = {
		sk.input("hello world", id = "in"),
		sk.text("plain words", id = "t"),
		sk.clickable(sk.row(id = "row", children = {sk.text("a row")}), Msg.Row),
	}))
	sk.update(ui)
	return ui
}

@(private = "file")
at :: proc(ui: ^sk.UI, id: string, dx: f32) -> [2]f32 {
	r := sk.rect(ui, sk.find(ui, id))
	return {r.x + dx, r.y + r.h / 2}
}

@(private = "file")
hold :: proc(ui: ^sk.UI, pos: [2]f32) {
	sk.touch_down(ui, pos)
	sk.step_clock(ui, 600)
	sk.update(ui)
}

@(private = "file")
tap :: proc(ui: ^sk.UI, n: sk.Node) {
	r := sk.rect(ui, n)
	sk.touch_down(ui, {r.x + r.w / 2, r.y + r.h / 2})
	sk.touch_up(ui, {r.x + r.w / 2, r.y + r.h / 2})
	sk.update(ui)
}

@(private = "file")
menu_there :: proc(ui: ^sk.UI) -> bool {
	found, _ := sk.find_all(ui, "#window-edit")
	return len(found) > 0
}

@(test)
holding_a_field_offers_to_edit :: proc(t: ^testing.T) {
	ui := setup()
	defer sk.destroy(ui)
	in_ := sk.find(ui, "in")
	p := at(ui, "in", 20)
	hold(ui, p)
	a, b := sk.selection(ui, in_)
	testing.expect_value(t, sk.get_text(ui, in_)[a:b], "hello")
	// On it goes by words, and the menu comes when it lifts.
	sk.touch_move(ui, p + {60, 0})
	a, b = sk.selection(ui, in_)
	testing.expect_value(t, sk.get_text(ui, in_)[a:b], "hello world")
	sk.touch_move(ui, p)
	testing.expect(t, !menu_there(ui))
	sk.touch_up(ui, p)
	sk.update(ui)
	items, _ := sk.find_all(ui, "#window-edit menu-item")
	testing.expect_value(t, len(items), 3) // nothing to paste yet
	item :: proc(ui: ^sk.UI, text: string) -> sk.Node {
		found, _ := sk.find_all(ui, "#window-edit menu-item")
		for n in found do if sk.get_text(ui, n) == text do return n
		return {}
	}
	tap(ui, item(ui, "Cut"))
	testing.expect_value(t, sk.get_text(ui, in_), " world")
	testing.expect_value(t, sk.clipboard(ui), "hello")
	focus, _ := sk.focused(ui)
	testing.expect_value(t, focus, in_)
	testing.expect(t, !menu_there(ui)) // gone with the choice
	hold(ui, at(ui, "in", 30))
	sk.touch_up(ui, at(ui, "in", 30))
	sk.update(ui)
	tap(ui, item(ui, "Select all"))
	testing.expect(t, sk.is_valid(ui, item(ui, "Copy"))) // offers again, for all of it
	tap(ui, item(ui, "Paste"))
	testing.expect_value(t, sk.get_text(ui, in_), "hello")
	for ev in ui.events do testing.expect(t, ev.kind != .Action) // the app hears of none
}

@(test)
holding_text_and_the_rest :: proc(t: ^testing.T) {
	ui := setup()
	defer sk.destroy(ui)
	p := at(ui, "t", 10)
	hold(ui, p)
	sk.touch_up(ui, p)
	testing.expect_value(t, sk.selected_text(ui), "plain")
	clear(&ui.events)
	p = at(ui, "row", 10)
	hold(ui, p)
	sk.touch_up(ui, p)
	n := 0
	for ev in ui.events {
		testing.expect(t, ev.kind != .Action)
		if ev.kind == .Context_Menu do n += 1
	}
	testing.expect_value(t, n, 1)
	// One that moves scrolls, however long it stays down after.
	clear(&ui.events)
	sk.touch_down(ui, p)
	sk.touch_move(ui, p + {0, 30})
	sk.step_clock(ui, 600)
	sk.update(ui)
	sk.touch_up(ui, p + {0, 30})
	for ev in ui.events do testing.expect(t, ev.kind != .Context_Menu)
}

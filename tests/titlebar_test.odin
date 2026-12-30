package gler_tests

import "core:testing"
import gler "../gler"

@(private = "file")
Act :: enum {Go}

// An app's own top row as the window's bar (set_window_handle): where a press moves the window.
@(test)
window_handle :: proc(t: ^testing.T) {
	ui := new_ui(size = {400, 300})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "t.css", `
		#bar { height: 40px; align-items: center; }
		#bar > * { width: 60px; height: 30px; flex: none; }
		#pad { width: 60px; }
	`)
	gler.mount(ui, gler.col(children = {
		gler.row(id = "bar", children = {
			gler.text("Name", id = "name"),
			gler.button("Go", Act.Go, id = "go"),
			gler.input(id = "find"),
			gler.col(id = "pad"),
			gler.dropdown({"A", "B"}, 0, id = "pick"),
		}),
		gler.text("Below", id = "below"),
	}))
	gler.set_track_pointer(ui, gler.find(ui, "pad"), true)
	gler.update(ui)
	at :: proc(ui: ^gler.UI, id: string) -> bool {
		r := gler.rect(ui, gler.find(ui, id))
		return gler.moves_window_at(ui, {r.x + r.w / 2, r.y + r.h / 2})
	}
	testing.expect(t, !at(ui, "name"), "no row was given it yet")
	gler.set_window_handle(ui, gler.find(ui, "bar"))
	testing.expect(t, at(ui, "name"), "what is in the row moves the window")
	testing.expect(t, gler.moves_window_at(ui, {390, 20}), "and its free room")
	for id in ([?]string{"go", "find", "pad", "pick", "below"}) do testing.expectf(t, !at(ui, id), "#%s keeps its presses", id)
	// An open menu closes first.
	gler.click(ui, gler.find(ui, "pick"))
	gler.update(ui)
	testing.expect(t, !at(ui, "name"), "with a list open the press closes that")
	gler.key_down(ui, .Escape)
	gler.update(ui)
	testing.expect(t, at(ui, "name"))
	gler.set_window_handle(ui, gler.find(ui, "bar"), false)
	testing.expect(t, !at(ui, "name"), "taken back")
}

// Under an open dialog the row is the window's bar still, as Gler's own is; its controls are covered.
@(test)
window_handle_under_a_dialog :: proc(t: ^testing.T) {
	ui := new_ui("#bar { height: 40px; flex: none; align-items: center } #go { width: 60px; height: 30px; flex: none } dialog:open { width: 100px; height: 100px }")
	defer gler.destroy(ui)
	d: gler.Node
	gler.mount(ui, gler.col(children = {
		gler.row(id = "bar", children = {gler.text("Name", id = "name"), gler.button("Go", Act.Go, id = "go")}),
		gler.dialog(id = "d", ref = &d, children = {gler.text("Sure?")}),
	}))
	gler.set_window_handle(ui, gler.find(ui, "bar"))
	gler.open_dialog(ui, d)
	gler.update(ui)
	go := gler.rect(ui, gler.find(ui, "go"))
	testing.expect(t, gler.moves_window_at(ui, {300, 20}), "the row moves the window under a dialog")
	testing.expect(t, !gler.moves_window_at(ui, {go.x + 5, go.y + 5}), "not by its button")
	testing.expect(t, !gler.moves_window_at(ui, {200, 150}), "nor does the dialog")
	testing.expect(t, !gler.moves_window_at(ui, {300, 250}), "nor what else it covers")
	clear(&ui.events)
	gler.pointer_down(ui, {go.x + 5, go.y + 5})
	gler.pointer_up(ui, {go.x + 5, go.y + 5})
	for ev in gler.poll(ui) do testing.expectf(t, ev.kind != .Action, "the dialog covers the row's button: %v", ev.kind)
	gler.close_dialog(ui, d)
	gler.update(ui)
	testing.expect(t, gler.moves_window_at(ui, {300, 20}))
}

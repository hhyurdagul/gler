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

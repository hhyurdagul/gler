package skald_tests

import "core:strings"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

@(private = "file")
mount_dialog :: proc(ui: ^sk.UI) {
	sk.mount(ui, sk.dialog(id = "confirm", children = {
		sk.text("Delete it?"),
		sk.input(id = "reason"),
		sk.button("Cancel", Msg.Dec, id = "cancel"),
		sk.button("Delete", Msg.Inc, id = "delete"),
	}))
	sk.mount(ui, sk.col(id = "root", children = {
		sk.button("Open", Msg.Inc, id = "open"),
		sk.input(id = "name"),
	}))
}

@(test)
dialog_is_modal :: proc(t: ^testing.T) {
	ui := new_ui(":root { background: #ffffff }", {400, 300})
	defer sk.destroy(ui)
	mount_dialog(ui)
	confirm := sk.find(ui, "confirm")
	name := sk.find(ui, "name")
	sk.focus(ui, name)
	tree := sk.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, "dialog #confirm hidden"), "closed:\n%s", tree)

	sk.open_dialog(ui, confirm)
	testing.expect(t, sk.dialog_open(ui, confirm))
	// Focus moves to its first control; the tree shows it open and centered.
	f, _ := sk.focused(ui)
	testing.expect_value(t, f, sk.find(ui, "reason"))
	r := sk.rect(ui, confirm)
	testing.expect_value(t, r.x + r.w / 2, 200)
	testing.expect_value(t, r.y + r.h / 2, 150)
	tree = sk.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, "dialog #confirm hover open"), "open:\n%s", tree)

	// The rest of the window is inert: covered for clicks, hits land on the
	// dialog, and its controls cannot take focus.
	testing.expect_value(t, sk.click(ui, sk.find(ui, "open")), sk.Click_Result.Covered)
	hit, _ := sk.node_at(ui, {5, 5})
	testing.expect_value(t, hit, confirm)
	testing.expect(t, !sk.focus(ui, name))
	// Tab cycles inside it: reason, cancel, delete, reason.
	sk.key_down(ui, .Tab)
	sk.key_down(ui, .Tab)
	sk.key_down(ui, .Tab)
	f, _ = sk.focused(ui)
	testing.expect_value(t, f, sk.find(ui, "reason"))

	// The backdrop dims the window around it: the white page at 60%.
	canvas := sk.render(ui)
	testing.expect_value(t, raster.pixel(&canvas, 395, 295), [4]u8{153, 153, 153, 255})
	raster.destroy_canvas(&canvas)

	// Escape closes it with a Close event; focus goes back to #name.
	sk.key_down(ui, .Escape)
	testing.expect(t, !sk.dialog_open(ui, confirm))
	events := sk.poll(ui)
	testing.expect(t, len(events) == 1 && events[0].kind == .Close && events[0].node == confirm)
	f, _ = sk.focused(ui)
	testing.expect_value(t, f, name)
	testing.expect_value(t, sk.click(ui, sk.find(ui, "open")), sk.Click_Result.Clicked)

	// Closed by the app: no event. Removed while open: the window is live again.
	clear(&ui.events)
	sk.open_dialog(ui, confirm)
	sk.close_dialog(ui, confirm)
	testing.expect_value(t, len(sk.poll(ui)), 0)
	sk.open_dialog(ui, confirm)
	sk.remove(ui, confirm)
	testing.expect(t, sk.focus(ui, name))
}

@(test)
dialog_by_commands :: proc(t: ^testing.T) {
	commands := `
click #open
expect #confirm:open
type "no longer needed"
expect #reason "no longer needed"
key escape
expect #open:focus
`
	ui := sk.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, commands_name = "dialog.txt", commands = commands})
	defer sk.destroy(ui)
	mount_dialog(ui)
	closes := 0
	for sk.wait(ui) do for ev in sk.poll(ui) {
		if msg, ok := sk.action(ev, Msg); ok && msg == .Inc && ev.node == sk.find(ui, "open") do sk.open_dialog(ui, sk.find(ui, "confirm"))
		if ev.kind == .Close do closes += 1
	}
	testing.expect_value(t, sk.run_failure(ui), "")
	testing.expect_value(t, closes, 1)

	// A click behind the dialog reports it as covered, and changes nothing.
	sk.open_dialog(ui, sk.find(ui, "confirm"))
	testing.expect_value(t, sk.click(ui, sk.find(ui, "name")), sk.Click_Result.Covered)
	testing.expect(t, sk.dialog_open(ui, sk.find(ui, "confirm")))
}

@(private = "file")
has_state :: proc(ui: ^sk.UI, selector: string) -> bool {
	nodes, _ := sk.select(ui, selector)
	return len(nodes) > 0
}

// Closing a dialog gives focus back as it was: a keyboard-focused node shows
// its focus ring again, a mouse-focused one does not.
@(test)
dialog_close_restores_focus_visibility :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer sk.destroy(ui)
	mount_dialog(ui)
	confirm, open := sk.find(ui, "confirm"), sk.find(ui, "open")
	sk.focus(ui, open) // from the keyboard
	testing.expect(t, has_state(ui, "#open:focus-visible"))
	sk.open_dialog(ui, confirm)
	sk.close_dialog(ui, confirm)
	testing.expect(t, has_state(ui, "#open:focus"))
	testing.expect(t, has_state(ui, "#open:focus-visible"))

	sk.blur(ui)
	r := sk.rect(ui, open)
	sk.pointer_down(ui, {r.x + 2, r.y + 2}) // a click focuses without the ring
	sk.pointer_up(ui, {r.x + 2, r.y + 2})
	testing.expect(t, has_state(ui, "#open:focus"))
	testing.expect(t, !has_state(ui, "#open:focus-visible"))
	sk.open_dialog(ui, confirm)
	sk.close_dialog(ui, confirm)
	testing.expect(t, has_state(ui, "#open:focus"))
	testing.expect(t, !has_state(ui, "#open:focus-visible"))
}

// Closing a dialog under another one leaves the top one in charge of focus,
// and closing that returns focus to where the first one was opened from.
@(test)
closing_a_dialog_below_the_top_one :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer sk.destroy(ui)
	mount_dialog(ui)
	sk.mount(ui, sk.dialog(id = "second", children = {sk.button("Inner", Msg.Inc, id = "inner")}))
	confirm, second, open := sk.find(ui, "confirm"), sk.find(ui, "second"), sk.find(ui, "open")
	sk.focus(ui, open)
	sk.open_dialog(ui, confirm)
	sk.open_dialog(ui, second)
	f, _ := sk.focused(ui)
	testing.expect_value(t, f, sk.find(ui, "inner"))

	sk.close_dialog(ui, confirm) // not the top one
	f, _ = sk.focused(ui)
	testing.expect_value(t, f, sk.find(ui, "inner"))
	testing.expect(t, sk.dialog_open(ui, second))
	sk.close_dialog(ui, second)
	ok: bool
	f, ok = sk.focused(ui)
	testing.expect(t, ok)
	testing.expect_value(t, f, open)
}

// A drag begun behind a dialog ends when it opens: the pointer then acts on
// the dialog, and the slider does not follow it.
@(test)
opening_a_dialog_ends_a_drag_behind_it :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.dialog(id = "confirm", children = {sk.button("Ok", Msg.Inc, id = "ok")}))
	sk.mount(ui, sk.col(id = "root", children = {sk.slider(10, 0, 100, 1, id = "vol")}))
	vol := sk.find(ui, "vol")
	r := sk.rect(ui, vol)
	sk.pointer_down(ui, {r.x + 5, r.y + r.h / 2})
	before := sk.slider_value(ui, vol)
	sk.open_dialog(ui, sk.find(ui, "confirm"))
	sk.pointer_move(ui, {r.x + r.w - 5, r.y + r.h / 2})
	testing.expect_value(t, sk.slider_value(ui, vol), before)
}

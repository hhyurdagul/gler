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

	sk.pointer_move(ui, {5, 5}) // over the window: the backdrop takes the hover
	sk.open_dialog(ui, confirm)
	testing.expect(t, sk.is_dialog_open(ui, confirm))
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
	testing.expect(t, !sk.is_dialog_open(ui, confirm))
	events := without_focus(ui)
	testing.expect(t, len(events) == 1 && events[0].kind == .Close && events[0].node == confirm)
	f, _ = sk.focused(ui)
	testing.expect_value(t, f, name)
	testing.expect_value(t, sk.click(ui, sk.find(ui, "open")), sk.Click_Result.Clicked)

	// Closed by the app: no event. Removed while open: the window is live again.
	clear(&ui.events)
	sk.open_dialog(ui, confirm)
	sk.close_dialog(ui, confirm)
	testing.expect_value(t, len(without_focus(ui)), 0)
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
	testing.expect(t, sk.is_dialog_open(ui, sk.find(ui, "confirm")))
}

@(private = "file")
has_state :: proc(ui: ^sk.UI, selector: string) -> bool {
	nodes, _ := sk.find_all(ui, selector)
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
	testing.expect(t, sk.is_dialog_open(ui, second))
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

// Two open dialogs that overlap: the one opened last paints on top, takes
// the pointer and holds focus, whatever their order in the tree; closing,
// reopening and removing the lower one keep the three in agreement.
@(test)
the_last_opened_dialog_paints_and_hits_on_top :: proc(t: ^testing.T) {
	ui := new_ui(`
		dialog { width: 200px; height: 100px; padding: 0; border: none }
		dialog button { width: 200px; height: 100px; border: none; border-radius: 0; padding: 0 }
		#a button { background: #ff0000 }
		#b button { background: #0000ff }
	`, {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.dialog(id = "a", children = {sk.button("", Msg.Inc, id = "in-a")}))
	sk.mount(ui, sk.dialog(id = "b", children = {sk.button("", Msg.Dec, id = "in-b")}))
	a, b := sk.find(ui, "a"), sk.find(ui, "b")
	center := [2]f32{200, 150}

	agree :: proc(t: ^testing.T, ui: ^sk.UI, center: [2]f32, want: string, color: [4]u8, loc := #caller_location) {
		on := sk.find(ui, want)
		hit, ok := sk.node_at(ui, center)
		testing.expectf(t, ok && hit == on, "the hit is not #%s", want, loc = loc)
		f, has := sk.focused(ui)
		testing.expectf(t, has && f == on, "focus is not in #%s", want, loc = loc)
		canvas := sk.render(ui)
		defer raster.destroy_canvas(&canvas)
		px := canvas.pixels[int(center.y) * canvas.w + int(center.x)]
		testing.expectf(t, px == color, "#%s does not show on top: %v", want, px, loc = loc)
		clear(&ui.events)
		testing.expect_value(t, sk.click(ui, on), sk.Click_Result.Clicked, loc = loc)
		evs := sk.poll(ui)
		testing.expectf(t, len(evs) == 1 && evs[0].node == on, "the click reached %v, not #%s", evs, want, loc = loc)
		clear(&ui.events)
	}

	sk.open_dialog(ui, b)
	sk.open_dialog(ui, a) // opened last, though before #b in the tree
	agree(t, ui, center, "in-a", {255, 0, 0, 255})
	sk.close_dialog(ui, a)
	agree(t, ui, center, "in-b", {0, 0, 255, 255})
	sk.open_dialog(ui, a)
	agree(t, ui, center, "in-a", {255, 0, 0, 255})
	sk.close_dialog(ui, b) // the lower one
	agree(t, ui, center, "in-a", {255, 0, 0, 255})
	sk.open_dialog(ui, b)
	agree(t, ui, center, "in-b", {0, 0, 255, 255})
	sk.remove(ui, b) // the top one goes
	sk.focus(ui, sk.find(ui, "in-a"))
	agree(t, ui, center, "in-a", {255, 0, 0, 255})
}

// While a dialog is open, the wheel over its backdrop, PageDown from a
// button in it and its scrollable content's ends do not scroll what is
// behind it; once it closes they do again.
@(test)
scrolling_stops_at_an_open_dialog :: proc(t: ^testing.T) {
	ui := new_ui(`
		:root { overflow: auto }
		#page { height: 2000px; flex-shrink: 0 }
		#inner { height: 60px; overflow: auto }
		#tall { height: 200px; flex-shrink: 0 }
	`, {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "page"))
	sk.mount(ui, sk.dialog(id = "d", children = {
		sk.button("Ok", Msg.Inc, id = "ok"),
		sk.col(id = "inner", children = {sk.col(id = "tall")}),
	}))
	root, d, inner := sk.root(ui), sk.find(ui, "d"), sk.find(ui, "inner")
	sk.update(ui)
	sk.open_dialog(ui, d)
	sk.update(ui)

	sk.pointer_wheel(ui, {5, 5}, {0, 100}) // over the backdrop
	testing.expect_value(t, sk.scroll_offset(ui, root), [2]f32{0, 0})
	sk.key_down(ui, .Page_Down) // focus is on #ok
	testing.expect_value(t, sk.scroll_offset(ui, root), [2]f32{0, 0})
	r := sk.rect(ui, inner)
	for _ in 0 ..< 10 do sk.pointer_wheel(ui, {r.x + r.w / 2, r.y + r.h / 2}, {0, 100}) // past its end
	testing.expect(t, sk.scroll_offset(ui, inner).y > 0, "the dialog's own content scrolls")
	testing.expect_value(t, sk.scroll_offset(ui, root), [2]f32{0, 0})

	sk.close_dialog(ui, d)
	sk.pointer_wheel(ui, {5, 5}, {0, 100})
	testing.expect_value(t, sk.scroll_offset(ui, root), [2]f32{0, 100})
}

// Opening a dialog ends what began behind it without acting on it: a text
// selection there copies nothing, a press held through the dialog and
// released over its button presses nothing. A fresh click works.
@(test)
opening_a_dialog_ends_a_selection_and_a_press_behind_it :: proc(t: ^testing.T) {
	ui := new_ui("#root { align-items: flex-start }", {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.dialog(id = "d", children = {sk.button("Ok", Msg.Dec, id = "ok")}))
	sk.mount(ui, sk.col(id = "root", children = {sk.text("Some text to select", id = "note"), sk.button("Go", Msg.Inc, id = "go")}))
	d, note, go := sk.find(ui, "d"), sk.find(ui, "note"), sk.find(ui, "go")
	sk.update(ui)
	n := sk.rect(ui, note)
	sk.pointer_down(ui, {n.x + 1, n.y + n.h / 2}, 3)
	sk.pointer_up(ui, {n.x + 1, n.y + n.h / 2})
	sk.open_dialog(ui, d)
	sk.key_down(ui, .C, {sk.PRIMARY_MOD})
	testing.expectf(t, ui.clipboard == "", "copied %q from behind the dialog", ui.clipboard)
	sk.close_dialog(ui, d)

	clear(&ui.events)
	g := sk.rect(ui, go)
	at := [2]f32{g.x + g.w / 2, g.y + g.h / 2}
	sk.pointer_down(ui, at)
	sk.open_dialog(ui, d)
	sk.close_dialog(ui, d)
	sk.pointer_up(ui, at)
	for ev in sk.poll(ui) do testing.expectf(t, ev.kind != .Action, "the held press acted: %v", ev)
	clear(&ui.events)
	testing.expect_value(t, sk.click(ui, go), sk.Click_Result.Clicked)
	acted := 0
	for ev in sk.poll(ui) do if ev.kind == .Action do acted += 1
	testing.expect_value(t, acted, 1)
}

// Opening or closing a dialog with the pointer never over the window
// hovers nothing (the pointer's resting place is not a point in it).
@(test)
dialogs_hover_nothing_without_the_pointer :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "top", children = {sk.text("x")}))
	d := sk.mount(ui, sk.dialog(id = "d", children = {sk.button("Ok", Msg.Inc)}))
	sk.update(ui)
	sk.open_dialog(ui, d)
	sk.close_dialog(ui, d)
	sk.update(ui)
	testing.expect(t, !has_state(ui, "#top:hover"), "the top row is hovered")
}

// A press outside a dialog made for it closes it, as Escape does: focus goes
// back, the app hears a Close event and the press reaches nothing behind it.
// Presses in it, what is open over it, and other dialogs keep it open.
@(test)
dialog_light_dismiss :: proc(t: ^testing.T) {
	ui := new_ui("#d { width: 200px; height: 100px; translate: 0 -40px } #root { align-items: start } #behind { width: 60px; height: 40px }", {400, 300})
	defer sk.destroy(ui)
	d, plain, behind: sk.Node
	sk.mount(ui, sk.col(id = "root", children = {sk.button("x", Msg.Inc, id = "behind", ref = &behind)}))
	sk.mount(ui, sk.dialog(id = "d", light_dismiss = true, ref = &d, children = {sk.dropdown({"a", "b"}, id = "pick")}))
	sk.mount(ui, sk.dialog(ref = &plain, children = {sk.text("stays")}))
	sk.focus(ui, behind)
	closes :: proc(ui: ^sk.UI) -> (n: int) {
		for ev in ui.events do if ev.kind == .Close || ev.kind == .Action do n += 1 if ev.kind == .Close else 100
		clear(&ui.events)
		return
	}
	press :: proc(ui: ^sk.UI, pos: [2]f32, button := sk.Mouse_Button.Left) {
		sk.pointer_down(ui, pos, button = button)
		sk.pointer_up(ui, pos, button = button)
	}

	for button in ([]sk.Mouse_Button{.Left, .Right}) {
		sk.open_dialog(ui, d)
		press(ui, {200, 65}, button) // its padding, where the translate put it
		testing.expect(t, sk.is_dialog_open(ui, d))
		press(ui, {200, 195}, button) // its box before the translate: outside
		testing.expect(t, !sk.is_dialog_open(ui, d))
		testing.expect_value(t, closes(ui), 1)
		f, _ := sk.focused(ui)
		testing.expect_value(t, f, behind)
	}
	sk.open_dialog(ui, d)
	press(ui, {20, 20}) // over the button behind it: not pressed
	testing.expect_value(t, closes(ui), 1)

	// The open popup goes first, then the dialog.
	sk.open_dialog(ui, d)
	sk.click(ui, sk.find(ui, "pick"))
	press(ui, {20, 20})
	testing.expect(t, sk.is_dialog_open(ui, d))
	press(ui, {20, 20})
	testing.expect(t, !sk.is_dialog_open(ui, d))
	closes(ui)

	// One on top that does not close so keeps both.
	sk.open_dialog(ui, d)
	sk.open_dialog(ui, plain)
	press(ui, {20, 20})
	testing.expect(t, sk.is_dialog_open(ui, plain) && sk.is_dialog_open(ui, d))
	testing.expect_value(t, closes(ui), 0)
}

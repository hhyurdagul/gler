package gler_tests

import "core:strings"
import "core:testing"
import "../gler"
import raster "../gler/raster"

@(private = "file")
mount_dialog :: proc(ui: ^gler.UI) {
	gler.mount(ui, gler.dialog(id = "confirm", children = {
		gler.text("Delete it?"),
		gler.input(id = "reason"),
		gler.button("Cancel", Msg.Dec, id = "cancel"),
		gler.button("Delete", Msg.Inc, id = "delete"),
	}))
	gler.mount(ui, gler.col(id = "root", children = {
		gler.button("Open", Msg.Inc, id = "open"),
		gler.input(id = "name"),
	}))
}

@(test)
dialog_is_modal :: proc(t: ^testing.T) {
	ui := new_ui(":root { background: #ffffff }", {400, 300})
	defer gler.destroy(ui)
	mount_dialog(ui)
	confirm := gler.find(ui, "confirm")
	name := gler.find(ui, "name")
	gler.focus(ui, name)
	tree := gler.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, "dialog #confirm hidden"), "closed:\n%s", tree)

	gler.pointer_move(ui, {5, 5}) // over the window: the backdrop takes the hover
	gler.open_dialog(ui, confirm)
	testing.expect(t, gler.is_dialog_open(ui, confirm))
	// Focus moves to its first control; the tree shows it open and centered.
	f, _ := gler.focused(ui)
	testing.expect_value(t, f, gler.find(ui, "reason"))
	r := gler.rect(ui, confirm)
	testing.expect_value(t, r.x + r.w / 2, 200)
	testing.expect_value(t, r.y + r.h / 2, 150)
	tree = gler.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, "dialog #confirm hover open"), "open:\n%s", tree)

	// The rest of the window is inert: covered for clicks, hits land on the
	// dialog, and its controls cannot take focus.
	testing.expect_value(t, gler.click(ui, gler.find(ui, "open")), gler.Click_Result.Covered)
	hit, _ := gler.node_at(ui, {5, 5})
	testing.expect_value(t, hit, confirm)
	testing.expect(t, !gler.focus(ui, name))
	// Tab cycles inside it: reason, cancel, delete, reason.
	gler.key_down(ui, .Tab)
	gler.key_down(ui, .Tab)
	gler.key_down(ui, .Tab)
	f, _ = gler.focused(ui)
	testing.expect_value(t, f, gler.find(ui, "reason"))

	// The backdrop dims the window around it: the white page at 60%.
	canvas := gler.render(ui)
	testing.expect_value(t, raster.pixel(&canvas, 395, 295), [4]u8{153, 153, 153, 255})
	raster.destroy_canvas(&canvas)

	// Escape closes it with a Close event; focus goes back to #name.
	gler.key_down(ui, .Escape)
	testing.expect(t, !gler.is_dialog_open(ui, confirm))
	events := without_focus(ui)
	testing.expect(t, len(events) == 1 && events[0].kind == .Close && events[0].node == confirm)
	f, _ = gler.focused(ui)
	testing.expect_value(t, f, name)
	testing.expect_value(t, gler.click(ui, gler.find(ui, "open")), gler.Click_Result.Clicked)

	// Closed by the app: no event. Removed while open: the window is live again.
	clear(&ui.events)
	gler.open_dialog(ui, confirm)
	gler.close_dialog(ui, confirm)
	testing.expect_value(t, len(without_focus(ui)), 0)
	gler.open_dialog(ui, confirm)
	gler.remove(ui, confirm)
	testing.expect(t, gler.focus(ui, name))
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
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, commands_name = "dialog.txt", commands = commands})
	defer gler.destroy(ui)
	mount_dialog(ui)
	closes := 0
	for gler.wait(ui) do for ev in gler.poll(ui) {
		if msg, ok := gler.action(ev, Msg); ok && msg == .Inc && ev.node == gler.find(ui, "open") do gler.open_dialog(ui, gler.find(ui, "confirm"))
		if ev.kind == .Close do closes += 1
	}
	testing.expect_value(t, gler.run_failure(ui), "")
	testing.expect_value(t, closes, 1)

	// A click behind the dialog reports it as covered, and changes nothing.
	gler.open_dialog(ui, gler.find(ui, "confirm"))
	testing.expect_value(t, gler.click(ui, gler.find(ui, "name")), gler.Click_Result.Covered)
	testing.expect(t, gler.is_dialog_open(ui, gler.find(ui, "confirm")))
}

@(private = "file")
has_state :: proc(ui: ^gler.UI, selector: string) -> bool {
	nodes, _ := gler.find_all(ui, selector)
	return len(nodes) > 0
}

// Closing a dialog gives focus back as it was: a keyboard-focused node shows
// its focus ring again, a mouse-focused one does not.
@(test)
dialog_close_restores_focus_visibility :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer gler.destroy(ui)
	mount_dialog(ui)
	confirm, open := gler.find(ui, "confirm"), gler.find(ui, "open")
	gler.focus(ui, open) // from the keyboard
	testing.expect(t, has_state(ui, "#open:focus-visible"))
	gler.open_dialog(ui, confirm)
	gler.close_dialog(ui, confirm)
	testing.expect(t, has_state(ui, "#open:focus"))
	testing.expect(t, has_state(ui, "#open:focus-visible"))

	gler.blur(ui)
	r := gler.rect(ui, open)
	gler.pointer_down(ui, {r.x + 2, r.y + 2}) // a click focuses without the ring
	gler.pointer_up(ui, {r.x + 2, r.y + 2})
	testing.expect(t, has_state(ui, "#open:focus"))
	testing.expect(t, !has_state(ui, "#open:focus-visible"))
	gler.open_dialog(ui, confirm)
	gler.close_dialog(ui, confirm)
	testing.expect(t, has_state(ui, "#open:focus"))
	testing.expect(t, !has_state(ui, "#open:focus-visible"))
}

// Closing a dialog under another one leaves the top one in charge of focus,
// and closing that returns focus to where the first one was opened from.
@(test)
closing_a_dialog_below_the_top_one :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer gler.destroy(ui)
	mount_dialog(ui)
	gler.mount(ui, gler.dialog(id = "second", children = {gler.button("Inner", Msg.Inc, id = "inner")}))
	confirm, second, open := gler.find(ui, "confirm"), gler.find(ui, "second"), gler.find(ui, "open")
	gler.focus(ui, open)
	gler.open_dialog(ui, confirm)
	gler.open_dialog(ui, second)
	f, _ := gler.focused(ui)
	testing.expect_value(t, f, gler.find(ui, "inner"))

	gler.close_dialog(ui, confirm) // not the top one
	f, _ = gler.focused(ui)
	testing.expect_value(t, f, gler.find(ui, "inner"))
	testing.expect(t, gler.is_dialog_open(ui, second))
	gler.close_dialog(ui, second)
	ok: bool
	f, ok = gler.focused(ui)
	testing.expect(t, ok)
	testing.expect_value(t, f, open)
}

// A drag begun behind a dialog ends when it opens: the pointer then acts on
// the dialog, and the slider does not follow it.
@(test)
opening_a_dialog_ends_a_drag_behind_it :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.dialog(id = "confirm", children = {gler.button("Ok", Msg.Inc, id = "ok")}))
	gler.mount(ui, gler.col(id = "root", children = {gler.slider(10, 0, 100, 1, id = "vol")}))
	vol := gler.find(ui, "vol")
	r := gler.rect(ui, vol)
	gler.pointer_down(ui, {r.x + 5, r.y + r.h / 2})
	before := gler.slider_value(ui, vol)
	gler.open_dialog(ui, gler.find(ui, "confirm"))
	gler.pointer_move(ui, {r.x + r.w - 5, r.y + r.h / 2})
	testing.expect_value(t, gler.slider_value(ui, vol), before)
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
	defer gler.destroy(ui)
	gler.mount(ui, gler.dialog(id = "a", children = {gler.button("", Msg.Inc, id = "in-a")}))
	gler.mount(ui, gler.dialog(id = "b", children = {gler.button("", Msg.Dec, id = "in-b")}))
	a, b := gler.find(ui, "a"), gler.find(ui, "b")
	center := [2]f32{200, 150}

	agree :: proc(t: ^testing.T, ui: ^gler.UI, center: [2]f32, want: string, color: [4]u8, loc := #caller_location) {
		on := gler.find(ui, want)
		hit, ok := gler.node_at(ui, center)
		testing.expectf(t, ok && hit == on, "the hit is not #%s", want, loc = loc)
		f, has := gler.focused(ui)
		testing.expectf(t, has && f == on, "focus is not in #%s", want, loc = loc)
		canvas := gler.render(ui)
		defer raster.destroy_canvas(&canvas)
		px := canvas.pixels[int(center.y) * canvas.w + int(center.x)]
		testing.expectf(t, px == color, "#%s does not show on top: %v", want, px, loc = loc)
		clear(&ui.events)
		testing.expect_value(t, gler.click(ui, on), gler.Click_Result.Clicked, loc = loc)
		evs := gler.poll(ui)
		testing.expectf(t, len(evs) == 1 && evs[0].node == on, "the click reached %v, not #%s", evs, want, loc = loc)
		clear(&ui.events)
	}

	gler.open_dialog(ui, b)
	gler.open_dialog(ui, a) // opened last, though before #b in the tree
	agree(t, ui, center, "in-a", {255, 0, 0, 255})
	gler.close_dialog(ui, a)
	agree(t, ui, center, "in-b", {0, 0, 255, 255})
	gler.open_dialog(ui, a)
	agree(t, ui, center, "in-a", {255, 0, 0, 255})
	gler.close_dialog(ui, b) // the lower one
	agree(t, ui, center, "in-a", {255, 0, 0, 255})
	gler.open_dialog(ui, b)
	agree(t, ui, center, "in-b", {0, 0, 255, 255})
	gler.remove(ui, b) // the top one goes
	gler.focus(ui, gler.find(ui, "in-a"))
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
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "page"))
	gler.mount(ui, gler.dialog(id = "d", children = {
		gler.button("Ok", Msg.Inc, id = "ok"),
		gler.col(id = "inner", children = {gler.col(id = "tall")}),
	}))
	root, d, inner := gler.root(ui), gler.find(ui, "d"), gler.find(ui, "inner")
	gler.update(ui)
	gler.open_dialog(ui, d)
	gler.update(ui)

	gler.pointer_wheel(ui, {5, 5}, {0, 100}) // over the backdrop
	testing.expect_value(t, gler.scroll_offset(ui, root), [2]f32{0, 0})
	gler.key_down(ui, .Page_Down) // focus is on #ok
	testing.expect_value(t, gler.scroll_offset(ui, root), [2]f32{0, 0})
	r := gler.rect(ui, inner)
	for _ in 0 ..< 10 do gler.pointer_wheel(ui, {r.x + r.w / 2, r.y + r.h / 2}, {0, 100}) // past its end
	testing.expect(t, gler.scroll_offset(ui, inner).y > 0, "the dialog's own content scrolls")
	testing.expect_value(t, gler.scroll_offset(ui, root), [2]f32{0, 0})

	gler.close_dialog(ui, d)
	gler.pointer_wheel(ui, {5, 5}, {0, 100})
	testing.expect_value(t, gler.scroll_offset(ui, root), [2]f32{0, 100})
}

// Opening a dialog ends what began behind it without acting on it: a text
// selection there copies nothing, a press held through the dialog and
// released over its button presses nothing. A fresh click works.
@(test)
opening_a_dialog_ends_a_selection_and_a_press_behind_it :: proc(t: ^testing.T) {
	ui := new_ui("#root { align-items: flex-start }", {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.dialog(id = "d", children = {gler.button("Ok", Msg.Dec, id = "ok")}))
	gler.mount(ui, gler.col(id = "root", children = {gler.text("Some text to select", id = "note"), gler.button("Go", Msg.Inc, id = "go")}))
	d, note, go := gler.find(ui, "d"), gler.find(ui, "note"), gler.find(ui, "go")
	gler.update(ui)
	n := gler.rect(ui, note)
	gler.pointer_down(ui, {n.x + 1, n.y + n.h / 2}, clicks = 3)
	gler.pointer_up(ui, {n.x + 1, n.y + n.h / 2})
	gler.open_dialog(ui, d)
	gler.key_down(ui, .C, {gler.PRIMARY_MOD})
	testing.expectf(t, ui.clipboard == "", "copied %q from behind the dialog", ui.clipboard)
	gler.close_dialog(ui, d)

	clear(&ui.events)
	g := gler.rect(ui, go)
	at := [2]f32{g.x + g.w / 2, g.y + g.h / 2}
	gler.pointer_down(ui, at)
	gler.open_dialog(ui, d)
	gler.close_dialog(ui, d)
	gler.pointer_up(ui, at)
	for ev in gler.poll(ui) do testing.expectf(t, ev.kind != .Action, "the held press acted: %v", ev)
	clear(&ui.events)
	testing.expect_value(t, gler.click(ui, go), gler.Click_Result.Clicked)
	acted := 0
	for ev in gler.poll(ui) do if ev.kind == .Action do acted += 1
	testing.expect_value(t, acted, 1)
}

// Opening or closing a dialog with the pointer never over the window
// hovers nothing (the pointer's resting place is not a point in it).
@(test)
dialogs_hover_nothing_without_the_pointer :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "top", children = {gler.text("x")}))
	d := gler.mount(ui, gler.dialog(id = "d", children = {gler.button("Ok", Msg.Inc)}))
	gler.update(ui)
	gler.open_dialog(ui, d)
	gler.close_dialog(ui, d)
	gler.update(ui)
	testing.expect(t, !has_state(ui, "#top:hover"), "the top row is hovered")
}

// A press outside a dialog made for it closes it, as Escape does: focus goes
// back, the app hears a Close event and the press reaches nothing behind it.
// Presses in it, what is open over it, and other dialogs keep it open.
@(test)
dialog_light_dismiss :: proc(t: ^testing.T) {
	ui := new_ui("#d { width: 200px; height: 100px; translate: 0 -40px } #root { align-items: start } #behind { width: 60px; height: 40px }", {400, 300})
	defer gler.destroy(ui)
	d, plain, behind: gler.Node
	gler.mount(ui, gler.col(id = "root", children = {gler.button("x", Msg.Inc, id = "behind", ref = &behind)}))
	gler.mount(ui, gler.dialog(id = "d", light_dismiss = true, ref = &d, children = {gler.dropdown({"a", "b"}, id = "pick")}))
	gler.mount(ui, gler.dialog(ref = &plain, children = {gler.text("stays")}))
	gler.focus(ui, behind)
	closes :: proc(ui: ^gler.UI) -> (n: int) {
		for ev in ui.events do if ev.kind == .Close || ev.kind == .Action do n += 1 if ev.kind == .Close else 100
		clear(&ui.events)
		return
	}
	press :: proc(ui: ^gler.UI, pos: [2]f32, button := gler.Mouse_Button.Left) {
		gler.pointer_down(ui, pos, button = button)
		gler.pointer_up(ui, pos, button = button)
	}

	for button in ([]gler.Mouse_Button{.Left, .Right}) {
		gler.open_dialog(ui, d)
		press(ui, {200, 65}, button) // its padding, where the translate put it
		testing.expect(t, gler.is_dialog_open(ui, d))
		press(ui, {200, 195}, button) // its box before the translate: outside
		testing.expect(t, !gler.is_dialog_open(ui, d))
		testing.expect_value(t, closes(ui), 1)
		f, _ := gler.focused(ui)
		testing.expect_value(t, f, behind)
	}
	gler.open_dialog(ui, d)
	press(ui, {20, 20}) // over the button behind it: not pressed
	testing.expect_value(t, closes(ui), 1)

	// The open popup goes first, then the dialog.
	gler.open_dialog(ui, d)
	gler.click(ui, gler.find(ui, "pick"))
	press(ui, {20, 20})
	testing.expect(t, gler.is_dialog_open(ui, d))
	press(ui, {20, 20})
	testing.expect(t, !gler.is_dialog_open(ui, d))
	closes(ui)

	// One on top that does not close so keeps both.
	gler.open_dialog(ui, d)
	gler.open_dialog(ui, plain)
	press(ui, {20, 20})
	testing.expect(t, gler.is_dialog_open(ui, plain) && gler.is_dialog_open(ui, d))
	testing.expect_value(t, closes(ui), 0)
}

// A popover the app mounted anywhere works over an open dialog when it opened
// after it: an app's one context menu. It closes with the dialog.
@(test)
popovers_open_over_a_dialog :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer gler.destroy(ui)
	dialog, field, menu, item, behind: gler.Node
	gler.mount(ui, gler.button("Behind", Msg.Inc, ref = &behind))
	gler.mount(ui, gler.dialog(ref = &dialog, children = {gler.input(ref = &field)}))
	gler.mount(ui, gler.menu({gler.menu_item("Paste", Msg.Inc, ref = &item)}, ref = &menu))
	gler.open_dialog(ui, dialog)
	gler.open_popover_at(ui, menu, {200, 150})
	gler.key_down(ui, .Down)
	f, _ := gler.focused(ui)
	testing.expect(t, f == item, "the keys reach it")
	gler.key_down(ui, .Escape)
	f, _ = gler.focused(ui)
	testing.expect(t, f == field && gler.is_dialog_open(ui, dialog), "the focus comes back")
	gler.open_popover_at(ui, menu, {200, 150})
	testing.expect_value(t, gler.click(ui, item), gler.Click_Result.Clicked)
	testing.expect(t, !gler.focus(ui, behind), "what is behind the dialog stays out of reach")
	gler.open_popover_at(ui, menu, {200, 150})
	gler.close_dialog(ui, dialog)
	testing.expect(t, !gler.is_popover_open(ui, menu))
}

// Opened from a button in a popover (which closes: it is behind), a dialog
// gives the focus back to where the popover would have.
@(test)
dialog_opened_from_a_popover_gives_focus_back :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer gler.destroy(ui)
	dialog, open, pop: gler.Node
	gler.mount(ui, gler.button("Open", Msg.Inc, ref = &open))
	gler.mount(ui, gler.dialog(ref = &dialog, children = {gler.button("Ok", Msg.Inc)}))
	gler.mount(ui, gler.popover(ref = &pop, children = {gler.button("Ask", Msg.Inc)}))
	gler.focus(ui, open)
	gler.open_popover(ui, pop, open)
	gler.open_dialog(ui, dialog)
	testing.expect(t, !gler.is_popover_open(ui, pop))
	gler.key_down(ui, .Escape)
	f, _ := gler.focused(ui)
	testing.expect(t, f == open)
}

// Opened with the mouse, a dialog's first control has the focus without its
// ring (and its tooltip stays away); opened with a key, with it. Either way it
// is scrolled into view.
@(test)
dialog_focus_ring_follows_the_input :: proc(t: ^testing.T) {
	ui := new_ui("", {300, 200})
	defer gler.destroy(ui)
	dialog, open, ok: gler.Node
	lines := make([]gler.Desc, 31, context.temp_allocator)
	for &l in lines[:30] do l = gler.text("A line of the license")
	lines[30] = gler.button("Ok", Msg.Inc, tooltip = "Agree", ref = &ok)
	gler.mount(ui, gler.button("Open", Msg.Inc, ref = &open))
	gler.mount(ui, gler.dialog(ref = &dialog, children = lines))
	ring :: proc(ui: ^gler.UI) -> int {
		found, _ := gler.find_all(ui, ":focus-visible")
		return len(found)
	}
	gler.click(ui, open)
	gler.open_dialog(ui, dialog)
	f, _ := gler.focused(ui)
	testing.expect(t, f == ok)
	testing.expect_value(t, ring(ui), 0)
	r := gler.rect(ui, ok)
	testing.expectf(t, r.y + r.h <= 200, "it shows: %v", r)
	gler.step_clock(ui, 600)
	gler.update(ui)
	testing.expect(t, !strings.contains(gler.snapshot_text(ui, context.temp_allocator), "tooltip \"Agree\""))
	gler.key_down(ui, .Escape)
	testing.expect(t, !gler.is_dialog_open(ui, dialog))

	gler.focus(ui, open)
	gler.key_down(ui, .Enter)
	gler.open_dialog(ui, dialog)
	testing.expect_value(t, ring(ui), 1)
}

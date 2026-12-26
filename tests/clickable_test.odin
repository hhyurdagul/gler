package gler_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "../gler"

@(private = "file")
Act :: enum {Play, Like}

@(private = "file")
CSS :: `#track { width: 600px; height: 48px; gap: 8px; align-items: center } #like { width: 60px } #note { width: 100px }`

@(private = "file")
mount_track :: proc(ui: ^gler.UI, label := "") {
	gler.mount(ui, gler.col(children = {
		gler.clickable(gler.row(id = "track", children = {
			gler.text("Song", id = "title"),
			gler.text("Artist", id = "artist"),
			gler.button("♥", Act.Like, id = "like"),
			gler.input(id = "note", label = "Note"),
		}), Act.Play, label = label),
		gler.button("After", Act.Like, id = "after"),
	}))
	gler.update(ui)
}

// The Action events of the last input, cleared as the next `wait` would.
@(private = "file")
actions :: proc(ui: ^gler.UI, allocator := context.temp_allocator) -> []gler.Event {
	out := make([dynamic]gler.Event, allocator)
	for ev in gler.poll(ui) do if ev.kind == .Action do append(&out, ev)
	clear(&ui.events)
	return out[:]
}

@(private = "file")
center :: proc(ui: ^gler.UI, node: gler.Node) -> [2]f32 {
	r := gler.rect(ui, node)
	return {r.x + r.w / 2, r.y + r.h / 2}
}

@(test)
clickable_reports_clicks :: proc(t: ^testing.T) {
	ui := new_ui(CSS + ` #track:active { background-color: #ff0000 }`, {700, 300})
	defer gler.destroy(ui)
	mount_track(ui)
	track := gler.find(ui, "track")
	testing.expect_value(t, gler.click(ui, track), gler.Click_Result.Clicked)
	evs := actions(ui)
	testing.expect_value(t, len(evs), 1)
	msg, ok := gler.action(evs[0], Act)
	testing.expect(t, ok && msg == .Play && evs[0].node == track, "the box reports its action")

	// A press on its text presses the box: :active, focus without
	// :focus-visible, no text selection; the release clicks it.
	title := center(ui, gler.find(ui, "title"))
	gler.pointer_down(ui, title)
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, track).background, gler.Color{255, 0, 0, 255})
	focused, has_focus := gler.focused(ui)
	testing.expect(t, has_focus && focused == track, "a press focuses the box")
	testing.expect(t, !gler.is_valid(ui, ui.selected), "no text selection inside a clickable box")
	gler.pointer_up(ui, title)
	evs = actions(ui)
	testing.expect(t, len(evs) == 1 && evs[0].node == track, "a click on its content clicks the box")

	// The pointer cursor over the box and its text, the text cursor over
	// the input inside it.
	testing.expect_value(t, gler.cursor_at(ui, title), gler.Cursor.Pointer)
	testing.expect_value(t, gler.cursor_at(ui, {gler.rect(ui, track).x + 1, center(ui, track).y}), gler.Cursor.Pointer)
	testing.expect_value(t, gler.cursor_at(ui, center(ui, gler.find(ui, "note"))), gler.Cursor.Text)
}

@(test)
clickable_cursor_follows_css :: proc(t: ^testing.T) {
	ui := new_ui(CSS + ` #track { cursor: default }`, {700, 300})
	defer gler.destroy(ui)
	mount_track(ui)
	testing.expect_value(t, gler.cursor_at(ui, center(ui, gler.find(ui, "title"))), gler.Cursor.Default)
}

// A control inside the box keeps its own clicks.
@(test)
clickable_inner_controls_win :: proc(t: ^testing.T) {
	ui := new_ui(CSS, {700, 300})
	defer gler.destroy(ui)
	mount_track(ui)
	like := gler.find(ui, "like")
	testing.expect_value(t, gler.click(ui, like), gler.Click_Result.Clicked)
	evs := actions(ui)
	testing.expect_value(t, len(evs), 1)
	msg, _ := gler.action(evs[0], Act)
	testing.expect(t, msg == .Like && evs[0].node == like, "the inner button's action only")

	note := gler.find(ui, "note")
	testing.expect_value(t, gler.click(ui, note), gler.Click_Result.Clicked)
	testing.expect_value(t, len(actions(ui)), 0)
	focused, _ := gler.focused(ui)
	testing.expect(t, focused == note, "the input takes the press")

	// A disabled button inside does nothing, not even for the box.
	gler.set_disabled(ui, like, true)
	testing.expect_value(t, gler.click(ui, like), gler.Click_Result.Disabled)
	testing.expect_value(t, len(actions(ui)), 0)
}

@(test)
clickable_keyboard :: proc(t: ^testing.T) {
	ui := new_ui(CSS + ` #track:focus-visible { background-color: #00ff00 }`, {700, 300})
	defer gler.destroy(ui)
	mount_track(ui)
	track := gler.find(ui, "track")
	gler.key_down(ui, .Tab)
	focused, _ := gler.focused(ui)
	testing.expect(t, focused == track, "the box is the first tab stop")
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, track).background, gler.Color{0, 255, 0, 255})
	gler.key_down(ui, .Enter)
	gler.key_down(ui, .Space)
	evs := actions(ui)
	testing.expect_value(t, len(evs), 2)
	for ev in evs do testing.expect(t, ev.node == track, "Enter and Space press the box")
	// The event tells which key pressed it (a click carries none).
	testing.expect(t, evs[0].key == .Enter && evs[1].key == .Space, "the keys")
	gler.click(ui, track)
	evs = actions(ui)
	testing.expect(t, len(evs) == 1 && evs[0].key == .None, "a click has no key")
	// Then the controls inside it, in tree order.
	gler.key_down(ui, .Tab)
	focused, _ = gler.focused(ui)
	testing.expect(t, focused == gler.find(ui, "like"), "tab moves into the box")
}

@(test)
clickable_disabled :: proc(t: ^testing.T) {
	ui := new_ui(CSS, {700, 300})
	defer gler.destroy(ui)
	mount_track(ui)
	track := gler.find(ui, "track")
	gler.focus(ui, track)
	gler.set_disabled(ui, track, true)
	_, has_focus := gler.focused(ui)
	testing.expect(t, !has_focus, "disabling it drops its focus")
	testing.expect_value(t, gler.click(ui, track), gler.Click_Result.Disabled)
	testing.expect_value(t, len(actions(ui)), 0)
	testing.expect(t, !gler.focus(ui, track), "a disabled box takes no focus")
	testing.expect_value(t, gler.cursor_at(ui, center(ui, gler.find(ui, "title"))), gler.Cursor.Default)
	gler.key_down(ui, .Tab)
	focused, _ := gler.focused(ui)
	testing.expect(t, focused != track && focused != gler.find(ui, "like"), "tab skips it and what is in it")
	gler.set_disabled(ui, track, false)
	testing.expect_value(t, gler.click(ui, track), gler.Click_Result.Clicked)
	testing.expect_value(t, len(actions(ui)), 1)
}

@(test)
clickable_accessibility :: proc(t: ^testing.T) {
	ui := new_ui(CSS, {700, 300})
	defer gler.destroy(ui)
	mount_track(ui)
	track := gler.find(ui, "track")
	tree := gler.a11y_tree(ui)
	for a in tree {
		if a.node != track do continue
		testing.expect_value(t, a.role, gler.Role.Button)
		testing.expect_value(t, a.name, "Song Artist ♥") // its shown descendants' text
		testing.expect(t, .Focusable in a.states, "focusable")
	}
	testing.expect(t, .Activate in gler.a11y_actions_of(ui, track), "it can be activated")
	testing.expect(t, gler.a11y_do(ui, track, .Activate), "activate")
	testing.expect_value(t, len(actions(ui)), 1)

	// A label names it instead; a plain row stays a group.
	gler.destroy(ui)
	ui = new_ui(CSS, {700, 300})
	mount_track(ui, label = "Play Song")
	for a in gler.a11y_tree(ui) {
		if a.node == gler.find(ui, "track") do testing.expect_value(t, a.name, "Play Song")
		if a.node == gler.root(ui) do continue
		if a.role == .Group do testing.expect_value(t, a.name, "")
	}
}

// The `click`, `focus` and `key` commands work on it, and `tree` shows its
// action.
@(test)
clickable_commands :: proc(t: ^testing.T) {
	ui := gler.create({quiet = true, ignore_args = true, no_window = true, size = {700, 300}, commands_name = "clickable.txt", commands = `click #track
expect #count 1
click #like
expect #count 1
click #title
expect #count 2
focus #track
key enter space
expect #count 4
expect "#track:focus-visible"
`})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "app.css", CSS)
	mount_track(ui)
	gler.add(ui, gler.root(ui), gler.text("0", id = "count"))
	n := 0
	for gler.wait(ui) {
		for ev in gler.poll(ui) {
			msg := gler.action(ev, Act) or_continue
			if msg != .Play do continue
			n += 1
			gler.set_text(ui, gler.find(ui, "count"), fmt.tprint(n))
		}
	}
	testing.expect_value(t, gler.run_failure(ui), "")
	testing.expect_value(t, n, 4)
}

@(private = "file")
Cell :: enum {Pick}

// A helper that returns a Desc built from a `children = {...}` literal hands
// back children that outlive its stack frame: the constructors copy them.
@(private = "file")
card :: proc(title: string, n: int) -> gler.Desc {
	return gler.row(id = fmt.tprintf("card-%d", n), children = {gler.text(title), gler.text(fmt.tprintf("#%d", n))})
}

@(private = "file")
scribble :: proc() -> int {
	junk: [512]int
	for &j, k in junk do j = k * 7 + 1
	sum := 0
	for j in junk do sum += j
	return sum
}

@(test)
children_outlive_the_helper_that_returns_them :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	a, b := card("First", 1), card("Second", 2)
	testing.expect(t, scribble() != 0)
	root := gler.mount(ui, gler.col(children = {a, b}))
	gler.update(ui)
	testing.expect_value(t, len(gler.children(ui, root)), 2)
	testing.expect_value(t, gler.get_text(ui, gler.children(ui, gler.find(ui, "card-1"))[0]), "First")
	testing.expect_value(t, gler.get_text(ui, gler.children(ui, gler.find(ui, "card-2"))[1]), "#2")
}

// Buttons and clickable boxes that share one message tell their events apart
// by the integer given with them.
@(test)
actions_carry_an_integer_payload :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.button("A", Cell.Pick, data = 7, id = "a"),
		gler.clickable(gler.row(id = "b", children = {gler.text("B")}), Cell.Pick, data = -3),
		gler.button("C", Cell.Pick, id = "c"),
	}))
	gler.update(ui)
	want := [?]struct {id: string, data: int}{{"a", 7}, {"b", -3}, {"c", 0}}
	for w in want {
		clear(&ui.events)
		node := gler.find(ui, w.id)
		testing.expect_value(t, gler.click(ui, node), gler.Click_Result.Clicked)
		evs := actions(ui)
		testing.expect_value(t, len(evs), 1)
		msg, ok := gler.action(evs[0], Cell)
		testing.expect(t, ok && msg == .Pick && evs[0].node == node, w.id)
		testing.expect_value(t, evs[0].action.data, w.data)
	}
}

// A control a transform moves into the window can be clicked, though layout
// put it outside; one moved out of it cannot, though layout put it inside.
@(test)
click_follows_transforms :: proc(t: ^testing.T) {
	ui := new_ui(`
#in { margin-left: 700px; width: 80px; transform: translateX(-600px) }
#out { width: 80px; transform: translateX(900px) }
`, {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.button("In", Act.Like, id = "in"),
		gler.button("Out", Act.Play, id = "out"),
	}))
	gler.update(ui)
	testing.expect_value(t, gler.click(ui, gler.find(ui, "in")), gler.Click_Result.Clicked)
	evs := actions(ui)
	testing.expect_value(t, len(evs), 1)
	if len(evs) == 1 do testing.expect_value(t, evs[0].node, gler.find(ui, "in"))
	testing.expect_value(t, gler.click(ui, gler.find(ui, "out")), gler.Click_Result.Hidden)
	testing.expect_value(t, len(actions(ui)), 0)
}

// Hover, the tree's `clipped` and the usability checks agree with click
// about controls a transform moves into or out of the window.
@(test)
hover_and_checks_follow_transforms :: proc(t: ^testing.T) {
	CSS :: `
#in { margin-left: 700px; width: 80px; transform: translateX(-600px) }
#out { width: 80px; transform: translateX(900px) }
`
	commands := "hover #in\nexpect \"#in:hover\"\nhover #out\nexpect \"#in:hover\"\n"
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, commands_name = "hover.txt", commands = commands})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "t.css", CSS)
	gler.mount(ui, gler.col(children = {
		gler.button("In", Act.Like, id = "in"),
		gler.button("Out", Act.Play, id = "out"),
	}))
	for gler.wait(ui) do clear(&ui.batch)
	testing.expectf(t, gler.run_failure(ui) == "", "%s", gler.run_failure(ui))

	tree := gler.snapshot_text(ui, context.temp_allocator)
	for line in strings.split_lines(tree, context.temp_allocator) {
		if strings.contains(line, "#in ") {
			testing.expectf(t, !strings.contains(line, "clipped"), "moved into the window, yet clipped: %s", line)
		}
		if strings.contains(line, "#out ") {
			testing.expectf(t, strings.contains(line, "clipped"), "moved out of the window, yet not clipped: %s", line)
		}
	}
	issues := gler.check_usability(ui, gler.root(ui), {}, context.temp_allocator)
	for is in issues {
		testing.expectf(t, !(is.node == gler.find(ui, "in") && is.kind == .Off_Window), "#in: %s", is.message)
	}
}

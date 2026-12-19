package skald_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import sk "../skald"

@(private = "file")
Act :: enum {Play, Like}

@(private = "file")
CSS :: `#track { width: 600px; height: 48px; gap: 8px; align-items: center } #like { width: 60px } #note { width: 100px }`

@(private = "file")
mount_track :: proc(ui: ^sk.UI, label := "") {
	sk.mount(ui, sk.col(children = {
		sk.clickable(sk.row(id = "track", children = {
			sk.text("Song", id = "title"),
			sk.text("Artist", id = "artist"),
			sk.button("♥", Act.Like, id = "like"),
			sk.input(id = "note", label = "Note"),
		}), Act.Play, label = label),
		sk.button("After", Act.Like, id = "after"),
	}))
	sk.update(ui)
}

// The Action events of the last input, cleared as the next `wait` would.
@(private = "file")
actions :: proc(ui: ^sk.UI, allocator := context.temp_allocator) -> []sk.Event {
	out := make([dynamic]sk.Event, allocator)
	for ev in sk.poll(ui) do if ev.kind == .Action do append(&out, ev)
	clear(&ui.events)
	return out[:]
}

@(private = "file")
center :: proc(ui: ^sk.UI, node: sk.Node) -> [2]f32 {
	r := sk.rect(ui, node)
	return {r.x + r.w / 2, r.y + r.h / 2}
}

@(test)
clickable_reports_clicks :: proc(t: ^testing.T) {
	ui := new_ui(CSS + ` #track:active { background-color: #ff0000 }`, {700, 300})
	defer sk.destroy(ui)
	mount_track(ui)
	track := sk.find(ui, "track")
	testing.expect_value(t, sk.click(ui, track), sk.Click_Result.Clicked)
	evs := actions(ui)
	testing.expect_value(t, len(evs), 1)
	msg, ok := sk.action(evs[0], Act)
	testing.expect(t, ok && msg == .Play && evs[0].node == track, "the box reports its action")

	// A press on its text presses the box: :active, focus without
	// :focus-visible, no text selection; the release clicks it.
	title := center(ui, sk.find(ui, "title"))
	sk.pointer_down(ui, title)
	sk.update(ui)
	testing.expect_value(t, sk.computed_style(ui, track).background, sk.Color{255, 0, 0, 255})
	focused, has_focus := sk.focused(ui)
	testing.expect(t, has_focus && focused == track, "a press focuses the box")
	testing.expect(t, !sk.valid(ui, ui.selected), "no text selection inside a clickable box")
	sk.pointer_up(ui, title)
	evs = actions(ui)
	testing.expect(t, len(evs) == 1 && evs[0].node == track, "a click on its content clicks the box")

	// The pointer cursor over the box and its text, the text cursor over
	// the input inside it.
	testing.expect_value(t, sk.cursor_at(ui, title), sk.Cursor.Pointer)
	testing.expect_value(t, sk.cursor_at(ui, {sk.rect(ui, track).x + 1, center(ui, track).y}), sk.Cursor.Pointer)
	testing.expect_value(t, sk.cursor_at(ui, center(ui, sk.find(ui, "note"))), sk.Cursor.Text)
}

@(test)
clickable_cursor_follows_css :: proc(t: ^testing.T) {
	ui := new_ui(CSS + ` #track { cursor: default }`, {700, 300})
	defer sk.destroy(ui)
	mount_track(ui)
	testing.expect_value(t, sk.cursor_at(ui, center(ui, sk.find(ui, "title"))), sk.Cursor.Default)
}

// A control inside the box keeps its own clicks.
@(test)
clickable_inner_controls_win :: proc(t: ^testing.T) {
	ui := new_ui(CSS, {700, 300})
	defer sk.destroy(ui)
	mount_track(ui)
	like := sk.find(ui, "like")
	testing.expect_value(t, sk.click(ui, like), sk.Click_Result.Clicked)
	evs := actions(ui)
	testing.expect_value(t, len(evs), 1)
	msg, _ := sk.action(evs[0], Act)
	testing.expect(t, msg == .Like && evs[0].node == like, "the inner button's action only")

	note := sk.find(ui, "note")
	testing.expect_value(t, sk.click(ui, note), sk.Click_Result.Clicked)
	testing.expect_value(t, len(actions(ui)), 0)
	focused, _ := sk.focused(ui)
	testing.expect(t, focused == note, "the input takes the press")

	// A disabled button inside does nothing, not even for the box.
	sk.set_disabled(ui, like, true)
	testing.expect_value(t, sk.click(ui, like), sk.Click_Result.Disabled)
	testing.expect_value(t, len(actions(ui)), 0)
}

@(test)
clickable_keyboard :: proc(t: ^testing.T) {
	ui := new_ui(CSS + ` #track:focus-visible { background-color: #00ff00 }`, {700, 300})
	defer sk.destroy(ui)
	mount_track(ui)
	track := sk.find(ui, "track")
	sk.key_down(ui, .Tab)
	focused, _ := sk.focused(ui)
	testing.expect(t, focused == track, "the box is the first tab stop")
	sk.update(ui)
	testing.expect_value(t, sk.computed_style(ui, track).background, sk.Color{0, 255, 0, 255})
	sk.key_down(ui, .Enter)
	sk.key_down(ui, .Space)
	evs := actions(ui)
	testing.expect_value(t, len(evs), 2)
	for ev in evs do testing.expect(t, ev.node == track, "Enter and Space press the box")
	// The event tells which key pressed it (a click carries none).
	testing.expect(t, evs[0].key == .Enter && evs[1].key == .Space, "the keys")
	sk.click(ui, track)
	evs = actions(ui)
	testing.expect(t, len(evs) == 1 && evs[0].key == .None, "a click has no key")
	// Then the controls inside it, in tree order.
	sk.key_down(ui, .Tab)
	focused, _ = sk.focused(ui)
	testing.expect(t, focused == sk.find(ui, "like"), "tab moves into the box")
}

@(test)
clickable_disabled :: proc(t: ^testing.T) {
	ui := new_ui(CSS, {700, 300})
	defer sk.destroy(ui)
	mount_track(ui)
	track := sk.find(ui, "track")
	sk.focus(ui, track)
	sk.set_disabled(ui, track, true)
	_, has_focus := sk.focused(ui)
	testing.expect(t, !has_focus, "disabling it drops its focus")
	testing.expect_value(t, sk.click(ui, track), sk.Click_Result.Disabled)
	testing.expect_value(t, len(actions(ui)), 0)
	testing.expect(t, !sk.focus(ui, track), "a disabled box takes no focus")
	testing.expect_value(t, sk.cursor_at(ui, center(ui, sk.find(ui, "title"))), sk.Cursor.Default)
	sk.key_down(ui, .Tab)
	focused, _ := sk.focused(ui)
	testing.expect(t, focused == sk.find(ui, "like"), "tab skips it")
	sk.set_disabled(ui, track, false)
	testing.expect_value(t, sk.click(ui, track), sk.Click_Result.Clicked)
	testing.expect_value(t, len(actions(ui)), 1)
}

@(test)
clickable_accessibility :: proc(t: ^testing.T) {
	ui := new_ui(CSS, {700, 300})
	defer sk.destroy(ui)
	mount_track(ui)
	track := sk.find(ui, "track")
	tree := sk.accessibility_tree(ui)
	for a in tree {
		if a.node != track do continue
		testing.expect_value(t, a.role, sk.Role.Button)
		testing.expect_value(t, a.name, "Song Artist ♥") // its shown descendants' text
		testing.expect(t, .Focusable in a.states, "focusable")
	}
	testing.expect(t, .Activate in sk.a11y_actions_of(ui, track), "it can be activated")
	testing.expect(t, sk.a11y_do(ui, track, .Activate), "activate")
	testing.expect_value(t, len(actions(ui)), 1)

	// A label names it instead; a plain row stays a group.
	sk.destroy(ui)
	ui = new_ui(CSS, {700, 300})
	mount_track(ui, label = "Play Song")
	for a in sk.accessibility_tree(ui) {
		if a.node == sk.find(ui, "track") do testing.expect_value(t, a.name, "Play Song")
		if a.node == sk.root(ui) do continue
		if a.role == .Group do testing.expect_value(t, a.name, "")
	}
}

// The `click`, `focus` and `key` commands work on it, and `tree` shows its
// action.
@(test)
clickable_commands :: proc(t: ^testing.T) {
	ui := sk.create({quiet = true, ignore_args = true, no_window = true, size = {700, 300}, commands_name = "clickable.txt", commands = `click #track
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
	defer sk.destroy(ui)
	sk.add_stylesheet(ui, "app.css", CSS)
	mount_track(ui)
	sk.add(ui, sk.root(ui), sk.text("0", id = "count"))
	n := 0
	for sk.wait(ui) {
		for ev in sk.poll(ui) {
			msg := sk.action(ev, Act) or_continue
			if msg != .Play do continue
			n += 1
			sk.set_text(ui, sk.find(ui, "count"), fmt.tprint(n))
		}
	}
	testing.expect_value(t, sk.run_failure(ui), "")
	testing.expect_value(t, n, 4)
}

@(private = "file")
Cell :: enum {Pick}

// A helper that returns a Desc built from a `children = {...}` literal hands
// back children that outlive its stack frame: the constructors copy them.
@(private = "file")
card :: proc(title: string, n: int) -> sk.Desc {
	return sk.row(id = fmt.tprintf("card-%d", n), children = {sk.text(title), sk.text(fmt.tprintf("#%d", n))})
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
	defer sk.destroy(ui)
	a, b := card("First", 1), card("Second", 2)
	testing.expect(t, scribble() != 0)
	root := sk.mount(ui, sk.col(children = {a, b}))
	sk.update(ui)
	testing.expect_value(t, len(sk.children(ui, root)), 2)
	testing.expect_value(t, sk.get_text(ui, sk.children(ui, sk.find(ui, "card-1"))[0]), "First")
	testing.expect_value(t, sk.get_text(ui, sk.children(ui, sk.find(ui, "card-2"))[1]), "#2")
}

// Buttons and clickable boxes that share one message tell their events apart
// by the integer given with them.
@(test)
actions_carry_an_integer_payload :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.button("A", Cell.Pick, data = 7, id = "a"),
		sk.clickable(sk.row(id = "b", children = {sk.text("B")}), Cell.Pick, data = -3),
		sk.button("C", Cell.Pick, id = "c"),
	}))
	sk.update(ui)
	want := [?]struct {id: string, data: int}{{"a", 7}, {"b", -3}, {"c", 0}}
	for w in want {
		clear(&ui.events)
		node := sk.find(ui, w.id)
		testing.expect_value(t, sk.click(ui, node), sk.Click_Result.Clicked)
		evs := actions(ui)
		testing.expect_value(t, len(evs), 1)
		msg, ok := sk.action(evs[0], Cell)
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.button("In", Act.Like, id = "in"),
		sk.button("Out", Act.Play, id = "out"),
	}))
	sk.update(ui)
	testing.expect_value(t, sk.click(ui, sk.find(ui, "in")), sk.Click_Result.Clicked)
	evs := actions(ui)
	testing.expect_value(t, len(evs), 1)
	if len(evs) == 1 do testing.expect_value(t, evs[0].node, sk.find(ui, "in"))
	testing.expect_value(t, sk.click(ui, sk.find(ui, "out")), sk.Click_Result.Hidden)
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
	ui := sk.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, commands_name = "hover.txt", commands = commands})
	defer sk.destroy(ui)
	sk.add_stylesheet(ui, "t.css", CSS)
	sk.mount(ui, sk.col(children = {
		sk.button("In", Act.Like, id = "in"),
		sk.button("Out", Act.Play, id = "out"),
	}))
	for sk.wait(ui) do clear(&ui.batch)
	testing.expectf(t, sk.run_failure(ui) == "", "%s", sk.run_failure(ui))

	tree := sk.snapshot_text(ui, context.temp_allocator)
	for line in strings.split_lines(tree, context.temp_allocator) {
		if strings.contains(line, "#in ") {
			testing.expectf(t, !strings.contains(line, "clipped"), "moved into the window, yet clipped: %s", line)
		}
		if strings.contains(line, "#out ") {
			testing.expectf(t, strings.contains(line, "clipped"), "moved out of the window, yet not clipped: %s", line)
		}
	}
	issues := sk.check_usability(ui, sk.root(ui), {}, context.temp_allocator)
	for is in issues {
		testing.expectf(t, !(is.node == sk.find(ui, "in") && is.kind == .Off_Window), "#in: %s", is.message)
	}
}

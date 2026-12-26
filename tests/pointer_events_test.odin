package gler_tests

import "core:fmt"
import "core:os"
import "core:testing"
import "../gler"

@(private = "file")
Pe_Act :: enum {Go, Row}

// A button, an input, a clickable row with text in it and a plain text.
@(private = "file")
pointer_ui :: proc() -> ^gler.UI {
	ui := new_ui(`#b, #in, #row, #plain { width: 120px; height: 30px; flex-shrink: 0 }`)
	gler.mount(ui, gler.col(children = {
		gler.button("Go", Pe_Act.Go, id = "b"),
		gler.input("hello world", id = "in"),
		gler.clickable(gler.row(id = "row", children = {gler.text("Row", id = "row-text")}), Pe_Act.Row),
		gler.text("Plain", id = "plain"),
	}))
	gler.update(ui)
	return ui
}

@(private = "file")
center :: proc(ui: ^gler.UI, id: string) -> [2]f32 {
	r := gler.rect(ui, gler.find(ui, id))
	return {r.x + r.w / 2, r.y + r.h / 2}
}

// The kinds of the events to handle, in order, then cleared.
@(private = "file")
take_kinds :: proc(ui: ^gler.UI) -> []gler.Event_Kind {
	out := make([dynamic]gler.Event_Kind, context.temp_allocator)
	for ev in gler.poll(ui) do append(&out, ev.kind)
	clear(&ui.events)
	return out[:]
}

// Modifier clicks reach the app with their modifiers; the right button
// focuses and asks for a context menu without pressing anything; the middle
// button clicks only when released where it went down.
@(test)
pointer_buttons_and_modifiers :: proc(t: ^testing.T) {
	ui := pointer_ui()
	defer gler.destroy(ui)
	b := center(ui, "b")
	gler.pointer_down(ui, b, mods = {.Ctrl, .Shift})
	gler.pointer_up(ui, b, mods = {.Ctrl, .Shift})
	evs := without_focus(ui)
	testing.expect_value(t, len(evs), 1)
	if len(evs) == 1 do testing.expect(t, evs[0].kind == .Action && evs[0].mods == {.Ctrl, .Shift}, "the action carries the modifiers")
	clear(&ui.events)

	// The right button on the input: focus moves there first, then the menu.
	at := center(ui, "in")
	gler.pointer_down(ui, at, button = .Right, mods = {.Alt})
	kinds := gler.poll(ui)
	testing.expect_value(t, len(kinds), 3)
	if len(kinds) == 3 {
		testing.expect(t, kinds[0].kind == .Blur && kinds[0].node == gler.find(ui, "b"), "the button lost focus")
		testing.expect(t, kinds[1].kind == .Focus && kinds[1].node == gler.find(ui, "in"), "the input took it")
		m := kinds[2]
		testing.expect(t, m.kind == .Context_Menu && m.node == gler.find(ui, "in") && m.pos == at && m.mods == {.Alt} && m.button == .Right, "a context menu for the input where it was pressed")
	}
	clear(&ui.events)
	gler.pointer_up(ui, at, button = .Right)
	testing.expect_value(t, len(gler.poll(ui)), 0)
	// Nothing was pressed: a right click on the button acts on nothing.
	gler.pointer_down(ui, b, button = .Right)
	tree := gler.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, !contains_line(tree, "#b", "active"), "the right button made the button :active:\n%s", tree)
	gler.pointer_up(ui, b, button = .Right)
	for ev in gler.poll(ui) do testing.expect(t, ev.kind != .Action, "a right click pressed the button")
	clear(&ui.events)

	// Middle: a press on the row's text and a release on the row is a click
	// of the row; a release elsewhere is none.
	row := center(ui, "row-text")
	gler.pointer_down(ui, row, button = .Middle)
	gler.pointer_up(ui, row, button = .Middle, mods = {.Ctrl})
	evs = gler.poll(ui)
	testing.expect_value(t, len(evs), 1)
	if len(evs) == 1 do testing.expect(t, evs[0].kind == .Aux_Click && evs[0].button == .Middle && evs[0].node == gler.find(ui, "row") && evs[0].mods == {.Ctrl}, "an aux click of the row")
	clear(&ui.events)
	gler.pointer_down(ui, row, button = .Back)
	gler.pointer_up(ui, b, button = .Back)
	gler.pointer_down(ui, row, button = .Forward)
	gler.pointer_up(ui, row, button = .Back) // another button's release
	testing.expect_value(t, len(gler.poll(ui)), 0)
}

@(private = "file")
contains_line :: proc(tree, key, word: string) -> bool {
	for line in split_lines(tree) do if has_word(line, key) && has_word(line, word) do return true
	return false
}

@(private = "file")
split_lines :: proc(s: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	start := 0
	for i in 0 ..< len(s) do if s[i] == '\n' {
		append(&out, s[start:i])
		start = i + 1
	}
	if start < len(s) do append(&out, s[start:])
	return out[:]
}

@(private = "file")
has_word :: proc(line, word: string) -> bool {
	for i := 0; i + len(word) <= len(line); i += 1 {
		if line[i:i + len(word)] != word do continue
		before := i == 0 || line[i - 1] == ' '
		after := i + len(word) == len(line) || line[i + len(word)] == ' '
		if before && after do return true
	}
	return false
}

// The second click of a run raises Double_Click after its own events, for
// the clickable box the text is in or the plain text itself; a second click
// that ends elsewhere, or a third, raises none.
@(test)
pointer_double_click :: proc(t: ^testing.T) {
	ui := pointer_ui()
	defer gler.destroy(ui)
	row := center(ui, "row-text")
	gler.pointer_down(ui, row, clicks = 1)
	gler.pointer_up(ui, row)
	gler.pointer_down(ui, row, clicks = 2)
	gler.pointer_up(ui, row, mods = {.Shift})
	evs := without_focus(ui)
	testing.expect_value(t, len(evs), 3)
	if len(evs) == 3 {
		testing.expect(t, evs[0].kind == .Action && evs[1].kind == .Action, "each click acts")
		testing.expect(t, evs[2].kind == .Double_Click && evs[2].node == gler.find(ui, "row") && evs[2].mods == {.Shift} && evs[2].pos == row, "then the double click, on the row")
	}
	clear(&ui.events)
	gler.pointer_down(ui, row, clicks = 3)
	gler.pointer_up(ui, row)
	for ev in gler.poll(ui) do testing.expect(t, ev.kind != .Double_Click, "a third click is no double click")
	clear(&ui.events)

	plain := center(ui, "plain")
	gler.pointer_down(ui, plain, clicks = 2)
	gler.pointer_up(ui, plain)
	evs = without_focus(ui)
	testing.expect(t, len(evs) == 1 && evs[0].kind == .Double_Click && evs[0].node == gler.find(ui, "plain"), "a plain text's double click")
	clear(&ui.events)
	gler.pointer_down(ui, plain, clicks = 2)
	gler.pointer_up(ui, center(ui, "b"))
	for ev in gler.poll(ui) do testing.expect(t, ev.kind != .Double_Click, "released elsewhere")
}

// Focus moves raise Blur then Focus; a focused node removed takes its Blur
// along (its handle would be stale).
@(test)
pointer_focus_and_blur_events :: proc(t: ^testing.T) {
	ui := pointer_ui()
	defer gler.destroy(ui)
	b, input := gler.find(ui, "b"), gler.find(ui, "in")
	gler.focus(ui, b)
	gler.key_down(ui, .Tab)
	evs := gler.poll(ui)
	testing.expect_value(t, len(evs), 3)
	if len(evs) == 3 {
		testing.expect(t, evs[0].kind == .Focus && evs[0].node == b, "b took focus")
		testing.expect(t, evs[1].kind == .Blur && evs[1].node == b, "b lost it")
		testing.expect(t, evs[2].kind == .Focus && evs[2].node == input, "the input took it")
	}
	clear(&ui.events)
	gler.blur(ui)
	gler.focus(ui, input)
	gler.remove(ui, input)
	for ev in gler.poll(ui) do testing.expect(t, ev.node != input, "an event about the removed input stayed")
	_, has := gler.focused(ui)
	testing.expect(t, !has)
}

// The Menu key and Shift+F10 ask for the focused node's context menu, at its
// middle; with nothing focused, the root's. They are no Key events.
@(test)
pointer_context_menu_from_the_keyboard :: proc(t: ^testing.T) {
	ui := pointer_ui()
	defer gler.destroy(ui)
	gler.key_down(ui, .Menu)
	evs := gler.poll(ui)
	testing.expect(t, len(evs) == 1 && evs[0].kind == .Context_Menu && evs[0].node == gler.root(ui), "the root's menu")
	clear(&ui.events)
	gler.focus(ui, gler.find(ui, "in"))
	clear(&ui.events)
	gler.key_down(ui, .F10, {.Shift})
	evs = gler.poll(ui)
	testing.expect_value(t, len(evs), 1)
	if len(evs) == 1 do testing.expect(t, evs[0].kind == .Context_Menu && evs[0].node == gler.find(ui, "in") && evs[0].pos == center(ui, "in"), "the input's menu at its middle")
	clear(&ui.events)
	gler.key_down(ui, .F10) // F10 alone is a key
	evs = gler.poll(ui)
	testing.expect(t, len(evs) == 1 && evs[0].kind == .Key, "F10 is a Key event")
}

// Shift and a press extend the selection of the field that has it, and of a
// selected text; without Shift a press starts over.
@(test)
pointer_shift_press_extends_the_selection :: proc(t: ^testing.T) {
	ui := pointer_ui()
	defer gler.destroy(ui)
	input := gler.find(ui, "in")
	r := gler.rect(ui, input)
	left, right := [2]f32{r.x + 3, r.y + r.h / 2}, [2]f32{r.x + r.w - 3, r.y + r.h / 2}
	gler.pointer_down(ui, left)
	gler.pointer_up(ui, left)
	gler.pointer_down(ui, right, mods = {.Shift})
	gler.pointer_up(ui, right, mods = {.Shift})
	anchor, caret := gler.selection(ui, input)
	testing.expect_value(t, anchor, 0)
	testing.expect(t, caret > 5, "the press extended the selection")
	gler.pointer_down(ui, right)
	gler.pointer_up(ui, right)
	anchor, caret = gler.selection(ui, input)
	testing.expect_value(t, anchor, caret)
}

// Shift and a wheel that turns only up or down scroll sideways (desktop:
// the browser does it itself); a sideways turn stays as it is.
@(test)
pointer_shift_wheel_scrolls_sideways :: proc(t: ^testing.T) {
	ui := new_ui(`#s { width: 100px; height: 100px; overflow: auto; flex-shrink: 0 } #in { width: 400px; height: 400px; flex-shrink: 0 }`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "s", children = {gler.col(id = "in")})}))
	gler.update(ui)
	s := gler.find(ui, "s")
	batch: gler.Pointer_Batch
	gler.pointer_batch_wheel(ui, &batch, {50, 50}, {0, 30}, {.Shift})
	gler.pointer_batch_flush(ui, &batch)
	testing.expect_value(t, gler.scroll_offset(ui, s), [2]f32{30, 0})
	gler.pointer_batch_wheel(ui, &batch, {50, 50}, {0, 20}, {.Shift, .Ctrl}) // not Shift alone
	gler.pointer_batch_wheel(ui, &batch, {50, 50}, {10, 5}, {.Shift})
	gler.pointer_batch_flush(ui, &batch)
	testing.expect_value(t, gler.scroll_offset(ui, s), [2]f32{40, 25})
}

// A drop reaches the control or clickable box under it (the root where
// there is none) with copies of its files and text; read_file reads a
// desktop file by its path. A drop's node removed before the app saw it
// takes the event (and what it holds) along.
@(test)
pointer_drop_files :: proc(t: ^testing.T) {
	ui := pointer_ui()
	defer gler.destroy(ui)
	tmp, _ := os.temp_directory(context.temp_allocator)
	path := fmt.tprintf("%s/gler-drop-%d.txt", tmp, os.get_pid())
	_ = os.write_entire_file(path, transmute([]byte)string("dropped!"))
	defer os.remove(path)
	name := fmt.aprintf("%s", path)
	files := []gler.User_File{{name = name, size = 8}}
	gler.pointer_drop(ui, center(ui, "row-text"), files)
	delete(name) // the event has its own copy
	evs := gler.poll(ui)
	testing.expect_value(t, len(evs), 1)
	if len(evs) == 1 {
		ev := evs[0]
		testing.expect(t, ev.kind == .Drop && ev.node == gler.find(ui, "row") && len(ev.files) == 1, "a drop on the row")
		if len(ev.files) == 1 {
			testing.expect_value(t, ev.files[0].name, path)
			data, err := gler.read_file(ev.files[0], context.temp_allocator)
			testing.expect_value(t, err, "")
			testing.expect_value(t, string(data), "dropped!")
		}
	}
	gler.pointer_drop(ui, {390, 290}, nil, "some text")
	evs = gler.poll(ui)
	testing.expect(t, len(evs) == 2 && evs[1].kind == .Drop && evs[1].node == gler.root(ui) && evs[1].text == "some text", "text dropped on nothing is the root's")
	gler.pointer_drop(ui, center(ui, "b"), nil, "gone with it")
	gler.remove(ui, gler.find(ui, "b"))
	testing.expect_value(t, len(gler.poll(ui)), 2)
}

// Text dropped on an editable input goes in at the grapheme boundary
// nearest to the drop, focused and selected, as browsers do: a Change
// event (no Drop), one undo step. A read-only input, or files, are reported
// as a Drop event instead.
@(test)
pointer_drop_text_into_a_field :: proc(t: ^testing.T) {
	ui := pointer_ui()
	defer gler.destroy(ui)
	in_ := gler.find(ui, "in")
	// Where the caret before "world" shows (as the IME is told it).
	gler.focus(ui, in_)
	gler.set_selection(ui, in_, 6, 6)
	gler.update(ui)
	area, _ := gler.ime_area(ui)
	at := [2]f32{f32(area[0] + area[4]) + 1, center(ui, "in").y}
	gler.blur(ui)
	clear(&ui.events)

	gler.pointer_drop(ui, at, nil, "big\n")
	kinds := take_kinds(ui)
	testing.expect_value(t, len(kinds), 2)
	if len(kinds) == 2 do testing.expect(t, kinds[0] == .Focus && kinds[1] == .Change, "focus, then a change")
	testing.expect_value(t, gler.get_text(ui, in_), "hello bigworld") // an input drops the line break at the end
	anchor, caret := gler.selection(ui, in_)
	testing.expect_value(t, [2]int{anchor, caret}, [2]int{6, 9})
	f, _ := gler.focused(ui)
	testing.expect_value(t, f, in_)
	gler.key_down(ui, .Z, {gler.PRIMARY_MOD})
	testing.expect_value(t, gler.get_text(ui, in_), "hello world")

	gler.set_read_only(ui, in_, true)
	gler.pointer_drop(ui, at, nil, "big ")
	evs := gler.poll(ui)
	testing.expect(t, len(evs) > 0 && evs[len(evs) - 1].kind == .Drop && evs[len(evs) - 1].node == in_ && evs[len(evs) - 1].text == "big ", "a read-only input reports the drop")
	testing.expect_value(t, gler.get_text(ui, in_), "hello world")
}

// An open menu closes on a press of any button outside it (a Close event),
// as on a left press; the right button in it does nothing (no second
// menu), and a right press outside asks for a menu there.
@(test)
pointer_other_buttons_and_open_menus :: proc(t: ^testing.T) {
	ui := pointer_ui()
	defer gler.destroy(ui)
	m := gler.mount(ui, gler.menu(id = "m", label = "Actions", items = {gler.menu_item("One", Pe_Act.Go, id = "one")}))
	for button in ([]gler.Mouse_Button{.Middle, .Right}) {
		gler.open_popover_at(ui, m, {300, 100})
		gler.update(ui)
		clear(&ui.events)
		gler.pointer_down(ui, center(ui, "one"), button = .Right)
		testing.expect(t, gler.is_popover_open(ui, m), "a right press in the menu closed it")
		for ev in gler.poll(ui) do testing.expect(t, ev.kind != .Context_Menu, "a right press in the menu asked for a menu")
		clear(&ui.events)
		gler.pointer_down(ui, center(ui, "plain"), button = button)
		testing.expectf(t, !gler.is_popover_open(ui, m), "a %v press outside left the menu open", button)
		closed, menus := false, 0
		for ev in gler.poll(ui) {
			if ev.kind == .Close && ev.node == m do closed = true
			if ev.kind == .Context_Menu do menus += 1
		}
		testing.expect(t, closed, "no Close event")
		testing.expect_value(t, menus, 1 if button == .Right else 0)
		gler.pointer_up(ui, center(ui, "plain"), button = button)
		clear(&ui.events)
	}
}

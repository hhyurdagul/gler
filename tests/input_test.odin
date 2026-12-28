package gler_tests

import "core:slice"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import "../gler"
import raster "../gler/raster"

// Moves by word: Option on macOS, Ctrl elsewhere.
@(private = "file")
WORD :: gler.Mods{.Alt} when ODIN_OS == .Darwin else gler.Mods{.Ctrl}

@(private = "file")
events_of :: proc(ui: ^gler.UI, kind: gler.Event_Kind) -> int {
	n := 0
	for ev in gler.poll(ui) do if ev.kind == kind do n += 1
	return n
}

// The events to handle but focus moves (Focus and Blur events), which most
// tests of other things do not count (temp-allocated).
without_focus :: proc(ui: ^gler.UI) -> []gler.Event {
	out := make([dynamic]gler.Event, context.temp_allocator)
	for ev in gler.poll(ui) do if ev.kind != .Focus && ev.kind != .Blur do append(&out, ev)
	return out[:]
}

@(test)
tab_moves_focus_in_tree_order :: proc(t: ^testing.T) {
	ui := new_ui(`#gone, .gone { display: none }`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.button("A", Msg.Inc, id = "a"),
		gler.button("B", Msg.Inc, id = "b", disabled = true),
		gler.input(id = "c"),
		gler.text("not focusable", id = "label"),
		gler.button("D", Msg.Inc, id = "d", class = "gone"),
		gler.col(id = "gone", children = {gler.button("hidden", Msg.Inc, id = "inner")}),
		gler.button("E", Msg.Dec, id = "e"),
	}))
	focused_id :: proc(ui: ^gler.UI) -> string {
		n, ok := gler.focused(ui)
		return gler.node_id(ui, n) if ok else ""
	}

	order := []string{"a", "c", "e", "a"}
	for want in order {
		gler.key_down(ui, .Tab)
		testing.expect_value(t, focused_id(ui), want)
	}
	gler.key_down(ui, .Tab, {.Shift})
	testing.expect_value(t, focused_id(ui), "e")

	// Keyboard focus shows the focus ring (:focus-visible); a click does not.
	gler.update(ui)
	testing.expect(t, gler.computed_style(ui, gler.find(ui, "e")).outline_width > 0)
	a := gler.rect(ui, gler.find(ui, "a"))
	gler.pointer_down(ui, {a.x + 2, a.y + 2})
	gler.pointer_up(ui, {a.x + 2, a.y + 2})
	testing.expect_value(t, focused_id(ui), "a")
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "a")).outline_width, 0)

	// Enter presses the focused button; clicking empty space removes focus.
	clear_events(ui)
	gler.key_down(ui, .Enter)
	testing.expect_value(t, events_of(ui, .Action), 1)
	gler.pointer_down(ui, {390, 290})
	testing.expect_value(t, focused_id(ui), "")

	// Removing or disabling the focused node removes focus.
	testing.expect(t, gler.focus(ui, gler.find(ui, "e")))
	gler.set_disabled(ui, gler.find(ui, "e"), true)
	testing.expect_value(t, focused_id(ui), "")
	testing.expect(t, !gler.focus(ui, gler.find(ui, "label")))
}

@(private = "file")
clear_events :: proc(ui: ^gler.UI) {
	// A test that drives the UI itself reads the events with `poll` and
	// drops them here; `wait` keeps what nobody handled.
	clear(&ui.events)
}

@(test)
typing_and_editing_keys :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	field := gler.mount(ui, gler.input(id = "name", placeholder = "Your name"))
	testing.expect(t, !gler.text_input(ui, "ignored")) // nothing focused
	testing.expect(t, gler.focus(ui, field))

	gler.text_input(ui, "hello world")
	testing.expect_value(t, gler.get_text(ui, field), "hello world")
	testing.expect_value(t, events_of(ui, .Change), 1)

	gler.key_down(ui, .Left, WORD)
	anchor, caret := gler.selection(ui, field)
	testing.expect_value(t, caret, 6)
	testing.expect_value(t, anchor, 6)
	gler.key_down(ui, .End, {.Shift})
	gler.text_input(ui, "there")
	testing.expect_value(t, gler.get_text(ui, field), "hello there")

	gler.key_down(ui, .Backspace, WORD)
	testing.expect_value(t, gler.get_text(ui, field), "hello ")
	gler.key_down(ui, .Home)
	gler.key_down(ui, .Delete)
	testing.expect_value(t, gler.get_text(ui, field), "ello ")

	gler.key_down(ui, .Z, {gler.PRIMARY_MOD})
	testing.expect_value(t, gler.get_text(ui, field), "hello ")
	gler.key_down(ui, .Z, {gler.PRIMARY_MOD})
	testing.expect_value(t, gler.get_text(ui, field), "hello there")
	gler.key_down(ui, .Z, {gler.PRIMARY_MOD, .Shift})
	testing.expect_value(t, gler.get_text(ui, field), "hello ")

	// Typing keys stay in the input; shortcuts and Escape reach the app.
	clear_events(ui)
	gler.key_down(ui, .A)
	gler.key_down(ui, .Space, {.Shift})
	testing.expect_value(t, len(gler.poll(ui)), 0)
	gler.key_down(ui, .S, {gler.PRIMARY_MOD})
	gler.key_down(ui, .Escape)
	gler.key_down(ui, .Enter)
	evs := gler.poll(ui)
	testing.expect_value(t, len(evs), 3)
	if len(evs) == 3 {
		testing.expect(t, gler.is_key(evs[0], .S, {gler.PRIMARY_MOD}))
		testing.expect(t, gler.is_key(evs[1], .Escape))
		testing.expect_value(t, evs[1].node, field)
		testing.expect_value(t, evs[2].kind, gler.Event_Kind.Submit)
	}

	// Multi-byte text: the caret moves by character, never inside one.
	gler.set_text(ui, field, "añb")
	gler.key_down(ui, .Left)
	gler.key_down(ui, .Backspace)
	testing.expect_value(t, gler.get_text(ui, field), "ab")
	gler.text_input(ui, "x\ny")
	testing.expect_value(t, gler.get_text(ui, field), "ax yb") // single line
}

@(test)
clipboard_and_mouse_selection :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	field := gler.mount(ui, gler.input(value = "copy me", id = "f"))
	gler.update(ui)
	r := gler.rect(ui, field)

	// Double click selects the word under the pointer, triple click everything.
	gler.pointer_down(ui, {r.x + 12, r.y + r.h / 2}, clicks = 2)
	gler.pointer_up(ui, {r.x + 12, r.y + r.h / 2})
	anchor, caret := gler.selection(ui, field)
	testing.expect_value(t, [2]int{min(caret, anchor), max(caret, anchor)}, [2]int{0, 4})

	gler.key_down(ui, .C, {gler.PRIMARY_MOD})
	gler.key_down(ui, .End)
	gler.key_down(ui, .V, {gler.PRIMARY_MOD})
	testing.expect_value(t, gler.get_text(ui, field), "copy mecopy")

	gler.pointer_down(ui, {r.x + 12, r.y + r.h / 2}, clicks = 3)
	gler.pointer_up(ui, {r.x + 12, r.y + r.h / 2})
	gler.key_down(ui, .X, {gler.PRIMARY_MOD})
	testing.expect_value(t, gler.get_text(ui, field), "")
	gler.key_down(ui, .V, {gler.PRIMARY_MOD})
	testing.expect_value(t, gler.get_text(ui, field), "copy mecopy")

	// A drag from the start selects up to the pointer.
	gler.pointer_down(ui, {r.x + 1, r.y + r.h / 2})
	gler.pointer_move(ui, {r.x + r.w - 2, r.y + r.h / 2})
	gler.pointer_up(ui, {r.x + r.w - 2, r.y + r.h / 2})
	anchor, caret = gler.selection(ui, field)
	testing.expect_value(t, anchor, 0)
	testing.expect_value(t, caret, len("copy mecopy"))
}

@(test)
ime_composition_is_not_committed :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	field := gler.mount(ui, gler.input(id = "f"))
	gler.focus(ui, field)
	gler.set_preedit(ui, "にほ")
	testing.expect_value(t, gler.get_text(ui, field), "")
	testing.expect_value(t, len(without_focus(ui)), 0)
	gler.text_input(ui, "日本")
	testing.expect_value(t, gler.get_text(ui, field), "日本")
	gler.blur(ui)
	gler.focus(ui, field)
	gler.set_preedit(ui, "ご")
	tree := gler.snapshot_text(ui, context.temp_allocator)
	testing.expect(t, strings.contains(tree, "focus caret=2"))
}

@(test)
input_text_is_clipped_to_its_box :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff; color: #000000 }
#root { padding: 10px; align-items: flex-start }
#f { width: 80px; border: none; outline: none; background: #ffffff; padding: 0 }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.input(id = "f")}))
	field := gler.find(ui, "f")
	gler.focus(ui, field)
	gler.text_input(ui, "a long line of text that cannot fit in eighty pixels")
	canvas := gler.render(ui)
	defer raster.destroy_canvas(&canvas)

	r := gler.rect(ui, field)
	ink_inside, ink_outside := 0, 0
	for y in int(r.y) ..< int(r.y + r.h) {
		for x in 0 ..< canvas.w {
			if raster.pixel(&canvas, x, y)[0] > 128 do continue
			if f32(x) >= r.x && f32(x) < r.x + r.w {
				ink_inside += 1
			} else {
				ink_outside += 1
			}
		}
	}
	testing.expect(t, ink_inside > 50)
	testing.expect_value(t, ink_outside, 0)
	// The caret (at the end) stays visible: ink near the right edge.
	right := 0
	for y in int(r.y) ..< int(r.y + r.h) {
		for x in int(r.x + r.w) - 6 ..< int(r.x + r.w) do if raster.pixel(&canvas, x, y)[0] < 128 do right += 1
	}
	testing.expect(t, right > 0)
}

@(test)
text_nodes_can_be_selected_and_copied :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: flex-start; gap: 4px }
#plain { user-select: none }
#code { user-select: all }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.text("hello world\nsecond line", id = "label"),
		gler.text("not selectable", id = "plain"),
		gler.text("ABC-123", id = "code"),
		gler.input(id = "f"),
	}))
	gler.update(ui)
	label, field := gler.find(ui, "label"), gler.find(ui, "f")
	r := gler.rect(ui, label)
	line_h := r.h / 2
	tree :: proc(ui: ^gler.UI) -> string {
		return gler.snapshot_text(ui, context.temp_allocator)
	}

	// Double click selects the word, primary+c copies it.
	gler.pointer_down(ui, {r.x + 3, r.y + line_h / 2}, clicks = 2)
	gler.pointer_up(ui, {r.x + 3, r.y + line_h / 2})
	testing.expect(t, strings.contains(tree(ui), `text #label "hello world\nsecond line" hover selection=0-5`))
	gler.key_down(ui, .C, {gler.PRIMARY_MOD})
	gler.focus(ui, field)
	gler.key_down(ui, .V, {gler.PRIMARY_MOD})
	testing.expect_value(t, gler.get_text(ui, field), "hello")

	// A drag from the first line into the second selects across the line break.
	gler.pointer_down(ui, {r.x + 1, r.y + line_h / 2})
	gler.pointer_move(ui, {r.x + r.w + 50, r.y + line_h * 1.5})
	gler.pointer_up(ui, {r.x + r.w + 50, r.y + line_h * 1.5})
	testing.expect(t, strings.contains(tree(ui), "selection=0-23"))
	_, has_focus := gler.focused(ui)
	testing.expect(t, !has_focus) // pressing text removes focus, like clicking a page

	// user-select: none does not select (primary+c then reaches the app);
	// user-select: all selects everything on one click.
	clear_events(ui)
	p := gler.rect(ui, gler.find(ui, "plain"))
	gler.pointer_down(ui, {p.x + 5, p.y + 5})
	gler.pointer_up(ui, {p.x + 5, p.y + 5})
	testing.expect(t, !strings.contains(tree(ui), "selection="))
	gler.key_down(ui, .C, {gler.PRIMARY_MOD})
	testing.expect_value(t, len(gler.poll(ui)), 1)
	c := gler.rect(ui, gler.find(ui, "code"))
	gler.pointer_down(ui, {c.x + 5, c.y + 5})
	gler.pointer_up(ui, {c.x + 5, c.y + 5})
	testing.expect(t, strings.contains(tree(ui), `text #code "ABC-123" hover selection=0-7`))

	// Changing the text drops the selection.
	gler.set_text(ui, gler.find(ui, "code"), "XYZ")
	testing.expect(t, !strings.contains(tree(ui), "selection="))
}

// Up/Down remember the caret's x within one field only: a field focused
// next starts from its own caret.
@(test)
caret_goal_resets_with_focus :: proc(t: ^testing.T) {
	ui := new_ui(`textarea { width: 200px; height: 80px }`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.textarea(value = "0123456789\n0123456789", id = "a"), gler.textarea(value = "ab\nabcdefghij", id = "b")}))
	gler.update(ui)
	a, b := gler.find(ui, "a"), gler.find(ui, "b")
	gler.focus(ui, a)
	gler.set_selection(ui, a, 21, 21)
	gler.key_down(ui, .Up) // remembers the x of column 10
	gler.focus(ui, b)
	gler.set_selection(ui, b, 0, 0)
	gler.key_down(ui, .Down)
	_, caret := gler.selection(ui, b)
	testing.expect_value(t, caret, 3) // column 0 of the second line
}

// Two side-by-side scrollers for the window's pointer coalescing.
@(private = "file")
two_scrollers :: proc() -> (ui: ^gler.UI, a, b: [2]f32) {
	ui = new_ui(`
		#row { flex-direction: row }
		.pane { width: 100px; height: 100px; flex-shrink: 0; overflow: auto }
		.tall { height: 400px; flex-shrink: 0 }
	`)
	gler.mount(ui, gler.row(id = "row", children = {
		gler.col(id = "a", class = "pane", children = {gler.col(class = "tall")}),
		gler.col(id = "b", class = "pane", children = {gler.col(class = "tall")}),
	}))
	gler.update(ui)
	ra, rb := gler.rect(ui, gler.find(ui, "a")), gler.rect(ui, gler.find(ui, "b"))
	return ui, {ra.x + 10, ra.y + 10}, {rb.x + 10, rb.y + 10}
}

// Wheel over pane A, motion to pane B, wheel over B in one wake-up: each
// pane takes its own turn, in order (the batch used to send both deltas to
// the last position).
@(test)
pointer_batch_keeps_wheel_and_motion_in_order :: proc(t: ^testing.T) {
	ui, pos_a, pos_b := two_scrollers()
	defer gler.destroy(ui)
	batch: gler.Pointer_Batch
	gler.pointer_batch_wheel(ui, &batch, pos_a, {0, 30})
	gler.pointer_batch_move(ui, &batch, pos_b)
	gler.pointer_batch_wheel(ui, &batch, pos_b, {0, 20})
	gler.pointer_batch_flush(ui, &batch)
	testing.expect_value(t, gler.scroll_offset(ui, gler.find(ui, "a")), [2]f32{0, 30})
	testing.expect_value(t, gler.scroll_offset(ui, gler.find(ui, "b")), [2]f32{0, 20})
}

// Turns of the wheel at different positions with no motion between: also
// separate; at one position they merge into one scroll by their sum.
@(test)
pointer_batch_merges_only_wheel_turns_at_one_position :: proc(t: ^testing.T) {
	ui, pos_a, pos_b := two_scrollers()
	defer gler.destroy(ui)
	batch: gler.Pointer_Batch
	gler.pointer_batch_wheel(ui, &batch, pos_a, {0, 10})
	gler.pointer_batch_wheel(ui, &batch, pos_a, {0, 15})
	gler.pointer_batch_wheel(ui, &batch, pos_b, {0, 7})
	gler.pointer_batch_wheel(ui, &batch, pos_a, {0, 5})
	testing.expect_value(t, gler.scroll_offset(ui, gler.find(ui, "a")), [2]f32{0, 25}) // the first two turns went out
	gler.pointer_batch_flush(ui, &batch)
	testing.expect_value(t, gler.scroll_offset(ui, gler.find(ui, "a")), [2]f32{0, 30})
	testing.expect_value(t, gler.scroll_offset(ui, gler.find(ui, "b")), [2]f32{0, 7})
}

// A run of motion acts once, at the last position; a wheel turn after it
// scrolls what the pointer ended on.
@(test)
pointer_batch_merges_motion :: proc(t: ^testing.T) {
	ui, pos_a, pos_b := two_scrollers()
	defer gler.destroy(ui)
	batch: gler.Pointer_Batch
	gler.pointer_batch_move(ui, &batch, pos_a)
	gler.pointer_batch_move(ui, &batch, pos_b)
	gler.pointer_batch_wheel(ui, &batch, pos_b, {0, 12})
	gler.pointer_batch_flush(ui, &batch)
	testing.expect_value(t, gler.scroll_offset(ui, gler.find(ui, "a")), [2]f32{0, 0})
	testing.expect_value(t, gler.scroll_offset(ui, gler.find(ui, "b")), [2]f32{0, 12})
}

// Each field undoes its own edits, whoever made them and wherever the focus
// went meanwhile.
@(test)
undo_history_belongs_to_its_field :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.input("one", id = "a"), gler.input("two", id = "b")}))
	a, b := gler.find(ui, "a"), gler.find(ui, "b")
	testing.expect(t, gler.focus(ui, a))
	gler.text_input(ui, "!")
	testing.expect_value(t, gler.get_text(ui, a), "one!")
	testing.expect(t, gler.a11y_set_text(ui, b, "two plus"))
	testing.expect_value(t, gler.get_text(ui, b), "two plus")
	gler.key_down(ui, .Z, {gler.PRIMARY_MOD})
	testing.expect_value(t, gler.get_text(ui, a), "one")
	testing.expect_value(t, gler.get_text(ui, b), "two plus")
	gler.key_down(ui, .Z, {gler.PRIMARY_MOD}) // nothing left to undo
	testing.expect_value(t, gler.get_text(ui, a), "one")
	// Its own edit while focused is a step as before.
	testing.expect(t, gler.a11y_set_text(ui, a, "uno"))
	gler.key_down(ui, .Z, {gler.PRIMARY_MOD})
	testing.expect_value(t, gler.get_text(ui, a), "one")

	// Typing in another field and coming back (a search field, a dialog's)
	// loses nothing, redo included.
	gler.text_input(ui, "!")
	gler.focus(ui, b)
	gler.text_input(ui, "?")
	gler.focus(ui, a)
	gler.key_down(ui, .Z, {gler.PRIMARY_MOD})
	testing.expect_value(t, gler.get_text(ui, a), "one")
	gler.focus(ui, b)
	gler.key_down(ui, .Z, {gler.PRIMARY_MOD})
	gler.key_down(ui, .Z, {gler.PRIMARY_MOD}) // the accessibility API's edit above
	testing.expect_value(t, gler.get_text(ui, b), "two")
	gler.focus(ui, a)
	gler.key_down(ui, .Z, {gler.PRIMARY_MOD, .Shift})
	testing.expect_value(t, gler.get_text(ui, a), "one!")
}

// An app that shows another record in its editor while something else has
// the focus (a list's row): undo must not bring the record before into it,
// from where the app would save it over the new one.
@(test)
set_text_leaves_nothing_to_undo :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	editor, para, button: gler.Node
	gler.mount(ui, gler.col(children = {
		gler.textarea("first note", ref = &editor),
		gler.para(editable = true, children = {gler.span("first note")}, ref = &para),
		gler.button("Next", Msg.Inc, ref = &button),
	}))
	for field in ([]gler.Node{editor, para}) {
		text :: proc(ui: ^gler.UI, field: gler.Node) -> string {
			return gler.get_text(ui, field) if gler.node_kind(ui, field) == .Textarea else gler.rich_text(ui, field)
		}
		gler.focus(ui, field)
		gler.text_input(ui, "typed")
		gler.focus(ui, button)
		gler.set_text(ui, field, "second note")
		gler.focus(ui, field)
		for shift in ([]gler.Mods{{}, {.Shift}}) {
			gler.key_down(ui, .Z, {gler.PRIMARY_MOD} + shift)
			testing.expect_value(t, text(ui, field), "second note")
		}
		// Its own edits are undone back to it.
		gler.text_input(ui, "!")
		gler.key_down(ui, .Z, {gler.PRIMARY_MOD})
		testing.expect_value(t, text(ui, field), "second note")
	}
}

// The app reads and sets how far a textarea's text is scrolled, to come back
// to the same place in it; the caret takes over once it moves.
@(test)
scroll_to_moves_a_textareas_text :: proc(t: ^testing.T) {
	ui := new_ui(`textarea { height: 100px; padding: 10px; border: none; line-height: 20px } .v { writing-mode: vertical-rl; width: 100px }`)
	defer gler.destroy(ui)
	a, v: gler.Node
	lines := strings.repeat("line\n", 19, context.temp_allocator) // 20 lines, 80px of them in view
	gler.mount(ui, gler.col(children = {gler.textarea(lines, ref = &a), gler.textarea(lines, class = "v", ref = &v)}))
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, a), [2]f32{0, 0})
	testing.expect(t, gler.scroll_to(ui, a, {50, 90}))
	testing.expect_value(t, gler.scroll_offset(ui, a), [2]f32{0, 90})
	testing.expect(t, !gler.scroll_to(ui, a, {0, 90}))
	testing.expect(t, gler.scroll_to(ui, a, {0, 9999}))
	testing.expect_value(t, gler.scroll_offset(ui, a), [2]f32{0, 320})
	gler.scroll_to(ui, v, {60, 10})
	testing.expect_value(t, gler.scroll_offset(ui, v), [2]f32{60, 0}) // its lines stack from the right

	// With the focus: put back after the caret was placed, it stays.
	gler.focus(ui, a)
	gler.set_selection(ui, a, 0, 0)
	gler.scroll_to(ui, a, {0, 200})
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, a), [2]f32{0, 200})
	gler.key_down(ui, .Right)
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, a), [2]f32{0, 0})
}

// The app edits a field in place: one undo step each time, also while
// something else has the focus, no Change event, and the caret and the
// selection stay with their text.
@(test)
replace_text_is_an_undo_step :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	area, other: gler.Node
	gler.mount(ui, gler.col(children = {gler.textarea("- [ ] çay al", ref = &area, max_length = 12), gler.input(ref = &other)}))
	check :: proc(t: ^testing.T, ui: ^gler.UI, node: gler.Node, text: string, caret, anchor: int, loc := #caller_location) {
		testing.expect_value(t, gler.get_text(ui, node), text, loc = loc)
		a, c := gler.selection(ui, node)
		testing.expect(t, c == caret && a == anchor, loc = loc)
	}
	gler.focus(ui, area)
	gler.set_selection(ui, area, 6, 10) // "çay"
	gler.focus(ui, other)
	clear_events(ui)
	gler.replace_text(ui, area, 3, 4, "x") // a task ticked, the caret after it
	check(t, ui, area, "- [x] çay al", 10, 6)
	gler.replace_text(ui, area, 0, 6, "") // before the selection
	check(t, ui, area, "çay al", 4, 0)
	gler.replace_text(ui, area, 5, 99, "ver") // after it, clamped
	check(t, ui, area, "çay ver", 4, 0)
	gler.replace_text(ui, area, 4, 0, "**çay**") // over it, past the max length; the offsets in any order
	check(t, ui, area, "**çay** ver", 8, 8)
	gler.replace_text(ui, area, 3, 4, "ç") // inside ç: moved back to its start, nothing to replace
	gler.replace_text(ui, area, 0, 2, "**") // the same text: no step
	testing.expect_value(t, len(ui.events), 0)

	gler.focus(ui, area)
	gler.text_input(ui, "") // (no edit)
	texts := []string{"çay ver", "çay al", "- [x] çay al", "- [ ] çay al"}
	for want in texts {
		gler.key_down(ui, .Z, {gler.PRIMARY_MOD})
		testing.expect_value(t, gler.get_text(ui, area), want)
	}
	check(t, ui, area, "- [ ] çay al", 10, 6)
	#reverse for want in texts[:3] {
		gler.key_down(ui, .Z, {gler.PRIMARY_MOD, .Shift})
		testing.expect_value(t, gler.get_text(ui, area), want)
	}

	// Typing on is an edit of its own, and a placeholder comes and goes.
	gler.set_text(ui, other, "a")
	gler.focus(ui, other)
	gler.text_input(ui, "b")
	gler.replace_text(ui, other, 2, 2, "!")
	gler.text_input(ui, "c")
	check(t, ui, other, "ab!c", 4, 4)
	gler.key_down(ui, .Z, {gler.PRIMARY_MOD})
	check(t, ui, other, "ab!", 3, 3)
	gler.key_down(ui, .Z, {gler.PRIMARY_MOD})
	check(t, ui, other, "ab", 2, 2)
}

// The undo history keeps the latest steps within a bound, not every
// version of the text.
@(test)
undo_history_is_capped :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	field := gler.mount(ui, gler.input(id = "f"))
	testing.expect(t, gler.focus(ui, field))
	for k in 0 ..< 300 do testing.expect(t, gler.a11y_set_text(ui, field, strings.repeat("x", k + 1, context.temp_allocator)))
	steps := len(ui.histories[0].undo)
	testing.expectf(t, steps > 1 && steps <= 256, "%d undo steps", steps)
	for _ in 0 ..< steps do gler.key_down(ui, .Z, {gler.PRIMARY_MOD})
	n := len(gler.get_text(ui, field))
	testing.expect_value(t, n, 300 - steps)

	// Big texts: bounded by their size too.
	big := strings.repeat("y", 1 << 20, context.temp_allocator)
	area := gler.mount(ui, gler.textarea(id = "area"))
	testing.expect(t, gler.focus(ui, area))
	for k in 0 ..< 10 do testing.expect(t, gler.a11y_set_text(ui, area, strings.repeat("yz" if k % 2 == 0 else "ab", 1 << 19, context.temp_allocator)))
	big_steps := len(ui.histories[1].undo)
	testing.expectf(t, big_steps >= 1 && big_steps <= 8, "%d undo steps of 1 MiB", big_steps)

	// ...of all fields together: the last edited ones keep theirs, each
	// at least one step while it is edited, and a removed field none.
	areas: [12]gler.Node
	for &a in areas {
		a = gler.mount(ui, gler.textarea(big))
		testing.expect(t, gler.focus(ui, a))
		gler.text_input(ui, "!")
	}
	held := 0
	for h in ui.histories do held += h.bytes
	testing.expectf(t, held <= 8 << 20, "%d bytes of undo steps", held)
	gler.key_down(ui, .Z, {gler.PRIMARY_MOD})
	testing.expect(t, gler.get_text(ui, areas[11]) == big)
	testing.expect(t, gler.focus(ui, areas[8]))
	gler.key_down(ui, .Z, {gler.PRIMARY_MOD})
	testing.expect(t, gler.get_text(ui, areas[8]) == big)
	for a in areas do gler.remove(ui, a)
	testing.expect_value(t, len(ui.histories), 2)
}

// A composition ends when the value changes under it; its cursor sits on a
// character boundary; a click while composing maps to the value, not to the
// text with the composition in it.
@(test)
preedit_cursor_ends_and_clicks :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	field := gler.mount(ui, gler.input("éé", id = "f"))
	testing.expect(t, gler.focus(ui, field))
	gler.set_selection(ui, field, 0, 0)
	gler.set_preedit(ui, "añ", 2) // inside the ñ
	testing.expect_value(t, ui.preedit_cursor, 1)
	gler.set_preedit(ui, "añ", 99)
	testing.expect_value(t, ui.preedit_cursor, 3)

	// Wherever a click lands, what was composed stays where it was.
	gler.set_preedit(ui, "a")
	gler.update(ui)
	r := gler.rect(ui, field)
	for x := r.x; x < r.x + r.w; x += 1 {
		gler.pointer_down(ui, {x, r.y + r.h / 2})
		gler.pointer_up(ui, {x, r.y + r.h / 2})
		_, caret := gler.selection(ui, field)
		testing.expectf(t, caret == 0 || caret == 1 || caret == 3 || caret == 5, "caret %d at x=%v", caret, x)
	}
	testing.expect_value(t, gler.get_text(ui, field), "aéé")

	// The app replacing the value, an undo or an edit ends it.
	gler.set_preedit(ui, "ab")
	gler.set_text(ui, field, "new")
	testing.expect_value(t, ui.preedit, "")
	gler.text_input(ui, "!")
	gler.set_preedit(ui, "ab")
	gler.key_down(ui, .Z, {gler.PRIMARY_MOD})
	testing.expect_value(t, ui.preedit, "")
	gler.set_preedit(ui, "ab")
	gler.key_down(ui, .Backspace)
	testing.expect_value(t, ui.preedit, "")
	testing.expect_value(t, gler.get_text(ui, field), "newa")
}

// End on a textarea line that wrapped inside a word (no space to stop
// before) goes to the end of the line, after its last character.
@(test)
end_key_on_a_line_wrapped_inside_a_word :: proc(t: ^testing.T) {
	ui := new_ui(`#area { width: 80px; overflow-wrap: anywhere }`)
	defer gler.destroy(ui)
	area := gler.mount(ui, gler.textarea("abcdefghijklmnopqrstuvwxyz abc", id = "area"))
	testing.expect(t, gler.focus(ui, area))
	gler.update(ui)
	i := area.index
	lines := ui.lines[ui.nodes[i].line_first:][:ui.nodes[i].line_count]
	testing.expect(t, len(lines) > 2)
	gler.key_down(ui, .Home, {gler.PRIMARY_MOD})
	gler.key_down(ui, .End)
	_, caret := gler.selection(ui, area)
	testing.expect_value(t, caret, int(lines[0].end))
}

// ...and one wrapped at a space ends before that space.
@(test)
end_key_on_a_line_wrapped_at_a_space :: proc(t: ^testing.T) {
	ui := new_ui(`#area { width: 80px }`)
	defer gler.destroy(ui)
	area := gler.mount(ui, gler.textarea("aaaa bbbb cccc dddd", id = "area"))
	testing.expect(t, gler.focus(ui, area))
	gler.update(ui)
	testing.expect(t, ui.nodes[area.index].line_count > 1)
	gler.key_down(ui, .Home, {gler.PRIMARY_MOD})
	gler.key_down(ui, .End)
	_, caret := gler.selection(ui, area)
	testing.expect_value(t, gler.get_text(ui, area)[caret:caret + 1], " ")
}

// :hover and :active leave every node the pointer left, also when the node
// that was under it went away with the subtree it was in.
@(test)
hover_leaves_a_removed_subtree_and_its_ancestors :: proc(t: ^testing.T) {
	ui := new_ui(`
.box { width: 100px; height: 40px; flex-shrink: 0; background: #000000 }
.box:hover { background: #ff0000 }
#outer:hover { color: #ff0000 }
`, {300, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "outer", children = {gler.col(id = "wrap", children = {gler.col(id = "a", class = "box")}), gler.col(id = "b", class = "box")}))
	gler.update(ui)
	red :: [4]u8{255, 0, 0, 255}
	ra := gler.rect(ui, gler.find(ui, "a"))
	gler.pointer_move(ui, {ra.x + 5, ra.y + 5})
	gler.pointer_down(ui, {ra.x + 5, ra.y + 5})
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "a")).background, red)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "outer")).color, red)
	gler.remove(ui, gler.find(ui, "wrap"))
	gler.update(ui)
	gler.pointer_up(ui, {250, 250})
	gler.pointer_move(ui, {250, 250}) // over the window only
	gler.update(ui)
	testing.expect(t, gler.computed_style(ui, gler.find(ui, "outer")).color != red, "outer is no longer hovered")
	rb := gler.rect(ui, gler.find(ui, "b"))
	gler.pointer_move(ui, {rb.x + 5, rb.y + 5})
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "b")).background, red)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "outer")).color, red)
}

// Up, Down, Home and End in a textarea while an IME composition shows: the
// lines describe the text with the composition in it, the caret lands on a
// boundary of the value and the value stays as it was.
@(test)
textarea_navigation_while_composing :: proc(t: ^testing.T) {
	Case :: struct {
		value:   string,
		caret:   int,
		preedit: string,
		key:     gler.Key,
		mods:    gler.Mods,
		lo, hi:  int, // where the caret may land
	}
	cases := []Case {
		{"hello", 5, "abc", .Up, {}, 0, 0},
		{"hello", 5, "abc", .Down, {}, 8, 8},
		{"hello", 5, "abc", .Home, {}, 0, 0},
		{"hello", 5, "abc", .End, {}, 8, 8},
		{"hello", 5, "éé", .End, {}, 9, 9},
		{"hello", 2, "ñññ", .End, {}, 11, 11},
		{"ab\ncd", 1, "xyz", .Down, {}, 6, 8},
		{"ab\ncd", 4, "éxé", .Up, {}, 0, 2},
		{"ab\ncd", 4, "éxé", .End, {}, 10, 10},
		{"ab\ncd", 4, "éxé", .Home, {.Shift}, 3, 3},
		{"aaaa bbbb cccc dddd", 7, "éééé", .Down, {}, 16, 27},
		{"aaaa bbbb cccc dddd", 17, "éééé", .Up, {}, 0, 15},
		{"aaaa bbbb cccc dddd", 2, "éééé", .End, {}, 2, 17},
	}
	for c in cases {
		ui := new_ui(`#area { width: 80px }`)
		area := gler.mount(ui, gler.textarea(c.value, id = "area"))
		testing.expect(t, gler.focus(ui, area))
		gler.set_selection(ui, area, c.caret, c.caret)
		gler.set_preedit(ui, c.preedit)
		gler.update(ui)
		gler.key_down(ui, c.key, c.mods)
		canvas := gler.render(ui) // lays out and paints at the new caret
		raster.destroy_canvas(&canvas)
		anchor, caret := gler.selection(ui, area)
		value := gler.get_text(ui, area)
		testing.expectf(t, value == strings.concatenate({c.value[:c.caret], c.preedit, c.value[c.caret:]}, context.temp_allocator), "%v: value %q", c, value)
		testing.expectf(t, caret >= 0 && caret <= len(value) && (caret == len(value) || utf8.rune_start(value[caret])), "%v: caret %d", c, caret)
		testing.expectf(t, anchor >= 0 && anchor <= len(value), "%v: anchor %d", c, anchor)
		testing.expectf(t, caret >= c.lo && caret <= c.hi, "%v: caret %d", c, caret)
		gler.destroy(ui)
	}
}

// A composition ends in the field it began in: when focus moves (or the caret:
// a click), what is composed by then is typed there, and the IME's own commit,
// which comes after, types nothing.
@(test)
composition_commits_only_into_its_field :: proc(t: ^testing.T) {
	setup :: proc() -> (^gler.UI, gler.Node, gler.Node) {
		ui := new_ui()
		gler.mount(ui, gler.col(children = {gler.input(id = "a"), gler.input(id = "b")}))
		a, b := gler.find(ui, "a"), gler.find(ui, "b")
		testing.expect(nil, gler.focus(ui, a))
		gler.begin_composition(ui)
		gler.set_preedit(ui, "ka")
		clear(&ui.events)
		return ui, a, b
	}
	changes :: proc(ui: ^gler.UI) -> int {
		n := 0
		for ev in gler.poll(ui) do if ev.kind == .Change do n += 1
		clear(&ui.events)
		return n
	}
	{
		ui, a, _ := setup()
		gler.commit_composition(ui, "か")
		testing.expect_value(t, gler.get_text(ui, a), "か")
		testing.expect_value(t, changes(ui), 1)
		testing.expect_value(t, ui.preedit, "")
		gler.destroy(ui)
	}
	{
		ui, a, b := setup()
		gler.focus(ui, b) // a timer, say, moves focus without the IME knowing
		gler.set_preedit(ui, "kak") // the IME goes on, not knowing
		testing.expect_value(t, ui.preedit, "")
		gler.commit_composition(ui, "か")
		testing.expect_value(t, gler.get_text(ui, a), "ka")
		testing.expect_value(t, gler.get_text(ui, b), "")
		testing.expect_value(t, changes(ui), 1)
		gler.destroy(ui)
	}
	{
		ui, a, b := setup()
		gler.focus(ui, b)
		gler.focus(ui, a) // back: a new focus, not the composition's
		gler.commit_composition(ui, "か")
		testing.expect_value(t, gler.get_text(ui, a), "ka")
		testing.expect_value(t, changes(ui), 1)
		gler.destroy(ui)
	}
	{
		// An IME that does not say when a composition begins (SDL's): its
		// commit of the same text is known by that, and only right after.
		ui := new_ui()
		gler.mount(ui, gler.col(children = {gler.input("안", id = "a"), gler.button("Send", Msg.Inc, id = "send")}))
		a := gler.find(ui, "a")
		gler.focus(ui, a)
		gler.set_preedit(ui, "녕")
		gler.click(ui, gler.find(ui, "send"))
		testing.expect_value(t, gler.get_text(ui, a), "안녕")
		gler.focus(ui, a)
		testing.expect(t, !gler.text_input(ui, "녕"))
		testing.expect(t, gler.text_input(ui, "녕"))
		testing.expect_value(t, gler.get_text(ui, a), "안녕녕")
		gler.destroy(ui)
	}
	{
		ui, a, b := setup()
		gler.remove(ui, a)
		gler.focus(ui, b)
		gler.commit_composition(ui, "か")
		testing.expect_value(t, gler.get_text(ui, b), "")
		gler.destroy(ui)
	}
	{
		// A commit without a composition begun (typing the IME passes on)
		// goes to the focused field.
		ui := new_ui()
		a := gler.mount(ui, gler.input(id = "a"))
		gler.focus(ui, a)
		gler.commit_composition(ui, "x")
		testing.expect_value(t, gler.get_text(ui, a), "x")
		gler.destroy(ui)
	}
}

// A textarea's scroll follows its caret to another line also when the bytes
// before it stay as many (the app replacing the text with one as long) and
// when its lines wrap anew (narrower); the wheel can still scroll it away.
@(test)
textarea_follows_the_caret_after_a_same_length_edit_or_reflow :: proc(t: ^testing.T) {
	ui := new_ui(`#area { width: 200px; height: 20px; line-height: 20px; padding: 0; border: none } #area.narrow { width: 60px }`)
	defer gler.destroy(ui)
	area := gler.mount(ui, gler.textarea("abcdefg", id = "area"))
	testing.expect(t, gler.focus(ui, area))
	gler.update(ui)
	testing.expect_value(t, ui.exts[ui.nodes[area.index].ext].text_scroll.y, 0)
	gler.set_text(ui, area, "a\nb\nc\nd") // as long: the caret stays at byte 7
	gler.update(ui)
	testing.expect_value(t, ui.exts[ui.nodes[area.index].ext].text_scroll.y, 60) // the fourth line shows

	gler.set_text(ui, area, "one two three four five six")
	gler.update(ui)
	testing.expect_value(t, ui.exts[ui.nodes[area.index].ext].text_scroll.y, 0) // one line
	gler.set_class(ui, area, "narrow", true)
	gler.update(ui)
	testing.expectf(t, ui.exts[ui.nodes[area.index].ext].text_scroll.y > 0, "after narrowing the caret's line does not show (scroll %v)", ui.exts[ui.nodes[area.index].ext].text_scroll.y)

	// The wheel moves it away and it stays.
	r := gler.rect(ui, area)
	gler.pointer_wheel(ui, {r.x + 5, r.y + 5}, {0, -100})
	gler.update(ui)
	testing.expect_value(t, ui.exts[ui.nodes[area.index].ext].text_scroll.y, 0)
}

// The IME moving its cursor in the composition (same text) shows the caret
// at once, in the blink's off phase too, and blinks on from there.
@(test)
preedit_cursor_move_shows_the_caret :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	field := gler.mount(ui, gler.input(id = "f"))
	testing.expect(t, gler.focus(ui, field))
	gler.set_preedit(ui, "abc", 3)
	c := gler.render(ui)
	raster.destroy_canvas(&c)
	gler.step_clock(ui, 600) // the off half of the blink
	c = gler.render(ui)
	raster.destroy_canvas(&c)
	testing.expect(t, !ui.caret_on, "the caret blinks off")
	gler.set_preedit(ui, "abc", 1)
	c = gler.render(ui)
	raster.destroy_canvas(&c)
	testing.expect(t, ui.caret_on, "the IME's cursor moved: the caret shows")
	gler.step_clock(ui, 600)
	c = gler.render(ui)
	raster.destroy_canvas(&c)
	testing.expect(t, !ui.caret_on, "and blinks on from there")
}

// Up and Down keep the column they started at only while the caret moves
// by them: after select-all, undo or redo they start from the caret.
@(test)
vertical_moves_start_over_after_select_all_or_undo :: proc(t: ^testing.T) {
	for how in ([]string{"select all", "undo", "redo"}) {
		ui := new_ui(`#area { width: 300px; height: 100px }`)
		area := gler.mount(ui, gler.textarea("a long first line of text\na long second line here\nab", id = "area"))
		testing.expect(t, gler.focus(ui, area))
		gler.update(ui)
		end := len(gler.get_text(ui, area))
		if how != "select all" {
			gler.set_selection(ui, area, end, end)
			gler.text_input(ui, "c")
			if how == "redo" do gler.key_down(ui, .Z, {gler.PRIMARY_MOD})
		}
		// From the first line's end, Down: the column is far right.
		gler.set_selection(ui, area, 20, 20)
		gler.key_down(ui, .Down)
		switch how {
		case "select all": gler.key_down(ui, .A, {gler.PRIMARY_MOD}) // the caret at the end of "ab"
		case "undo":       gler.key_down(ui, .Z, {gler.PRIMARY_MOD}) // back to the end of "ab"
		case "redo":       gler.key_down(ui, .Z, {gler.PRIMARY_MOD, .Shift}) // after "abc"
		}
		value := gler.get_text(ui, area)
		_, caret := gler.selection(ui, area)
		testing.expectf(t, caret >= len(value) - 3, "%s: the caret is at %d of %d", how, caret, len(value))
		gler.key_down(ui, .Up)
		_, caret = gler.selection(ui, area)
		// Up from the short line's end: near the second line's start, not at
		// the column Down began with.
		second := strings.index(value, "\n") + 1
		testing.expectf(t, caret <= second + 4, "%s: Up went to %d (the second line starts at %d)", how, caret, second)
		gler.destroy(ui)
	}
}

// Tab (and Shift+Tab) coming back to the only field selects its text as a
// selection of its own: typing replaces it as a new edit, and undo gets the
// earlier text back, not the empty field.
@(test)
tab_back_to_the_only_field_starts_a_new_edit :: proc(t: ^testing.T) {
	for back in ([]bool{false, true}) {
		ui := new_ui()
		field := gler.mount(ui, gler.input(id = "f"))
		gler.key_down(ui, .Tab)
		f, _ := gler.focused(ui)
		testing.expect_value(t, f, field)
		gler.text_input(ui, "a")
		gler.key_down(ui, .Tab, {.Shift} if back else {})
		anchor, caret := gler.selection(ui, field)
		testing.expectf(t, caret != anchor, "back %v: the text is not selected (%d, %d)", back, caret, anchor)
		gler.text_input(ui, "b")
		testing.expect_value(t, gler.get_text(ui, field), "b")
		gler.key_down(ui, .Z, {gler.PRIMARY_MOD})
		testing.expectf(t, gler.get_text(ui, field) == "a", "back %v: undo gave %q", back, gler.get_text(ui, field))
		gler.destroy(ui)
	}
}

// A root made `display: none` hides everything: a pointer over where its
// content was hovers and hits nothing in it.
@(test)
an_undisplayed_root_hits_nothing_inside :: proc(t: ^testing.T) {
	ui := new_ui(`:root.off { display: none } #b { width: 100px; height: 40px }`)
	defer gler.destroy(ui)
	b := gler.mount(ui, gler.button("Go", Msg.Inc, id = "b"))
	gler.update(ui)
	r := gler.rect(ui, b)
	gler.set_class(ui, gler.root(ui), "off", true)
	gler.update(ui)
	gler.pointer_move(ui, {r.x + 5, r.y + 5})
	gler.update(ui)
	hit, _ := gler.node_at(ui, {r.x + 5, r.y + 5})
	testing.expect_value(t, hit, gler.root(ui))
	testing.expect_value(t, gler.click(ui, b), gler.Click_Result.Hidden)
}

// Word moves and double-click word selection keep combining marks with
// their letters: never a caret between "e" and U+0301.
@(test)
word_moves_keep_combining_marks :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	text := "cafe\u0301 au lait"
	field := gler.mount(ui, gler.input(text, id = "f"))
	testing.expect(t, gler.focus(ui, field))
	gler.set_selection(ui, field, 0, 0)
	gler.key_down(ui, .Right, WORD)
	_, caret := gler.selection(ui, field)
	testing.expect_value(t, caret, len("cafe\u0301"))
	gler.set_selection(ui, field, len(text), len(text))
	gler.key_down(ui, .Backspace, WORD)
	gler.key_down(ui, .Backspace, WORD)
	gler.key_down(ui, .Backspace, WORD)
	testing.expect_value(t, gler.get_text(ui, field), "")
	gler.set_text(ui, field, text)
	gler.set_selection(ui, field, len(text), len(text))
	gler.key_down(ui, .Left, WORD)
	gler.key_down(ui, .Left, WORD)
	gler.key_down(ui, .Left, WORD)
	gler.key_down(ui, .Right, WORD)
	_, caret = gler.selection(ui, field)
	testing.expect_value(t, caret, len("cafe\u0301"))
}

// The IME's area follows the field's transform: where it shows, not where
// layout put it.
@(test)
ime_area_follows_transforms :: proc(t: ^testing.T) {
	ui := new_ui(`#f { width: 120px } #f.moved { transform: translate(100px, 60px) }`)
	defer gler.destroy(ui)
	field := gler.mount(ui, gler.input("abc", id = "f"))
	testing.expect(t, gler.focus(ui, field))
	gler.update(ui)
	plain, active := gler.ime_area(ui)
	testing.expect(t, active)
	gler.set_class(ui, field, "moved", true)
	gler.update(ui)
	moved, _ := gler.ime_area(ui)
	testing.expectf(t, moved[0] == plain[0] + 100 && moved[1] == plain[1] + 60, "%v moved by the transform is %v", plain, moved)
	testing.expect_value(t, moved[4], plain[4]) // the caret at the same place in it
}

// Words are of whole grapheme clusters: a word move never stops inside an
// emoji's joiner sequence or before an emoji's variation selector, and an
// emoji or a flag between words is no word.
@(test)
word_moves_keep_emoji_sequences_whole :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	family := "\U0001F468\u200D\U0001F469\u200D\U0001F467"
	text := strings.concatenate({"hi ", family, " \U0001F1FA\U0001F1F8 yo"}, context.temp_allocator)
	field := gler.mount(ui, gler.input(text, id = "f"))
	testing.expect(t, gler.focus(ui, field))
	gler.set_selection(ui, field, 2, 2)
	gler.key_down(ui, .Right, WORD)
	_, caret := gler.selection(ui, field)
	testing.expect_value(t, caret, len(text)) // past the family and the flag to the end of "yo"
	gler.key_down(ui, .Left, WORD)
	gler.key_down(ui, .Left, WORD)
	_, caret = gler.selection(ui, field)
	testing.expect_value(t, caret, 0)

	heart := "\u2764\uFE0Fab" // ❤️ then a word
	gler.set_text(ui, field, heart)
	gler.set_selection(ui, field, len(heart), len(heart))
	gler.key_down(ui, .Left, WORD)
	_, caret = gler.selection(ui, field)
	testing.expect_value(t, caret, len("\u2764\uFE0F"))
	gler.set_selection(ui, field, 0, 0)
	gler.key_down(ui, .Right, WORD)
	_, caret = gler.selection(ui, field)
	testing.expect_value(t, caret, len(heart))

	// A double click past the end after punctuation selects nothing; after
	// a word right after the emoji, the word alone.
	gler.set_text(ui, field, "\u2764\uFE0Fab!")
	gler.update(ui)
	r := gler.rect(ui, field)
	double_click :: proc(ui: ^gler.UI, at: [2]f32) {
		gler.pointer_down(ui, at, clicks = 2)
		gler.pointer_up(ui, at)
	}
	double_click(ui, {r.x + r.w - 4, r.y + r.h / 2})
	anchor: int
	anchor, caret = gler.selection(ui, field)
	testing.expect_value(t, [2]int{anchor, caret}, [2]int{len("\u2764\uFE0Fab!"), len("\u2764\uFE0Fab!")})
	gler.set_text(ui, field, heart)
	gler.update(ui)
	double_click(ui, {r.x + r.w - 4, r.y + r.h / 2})
	anchor, caret = gler.selection(ui, field)
	testing.expect_value(t, [2]int{anchor, caret}, [2]int{len("\u2764\uFE0F"), len(heart)})
}

// What the editing keys do on each system, in a textarea ('|' the caret, '['
// the selection's other end), as its own fields and Chromium's have it.
@(test)
editing_keys_of_each_system :: proc(t: ^testing.T) {
	P :: gler.PRIMARY_MOD
	C :: gler.Mod.Ctrl when ODIN_OS == .Darwin else gler.Mod.Super // a Mac's Ctrl
	Case :: struct {
		mac:          bool,
		before:       string,
		key:          gler.Key,
		mods:         gler.Mods,
		after:        string,
	}
	cases := []Case {
		// A line break is a step of its own, for moves and deletions by word.
		{false, "foo bar\n|baz", .Backspace, {.Ctrl}, "foo bar|baz"},
		{false, "foo |\nbar baz", .Delete, {.Ctrl}, "foo |bar baz"},
		{false, "foo\n  |bar", .Backspace, {.Ctrl}, "foo\n|bar"},
		{false, "foo|\nbar", .Right, {.Ctrl}, "foo\n|bar"},
		// Words as UAX #29 has them.
		{false, "|don't go", .Right, {.Ctrl}, "don't| go"},
		{false, "costs 1,234.50|", .Left, {.Ctrl}, "costs |1,234.50"},
		{false, "see gler.odin|", .Left, {.Ctrl}, "see |gler.odin"},
		{false, "'a, b'|", .Left, {.Ctrl}, "'a, |b'"},
		{false, "漢字かなカナ|", .Left, {.Ctrl}, "漢字かな|カナ"},
		// Backspace takes the last character of a cluster, or an emoji whole.
		{false, "นิ|", .Backspace, {}, "น|"},
		{false, "xe\u0301|", .Backspace, {}, "xe|"},
		{false, "x👨‍👩‍👧|", .Backspace, {}, "x|"},
		{false, "x1\uFE0F\u20E3|", .Backspace, {}, "x|"},
		{false, "🇹🇷🇩🇪|", .Backspace, {}, "🇹🇷|"},
		{false, "|e\u0301x", .Delete, {}, "|x"},
		{false, "ab cd|\nx", .Backspace, {.Ctrl, .Shift}, "|\nx"},
		{false, "|ab cd\nx", .Delete, {.Ctrl, .Shift}, "|\nx"},
		{true, "one\ntwo thr|ee", .Left, {P}, "one\n|two three"},
		{true, "one\ntwo thr|ee", .Right, {P, .Shift}, "one\ntwo thr[ee|"},
		{true, "one\ntwo thr|ee", .Up, {P}, "|one\ntwo three"},
		{true, "o|ne\ntwo", .Down, {P}, "one\ntwo|"},
		{true, "one\ntwo thr|ee", .Backspace, {P}, "one\n|ee"},
		{true, "one two|", .Backspace, {.Alt}, "one |"},
		{true, "one two|", .Left, {.Alt}, "one |two"},
		{true, "one\ntwo| three", .A, {C}, "one\n|two three"},
		{true, "one\ntwo| three", .E, {C}, "one\ntwo three|"},
		{true, "one\ntwo| three", .K, {C}, "one\ntwo|"},
		{true, "one|\ntwo", .K, {C}, "one|two"},
	}
	for c in cases {
		ui := new_ui()
		ui.edit_system = .Mac if c.mac else .Linux
		at := strings.index_byte(c.before, '|')
		text, _ := strings.remove_all(c.before, "|", context.temp_allocator)
		area := gler.mount(ui, gler.textarea(text))
		gler.focus(ui, area)
		gler.set_selection(ui, area, at, at)
		gler.key_down(ui, c.key, c.mods)
		anchor, caret := gler.selection(ui, area)
		value := gler.get_text(ui, area)
		got := strings.concatenate({value[:caret], "|", value[caret:]}, context.temp_allocator)
		if anchor < caret do got = strings.concatenate({value[:anchor], "[", value[anchor:caret], "|", value[caret:]}, context.temp_allocator)
		testing.expectf(t, got == c.after, "%v: got %q", c, got)
		gler.destroy(ui)
	}

	// On Windows Ctrl+Right goes to the start of the next word.
	ui := new_ui()
	defer gler.destroy(ui)
	ui.edit_system = .Windows
	area := gler.mount(ui, gler.textarea("one two, three\nx"))
	gler.focus(ui, area)
	gler.set_selection(ui, area, 1, 1)
	for want in ([]int{4, 9, 14, 15}) {
		gler.key_down(ui, .Right, {.Ctrl})
		_, caret := gler.selection(ui, area)
		testing.expect_value(t, caret, want)
	}

	// Shift+Delete cuts, Ctrl+Insert copies, Shift+Insert pastes.
	gler.set_selection(ui, area, 0, 4)
	gler.key_down(ui, .Delete, {.Shift})
	gler.key_down(ui, .Insert, {.Shift})
	gler.key_down(ui, .Insert, {.Shift})
	testing.expect_value(t, gler.get_text(ui, area), "one one two, three\nx")
	gler.set_selection(ui, area, 8, 11)
	gler.key_down(ui, .Insert, {.Ctrl})
	testing.expect_value(t, gler.clipboard(ui), "two")
}

// Tabs are text: cut and pasted they stay (a Makefile's lines).
@(test)
tabs_survive_cut_and_paste :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	SOURCE :: "all:\n\tcc a.c\n"
	area, field: gler.Node
	gler.mount(ui, gler.col(children = {gler.textarea(SOURCE, ref = &area), gler.input(ref = &field)}))
	gler.focus(ui, area)
	for key in ([]gler.Key{.A, .X, .V}) do gler.key_down(ui, key, {gler.PRIMARY_MOD})
	testing.expect_value(t, gler.get_text(ui, area), SOURCE)
	gler.focus(ui, field)
	gler.key_down(ui, .V, {gler.PRIMARY_MOD})
	testing.expect_value(t, gler.get_text(ui, field), "all: \tcc a.c")
}

// PageDown and PageUp move a textarea's caret by a view's lines, keeping its
// column, and scroll with it; Shift selects.
@(test)
page_keys_move_through_a_textarea :: proc(t: ^testing.T) {
	ui := new_ui("textarea { height: 100px; padding: 0; border: none; line-height: 20px }")
	defer gler.destroy(ui)
	b := strings.builder_make(context.temp_allocator)
	for _ in 0 ..< 40 do strings.write_string(&b, "line\n")
	area := gler.mount(ui, gler.textarea(strings.to_string(b)))
	ui.edit_system = .Linux
	gler.focus(ui, area)
	gler.set_selection(ui, area, 2, 2)
	line :: proc(ui: ^gler.UI, area: gler.Node) -> (anchor, caret: int) {
		a, c := gler.selection(ui, area)
		return a / 5, c / 5
	}
	gler.key_down(ui, .Page_Down)
	_, caret := gler.selection(ui, area)
	testing.expect_value(t, caret, 4 * 5 + 2)
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, area).y, 80)
	gler.key_down(ui, .Page_Down, {.Shift})
	a, c := line(ui, area)
	testing.expect_value(t, [2]int{a, c}, [2]int{4, 8})
	for _ in 0 ..< 3 do gler.key_down(ui, .Page_Up)
	_, caret = gler.selection(ui, area)
	testing.expect_value(t, caret, 0) // past the first line: its start
	for _ in 0 ..< 20 do gler.key_down(ui, .Page_Down)
	_, caret = gler.selection(ui, area)
	testing.expect_value(t, caret, 200)

	// On a Mac they scroll, the caret stays.
	ui.edit_system = .Mac
	gler.key_down(ui, .Page_Up)
	_, caret = gler.selection(ui, area)
	testing.expect_value(t, caret, 200)
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, area).y, 41 * 20 - 100 - 80)
}

// Three clicks select the line up to its line break in a textarea, dragged on
// by whole ones.
@(test)
triple_click_selects_a_line_of_a_textarea :: proc(t: ^testing.T) {
	ui := new_ui("textarea { padding: 0; border: none; line-height: 20px }")
	defer gler.destroy(ui)
	area := gler.mount(ui, gler.textarea("one\ntwo two\nthree"))
	gler.update(ui)
	r := gler.rect(ui, area)
	gler.pointer_down(ui, {r.x + 10, r.y + 30}, clicks = 3)
	anchor, caret := gler.selection(ui, area)
	testing.expect_value(t, [2]int{anchor, caret}, [2]int{4, 12})
	gler.pointer_move(ui, {r.x + 10, r.y + 5})
	gler.pointer_up(ui, {r.x + 10, r.y + 5})
	anchor, caret = gler.selection(ui, area)
	testing.expect_value(t, [2]int{anchor, caret}, [2]int{12, 0})
}

// At a wrap without a space (CJK, a long word) End stays on its line, however
// often it is pressed, and Home comes back to its start; a press past the
// line's end stays there too.
@(test)
end_stays_on_a_line_wrapped_without_a_space :: proc(t: ^testing.T) {
	ui := new_ui("textarea { width: 100px; padding: 0; border: none; line-height: 20px }")
	defer gler.destroy(ui)
	area := gler.mount(ui, gler.textarea("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")) // (breaks by itself, as browsers' do)
	gler.focus(ui, area)
	gler.set_selection(ui, area, 1, 1)
	line_y :: proc(ui: ^gler.UI) -> i32 {
		gler.update(ui)
		at, _ := gler.ime_area(ui)
		return at[1]
	}
	top := line_y(ui)
	gler.key_down(ui, .End)
	_, end := gler.selection(ui, area)
	testing.expect(t, end > 5 && end < 40)
	testing.expect_value(t, line_y(ui), top)
	gler.key_down(ui, .End)
	_, caret := gler.selection(ui, area)
	testing.expect_value(t, caret, end)
	gler.key_down(ui, .Down)
	testing.expect_value(t, line_y(ui), top + 20)
	gler.key_down(ui, .Up)
	testing.expect_value(t, line_y(ui), top)
	gler.key_down(ui, .Home)
	_, caret = gler.selection(ui, area)
	testing.expect_value(t, caret, 0)
	r := gler.rect(ui, area)
	gler.pointer_down(ui, {r.x + r.w - 1, r.y + 10})
	gler.pointer_up(ui, {r.x + r.w - 1, r.y + 10})
	_, caret = gler.selection(ui, area)
	testing.expect_value(t, caret, end)
	testing.expect_value(t, line_y(ui), top)
}

// A composition over a selection takes its place from its start; ended with
// nothing typed, the selected text is gone, and undo has it back.
@(test)
composition_replaces_the_selection :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	field, para: gler.Node
	gler.mount(ui, gler.col(children = {
		gler.input("hello world again", ref = &field),
		gler.para(editable = true, children = {gler.span("a "), gler.span("bold", class = "b"), gler.span(" word")}, ref = &para),
	}))
	gler.focus(ui, field)
	gler.set_selection(ui, field, 6, 11)
	gler.set_preedit(ui, "x")
	testing.expect_value(t, gler.get_text(ui, field), "hello  again")
	gler.set_preedit(ui, "xy")
	gler.commit_composition(ui, "xyz")
	testing.expect_value(t, gler.get_text(ui, field), "hello xyz again")
	gler.key_down(ui, .Z, {gler.PRIMARY_MOD})
	testing.expect_value(t, gler.get_text(ui, field), "hello world again")

	// In a paragraph, in the style of what it replaces.
	gler.focus(ui, para)
	gler.set_selection(ui, para, 2, 6)
	gler.set_preedit(ui, "x")
	gler.update(ui)
	gler.commit_composition(ui, "xyz")
	spans := gler.rich_spans(ui, para)
	testing.expect_value(t, len(spans), 3)
	if len(spans) == 3 do testing.expect(t, spans[1].text == "xyz" && spans[1].class == "b", spans[1].text)
}

// The history starts over also when the app sets the text the field holds
// already: another record's that is as empty.
@(test)
set_text_of_an_equal_record_leaves_nothing_to_undo :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	field := gler.mount(ui, gler.textarea())
	gler.focus(ui, field)
	gler.text_input(ui, "my diary")
	gler.key_down(ui, .Z, {gler.PRIMARY_MOD})
	gler.set_text(ui, field, "")
	gler.key_down(ui, .Z, {gler.PRIMARY_MOD, .Shift})
	testing.expect_value(t, gler.get_text(ui, field), "")
}

// Right-to-left text too wide for a field shows its start while it is not
// edited; the spaces typed past a textarea's edge leave the caret in it; a
// right press puts an editable paragraph's caret where it is.
@(test)
carets_and_text_stay_in_their_boxes :: proc(t: ^testing.T) {
	ui := new_ui("input, textarea, #p { width: 100px; padding: 0; border: none } input { direction: rtl }")
	defer gler.destroy(ui)
	HEBREW :: "\u05D0\u05D1\u05D2\u05D3\u05D4\u05D5\u05D6\u05D7\u05D8\u05D0\u05D1\u05D2\u05D3\u05D4\u05D5\u05D6\u05D7\u05D8"
	field, area, para: gler.Node
	gler.mount(ui, gler.col(children = {
		gler.input(HEBREW, ref = &field),
		gler.textarea(ref = &area),
		gler.para(id = "p", editable = true, children = {gler.span("some words")}, ref = &para),
	}))
	gler.update(ui)
	r := gler.rect(ui, field)
	testing.expect_value(t, gler.text_offset_at(ui, field, {r.x + r.w - 2, r.y + r.h / 2}), 0)

	gler.focus(ui, area)
	gler.text_input(ui, strings.repeat(" ", 60, context.temp_allocator))
	gler.update(ui)
	at, _ := gler.ime_area(ui)
	testing.expectf(t, at[4] < 100, "the caret at %d", at[4])

	p := gler.rect(ui, para)
	gler.pointer_down(ui, {p.x + 50, p.y + 5}, .Right)
	_, caret := gler.selection(ui, para)
	testing.expect(t, caret > 3)
}

// Typing in a focused field that was scrolled out of view brings it back.
@(test)
typing_brings_the_field_into_view :: proc(t: ^testing.T) {
	ui := new_ui("#page { height: 200px; overflow: auto } .tall { height: 1000px; flex-shrink: 0 }")
	defer gler.destroy(ui)
	field: gler.Node
	gler.mount(ui, gler.col(id = "page", children = {gler.input(ref = &field), gler.col(class = "tall")}))
	page := gler.find(ui, "page")
	gler.focus(ui, field)
	for key in 0 ..< 2 {
		gler.scroll_to(ui, page, {0, 600})
		testing.expect_value(t, gler.scroll_offset(ui, page).y, 600)
		if key == 0 do gler.text_input(ui, "a")
		else do gler.key_down(ui, .Left)
		gler.update(ui)
		testing.expect_value(t, gler.scroll_offset(ui, page).y, 0)
	}
}

// Enter brings the caret into view as a letter does; a composition stays in its
// field as a dialog opens; a press outside a field's menu closes the menu alone.
@(test)
fields_with_menus_dialogs_and_enter :: proc(t: ^testing.T) {
	ui := new_ui("#page { height: 100px; overflow: auto } textarea { field-sizing: content; flex-shrink: 0 }")
	defer gler.destroy(ui)
	page, area, dialog, field: gler.Node
	gler.mount(ui, gler.col(children = {
		gler.col(id = "page", ref = &page, children = {gler.textarea(ref = &area)}),
		gler.dialog(ref = &dialog, light_dismiss = true, children = {gler.input("hello", ref = &field)}),
	}))
	gler.focus(ui, area)
	for _ in 0 ..< 10 do gler.key_down(ui, .Enter)
	gler.update(ui)
	testing.expect(t, gler.scroll_offset(ui, page).y > gler.scroll_range(ui, page).y - 10, "the caret's line is in view")

	gler.set_text(ui, area, "ab")
	gler.set_preedit(ui, "xy")
	gler.open_dialog(ui, dialog)
	gler.update(ui)
	testing.expect_value(t, gler.get_text(ui, area), "abxy")

	gler.focus(ui, field)
	r := gler.rect(ui, field)
	menu :: proc(ui: ^gler.UI, r: gler.Rect) -> int {
		gler.pointer_down(ui, {r.x + 10, r.y + 5}, .Right)
		gler.pointer_up(ui, {r.x + 10, r.y + 5}, .Right)
		for _ in 0 ..< 2 { // the app has the event, then it handled it
			gler.post(ui, Msg.Inc)
			gler.wait(ui)
		}
		nodes, _ := gler.find_all(ui, "#window-edit menu-item")
		return len(nodes)
	}
	testing.expect(t, menu(ui, r) > 0)
	testing.expect(t, menu(ui, {r.x + 15, r.y, r.w, r.h}) > 0, "again, elsewhere in the field")
	gler.pointer_down(ui, {2, 2})
	gler.pointer_up(ui, {2, 2})
	gler.update(ui)
	testing.expect(t, gler.is_dialog_open(ui, dialog), "only the menu closes")
}

// A long value scrolls with the caret while it is edited, and shows its start after,
// right-to-left text's at the right.
@(test)
an_input_that_is_left_shows_its_start :: proc(t: ^testing.T) {
	for rtl in ([]bool{false, true}) {
		ui := new_ui("input { width: 100px; padding: 0; border: none } .rtl { direction: rtl }")
		defer gler.destroy(ui)
		field, other: gler.Node
		gler.mount(ui, gler.col(children = {gler.input(ref = &field, class = "rtl" if rtl else ""), gler.input(ref = &other)}))
		gler.focus(ui, field)
		gler.text_input(ui, "שלום עולם שלום עולם שלום עולם שלום" if rtl else "People of the whole wide world")
		gler.update(ui)
		r := gler.rect(ui, field)
		start := [2]f32{r.x + (r.w - 1 if rtl else 1), r.y + r.h / 2}
		testing.expect(t, gler.text_offset_at(ui, field, start) > 5)
		gler.focus(ui, other)
		gler.update(ui)
		testing.expect_value(t, gler.text_offset_at(ui, field, start), 0)
		clear(&ui.events)
	}
}

// A menu gives the focus back: what is selected in the field stays in view under it.
@(test)
an_input_keeps_its_place_under_a_menu :: proc(t: ^testing.T) {
	ui := new_ui("input { width: 100px; padding: 0; border: none }")
	defer gler.destroy(ui)
	field: gler.Node
	gler.mount(ui, gler.col(children = {gler.input("People of the whole wide world", ref = &field)}))
	gler.focus(ui, field)
	gler.set_selection(ui, field, 20, 30)
	gler.update(ui)
	r := gler.rect(ui, field)
	start := [2]f32{r.x + 1, r.y + r.h / 2}
	was := gler.text_offset_at(ui, field, start)
	testing.expect(t, was > 5)
	turns :: proc(ui: ^gler.UI) {
		for _ in 0 ..< 2 {
			gler.post(ui, Msg.Inc)
			gler.wait(ui)
		}
	}
	gler.key_down(ui, .Menu)
	turns(ui)
	f, _ := gler.focused(ui)
	testing.expect(t, f != field)
	testing.expect_value(t, gler.text_offset_at(ui, field, start), was)
	gler.key_down(ui, .Escape)
	turns(ui)
	f, _ = gler.focused(ui)
	testing.expect_value(t, f, field)
	testing.expect_value(t, gler.text_offset_at(ui, field, start), was)
}

// A rounded box is hit inside its corners only, as in browsers: outside them
// the pointer is over what is behind.
@(test)
rounded_corners_take_no_pointer :: proc(t: ^testing.T) {
	ui := new_ui(`#b { width: 100px; height: 100px; border-radius: 50% } #sq { width: 100px; height: 40px; border-radius: 0 20px 0 0 }`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.button("Go", Msg.Inc, id = "b"), gler.button("Sq", Msg.Dec, id = "sq")}))
	gler.update(ui)
	b, sq := gler.find(ui, "b"), gler.find(ui, "sq")
	r, s := gler.rect(ui, b), gler.rect(ui, sq)
	Case :: struct {
		at:   [2]f32,
		over: gler.Node,
		hit:  bool,
	}
	for c in ([]Case {
		{{r.x + 5, r.y + 5}, b, false},
		{{r.x + 95, r.y + 95}, b, false},
		{{r.x + 20, r.y + 20}, b, true},
		{{r.x + 50, r.y + 1}, b, true},
		{{s.x + 1, s.y + 1}, sq, true},
		{{s.x + 98, s.y + 2}, sq, false},
		{{s.x + 98, s.y + 38}, sq, true},
	}) {
		clear(&ui.events)
		gler.pointer_move(ui, c.at)
		gler.pointer_down(ui, c.at)
		gler.pointer_up(ui, c.at)
		n := 0
		for ev in gler.poll(ui) do if _, ok := gler.action(ev, Msg); ok do n += 1
		testing.expectf(t, n == int(c.hit), "%v: %d actions", c.at, n)
		over, _ := gler.node_at(ui, c.at)
		testing.expect_value(t, over == c.over, c.hit)
	}
}

// The text of a field gets shorter while a word of it is held: what the drag selects
// then is in the text there is.
@(test)
input_shortened_under_a_word_drag :: proc(t: ^testing.T) {
	for kind in 0 ..< 3 {
		ui := new_ui("textarea { height: 40px; } text { line-height: 20px; }")
		defer gler.destroy(ui)
		n := gler.mount(ui, gler.input("wonderful") if kind == 0 else gler.textarea("wonderful") if kind == 1 else gler.para(editable = true, children = {gler.span("wonderful")}))
		gler.update(ui)
		r := gler.rect(ui, n)
		gler.pointer_down(ui, {r.x + 10, r.y + 10}, clicks = 2)
		gler.set_text(ui, n, "é")
		gler.pointer_move(ui, {r.x + 12, r.y + 10})
		a, c := gler.selection(ui, n)
		testing.expect_value(t, [2]int{a, c}, [2]int{0, 2})
		gler.text_input(ui, "x")
		testing.expect_value(t, gler.get_text(ui, n), "x")
		clear(&ui.events)
	}
}

// A composition that begins while the button is held is typed where it is as the drag
// goes on, as with any other move of the caret.
@(test)
input_composition_under_a_drag :: proc(t: ^testing.T) {
	for para in ([]bool{false, true}) {
		ui := new_ui("textarea { height: 40px; }")
		defer gler.destroy(ui)
		n := gler.mount(ui, gler.para(editable = true, children = {gler.span("one two")}) if para else gler.textarea("one two"))
		gler.update(ui)
		r := gler.rect(ui, n)
		gler.pointer_down(ui, {r.x + 1, r.y + 8})
		gler.set_preedit(ui, "ni")
		gler.update(ui)
		gler.pointer_move(ui, {r.x + 40, r.y + 8})
		gler.update(ui)
		testing.expect_value(t, ui.preedit, "")
		text := gler.get_text(ui, n)
		testing.expect(t, strings.contains(text, "ni") && len(text) == 9, text)
		clear(&ui.events)
	}
}

// A click on the text that names a field goes to the field, as on HTML's <label for>;
// not a selection made in that text, nor a click on a control in the label.
@(test)
label_click_focuses_its_field :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.text("Name", id = "name-label"), gler.input(id = "name", labelled_by = "name-label"),
		gler.row(id = "size-label", children = {gler.text("Size", id = "size-text"), gler.button("?", Msg.Inc, id = "help")}),
		gler.dropdown({"One", "Two"}, id = "size", labelled_by = "size-label"),
		gler.text("Off", id = "off-label"), gler.input(id = "off", labelled_by = "off-label", disabled = true),
	}))
	gler.update(ui)
	focus_is :: proc(ui: ^gler.UI, id: string) -> bool {
		f, ok := gler.focused(ui)
		return f == gler.find(ui, id) if id != "" else !ok
	}
	click_on :: proc(ui: ^gler.UI, id: string) {gler.click(ui, gler.find(ui, id))}
	click_on(ui, "name-label")
	testing.expect(t, focus_is(ui, "name"))
	click_on(ui, "size-text")
	testing.expect(t, focus_is(ui, "size"))
	click_on(ui, "help")
	testing.expect(t, focus_is(ui, "help"))
	click_on(ui, "off-label")
	testing.expect(t, focus_is(ui, ""))
	r := gler.rect(ui, gler.find(ui, "name-label"))
	gler.pointer_down(ui, {r.x + 1, r.y + r.h / 2})
	gler.pointer_move(ui, {r.x + 30, r.y + r.h / 2})
	gler.pointer_up(ui, {r.x + 30, r.y + r.h / 2})
	testing.expect(t, focus_is(ui, "") && gler.selected_text(ui) != "", "a selection stays")
}

// Undo with nothing left to take back in the field is the app's.
@(test)
undo_past_a_fields_first_step_is_the_apps :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	ui.edit_system = .Linux
	for desc in ([]gler.Desc{gler.input(), gler.textarea(), gler.para(editable = true, children = {gler.span("")})}) {
		n := gler.mount(ui, desc)
		gler.focus(ui, n)
		gler.text_input(ui, "x")
		keys: [dynamic]gler.Edit_Command
		defer delete(keys)
		for key in ([]gler.Key{.Z, .Z, .Y, .Y}) {
			gler.key_down(ui, key, {gler.PRIMARY_MOD})
			for ev in gler.poll(ui) do if ev.kind == .Key do append(&keys, ev.command)
			clear(&ui.events)
		}
		testing.expect_value(t, gler.get_text(ui, n), "x")
		testing.expect(t, slice.equal(keys[:], []gler.Edit_Command{.Undo, .Redo}))
	}
}

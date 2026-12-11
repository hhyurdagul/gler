package skald_tests

import "core:strings"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

// Moves by word: Option on macOS, Ctrl elsewhere.
@(private = "file")
WORD :: sk.Mods{.Alt} when ODIN_OS == .Darwin else sk.Mods{.Ctrl}

@(private = "file")
events_of :: proc(ui: ^sk.UI, kind: sk.Event_Kind) -> int {
	n := 0
	for ev in sk.poll(ui) do if ev.kind == kind do n += 1
	return n
}

@(test)
tab_moves_focus_in_tree_order :: proc(t: ^testing.T) {
	ui := new_ui(`#gone, .gone { display: none }`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.button("A", Msg.Inc, id = "a"),
		sk.button("B", Msg.Inc, id = "b", disabled = true),
		sk.input(id = "c"),
		sk.text("not focusable", id = "label"),
		sk.button("D", Msg.Inc, id = "d", class = "gone"),
		sk.col(id = "gone", children = {sk.button("hidden", Msg.Inc, id = "inner")}),
		sk.button("E", Msg.Dec, id = "e"),
	}))
	focused_id :: proc(ui: ^sk.UI) -> string {
		n, ok := sk.focused(ui)
		return sk.node_id(ui, n) if ok else ""
	}

	order := []string{"a", "c", "e", "a"}
	for want in order {
		sk.key_down(ui, .Tab)
		testing.expect_value(t, focused_id(ui), want)
	}
	sk.key_down(ui, .Tab, {.Shift})
	testing.expect_value(t, focused_id(ui), "e")

	// Keyboard focus shows the focus ring (:focus-visible); a click does not.
	sk.update(ui)
	testing.expect(t, sk.computed_style(ui, sk.find(ui, "e")).outline_width > 0)
	a := sk.rect(ui, sk.find(ui, "a"))
	sk.pointer_down(ui, {a.x + 2, a.y + 2})
	sk.pointer_up(ui, {a.x + 2, a.y + 2})
	testing.expect_value(t, focused_id(ui), "a")
	sk.update(ui)
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "a")).outline_width, 0)

	// Enter presses the focused button; clicking empty space removes focus.
	clear_events(ui)
	sk.key_down(ui, .Enter)
	testing.expect_value(t, events_of(ui, .Action), 1)
	sk.pointer_down(ui, {390, 290})
	testing.expect_value(t, focused_id(ui), "")

	// Removing or disabling the focused node removes focus.
	testing.expect(t, sk.focus(ui, sk.find(ui, "e")))
	sk.set_disabled(ui, sk.find(ui, "e"), true)
	testing.expect_value(t, focused_id(ui), "")
	testing.expect(t, !sk.focus(ui, sk.find(ui, "label")))
}

@(private = "file")
clear_events :: proc(ui: ^sk.UI) {
	// A test that drives the UI itself reads the events with `poll` and
	// drops them here; `wait` keeps what nobody handled.
	clear(&ui.events)
}

@(test)
typing_and_editing_keys :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	field := sk.mount(ui, sk.input(id = "name", placeholder = "Your name"))
	testing.expect(t, !sk.text_input(ui, "ignored")) // nothing focused
	testing.expect(t, sk.focus(ui, field))

	sk.text_input(ui, "hello world")
	testing.expect_value(t, sk.get_text(ui, field), "hello world")
	testing.expect_value(t, events_of(ui, .Change), 1)

	sk.key_down(ui, .Left, WORD)
	caret, anchor := sk.selection(ui, field)
	testing.expect_value(t, caret, 6)
	testing.expect_value(t, anchor, 6)
	sk.key_down(ui, .End, {.Shift})
	sk.text_input(ui, "there")
	testing.expect_value(t, sk.get_text(ui, field), "hello there")

	sk.key_down(ui, .Backspace, WORD)
	testing.expect_value(t, sk.get_text(ui, field), "hello ")
	sk.key_down(ui, .Home)
	sk.key_down(ui, .Delete)
	testing.expect_value(t, sk.get_text(ui, field), "ello ")

	sk.key_down(ui, .Z, {sk.PRIMARY_MOD})
	testing.expect_value(t, sk.get_text(ui, field), "hello ")
	sk.key_down(ui, .Z, {sk.PRIMARY_MOD})
	testing.expect_value(t, sk.get_text(ui, field), "hello there")
	sk.key_down(ui, .Z, {sk.PRIMARY_MOD, .Shift})
	testing.expect_value(t, sk.get_text(ui, field), "hello ")

	// Typing keys stay in the input; shortcuts and Escape reach the app.
	clear_events(ui)
	sk.key_down(ui, .A)
	sk.key_down(ui, .Space, {.Shift})
	testing.expect_value(t, len(sk.poll(ui)), 0)
	sk.key_down(ui, .S, {sk.PRIMARY_MOD})
	sk.key_down(ui, .Escape)
	sk.key_down(ui, .Enter)
	evs := sk.poll(ui)
	testing.expect_value(t, len(evs), 3)
	if len(evs) == 3 {
		testing.expect(t, sk.is_key(evs[0], .S, {sk.PRIMARY_MOD}))
		testing.expect(t, sk.is_key(evs[1], .Escape))
		testing.expect_value(t, evs[1].node, field)
		testing.expect_value(t, evs[2].kind, sk.Event_Kind.Submit)
	}

	// Multi-byte text: the caret moves by character, never inside one.
	sk.set_text(ui, field, "añb")
	sk.key_down(ui, .Left)
	sk.key_down(ui, .Backspace)
	testing.expect_value(t, sk.get_text(ui, field), "ab")
	sk.text_input(ui, "x\ny")
	testing.expect_value(t, sk.get_text(ui, field), "axyb") // single line
}

@(test)
clipboard_and_mouse_selection :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	field := sk.mount(ui, sk.input(value = "copy me", id = "f"))
	sk.update(ui)
	r := sk.rect(ui, field)

	// Double click selects the word under the pointer, triple click everything.
	sk.pointer_down(ui, {r.x + 12, r.y + r.h / 2}, 2)
	sk.pointer_up(ui, {r.x + 12, r.y + r.h / 2})
	caret, anchor := sk.selection(ui, field)
	testing.expect_value(t, [2]int{min(caret, anchor), max(caret, anchor)}, [2]int{0, 4})

	sk.key_down(ui, .C, {sk.PRIMARY_MOD})
	sk.key_down(ui, .End)
	sk.key_down(ui, .V, {sk.PRIMARY_MOD})
	testing.expect_value(t, sk.get_text(ui, field), "copy mecopy")

	sk.pointer_down(ui, {r.x + 12, r.y + r.h / 2}, 3)
	sk.pointer_up(ui, {r.x + 12, r.y + r.h / 2})
	sk.key_down(ui, .X, {sk.PRIMARY_MOD})
	testing.expect_value(t, sk.get_text(ui, field), "")
	sk.key_down(ui, .V, {sk.PRIMARY_MOD})
	testing.expect_value(t, sk.get_text(ui, field), "copy mecopy")

	// A drag from the start selects up to the pointer.
	sk.pointer_down(ui, {r.x + 1, r.y + r.h / 2})
	sk.pointer_move(ui, {r.x + r.w - 2, r.y + r.h / 2})
	sk.pointer_up(ui, {r.x + r.w - 2, r.y + r.h / 2})
	caret, anchor = sk.selection(ui, field)
	testing.expect_value(t, anchor, 0)
	testing.expect_value(t, caret, len("copy mecopy"))
}

@(test)
ime_composition_is_not_committed :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	field := sk.mount(ui, sk.input(id = "f"))
	sk.focus(ui, field)
	sk.set_preedit(ui, "にほ")
	testing.expect_value(t, sk.get_text(ui, field), "")
	testing.expect_value(t, len(sk.poll(ui)), 0)
	sk.text_input(ui, "日本")
	testing.expect_value(t, sk.get_text(ui, field), "日本")
	sk.blur(ui)
	sk.focus(ui, field)
	sk.set_preedit(ui, "ご")
	tree := sk.snapshot_text(ui, context.temp_allocator)
	testing.expect(t, strings.contains(tree, "focus caret=2"))
}

@(test)
input_text_is_clipped_to_its_box :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff; color: #000000 }
#root { padding: 10px; align-items: flex-start }
#f { width: 80px; border: none; outline: none; background: #ffffff; padding: 0 }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.input(id = "f")}))
	field := sk.find(ui, "f")
	sk.focus(ui, field)
	sk.text_input(ui, "a long line of text that cannot fit in eighty pixels")
	canvas := sk.render(ui)
	defer raster.destroy_canvas(&canvas)

	r := sk.rect(ui, field)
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.text("hello world\nsecond line", id = "label"),
		sk.text("not selectable", id = "plain"),
		sk.text("ABC-123", id = "code"),
		sk.input(id = "f"),
	}))
	sk.update(ui)
	label, field := sk.find(ui, "label"), sk.find(ui, "f")
	r := sk.rect(ui, label)
	line_h := r.h / 2
	tree :: proc(ui: ^sk.UI) -> string {
		return sk.snapshot_text(ui, context.temp_allocator)
	}

	// Double click selects the word, primary+c copies it.
	sk.pointer_down(ui, {r.x + 3, r.y + line_h / 2}, 2)
	sk.pointer_up(ui, {r.x + 3, r.y + line_h / 2})
	testing.expect(t, strings.contains(tree(ui), `text #label "hello world\nsecond line" hover selection=0-5`))
	sk.key_down(ui, .C, {sk.PRIMARY_MOD})
	sk.focus(ui, field)
	sk.key_down(ui, .V, {sk.PRIMARY_MOD})
	testing.expect_value(t, sk.get_text(ui, field), "hello")

	// A drag from the first line into the second selects across the line break.
	sk.pointer_down(ui, {r.x + 1, r.y + line_h / 2})
	sk.pointer_move(ui, {r.x + r.w + 50, r.y + line_h * 1.5})
	sk.pointer_up(ui, {r.x + r.w + 50, r.y + line_h * 1.5})
	testing.expect(t, strings.contains(tree(ui), "selection=0-23"))
	_, has_focus := sk.focused(ui)
	testing.expect(t, !has_focus) // pressing text removes focus, like clicking a page

	// user-select: none does not select (primary+c then reaches the app);
	// user-select: all selects everything on one click.
	clear_events(ui)
	p := sk.rect(ui, sk.find(ui, "plain"))
	sk.pointer_down(ui, {p.x + 5, p.y + 5})
	sk.pointer_up(ui, {p.x + 5, p.y + 5})
	testing.expect(t, !strings.contains(tree(ui), "selection="))
	sk.key_down(ui, .C, {sk.PRIMARY_MOD})
	testing.expect_value(t, len(sk.poll(ui)), 1)
	c := sk.rect(ui, sk.find(ui, "code"))
	sk.pointer_down(ui, {c.x + 5, c.y + 5})
	sk.pointer_up(ui, {c.x + 5, c.y + 5})
	testing.expect(t, strings.contains(tree(ui), `text #code "ABC-123" hover selection=0-7`))

	// Changing the text drops the selection.
	sk.set_text(ui, sk.find(ui, "code"), "XYZ")
	testing.expect(t, !strings.contains(tree(ui), "selection="))
}

// Up/Down remember the caret's x within one field only: a field focused
// next starts from its own caret.
@(test)
caret_goal_resets_with_focus :: proc(t: ^testing.T) {
	ui := new_ui(`textarea { width: 200px; height: 80px }`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.textarea(value = "0123456789\n0123456789", id = "a"), sk.textarea(value = "ab\nabcdefghij", id = "b")}))
	sk.update(ui)
	a, b := sk.find(ui, "a"), sk.find(ui, "b")
	sk.focus(ui, a)
	sk.set_selection(ui, a, 21, 21)
	sk.key_down(ui, .Up) // remembers the x of column 10
	sk.focus(ui, b)
	sk.set_selection(ui, b, 0, 0)
	sk.key_down(ui, .Down)
	caret, _ := sk.selection(ui, b)
	testing.expect_value(t, caret, 3) // column 0 of the second line
}

// Two side-by-side scrollers for the window's pointer coalescing.
@(private = "file")
two_scrollers :: proc() -> (ui: ^sk.UI, a, b: [2]f32) {
	ui = new_ui(`
		#row { flex-direction: row }
		.pane { width: 100px; height: 100px; flex-shrink: 0; overflow: auto }
		.tall { height: 400px; flex-shrink: 0 }
	`)
	sk.mount(ui, sk.row(id = "row", children = {
		sk.col(id = "a", class = "pane", children = {sk.col(class = "tall")}),
		sk.col(id = "b", class = "pane", children = {sk.col(class = "tall")}),
	}))
	sk.update(ui)
	ra, rb := sk.rect(ui, sk.find(ui, "a")), sk.rect(ui, sk.find(ui, "b"))
	return ui, {ra.x + 10, ra.y + 10}, {rb.x + 10, rb.y + 10}
}

// Wheel over pane A, motion to pane B, wheel over B in one wake-up: each
// pane takes its own turn, in order (the batch used to send both deltas to
// the last position).
@(test)
pointer_batch_keeps_wheel_and_motion_in_order :: proc(t: ^testing.T) {
	ui, pos_a, pos_b := two_scrollers()
	defer sk.destroy(ui)
	batch: sk.Pointer_Batch
	sk.pointer_batch_wheel(ui, &batch, pos_a, {0, 30})
	sk.pointer_batch_move(ui, &batch, pos_b)
	sk.pointer_batch_wheel(ui, &batch, pos_b, {0, 20})
	sk.pointer_batch_flush(ui, &batch)
	testing.expect_value(t, sk.scroll_offset(ui, sk.find(ui, "a")), [2]f32{0, 30})
	testing.expect_value(t, sk.scroll_offset(ui, sk.find(ui, "b")), [2]f32{0, 20})
}

// Turns of the wheel at different positions with no motion between: also
// separate; at one position they merge into one scroll by their sum.
@(test)
pointer_batch_merges_only_wheel_turns_at_one_position :: proc(t: ^testing.T) {
	ui, pos_a, pos_b := two_scrollers()
	defer sk.destroy(ui)
	batch: sk.Pointer_Batch
	sk.pointer_batch_wheel(ui, &batch, pos_a, {0, 10})
	sk.pointer_batch_wheel(ui, &batch, pos_a, {0, 15})
	sk.pointer_batch_wheel(ui, &batch, pos_b, {0, 7})
	sk.pointer_batch_wheel(ui, &batch, pos_a, {0, 5})
	testing.expect_value(t, sk.scroll_offset(ui, sk.find(ui, "a")), [2]f32{0, 25}) // the first two turns went out
	sk.pointer_batch_flush(ui, &batch)
	testing.expect_value(t, sk.scroll_offset(ui, sk.find(ui, "a")), [2]f32{0, 30})
	testing.expect_value(t, sk.scroll_offset(ui, sk.find(ui, "b")), [2]f32{0, 7})
}

// A run of motion acts once, at the last position; a wheel turn after it
// scrolls what the pointer ended on.
@(test)
pointer_batch_merges_motion :: proc(t: ^testing.T) {
	ui, pos_a, pos_b := two_scrollers()
	defer sk.destroy(ui)
	batch: sk.Pointer_Batch
	sk.pointer_batch_move(ui, &batch, pos_a)
	sk.pointer_batch_move(ui, &batch, pos_b)
	sk.pointer_batch_wheel(ui, &batch, pos_b, {0, 12})
	sk.pointer_batch_flush(ui, &batch)
	testing.expect_value(t, sk.scroll_offset(ui, sk.find(ui, "a")), [2]f32{0, 0})
	testing.expect_value(t, sk.scroll_offset(ui, sk.find(ui, "b")), [2]f32{0, 12})
}

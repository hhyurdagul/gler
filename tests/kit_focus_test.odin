package gler_tests

import "core:fmt"
import "core:testing"
import "../gler"

@(private = "file")
Kit :: enum {Pick, Other, Tool}

@(private = "file")
focused_id :: proc(ui: ^gler.UI) -> string {
	f, ok := gler.focused(ui)
	return gler.node_id(ui, f) if ok else ""
}

// How many events of `kind` (and, for Action, message `msg`) were raised
// since the events were last taken.
@(private = "file")
count_events :: proc(ui: ^gler.UI, kind: gler.Event_Kind, msg := Kit.Pick) -> int {
	n := 0
	for ev in gler.poll(ui) {
		if ev.kind != kind do continue
		if kind == .Action {
			if m, ok := gler.action(ev, Kit); !ok || m != msg do continue
		}
		n += 1
	}
	return n
}

// A combobox's suggestions: a popover opened against an input without
// taking focus leaves the input focused and typing into it, Escape closes
// it with focus staying in the input, a click on a suggestion reports its
// Action with the popover still open, and a press outside closes it.
@(test)
popover_without_focus_keeps_input_typing :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.row(id = "root", children = {gler.input(id = "query"), gler.button("Other", Kit.Other, id = "other")})) // the popover goes under the input, not the button
	gler.mount(ui, gler.popover(id = "pop", children = {gler.button("Odin", Kit.Pick, id = "pick")}))
	query, pop := gler.find(ui, "query"), gler.find(ui, "pop")
	testing.expect(t, gler.focus(ui, query))
	gler.open_popover(ui, pop, query, take_focus = false)
	testing.expect(t, gler.is_popover_open(ui, pop))
	testing.expect_value(t, focused_id(ui), "query")

	testing.expect(t, gler.text_input(ui, "od"))
	gler.key_down(ui, .Backspace)
	testing.expect(t, gler.text_input(ui, "di"))
	testing.expect_value(t, gler.get_text(ui, query), "odi")
	testing.expect_value(t, focused_id(ui), "query")
	testing.expect(t, gler.is_popover_open(ui, pop))
	// A press on the input, its anchor, leaves it open too.
	testing.expect_value(t, gler.click(ui, query), gler.Click_Result.Clicked)
	testing.expect(t, gler.is_popover_open(ui, pop))
	testing.expect_value(t, count_events(ui, .Close), 0)

	// Escape closes it; focus was never in it, so it stays in the input.
	gler.key_down(ui, .Escape)
	testing.expect(t, !gler.is_popover_open(ui, pop))
	testing.expect_value(t, focused_id(ui), "query")
	testing.expect_value(t, count_events(ui, .Close), 1)

	// A click on a suggestion: its Action arrives, the popover still open.
	gler.open_popover(ui, pop, query, take_focus = false)
	testing.expect_value(t, focused_id(ui), "query")
	testing.expect_value(t, gler.click(ui, gler.find(ui, "pick")), gler.Click_Result.Clicked)
	testing.expect_value(t, count_events(ui, .Action, .Pick), 1)
	testing.expect(t, gler.is_popover_open(ui, pop))

	// The app gives focus back to the input; a press outside then closes it.
	testing.expect(t, gler.focus(ui, query))
	testing.expect(t, gler.is_popover_open(ui, pop))
	testing.expect_value(t, gler.click(ui, gler.find(ui, "other")), gler.Click_Result.Clicked)
	testing.expect(t, !gler.is_popover_open(ui, pop))
	testing.expect_value(t, count_events(ui, .Close), 2)
	testing.expect_value(t, focused_id(ui), "other")

	// By default opening still moves focus into it.
	gler.open_popover(ui, pop, query)
	testing.expect_value(t, focused_id(ui), "pick")
}

// Roving focus: nodes the app took out of the Tab order are passed by Tab
// and Shift+Tab, and by a popover's first focus, but `focus` and a click
// still focus them; Tab from one goes on in tree order.
@(test)
tab_stop_opt_out :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer gler.destroy(ui)
	tools := make([]gler.Desc, 4, context.temp_allocator)
	for &d, k in tools do d = gler.button(fmt.tprintf("Tool %d", k), Kit.Tool, id = fmt.tprintf("t%d", k))
	gler.mount(ui, gler.col(children = {
		gler.button("Before", Kit.Other, id = "before"),
		gler.row(id = "toolbar", children = tools),
		gler.button("After", Kit.Other, id = "after"),
	}))
	gler.mount(ui, gler.popover(id = "pop", children = {gler.button("A", Kit.Other, id = "pa"), gler.button("B", Kit.Other, id = "pb")}))
	for k in 1 ..< 4 do gler.set_tab_stop(ui, gler.find(ui, fmt.tprintf("t%d", k)), false)

	testing.expect(t, gler.focus(ui, gler.find(ui, "before")))
	gler.key_down(ui, .Tab)
	testing.expect_value(t, focused_id(ui), "t0")
	gler.key_down(ui, .Tab)
	testing.expect_value(t, focused_id(ui), "after")
	gler.key_down(ui, .Tab, {.Shift})
	testing.expect_value(t, focused_id(ui), "t0")

	// `focus` still focuses one (an arrow key's move); Tab goes on from it.
	testing.expect(t, gler.focus(ui, gler.find(ui, "t2")))
	testing.expect_value(t, focused_id(ui), "t2")
	gler.key_down(ui, .Tab)
	testing.expect_value(t, focused_id(ui), "after")
	testing.expect(t, gler.focus(ui, gler.find(ui, "t2")))
	gler.key_down(ui, .Tab, {.Shift})
	testing.expect_value(t, focused_id(ui), "t0")
	// A click too.
	testing.expect_value(t, gler.click(ui, gler.find(ui, "t3")), gler.Click_Result.Clicked)
	testing.expect_value(t, focused_id(ui), "t3")

	// The roving stop moves: t2 back in, t0 out.
	gler.set_tab_stop(ui, gler.find(ui, "t2"), true)
	gler.set_tab_stop(ui, gler.find(ui, "t0"), false)
	testing.expect(t, gler.focus(ui, gler.find(ui, "before")))
	gler.key_down(ui, .Tab)
	testing.expect_value(t, focused_id(ui), "t2")

	// A popover's first focus is its first Tab stop.
	gler.set_tab_stop(ui, gler.find(ui, "pa"), false)
	gler.open_popover(ui, gler.find(ui, "pop"), gler.find(ui, "after"))
	testing.expect_value(t, focused_id(ui), "pb")
}

// scroll_into_view scrolls a node's scroll container to show it without
// moving focus; a node already in view scrolls nothing.
@(test)
scroll_into_view_without_focus :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { flex: 1 }
#header { height: 40px; flex-shrink: 0 }
#list { flex: 1; overflow: auto }
.row { height: 30px; flex-shrink: 0 }
`, {300, 200})
	defer gler.destroy(ui)
	rows := make([]gler.Desc, 20, context.temp_allocator)
	for &r, k in rows do r = gler.text(fmt.tprintf("row %d", k), id = fmt.tprintf("row-%d", k), class = "row")
	gler.mount(ui, gler.col(id = "root", children = {
		gler.row(id = "header", children = {gler.button("Find", Kit.Other, id = "find")}),
		gler.col(id = "list", children = rows),
	}))
	list, row := gler.find(ui, "list"), gler.find(ui, "row-15")
	testing.expect(t, gler.focus(ui, gler.find(ui, "find")))
	gler.update(ui)
	testing.expect(t, gler.rect(ui, row).y > 200, "offscreen at first")

	testing.expect(t, gler.scroll_into_view(ui, row))
	r := gler.rect(ui, row)
	testing.expect_value(t, r.y + r.h, 200) // the least scroll: its bottom at the list's
	testing.expect_value(t, gler.scroll_offset(ui, list), [2]f32{0, 16 * 30 - 160})
	testing.expect_value(t, focused_id(ui), "find")
	testing.expect(t, !gler.scroll_into_view(ui, row), "already in view")
	testing.expect(t, gler.scroll_into_view(ui, gler.find(ui, "row-0")))
	testing.expect_value(t, gler.scroll_offset(ui, list), [2]f32{})
}

// Without a window the clipboard is in memory: what the app sets it reads
// back, a field's copy puts its selection there and a paste takes the
// app's text.
@(test)
clipboard_round_trip_windowless :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.input(id = "field", value = "hello")}))
	field := gler.find(ui, "field")
	testing.expect_value(t, gler.clipboard(ui), "")
	gler.set_clipboard(ui, "héllo wörld")
	testing.expect_value(t, gler.clipboard(ui), "héllo wörld")
	gler.set_clipboard(ui, gler.clipboard(ui)[7:]) // a slice of what it holds
	testing.expect_value(t, gler.clipboard(ui), "wörld")

	testing.expect(t, gler.focus(ui, field)) // Tab and focus select the whole value
	gler.set_selection(ui, field, 0, 5)
	gler.key_down(ui, .C, {gler.PRIMARY_MOD})
	testing.expect_value(t, gler.clipboard(ui), "hello")

	gler.set_clipboard(ui, " there")
	gler.set_selection(ui, field, 5, 5)
	gler.key_down(ui, .V, {gler.PRIMARY_MOD})
	testing.expect_value(t, gler.get_text(ui, field), "hello there")
}

// Tab goes on from where the focus was when its node goes or is disabled, and
// from a press on what takes none; not from the window's first control.
@(test)
tab_goes_on_from_where_the_focus_was :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer gler.destroy(ui)
	row :: proc(k: int) -> gler.Desc {
		return gler.row(id = fmt.tprintf("r%d", k), children = {gler.button("Delete", Kit.Other, id = fmt.tprintf("d%d", k))})
	}
	list, text: gler.Node
	gler.mount(ui, gler.col(children = {
		gler.button("First", Kit.Other, id = "first"),
		gler.col(ref = &list, children = {row(0), row(1), row(2)}),
		gler.text("Between", ref = &text),
		gler.button("Last", Kit.Other, id = "last"),
	}))
	after :: proc(ui: ^gler.UI, mods: gler.Mods = {}) -> string {
		gler.key_down(ui, .Tab, mods)
		return focused_id(ui)
	}
	gler.focus(ui, gler.find(ui, "d1"))
	gler.remove(ui, gler.find(ui, "r1"))
	testing.expect_value(t, after(ui), "d2")
	gler.remove(ui, gler.find(ui, "r2"))
	testing.expect_value(t, after(ui, {.Shift}), "d0")
	gler.replace_children(ui, list, {row(3), row(4)}) // built again: from its start
	testing.expect_value(t, after(ui), "d3")
	gler.set_disabled(ui, gler.find(ui, "d3"), true)
	testing.expect_value(t, after(ui), "d4")
	r := gler.rect(ui, text)
	gler.pointer_down(ui, {r.x + 2, r.y + 2})
	gler.pointer_up(ui, {r.x + 2, r.y + 2})
	testing.expect_value(t, after(ui), "last")
}

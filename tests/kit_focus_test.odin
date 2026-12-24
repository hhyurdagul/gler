package skald_tests

import "core:fmt"
import "core:testing"
import sk "../skald"

@(private = "file")
Kit :: enum {Pick, Other, Tool}

@(private = "file")
focused_id :: proc(ui: ^sk.UI) -> string {
	f, ok := sk.focused(ui)
	return sk.node_id(ui, f) if ok else ""
}

// How many events of `kind` (and, for Action, message `msg`) were raised
// since the events were last taken.
@(private = "file")
count_events :: proc(ui: ^sk.UI, kind: sk.Event_Kind, msg := Kit.Pick) -> int {
	n := 0
	for ev in sk.poll(ui) {
		if ev.kind != kind do continue
		if kind == .Action {
			if m, ok := sk.action(ev, Kit); !ok || m != msg do continue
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.row(id = "root", children = {sk.input(id = "query"), sk.button("Other", Kit.Other, id = "other")})) // the popover goes under the input, not the button
	sk.mount(ui, sk.popover(id = "pop", children = {sk.button("Odin", Kit.Pick, id = "pick")}))
	query, pop := sk.find(ui, "query"), sk.find(ui, "pop")
	testing.expect(t, sk.focus(ui, query))
	sk.open_popover(ui, pop, query, take_focus = false)
	testing.expect(t, sk.is_popover_open(ui, pop))
	testing.expect_value(t, focused_id(ui), "query")

	testing.expect(t, sk.text_input(ui, "od"))
	sk.key_down(ui, .Backspace)
	testing.expect(t, sk.text_input(ui, "di"))
	testing.expect_value(t, sk.get_text(ui, query), "odi")
	testing.expect_value(t, focused_id(ui), "query")
	testing.expect(t, sk.is_popover_open(ui, pop))
	// A press on the input, its anchor, leaves it open too.
	testing.expect_value(t, sk.click(ui, query), sk.Click_Result.Clicked)
	testing.expect(t, sk.is_popover_open(ui, pop))
	testing.expect_value(t, count_events(ui, .Close), 0)

	// Escape closes it; focus was never in it, so it stays in the input.
	sk.key_down(ui, .Escape)
	testing.expect(t, !sk.is_popover_open(ui, pop))
	testing.expect_value(t, focused_id(ui), "query")
	testing.expect_value(t, count_events(ui, .Close), 1)

	// A click on a suggestion: its Action arrives, the popover still open.
	sk.open_popover(ui, pop, query, take_focus = false)
	testing.expect_value(t, focused_id(ui), "query")
	testing.expect_value(t, sk.click(ui, sk.find(ui, "pick")), sk.Click_Result.Clicked)
	testing.expect_value(t, count_events(ui, .Action, .Pick), 1)
	testing.expect(t, sk.is_popover_open(ui, pop))

	// The app gives focus back to the input; a press outside then closes it.
	testing.expect(t, sk.focus(ui, query))
	testing.expect(t, sk.is_popover_open(ui, pop))
	testing.expect_value(t, sk.click(ui, sk.find(ui, "other")), sk.Click_Result.Clicked)
	testing.expect(t, !sk.is_popover_open(ui, pop))
	testing.expect_value(t, count_events(ui, .Close), 2)
	testing.expect_value(t, focused_id(ui), "other")

	// By default opening still moves focus into it.
	sk.open_popover(ui, pop, query)
	testing.expect_value(t, focused_id(ui), "pick")
}

// Roving focus: nodes the app took out of the Tab order are passed by Tab
// and Shift+Tab, and by a popover's first focus, but `focus` and a click
// still focus them; Tab from one goes on in tree order.
@(test)
tab_stop_opt_out :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer sk.destroy(ui)
	tools := make([]sk.Desc, 4, context.temp_allocator)
	for &d, k in tools do d = sk.button(fmt.tprintf("Tool %d", k), Kit.Tool, id = fmt.tprintf("t%d", k))
	sk.mount(ui, sk.col(children = {
		sk.button("Before", Kit.Other, id = "before"),
		sk.row(id = "toolbar", children = tools),
		sk.button("After", Kit.Other, id = "after"),
	}))
	sk.mount(ui, sk.popover(id = "pop", children = {sk.button("A", Kit.Other, id = "pa"), sk.button("B", Kit.Other, id = "pb")}))
	for k in 1 ..< 4 do sk.set_tab_stop(ui, sk.find(ui, fmt.tprintf("t%d", k)), false)

	testing.expect(t, sk.focus(ui, sk.find(ui, "before")))
	sk.key_down(ui, .Tab)
	testing.expect_value(t, focused_id(ui), "t0")
	sk.key_down(ui, .Tab)
	testing.expect_value(t, focused_id(ui), "after")
	sk.key_down(ui, .Tab, {.Shift})
	testing.expect_value(t, focused_id(ui), "t0")

	// `focus` still focuses one (an arrow key's move); Tab goes on from it.
	testing.expect(t, sk.focus(ui, sk.find(ui, "t2")))
	testing.expect_value(t, focused_id(ui), "t2")
	sk.key_down(ui, .Tab)
	testing.expect_value(t, focused_id(ui), "after")
	testing.expect(t, sk.focus(ui, sk.find(ui, "t2")))
	sk.key_down(ui, .Tab, {.Shift})
	testing.expect_value(t, focused_id(ui), "t0")
	// A click too.
	testing.expect_value(t, sk.click(ui, sk.find(ui, "t3")), sk.Click_Result.Clicked)
	testing.expect_value(t, focused_id(ui), "t3")

	// The roving stop moves: t2 back in, t0 out.
	sk.set_tab_stop(ui, sk.find(ui, "t2"), true)
	sk.set_tab_stop(ui, sk.find(ui, "t0"), false)
	testing.expect(t, sk.focus(ui, sk.find(ui, "before")))
	sk.key_down(ui, .Tab)
	testing.expect_value(t, focused_id(ui), "t2")

	// A popover's first focus is its first Tab stop.
	sk.set_tab_stop(ui, sk.find(ui, "pa"), false)
	sk.open_popover(ui, sk.find(ui, "pop"), sk.find(ui, "after"))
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
	defer sk.destroy(ui)
	rows := make([]sk.Desc, 20, context.temp_allocator)
	for &r, k in rows do r = sk.text(fmt.tprintf("row %d", k), id = fmt.tprintf("row-%d", k), class = "row")
	sk.mount(ui, sk.col(id = "root", children = {
		sk.row(id = "header", children = {sk.button("Find", Kit.Other, id = "find")}),
		sk.col(id = "list", children = rows),
	}))
	list, row := sk.find(ui, "list"), sk.find(ui, "row-15")
	testing.expect(t, sk.focus(ui, sk.find(ui, "find")))
	sk.update(ui)
	testing.expect(t, sk.rect(ui, row).y > 200, "offscreen at first")

	testing.expect(t, sk.scroll_into_view(ui, row))
	r := sk.rect(ui, row)
	testing.expect_value(t, r.y + r.h, 200) // the least scroll: its bottom at the list's
	testing.expect_value(t, sk.scroll_offset(ui, list), [2]f32{0, 16 * 30 - 160})
	testing.expect_value(t, focused_id(ui), "find")
	testing.expect(t, !sk.scroll_into_view(ui, row), "already in view")
	testing.expect(t, sk.scroll_into_view(ui, sk.find(ui, "row-0")))
	testing.expect_value(t, sk.scroll_offset(ui, list), [2]f32{})
}

// Without a window the clipboard is in memory: what the app sets it reads
// back, a field's copy puts its selection there and a paste takes the
// app's text.
@(test)
clipboard_round_trip_windowless :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.input(id = "field", value = "hello")}))
	field := sk.find(ui, "field")
	testing.expect_value(t, sk.clipboard(ui), "")
	sk.set_clipboard(ui, "héllo wörld")
	testing.expect_value(t, sk.clipboard(ui), "héllo wörld")
	sk.set_clipboard(ui, sk.clipboard(ui)[7:]) // a slice of what it holds
	testing.expect_value(t, sk.clipboard(ui), "wörld")

	testing.expect(t, sk.focus(ui, field)) // Tab and focus select the whole value
	sk.set_selection(ui, field, 0, 5)
	sk.key_down(ui, .C, {sk.PRIMARY_MOD})
	testing.expect_value(t, sk.clipboard(ui), "hello")

	sk.set_clipboard(ui, " there")
	sk.set_selection(ui, field, 5, 5)
	sk.key_down(ui, .V, {sk.PRIMARY_MOD})
	testing.expect_value(t, sk.get_text(ui, field), "hello there")
}

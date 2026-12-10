package skald

import "core:fmt"
import "core:math"

// Virtual lists. A `list` stands for `count` rows of `row_height` px but
// holds nodes only for the rows in its view, plus LIST_OVERSCAN on each
// side. As it scrolls or resizes, rows that leave are removed and rows that
// enter are built as empty `row` nodes (class `list-row`), each announced to
// the app with a Fill event carrying the row and its index: the app adds
// the row's content then, so a list of a million rows costs what its view
// shows. Its scroll range covers every row. A list's children are its rows:
// add content to rows, not to the list.
//
// Replies to commands wait until the app filled the rows they brought into
// view, so a `scroll` reply, `tree` and screenshots never show empty rows.

LIST_OVERSCAN :: 3 // rows kept beyond each edge of the view

@(private)
List_State :: struct {
	count:      int,
	row_height: f32,
	first:      int, // rows [first, last) have nodes
	last:       int,
	stale:      bool, // every row must be rebuilt (refresh_list)
}

// How many rows the list stands for.
list_count :: proc(ui: ^UI, node: Node, loc := #caller_location) -> int {
	return list_state(ui, index_of(ui, node, loc), loc).count
}

// Changes how many rows the list stands for: rows past the new end go,
// new rows in view get Fill events. Existing rows keep their content.
set_list_count :: proc(ui: ^UI, node: Node, count: int, loc := #caller_location) {
	st := list_state(ui, index_of(ui, node, loc), loc)
	if st.count == max(count, 0) do return
	st.count = max(count, 0)
	ui.dirty += {.Layout, .Paint}
}

// Rebuilds every row in view (Fill events for each): the app's data behind
// them changed.
refresh_list :: proc(ui: ^UI, node: Node, loc := #caller_location) {
	list_state(ui, index_of(ui, node, loc), loc).stale = true
	ui.dirty += {.Layout, .Paint}
}

// The index of the list row `node` is, or is inside.
list_row :: proc(ui: ^UI, node: Node, loc := #caller_location) -> (index: int, ok: bool) {
	for n := index_of(ui, node, loc); n != 0; n = ui.nodes[n].parent {
		if .List_Row in ui.nodes[n].flags do return int(ui.nodes[n].row_index), true
	}
	return 0, false
}

// Scrolls the list the least amount that shows row `index` whole, smoothly
// when its scroll-behavior is smooth.
scroll_to_row :: proc(ui: ^UI, node: Node, index: int, loc := #caller_location) -> bool {
	i := index_of(ui, node, loc)
	st := list_state(ui, i, loc)
	update(ui)
	if st.count == 0 do return false
	k := clamp(index, 0, st.count - 1)
	top := f32(k) * st.row_height
	view := list_view_height(ui, i)
	axis := list_axis(ui, i)
	to := ui.nodes[i].scroll
	if top < to[axis] {
		to[axis] = top
	} else if top + st.row_height > to[axis] + view {
		to[axis] = top + st.row_height - view
	}
	if !scroll_programmatic(ui, i, to) do return false
	update(ui)
	return true
}

@(private)
list_state :: proc(ui: ^UI, i: u32, loc := #caller_location) -> ^List_State {
	st, ok := &ui.lists[i]
	if !ok do fmt.panicf("skald: %s is not a list", node_key(ui, i), loc = loc)
	return st
}

// The physical axis a list's rows stack along: its block axis (x in
// vertical writing, where its scroll offset counts from the first row:
// scroll.odin, scroll_sign).
@(private)
list_axis :: proc(ui: ^UI, i: u32) -> int {
	return 0 if is_vertical(ui.nodes[i].style.writing_mode) else 1
}

// Length of the list's content box along its rows: the rows it shows.
@(private)
list_view_height :: proc(ui: ^UI, i: u32) -> f32 {
	pad := ui.nodes[i].style.padding
	pb := padding_box(ui, i)
	if list_axis(ui, i) == 0 do return max(0, pb.w - pad[1] - pad[3])
	return max(0, pb.h - pad[0] - pad[2])
}

// After layout: removes rows that left the view and builds the ones that
// entered, in index order. Returns true when rows changed (the caller lays
// out again).
@(private)
realize_lists :: proc(ui: ^UI) -> bool {
	changed := false
	for li, &st in ui.lists {
		if hidden(ui, li) do continue
		rh := max(st.row_height, 1)
		top := ui.nodes[li].scroll[list_axis(ui, li)]
		first := clamp(int(top / rh) - LIST_OVERSCAN, 0, st.count)
		last := clamp(int(math.ceil((top + list_view_height(ui, li)) / rh)) + LIST_OVERSCAN, first, st.count)
		if first == st.first && last == st.last && !st.stale do continue
		changed = true

		have := make(map[int]u32, context.temp_allocator)
		c := ui.nodes[li].first_child
		for c != 0 {
			next := ui.nodes[c].next_sibling
			k := int(ui.nodes[c].row_index)
			if .List_Row in ui.nodes[c].flags {
				if st.stale || k < first || k >= last {
					detach(ui, c)
					remove_subtree(ui, c)
				} else {
					have[k] = c
				}
			}
			c = next
		}
		for k in first ..< last {
			row, ok := have[k]
			if !ok {
				row = build(ui, li, Desc{kind = .Row, class = "list-row"})
				ui.nodes[row].flags += {.List_Row}
				ui.nodes[row].row_index = i32(k)
				append(&ui.events, Event{kind = .Fill, node = handle(ui, row), index = k})
			}
			// Appending each in turn leaves the rows in index order.
			detach(ui, row)
			append_child(ui, li, row)
		}
		st.first, st.last, st.stale = first, last, false
		restyle(ui, li, structural = true) // :first-child and :last-child moved
	}
	return changed
}

// The main axis of a list: each row at its index, `row_height` tall.
@(private)
arrange_list :: proc(ui: ^UI, i: u32, origin: f32) {
	rh := ui.lists[i].row_height
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if .List_Row not_in ui.nodes[c].flags || ui.nodes[c].style.display == .None do continue
		set_span(&ui.nodes[c].rect, 1, origin + f32(ui.nodes[c].row_index) * rh, rh)
	}
}

// A removed row's Fill event (not handled yet) must not reach the app.
@(private)
drop_fill_events :: proc(ui: ^UI, row: u32) {
	for k := len(ui.events) - 1; k >= 0; k -= 1 {
		if ui.events[k].kind == .Fill && ui.events[k].node.index == row do ordered_remove(&ui.events, k)
	}
}

// Snapshot detail: a list's count and the rows it holds, a row's index.
@(private)
list_info :: proc(ui: ^UI, i: u32, allocator := context.allocator) -> string {
	if .List_Row in ui.nodes[i].flags do return fmt.aprintf("index=%d", ui.nodes[i].row_index, allocator = allocator)
	st := ui.lists[i]
	if st.last <= st.first do return fmt.aprintf("count=%d", st.count, allocator = allocator)
	return fmt.aprintf("count=%d rows=%d-%d", st.count, st.first, st.last - 1, allocator = allocator)
}

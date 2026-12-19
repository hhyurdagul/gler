package skald

import "core:fmt"
import "core:math"

// Virtual lists. A `list` stands for `count` rows of `row_height` px but
// holds nodes only for the rows in its view, plus LIST_OVERSCAN on each
// side. As it scrolls or resizes, rows that leave are removed and rows that
// enter are built as empty `row` nodes (class `list-row`), each announced to
// the app with a Fill event carrying the row and its index: the app adds
// the row's content then, so a list of a million rows costs what its view
// shows. A list made `clickable` builds clickable rows (the Action event's
// node is the row, its `data` the row's index). Its scroll range covers every row. A list's children are its rows:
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
	action:     Action, // clickable(list, msg): every row reports it, with its index as data
}

// How many rows the list stands for.
list_count :: proc(ui: ^UI, node: Node, loc := #caller_location) -> int {
	return list_state(ui, index_of(ui, node, loc), loc).count
}

// Changes how many rows the list stands for: rows past the new end go,
// new rows in view get Fill events. Existing rows keep their content.
set_list_count :: proc(ui: ^UI, node: Node, count: int, loc := #caller_location) {
	i := index_of(ui, node, loc)
	st := list_state(ui, i, loc)
	if st.count == max(count, 0) do return
	st.count = max(count, 0)
	mark_layout(ui, i)
	ui.dirty += {.Paint}
}

// Rebuilds every row in view (Fill events for each): the app's data behind
// them changed.
refresh_list :: proc(ui: ^UI, node: Node, loc := #caller_location) {
	i := index_of(ui, node, loc)
	list_state(ui, i, loc).stale = true
	mark_layout(ui, i)
	ui.dirty += {.Paint}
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
	list_state(ui, i, loc)
	update(ui)
	if !valid(ui, node) do return false // the update removed it (a row of a refreshed list)
	st := list_state(ui, i, loc)
	if st.count == 0 do return false
	k := clamp(index, 0, st.count - 1)
	// Offsets past 1.6e7 px are not whole pixels in f32: round the target
	// toward showing the row whole.
	top := f64(k) * f64(st.row_height)
	view := f64(list_view_height(ui, i))
	axis := list_axis(ui, i)
	to := ui.nodes[i].scroll
	if top < f64(to[axis]) {
		to[axis] = f32_at_most(top)
	} else if top + f64(st.row_height) > f64(to[axis]) + view {
		to[axis] = f32_at_least(top + f64(st.row_height) - view)
	}
	if !scroll_programmatic(ui, i, to) do return false
	update(ui)
	return true
}

// The f32 closest to `v` that is not above (below) it.
@(private)
f32_at_most :: proc(v: f64) -> f32 {
	f := f32(v)
	return f if f64(f) <= v else math.nextafter(f, -math.F32_MAX)
}

@(private)
f32_at_least :: proc(v: f64) -> f32 {
	f := f32(v)
	return f if f64(f) >= v else math.nextafter(f, math.F32_MAX)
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
	pad := ui.nodes[i].edges[PADDING]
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
		// `visibility: hidden` boxes are laid out and keep their rows, so
		// showing the list again finds them; only display: none has no layout.
		undisplayed := false
		for n := li; n != 0; n = ui.nodes[n].parent do if ui.nodes[n].style.display == .None do undisplayed = true
		if undisplayed do continue
		rh := max(st.row_height, 1)
		axis := list_axis(ui, li)
		// The rows the padding box shows, as content coordinates: padding
		// before the first row shows rows scrolled past the content start.
		pb := padding_box(ui, li)
		pad := ui.nodes[li].edges[PADDING]
		before := pad[0] if axis == 1 else (pad[1] if scroll_sign(ui, li).x < 0 else pad[3])
		top := ui.nodes[li].scroll[axis] - before
		length := pb.h if axis == 1 else pb.w
		first := clamp(int(math.floor(top / rh)) - LIST_OVERSCAN, 0, st.count)
		last := clamp(int(math.ceil((top + length) / rh)) + LIST_OVERSCAN, first, st.count)
		if first == st.first && last == st.last && !st.stale do continue
		changed = true

		have := make(map[int]u32, context.temp_allocator)
		c := ui.nodes[li].first_child
		for c != 0 {
			next := ui.nodes[c].next_sibling
			k := int(ui.nodes[c].row_index)
			if .List_Row in ui.nodes[c].flags {
				if st.stale || k < first || k >= last {
					drop_subtree(ui, c)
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
				if st.action.type != nil {
					ui.nodes[row].action = st.action
					ui.nodes[row].action.data = k
				}
				ui.nodes[row].flags += {.List_Row}
				ui.nodes[row].row_index = i32(k)
				append(&ui.events, Event{kind = .Fill, node = handle(ui, row), index = k})
			}
			// Appending each in turn leaves the rows in index order.
			detach(ui, row)
			append_child(ui, li, row)
		}
		st.first, st.last, st.stale = first, last, false
		mark_layout(ui, li) // its rows moved: they sit from the first one built
		restyle_children(ui, li) // :first-child and :last-child moved
	}
	return changed
}

// The main axis of a list: each row `row_height` tall, placed from the first
// one built. Distances from the window's origin reach 1e8 px in a long list,
// beyond what f32 holds to the pixel, so rows are not placed at their index
// but relative to the first row built, and scroll_pass moves them by the
// scroll relative to it too (list_row_shift).
@(private)
arrange_list :: proc(ui: ^UI, i: u32, origin: f32) {
	st := ui.lists[i]
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if ui.nodes[c].style.display == .None {
			hide_subtree(ui, c, 1, origin)
			continue
		}
		if .List_Row not_in ui.nodes[c].flags do continue
		set_span(&ui.nodes[c].rect, 1, origin + f32(int(ui.nodes[c].row_index) - st.first) * st.row_height, st.row_height)
	}
}

// How far scrolling moves the rows of list `i` along its block axis, in the
// frame arrange_list placed them in (the first row built at the content
// start): the scroll offset less the distance to that row, which f64 holds
// exactly. The caller applies the writing mode's sign.
@(private)
list_row_shift :: proc(ui: ^UI, i: u32) -> f32 {
	st := ui.lists[i]
	axis := list_axis(ui, i)
	return scroll_sign(ui, i)[axis] * f32(f64(ui.nodes[i].scroll[axis]) - f64(st.first) * f64(st.row_height))
}

// Snapshot detail: a list's count and the rows it holds, a row's index.
@(private)
list_info :: proc(ui: ^UI, i: u32, allocator := context.allocator) -> string {
	if .List_Row in ui.nodes[i].flags do return fmt.aprintf("index=%d", ui.nodes[i].row_index, allocator = allocator)
	st := ui.lists[i]
	if st.last <= st.first do return fmt.aprintf("count=%d", st.count, allocator = allocator)
	return fmt.aprintf("count=%d rows=%d-%d", st.count, st.first, st.last - 1, allocator = allocator)
}

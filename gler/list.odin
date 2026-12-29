package gler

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
//
// Options (`List_Options`, `list(..., options = {...})`):
//   .Recycle: rows that leave the view are not freed: the rows that enter
//   take them over, content included (a Fill event's row may already hold
//   the children of the row it showed: update them in place with `set_text`
//   and the like when it does, add them when it has none). Nothing is built,
//   styled or laid out again for a row whose content keeps its shape.
//   .Variable: rows are as tall as their content (`row_height` is only the
//   estimate for the rows not built yet): a row is measured when it has
//   content, and the scroll position stays put as estimates are replaced by
//   measures (the first row in view is the anchor).
//   .Follow_End: a list scrolled to its end stays there as rows come, grow, or
//   the list gets smaller (a chat, a log); it starts there. Scrolled up, it
//   stays where the user put it.
//
// A row that holds keyboard focus is kept (pinned) when it scrolls out of the
// range, so typing in a field of a row does not end by scrolling away.

@(private)
LIST_OVERSCAN :: 3 // rows kept beyond each edge of the view

// What a list does beyond the plain one (see the top of this file).
List_Option :: enum u8 {
	Recycle,  // rows that leave the view are reused for the ones that enter it, content included
	Variable, // rows are as tall as their content; `row_height` estimates the unmeasured ones
	Follow_End, // scrolled to its end, it stays there as rows are added
}
List_Options :: bit_set[List_Option; u8]

// Where scroll_to_row left the row: its top at the top edge of the view or
// its bottom at the bottom edge.
@(private)
Row_Edge :: enum u8 {
	Top,
	Bottom,
}

@(private)
List_State :: struct {
	count:      int,
	row_height: f32, // every row's height; with .Variable the estimate for rows not measured yet
	first:      int, // rows [first, last) have nodes
	last:       int,
	stale:      bool, // every row must be rebuilt (refresh_list)
	moved:      bool, // rows changed their index (insert_rows, remove_rows)
	kept:       int,  // rows from this one on went since the rows were built (the count was lower for a moment): theirs are not reused
	action:     Action, // clickable(list, msg): every row reports it, with its index as data
	options:    List_Options,
	span:       int,  // .Recycle: how many rows are held (the most the view needed lately), so rows that leave match the ones that enter
	pinned:     int,  // 1 + the index of the row kept outside [first, last) because it holds focus; 0 = none
	// .Variable: what is known of the row heights. `measured` holds each
	// row's height (< 0: not measured yet); `sums` is a Fenwick tree (1-based,
	// `count + 1` entries) over (measured - estimate) of the measured rows, so
	// the offset of a row and the row at an offset are both O(log count).
	measured:   []f32,
	sums:       []f64,
	// scroll_to_row on a variable list: until the rows around it are measured
	// the row's edge stays at the view's edge (`goto_row` = 1 + its index; 0 =
	// none), as long as the offset is the one the last correction left.
	goto_row:   int,
	goto_edge:  Row_Edge,
	goto_into:  f64, // ...with .Top, the view starts this far into the row (refresh_list and the like hold what is in view)
	goto_at:    f64,
	// .Variable: the first row in view when layout `anchor_epoch` began, and how
	// far the view starts into it: all runs of a layout hold that place.
	anchor:       int,
	anchor_into:  f64,
	anchor_epoch: u32,
}

// How many rows the list stands for.
list_count :: proc(ui: ^UI, node: Node, loc := #caller_location) -> int {
	return list_state(ui, index_of(ui, node, loc), loc).count
}

// Changes how many rows the list stands for: rows past the new end go,
// new rows in view get Fill events. Existing rows keep their content. (For rows
// that come or go elsewhere than at the end: `insert_rows`, `remove_rows`.)
set_list_count :: proc(ui: ^UI, node: Node, count: int, loc := #caller_location) {
	i := index_of(ui, node, loc)
	st := list_state(ui, i, loc)
	if st.count == max(count, 0) do return
	st.count = max(count, 0)
	st.kept = min(st.kept, st.count)
	if st.goto_row > st.count do st.goto_row = 0
	list_sync(ui, st)
	mark_layout(ui, i)
	ui.dirty += {.Paint}
}

// Rebuilds every row in view (Fill events for each; in a recycling list the
// rows stay and are filled again in place): the app's data behind them
// changed. A variable list forgets the heights it measured; the first row in
// view stays where it is.
refresh_list :: proc(ui: ^UI, node: Node, loc := #caller_location) {
	i := index_of(ui, node, loc)
	st := list_state(ui, i, loc)
	k, into, held := list_place(ui, i, st)
	st.stale = true
	list_reset_heights(st)
	if held do list_hold(ui, i, st, k, into)
	mark_layout(ui, i)
	ui.dirty += {.Paint}
}

// Says that `count` rows came before row `at` (the count: at the end). The rows
// from there on keep their content under their new index, and what is in view
// stays where it is, whatever came above it (older messages loaded at the top);
// the new rows that show get Fill events.
insert_rows :: proc(ui: ^UI, node: Node, at, count: int, loc := #caller_location) {
	i := index_of(ui, node, loc)
	st := list_state(ui, i, loc)
	assert(at >= 0 && at <= st.count && count >= 0, "gler: insert_rows takes a row of the list, or its count", loc)
	if count > 0 do list_splice(ui, i, st, at, 0, count)
}

// Says that the `count` rows from row `at` on are gone. The rows after them
// keep their content under their new index, and what is in view stays where it
// is.
remove_rows :: proc(ui: ^UI, node: Node, at, count: int, loc := #caller_location) {
	i := index_of(ui, node, loc)
	st := list_state(ui, i, loc)
	assert(at >= 0 && count >= 0 && at + count <= st.count, "gler: remove_rows takes rows of the list", loc)
	if count > 0 do list_splice(ui, i, st, at, count, 0)
}

// Replaces `removed` rows from row `at` on by `added` new ones.
@(private)
list_splice :: proc(ui: ^UI, i: u32, st: ^List_State, at, removed, added: int) {
	// Where index `k` is afterwards; `at` for one of a removed row.
	after :: proc(k, at, removed, added: int) -> int {
		return k if k < at else at if k < at + removed else k - removed + added
	}
	list_sync(ui, st)
	place, into, held := list_place(ui, i, st)
	if held && place >= at && place < at + removed do into = 0
	next: u32
	for c := ui.nodes[i].first_child; c != 0; c = next {
		next = ui.nodes[c].next_sibling
		if .List_Row not_in ui.nodes[c].flags do continue
		k := int(ui.nodes[c].row_index)
		if k >= at && k < at + removed {
			drop_subtree(ui, c)
			continue
		}
		ui.nodes[c].row_index = i32(after(k, at, removed, added))
		if st.action.type != nil do ui.nodes[c].action.data = int(ui.nodes[c].row_index)
	}
	// What was raised about a row and the app has yet to handle names it by its index.
	for events in ([2][]Event{ui.events[:], ui.batch[:]}) do for &ev in events {
		r := live(ui, ev.node)
		if r == 0 || ui.nodes[r].parent != i || .List_Row not_in ui.nodes[r].flags do continue
		if ev.kind == .Fill do ev.index = int(ui.nodes[r].row_index)
		if ev.kind == .Action && ev.action.type == st.action.type do ev.action.data = int(ui.nodes[r].row_index)
	}
	st.count += added - removed
	if .Variable in st.options {
		measured := make([]f32, st.count, ui.allocator)
		copy(measured, st.measured[:at])
		for &m in measured[at:at + added] do m = -1
		copy(measured[at + added:], st.measured[at + removed:])
		delete(st.measured, ui.allocator)
		st.measured = measured
		list_sums(ui, st)
	}
	st.kept = after(st.kept, at, removed, added)
	if st.pinned != 0 do st.pinned = 1 + after(st.pinned - 1, at, removed, added)
	if st.goto_row != 0 do st.goto_row = min(1 + after(st.goto_row - 1, at, removed, added), st.count)
	for &m in ui.smooth do if m.row != 0 && live(ui, m.node) == i do m.row = min(1 + after(m.row - 1, at, removed, added), st.count)
	st.moved = true
	list_current_moved(ui, i, at, added - removed)
	if held && st.count > 0 do list_hold(ui, i, st, min(after(place, at, removed, added), st.count - 1), into)
	mark_layout(ui, i)
	ui.dirty += {.Paint}
}

// The first row in view and how far into it the view starts; false when there
// is nothing to hold: no rows yet, the list follows its end, or a row asked for
// (scroll_to_row) is on its way to its place.
@(private)
list_place :: proc(ui: ^UI, i: u32, st: ^List_State) -> (k: int, into: f64, ok: bool) {
	if st.count == 0 || st.last == 0 || list_follows(ui, i, st) || list_seeking(ui, i, st) do return
	scroll := f64(ui.nodes[i].scroll[list_axis(ui, i)])
	k = min(row_find(st, scroll), st.count - 1)
	return k, scroll - list_offset(st, k), true
}

// Scrolls list `i` so that its view starts `into` px into row `k`; a variable
// one holds it there until the rows around it are measured (list_seek).
@(private)
list_hold :: proc(ui: ^UI, i: u32, st: ^List_State, k: int, into: f64) {
	axis := list_axis(ui, i)
	was := ui.nodes[i].scroll[axis]
	to := f32(list_offset(st, k) + into)
	ui.nodes[i].scroll[axis] = to
	ui.nodes[i].scroll_max[axis] = max(ui.nodes[i].scroll_max[axis] + to - was, 0) // until the next layout: as far from the end as before (list_follows, a glide)
	for &m in ui.smooth do if live(ui, m.node) == i {
		m.from[axis] += to - was
		m.to[axis] += to - was
	}
	if .Variable in st.options do st.goto_row, st.goto_edge, st.goto_into, st.goto_at = k + 1, .Top, into, f64(to)
}

// Whether list `i` is at its end and stays there (.Follow_End).
@(private)
list_follows :: proc(ui: ^UI, i: u32, st: ^List_State) -> bool {
	axis := list_axis(ui, i)
	return .Follow_End in st.options && st.goto_row == 0 && ui.nodes[i].scroll[axis] >= ui.nodes[i].scroll_max[axis] - 1
}

// The list's options.
list_options :: proc(ui: ^UI, node: Node, loc := #caller_location) -> List_Options {
	return list_state(ui, index_of(ui, node, loc), loc).options
}

// Changes the list's options. The rows in view are rebuilt (as
// `refresh_list`) when they change.
set_list_options :: proc(ui: ^UI, node: Node, options: List_Options, loc := #caller_location) {
	i := index_of(ui, node, loc)
	st := list_state(ui, i, loc)
	if st.options == options do return
	st.options = options
	st.goto_row = 0
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do mark_layout(ui, c) // whether a row's height is definite (laid_out_definite)
	list_sync(ui, st)
	refresh_list(ui, node, loc)
}

// The index of the list row `node` is, or is inside.
list_row :: proc(ui: ^UI, node: Node, loc := #caller_location) -> (index: int, ok: bool) {
	for n := index_of(ui, node, loc); n != 0; n = ui.nodes[n].parent {
		if .List_Row in ui.nodes[n].flags do return int(ui.nodes[n].row_index), true
	}
	return 0, false
}

// Where row `index` of the list is in its content: `top` px from its start
// and `height` tall, as far as is known: `measured` is false for a row of a
// variable list that was not measured yet (its height is the estimate).
list_row_span :: proc(ui: ^UI, node: Node, index: int, loc := #caller_location) -> (top, height: f64, measured: bool) {
	st := list_state(ui, index_of(ui, node, loc), loc)
	if st.count == 0 do return 0, 0, false
	k := clamp(index, 0, st.count - 1)
	return list_offset(st, k), f64(list_row_extent(st, k)), .Variable not_in st.options || st.measured[k] >= 0
}

// Scrolls the list the least amount that shows row `index` whole, smoothly
// when its scroll-behavior is smooth. A list that does not show, or has no
// height, gets the row at its top. In a variable list the row stays
// where it was put as the rows around it are measured (as the app fills them).
scroll_to_row :: proc(ui: ^UI, node: Node, index: int, loc := #caller_location) -> bool {
	i := index_of(ui, node, loc)
	list_state(ui, i, loc)
	update(ui)
	if !is_valid(ui, node) do return false // the update removed it (a row of a refreshed list)
	st := list_state(ui, i, loc)
	if st.count == 0 do return false
	k := clamp(index, 0, st.count - 1)
	// Offsets past 1.6e7 px are not whole pixels in f32: round the target
	// toward showing the row whole.
	top := list_offset(st, k)
	height := f64(list_row_extent(st, k))
	view := f64(list_view_height(ui, i))
	axis := list_axis(ui, i)
	to := ui.nodes[i].scroll
	edge: Maybe(Row_Edge)
	if top < f64(to[axis]) || view <= 0 {
		to[axis] = f32_at_most(top)
		edge = .Top
	} else if top + height > f64(to[axis]) + view {
		to[axis] = f32_at_least(top + height - view)
		edge = .Bottom
	}
	if !scroll_programmatic(ui, i, to) do return false
	if e, ok := edge.?; ok && .Variable in st.options {
		if smooth := smooth_index(ui, i); smooth >= 0 {
			ui.smooth[smooth].row, ui.smooth[smooth].edge = k + 1, e
		} else {
			st.goto_row, st.goto_edge, st.goto_into, st.goto_at = k + 1, e, 0, f64(ui.nodes[i].scroll[axis])
		}
	}
	update(ui)
	return true
}

// The scroll offset that puts row `k` of list `i` at `edge` of its view.
@(private)
list_edge_scroll :: proc(ui: ^UI, i: u32, st: ^List_State, k: int, edge: Row_Edge) -> f32 {
	top := list_offset(st, k)
	if edge == .Top do return f32_at_most(top)
	return f32_at_least(top + f64(list_row_extent(st, k)) - f64(list_view_height(ui, i)))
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
	if !ok do fmt.panicf("gler: %s is not a list", node_key(ui, i), loc = loc)
	return st
}

// ---- Row offsets

// Where row `k` starts along the list's block axis, in px from the start of
// its content (`k` = count: the end of the last row). f64: beyond 1.6e7 px
// a row's offset is not a whole pixel in f32.
@(private)
list_offset :: proc(st: ^List_State, k: int) -> f64 {
	off := f64(k) * f64(st.row_height)
	for j := min(k, len(st.measured)); j > 0; j -= j & -j do off += st.sums[j]
	return off
}

// A row's height: measured, else the estimate.
@(private)
list_row_extent :: proc(st: ^List_State, k: int) -> f32 {
	if k < len(st.measured) && st.measured[k] >= 0 do return st.measured[k]
	return st.row_height
}

// The most rows that start at or before offset `y`, as an index in
// [0, count]: the row `y` is in (`count` past the end).
@(private)
row_find :: proc(st: ^List_State, y: f64) -> int {
	if y <= 0 do return 0
	n := len(st.measured)
	if n == 0 do return min(int(math.floor(y / f64(st.row_height))), st.count)
	est := f64(st.row_height)
	pos, acc := 0, 0.0
	step := 1
	for step * 2 <= n do step *= 2
	for ; step > 0; step >>= 1 {
		np := pos + step
		if np > n do continue
		if f64(np) * est + acc + st.sums[np] <= y {
			pos = np
			acc += st.sums[np]
		}
	}
	return pos
}

// The fewest rows that end at or after offset `y`: [0, count].
@(private)
row_ceil :: proc(st: ^List_State, y: f64) -> int {
	k := row_find(st, y)
	if k < st.count && list_offset(st, k) < y do k += 1
	return k
}

// The rows [first, last) to hold nodes for, when the view starts at content
// offset `top` and is `length` long.
@(private)
rows_range :: proc(st: ^List_State, top, length: f64) -> (first, last: int) {
	first = clamp(row_find(st, top) - LIST_OVERSCAN, 0, st.count)
	last = clamp(row_ceil(st, top + length) + LIST_OVERSCAN, first, st.count)
	return
}

// A variable list's arrays hold one entry per row: makes them so (and none
// for a fixed list).
@(private)
list_sync :: proc(ui: ^UI, st: ^List_State) {
	if .Variable not_in st.options {
		delete(st.measured, ui.allocator)
		delete(st.sums, ui.allocator)
		st.measured, st.sums = nil, nil
		return
	}
	n := st.count
	if len(st.measured) == n do return
	measured := make([]f32, n, ui.allocator)
	for &m in measured do m = -1
	copy(measured, st.measured)
	delete(st.measured, ui.allocator)
	st.measured = measured
	list_sums(ui, st)
}

// Makes `sums` anew from `measured`.
@(private)
list_sums :: proc(ui: ^UI, st: ^List_State) {
	n := len(st.measured)
	delete(st.sums, ui.allocator)
	st.sums = make([]f64, n + 1, ui.allocator)
	for m, k in st.measured do if m >= 0 do st.sums[k + 1] = f64(m) - f64(st.row_height)
	for j in 1 ..= n {
		if p := j + (j & -j); p <= n do st.sums[p] += st.sums[j]
	}
}

// Forgets every measured height.
@(private)
list_reset_heights :: proc(st: ^List_State) {
	for &m in st.measured do m = -1
	for &v in st.sums do v = 0
}

// Records that row `k` is `h` tall; true when that is news.
@(private)
list_set_measured :: proc(st: ^List_State, k: int, h: f32) -> bool {
	old := st.measured[k]
	if old == h do return false
	delta := f64(h) - f64(old if old >= 0 else st.row_height)
	st.measured[k] = h
	for j := k + 1; j <= len(st.measured); j += j & -j do st.sums[j] += delta
	return true
}

// Frees what the list holds (its node goes).
@(private)
list_forget :: proc(ui: ^UI, i: u32) {
	if st, ok := &ui.lists[i]; ok {
		delete(st.measured, ui.allocator)
		delete(st.sums, ui.allocator)
	}
	delete_key(&ui.lists, i)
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

// The rows the padding box shows, as content offsets: where the view starts
// (padding before the first row shows rows scrolled past the content
// start) and how long it is.
@(private)
list_view :: proc(ui: ^UI, li: u32) -> (top, length: f64) {
	axis := list_axis(ui, li)
	pb := padding_box(ui, li)
	pad := ui.nodes[li].edges[PADDING]
	before := pad[0] if axis == 1 else (pad[1] if scroll_sign(ui, li).x < 0 else pad[3])
	return f64(ui.nodes[li].scroll[axis]) - f64(before), f64(pb.h if axis == 1 else pb.w)
}

// The row of list `li` that holds keyboard focus, as an index, or -1.
@(private)
list_focused_row :: proc(ui: ^UI, li: u32) -> int {
	for n := live(ui, ui.focused); n != 0; n = ui.nodes[n].parent {
		if ui.nodes[n].parent == li && .List_Row in ui.nodes[n].flags do return int(ui.nodes[n].row_index)
	}
	return -1
}

// Keyboard focus left node `old`: a row it kept in its list (pinned) may go
// now.
@(private)
list_blurred :: proc(ui: ^UI, old: u32) {
	if len(ui.lists) == 0 do return
	for n := old; n != 0; n = ui.nodes[n].parent {
		l := ui.nodes[n].parent
		if l == 0 || .List_Row not_in ui.nodes[n].flags || ui.nodes[l].kind != .List do continue
		if ui.lists[l].pinned != 0 do mark_layout(ui, l)
		return
	}
}

// After layout: removes rows that left the view and builds the ones that
// entered, in index order. Returns true when rows changed (the caller lays
// out again).
@(private)
realize_lists :: proc(ui: ^UI) -> bool {
	changed := false
	if len(ui.lists) == 0 do return false
	// In node order, so the Fill events come in the same order in every run.
	ids := make([dynamic]u32, 0, len(ui.lists), context.temp_allocator)
	for li in ui.lists do append(&ids, li)
	sort_by(ids[:], proc(a, b: u32) -> bool {return a < b})
	for li in ids {
		st, there := &ui.lists[li]
		if !there do continue // it was in a row dropped for a list before it
		// `visibility: hidden` boxes are laid out and keep their rows, so
		// showing the list again finds them; only display: none has no layout.
		undisplayed := false
		for n := li; n != 0; n = ui.nodes[n].parent do if ui.nodes[n].style.display == .None do undisplayed = true
		if undisplayed do continue
		top, length := list_view(ui, li)
		first, last := rows_range(st, top, length)
		if .Recycle in st.options {
			// As many rows as the view needed at most (not fewer when it
			// needs one less for a moment): rows that leave then equal the
			// ones that enter, and every one that leaves is taken over.
			if n := last - first; n > st.span || n + 6 < st.span {
				st.span = n
			} else if n < st.span {
				last = min(first + st.span, st.count)
				first = max(last - st.span, 0)
			}
		}
		// The focused row stays when it is out of the range.
		recycle := .Recycle in st.options
		refill := st.stale && recycle // rows keep their nodes and are filled again
		pin := list_focused_row(ui, li)
		if pin >= first && pin < last || pin >= st.kept || (st.stale && !refill) do pin = -1
		if first == st.first && last == st.last && !st.stale && !st.moved && pin + 1 == st.pinned && st.last <= st.kept do continue
		changed = true

		have := make(map[int]u32, context.temp_allocator)
		spare: [dynamic]u32 // rows to take over (.Recycle)
		spare.allocator = context.temp_allocator
		c := ui.nodes[li].first_child
		for c != 0 {
			next := ui.nodes[c].next_sibling
			k := int(ui.nodes[c].row_index)
			if .List_Row in ui.nodes[c].flags {
				switch {
				case st.stale && !refill: drop_subtree(ui, c, leaves = false)
				case k < st.kept && (k == pin || (k >= first && k < last)): have[k] = c
				case recycle: append(&spare, c)
				case: drop_subtree(ui, c, leaves = false) // (out of view)
				}
			}
			c = next
		}
		place :: proc(ui: ^UI, li, row: u32) {
			// Appending each in turn leaves the rows in index order.
			detach(ui, row)
			append_child(ui, li, row)
		}
		if pin >= 0 && refill do append(&ui.events, Event{kind = .Fill, node = handle(ui, have[pin]), index = pin})
		if pin >= 0 && pin < first do place(ui, li, have[pin])
		for k in first ..< last {
			row, ok := have[k]
			if !ok {
				if len(spare) > 0 {
					row = pop(&spare)
					recycle_row(ui, st, row, k)
				} else {
					row = build(ui, li, Desc{kind = .Row, class = "list-row"})
					if st.action.type != nil {
						ui.nodes[row].action = st.action
						ui.nodes[row].action.data = k
					}
					ui.nodes[row].flags += {.List_Row}
					ui.nodes[row].row_index = i32(k)
				}
				append(&ui.events, Event{kind = .Fill, node = handle(ui, row), index = k})
			} else if refill {
				append(&ui.events, Event{kind = .Fill, node = handle(ui, row), index = k})
			}
			place(ui, li, row)
		}
		if pin >= last do place(ui, li, have[pin])
		for row in spare do drop_subtree(ui, row, leaves = false)
		st.first, st.last, st.stale, st.moved, st.pinned, st.kept = first, last, false, false, pin + 1, st.count
		mark_layout(ui, li) // its rows moved: they sit from the first one built
		restyle_children(ui, li) // :first-child and :last-child moved
	}
	return changed
}

// Row `row` (leaving the view) becomes row `k`, keeping its content: what
// the UI holds of the old row's content lets go, and the events not yet
// handled for it go.
@(private)
recycle_row :: proc(ui: ^UI, st: ^List_State, row: u32, k: int) {
	forget :: proc(ui: ^UI, row: u32, n: Node) -> bool {
		i := live(ui, n)
		return i != 0 && is_ancestor_or_self(ui, row, i)
	}
	if forget(ui, row, ui.pressed) || forget(ui, row, ui.aux_pressed) || forget(ui, row, ui.sliding) || forget(ui, row, ui.selecting) || forget(ui, row, ui.scroll_drag.node) {
		pointer_cancel(ui)
	}
	if forget(ui, row, ui.selected) || forget(ui, row, ui.spread.to) do clear_text_selection(ui)
	if forget(ui, row, ui.open_dropdown) do close_dropdown(ui)
	if forget(ui, row, ui.tip_owner) do hide_tooltip(ui)
	if forget(ui, row, ui.focused) do blur(ui)
	drop_stale_events(ui, row)
	for &x in ui.exts do if live(ui, x.a11y.active) == row do x.a11y.active = {}
	ui.nodes[row].row_index = i32(k)
	if st.action.type != nil do ui.nodes[row].action.data = k
}

// Layout of a list's block axis (measure's size for it): its length. A
// variable list takes in the heights of the rows it measured first, keeping
// the scroll position (see below).
@(private)
list_content_length :: proc(ui: ^UI, i: u32) -> f32 {
	st := &ui.lists[i]
	if .Variable not_in st.options do return f32(st.count) * st.row_height
	list_sync(ui, st)
	saxis := list_axis(ui, i)
	scroll := f64(ui.nodes[i].scroll[saxis])
	// The first row in view is the anchor: its place in the view stays as the
	// rows above it change height. (A row asked for by scroll_to_row stays at
	// the edge it was put at, until the rows around it are measured:
	// list_seek, once the view's height is known.)
	seeking := list_seeking(ui, i, st) || list_follows(ui, i, st) // (its end stays then: scroll_limit)
	if st.anchor_epoch != ui.lay_epoch {
		st.anchor_epoch = ui.lay_epoch
		st.anchor = min(row_find(st, scroll), max(st.count - 1, 0))
		st.anchor_into = scroll - list_offset(st, st.anchor)
	}
	any := false
	// (Rows about to be rebuilt show what is no longer there.)
	if !st.stale do for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		// An empty row is not filled yet (or has nothing): it stays an estimate.
		if .List_Row not_in ui.nodes[c].flags || ui.nodes[c].style.display == .None || ui.nodes[c].first_child == 0 do continue
		k := int(ui.nodes[c].row_index)
		if k >= st.count do continue
		before, after := margins(lay_box(ui, c), 1)
		any |= list_set_measured(st, k, ui.nodes[c].fit[1] + before + after)
	}
	if want := list_offset(st, st.anchor) + st.anchor_into; any && !seeking && abs(want - scroll) > 0.001 {
		ui.nodes[i].scroll[saxis] = f32(want)
		ui.nodes[i].scroll_max[saxis] = max(ui.nodes[i].scroll_max[saxis] + f32(want - scroll), 0) // (as in list_hold)
		for &m in ui.smooth do if m.node.index == i {
			m.from[saxis] += f32(want - scroll)
			m.to[saxis] += f32(want - scroll)
		}
	}
	return f32(list_offset(st, st.count))
}

// Whether list `i` still keeps the row scroll_to_row asked for at its edge:
// not once the user moved it.
@(private)
list_seeking :: proc(ui: ^UI, i: u32, st: ^List_State) -> bool {
	if st.goto_row == 0 do return false
	axis := list_axis(ui, i)
	scroll := f64(ui.nodes[i].scroll[axis])
	expect := min(st.goto_at, f64(ui.nodes[i].scroll_max[axis]))
	if abs(scroll - st.goto_at) > 0.5 && abs(scroll - expect) > 0.5 do st.goto_row = 0
	return st.goto_row != 0
}

// The scroll pass puts list `i`, laid out, where the row scroll_to_row asked
// for is at its edge of the view, until the rows around it are measured.
@(private)
list_seek :: proc(ui: ^UI, i: u32) {
	st := &ui.lists[i]
	if len(st.measured) != st.count do return // not laid out since its count or options changed (it does not show)
	if !list_seeking(ui, i, st) do return
	want := list_edge_scroll(ui, i, st, st.goto_row - 1, st.goto_edge)
	if st.goto_edge == .Top do want += f32(min(st.goto_into, f64(list_row_extent(st, st.goto_row - 1))))
	st.goto_at = f64(want)
	ui.nodes[i].scroll[list_axis(ui, i)] = want
	// Settled once the rows the view shows from there are built and measured.
	first, last := rows_range(st, list_view(ui, i))
	done := st.goto_row - 1 >= st.first && st.goto_row - 1 < st.last && first >= st.first && last <= st.last
	for k in st.first ..< min(st.last, st.count) do done &&= st.measured[k] >= 0
	// (A recycled row the app has yet to fill measured as its old content.)
	for ev in ui.events do done &&= ev.kind != .Fill || ui.nodes[ev.node.index].parent != i
	if done do st.goto_row = 0
}

// The main axis of a list: each row `row_height` tall (a variable list's:
// as tall as it measured), placed from the first one built. Distances from
// the window's origin reach 1e8 px in a long list, beyond what f32 holds to
// the pixel, so rows are not placed at their index but relative to the first
// row built, and scroll_pass moves them by the scroll relative to it too
// (list_row_shift).
@(private)
arrange_list :: proc(ui: ^UI, i: u32, origin: f32) {
	st := &ui.lists[i]
	variable := .Variable in st.options
	base := list_offset(st, st.first)
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if ui.nodes[c].style.display == .None {
			hide_subtree(ui, c, 1, origin)
			continue
		}
		if .List_Row not_in ui.nodes[c].flags do continue
		k := int(ui.nodes[c].row_index)
		if variable {
			// Its height as measured, else the estimate (an empty row holds its place).
			before, after := margins(lay_box(ui, c), 1)
			set_span(&ui.nodes[c].box, 1, origin + f32(list_offset(st, k) - base) + before, max(list_row_extent(st, k) - before - after, 0))
		} else {
			set_span(&ui.nodes[c].box, 1, origin + f32(k - st.first) * st.row_height, st.row_height)
		}
	}
}

// How far scrolling moves the rows of list `i` along its block axis, in the
// frame arrange_list placed them in (the first row built at the content
// start): the scroll offset less the distance to that row, which f64 holds
// exactly. The caller applies the writing mode's sign.
@(private)
list_row_shift :: proc(ui: ^UI, i: u32) -> f32 {
	st := &ui.lists[i]
	axis := list_axis(ui, i)
	sign := f64(scroll_sign(ui, i)[axis])
	return f32(scroll_px(ui, [1]f64{f64(ui.nodes[i].scroll[axis]) * sign})[0] - list_offset(st, st.first) * sign)
}

// Snapshot detail: a list's count and the rows it holds, a row's index.
@(private)
list_info :: proc(ui: ^UI, i: u32, allocator := context.allocator) -> string {
	if .List_Row in ui.nodes[i].flags do return fmt.aprintf("index=%d", ui.nodes[i].row_index, allocator = allocator)
	st := ui.lists[i]
	if st.last <= st.first do return fmt.aprintf("count=%d", st.count, allocator = allocator)
	if st.pinned != 0 do return fmt.aprintf("count=%d rows=%d-%d pinned=%d", st.count, st.first, st.last - 1, st.pinned - 1, allocator = allocator)
	return fmt.aprintf("count=%d rows=%d-%d", st.count, st.first, st.last - 1, allocator = allocator)
}

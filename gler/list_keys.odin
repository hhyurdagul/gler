package gler

// The keyboard in a virtual list whose rows are clickable (`clickable(list(...),
// msg)`). The list is one Tab stop, its current row: the one that had the
// focus last, else the one the app said is selected (set_row_selected), else the
// first. Up and Down, Home and End, PageUp and PageDown move the focus from
// row to row (a Focus event each), scrolling them into view; Tab goes on to
// the controls in the row, then out of the list. A key with no row to go to is
// the app's.

// Row `i` is in, or is, of a list whose rows are clickable, 0 for none.
@(private = "file")
clickable_row_of :: proc(ui: ^UI, i: u32) -> u32 {
	for n := i; n != 0; n = ui.nodes[n].parent {
		if is_overlay_kind(ui.nodes[n].kind) do return 0
		if .List_Row in ui.nodes[n].flags do return n if ui.nodes[n].action.type != nil else 0
	}
	return 0
}

// Node `i` is no Tab stop because it is in a clickable list's row that is not
// the list's current one.
@(private)
in_other_row :: proc(ui: ^UI, i: u32) -> bool {
	if len(ui.lists) == 0 do return false
	row := clickable_row_of(ui, i)
	return row != 0 && row != list_tab_row(ui, ui.nodes[row].parent)
}

// The row of list `li` Tab goes to: the current one, or, when that is
// scrolled away (so it has no node) or takes no focus, the first in view that does.
@(private = "file")
list_tab_row :: proc(ui: ^UI, li: u32) -> (row: u32) {
	current := clamp(int(node_ext(ui, li).selected), 0, max(ui.lists[li].count - 1, 0))
	axis := list_axis(ui, li)
	view, _ := axis_span(padding_box(ui, li), axis)
	for c := ui.nodes[li].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if .List_Row not_in ui.nodes[c].flags || .No_Tab_Stop in ui.nodes[c].bits || !focusable(ui, c) do continue
		if int(ui.nodes[c].row_index) == current do return c
		if at, _ := axis_span(ui.nodes[c].rect, axis); row == 0 && at >= view do row = c
	}
	return
}

// The row node `i` is in becomes its list's current one: it took the focus,
// or (`selected`) the app says it is selected while the focus is elsewhere.
@(private)
list_row_current :: proc(ui: ^UI, i: u32, selected := false) {
	if len(ui.lists) == 0 do return
	row := clickable_row_of(ui, i)
	if row == 0 do return
	li := ui.nodes[row].parent
	if selected && is_ancestor_or_self(ui, li, live(ui, ui.focused)) do return
	make_ext(ui, li).selected = ui.nodes[row].row_index
}

// Rows came into list `li` before row `at` (`by` of them), or went from there
// on (-`by`): the current row stays the one it was.
@(private)
list_current_moved :: proc(ui: ^UI, li: u32, at, by: int) {
	current := int(node_ext(ui, li).selected)
	if current >= at do make_ext(ui, li).selected = i32(max(current + by, at))
}

// Keys on focused node `f` when it is in a clickable list's row (not in a
// field there). Returns true when used.
@(private)
list_key :: proc(ui: ^UI, f: u32, key: Key) -> bool {
	row := clickable_row_of(ui, f)
	if row == 0 || is_editor(ui, f) do return false
	li, k := ui.nodes[row].parent, int(ui.nodes[row].row_index)
	st := &ui.lists[li]
	to, step: int
	#partial switch key {
	case .Up:   to, step = k - 1, -1
	case .Down: to, step = k + 1, 1
	case .Home: to, step = 0, 1
	case .End:  to, step = st.count - 1, -1
	case .Page_Up, .Page_Down:
		// As far as leaves the current row in view, at least one row.
		page := max(f64(list_view_height(ui, li) - list_row_extent(st, k)), 0)
		if key == .Page_Up {
			to, step = min(row_ceil(st, list_offset(st, k) - page), k - 1), -1
		} else {
			to, step = clamp(row_find(st, list_offset(st, k) + page), k + 1, st.count - 1), 1
		}
	case: return false
	}
	if to == k || to < 0 || to >= st.count do return false
	list := handle(ui, li)
	for ; to >= 0 && is_valid(ui, list) && to < ui.lists[li].count; to += step {
		if list_focus_row(ui, li, to) do break
	}
	return true
}

// Scrolls list `li` to row `k` at once, whatever its scroll-behavior, and gives
// it the focus. False when it takes none (it is disabled).
@(private = "file")
list_focus_row :: proc(ui: ^UI, li: u32, k: int) -> bool {
	list := handle(ui, li)
	scroll_to_row(ui, list, k)
	if !is_valid(ui, list) do return false // the update removed it
	if m := smooth_index(ui, li); m >= 0 {
		glide, st := ui.smooth[m], &ui.lists[li]
		cancel_smooth(ui, li)
		ui.nodes[li].scroll = glide.to
		if glide.row > 0 do st.goto_row, st.goto_edge, st.goto_into, st.goto_at = glide.row, glide.edge, 0, f64(glide.to[list_axis(ui, li)])
		scroll_moved(ui, li)
		update(ui)
	}
	for c := ui.nodes[li].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if .List_Row not_in ui.nodes[c].flags || int(ui.nodes[c].row_index) != k || !focusable(ui, c) do continue
		set_focus(ui, c, true)
		bring_into_view(ui, c)
		return true
	}
	return false
}

// Row `i` of a clickable list had the focus and was disabled (by the app as it
// filled it, after End went there): the nearest row that takes the focus gets it.
@(private)
list_row_yields :: proc(ui: ^UI, i: u32) -> bool {
	if .List_Row not_in ui.nodes[i].flags || ui.nodes[i].action.type == nil do return false
	next: u32
	for c := ui.nodes[ui.nodes[i].parent].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if .List_Row not_in ui.nodes[c].flags || !focusable(ui, c) do continue
		if next == 0 || abs(ui.nodes[c].row_index - ui.nodes[i].row_index) < abs(ui.nodes[next].row_index - ui.nodes[i].row_index) do next = c
	}
	if next == 0 do return false
	set_focus(ui, next, true)
	reveal_caret(ui, next)
	return true
}

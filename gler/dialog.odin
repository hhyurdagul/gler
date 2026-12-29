package gler

// Modal dialogs. A `dialog` node is hidden (UA sheet: `display: none`) until
// `open_dialog`: then it matches `:open`, which the UA sheet makes a fixed
// layer, and Gler centers it in the window over its `::backdrop` (UA
// sheet: black at 40%) that dims everything else. While a dialog is open
// the rest of the window is inert: pointer input outside it lands on the
// dialog (the title bar still works), only its nodes take focus, and Tab
// cycles within it. Escape closes the top dialog and reports a Close event
// on it, as a press outside does one made with `light_dismiss`; focus returns to where it was before the dialog opened. Dialogs
// stack: opening one from another makes it the top one.

@(private)
Modal :: struct {
	dialog:         Node,
	return_focus:   Node, // focused before it opened; may be stale by the time it closes
	return_visible: bool, // ...and was matching :focus-visible
}

// Opens dialog `node` modally and focuses its first control that can take
// focus. Does nothing when it is already open.
open_dialog :: proc(ui: ^UI, node: Node, loc := #caller_location) {
	i := index_of(ui, node, loc)
	assert(ui.nodes[i].kind == .Dialog, "gler: open_dialog needs a dialog node", loc)
	if .Open in ui.nodes[i].flags do return
	close_dropdown(ui)
	back: Node
	visible: bool
	if f := live(ui, ui.focused); f != 0 {
		back = ui.focused
		visible = .Focus_Visible in ui.nodes[f].flags
	}
	// What it does not hold is behind it now, and closes; focus in one of
	// those comes back to where that would have given it.
	keep := popovers_holding(ui, i)
	#reverse for p, k in ui.popovers {
		if k < keep do break
		if is_valid(ui, back) && is_ancestor_or_self(ui, live(ui, p.node), back.index) do back, visible = p.return_focus, p.return_visible
	}
	close_popovers(ui, keep, false, false)
	// A drag, press or selection begun behind the dialog ends (without a
	// release: nothing acts): the pointer and the keys now act on the dialog.
	track_cancel(ui)
	ui.selecting, ui.sliding = {}, {}
	ui.scroll_drag, ui.resizing = {}, {}
	ui.pressed = {}
	set_state_chain(ui, .Active, 0)
	clear_text_selection(ui)
	append(&ui.modals, Modal{dialog = handle(ui, i), return_focus = back, return_visible = visible})
	stacking_changed(ui) // open dialogs stack in the order they opened (modal_rank)
	set_flag(ui, i, .Open, true)
	leave_forget(ui, handle(ui, i))
	ui.dirty += {.Layout, .Paint}
	update(ui)
	if !is_valid(ui, node) do return // the update removed it (a refreshed list's row)
	focus_first_in(ui, i)
	refresh_hover(ui) // the backdrop is under the pointer now (when it is over the window)
}

// Closes dialog `node` (no Close event: the app did it) and gives focus
// back to the node that had it before the dialog opened.
close_dialog :: proc(ui: ^UI, node: Node, loc := #caller_location) {
	close_modal(ui, index_of(ui, node, loc))
}

// Whether dialog `node` is open.
@(require_results)
is_dialog_open :: proc(ui: ^UI, node: Node, loc := #caller_location) -> bool {
	return .Open in ui.nodes[index_of(ui, node, loc)].flags
}

@(private)
close_modal :: proc(ui: ^UI, i: u32) {
	if .Open not_in ui.nodes[i].flags do return
	leave_keep(ui, i)
	back: Node
	visible, top := false, false
	for k := len(ui.modals) - 1; k >= 0; k -= 1 {
		if live(ui, ui.modals[k].dialog) != i do continue
		back, visible, top = ui.modals[k].return_focus, ui.modals[k].return_visible, k == len(ui.modals) - 1
		ordered_remove(&ui.modals, k)
		stacking_changed(ui)
		// The dialog above this one (opened from inside it) now gives focus
		// back to where this one would have.
		if !top && is_valid(ui, ui.modals[k].return_focus) && is_ancestor_or_self(ui, i, ui.modals[k].return_focus.index) {
			ui.modals[k].return_focus, ui.modals[k].return_visible = back, visible
		}
		break
	}
	if d := live(ui, ui.open_dropdown); d != 0 && is_ancestor_or_self(ui, i, d) do close_dropdown(ui)
	for p, k in ui.popovers {
		n := live(ui, p.node)
		if !is_ancestor_or_self(ui, i, n) && (!top || is_ancestor_or_self(ui, n, i)) do continue // (over the top dialog: opened from it)
		close_popovers(ui, k, false, false) // and those above it
		break
	}
	set_flag(ui, i, .Open, false)
	ui.dirty += {.Layout, .Paint}
	node := handle(ui, i) // the update can remove it (a refreshed list's row), and its focus with it
	update(ui)
	if f := live(ui, ui.focused); f != 0 && is_valid(ui, node) && is_ancestor_or_self(ui, i, f) do blur(ui)
	if top && is_valid(ui, back) {
		if focusable(ui, back.index) do set_focus(ui, back.index, visible)
		else do ui.focus_place = {node = back}
	}
	refresh_hover(ui)
}

// A removed dialog leaves the modal stack (focus is not restored: the app
// removed it).
@(private)
forget_modal :: proc(ui: ^UI, i: u32) {
	for k := len(ui.modals) - 1; k >= 0; k -= 1 {
		if live(ui, ui.modals[k].dialog) == i {
			ordered_remove(&ui.modals, k)
			stacking_changed(ui)
		}
	}
}

// The open dialog on top, 0 when none is open.
@(private)
top_modal :: proc(ui: ^UI) -> u32 {
	if n := len(ui.modals); n > 0 do return live(ui, ui.modals[n - 1].dialog)
	return 0
}

// Node `i` can be reached while a dialog is open: inside the top dialog, or
// a popover opened over it (wherever it is in the tree: an app's one context
// menu; those that were open closed when the dialog opened), or window chrome.
@(private)
reachable :: proc(ui: ^UI, i: u32) -> bool {
	m := top_modal(ui)
	if m == 0 || is_ancestor_or_self(ui, m, i) || in_chrome(ui, i) do return true
	for p in ui.popovers do if n := live(ui, p.node); is_ancestor_or_self(ui, n, i) && !is_ancestor_or_self(ui, n, m) do return true
	return false
}

// Gives focus to the first node in `i`'s subtree that can take it (by Tab
// order), or removes focus when there is none.
@(private)
focus_first_in :: proc(ui: ^UI, i: u32) {
	if f := first_focusable(ui, i); f != 0 {
		set_focus(ui, f, !ui.by_pointer)
		bring_into_view(ui, f)
		return
	}
	blur(ui)
}

// The first node in `i`'s subtree that can take focus by Tab, 0 for none.
@(private)
first_focusable :: proc(ui: ^UI, i: u32) -> u32 {
	if ui.nodes[i].style.display == .None do return 0
	if focusable(ui, i) && is_tab_stop(ui, i) do return i
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if f := first_focusable(ui, c); f != 0 do return f
	}
	return 0
}

// The user closed the top dialog: a Close event for the app.
@(private)
dismiss_top_modal :: proc(ui: ^UI) -> bool {
	m := top_modal(ui)
	if m == 0 do return false
	node := handle(ui, m)
	close_modal(ui, m)
	if is_valid(ui, node) do append(&ui.events, Event{kind = .Close, node = node})
	return true
}

// A press that hit node `hit` at window point `pos`: outside the top dialog
// (which takes it: hit_test): one made with `light_dismiss` closes, as Escape
// would, and the release acts on nothing. What is open over the dialog closes
// instead, by itself, so call it first.
@(private)
backdrop_press :: proc(ui: ^UI, hit: u32, pos: [2]f32) -> bool {
	m := top_modal(ui)
	if m == 0 || hit != m || !node_ext(ui, m).light_dismiss do return false
	if live(ui, ui.open_dropdown) != 0 || len(ui.popovers) > 0 do return false
	p, r := to_local(ui, m, pos), ui.nodes[m].rect
	if p.x >= r.x && p.x < r.x + r.w && p.y >= r.y && p.y < r.y + r.h do return false
	return dismiss_top_modal(ui)
}

// Centers an open dialog in the window along `axis`: its preferred size,
// within its min/max sizes (percentages of the window) and the window.
@(private)
place_dialog :: proc(ui: ^UI, i: u32, axis: int) {
	avail := layout_window(ui)[axis]
	size, _ := measured_sizes(ui, i, axis)
	b := lay_box(ui, i)
	if v, ok := definite_size(b, axis, avail); ok do size = v
	size = max(min(clamp_size(b, axis, avail, size), avail), edge_along(b, axis))
	set_span(&ui.nodes[i].box, axis, (avail - size) / 2, size)
}

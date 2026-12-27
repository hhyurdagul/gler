package gler

// Keyboard focus. Enabled, visible buttons, clickable boxes and inputs can
// take focus; Tab and Shift+Tab move through them in tree order, wrapping
// around (menu items are no Tab stops: arrows move through a menu). Focus
// from the keyboard (Tab) matches :focus-visible; a mouse click focuses a
// button without it, and so does what the app does in answer to one (`focus`,
// opening a dialog or popover). A focused input always matches
// :focus-visible, as in browsers. Each move raises a Blur event for the node
// that had focus and a Focus event for the one that takes it. An app takes
// a node out of the Tab order with `set_tab_stop` (roving focus in a
// toolbar, tree or grid: Tab reaches one item, arrows the rest; a clickable
// list has it by itself: list_keys.odin). While
// nothing has it Tab goes on from where it was, or from what was pressed
// (Focus_Place).

// Where Tab goes on from while nothing has the focus: the node that had it
// last or was pressed since; when that is removed, where it was.
@(private)
Focus_Place :: struct {
	node: Node,
	past: bool, // after `node` and all in it (what followed it was removed), else at it
}

// Gives `node` keyboard focus. Returns false when it cannot take focus (not a
// button, clickable box or input, disabled, or hidden), or when the update
// before removed it (a refreshed list's row).
focus :: proc(ui: ^UI, node: Node, loc := #caller_location) -> bool {
	i := index_of(ui, node, loc)
	update(ui)
	if !is_valid(ui, node) || !focusable(ui, i) do return false
	set_focus(ui, i, !ui.by_pointer)
	bring_into_view(ui, i)
	return true
}

// Makes `node` a Tab stop (on, the default) or not: off, Tab and Shift+Tab
// pass it by (and a dialog or popover opening does not focus it first),
// while a click or `focus` still focuses it, and Tab from it goes on in
// tree order. For roving focus in a composite (a toolbar, tree, grid): the
// app keeps one item a Tab stop and moves focus among the others with
// arrow keys through `focus`.
set_tab_stop :: proc(ui: ^UI, node: Node, on: bool, loc := #caller_location) {
	set_bit(ui, index_of(ui, node, loc), .No_Tab_Stop, !on)
}

// Removes keyboard focus.
blur :: proc(ui: ^UI) {
	set_focus(ui, 0, false)
}

// The node with keyboard focus, if any.
focused :: proc(ui: ^UI) -> (Node, bool) {
	if live(ui, ui.focused) == 0 do return {}, false
	return ui.focused, true
}

@(private)
focusable :: proc(ui: ^UI, i: u32) -> bool {
	if !is_operable(ui, i) do return false
	if .Disabled in ui.nodes[i].flags do return false
	if in_titlebar(ui, i) || in_popup(ui, i) do return false // window chrome and popups are mouse-only
	// So is Gler's menu for a field, which keeps the focus, but when a key opened it.
	if m := live(ui, ui.scroll_input.edit_menu); m != 0 && is_ancestor_or_self(ui, m, i) && !is_ancestor_or_self(ui, m, live(ui, ui.focused)) do return false
	if !reachable(ui, i) do return false // behind an open dialog
	r := ui.nodes[i].rect
	return r.w > 0 && r.h > 0 && !hidden(ui, i)
}

// Keyboard focus cannot stay on node `ui.focused` once styles hide it
// (`display: none` or `visibility: hidden` on it or an ancestor), it is
// disabled, or an open dialog makes it unreachable: blurs it. Returns true
// when it did. `update` calls it after the cascade and layout.
@(private)
focus_fixup :: proc(ui: ^UI) -> bool {
	i := live(ui, ui.focused)
	if i == 0 do return false
	if .Disabled not_in ui.nodes[i].flags && !hidden(ui, i) && reachable(ui, i) do return false
	if hidden(ui, i) do end_preedit(ui) // it goes with the field; behind a dialog the field keeps it (set_focus)
	focus_lost(ui)
	return true
}

// The focused node cannot keep the focus: it was disabled or hidden, or goes
// with node `gone`. Of a menu's item its open menu takes it, so that the
// arrow keys go on there; else nothing has it.
@(private)
focus_lost :: proc(ui: ^UI, gone: u32 = 0) {
	f := live(ui, ui.focused)
	if ui.nodes[f].kind == .Menu_Item {
		if m := open_menu_of(ui, f); m != 0 && !is_ancestor_or_self(ui, gone, m) {
			set_focus(ui, m, .Focus_Visible in ui.nodes[f].flags)
			return
		}
	}
	set_focus(ui, 0, false)
}

@(private)
set_focus :: proc(ui: ^UI, i: u32, visible: bool) {
	if i != 0 && i == live(ui, ui.focused) {
		want := visible || is_editor(ui, i)
		if want != (.Focus_Visible in ui.nodes[i].flags) {
			if want {
				ui.nodes[i].flags += {.Focus_Visible}
			} else {
				ui.nodes[i].flags -= {.Focus_Visible}
			}
			restyle_state(ui, i, {.Focus_Visible})
		}
		return
	}
	if i == live(ui, ui.focused) do return
	// (A control leaves a document's selection for it to work on, and gives the focus back.)
	if from, j := document_spread(ui); j != 0 && i != from && (i == 0 || is_editor(ui, i)) do clear_text_selection(ui)
	if s := live(ui, ui.selecting); s != 0 && s != i && is_editor(ui, s) do ui.selecting = {} // a drag in a field it left ends
	commit_preedit(ui)
	ui.menu_aim = {} // whatever moved it is newer than the pointer resting there
	if d := live(ui, ui.open_dropdown); d != 0 && i != d do close_dropdown(ui) // focus left it
	old := live(ui, ui.focused)
	ui.focus_place = {node = handle(ui, old)} if i == 0 else {}
	if old != 0 {
		ui.nodes[old].flags -= {.Focus, .Focus_Visible}
		list_blurred(ui, old)
		// As in browsers, the start of a long value shows once nobody edits it.
		if ui.nodes[old].kind == .Input && ui.nodes[old].style.text_dir != .Rtl do set_text_scroll(ui, old, 0, 0)
	}
	end_preedit(ui) // (a disabled field's)
	ui.caret_line_end = false
	if i != 0 && is_editor(ui, i) && live(ui, ui.typing.para) != i do typing_clear(ui) // a toolbar's style waits for its paragraph
	ui.compose_field = {} // a composition still going on commits nowhere
	ui.last_edit = .None
	if i != 0 && is_editor(ui, i) && field_opts(ui, i).document == {} do history_make(ui, i)
	ui.caret_goal = -1 // the remembered column belonged to the old field
	// (Kept from control to control: a field's selection is theirs to work on.)
	if i == 0 || is_editor(ui, i) do ui.left_field = {}
	else if old != 0 && is_editor(ui, old) do ui.left_field = handle(ui, old)
	ui.focused = handle(ui, i)
	if i != 0 {
		ui.nodes[i].flags += {.Focus}
		if visible || is_editor(ui, i) do ui.nodes[i].flags += {.Focus_Visible}
	}
	if i != 0 do list_row_current(ui, i)
	restyle_moved(ui, old, i)
	tooltip_focus(ui, i, visible)
	if old != 0 do append(&ui.events, Event{kind = .Blur, node = handle(ui, old)})
	if i != 0 do append(&ui.events, Event{kind = .Focus, node = handle(ui, i)})
	// Focus left the open popovers and menus that hold neither it nor
	// their anchor: they close.
	if i != 0 && len(ui.popovers) > 0 do close_popovers_outside(ui, i, true)
}

// Restyles what moving focus from `old` to `new` changes: both nodes
// (:focus, :focus-visible), and the ancestors only one of them has
// (:focus-within).
@(private)
restyle_moved :: proc(ui: ^UI, old, new: u32) {
	for a := old; a != 0; a = ui.nodes[a].parent {
		if a == old do restyle_state(ui, a, {.Focus, .Focus_Visible, .Focus_Within})
		else if !is_ancestor_or_self(ui, a, new) do restyle_state(ui, a, {.Focus_Within})
	}
	for a := new; a != 0; a = ui.nodes[a].parent {
		if a == new do restyle_state(ui, a, {.Focus, .Focus_Visible, .Focus_Within})
		else if !is_ancestor_or_self(ui, a, old) do restyle_state(ui, a, {.Focus_Within})
	}
}

// Moves focus to the next (or previous) focusable node in tree order.
// Tabbing into an input selects its whole value, as browsers do. Out of a
// popover it goes on from what the popover opened against, wherever the app
// put the popover in the tree: forwards after it, backwards to it.
@(private)
focus_step :: proc(ui: ^UI, backwards: bool) {
	commit_preedit(ui) // (also when Tab comes back to its field)
	update(ui)
	f := live(ui, ui.focused)
	n := tab_target(ui, f, ui.focus_place, backwards)
	from := f
	#reverse for p in ui.popovers {
		pop := live(ui, p.node)
		if from == 0 || n == 0 || !is_ancestor_or_self(ui, pop, from) || is_ancestor_or_self(ui, pop, n) do continue
		opener := p.anchor if is_valid(ui, p.anchor) else p.return_focus
		from = live(ui, opener)
		if from == 0 do break
		if backwards && focusable(ui, from) {
			n = from
			break
		}
		n = tab_target(ui, 0, {node = opener}, backwards, leaving = pop)
	}
	if n == 0 do return
	set_focus(ui, n, true)
	if ui.nodes[n].kind == .Input {
		// As set_selection: also when Tab comes back to the field that has
		// focus (the only one), typing next is an edit of its own (undo
		// gets back what was there) and the selection shows.
		ui.nodes[n].anchor = 0
		ui.nodes[n].caret = i32(len(ui.nodes[n].text))
		ui.last_edit = .None
		ui.caret_goal = -1
		ui.dirty += {.Paint}
	}
	bring_into_view(ui, n)
}

// The Tab stop after (or before) the focused node `f`, or `place` while
// nothing has the focus (0), wrapping around; not one in `leaving`. 0 when
// there is none. The focused node counts where it is even when it is not a
// tab stop (a radio the app chose another item of the group over), and Tab
// from it leaves its group, as from the group's tab stop.
@(private = "file")
tab_target :: proc(ui: ^UI, f: u32, place: Focus_Place, backwards: bool, leaving: u32 = 0) -> u32 {
	Walk :: struct {
		f, place, leaving: u32,
		past:              bool,
		order:             [dynamic]u32,
		at:                int, // how many come before `place`, -1: not met
	}
	walk :: proc(ui: ^UI, i: u32, w: ^Walk) {
		if ui.nodes[i].style.display == .None || i == w.leaving {
			if w.at < 0 && w.place != 0 && is_ancestor_or_self(ui, i, w.place) do w.at = len(w.order)
			return
		}
		if i == w.place && !w.past do w.at = len(w.order)
		if focusable(ui, i) && (is_tab_stop(ui, i) || i == w.f) do append(&w.order, i)
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do walk(ui, c, w)
		if i == w.place && w.past do w.at = len(w.order)
	}
	w := Walk{f = f, place = f if f != 0 else live(ui, place.node), past = f == 0 && place.past, leaving = leaving, at = -1}
	w.order.allocator = context.temp_allocator
	walk(ui, ui.root, &w)
	if f != 0 && !is_tab_stop(ui, f) {
		// The group's own tab stop is not a step away from inside it.
		if g := choice_group(ui, f); g != 0 {
			kept := 0
			at := w.at
			for n, k in w.order {
				if n != f && choice_group(ui, n) == g {
					if k < at do w.at -= 1
					continue
				}
				w.order[kept] = n
				kept += 1
			}
			resize(&w.order, kept)
		}
	}
	count := len(w.order)
	if count == 0 do return 0
	if backwards do return w.order[(max(w.at, 0) + count - 1) % count]
	next := max(w.at, 0)
	if next < count && w.at >= 0 && w.order[next] == w.place do next += 1 // on from it, not to it
	return w.order[next % count]
}

package skald

// Keyboard focus. Enabled, visible buttons, clickable boxes and inputs can
// take focus; Tab and Shift+Tab move through them in tree order, wrapping
// around (menu items are no Tab stops: arrows move through a menu). Focus
// from the keyboard (Tab, `focus`) matches :focus-visible; a mouse click
// focuses a button without it. A focused input always matches
// :focus-visible, as in browsers. Each move raises a Blur event for the node
// that had focus and a Focus event for the one that takes it. An app takes
// a node out of the Tab order with `set_tab_stop` (roving focus in a
// toolbar, tree or grid: Tab reaches one item, arrows the rest).

// Gives `node` keyboard focus. Returns false when it cannot take focus (not a
// button, clickable box or input, disabled, or hidden), or when the update
// before removed it (a refreshed list's row).
focus :: proc(ui: ^UI, node: Node, loc := #caller_location) -> bool {
	i := index_of(ui, node, loc)
	update(ui)
	if !is_valid(ui, node) || !focusable(ui, i) do return false
	set_focus(ui, i, true)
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
	ui.pressed_last = {}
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
	set_focus(ui, 0, false)
	return true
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
	ui.pressed_last = {}
	ui.menu_aim = {} // whatever moved it is newer than the pointer resting there
	if d := live(ui, ui.open_dropdown); d != 0 && i != d do close_dropdown(ui) // focus left it
	old := live(ui, ui.focused)
	if old != 0 {
		ui.nodes[old].flags -= {.Focus, .Focus_Visible}
		list_blurred(ui, old)
	}
	end_preedit(ui)
	if i != 0 && is_editor(ui, i) && live(ui, ui.typing.para) != i do typing_clear(ui) // a toolbar's style waits for its paragraph
	ui.compose_field = {} // a composition still going on commits nowhere
	ui.last_edit = .None
	if i != 0 && is_editor(ui, i) do history_make(ui, i)
	ui.caret_goal = -1 // the remembered column belonged to the old field
	// (Kept from control to control: a field's selection is theirs to work on.)
	if i == 0 || is_editor(ui, i) do ui.left_field = {}
	else if old != 0 && is_editor(ui, old) do ui.left_field = handle(ui, old)
	ui.focused = handle(ui, i)
	if i != 0 {
		ui.nodes[i].flags += {.Focus}
		if visible || is_editor(ui, i) do ui.nodes[i].flags += {.Focus_Visible}
	}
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
// Tabbing into an input selects its whole value, as browsers do. The
// focused node counts where it is even when it is not a tab stop (a radio
// the app chose another item of the group over), and Tab from it leaves
// its group, as from the group's tab stop.
@(private)
focus_step :: proc(ui: ^UI, backwards: bool) {
	update(ui)
	order := make([dynamic]u32, context.temp_allocator)
	f := live(ui, ui.focused)
	collect :: proc(ui: ^UI, i, f: u32, out: ^[dynamic]u32) {
		if ui.nodes[i].style.display == .None do return
		if focusable(ui, i) && (is_tab_stop(ui, i) || i == f) do append(out, i)
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do collect(ui, c, f, out)
	}
	collect(ui, ui.root, f, &order)
	if len(order) == 0 do return
	if f != 0 && !is_tab_stop(ui, f) {
		// The group's own tab stop is not a step away from inside it.
		if g := choice_group(ui, f); g != 0 {
			kept := 0
			for n in order do if n == f || choice_group(ui, n) != g {
				order[kept] = n
				kept += 1
			}
			resize(&order, kept)
		}
	}

	at := -1
	for n, k in order {
		if n == f {
			at = k
			break
		}
	}
	next: int
	switch {
	case at < 0 && backwards: next = len(order) - 1
	case at < 0:              next = 0
	case backwards:           next = (at + len(order) - 1) % len(order)
	case:                     next = (at + 1) % len(order)
	}
	n := order[next]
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

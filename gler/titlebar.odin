package gler

// The window's title bar, drawn by Gler like the rest of the UI (as Tern
// does): the window is borderless and the bar is ordinary nodes at the top of
// the tree, styled by CSS and visible to agents. SDL's hit test hands drags on
// the bar and on the window edges to the compositor, so moving and resizing
// stay native. Only windows get one; headless and command runs have no bar.

Titlebar :: enum u8 {
	Gler,  // borderless window with Gler's bar (default)
	System, // the platform's decorations (on Wayland without server-side decorations: libdecor's Cairo frame)
	None,   // borderless, no bar (tiling window managers, and apps with a bar of their own: set_window_handle); edges still resize
}

// Actions of the bar's buttons: handled by Gler, never reach the app.
@(private)
Window_Button :: enum u8 {
	Minimize,
	Maximize,
	Close,
}

@(private)
RESIZE_EDGE :: 6 // px at the window's edges that resize it (borderless windows)

@(private)
titlebar_build :: proc(ui: ^UI) {
	// The buttons show glyphs; assistive technology reads what they do.
	bar := [?]Desc {
		text(window_title(ui)),
		button("\u2212", Window_Button.Minimize, label = "Minimize"),
		button("\u25a1", Window_Button.Maximize, label = "Maximize"),
		button("\u00d7", Window_Button.Close, label = "Close"),
	}
	ids := [?]string{"window-title", "window-minimize", "window-maximize", "window-close"}
	// A window of fixed size cannot be maximized: no button for it.
	if ui.config.fixed_size {
		bar[2] = bar[3]
		ids[2] = ids[3]
	}
	// The ids are reserved (reserved_id): build refuses them, so they are
	// given once the bar is built.
	t := build(ui, ui.root, row(children = bar[:3] if ui.config.fixed_size else bar[:]))
	ui.titlebar = handle(ui, t)
	set_node_id(ui, t, "titlebar")
	k := 0
	for c := ui.nodes[t].first_child; c != 0; c = ui.nodes[c].next_sibling {
		set_node_id(ui, c, ids[k])
		k += 1
	}
}

// Node `i` is Gler's own and not the app's: in the bar, or in the menu a held
// finger opens (touch_hold.odin). Pressing it leaves focus and selections as
// they are, a dialog does not cover it, and it is not recorded.
@(private)
in_chrome :: proc(ui: ^UI, i: u32) -> bool {
	m := live(ui, ui.scroll_input.edit_menu)
	return in_titlebar(ui, i) || (m != 0 && is_ancestor_or_self(ui, m, i))
}

@(private)
in_titlebar :: proc(ui: ^UI, i: u32) -> bool {
	t := live(ui, ui.titlebar)
	return t != 0 && is_ancestor_or_self(ui, t, i)
}

@(private)
window_button :: proc(ui: ^UI, b: Window_Button) {
	switch b {
	case .Close:
		close_request(ui)
	case .Minimize:
		window_minimize(ui)
	case .Maximize:
		set_window_maximized(ui, !ui.window.maximized)
	}
}

// Makes a press on `node` move the window, as one on Gler's title bar does: for
// an app whose own top row is its bar (`Config.titlebar` .None), with buttons
// that call `minimize_window`, `set_window_maximized` and `ask_to_close`. What
// is in the node moves it too, but for controls and what tracks the pointer or
// can be dragged: they keep their presses. The system has the pointer from the
// press on: the node gets no events and its text cannot be selected. While a
// menu, popover or dropdown is open a press there closes it, as elsewhere. Under
// an open dialog the node still moves the window, as Gler's bar does; the
// controls in it are covered like the rest. In a browser, on a phone and
// without a window it does nothing.
set_window_handle :: proc(ui: ^UI, node: Node, on := true, loc := #caller_location) {
	i := index_of(ui, node, loc)
	if !on && !node_ext(ui, i).moves_window do return
	make_ext(ui, i).moves_window = on
	if on do ui.window_handles = true
}

// Whether a press at `pos` is one that moves the window.
// Internal: may change in any release.
moves_window_at :: proc(ui: ^UI, pos: [2]f32) -> bool {
	hit := hit_test(ui, pos)
	if hit == 0 do return false
	if in_titlebar(ui, hit) do return ui.nodes[hit].kind != .Button
	if !ui.window_handles || live(ui, ui.open_dropdown) != 0 || len(ui.popovers) > 0 do return false
	// (What a dialog covers, not the dialog the press would go to: the bar is the window's.)
	if hit == top_modal(ui) do hit = event_node(ui, hit_tree(ui, pos))
	for n := hit; n != 0; n = ui.nodes[n].parent {
		if node_ext(ui, n).moves_window do return true
		if is_operable(ui, n) || ui.nodes[n].bits & {.Draggable, .Tracks_Pointer} != {} do return false
	}
	return false
}

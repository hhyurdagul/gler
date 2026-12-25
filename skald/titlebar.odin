package skald

// The window's title bar, drawn by Skald like the rest of the UI (as Tern
// does): the window is borderless and the bar is ordinary nodes at the top of
// the tree, styled by CSS and visible to agents. SDL's hit test hands drags on
// the bar and on the window edges to the compositor, so moving and resizing
// stay native. Only windows get one; headless and command runs have no bar.

Titlebar :: enum u8 {
	Skald,  // borderless window with Skald's bar (default)
	System, // the platform's decorations (on Wayland without server-side decorations: libdecor's Cairo frame)
	None,   // borderless, no bar (tiling window managers); edges still resize
}

// Actions of the bar's buttons: handled by Skald, never reach the app.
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

// Node `i` is Skald's own and not the app's: in the bar, or in the menu a held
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

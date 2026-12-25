package skald

// A finger held still on a touch screen. On text it selects the word there, more
// words while it moves on, and when it lifts a small menu offers what to do
// with them (a phone has no Ctrl+C); on anything else it is the right button (a
// Context_Menu event).

@(private)
HOLD_MS :: 500

// What the menu's items do, handled by Skald as the title bar's buttons are.
@(private)
Edit_Action :: enum u8 {
	Cut,
	Copy,
	Paste,
	Select_All,
}

@(private)
Hold :: enum u8 {
	No,
	Text,    // selects by words: the left button, pressed twice
	Pressed, // was the right button: the rest of this finger does nothing
}

// Clock ms until the finger that is down counts as held; -1 for none that may.
@(private)
hold_left_ms :: proc(ui: ^UI) -> i64 {
	t := &ui.scroll_input
	if !t.touching || t.scrolling || t.pressing || t.held != .No do return -1
	return max(t.down_ms + HOLD_MS - clock_ms(ui), 0)
}

@(private)
hold_tick :: proc(ui: ^UI) {
	t := &ui.scroll_input
	if m := live(ui, t.edit_menu); m == 0 || popover_index(ui, m) < 0 {
		if m != 0 do drop_subtree(ui, m)
		t.edit_menu = {}
	}
	if hold_left_ms(ui) != 0 do return
	hit := hit_test(ui, t.start)
	target := event_target(ui, hit)
	owner := text_owner(ui, hit)
	if target != 0 && is_editor(ui, target) || owner != 0 && selectable(ui, owner) && clickable_box_of(ui, hit) == 0 && !focusable(ui, target) {
		t.held = .Text
		pointer_down(ui, t.start, 2)
		return
	}
	t.held = .Pressed
	pointer_down(ui, t.start, 1, .Right)
	pointer_up(ui, t.start, .Right)
}

// The held finger lifted at `pos`.
@(private)
hold_up :: proc(ui: ^UI, pos: [2]f32) {
	if ui.scroll_input.held != .Text do return
	pointer_up(ui, pos)
	edit_menu_open(ui, pos)
}

@(private)
edit_menu_open :: proc(ui: ^UI, pos: [2]f32) {
	update(ui)
	if m := live(ui, ui.scroll_input.edit_menu); m != 0 do drop_subtree(ui, m)
	items := make([dynamic]Desc, context.temp_allocator)
	if f := live(ui, ui.focused); f != 0 && is_editor(ui, f) {
		o := field_opts(ui, f)
		some := ui.nodes[f].anchor != ui.nodes[f].caret && !o.password
		if some && !o.read_only do append(&items, menu_item("Cut", Edit_Action.Cut))
		if some do append(&items, menu_item("Copy", Edit_Action.Copy))
		if !o.read_only && clipboard(ui) != "" do append(&items, menu_item("Paste", Edit_Action.Paste))
		if n := len(content_text(ui, f)); n > 0 && abs(int(ui.nodes[f].anchor - ui.nodes[f].caret)) != n do append(&items, menu_item("Select all", Edit_Action.Select_All))
	} else if selected_text(ui) != "" {
		append(&items, menu_item("Copy", Edit_Action.Copy))
	}
	if len(items) == 0 do return
	m := build(ui, ui.root, menu(items[:], label = "Edit"))
	set_node_id(ui, m, "window-edit")
	ui.scroll_input.edit_menu = handle(ui, m)
	ABOVE :: 60 // px: over the line, where the finger does not hide it
	show_popover(ui, m, {}, Rect{clamp(pos.x - 40, 0, ui.size.x), max(pos.y - ABOVE, 0), 0, 0}, .Below, false)
}

@(private)
edit_menu_do :: proc(ui: ^UI, a: Edit_Action) {
	KEYS := [Edit_Action]Key{.Cut = .X, .Copy = .C, .Paste = .V, .Select_All = .A}
	key_down(ui, KEYS[a], {PRIMARY_MOD})
	if f := live(ui, ui.focused); a == .Select_All && f != 0 {
		r := ui.nodes[f].rect
		edit_menu_open(ui, {r.x + r.w / 2, r.y})
	}
}

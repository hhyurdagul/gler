package gler

// A finger held still on a touch screen. On text it selects the word there, more
// words while it moves on, and when it lifts a small menu offers what to do
// with them (a phone has no Ctrl+C); on anything else it is the right button (a
// Context_Menu event).

@(private)
HOLD_MS :: 500

// What the menu's items do, handled by Gler as the title bar's buttons are.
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
	if t.edit_menu != {} {
		// It goes with what it is about: typing, scrolling, another selection; and
		// moves with it (a phone's keyboard opens, content above grows).
		m := live(ui, t.edit_menu)
		k := popover_index(ui, m) if m != 0 else -1
		now, was := edit_target(ui), t.edit_target
		by := [2]f32{now.rect.x - was.rect.x, now.rect.y - was.rect.y}
		was.rect = now.rect
		if k < 0 || now != was {
			edit_menu_close(ui)
		} else if by != {} {
			at := &ui.popovers[k].at
			at.x, at.y = max(at.x + by.x, 1), at.y + by.y // (not {}: popover_anchor)
			t.edit_target = now
			ui.dirty += {.Layout, .Paint}
		}
	}
	if hold_left_ms(ui) != 0 do return
	hit := hit_test(ui, t.start)
	target := event_target(ui, hit)
	owner := text_owner(ui, hit)
	plain := owner != 0 && selectable(ui, owner) && clickable_box_of(ui, hit) == 0 && !focusable(ui, target) && draggable_of(ui, hit) == 0
	if plain || target != 0 && is_editor(ui, target) {
		t.held = .Text
		pointer_down(ui, t.start, clicks = 2)
		// (Recorded as the selection it makes.)
		when GLER_TOOLING do if r := live_recording(ui); r != nil do r.dragged = true
		return
	}
	t.held = .Pressed
	pointer_down(ui, t.start, .Right)
	pointer_up(ui, t.start, .Right)
}

// The held finger lifted at `pos`.
@(private)
hold_up :: proc(ui: ^UI, pos: [2]f32) {
	if ui.scroll_input.held != .Text do return
	pointer_up(ui, pos)
	edit_menu_open(ui, pos)
}

// What the menu is about: the field or text, what is selected in it, and where
// it is.
@(private)
Edit_Target :: struct {
	node:          Node,
	anchor, caret: i32,
	rect:          Rect,
	scroll:        [2]f32,
}

@(private)
edit_target :: proc(ui: ^UI) -> Edit_Target {
	n := live(ui, ui.focused)
	if n == 0 || !is_editor(ui, n) do n = live(ui, ui.selected)
	if n == 0 do return {}
	return {handle(ui, n), ui.nodes[n].anchor, ui.nodes[n].caret, ui.nodes[n].rect, ui.nodes[n].scroll}
}

@(private)
edit_menu_close :: proc(ui: ^UI) {
	m := live(ui, ui.scroll_input.edit_menu)
	ui.scroll_input.edit_menu = {}
	if m == 0 do return
	if k := popover_index(ui, m); k >= 0 do close_popovers(ui, k, false, false)
	drop_subtree(ui, m)
}

@(private)
edit_menu_open :: proc(ui: ^UI, pos: [2]f32) {
	update(ui)
	edit_menu_close(ui)
	about := edit_target(ui)
	items := make([dynamic]Desc, context.temp_allocator)
	if f := live(ui, about.node); f != 0 && is_editor(ui, f) {
		o := field_opts(ui, f)
		some := about.anchor != about.caret && !o.password
		if some && !o.read_only do append(&items, menu_item("Cut", Edit_Action.Cut))
		if some do append(&items, menu_item("Copy", Edit_Action.Copy))
		if !o.read_only && clipboard(ui) != "" do append(&items, menu_item("Paste", Edit_Action.Paste))
		if n := len(content_text(ui, f)); n > 0 && abs(int(about.anchor - about.caret)) != n do append(&items, menu_item("Select all", Edit_Action.Select_All))
	} else if selected_text(ui) != "" {
		append(&items, menu_item("Copy", Edit_Action.Copy))
	}
	if len(items) == 0 do return
	m := build(ui, ui.root, menu(items[:], label = "Edit"))
	set_node_id(ui, m, "window-edit")
	ui.scroll_input.edit_menu, ui.scroll_input.edit_target = handle(ui, m), about
	ABOVE :: 60 // px: over the line, where the finger does not hide it
	// (Anchored to the field: a popover that holds it stays open.)
	show_popover(ui, m, about.node, Rect{clamp(pos.x - 40, 1, max(ui.size.x, 1)), max(pos.y - ABOVE, 0), 0, 0}, .Below, false)
}

@(private)
edit_menu_do :: proc(ui: ^UI, a: Edit_Action) {
	KEYS := [Edit_Action]Key{.Cut = .X, .Copy = .C, .Paste = .V, .Select_All = .A}
	edit_menu_close(ui)
	key_down(ui, KEYS[a], {PRIMARY_MOD})
	if f := live(ui, ui.focused); a == .Select_All && f != 0 {
		r := ui.nodes[f].rect
		edit_menu_open(ui, {r.x + r.w / 2, r.y})
	}
}

package gler

// A finger held still on a touch screen. On text it selects the word there, more
// words while it moves on, and when it lifts a small menu offers what to do
// with them (a phone has no Ctrl+C); on anything else it is the right button (a
// Context_Menu event). On the desktop a right press on a field opens the same
// menu, unless the app has one of its own (edit_menu_due).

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
	t.by_finger = true
	defer t.by_finger = false
	hit := hit_test(ui, t.start)
	target := event_target(ui, hit)
	owner := text_owner(ui, hit)
	// (What tracks the pointer has the left button's presses: a finger that scrolls over it and stays is the right one.)
	plain := owner != 0 && selectable(ui, owner) && clickable_box_of(ui, hit) == 0 && !focusable(ui, target) && draggable_of(ui, hit) == 0 && tracker_of(ui, hit) == 0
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
	last:          Node, // the part of a document that the selection runs on to, `caret` being in it ({}: it is within `node`)
	anchor, caret: i32,
	rect:          Rect,
	scroll:        [2]f32,
}

@(private)
edit_target :: proc(ui: ^UI) -> Edit_Target {
	n := live(ui, ui.focused)
	if m := live(ui, ui.scroll_input.edit_menu); m != 0 && is_ancestor_or_self(ui, m, n) do n = live(ui, ui.left_field) // (opened with a key: the focus is in it)
	if n == 0 || !is_editor(ui, n) do n = live(ui, ui.selected)
	if n == 0 do return {}
	last: Node
	caret := ui.nodes[n].caret
	if first, j := document_spread(ui); j != 0 && n == first do last, caret = handle(ui, j), ui.nodes[j].caret
	return {handle(ui, n), last, ui.nodes[n].anchor, caret, ui.nodes[n].rect, ui.nodes[n].scroll}
}

@(private)
edit_menu_close :: proc(ui: ^UI) {
	m := live(ui, ui.scroll_input.edit_menu)
	ui.scroll_input.edit_menu = {}
	if m == 0 do return
	if k := popover_index(ui, m); k >= 0 do close_popovers(ui, k, true, false)
	drop_subtree(ui, m)
}

// A Context_Menu event of a field the app has not answered yet, or the Select All of a
// finger's menu that is the app's (set_document_part).
@(private)
Edit_Ask :: struct {
	field:   Node, // {}: none
	pos:     [2]f32,
	by:      Edit_Menu_By, // .Key: the focus goes into the menu
	popover: Node, // the last popover then open, and the dialogs: the app that opened another answered
	dialogs: int,
}

// In a browser a page cannot read the clipboard to paste it, and a phone's
// finger opens the menu itself.
@(private = "file")
EDIT_MENU_ON_PRESS :: ODIN_OS != .JS && !MOBILE

// The user asks for a menu on node `i` (the Context_Menu event just raised).
@(private)
edit_menu_ask :: proc(ui: ^UI, i: u32, pos: [2]f32, key := false) {
	f := live(ui, ui.focused)
	if !EDIT_MENU_ON_PRESS || !is_editor(ui, i) || i != f && !in_document_selection(ui, i) do return
	edit_menu_wait(ui, f, pos, .Key if key else .Mouse)
}

@(private = "file")
edit_menu_wait :: proc(ui: ^UI, field: u32, pos: [2]f32, by: Edit_Menu_By) {
	ui.scroll_input.edit_ask = {handle(ui, field), pos, by, ui.popovers[len(ui.popovers) - 1].node if len(ui.popovers) > 0 else {}, len(ui.modals)}
}

// The app handled a field's Context_Menu event: when it opened no popover,
// menu or dialog for it, and did not say that it needs none
// (refuse_edit_menu), Gler's menu opens (Cut, Copy, Paste, Select all).
@(private)
edit_menu_due :: proc(ui: ^UI) {
	ask := ui.scroll_input.edit_ask
	if ask.field == {} do return
	for ev in ui.events do if ev.kind == .Context_Menu || ev.kind == .Key do return // not handled yet
	ui.scroll_input.edit_ask = {}
	top := ui.popovers[len(ui.popovers) - 1].node if len(ui.popovers) > 0 else Node{}
	if top != ask.popover || len(ui.modals) != ask.dialogs do return
	if ask.by == .Finger { // (the app may have selected from another part)
		if focused_input(ui) != 0 do edit_menu_open(ui, ask.pos)
		return
	}
	if live(ui, ask.field) == 0 || ask.field != ui.focused do return
	edit_menu_open(ui, ask.pos, ask.by)
}

// Keeps Gler's own menu (Cut, Copy, Paste, Select all) from opening for a field's
// Context_Menu event: the app's answer to it, given while it handles the batch
// the event is in, when it shows something else than a popover, menu or dialog
// of its own (those say it by opening), or nothing.
refuse_edit_menu :: proc(ui: ^UI) {
	ui.scroll_input.edit_ask = {}
}

// What opened the menu.
@(private)
Edit_Menu_By :: enum u8 {
	Finger,
	Mouse,
	Key,
}

@(private)
edit_menu_open :: proc(ui: ^UI, pos: [2]f32, by := Edit_Menu_By.Finger) {
	update(ui)
	edit_menu_close(ui)
	about := edit_target(ui)
	items := make([dynamic]Desc, context.temp_allocator)
	if f := live(ui, about.node); f != 0 && is_editor(ui, f) {
		o := field_opts(ui, f)
		some := about.last != {} || about.anchor != about.caret && !o.password
		if some && !o.read_only do append(&items, menu_item("Cut", Edit_Action.Cut))
		if some do append(&items, menu_item("Copy", Edit_Action.Copy))
		if !o.read_only && clipboard(ui) != "" do append(&items, menu_item("Paste", Edit_Action.Paste))
		// (All of a part is not all of its document.)
		if n := len(content_text(ui, f)); o.document != {} || n > 0 && abs(int(about.anchor - about.caret)) != n do append(&items, menu_item("Select all", Edit_Action.Select_All))
	} else if selected_text(ui) != "" {
		append(&items, menu_item("Copy", Edit_Action.Copy))
	}
	if len(items) == 0 do return
	m := build(ui, ui.root, menu(items[:], class = "touch" if by == .Finger else "", label = "Edit"))
	set_node_id(ui, m, "window-edit")
	ui.scroll_input.edit_menu, ui.scroll_input.edit_target = handle(ui, m), about
	ABOVE :: 60 // px: over the line, where the finger does not hide it
	at := Rect{clamp(pos.x - 40, 1, max(ui.size.x, 1)), max(pos.y - ABOVE, 0), 0, 0} if by == .Finger else Rect{max(pos.x, 1), pos.y, 0, 0}
	// (Anchored to the field: a popover that holds it stays open.)
	show_popover(ui, m, about.node, at, .Below, by == .Key)
}

@(private)
edit_menu_do :: proc(ui: ^UI, a: Edit_Action) {
	KEYS := [Edit_Action]Key{.Cut = .X, .Copy = .C, .Paste = .V, .Select_All = .A}
	m := live(ui, ui.scroll_input.edit_menu)
	again := a == .Select_All && m != 0 && len(ui.nodes[m].classes) > 0 // a finger's: what to do with all of it
	edit_menu_close(ui)
	key_down(ui, KEYS[a], {PRIMARY_MOD})
	if f := live(ui, ui.focused); again && f != 0 {
		r := ui.nodes[f].rect
		at := [2]f32{r.x + r.w / 2, r.y}
		if n := len(ui.events); n > 0 && ui.events[n - 1].kind == .Key do edit_menu_wait(ui, f, at, .Finger)
		else do edit_menu_open(ui, at)
	}
}

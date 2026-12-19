package skald

import "base:intrinsics"
import raster "raster"

Event_Kind :: enum u8 {
	Action, // a button with an action was clicked (or pressed with Enter/Space)
	Key,    // a key press nothing in the UI used: shortcuts; `node` is the focused node or the root
	Change, // the user changed an input's value; read it with `get_text(ui, ev.node)`
	Submit, // Enter in an input
	Close,  // the user closed a dialog (Escape), or a popover or menu (Escape, a press outside it, focus leaving it); `node` is it
	Fill,   // a virtual list built row `index`: `node` is the empty row, add its content (stale if the app's own calls earlier in the same batch removed the row: check `valid`)
}

Event :: struct {
	kind:   Event_Kind,
	node:   Node,
	action: Action, // Action events
	key:    Key,    // Key events; Action events from the keyboard: Enter or Space (.None for a click or a timer)
	mods:   Mods,   // Key events
	index:  int,    // Fill events: the row's index
	timer:  Timer,  // Action events from a timer: which one (`every`/`after` return it); 0 otherwise
}

// Decodes an action event as enum `T`: `msg := sk.action(ev, Msg) or_continue`.
action :: proc(ev: Event, $T: typeid) -> (T, bool) where intrinsics.type_is_enum(T) {
	if ev.kind != .Action || ev.action.type != T do return {}, false
	return T(ev.action.value), true
}

Click_Result :: enum u8 {
	Clicked,
	Disabled, // the click landed but the target is disabled: no event
	Hidden,   // the node has no visible box
	Covered,  // another node is on top of the node's center
}

CLICK_RESULT_NAMES := [Click_Result]string {
	.Clicked  = "clicked",
	.Disabled = "disabled",
	.Hidden   = "hidden",
	.Covered  = "covered",
}

pointer_move :: proc(ui: ^UI, pos: [2]f32) {
	record_motion(ui, pos)
	update(ui)
	ui.pointer = pos
	set_state_chain(ui, .Hover, hit_test(ui, pos))
	switch {
	case ui.resizing.node != 0:
		resize_drag(ui, pos)
	case ui.scroll_drag.node != 0:
		scrollbar_drag(ui, pos)
	case ui.sliding != 0:
		slide_to(ui, ui.sliding, slider_value_at(ui, ui.sliding, to_local(ui, ui.sliding, pos).x - ui.slide_grab))
	case ui.selecting != 0:
		select_drag(ui, ui.selecting, pos)
		autoscroll_selection(ui, ui.selecting, pos)
	}
}

// Presses the button at `pos`. `clicks` counts rapid presses at the same spot
// (2 = double click): in an input or text node they select a word, 3 all of
// its text. Pressing a button, clickable box (or anything inside one) or
// input focuses it; pressing anything else removes focus. Pressing a
// selectable text node starts a text selection; pressing anywhere else drops
// it.
pointer_down :: proc(ui: ^UI, pos: [2]f32, clicks := 1) {
	record_press(ui, pos)
	pointer_move(ui, pos)
	dismiss_tooltip(ui)
	// A scrollbar takes the press: focus, selections and the pressed node stay.
	if scrollbar_press(ui, pos) do return
	// So does a resizer.
	if resize_press(ui, pos) do return
	target := hit_test(ui, pos)
	ui.pressed = target
	set_state_chain(ui, .Active, target)
	// A press outside an open dropdown closes it; one in its popup keeps the
	// focus on the dropdown (the option acts on release).
	if ui.open_dropdown != 0 && !is_ancestor_or_self(ui, ui.open_dropdown, target) do close_dropdown(ui)
	// So does one outside an open popover or menu, and outside its anchor
	// (whose button may close it on release).
	if len(ui.popovers) > 0 do close_popovers_outside(ui, target, true)
	if in_titlebar(ui, target) || in_popup(ui, target) do return // window chrome: focus and selections stay
	// In an open menu, a press on what takes no focus (a separator, its
	// padding, a disabled item) leaves focus on its item.
	if open_menu_of(ui, target) != 0 && !focusable(ui, target) do return
	owner := text_owner(ui, target) // a span selects in its paragraph
	if owner != ui.selected do clear_text_selection(ui)
	switch box := clickable_box_of(ui, target); {
	case target != 0 && focusable(ui, target):
		set_focus(ui, target, false)
		if is_field(ui.nodes[target].kind) {
			select_at(ui, target, pos, clicks)
			ui.selecting = target
		}
		if ui.nodes[target].kind == .Slider do slider_press(ui, target, to_local(ui, target, pos).x)
	case box != 0:
		// Inside a clickable box: the box takes the press as a button does
		// (no text selection).
		if focusable(ui, box) {
			set_focus(ui, box, false)
		} else {
			blur(ui)
		}
	case owner != 0 && selectable(ui, owner):
		blur(ui)
		ui.selected = owner
		select_at(ui, owner, pos, clicks)
		ui.selecting = owner
	case:
		blur(ui)
	}
}

pointer_up :: proc(ui: ^UI, pos: [2]f32) {
	record_release(ui, pos)
	if ui.resizing.node != 0 {
		resize_drag(ui, pos)
		ui.resizing = {}
		pointer_move(ui, pos)
		return
	}
	if ui.scroll_drag.node != 0 {
		ui.scroll_drag = {}
		ui.dirty += {.Paint}
		pointer_move(ui, pos)
		return
	}
	ui.selecting = 0 // the release itself does not move the caret (keeps double-click selections)
	ui.sliding = 0
	pointer_move(ui, pos)
	hit := hit_test(ui, pos)
	press := ui.pressed
	target := actionable(ui, hit)
	pressed := actionable(ui, press)
	ui.pressed = 0
	set_state_chain(ui, .Active, 0)
	if target != 0 && target == pressed && .Disabled not_in ui.nodes[target].flags {
		pressed_node := handle(ui, press)
		emit_action(ui, target)
		// Choosing a dropdown's option removes its popup, and the node with it.
		if !valid(ui, pressed_node) do return
	}
	// A checkbox or toggle flips when pressed and released on it.
	if press != 0 && press == hit && is_checkable(ui.nodes[press].kind) do toggle_checked(ui, press)
	// A radio or tab is chosen when pressed and released on it.
	if press != 0 && press == hit {
		if g := choice_group(ui, press); g != 0 do choose_choice(ui, g, item_index(ui, press))
	}
	// A dropdown opens (or closes) when pressed and released on it.
	if press != 0 && press == hit && ui.nodes[press].kind == .Dropdown {
		if ui.open_dropdown == press {
			close_dropdown(ui)
		} else {
			open_dropdown(ui, press)
		}
	}
	// A menu item with a submenu opens it.
	if press != 0 && press == hit && ui.nodes[press].kind == .Menu_Item && .Disabled not_in ui.nodes[press].flags do menu_item_clicked(ui, press)
}

// Ends the press that is down without a release: the platform took the
// pointer away (a browser's pointercancel or lost capture, the window losing
// focus) and that is no confirmation of the press, so nothing acts (no
// Action, no checkbox flips, no dropdown opens). What a drag already did
// stays (a slider's value, a resize, a scroll, a selection); the drag ends.
pointer_cancel :: proc(ui: ^UI) {
	record_cancel(ui)
	ui.resizing = {}
	if ui.scroll_drag.node != 0 {
		ui.scroll_drag = {}
		ui.dirty += {.Paint}
	}
	ui.selecting = 0
	ui.sliding = 0
	ui.pressed = 0
	set_state_chain(ui, .Active, 0)
}

// A key press from the keyboard or the `key` command. The focused input uses
// editing keys, Tab and Shift+Tab move focus, Enter and Space press the
// focused button or clickable box; any other key becomes a Key event for the
// app.
key_down :: proc(ui: ^UI, key: Key, mods: Mods = {}) {
	update(ui)
	ui.altgr = false
	record_key(ui, key, mods)
	shown := ui.tooltip != 0
	dismiss_tooltip(ui)
	if shown && key == .Escape && mods == {} do return // Escape hid it: nothing else (WCAG 1.4.13)
	f := ui.focused
	if f != 0 && focused_input(ui) == f && edit_key(ui, f, key, mods) do return
	if key == .C && mods == {PRIMARY_MOD} && selected_text(ui) != "" {
		clipboard_set(ui, selected_text(ui))
		return
	}
	if f != 0 && ui.nodes[f].kind == .Dropdown && dropdown_key(ui, f, key, mods) do return
	if f != 0 && ui.nodes[f].kind == .Slider && slider_key(ui, f, key, mods) do return
	if f != 0 && choice_group(ui, f) != 0 && choice_key(ui, f, key, mods) do return
	if f != 0 && len(ui.popovers) > 0 && menu_key(ui, f, key, mods) do return
	if key == .Escape && mods == {} && dismiss_top_popover(ui) do return
	if key == .Escape && mods == {} && dismiss_top_modal(ui) do return
	if key == .Tab && mods - {.Shift} == {} {
		focus_step(ui, .Shift in mods)
		return
	}
	if f != 0 && is_checkable(ui.nodes[f].kind) && mods == {} && key == .Space {
		toggle_checked(ui, f)
		return
	}
	if f != 0 && acts_as_button(ui, f) && mods == {} && (key == .Enter || key == .Space) {
		if .Disabled not_in ui.nodes[f].flags && ui.nodes[f].action.type != nil do emit_action(ui, f, key)
		return
	}
	if f != 0 && ui.nodes[f].kind == .Link && mods == {} && key == .Enter {
		if .Disabled not_in ui.nodes[f].flags do emit_action(ui, f, key)
		return
	}
	if (key == .Page_Up || key == .Page_Down) && mods == {} && scroll_page(ui, key == .Page_Down) do return
	append(&ui.events, Event{kind = .Key, node = handle(ui, f if f != 0 else ui.root), key = key, mods = mods})
	ui.altgr = f != 0 && focused_input(ui) == f && may_be_altgr(key, mods)
}

// Text typed right after a printable key pressed with Ctrl+Alt into a field
// (may_be_altgr) is that key's: AltGr typed it. Its Key event is no
// shortcut for the app, and a recording keeps the text alone.
@(private)
take_back_altgr :: proc(ui: ^UI) {
	if !ui.altgr do return
	ui.altgr = false
	// Only key_down adds Key events, and it starts over: the last is the key's.
	for k := len(ui.events) - 1; k >= 0; k -= 1 {
		if ui.events[k].kind != .Key do continue
		ordered_remove(&ui.events, k)
		break
	}
	record_take_back_key(ui)
}

// A button's (or clickable box's) action: an Action event for the app
// (`key`: the key that pressed it, .None for a click), except the title
// bar's buttons, which Skald handles itself.
@(private)
emit_action :: proc(ui: ^UI, i: u32, key := Key.None) {
	a := ui.nodes[i].action
	if a.type == Dropdown_Choice {
		// An option of the open popup: its dropdown is the popup's parent.
		choose_option(ui, ui.nodes[ui.nodes[i].parent].parent, int(a.value))
		return
	}
	if a.type == Window_Button {
		window_button(ui, Window_Button(a.value))
		return
	}
	if ui.nodes[i].kind == .Menu_Item do menu_chosen(ui, i)
	append(&ui.events, Event{kind = .Action, node = handle(ui, i), action = a, key = key})
}

// Clicks the center of `node` the way a mouse would: scroll it into view if
// a scroll container hides it, then move, press, release at the center of its
// visible part (a span's: of its first box that shows). A node the update
// before the click removes (a refreshed list's row) is `.Hidden`: its slot
// may hold another node by then, which the click must not reach.
click :: proc(ui: ^UI, node: Node, loc := #caller_location) -> Click_Result {
	i := index_of(ui, node, loc)
	update(ui)
	if !valid(ui, node) do return .Hidden
	r := ui.nodes[i].rect
	if r.w <= 0 || r.h <= 0 || hidden(ui, i) do return .Hidden
	scroll_into_view(ui, i)
	if !valid(ui, node) do return .Hidden
	center, shown := aim_point(ui, i)
	if !shown do return .Hidden // outside the window
	if !is_ancestor_or_self(ui, i, hit_test(ui, center)) do return .Covered
	if _, _, _, on_bar := scrollbar_at(ui, center); on_bar do return .Covered
	// Pressing can remove the node (an option of a dropdown's popup): ask
	// before.
	target := actionable(ui, i)
	disabled := .Disabled in ui.nodes[i].flags || (target != 0 && .Disabled in ui.nodes[target].flags)
	pointer_down(ui, center)
	pointer_up(ui, center)
	return .Disabled if disabled else .Clicked
}

// Where on the screen (window px) a click on node `i` lands: the center of
// its visible part, through its transforms. A transform can move the node
// into the window from where layout put it, so the window cuts the box only
// when nothing transforms it, and the point is then checked on the screen.
// False when no part of it is in the window. `click`, `hover` and what the
// tree and `check` say is clipped all go by it.
@(private)
aim_point :: proc(ui: ^UI, i: u32) -> (center: [2]f32, ok: bool) {
	window := Rect{0, 0, ui.size.x, ui.size.y}
	v := aim_rect(ui, i)
	if full_xf(ui, i, 1) == raster.IDENTITY do v = intersect(v, window)
	if v.w <= 0 || v.h <= 0 do return
	center = to_screen(ui, i, {v.x + v.w / 2, v.y + v.h / 2})
	return center, inside(window, center)
}

// Node `i`'s box in its layout space cut by its clipping ancestors (see
// clip_parent), not by the window: transforms may still bring it in.
@(private)
clipped_rect :: proc(ui: ^UI, i: u32) -> Rect {
	return clip_by_ancestors(ui, i, ui.nodes[i].rect)
}

// Rect `r` of node `i` cut by `i`'s clipping ancestors.
@(private = "file")
clip_by_ancestors :: proc(ui: ^UI, i: u32, r: Rect) -> Rect {
	r := r
	for a := clip_parent(ui, i); a != 0; a = clip_parent(ui, a) {
		if clips(ui, a) do r = intersect(r, padding_box(ui, a))
	}
	return r
}

// What a click on node `i` aims at the center of: its clipped_rect, or a
// span's first box that shows (a wrapped span's bounds hold other text).
@(private)
aim_rect :: proc(ui: ^UI, i: u32) -> Rect {
	if !is_span(ui.nodes[i].kind) do return clipped_rect(ui, i)
	for b in span_boxes(ui, ui.nodes[i].parent) {
		if b.node != i do continue
		v := clip_by_ancestors(ui, i, b.rect)
		if v.w > 0 && v.h > 0 do return v
	}
	return {}
}

// The node drawn at window point `pos` (what a click there would press).
node_at :: proc(ui: ^UI, pos: [2]f32) -> (Node, bool) {
	update(ui)
	i := hit_test(ui, pos)
	if i == 0 do return {}, false
	return handle(ui, i), true
}

// Deepest visible node under `pos`, topmost first: layers (positioned boxes)
// from the top, then the flow (later siblings on top), then layers below it,
// then the window. 0 if outside the window. Content clipped away by a scroll
// container cannot be hit. While a dialog is open, everything outside it
// (except the title bar) hits the dialog: its backdrop covers the window.
@(private)
hit_test :: proc(ui: ^UI, pos: [2]f32) -> u32 {
	h := event_node(ui, hit_tree(ui, pos)) // generated content hits as its element
	if h != 0 && !reachable(ui, h) do return top_modal(ui)
	return h
}

@(private)
hit_tree :: proc(ui: ^UI, pos: [2]f32) -> u32 {
	if !inside(Rect{0, 0, ui.size.x, ui.size.y}, pos) do return 0
	// A root that is `display: none` shows nothing to hit (its subtree keeps
	// the boxes of its last layout: stale).
	if .Undisplayed in ui.nodes[ui.root].flags do return ui.root
	if h := hit_stack(ui, ui.root, pos, pos); h != 0 do return h
	return ui.root
}

@(private = "file")
inside :: proc(r: Rect, pos: [2]f32) -> bool {
	return pos.x >= r.x && pos.x < r.x + r.w && pos.y >= r.y && pos.y < r.y + r.h
}

// Stacking context `c` at window point `pos` (`p` in its parent's space),
// topmost first: its layers over its flow, its flow, its negative z-index
// layers, then its own box; nothing outside its clip-path.
@(private = "file")
hit_stack :: proc(ui: ^UI, c: u32, pos, p: [2]f32) -> u32 {
	q := p
	if is_transformed(ui, &ui.nodes[c].style) {
		inv, ok := raster.affine_invert(node_matrix(ui, c, 1))
		if !ok do return 0
		q = raster.affine_apply(inv, p.x, p.y)
	}
	if !clip_allows(ui, c, q) do return 0
	layers := scope_layers(ui, c)
	neg := negative_layers(ui, layers)
	for k := len(layers) - 1; k >= neg; k -= 1 {
		if h := hit_layer(ui, layers[k], pos); h != 0 do return h
	}
	if h := hit_children(ui, c, q); h != 0 do return h
	for k := neg - 1; k >= 0; k -= 1 {
		if h := hit_layer(ui, layers[k], pos); h != 0 do return h
	}
	if hits_self(ui, c, q) do return c
	return 0
}

// Layer `l` at window point `pos`: within its clip chain (the innermost
// rounded or rotated clip by its shape, as `hit_children` cuts the flow),
// through its ancestors' transforms.
@(private = "file")
hit_layer :: proc(ui: ^UI, l: u32, pos: [2]f32) -> u32 {
	if !inside(layer_clip(ui, l), pos) || ui.nodes[l].kind == .Tooltip do return 0 // the pointer passes through tooltips
	if a := layer_clip_shape(ui, l); a != 0 && !inside_rounded(padding_box(ui, a), padding_radii(ui, a), to_local(ui, a, pos)) do return 0
	p := pos
	if m := ancestor_xf(ui, l, 1); m != raster.IDENTITY {
		inv, ok := raster.affine_invert(m)
		if !ok do return 0
		p = raster.affine_apply(inv, pos.x, pos.y)
	}
	if creates_context(ui, l) do return hit_stack(ui, l, pos, p)
	return hit_node(ui, l, p)
}

// Node `i`'s flow children at `p` in `i`'s space: a clipping box hides them
// outside its (rounded) padding box. A long run of them in order along an
// axis (`row_index`) is searched by bisection for the ones whose ink spans
// `p` along it.
@(private = "file")
hit_children :: proc(ui: ^UI, i: u32, p: [2]f32) -> u32 {
	if clips(ui, i) && !inside_rounded(padding_box(ui, i), padding_radii(ui, i), p) do return 0
	if ui.nodes[i].kind == .Text && has_spans(ui, i) {
		// A paragraph: its spans are parts of its lines (span_at), its other
		// children boxes.
		for c := ui.nodes[i].last_child; c != 0; c = ui.nodes[c].prev_sibling {
			if is_span(ui.nodes[c].kind) || misses_ink(ui, c, p) || is_layer(ui, c) do continue
			if h := hit_node(ui, c, p); h != 0 do return h
		}
		return span_at(ui, i, p)
	}
	kids, axis, state := row_index(ui, i, 0)
	if state != .Ordered {
		n := 0
		for c := ui.nodes[i].last_child; c != 0; c = ui.nodes[c].prev_sibling {
			n += 1
			if !misses_ink(ui, c, p) && !is_layer(ui, c) { // layers are hit as layers
				if h := hit_node(ui, c, p); h != 0 do return h
			}
		}
		if state == .None && n >= ROW_INDEX_MIN do row_index_note(ui, i)
		return 0
	}
	// Past the last kid whose ink ends at or before `p`, before the first
	// that starts after it.
	q := p[axis]
	lo, hi := 0, len(kids)
	for lo < hi {
		mid := (lo + hi) / 2
		s, l := axis_span(ui.nodes[kids[mid]].ink, axis)
		if q >= s + l {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	first := lo
	hi = len(kids)
	for lo < hi {
		mid := (lo + hi) / 2
		s, _ := axis_span(ui.nodes[kids[mid]].ink, axis)
		if q < s {
			hi = mid
		} else {
			lo = mid + 1
		}
	}
	when CHECKED {
		for c, k in kids do if k < first || k >= lo do assert(misses_ink(ui, c, p), "skald: bisection skipped a child that a point hits")
	}
	for k := lo - 1; k >= first; k -= 1 {
		c := kids[k]
		if misses_ink(ui, c, p) do continue
		if h := hit_node(ui, c, p); h != 0 do return h
	}
	return 0
}

// Node `c`'s ink holds its box and its flow's: a point that lies outside it
// hits none of them. (Stated so that an ink which overflowed to infinity or
// NaN skips nothing, as paint's culling.)
@(private = "file")
misses_ink :: #force_inline proc(ui: ^UI, c: u32, p: [2]f32) -> bool {
	ink := ui.nodes[c].ink
	return p.x < ink.x || p.y < ink.y || p.x >= ink.x + ink.w || p.y >= ink.y + ink.h
}

// Node `i` and its flow at `p` in its parent's space (a transform maps it
// back).
@(private = "file")
hit_node :: proc(ui: ^UI, i: u32, p: [2]f32) -> u32 {
	if ui.nodes[i].style.display == .None do return 0
	q := p
	if is_transformed(ui, &ui.nodes[i].style) {
		inv, ok := raster.affine_invert(node_matrix(ui, i, 1))
		if !ok do return 0
		q = raster.affine_apply(inv, p.x, p.y)
	}
	if h := hit_children(ui, i, q); h != 0 do return h
	if hits_self(ui, i, q) do return i
	return 0
}

@(private = "file")
hits_self :: proc(ui: ^UI, i: u32, q: [2]f32) -> bool {
	s := &ui.nodes[i].style
	return inside(ui.nodes[i].rect, q) && s.visibility == .Visible && s.pointer_events == .Auto
}

// Nearest ancestor-or-self that carries an action, 0 when a control without
// one comes first: an input or a checkbox inside a clickable box keeps its
// own clicks.
@(private)
actionable :: proc(ui: ^UI, i: u32) -> u32 {
	for n := i; n != 0; n = ui.nodes[n].parent {
		if ui.nodes[n].action.type != nil do return n
		if is_control(ui.nodes[n].kind) do return 0
	}
	return 0
}

// The clickable box that takes presses on node `i` (itself, or the box it
// is in with no control between), 0 for none.
@(private)
clickable_box_of :: proc(ui: ^UI, i: u32) -> u32 {
	a := actionable(ui, i)
	return a if a != 0 && is_clickable_box(ui, a) else 0
}

@(private)
is_ancestor_or_self :: proc(ui: ^UI, ancestor, i: u32) -> bool {
	for n := i; n != 0; n = ui.nodes[n].parent do if n == ancestor do return true
	return false
}

// Not seen: `visibility: hidden`, or inside a `display: none` subtree.
@(private)
hidden :: proc(ui: ^UI, i: u32) -> bool {
	if ui.nodes[i].style.visibility == .Hidden do return true
	for n := i; n != 0; n = ui.nodes[n].parent do if ui.nodes[n].style.display == .None do return true
	return false
}

// Moves `flag` (Hover or Active) to `target` and its ancestors, like CSS.
// Disabled nodes never become active. Only the nodes that hold it now (the
// chain it was last moved to, `ui.state_chains`) can lose it.
@(private)
set_state_chain :: proc(ui: ^UI, flag: Node_Flag, target: u32) {
	assert(flag == .Hover || flag == .Active)
	chain := &ui.state_chains[0 if flag == .Hover else 1]
	for n in chain {
		// A node removed since holds no flags (another may have its index).
		if flag in ui.nodes[n].flags && !is_ancestor_or_self(ui, n, target) {
			ui.nodes[n].flags -= {flag}
			restyle_flag(ui, n, flag)
		}
	}
	clear(chain)
	if chain.allocator.procedure == nil do chain^ = make([dynamic]u32, ui.allocator)
	for n := target; n != 0; n = ui.nodes[n].parent {
		if flag == .Active && .Disabled in ui.nodes[n].flags do continue
		if flag not_in ui.nodes[n].flags {
			ui.nodes[n].flags += {flag}
			restyle_flag(ui, n, flag)
		}
		append(chain, n)
	}
	when CHECKED {
		for i in 1 ..< len(ui.nodes) {
			if flag not_in ui.nodes[i].flags do continue
			held := false
			for n in chain do held ||= n == u32(i)
			assert(held, "skald: a node holds :hover or :active off the pointer's chain")
		}
	}
	if flag == .Hover {
		tooltip_hover(ui, target)
		if len(ui.popovers) > 0 do menu_hover(ui, target)
	}
}

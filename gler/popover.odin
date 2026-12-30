package gler

import "core:fmt"
import "core:strings"
import "core:unicode"

// Popovers and menus. A `popover` or `menu` node is hidden (UA sheet:
// `display: none`) until the app opens it: `open_popover` against a node
// (a menu button, a field), on one of its sides, or `open_popover_at` at a
// window point (a context menu: where the right click was). Open, it
// matches `:open`, which the UA sheet makes a fixed layer. Layout places it
// once everything else is arranged (place_overlays), so its anchor's box is
// final whatever their order in the tree: on the side asked for, on the
// other side when it does not fit there and that side has more room (then
// as long as that room: the UA sheet scrolls its content), aligned with the
// anchor's start across, and moved back into the window.
//
// Unlike a dialog it is not modal: the rest of the window stays live.
// Opening one moves focus into it (a popover's first control, a menu
// itself; unless the app opens it with `take_focus = false`, as an input's
// suggestions) and remembers where focus was. Escape closes the top one and
// gives focus back; so does choosing a menu item. A press outside it (and
// outside its anchor, so that the button that opened it can close it
// again) or focus moving out of it closes it and leaves focus to the user.
// Closing by the user, except by choosing an item, reports a Close event
// on the node the app opened. Open popovers form a stack (`UI.popovers`):
// each holds, or anchors, the one above it (a submenu in its menu, a
// popover opened from another); opening one closes those that hold neither
// it nor its anchor, closing one closes those above it.
//
// Menus hold `menu_item`s (an Action event when chosen, as buttons have),
// `separator`s and `submenu`s: an item holding a menu, which opens at its
// end side when the pointer comes to the item (at once, so runs stay
// deterministic), on a click, Enter, Space or Right. In a menu, Up/Down
// move focus through its items that can take it (wrapping), Home/End to
// the first and last, Left (Right in right-to-left text) closes a submenu,
// Tab closes the menus and moves focus on from where they opened, and
// typing goes to the next item that starts with what was typed.
// The pointer on an item focuses it (without :focus-visible), so keys go
// on from there. The menus close when the window loses the focus.

// The side of its anchor a popover opens on (`open_popover`).
Popover_Side :: enum u8 {
	Below, // under it (above when it fits only there or has more room there)
	Above,
	Start, // before it in its reading direction: at its left, at its right in right-to-left text
	End,
}

@(private)
Open_Popover :: struct {
	node:           Node,
	anchor:         Node, // the node it is placed against, {} for a point
	at:             Rect, // the point (no size), or where the anchor was when it was removed
	side:           Popover_Side,
	return_focus:   Node, // focused before it opened; may be stale by the time it closes
	return_visible: bool, // ...and was matching :focus-visible
}

// Opens popover or menu `node` against `anchor` (a node outside it), on its
// `side`, and moves focus into it: to a popover's first control (focus
// stays where it is when it has none), to a menu itself (Down then goes to
// its first item). Already open, it moves there.
//
// `take_focus = false` leaves focus where it is: an input's suggestions (a
// combobox, autocomplete) open against the input, which keeps focus and
// typing, since the anchor holds it. It closes as any popover does: Escape,
// a press outside it and its anchor, focus moving to neither. A click on a
// control inside it focuses that control (the input blurs) and reports its
// Action with the popover still open.
open_popover :: proc(ui: ^UI, node: Node, anchor: Node, side := Popover_Side.Below, take_focus := true, loc := #caller_location) {
	i := index_of(ui, node, loc)
	a := index_of(ui, anchor, loc)
	assert(is_popover(ui.nodes[i].kind), "gler: open_popover needs a popover or menu node", loc)
	assert(!is_ancestor_or_self(ui, i, a), "gler: a popover cannot be anchored inside itself", loc)
	show_popover(ui, i, anchor, {}, side, take_focus)
}

// Opens popover or menu `node` at window point `pos` (a context menu: where
// the pointer was), below and after it where it fits, and moves focus into
// it as `open_popover` does (`take_focus = false`: focus stays where it is).
// Already open, it moves there.
open_popover_at :: proc(ui: ^UI, node: Node, pos: [2]f32, take_focus := true, loc := #caller_location) {
	i := index_of(ui, node, loc)
	assert(is_popover(ui.nodes[i].kind), "gler: open_popover_at needs a popover or menu node", loc)
	at := [2]f32{clamp(pos.x, 0, ui.size.x), clamp(pos.y, 0, ui.size.y)}
	show_popover(ui, i, {}, Rect{at.x, at.y, 0, 0}, .Below, take_focus)
}

// Closes popover or menu `node` and those opened from it (no Close event:
// the app did it); focus that was inside goes back to where it was before
// it opened.
close_popover :: proc(ui: ^UI, node: Node, loc := #caller_location) {
	close_popovers(ui, popover_index(ui, index_of(ui, node, loc)), true, false)
}

// Whether popover or menu `node` is open.
@(require_results)
is_popover_open :: proc(ui: ^UI, node: Node, loc := #caller_location) -> bool {
	return popover_index(ui, index_of(ui, node, loc)) >= 0
}

@(private)
is_popover :: #force_inline proc(k: Kind) -> bool {
	return k == .Popover || k == .Menu
}

// Where open popover `i` is in the stack, -1 when it is not open.
@(private)
popover_index :: proc(ui: ^UI, i: u32) -> int {
	for p, k in ui.popovers do if live(ui, p.node) == i do return k
	return -1
}

// Open popover `p` holds node `n`: `n` is inside it or its anchor.
@(private = "file")
popover_holds :: proc(ui: ^UI, p: Open_Popover, n: u32) -> bool {
	if is_ancestor_or_self(ui, live(ui, p.node), n) do return true
	return is_valid(ui, p.anchor) && is_ancestor_or_self(ui, p.anchor.index, n)
}

@(private)
show_popover :: proc(ui: ^UI, i: u32, anchor: Node, at: Rect, side: Popover_Side, take_focus: bool) {
	if k := popover_index(ui, i); k >= 0 {
		p := &ui.popovers[k]
		if p.anchor != anchor || p.at != at || p.side != side {
			p.anchor, p.at, p.side = anchor, at, side
			ui.dirty += {.Layout, .Paint}
		}
		return
	}
	close_dropdown(ui)
	// Those that hold neither it nor its anchor close, as when the user
	// goes elsewhere (no Close events: the app opened another).
	keep := len(ui.popovers)
	for keep > 0 && !popover_holds(ui, ui.popovers[keep - 1], i) && !(is_valid(ui, anchor) && popover_holds(ui, ui.popovers[keep - 1], anchor.index)) do keep -= 1
	close_popovers(ui, keep, false, false)
	back: Node
	visible: bool
	if f := live(ui, ui.focused); f != 0 {
		back = ui.focused
		visible = .Focus_Visible in ui.nodes[f].flags
	}
	append(&ui.popovers, Open_Popover{node = handle(ui, i), anchor = anchor, at = at, side = side, return_focus = back, return_visible = visible})
	set_flag(ui, i, .Open, true)
	leave_forget(ui, handle(ui, i))
	if is_submenu(ui, i) do restyle_state(ui, ui.nodes[i].parent, {.Open}) // its item matches :open
	ui.dirty += {.Layout, .Paint}
	if !take_focus do return
	node := handle(ui, i)
	update(ui) // laid out: what can take focus is known
	if !is_valid(ui, node) do return // the update removed it (a refreshed list's row)
	if ui.nodes[i].kind == .Menu {
		set_focus(ui, i, !ui.by_pointer)
	} else if f := first_focusable(ui, i); f != 0 {
		set_focus(ui, f, !ui.by_pointer)
		bring_into_view(ui, f)
	}
	refresh_hover(ui) // it may be under the pointer now
}

// Closes the open popovers from stack position `k` up. `restore`: focus
// that was in one of them goes back to where it was before the one at `k`
// opened (else it goes). `user`: the user closed them: a Close event on
// each (not on submenus, which their menu's user opened).
@(private)
close_popovers :: proc(ui: ^UI, k: int, restore, user: bool) {
	if k < 0 || k >= len(ui.popovers) do return
	base := ui.popovers[k]
	inside := false
	// (Their pictures from the lowest up, as they were over each other.)
	for p in ui.popovers[k:] do if n := live(ui, p.node); n != 0 do leave_keep(ui, n)
	for len(ui.popovers) > k {
		p := pop(&ui.popovers)
		n := live(ui, p.node)
		f := live(ui, ui.focused)
		inside ||= f != 0 && is_ancestor_or_self(ui, n, f)
		if d := live(ui, ui.open_dropdown); d != 0 && is_ancestor_or_self(ui, n, d) do close_dropdown(ui)
		set_flag(ui, n, .Open, false)
		if is_submenu(ui, n) do restyle_state(ui, ui.nodes[n].parent, {.Open})
		if user && !is_submenu(ui, n) && p.node != ui.scroll_input.edit_menu do append(&ui.events, Event{kind = .Close, node = p.node})
	}
	ui.dirty += {.Layout, .Paint}
	if !inside do return
	if restore && is_valid(ui, base.return_focus) && focusable_or_menu(ui, base.return_focus.index) {
		set_focus(ui, base.return_focus.index, base.return_visible)
	} else {
		blur(ui)
		ui.focus_place = {node = base.anchor if is_valid(ui, base.anchor) else base.return_focus}
	}
}

// Node `i` can take focus back: a control that can, or an open menu (which
// holds focus before Down goes to an item).
@(private = "file")
focusable_or_menu :: proc(ui: ^UI, i: u32) -> bool {
	if ui.nodes[i].kind == .Menu do return popover_index(ui, i) >= 0
	return focusable(ui, i)
}

// Node `n` was pressed or took focus: the open popovers that hold neither
// it nor their anchor does close (`user`: with Close events).
@(private)
close_popovers_outside :: proc(ui: ^UI, n: u32, user: bool) {
	close_popovers(ui, popovers_holding(ui, n), false, user)
}

// How many of the open popovers, from the bottom of the stack, stay open for
// node `n`: those up to the last that holds it or whose anchor does.
@(private)
popovers_holding :: proc(ui: ^UI, n: u32) -> int {
	keep := len(ui.popovers)
	for keep > 0 && !popover_holds(ui, ui.popovers[keep - 1], n) do keep -= 1
	return keep
}

// The open menus close, with a Close event: the user went to another window.
@(private)
dismiss_menus :: proc(ui: ^UI) {
	for p, k in ui.popovers do if ui.nodes[live(ui, p.node)].kind == .Menu {
		close_popovers(ui, k, true, true)
		return
	}
}

// Escape: the top popover closes, a Close event for the app.
@(private)
dismiss_top_popover :: proc(ui: ^UI) -> bool {
	n := len(ui.popovers)
	if n == 0 do return false
	close_popovers(ui, n - 1, true, true)
	return true
}

// Node `i` is being removed: an open popover it is leaves the stack, and
// one anchored to it stays where the anchor was.
@(private)
forget_popover :: proc(ui: ^UI, i: u32) {
	for k := len(ui.popovers) - 1; k >= 0; k -= 1 {
		p := &ui.popovers[k]
		if live(ui, p.node) == i {
			ordered_remove(&ui.popovers, k)
			ui.dirty += {.Layout, .Paint}
		} else if p.anchor.index == i && is_valid(ui, p.anchor) {
			p.at, p.anchor = ui.nodes[i].rect, {}
		}
	}
}

// A menu that is a submenu: the child of a menu item.
@(private)
is_submenu :: proc(ui: ^UI, i: u32) -> bool {
	p := ui.nodes[i].parent
	return ui.nodes[i].kind == .Menu && p != 0 && ui.nodes[p].kind == .Menu_Item
}

// Menu item `i` has a submenu and it is open (the item matches :open, as
// an expanded <details> does).
@(private)
submenu_open :: proc(ui: ^UI, i: u32) -> bool {
	sub := submenu_of(ui, i)
	return sub != 0 && .Open in ui.nodes[sub].flags
}

// The submenu of menu item `i`, 0 for none.
@(private)
submenu_of :: proc(ui: ^UI, i: u32) -> u32 {
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do if ui.nodes[c].kind == .Menu do return c
	return 0
}

// The open menu node `i` is in (or is), 0 for none: the nearest menu at or
// above it, when it is open.
@(private)
open_menu_of :: proc(ui: ^UI, i: u32) -> u32 {
	for n := i; n != 0; n = ui.nodes[n].parent {
		if ui.nodes[n].kind != .Menu do continue
		return n if .Open in ui.nodes[n].flags else 0
	}
	return 0
}

// The stack position of the menu that open menu `m`'s chain of submenus
// starts from (choosing an item, or Tab, closes them all).
@(private = "file")
menu_root :: proc(ui: ^UI, m: u32) -> int {
	k := popover_index(ui, m)
	for k > 0 && is_submenu(ui, live(ui, ui.popovers[k].node)) && ui.nodes[live(ui, ui.popovers[k - 1].node)].kind == .Menu do k -= 1
	return k
}

// The items of menu `m` that can take focus, in order (not those of its
// submenus).
@(private)
menu_items :: proc(ui: ^UI, m: u32, all := false) -> [dynamic]u32 {
	collect :: proc(ui: ^UI, n: u32, all: bool, out: ^[dynamic]u32) {
		for c := ui.nodes[n].first_child; c != 0; c = ui.nodes[c].next_sibling {
			#partial switch ui.nodes[c].kind {
			case .Menu_Item: if all || focusable(ui, c) do append(out, c)
			case .Menu:      // another menu's
			case:            if ui.nodes[c].style.display != .None do collect(ui, c, all, out)
			}
		}
	}
	out := make([dynamic]u32, context.temp_allocator)
	collect(ui, m, all, &out)
	return out
}

// Opens menu item `item`'s submenu at its end side; from the keyboard
// (`keyboard`) focus goes to its first item, else it stays on the item.
@(private = "file")
open_submenu :: proc(ui: ^UI, item: u32, keyboard: bool) {
	sub := submenu_of(ui, item)
	if sub == 0 || .Disabled in ui.nodes[item].flags do return
	menu := handle(ui, sub)
	show_popover(ui, sub, handle(ui, item), {}, .End, keyboard)
	if !keyboard || !is_valid(ui, menu) do return
	if items := menu_items(ui, sub); len(items) > 0 do set_focus(ui, items[0], true)
}

// The user chose menu item `i` (a click, Enter, Space, `choose`): the menus
// it is in close and focus goes back to where it was before they opened;
// emit_action then reports its action.
@(private)
menu_chosen :: proc(ui: ^UI, i: u32) {
	if m := open_menu_of(ui, i); m != 0 do close_popovers(ui, menu_root(ui, m), true, false)
}

// A press and release on menu item `i` that has a submenu opens it.
@(private)
menu_item_clicked :: proc(ui: ^UI, i: u32) {
	if open_menu_of(ui, i) != 0 do open_submenu(ui, i, false)
}

// The pointer crosses item `item` on its way to a sibling's open submenu.
@(private)
Menu_Aim :: struct {
	item:  Node,
	since: i64, // the clock's ms when it last came closer
}

// How long the pointer may rest on such an item before it counts.
@(private = "file")
MENU_AIM_MS :: 250

// Whether the pointer, now over `item`, is on the straight way from a
// sibling whose submenu is open to that submenu: between the lines from
// where it left the sibling to the corners of the submenu's near side.
// Without this the submenu closes under whoever moves to it diagonally.
@(private = "file")
menu_aims :: proc(ui: ^UI, item: u32) -> bool {
	for p in ui.popovers {
		sub := live(ui, p.node)
		if sub == 0 || !is_submenu(ui, sub) do continue
		owner := ui.nodes[sub].parent
		if owner == item || open_menu_of(ui, owner) != open_menu_of(ui, item) do continue
		if live(ui, ui.menu_owner) != owner do return false // the keyboard opened it
		r := ui.nodes[sub].rect
		from, to := ui.menu_from, ui.pointer
		near := r.x if r.x + r.w / 2 > from.x else r.x + r.w
		way := near - from.x
		if way * (to.x - from.x) <= 0 do return false // not toward it
		y := from.y + (to.y - from.y) * way / (to.x - from.x) // where it gets there
		return y >= r.y && y <= r.y + r.h
	}
	return false
}

// It rested there: the item it is on after all.
@(private)
menu_aim_tick :: proc(ui: ^UI) {
	if ui.menu_aim == {} || clock_ms(ui) - ui.menu_aim.since < MENU_AIM_MS do return
	item := live(ui, ui.menu_aim.item)
	ui.menu_aim = {}
	if item != 0 && .Hover in ui.nodes[item].flags && open_menu_of(ui, item) != 0 && focusable(ui, item) do menu_enter(ui, item)
}

@(private)
menu_aim_next_ms :: proc(ui: ^UI) -> i64 {
	if ui.menu_aim == {} || ui.main.clock.paused do return -1
	return max(0, MENU_AIM_MS - (clock_ms(ui) - ui.menu_aim.since))
}

@(private = "file")
menu_enter :: proc(ui: ^UI, item: u32) {
	if live(ui, ui.focused) != item do set_focus(ui, item, false)
	open_submenu(ui, item, false)
}

// The pointer moved to `target` (or the wheel moved `target` under it): the
// option or menu item there is the one the keys go on from, and the only one
// that shows so. Content that comes under a pointer at rest, as the arrow
// keys scroll it, does not take the highlight.
@(private)
highlight_hovered :: proc(ui: ^UI, target: u32) {
	if len(ui.popovers) > 0 do menu_hover(ui, target)
	if ui.open_dropdown != {} && target != 0 && ui.nodes[target].kind == .Option && .Disabled not_in ui.nodes[target].flags {
		if k := int(ui.nodes[target].action.value); k != ui.dropdown_highlight do highlight_option(ui, k, reveal = false)
	}
}

// The pointer came to `target`, or moved on it: an item of an open menu
// that can take focus takes it (as the keyboard's would, without
// :focus-visible), and its submenu opens.
@(private)
menu_hover :: proc(ui: ^UI, target: u32) {
	ui.menu_aim = {}
	item: u32
	for n := target; n != 0 && item == 0; n = ui.nodes[n].parent {
		#partial switch ui.nodes[n].kind {
		case .Menu_Item: item = n
		case .Menu:      return // its padding, a separator: focus stays
		}
	}
	if item == 0 || open_menu_of(ui, item) == 0 || !focusable(ui, item) do return
	if submenu_open(ui, item) {
		ui.menu_owner, ui.menu_from = handle(ui, item), ui.pointer
		return
	}
	if menu_aims(ui, item) {
		ui.menu_aim = {handle(ui, item), clock_ms(ui)}
		return
	}
	menu_enter(ui, item)
	ui.menu_owner, ui.menu_from = handle(ui, item), ui.pointer
}

// Keys on the focused node `f` when it is an open menu or in one. Returns
// true when used.
@(private)
menu_key :: proc(ui: ^UI, f: u32, key: Key, mods: Mods, repeat := false, char: rune = 0) -> bool {
	m := open_menu_of(ui, f)
	if m == 0 do return false
	if key == .Tab && mods - {.Shift} == {} {
		close_popovers(ui, menu_root(ui, m), true, true)
		focus_step(ui, .Shift in mods)
		return true
	}
	item := f if ui.nodes[f].kind == .Menu_Item else 0
	if typeahead_takes(ui, m, mods, char) {
		items := menu_items(ui, m)
		labels := make([]string, len(items), context.temp_allocator)
		at := -1
		for it, k in items {
			labels[k] = ui.nodes[it].text
			if it == item do at = k
		}
		if k, used := typeahead_find(ui, labels, at, char); used {
			if k >= 0 {
				set_focus(ui, items[k], true)
				bring_into_view(ui, items[k])
			}
			return true
		}
	}
	if mods != {} do return false
	rtl := ui.nodes[m].style.text_dir == .Rtl
	#partial switch key {
	case .Up, .Down, .Home, .End:
		items := menu_items(ui, m)
		n := len(items)
		if n == 0 do return true
		at := -1
		for it, k in items do if it == item do at = k
		next: int
		#partial switch key {
		case .Down: next = (at + 1) % n
		case .Up:   next = n - 1 if at < 0 else (at + n - 1) % n
		case .Home: next = 0
		case .End:  next = n - 1
		}
		set_focus(ui, items[next], true)
		bring_into_view(ui, items[next])
		return true
	case .Enter, .Space:
		if item == 0 || .Disabled in ui.nodes[item].flags do return true
		if submenu_of(ui, item) != 0 {
			open_submenu(ui, item, true)
		} else if ui.nodes[item].action.type != nil {
			emit_action(ui, item, key, repeat = repeat)
		}
		return true
	case .Left, .Right:
		if (key == .Right) != rtl {
			if item != 0 do open_submenu(ui, item, true)
		} else if is_submenu(ui, m) {
			close_popovers(ui, popover_index(ui, m), true, false)
		}
		return true
	}
	return false
}

// `choose SEL TEXT` on a menu: its item whose text is TEXT.
@(private)
menu_item_named :: proc(ui: ^UI, m: u32, text: string) -> (u32, string) {
	items := menu_items(ui, m, all = true)
	names := make([]string, len(items), context.temp_allocator)
	for it, k in items {
		if ui.nodes[it].text == text do return it, ""
		names[k] = ui.nodes[it].text
	}
	return 0, fmt.tprintf("%s has no item %q (items: %q)", node_key(ui, m), text, names)
}

// Places the open popovers, then the tooltip, once everything else is
// arranged (layout_boxes): along both axes one after the other, from the
// bottom of the stack, since the anchor may be in the one before (a
// submenu's item) or a span, which only its paragraph's lines place.
@(private)
place_overlays :: proc(ui: ^UI) {
	for p in ui.popovers {
		if i := live(ui, p.node); placed_popover(ui, i) && displayed(ui, i) do place_overlay(ui, i, p)
	}
	if t := live(ui, ui.tooltip); t != 0 && placed_last(ui, t) && displayed(ui, t) do place_overlay(ui, t, {})
}

// Places open popover `p`, node `i`, or the tooltip, and lays out what is in
// it. The anchor's rect is unscrolled here, as arrange leaves boxes: the
// overlay goes where scrolling puts the anchor.
@(private)
place_overlay :: proc(ui: ^UI, i: u32, p: Open_Popover) {
	was := ui.lay_overlay
	ui.lay_overlay = i
	at := ui.nodes[i].box
	for axis in 0 ..< 2 {
		_, old := axis_span(ui.nodes[i].box, axis)
		if axis == 1 && !is_vertical(ui.nodes[i].style.writing_mode) do measure(ui, i, 1)
		if ui.nodes[i].kind == .Tooltip {
			place_tooltip(ui, i, axis)
		} else {
			pos, size := popover_span(ui, p, axis, popover_anchor(ui, p, true))
			set_span(&ui.nodes[i].box, axis, pos + scroll_shift(ui, i)[axis], size)
		}
		_, size := axis_span(ui.nodes[i].box, axis)
		if axis == 0 && !ui.lay_all && (size != old || has_pct_edges(ui.nodes[i].style)) do lay_add(ui, i, {.Width})
		arrange(ui, i, axis)
	}
	ui.lay_overlay = was
	if !ui.lay_all && !same_rect(at, ui.nodes[i].box) do lay_note(ui, i, at)
	place_paras(ui)
}

// Node `c` is an open popover that place_overlays places (not one an app
// sheet put back in the flow).
@(private)
placed_popover :: #force_inline proc(ui: ^UI, c: u32) -> bool {
	return .Open in ui.nodes[c].flags && is_popover(ui.nodes[c].kind) && out_of_flow(ui.nodes[c].style)
}

// Node `c` is placed once everything else is (place_overlays): its parent's
// arrange skips it.
@(private)
placed_last :: #force_inline proc(ui: ^UI, c: u32) -> bool {
	return placed_popover(ui, c) || (ui.nodes[c].kind == .Tooltip && out_of_flow(ui.nodes[c].style) && !is_vertical(ui.nodes[c].style.writing_mode))
}

// No `display: none` on node `i` or above it.
@(private = "file")
displayed :: proc(ui: ^UI, i: u32) -> bool {
	for n := i; n != 0; n = ui.nodes[n].parent do if ui.nodes[n].style.display == .None do return false
	return true
}

// Where open popover `p`'s anchor is in the window (`unscroll`: from a rect
// arrange left, before the scroll pass shifted it).
@(private = "file")
popover_anchor :: proc(ui: ^UI, p: Open_Popover, unscroll: bool) -> Rect {
	if p.at != {} || !is_valid(ui, p.anchor) do return p.at // (both: at a point, held open by the anchor)
	a := p.anchor.index
	if !displayed(ui, a) do return {} // (nor does what it scrolls in move it: scroll_shift)
	if !unscroll do return ui.nodes[a].rect
	r := ui.nodes[a].box
	sh := scroll_shift(ui, a)
	r.x -= sh.x
	r.y -= sh.y
	return r
}

// Open popover `p`'s extent along `axis` against `anchor` (window px): its
// preferred size within its sizes (percentages of the window) and the
// window; on its side of the anchor (POPUP_GAP px away; at a point, right
// at it), else on the other; across, at the anchor's start, or its end when
// it only fits so (a submenu's
// first item level with its item), kept in the window, a few px off its edge.
@(private = "file", optimization_mode = "favor_size")
popover_span :: proc(ui: ^UI, p: Open_Popover, axis: int, anchor: Rect) -> (pos, size: f32) {
	i := live(ui, p.node)
	s := ui.nodes[i].style
	win := layout_window(ui)
	size, _ = measured_sizes(ui, i, axis)
	b := lay_box(ui, i)
	if v, ok := definite_size(b, axis, win[axis]); ok do size = v
	size = max(min(clamp_size(b, axis, win[axis], size), win[axis]), edge_along(b, axis))
	rtl := s.text_dir == .Rtl
	lo, length := axis_span(anchor, axis)
	across := (axis == 0) == (p.side == .Below || p.side == .Above)
	if !across {
		after := p.side == .Below || (p.side == .End) != rtl
		gap: f32 = 0 if anchor.w == 0 && anchor.h == 0 else POPUP_GAP // at a point: from the point
		return anchor_side(lo, lo + length, size, gap, win[axis], after, true)
	}
	at := lo
	if axis == 0 {
		// Aligned with the anchor's start, or its end when it only fits so.
		end := lo + length - size
		if rtl do at, end = end, at
		if length > 0 && (at < 0 || at + size > win[axis]) && end >= 0 && end + size <= win[axis] do at = end
	}
	if axis == 1 do at -= edge_before(b, 1) // beside it: its content level with the anchor
	// Moved back into the window it keeps off its edge, but not from an anchor that is there.
	margin := clamp(min(lo, win[axis] - lo - length, (win[axis] - size) / 2), 0, POPUP_GAP)
	return anchor_align(at, size, win[axis], margin), size
}

// Whether an open popover sits somewhere other than where its anchor, as
// scrolled now, puts it (overlays_stale).
@(private)
popovers_stale :: proc(ui: ^UI, slack: f32) -> bool {
	for p in ui.popovers {
		i := live(ui, p.node)
		if !placed_popover(ui, i) || !displayed(ui, i) do continue
		anchor := popover_anchor(ui, p, false)
		for axis in 0 ..< 2 {
			pos, size := popover_span(ui, p, axis, anchor)
			at, z := axis_span(ui.nodes[i].rect, axis)
			if abs(at - pos) > slack || abs(z - size) > slack do return true
		}
	}
	return false
}

// Type-ahead: characters typed into a focused dropdown or menu within
// TYPEAHEAD_MS of each other on the UI clock make a prefix; the next option
// or item (after the current one) that starts with it, case ignored, becomes
// current. The same one again goes on to the next one starting with it, as
// native selects and menus do. Space goes on with a prefix that some label
// goes on with ("New York"); else it is the key.

@(private)
TYPEAHEAD_MS :: 1000

@(private)
Typeahead :: struct {
	owner: Node, // the dropdown or menu it is typed in
	text: [32]rune, // lowercase
	len:  int,
	at:   i64, // clock ms of the last one
}

// Whether `char`, typed with `mods`, may be type-ahead: a letter or digit of
// any script, or anything after one.
@(private)
typeahead_takes :: proc(ui: ^UI, owner: u32, mods: Mods, char: rune) -> bool {
	if mods & TYPING_BLOCKERS != {} || char < ' ' do return false
	if ui.typeahead.owner != handle(ui, owner) do ui.typeahead = {owner = handle(ui, owner)}
	if ui.typeahead.len > 0 && clock_ms(ui) - ui.typeahead.at <= TYPEAHEAD_MS do return true
	switch char {
	case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9': return true
	}
	return char >= 0x80
}

// Adds `char` to the typed prefix and finds the entry of `labels` it goes to
// from entry `current` (-1: none), -1 when none matches. Not `used`: a space
// that no label has there.
@(private)
typeahead_find :: proc(ui: ^UI, labels: []string, current: int, char: rune) -> (at: int, used: bool) {
	t := &ui.typeahead
	now := clock_ms(ui)
	if now - t.at > TYPEAHEAD_MS do t.len = 0
	if t.len < len(t.text) {
		t.text[t.len] = unicode.to_lower(char)
		t.len += 1
	}
	typed := t.text[:t.len]
	same := true
	for c in typed do same &&= c == typed[0]
	// One letter (or the same one again) moves on from the current entry;
	// a longer prefix may still be the current one.
	prefix := typed[:1] if same else typed
	start := current + 1 if same else max(current, 0)
	n := len(labels)
	for k in 0 ..< n {
		at = (start + k) %% n
		if starts_folded(labels[at], prefix) {
			t.at = now
			return at, true
		}
	}
	if char == ' ' {
		t.len -= 1
		return -1, false
	}
	t.at = now
	return -1, true
}

// Whether `s` (its leading spaces left out) starts with `prefix`, which is
// lowercase, ignoring case.
@(private = "file")
starts_folded :: proc(s: string, prefix: []rune) -> bool {
	k := 0
	for c in strings.trim_left_space(s) {
		if k == len(prefix) do break
		if unicode.to_lower(c) != prefix[k] do return false
		k += 1
	}
	return k == len(prefix)
}

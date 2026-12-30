package gler

// Tooltips. Any node can carry tooltip text (`set_tooltip`, or the
// `tooltip` parameter of the control builders). When the pointer rests on
// it (or on a descendant without its own tooltip) for TOOLTIP_DELAY_MS on
// the UI clock, Gler builds a `tooltip` node as the window's last child
// and places it below the node, centered on it (above when only there it
// fits), kept in the window. The tooltip is a real node (CSS styles it,
// `tree` shows it) that the pointer passes through. Leaving the node,
// pressing, a key or the wheel hide it; it stays hidden until the pointer
// moves to another node with a tooltip. On a paused clock (headless runs)
// it shows after `clock step 500`, so screenshots stay deterministic.
//
// Keyboard focus shows it too (the WAI-ARIA tooltip pattern): a node that
// takes focus from the keyboard (Tab, `focus`) with a tooltip shows it
// after the same delay, until focus leaves it; a key hides it, and Escape
// does nothing else then (WCAG 1.4.13: dismissible without moving focus).
// The pointer moving onto another node with a tooltip takes it over;
// moving onto a node without one leaves the focused node's showing.

@(private)
TOOLTIP_DELAY_MS :: 500
@(private)
TOOLTIP_GAP :: 6 // px between the node and its tooltip, and kept from the window's sides

// Sets (or with "" removes) the tooltip of `node`.
set_tooltip :: proc(ui: ^UI, node: Node, text: string, loc := #caller_location) {
	i := index_of(ui, node, loc)
	if ui.nodes[i].tooltip == text do return
	next := clone(text, ui.allocator) // before the old one goes: `text` may be a slice of it
	delete(ui.nodes[i].tooltip, ui.allocator)
	ui.nodes[i].tooltip = next
	// The tooltip is the node's accessible description: the backends publish
	// it after the next update that makes a frame (as set_label does).
	ui.dirty += {.Paint}
	if ui.has_generated do ui.dirty += {.Layout} // content: attr(title) reads it
	if i != live(ui, ui.tip_owner) do return
	if text == "" {
		hide_tooltip(ui)
		ui.tip_owner = {}
	} else if t := live(ui, ui.tooltip); t != 0 {
		set_node_text(ui, t, next)
	}
}

// The tooltip text of `node`, "" for none. The string is borrowed from the
// node: it stays valid until the tooltip next changes (`set_tooltip`) or the
// node is removed; clone it to keep it longer.
get_tooltip :: proc(ui: ^UI, node: Node, loc := #caller_location) -> string {
	return ui.nodes[index_of(ui, node, loc)].tooltip
}

// The hovered node changed to `hit`: the nearest node with a tooltip at or
// above it becomes the tooltip's owner, and its delay starts over. With the
// pointer `still` (what is under it moved: refresh_hover) the focused node's
// tooltip stays, and one that a press or a key hid does not come back for
// what the app built in its place.
@(private)
tooltip_hover :: proc(ui: ^UI, hit: u32, still: bool) {
	owner: u32
	for n := hit; n != 0; n = ui.nodes[n].parent {
		if ui.nodes[n].tooltip != "" {
			owner = n
			break
		}
	}
	if owner == live(ui, ui.tip_owner) do return
	if ui.tip_focus && (still || owner == 0) do return // the focused node's stays
	if still && ui.tip_dismissed {
		if owner == 0 do ui.tip_owner = {} // (the pointer may come back to it)
		return
	}
	tooltip_start(ui, owner, false)
}

// Keyboard focus moved to `i` (0: nowhere; `visible`: from the keyboard):
// the tooltip of the node that had it goes, and `i`'s waits its delay.
@(private)
tooltip_focus :: proc(ui: ^UI, i: u32, visible: bool) {
	if visible && i != 0 && ui.nodes[i].tooltip != "" {
		// (Its tooltip shown for the pointer stays; one a key hid starts over.)
		if i != live(ui, ui.tip_owner) || ui.tip_dismissed do tooltip_start(ui, i, true)
		ui.tip_focus = true
	} else if ui.tip_focus {
		hide_tooltip(ui)
		ui.tip_owner = {}
		ui.tip_focus = false
	}
}

// Node `owner` (0: none) is the tooltip's owner from now; its delay starts.
@(private = "file")
tooltip_start :: proc(ui: ^UI, owner: u32, by_focus: bool) {
	hide_tooltip(ui)
	ui.tip_owner = handle(ui, owner)
	ui.tip_since = clock_ms(ui)
	ui.tip_dismissed = false
	ui.tip_focus = by_focus
}

// Hides the tooltip until the pointer moves to another node (a press, a
// key, the wheel).
@(private)
dismiss_tooltip :: proc(ui: ^UI) {
	hide_tooltip(ui)
	ui.tip_dismissed = true
}

@(private)
hide_tooltip :: proc(ui: ^UI) {
	t := live(ui, ui.tooltip)
	if t == 0 do return
	ui.tooltip = {}
	remove_node(ui, t) // its siblings may become :last-child or change position
}

// Called by `update`: shows the owner's tooltip once the delay has passed.
@(private)
tooltip_tick :: proc(ui: ^UI) {
	o := live(ui, ui.tip_owner)
	if o == 0 || live(ui, ui.tooltip) != 0 || ui.tip_dismissed do return
	if clock_ms(ui) - ui.tip_since < TOOLTIP_DELAY_MS do return
	if hidden(ui, o) || !reachable(ui, o) do return
	ui.tooltip = handle(ui, build(ui, ui.root, Desc{kind = .Tooltip, text = ui.nodes[o].tooltip}))
}

// After the stages: an owner that is hidden now (its style, an ancestor's)
// or behind an open dialog shows no tooltip. A pending one stops waiting
// (no wake-ups for it) and a shown one goes, until the pointer moves to
// another node with a tooltip, as after a press. Returns true when it
// removed the tooltip node (the stages run again).
@(private)
tooltip_fixup :: proc(ui: ^UI) -> bool {
	o := live(ui, ui.tip_owner)
	if o == 0 || ui.tip_dismissed || (!hidden(ui, o) && reachable(ui, o)) do return false
	shown := live(ui, ui.tooltip) != 0
	dismiss_tooltip(ui)
	return shown
}

// Real-time ms until a pending tooltip shows, -1 for none (or when the
// clock is paused: then only `clock step` shows it).
@(private)
tooltip_next_ms :: proc(ui: ^UI) -> i64 {
	if live(ui, ui.tip_owner) == 0 || live(ui, ui.tooltip) != 0 || ui.tip_dismissed || ui.main.clock.paused do return -1
	return max(0, TOOLTIP_DELAY_MS - (clock_ms(ui) - ui.tip_since))
}

// Places the tooltip along `axis`: centered under its owner (above it when
// it fits only there), within its max size and the window. The owner's rect
// is still unscrolled here: the tooltip follows where scrolling puts it.
@(private)
place_tooltip :: proc(ui: ^UI, t: u32, axis: int) {
	o := live(ui, ui.tip_owner)
	anchor := ui.nodes[o].box
	sh := scroll_shift(ui, o)
	anchor.x -= sh.x
	anchor.y -= sh.y
	pos, size := tooltip_span(ui, t, axis, anchor)
	set_span(&ui.nodes[t].box, axis, pos + scroll_shift(ui, t)[axis], size)
}

// The tooltip `t`'s extent along `axis` for an owner at `anchor` (window px).
@(private, optimization_mode = "favor_size")
tooltip_span :: proc(ui: ^UI, t: u32, axis: int, anchor: Rect) -> (pos, size: f32) {
	win := layout_window(ui)
	size, _ = measured_sizes(ui, t, axis)
	b := lay_box(ui, t)
	if v, ok := box_size(b, max_prop(b, axis), axis, win[axis]); ok do size = min(size, v)
	size = min(size, win[axis])
	if axis == 0 do return anchor_align(anchor.x + (anchor.w - size) / 2, size, win.x, TOOLTIP_GAP), size
	return anchor_side(anchor.y, anchor.y + anchor.h, size, TOOLTIP_GAP, win.y, true, false)
}

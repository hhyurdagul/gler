package skald

// Tooltips. Any node can carry tooltip text (`set_tooltip`, or the
// `tooltip` parameter of the control builders). When the pointer rests on
// it (or on a descendant without its own tooltip) for TOOLTIP_DELAY_MS on
// the UI clock, Skald builds a `tooltip` node as the window's last child
// and places it below the node, centered on it (above when only there it
// fits), kept in the window. The tooltip is a real node (CSS styles it,
// `tree` shows it) that the pointer passes through. Leaving the node,
// pressing, a key or the wheel hide it; it stays hidden until the pointer
// moves to another node with a tooltip. On a paused clock (headless runs)
// it shows after `clock step 500`, so screenshots stay deterministic.

TOOLTIP_DELAY_MS :: 500
TOOLTIP_GAP :: 6 // px between the node and its tooltip, and kept from the window's sides

// Sets (or with "" removes) the tooltip of `node`.
set_tooltip :: proc(ui: ^UI, node: Node, text: string, loc := #caller_location) {
	i := index_of(ui, node, loc)
	if ui.nodes[i].tooltip == text do return
	delete(ui.nodes[i].tooltip, ui.allocator)
	ui.nodes[i].tooltip = clone(text, ui.allocator)
	if ui.has_generated do ui.dirty += {.Layout} // content: attr(title) reads it
	if i != ui.tip_owner do return
	if text == "" {
		hide_tooltip(ui)
		ui.tip_owner = 0
	} else if ui.tooltip != 0 {
		set_text(ui, handle(ui, ui.tooltip), text)
	}
}

// The tooltip text of `node`, "" for none.
tooltip :: proc(ui: ^UI, node: Node, loc := #caller_location) -> string {
	return ui.nodes[index_of(ui, node, loc)].tooltip
}

// The hovered node changed to `hit`: the nearest node with a tooltip at or
// above it becomes the tooltip's owner, and its delay starts over.
@(private)
tooltip_hover :: proc(ui: ^UI, hit: u32) {
	owner: u32
	for n := hit; n != 0; n = ui.nodes[n].parent {
		if ui.nodes[n].tooltip != "" {
			owner = n
			break
		}
	}
	if owner == ui.tip_owner do return
	hide_tooltip(ui)
	ui.tip_owner = owner
	ui.tip_since = clock_ms(ui)
	ui.tip_dismissed = false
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
	t := ui.tooltip
	if t == 0 do return
	ui.tooltip = 0
	detach(ui, t)
	remove_subtree(ui, t)
	ui.dirty += {.Layout, .Paint}
}

// Called by `update`: shows the owner's tooltip once the delay has passed.
@(private)
tooltip_tick :: proc(ui: ^UI) {
	o := ui.tip_owner
	if o == 0 || ui.tooltip != 0 || ui.tip_dismissed do return
	if clock_ms(ui) - ui.tip_since < TOOLTIP_DELAY_MS do return
	if hidden(ui, o) || !reachable(ui, o) do return
	ui.tooltip = build(ui, ui.root, Desc{kind = .Tooltip, text = ui.nodes[o].tooltip})
}

// Real-time ms until a pending tooltip shows, -1 for none (or when the
// clock is paused: then only `clock step` shows it).
@(private)
tooltip_next_ms :: proc(ui: ^UI) -> i64 {
	if ui.tip_owner == 0 || ui.tooltip != 0 || ui.tip_dismissed || ui.clock.paused do return -1
	return max(0, TOOLTIP_DELAY_MS - (clock_ms(ui) - ui.tip_since))
}

// Places the tooltip along `axis`: centered under its owner (above it when
// it fits only there), within its max size and the window.
@(private)
place_tooltip :: proc(ui: ^UI, t: u32, axis: int) {
	anchor := ui.nodes[ui.tip_owner].rect
	s := &ui.nodes[t].style
	size := ui.nodes[t].fit[axis]
	if v, ok := box_size(s, max_prop(s, axis), axis, ui.size[axis]); ok do size = min(size, v)
	size = min(size, ui.size[axis])
	if axis == 0 {
		x := clamp(anchor.x + (anchor.w - size) / 2, TOOLTIP_GAP, max(TOOLTIP_GAP, ui.size.x - size - TOOLTIP_GAP))
		ui.nodes[t].rect.x, ui.nodes[t].rect.w = x, size
		return
	}
	below := anchor.y + anchor.h + TOOLTIP_GAP
	y := below
	if below + size > ui.size.y && anchor.y - TOOLTIP_GAP - size >= 0 do y = anchor.y - TOOLTIP_GAP - size
	ui.nodes[t].rect.y, ui.nodes[t].rect.h = y, size
}

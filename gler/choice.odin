package gler

import "core:fmt"

// Radio groups and tabs (choice groups). The group node holds the options
// and the chosen index (-1 = none, radio groups only); its items are real
// nodes, `radio` children or the `tab` nodes of its `tab-list`, the chosen
// one `:checked`, as is its `tab-panel`. The UA sheet hides panels that are
// not checked. A click on an item, or
// the arrow keys, choose it and report a Change event on the group. Each
// group is one Tab stop: the chosen item, else its first enabled one (a
// roving tab index, as in browsers); arrows move focus and choice together.

@(private)
build_radios :: proc(ui: ^UI, g: u32, desc: Desc) {
	sel := int(node_ext(ui, g).selected)
	for o, k in desc.options do build(ui, g, Desc{kind = .Radio, text = o, checked = k == sel})
}

@(private)
build_tabs :: proc(ui: ^UI, g: u32, desc: Desc) {
	fmt.assertf(len(desc.children) == 0 || len(desc.children) == len(desc.options), "gler: tabs need one panel per label (%d labels, %d panels)", len(desc.options), len(desc.children))
	sel := int(node_ext(ui, g).selected)
	list := build(ui, g, Desc{kind = .Tab_List})
	for o, k in desc.options do build(ui, list, Desc{kind = .Tab, text = o, checked = k == sel})
	for p, k in desc.children do build(ui, g, Desc{kind = .Tab_Panel, checked = k == sel, children = []Desc{p}})
}

// The node holding group `g`'s items: the group, or its tab list.
@(private)
items_parent :: proc(ui: ^UI, g: u32) -> u32 {
	return ui.nodes[g].first_child if ui.nodes[g].kind == .Tabs else g
}

// The group of item `i` (a radio or a tab), 0 for any other node.
@(private)
choice_group :: proc(ui: ^UI, i: u32) -> u32 {
	p := ui.nodes[i].parent
	if p == 0 do return 0
	#partial switch ui.nodes[i].kind {
	case .Radio:
		if ui.nodes[p].kind == .Radio_Group do return p
	case .Tab:
		if g := ui.nodes[p].parent; ui.nodes[p].kind == .Tab_List && g != 0 && ui.nodes[g].kind == .Tabs do return g
	}
	return 0
}

// Position of item `i` among its siblings.
@(private)
item_index :: proc(ui: ^UI, i: u32) -> int {
	k := 0
	for c := ui.nodes[ui.nodes[i].parent].first_child; c != i; c = ui.nodes[c].next_sibling do k += 1
	return k
}

// Item `k` of group `g`, 0 when there is none.
@(private)
choice_item :: proc(ui: ^UI, g: u32, k: int) -> u32 {
	if k < 0 do return 0
	j := 0
	for c := ui.nodes[items_parent(ui, g)].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if j == k do return c
		j += 1
	}
	return 0
}

// Makes option `k` of group `g` current (-1: none): checks its item and a
// tab's panel, unchecks the others.
@(private)
set_choice :: proc(ui: ^UI, g: u32, k: int) {
	make_ext(ui, g).selected = i32(k)
	delete(ui.nodes[g].text, ui.allocator)
	ui.nodes[g].text = clone(node_ext(ui, g).options[k], ui.allocator) if k >= 0 else ""
	j := 0
	for c := ui.nodes[items_parent(ui, g)].first_child; c != 0; c = ui.nodes[c].next_sibling {
		set_flag(ui, c, .Checked, j == k)
		j += 1
	}
	if ui.nodes[g].kind == .Tabs {
		j = 0
		for c := ui.nodes[g].first_child; c != 0; c = ui.nodes[c].next_sibling {
			if ui.nodes[c].kind != .Tab_Panel do continue
			set_flag(ui, c, .Checked, j == k)
			j += 1
		}
	}
	ui.dirty += {.Layout, .Paint}
}

@(private)
set_flag :: proc(ui: ^UI, i: u32, flag: Node_Flag, on: bool) {
	if (flag in ui.nodes[i].flags) == on do return
	if on {
		ui.nodes[i].flags += {flag}
	} else {
		ui.nodes[i].flags -= {flag}
	}
	restyle_flag(ui, i, flag)
}

// The user chose option `k` of group `g`: reports a Change event when the
// choice changed. Disabled groups and items cannot be chosen.
@(private)
choose_choice :: proc(ui: ^UI, g: u32, k: int) {
	item := choice_item(ui, g, k)
	if item == 0 || .Disabled in ui.nodes[item].flags do return
	if int(node_ext(ui, g).selected) == k do return
	set_choice(ui, g, k)
	field_event(ui, .Change, g)
}

// Whether item `i` is its group's Tab stop: the chosen item, else the first
// one that can take focus. Nodes outside groups always are, unless the app
// took them out (set_tab_stop) or they are in a row of a clickable list that
// is not its current one (list_keys.odin).
@(private)
is_tab_stop :: proc(ui: ^UI, i: u32) -> bool {
	if .No_Tab_Stop in ui.nodes[i].bits do return false
	if ui.nodes[i].kind == .Menu_Item do return false // arrows move through a menu
	if in_other_row(ui, i) do return false // ...and through a list
	g := choice_group(ui, i)
	if g == 0 do return true
	if sel := choice_item(ui, g, int(node_ext(ui, g).selected)); sel != 0 && focusable(ui, sel) do return sel == i
	for c := ui.nodes[items_parent(ui, g)].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if focusable(ui, c) do return c == i
	}
	return false
}

// Keys on a focused radio or tab. Arrows (for tabs those along the tab list:
// Left/Right in a row, Up/Down in a column; any for radios) move to the
// item that can take focus on that side, wrapping, and choose it; Home/End go to the first or last; Space (and Enter on a
// tab) chooses the focused item. Returns true when used.
@(private)
choice_key :: proc(ui: ^UI, i: u32, key: Key, mods: Mods) -> bool {
	g := choice_group(ui, i)
	if g == 0 || mods != {} do return false
	n := 0
	for c := ui.nodes[items_parent(ui, g)].first_child; c != 0; c = ui.nodes[c].next_sibling do n += 1
	k := item_index(ui, i)
	tabs := ui.nodes[g].kind == .Tabs
	// Which way the items follow each other, by where layout put the first two
	// (so a right-to-left or reversed list has its own); radios in a column go
	// left and right as text does.
	step := [2]f32{-1 if ui.nodes[g].style.text_dir == .Rtl else 1, 1}
	axis := 0
	if a, b := choice_item(ui, g, 0), choice_item(ui, g, 1); a != 0 && b != 0 {
		ra, rb := ui.nodes[a].rect, ui.nodes[b].rect
		d := [2]f32{rb.x + rb.w / 2 - ra.x - ra.w / 2, rb.y + rb.h / 2 - ra.y - ra.h / 2}
		axis = 1 if abs(d.y) > abs(d.x) else 0
		if d[axis] != 0 do step[axis] = d[axis]
	}
	target, dir: int
	#partial switch key {
	case .Left, .Right, .Up, .Down:
		along := 1 if key == .Up || key == .Down else 0
		if tabs && along != axis do return false
		dir = 1 if (key == .Right || key == .Down) == (step[along] > 0) else -1
		target = k + dir
	case .Home:  target, dir = 0, 1
	case .End:   target, dir = n - 1, -1
	case .Space:
		choose_choice(ui, g, k)
		return true
	case .Enter:
		if !tabs do return false
		choose_choice(ui, g, k)
		return true
	case:
		return false
	}
	for _ in 0 ..< n {
		t := (target % n + n) % n
		if item := choice_item(ui, g, t); focusable(ui, item) {
			set_focus(ui, item, true)
			bring_into_view(ui, item)
			choose_choice(ui, g, t)
			return true
		}
		target += dir
	}
	return true
}

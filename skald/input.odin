package skald

import "base:intrinsics"

Event_Kind :: enum u8 {
	Action, // a button with an action was clicked
}

Event :: struct {
	kind:   Event_Kind,
	node:   Node,
	action: Action,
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
	update(ui)
	ui.pointer = pos
	set_state_chain(ui, .Hover, hit_test(ui, pos))
}

pointer_down :: proc(ui: ^UI, pos: [2]f32) {
	pointer_move(ui, pos)
	target := hit_test(ui, pos)
	ui.pressed = target
	set_state_chain(ui, .Active, target)
}

pointer_up :: proc(ui: ^UI, pos: [2]f32) {
	pointer_move(ui, pos)
	target := actionable(ui, hit_test(ui, pos))
	pressed := actionable(ui, ui.pressed)
	ui.pressed = 0
	set_state_chain(ui, .Active, 0)
	if target != 0 && target == pressed && .Disabled not_in ui.nodes[target].flags {
		append(&ui.events, Event{kind = .Action, node = handle(ui, target), action = ui.nodes[target].action})
	}
}

// Clicks the center of `node` the way a mouse would: move, press, release.
click :: proc(ui: ^UI, node: Node, loc := #caller_location) -> Click_Result {
	i := index_of(ui, node, loc)
	update(ui)
	r := ui.nodes[i].rect
	if r.w <= 0 || r.h <= 0 || hidden(ui, i) do return .Hidden
	center := [2]f32{r.x + r.w / 2, r.y + r.h / 2}
	if !is_ancestor_or_self(ui, i, hit_test(ui, center)) do return .Covered
	pointer_down(ui, center)
	pointer_up(ui, center)
	target := actionable(ui, i)
	if .Disabled in ui.nodes[i].flags || (target != 0 && .Disabled in ui.nodes[target].flags) do return .Disabled
	return .Clicked
}

// Deepest visible node under `pos`, later siblings on top. 0 if outside the window.
@(private)
hit_test :: proc(ui: ^UI, pos: [2]f32) -> u32 {
	hit_node :: proc(ui: ^UI, i: u32, pos: [2]f32) -> u32 {
		if ui.nodes[i].style.display == .None do return 0
		for c := ui.nodes[i].last_child; c != 0; c = ui.nodes[c].prev_sibling {
			if h := hit_node(ui, c, pos); h != 0 do return h
		}
		r := ui.nodes[i].rect
		if pos.x >= r.x && pos.x < r.x + r.w && pos.y >= r.y && pos.y < r.y + r.h do return i
		return 0
	}
	return hit_node(ui, ui.root, pos)
}

// Nearest ancestor-or-self that carries an action.
@(private)
actionable :: proc(ui: ^UI, i: u32) -> u32 {
	for n := i; n != 0; n = ui.nodes[n].parent {
		if ui.nodes[n].action.type != nil do return n
	}
	return 0
}

@(private)
is_ancestor_or_self :: proc(ui: ^UI, ancestor, i: u32) -> bool {
	for n := i; n != 0; n = ui.nodes[n].parent do if n == ancestor do return true
	return false
}

@(private)
hidden :: proc(ui: ^UI, i: u32) -> bool {
	for n := i; n != 0; n = ui.nodes[n].parent do if ui.nodes[n].style.display == .None do return true
	return false
}

// Moves `flag` (Hover or Active) to `target` and its ancestors, like CSS.
// Disabled nodes never become active.
@(private)
set_state_chain :: proc(ui: ^UI, flag: Node_Flag, target: u32) {
	changed := false
	for i in 1 ..< len(ui.nodes) {
		if flag in ui.nodes[i].flags && !is_ancestor_or_self(ui, u32(i), target) {
			ui.nodes[i].flags -= {flag}
			changed = true
		}
	}
	for n := target; n != 0; n = ui.nodes[n].parent {
		if flag == .Active && .Disabled in ui.nodes[n].flags do continue
		if flag not_in ui.nodes[n].flags {
			ui.nodes[n].flags += {flag}
			changed = true
		}
	}
	if changed do ui.dirty += {.Style}
}

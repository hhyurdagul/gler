package gler_tests

import "core:strings"
import "core:testing"
import "../gler"

tooltip_node :: proc(ui: ^gler.UI) -> (gler.Node, bool) {
	for c in gler.children(ui, gler.root(ui)) do if gler.node_kind(ui, c) == .Tooltip do return c, true
	return {}, false
}

@(test)
tooltip_shows_after_the_delay :: proc(t: ^testing.T) {
	ui := new_ui("#root { padding: 40px; align-items: flex-start }", {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.button("Save", Msg.Inc, id = "save", tooltip = "Save the file"),
		gler.text("Plain", id = "plain"),
	}))
	save := gler.find(ui, "save")
	gler.update(ui)
	r := gler.rect(ui, save)
	center := [2]f32{r.x + r.w / 2, r.y + r.h / 2}

	// The clock is paused (no window): nothing shows until it moves 500ms.
	gler.pointer_move(ui, center)
	gler.step_clock(ui, 499)
	gler.update(ui)
	_, shown := tooltip_node(ui)
	testing.expect(t, !shown)
	gler.step_clock(ui, 1)
	gler.update(ui)
	tip, ok := tooltip_node(ui)
	testing.expect(t, ok)
	testing.expect_value(t, gler.get_text(ui, tip), "Save the file")
	// Below the button, centered on it.
	tr := gler.rect(ui, tip)
	testing.expect_value(t, tr.y, r.y + r.h + 6)
	testing.expect_value(t, tr.x + tr.w / 2, r.x + r.w / 2)
	// The pointer passes through it.
	under, _ := gler.node_at(ui, {tr.x + tr.w / 2, tr.y + tr.h / 2})
	testing.expect(t, under != tip)
	tree := gler.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, `button #save "Save" tooltip="Save the file"`) && strings.contains(tree, `tooltip "Save the file"`), "tree:\n%s", tree)

	// The app changes the text while it shows.
	gler.set_tooltip(ui, save, "Save (Ctrl+S)")
	testing.expect_value(t, gler.get_text(ui, tip), "Save (Ctrl+S)")

	// A press hides it; resting longer does not bring it back.
	gler.pointer_down(ui, center)
	gler.pointer_up(ui, center)
	gler.step_clock(ui, 1000)
	gler.update(ui)
	_, shown = tooltip_node(ui)
	testing.expect(t, !shown)

	// Leaving to a node without a tooltip and coming back starts it over.
	pr := gler.rect(ui, gler.find(ui, "plain"))
	gler.pointer_move(ui, {pr.x + 2, pr.y + 2})
	gler.pointer_move(ui, center)
	gler.step_clock(ui, 500)
	gler.update(ui)
	_, shown = tooltip_node(ui)
	testing.expect(t, shown)

	// Removing the node removes its tooltip.
	gler.remove(ui, save)
	gler.update(ui)
	_, shown = tooltip_node(ui)
	testing.expect(t, !shown)
}

@(test)
tooltip_flips_above_near_the_bottom :: proc(t: ^testing.T) {
	commands := `
hover #low
clock step 500
expect tooltip "At the bottom"
`
	ui := gler.create({size = {300, 100}, quiet = true, ignore_args = true, no_window = true, commands_name = "tip.txt", commands = commands})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "test.css", "#root { flex: 1; justify-content: flex-end; align-items: center }")
	gler.mount(ui, gler.col(id = "root", children = {gler.button("Low", Msg.Inc, id = "low", tooltip = "At the bottom")}))
	for gler.wait(ui) do _ = gler.poll(ui)
	testing.expect_value(t, gler.run_failure(ui), "")
	tip, ok := tooltip_node(ui)
	testing.expect(t, ok)
	low := gler.rect(ui, gler.find(ui, "low"))
	tr := gler.rect(ui, tip)
	testing.expect_value(t, tr.y + tr.h, low.y - 6)
}

// The tooltip sits below its owner where scrolling has put it, and follows
// scrolls while the pointer stays on the owner.
@(test)
tooltip_follows_a_scrolled_owner :: proc(t: ^testing.T) {
	ui := new_ui(`
#list { height: 100px; overflow: auto; flex-shrink: 0 }
#pad { height: 100px; flex-shrink: 0 }
#owner { height: 200px; flex-shrink: 0 }
#after { height: 400px; flex-shrink: 0 }
`, {300, 700})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.col(id = "list", children = {gler.col(id = "pad"), gler.text("Owner", id = "owner", tooltip = "Tip"), gler.col(id = "after")}),
	}))
	gler.update(ui)
	list, owner := gler.find(ui, "list"), gler.find(ui, "owner")
	testing.expect(t, gler.scroll_to(ui, list, {0, 40}))
	gler.update(ui)
	gler.pointer_move(ui, {10, 80}) // inside the visible part of the owner
	gler.step_clock(ui, 600)
	gler.update(ui)
	tip, ok := tooltip_node(ui)
	testing.expect(t, ok)
	owner_r := gler.rect(ui, owner)
	testing.expect_value(t, owner_r.y, 60)
	testing.expect_value(t, gler.rect(ui, tip).y, owner_r.y + owner_r.h + 6)

	testing.expect(t, gler.scroll_to(ui, list, {0, 90}))
	gler.update(ui)
	tip, ok = tooltip_node(ui)
	testing.expect(t, ok, "the pointer is still on the owner")
	owner_r = gler.rect(ui, owner)
	testing.expect_value(t, owner_r.y, 10)
	testing.expect_value(t, gler.rect(ui, tip).y, owner_r.y + owner_r.h + 6)
}

// An owner hidden by its style before its tooltip's delay ends shows none
// and leaves nothing to wake for; hidden while the tooltip shows, the
// tooltip goes.
@(test)
tooltip_of_a_hidden_owner_stops_waiting_and_goes :: proc(t: ^testing.T) {
	for shown_first in ([]bool{false, true}) {
		ui := new_ui("#root { padding: 40px; align-items: flex-start } .gone { display: none }", {400, 300})
		gler.mount(ui, gler.col(id = "root", children = {gler.button("Save", Msg.Inc, id = "save", tooltip = "Save the file")}))
		save := gler.find(ui, "save")
		gler.update(ui)
		r := gler.rect(ui, save)
		gler.pointer_move(ui, {r.x + r.w / 2, r.y + r.h / 2})
		if shown_first {
			gler.step_clock(ui, 500)
			gler.update(ui)
			_, ok := tooltip_node(ui)
			testing.expect(t, ok, "the tooltip shows before the owner is hidden")
		} else {
			gler.step_clock(ui, 200)
		}
		gler.set_class(ui, save, "gone", true)
		gler.step_clock(ui, 1000)
		gler.update(ui)
		_, ok := tooltip_node(ui)
		testing.expectf(t, !ok, "shown first %v: a tooltip shows for a hidden owner", shown_first)
		// Nothing left to wake for (tooltip_next_ms is -1 on a running clock).
		testing.expectf(t, !gler.is_valid(ui, ui.tip_owner) || ui.tip_dismissed, "shown first %v: the tooltip still waits", shown_first)
		// Shown again and hovered anew, it works.
		gler.set_class(ui, save, "gone", false)
		gler.update(ui)
		gler.pointer_move(ui, {1, 1})
		gler.pointer_move(ui, {r.x + r.w / 2, r.y + r.h / 2})
		gler.step_clock(ui, 500)
		gler.update(ui)
		_, ok = tooltip_node(ui)
		testing.expectf(t, ok, "shown first %v: no tooltip after hovering again", shown_first)
		gler.destroy(ui)
	}
}

// What a layout moves under a pointer that rests is hovered, but its tooltip
// does not take the place of the focused node's, nor come back after a press
// for what the app built anew there. A finger that tapped hovers nothing later.
@(test)
tooltip_does_not_follow_a_layout :: proc(t: ^testing.T) {
	CSS :: "button, .r { width: 100px; height: 30px; flex: none } .r:hover { background: #ff0000 }"
	build :: proc(ui: ^gler.UI) -> (box: gler.Node) {
		gler.mount(ui, gler.col(ref = &box, children = {gler.button("A", Msg.Inc, id = "a", tooltip = "Tip a"), gler.button("B", Msg.Inc, id = "b", tooltip = "Tip b"), gler.col(class = "r", id = "c")}))
		gler.update(ui)
		gler.step_clock(ui, 0)
		return
	}
	wait :: proc(ui: ^gler.UI) {
		for _ in 0 ..< 12 {
			gler.step_clock(ui, 100)
			gler.update(ui)
		}
	}
	{
		ui := new_ui(CSS)
		defer gler.destroy(ui)
		build(ui)
		gler.pointer_move(ui, {20, 15})
		gler.key_down(ui, .Tab)
		gler.key_down(ui, .Tab)
		testing.expect(t, ui.focused == gler.find(ui, "b"))
		wait(ui) // (building the tooltip lays out)
		tip, ok := tooltip_node(ui)
		testing.expect(t, ok)
		if ok do testing.expect_value(t, gler.get_text(ui, tip), "Tip b")
	}
	{
		ui := new_ui(CSS)
		defer gler.destroy(ui)
		box := build(ui)
		gler.click(ui, gler.find(ui, "a"))
		gler.remove(ui, gler.find(ui, "a"))
		gler.insert_at(ui, box, 0, gler.button("A", Msg.Inc, id = "a", tooltip = "Tip a"))
		wait(ui)
		_, ok := tooltip_node(ui)
		testing.expect(t, !ok, "a tooltip after a press, though the pointer rests")
		gler.pointer_move(ui, {21, 15})
		wait(ui)
		_, ok = tooltip_node(ui)
		testing.expect(t, ok)
	}
	{
		ui := new_ui(CSS)
		defer gler.destroy(ui)
		build(ui)
		gler.touch_down(ui, {20, 45})
		gler.touch_up(ui, {20, 45})
		gler.remove(ui, gler.find(ui, "b"))
		gler.update(ui)
		testing.expect(t, gler.computed_style(ui, gler.find(ui, "c")).background != RED, "hovered by a finger that is gone")
	}
}

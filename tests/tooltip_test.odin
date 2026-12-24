package skald_tests

import "core:strings"
import "core:testing"
import sk "../skald"

tooltip_node :: proc(ui: ^sk.UI) -> (sk.Node, bool) {
	for c in sk.children(ui, sk.root(ui)) do if sk.node_kind(ui, c) == .Tooltip do return c, true
	return {}, false
}

@(test)
tooltip_shows_after_the_delay :: proc(t: ^testing.T) {
	ui := new_ui("#root { padding: 40px; align-items: flex-start }", {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.button("Save", Msg.Inc, id = "save", tooltip = "Save the file"),
		sk.text("Plain", id = "plain"),
	}))
	save := sk.find(ui, "save")
	sk.update(ui)
	r := sk.rect(ui, save)
	center := [2]f32{r.x + r.w / 2, r.y + r.h / 2}

	// The clock is paused (no window): nothing shows until it moves 500ms.
	sk.pointer_move(ui, center)
	sk.step_clock(ui, 499)
	sk.update(ui)
	_, shown := tooltip_node(ui)
	testing.expect(t, !shown)
	sk.step_clock(ui, 1)
	sk.update(ui)
	tip, ok := tooltip_node(ui)
	testing.expect(t, ok)
	testing.expect_value(t, sk.get_text(ui, tip), "Save the file")
	// Below the button, centered on it.
	tr := sk.rect(ui, tip)
	testing.expect_value(t, tr.y, r.y + r.h + 6)
	testing.expect_value(t, tr.x + tr.w / 2, r.x + r.w / 2)
	// The pointer passes through it.
	under, _ := sk.node_at(ui, {tr.x + tr.w / 2, tr.y + tr.h / 2})
	testing.expect(t, under != tip)
	tree := sk.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, `button #save "Save" tooltip="Save the file"`) && strings.contains(tree, `tooltip "Save the file"`), "tree:\n%s", tree)

	// The app changes the text while it shows.
	sk.set_tooltip(ui, save, "Save (Ctrl+S)")
	testing.expect_value(t, sk.get_text(ui, tip), "Save (Ctrl+S)")

	// A press hides it; resting longer does not bring it back.
	sk.pointer_down(ui, center)
	sk.pointer_up(ui, center)
	sk.step_clock(ui, 1000)
	sk.update(ui)
	_, shown = tooltip_node(ui)
	testing.expect(t, !shown)

	// Leaving to a node without a tooltip and coming back starts it over.
	pr := sk.rect(ui, sk.find(ui, "plain"))
	sk.pointer_move(ui, {pr.x + 2, pr.y + 2})
	sk.pointer_move(ui, center)
	sk.step_clock(ui, 500)
	sk.update(ui)
	_, shown = tooltip_node(ui)
	testing.expect(t, shown)

	// Removing the node removes its tooltip.
	sk.remove(ui, save)
	sk.update(ui)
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
	ui := sk.create({size = {300, 100}, quiet = true, ignore_args = true, no_window = true, commands_name = "tip.txt", commands = commands})
	defer sk.destroy(ui)
	sk.add_stylesheet(ui, "test.css", "#root { flex: 1; justify-content: flex-end; align-items: center }")
	sk.mount(ui, sk.col(id = "root", children = {sk.button("Low", Msg.Inc, id = "low", tooltip = "At the bottom")}))
	for sk.wait(ui) do _ = sk.poll(ui)
	testing.expect_value(t, sk.run_failure(ui), "")
	tip, ok := tooltip_node(ui)
	testing.expect(t, ok)
	low := sk.rect(ui, sk.find(ui, "low"))
	tr := sk.rect(ui, tip)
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.col(id = "list", children = {sk.col(id = "pad"), sk.text("Owner", id = "owner", tooltip = "Tip"), sk.col(id = "after")}),
	}))
	sk.update(ui)
	list, owner := sk.find(ui, "list"), sk.find(ui, "owner")
	testing.expect(t, sk.scroll_to(ui, list, {0, 40}))
	sk.update(ui)
	sk.pointer_move(ui, {10, 80}) // inside the visible part of the owner
	sk.step_clock(ui, 600)
	sk.update(ui)
	tip, ok := tooltip_node(ui)
	testing.expect(t, ok)
	owner_r := sk.rect(ui, owner)
	testing.expect_value(t, owner_r.y, 60)
	testing.expect_value(t, sk.rect(ui, tip).y, owner_r.y + owner_r.h + 6)

	testing.expect(t, sk.scroll_to(ui, list, {0, 90}))
	sk.update(ui)
	tip, ok = tooltip_node(ui)
	testing.expect(t, ok, "the pointer is still on the owner")
	owner_r = sk.rect(ui, owner)
	testing.expect_value(t, owner_r.y, 10)
	testing.expect_value(t, sk.rect(ui, tip).y, owner_r.y + owner_r.h + 6)
}

// An owner hidden by its style before its tooltip's delay ends shows none
// and leaves nothing to wake for; hidden while the tooltip shows, the
// tooltip goes.
@(test)
tooltip_of_a_hidden_owner_stops_waiting_and_goes :: proc(t: ^testing.T) {
	for shown_first in ([]bool{false, true}) {
		ui := new_ui("#root { padding: 40px; align-items: flex-start } .gone { display: none }", {400, 300})
		sk.mount(ui, sk.col(id = "root", children = {sk.button("Save", Msg.Inc, id = "save", tooltip = "Save the file")}))
		save := sk.find(ui, "save")
		sk.update(ui)
		r := sk.rect(ui, save)
		sk.pointer_move(ui, {r.x + r.w / 2, r.y + r.h / 2})
		if shown_first {
			sk.step_clock(ui, 500)
			sk.update(ui)
			_, ok := tooltip_node(ui)
			testing.expect(t, ok, "the tooltip shows before the owner is hidden")
		} else {
			sk.step_clock(ui, 200)
		}
		sk.set_class(ui, save, "gone", true)
		sk.step_clock(ui, 1000)
		sk.update(ui)
		_, ok := tooltip_node(ui)
		testing.expectf(t, !ok, "shown first %v: a tooltip shows for a hidden owner", shown_first)
		// Nothing left to wake for (tooltip_next_ms is -1 on a running clock).
		testing.expectf(t, !sk.is_valid(ui, ui.tip_owner) || ui.tip_dismissed, "shown first %v: the tooltip still waits", shown_first)
		// Shown again and hovered anew, it works.
		sk.set_class(ui, save, "gone", false)
		sk.update(ui)
		sk.pointer_move(ui, {1, 1})
		sk.pointer_move(ui, {r.x + r.w / 2, r.y + r.h / 2})
		sk.step_clock(ui, 500)
		sk.update(ui)
		_, ok = tooltip_node(ui)
		testing.expectf(t, ok, "shown first %v: no tooltip after hovering again", shown_first)
		sk.destroy(ui)
	}
}

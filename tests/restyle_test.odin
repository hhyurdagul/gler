package skald_tests

import "core:testing"
import sk "../skald"

// Partial restyles (only the subtrees a change can affect) must give the
// styles a full pass would.
@(test)
restyle_matches_a_full_pass :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { --accent: #00ff00 }
.row { --mark: #ff0000; padding: 2px }
.row.done .label { color: var(--mark) }
.row .label { color: #000000 }
.row:focus-within { background: #0000ff }
.row:last-child { border: 1px solid #000000 }
.row:first-child .label { background: var(--accent) }
.row:hover { padding: 10px }
`, {300, 300})
	defer sk.destroy(ui)
	list := sk.mount(ui, sk.col(id = "root", children = {
		sk.row(id = "a", class = "row", children = {sk.text("A", id = "la", class = "label"), sk.input(id = "ia")}),
		sk.row(id = "b", class = "row", children = {sk.text("B", id = "lb", class = "label"), sk.input(id = "ib")}),
	}))
	sk.update(ui)
	style :: proc(ui: ^sk.UI, id: string) -> sk.Style {return sk.computed_style(ui, sk.find(ui, id))}

	// A class on an ancestor reaches the descendant selector and its var().
	sk.set_class(ui, sk.find(ui, "b"), "done", true)
	sk.update(ui)
	testing.expect_value(t, style(ui, "lb").color, [4]u8{255, 0, 0, 255})
	testing.expect_value(t, style(ui, "la").color, [4]u8{0, 0, 0, 255})

	// :focus-within follows focus from one row to the other.
	sk.focus(ui, sk.find(ui, "ia"))
	sk.update(ui)
	testing.expect_value(t, style(ui, "a").background, [4]u8{0, 0, 255, 255})
	sk.focus(ui, sk.find(ui, "ib"))
	sk.update(ui)
	testing.expect_value(t, style(ui, "a").background, [4]u8{})
	testing.expect_value(t, style(ui, "b").background, [4]u8{0, 0, 255, 255})

	// Appending moves :last-child; removing the first moves :first-child.
	sk.add(ui, list, sk.row(id = "c", class = "row", children = {sk.text("C", id = "lc", class = "label")}))
	sk.update(ui)
	testing.expect_value(t, style(ui, "b").border_width, [4]f32{})
	testing.expect_value(t, style(ui, "c").border_width, [4]f32{1, 1, 1, 1})
	sk.remove(ui, sk.find(ui, "a"))
	sk.update(ui)
	testing.expect_value(t, style(ui, "lb").background, [4]u8{0, 255, 0, 255})

	// A state that changes layout still relayouts: hover grows the padding.
	before := sk.rect(ui, sk.find(ui, "lc"))
	r := sk.rect(ui, sk.find(ui, "c"))
	sk.pointer_move(ui, {r.x + 1, r.y + 1})
	sk.update(ui)
	after := sk.rect(ui, sk.find(ui, "lc"))
	testing.expect_value(t, after.x - before.x, 8)
}

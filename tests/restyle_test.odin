package skald_tests

import "core:testing"
import sk "../skald"
import "../skald/raster"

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

// A child added to an :empty element ends its :empty, which reaches the
// element's own later siblings through `+` and `~`.
@(test)
adding_a_child_restyles_siblings_of_an_empty_element :: proc(t: ^testing.T) {
	ui := new_ui(`
.box:empty + .hint { color: #ff0000 }
.box:empty ~ .later { color: #00ff00 }
`, {300, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "col", children = {
		sk.row(id = "box", class = "box"),
		sk.text("hint", id = "hint", class = "hint"),
		sk.text("later", id = "later", class = "later"),
	}))
	sk.update(ui)
	color :: proc(ui: ^sk.UI, id: string) -> [4]u8 {return sk.computed_style(ui, sk.find(ui, id)).color}
	empty_hint, empty_later := color(ui, "hint"), color(ui, "later")
	testing.expect_value(t, empty_hint, [4]u8{255, 0, 0, 255})
	testing.expect_value(t, empty_later, [4]u8{0, 255, 0, 255})

	sk.add(ui, sk.find(ui, "box"), sk.text("child", id = "child"))
	sk.update(ui)
	testing.expect(t, color(ui, "hint") != empty_hint, "`:empty + .hint` stopped matching")
	testing.expect(t, color(ui, "later") != empty_later, "`:empty ~ .later` stopped matching")

	// Emptied again, the rules match again.
	sk.remove(ui, sk.find(ui, "child"))
	sk.update(ui)
	testing.expect_value(t, color(ui, "hint"), empty_hint)
	testing.expect_value(t, color(ui, "later"), empty_later)
}

// A tooltip is a last child of the window while it shows: hiding it makes the
// previous child :last-child again.
@(test)
hiding_a_tooltip_restyles_root_children :: proc(t: ^testing.T) {
	ui := new_ui(":root > :nth-last-child(1) { background: #ff0000 }", {300, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.button("A", Msg.Inc, id = "a", tooltip = "tip"))
	sk.mount(ui, sk.button("B", Msg.Inc, id = "b"))
	sk.mount(ui, sk.button("C", Msg.Inc, id = "c"))
	sk.update(ui)
	background :: proc(ui: ^sk.UI, id: string) -> [4]u8 {return sk.computed_style(ui, sk.find(ui, id)).background}
	red := [4]u8{255, 0, 0, 255}
	testing.expect_value(t, background(ui, "c"), red)

	ra := sk.rect(ui, sk.find(ui, "a"))
	sk.pointer_move(ui, {ra.x + 2, ra.y + 2})
	sk.step_clock(ui, 600)
	sk.update(ui)
	_, shown := tooltip_node(ui)
	testing.expect(t, shown, "the tooltip shows")
	testing.expect(t, background(ui, "c") != red, "the tooltip is the last child now")

	rb := sk.rect(ui, sk.find(ui, "b"))
	sk.pointer_move(ui, {rb.x + 2, rb.y + 2})
	sk.update(ui)
	_, shown = tooltip_node(ui)
	testing.expect(t, !shown, "the tooltip hid")
	testing.expect_value(t, background(ui, "c"), red)
}

// Removing a subtree that holds keyboard focus blurs it while the tree is
// whole: the ancestors that stay lose :focus-within, however far up.
@(test)
removing_the_focused_node_drops_focus_within :: proc(t: ^testing.T) {
	ui := new_ui(`col:focus-within { height: 40px }`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "outer", children = {sk.col(id = "p", children = {sk.col(id = "q", children = {sk.button("go", Msg.Inc, id = "b")})})}))
	sk.update(ui)
	testing.expect(t, sk.focus(ui, sk.find(ui, "b")), "focus")
	sk.update(ui)
	height :: proc(ui: ^sk.UI, id: string) -> sk.Length {return sk.computed_style(ui, sk.find(ui, id)).height}
	testing.expect_value(t, height(ui, "outer"), sk.Length{40, .Px})
	sk.remove(ui, sk.find(ui, "q")) // the focused button goes with it
	sk.update(ui)
	_, has_focus := sk.focused(ui)
	testing.expect(t, !has_focus, "blurred")
	testing.expect_value(t, height(ui, "p"), sk.Length{})
	testing.expect_value(t, height(ui, "outer"), sk.Length{})
}

// Layers under a root that is not displayed must not paint: the render after
// hiding the root equals a UI built hidden from the start.
@(test)
hiding_the_root_hides_its_layers :: proc(t: ^testing.T) {
	css := `
:root { background: #ffffff }
:root.gone { display: none }
#box { position: absolute; left: 20px; top: 20px; width: 60px; height: 60px; background: #ff0000 }
`
	build :: proc(ui: ^sk.UI) {
		sk.mount(ui, sk.col(id = "page", children = {sk.col(id = "box")}))
	}
	a := new_ui(css, {120, 120})
	defer sk.destroy(a)
	build(a)
	shown := sk.render(a)
	defer raster.destroy_canvas(&shown)
	testing.expect_value(t, raster.pixel(&shown, 40, 40), [4]u8{255, 0, 0, 255})
	sk.set_class(a, sk.root(a), "gone", true)
	hidden := sk.render(a)
	defer raster.destroy_canvas(&hidden)

	b := new_ui(css, {120, 120})
	defer sk.destroy(b)
	build(b)
	sk.set_class(b, sk.root(b), "gone", true)
	fresh := sk.render(b)
	defer raster.destroy_canvas(&fresh)

	testing.expect_value(t, raster.pixel(&hidden, 40, 40) == [4]u8{255, 0, 0, 255}, false)
	same := len(hidden.pixels) == len(fresh.pixels)
	for p, k in hidden.pixels do if same && p != fresh.pixels[k] do same = false
	testing.expect(t, same, "hiding the root after showing it differs from hiding it first")
}

// A transform (or filter, backdrop-filter, will-change: transform) makes its
// box the containing block of its absolute descendants: toggling one moves
// them, so layout runs again.
@(test)
restyle_containing_block_modifiers_relayout :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { padding: 20px }
#box { width: 200px; height: 100px; margin-left: 50px }
#pin { position: absolute; left: 10px; top: 10px; width: 10px; height: 10px }
.t #box { transform: translate(0, 0) }
.f #box { filter: blur(0.5px) }
.b #box { backdrop-filter: blur(0.5px) }
.w #box { will-change: transform }
`, {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "box", children = {sk.col(id = "pin")})}))
	sk.update(ui)
	before := sk.rect(ui, sk.find(ui, "pin"))
	for class in ([]string{"t", "f", "b", "w"}) {
		sk.set_class(ui, sk.root(ui), class, true)
		sk.update(ui)
		in_box := sk.rect(ui, sk.find(ui, "pin"))
		box := sk.rect(ui, sk.find(ui, "box"))
		testing.expectf(t, in_box.x == box.x + 10 && in_box.y == box.y + 10, ".%s: pin %v is not placed in the box %v", class, in_box, box)
		testing.expectf(t, in_box != before, ".%s: pin did not move", class)
		sk.set_class(ui, sk.root(ui), class, false)
		sk.update(ui)
		testing.expectf(t, sk.rect(ui, sk.find(ui, "pin")) == before, ".%s off: pin is back", class)
	}
}

// The root's own rem is its computed font size for everything but its own
// font-size, which takes the initial one.
@(test)
restyle_rem_on_the_root :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { font-size: 10px; padding: 2rem }
#a { width: 5rem; height: 1rem }
`, {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "a"))
	sk.update(ui)
	root := sk.computed_style(ui, sk.root(ui))
	testing.expect_value(t, root.padding, [4]f32{20, 20, 20, 20})
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "a")).w, 50)

	ui2 := new_ui(`:root { font-size: 2rem }`)
	defer sk.destroy(ui2)
	sk.mount(ui2, sk.col())
	sk.update(ui2)
	testing.expect_value(t, sk.computed_style(ui2, sk.root(ui2)).font_size, 32)
}

// An animated root font-size carries rem with it.
@(test)
restyle_rem_follows_an_animated_root_font_size :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { font-size: 10px; transition: font-size 100ms linear }
:root.big { font-size: 30px }
#a { width: 1rem; height: 10px }
`, {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "a"))
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "a")).w, 10)
	sk.set_class(ui, sk.root(ui), "big", true)
	sk.update(ui)
	sk.step_clock(ui, 50)
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "a")).w, 20)
	sk.settle_clock(ui)
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "a")).w, 30)
}

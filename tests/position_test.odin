package skald_tests

import "core:testing"
import sk "../skald"
import raster "../skald/raster"

@(private = "file")
at :: proc(ui: ^sk.UI, pos: [2]f32) -> string {
	n, ok := sk.node_at(ui, pos)
	return sk.node_id(ui, n) if ok else ""
}

@(test)
absolute_and_relative_boxes :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { padding: 10px; align-items: flex-start }
#box { position: relative; width: 200px; height: 100px; padding: 5px; border: 1px solid #000000 }
#first { height: 20px; width: 50px }
#pin { position: absolute; top: 10px; right: 10px; width: 40px; height: 30px }
#bar { position: absolute; left: 0; right: 0; bottom: 0; height: 10px }
#second { height: 20px; width: 50px }
#nudge { position: relative; top: 5px; left: 7px; width: 30px; height: 10px }
#inner { width: 10px; height: 4px }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.col(id = "box", children = {
			sk.col(id = "first"),
			sk.col(id = "pin"),
			sk.col(id = "bar"),
			sk.col(id = "second"),
		}),
		sk.col(id = "nudge", children = {sk.col(id = "inner")}),
	}))
	sk.update(ui)
	// Out of the flow: #second follows #first directly.
	expect_rect(t, ui, "first", {16, 16, 50, 20})
	expect_rect(t, ui, "second", {16, 36, 50, 20})
	// Placed in #box's padding box (border 1px at 10,10; 200x100 border box).
	expect_rect(t, ui, "pin", {11 + 198 - 10 - 40, 11 + 10, 40, 30})
	expect_rect(t, ui, "bar", {11, 11 + 98 - 10, 198, 10}) // left + right: stretched
	// relative: shifted with its subtree; the flow keeps its place.
	expect_rect(t, ui, "nudge", {10 + 7, 110 + 5, 30, 10})
	expect_rect(t, ui, "inner", {10 + 7, 110 + 5, 10, 4})
	// The positioned box is on top of the flow where they overlap.
	testing.expect_value(t, at(ui, {11 + 198 - 10 - 20, 11 + 10 + 5}), "pin")
}

@(test)
fixed_and_absolute_escape_scrolling :: proc(t: ^testing.T) {
	ui := new_ui(`
#list { height: 100px; overflow: auto }
.row { height: 40px; flex-shrink: 0 }
#popup { position: fixed; top: 150px; left: 0; width: 80px; height: 30px }
#tip { position: absolute; top: 0; left: 0; width: 20px; height: 20px }
`, {300, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.col(id = "list", children = {
			sk.col(class = "row"), sk.col(class = "row"), sk.col(class = "row"), sk.col(class = "row"),
			sk.col(id = "popup"), // fixed: in the window, outside the list's clip
			sk.col(id = "tip"),   // absolute, containing block = the window: not clipped or scrolled by #list
		}),
	}))
	sk.update(ui)
	expect_rect(t, ui, "popup", {0, 150, 80, 30})
	testing.expect_value(t, at(ui, {40, 165}), "popup") // visible and hit, though below the list's box
	testing.expect(t, sk.pointer_wheel(ui, {10, 50}, {0, 30}))
	expect_rect(t, ui, "popup", {0, 150, 80, 30}) // the list scrolled; fixed boxes do not move
	expect_rect(t, ui, "tip", {0, 0, 20, 20})

	// With the list as containing block, the absolute box scrolls and clips with it.
	sk.add_stylesheet(ui, "cb.css", `#list { position: relative }`)
	sk.update(ui)
	expect_rect(t, ui, "tip", {0, -30, 20, 20})
}

@(test)
z_index_orders_layers :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
#root { flex: 1 }
#flow { width: 100px; height: 100px; background: #00ff00 }
.layer { position: absolute; top: 20px; left: 20px; width: 50px; height: 50px }
#low { background: #ff0000; z-index: 2 }
#high { background: #0000ff; z-index: 5 }
#under { background: #000000; z-index: -1; top: 0; left: 0; width: 150px; height: 150px }
`, {200, 200})
	defer sk.destroy(ui)
	// #high comes first in the tree but has the higher z-index.
	sk.mount(ui, sk.col(id = "root", children = {
		sk.col(id = "flow"),
		sk.col(id = "high", class = "layer"),
		sk.col(id = "low", class = "layer"),
		sk.col(id = "under"),
	}))
	sk.update(ui)
	testing.expect_value(t, at(ui, {30, 30}), "high")
	testing.expect_value(t, at(ui, {50, 90}), "flow")   // above the negative layer
	// A negative z-index layer paints under the flow's boxes: #root's
	// (transparent) box covers it for the pointer, as in browsers.
	testing.expect_value(t, at(ui, {120, 120}), "root")
	canvas := sk.render(ui)
	defer raster.destroy_canvas(&canvas)
	testing.expect_value(t, raster.pixel(&canvas, 30, 30), [4]u8{0, 0, 255, 255})
	testing.expect_value(t, raster.pixel(&canvas, 50, 90), [4]u8{0, 255, 0, 255})
	testing.expect_value(t, raster.pixel(&canvas, 120, 120), [4]u8{0, 0, 0, 255})
	testing.expect_value(t, raster.pixel(&canvas, 180, 180), [4]u8{255, 255, 255, 255})
}

@(test)
position_values :: proc(t: ^testing.T) {
	ui := new_ui(`#a { position: absolute; inset: 1px 2px }`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.col(id = "a")}))
	sk.update(ui)
	s := sk.computed_style(ui, sk.find(ui, "a"))
	testing.expect_value(t, s.position, sk.Position.Absolute)
	testing.expect_value(t, s.inset, [4]sk.Length{{1, .Px}, {2, .Px}, {1, .Px}, {2, .Px}})
	errs := sk.add_stylesheet(ui, "bad.css", `#a { z-index: 1.5 }`)
	testing.expect_value(t, len(errs), 1)
}

// Percentage margins and paddings of an absolute box are of its containing
// block's width, not of its parent's.
@(test)
absolute_percent_margin_resolves_against_the_containing_block :: proc(t: ^testing.T) {
	ui := new_ui(`
#cb { position: relative; width: 200px; height: 100px }
#p { width: 100px; height: 50px }
#a { position: absolute; left: 0; top: 0; width: 20px; height: 10px; margin-left: 10% }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "wrap", children = {sk.col(id = "cb", children = {sk.col(id = "p", children = {sk.col(id = "a")})})}))
	sk.update(ui)
	cb := sk.rect(ui, sk.find(ui, "cb"))
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "a")).x, cb.x + 20)
}

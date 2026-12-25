package gler_tests

import "core:testing"
import "../gler"
import raster "../gler/raster"

@(private = "file")
at :: proc(ui: ^gler.UI, pos: [2]f32) -> string {
	n, ok := gler.node_at(ui, pos)
	return gler.node_id(ui, n) if ok else ""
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
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.col(id = "box", children = {
			gler.col(id = "first"),
			gler.col(id = "pin"),
			gler.col(id = "bar"),
			gler.col(id = "second"),
		}),
		gler.col(id = "nudge", children = {gler.col(id = "inner")}),
	}))
	gler.update(ui)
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
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.col(id = "list", children = {
			gler.col(class = "row"), gler.col(class = "row"), gler.col(class = "row"), gler.col(class = "row"),
			gler.col(id = "popup"), // fixed: in the window, outside the list's clip
			gler.col(id = "tip"),   // absolute, containing block = the window: not clipped or scrolled by #list
		}),
	}))
	gler.update(ui)
	expect_rect(t, ui, "popup", {0, 150, 80, 30})
	testing.expect_value(t, at(ui, {40, 165}), "popup") // visible and hit, though below the list's box
	testing.expect(t, gler.pointer_wheel(ui, {10, 50}, {0, 30}))
	expect_rect(t, ui, "popup", {0, 150, 80, 30}) // the list scrolled; fixed boxes do not move
	expect_rect(t, ui, "tip", {0, 0, 20, 20})

	// With the list as containing block, the absolute box scrolls and clips with it.
	gler.add_stylesheet(ui, "cb.css", `#list { position: relative }`)
	gler.update(ui)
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
	defer gler.destroy(ui)
	// #high comes first in the tree but has the higher z-index.
	gler.mount(ui, gler.col(id = "root", children = {
		gler.col(id = "flow"),
		gler.col(id = "high", class = "layer"),
		gler.col(id = "low", class = "layer"),
		gler.col(id = "under"),
	}))
	gler.update(ui)
	testing.expect_value(t, at(ui, {30, 30}), "high")
	testing.expect_value(t, at(ui, {50, 90}), "flow")   // above the negative layer
	// A negative z-index layer paints under the flow's boxes: #root's
	// (transparent) box covers it for the pointer, as in browsers.
	testing.expect_value(t, at(ui, {120, 120}), "root")
	canvas := gler.render(ui)
	defer raster.destroy_canvas(&canvas)
	testing.expect_value(t, raster.pixel(&canvas, 30, 30), [4]u8{0, 0, 255, 255})
	testing.expect_value(t, raster.pixel(&canvas, 50, 90), [4]u8{0, 255, 0, 255})
	testing.expect_value(t, raster.pixel(&canvas, 120, 120), [4]u8{0, 0, 0, 255})
	testing.expect_value(t, raster.pixel(&canvas, 180, 180), [4]u8{255, 255, 255, 255})
}

@(test)
position_values :: proc(t: ^testing.T) {
	ui := new_ui(`#a { position: absolute; inset: 1px 2px }`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "a")}))
	gler.update(ui)
	s := gler.computed_style(ui, gler.find(ui, "a"))
	testing.expect_value(t, s.position, gler.Position.Absolute)
	testing.expect_value(t, s.inset, [4]gler.Length{{1, .Px}, {2, .Px}, {1, .Px}, {2, .Px}})
	errs := gler.add_stylesheet(ui, "bad.css", `#a { z-index: 1.5 }`)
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
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "wrap", children = {gler.col(id = "cb", children = {gler.col(id = "p", children = {gler.col(id = "a")})})}))
	gler.update(ui)
	cb := gler.rect(ui, gler.find(ui, "cb"))
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "a")).x, cb.x + 20)
}

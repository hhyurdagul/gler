package skald_tests

import "core:testing"
import sk "../skald"
import raster "../skald/raster"

// Bugs found by a review of the painting, the two renderers and the image
// formats.

// `right calc(...)`: an offset from the far edge counts back whatever units
// it mixes, so does one with min() and max(), which no sum holds.
@(test)
review_render_far_edge_calc_offsets :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #fff }
div { width: 100px; height: 40px }
#a { width: 100px; height: 40px; background: linear-gradient(#f00, #f00) right calc(10px + 1em) top 0px / 20px 20px no-repeat; font-size: 10px }
#b { width: 100px; height: 40px; background: linear-gradient(#f00, #f00) right min(5% + 6px, 1000px) bottom calc(50% - 5px) / 20px 20px no-repeat }
`, {120, 100})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.col(id = "a"), sk.col(id = "b")}))
	c := sk.render(ui, context.temp_allocator)
	red :: proc(c: ^raster.Canvas, r: sk.Rect) -> (box: [4]int) {
		box = {1000, 1000, -1, -1}
		for y in int(r.y) ..< int(r.y + r.h) do for x in int(r.x) ..< int(r.x + r.w) {
			if raster.pixel(c, x, y) != {255, 0, 0, 255} do continue
			box = {min(box[0], x), min(box[1], y), max(box[2], x + 1), max(box[3], y + 1)}
		}
		return
	}
	// 100 - 20 less 20px of offset; 5% of the 80px left is 4px: 10px.
	testing.expect_value(t, red(&c, sk.rect(ui, sk.find(ui, "a"))), [4]int{60, 0, 80, 20})
	testing.expect_value(t, red(&c, sk.rect(ui, sk.find(ui, "b"))), [4]int{70, 55, 90, 75})
}

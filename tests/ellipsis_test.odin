package skald_tests

import "core:testing"
import sk "../skald"
import raster "../skald/raster"

@(test)
text_overflow_ellipsis_and_clip :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff; color: #000000 }
#root { padding: 10px; gap: 10px; align-items: flex-start }
.box { width: 100px; white-space: pre; overflow: hidden; flex-shrink: 0 }
#dots { text-overflow: ellipsis }
#plain { text-overflow: ellipsis; overflow: visible }
`, {300, 200})
	defer sk.destroy(ui)
	long := "A sentence much too long for the box"
	sk.mount(ui, sk.col(id = "root", children = {
		sk.text(long, id = "dots", class = "box"),
		sk.text(long, id = "cut", class = "box"),
		sk.text("Fits", id = "short", class = "box"),
	}))
	sk.update(ui)
	canvas := sk.render(ui)
	defer raster.destroy_canvas(&canvas)
	ink :: proc(c: ^raster.Canvas, r: sk.Rect, x0, x1: f32) -> int {
		n := 0
		for y in int(r.y) ..< int(r.y + r.h) do for x in int(x0) ..< int(x1) do if raster.pixel(c, x, y)[0] < 128 do n += 1
		return n
	}
	// Nothing paints past the box: both clip their own text.
	dots := sk.rect(ui, sk.find(ui, "dots"))
	cut := sk.rect(ui, sk.find(ui, "cut"))
	testing.expect_value(t, ink(&canvas, dots, dots.x + dots.w, 300), 0)
	testing.expect_value(t, ink(&canvas, cut, cut.x + cut.w, 300), 0)
	// The ellipsis line differs from the clipped one near the right edge.
	diff := 0
	for y in 0 ..< int(dots.h) do for x in int(dots.x + 70) ..< int(dots.x + dots.w) {
		if raster.pixel(&canvas, x, int(dots.y) + y) != raster.pixel(&canvas, x, int(cut.y) + y) do diff += 1
	}
	testing.expect(t, diff > 10)
	// Ellipsized text is not reported as cut off; plainly clipped text is.
	issues := sk.check_usability(ui, allocator = context.temp_allocator)
	for is in issues do testing.expect(t, is.node != sk.find(ui, "dots"))
	reported := false
	for is in issues do if is.node == sk.find(ui, "cut") && is.kind == .Cut_Off do reported = true
	testing.expect(t, reported)
	testing.expect_value(t, len(sk.style_errors(ui)), 0)
}

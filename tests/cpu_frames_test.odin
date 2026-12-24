package skald_tests

import "core:testing"
import sk "../skald"
import raster "../skald/raster"

// Groups nested so deep that their buffers would take more than the CPU
// renderer holds at once (70 of 600 × 600 px) are drawn in bands: no seam
// shows between them, and it stays what the box alone would be.
@(test)
cpu_deep_groups_are_drawn_in_bands :: proc(t: ^testing.T) {
	ui := new_ui(`:root { background: #fff } .g { width: 600px; height: 600px; opacity: .995; background: rgba(255, 0, 0, .02) }`, {600, 600})
	defer sk.destroy(ui)
	d := sk.col(class = "g")
	for _ in 0 ..< 70 {
		kid := make([]sk.Desc, 1, context.temp_allocator)
		kid[0] = d
		d = sk.col(class = "g", children = kid)
	}
	sk.mount(ui, d)
	c := sk.render(ui, context.temp_allocator)
	testing.expect(t, raster.pixel(&c, 0, 0).g < 200)
	for p, k in c.pixels do if p != c.pixels[0] {
		testing.expectf(t, false, "(%d, %d) is %v, not %v", k % c.w, k / c.w, p, c.pixels[0])
		return
	}
}

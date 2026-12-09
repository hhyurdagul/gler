package skald_tests

import "core:testing"
import sk "../skald"
import raster "../skald/raster"

@(test)
render_boxes_borders_and_radii :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #000000 }
#wrap { align-items: flex-start }
#box { width: 100px; height: 60px; margin: 10px; background: #ff0000; border: 4px solid #00ff00; border-radius: 20px }
#faded { width: 20px; height: 20px; background: #ffffff; opacity: 0.5 }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "wrap", children = {sk.col(id = "box"), sk.col(id = "faded")}))
	canvas := sk.render(ui)
	defer raster.destroy_canvas(&canvas)

	testing.expect_value(t, canvas.w, 400)
	testing.expect_value(t, canvas.h, 300)
	testing.expect_value(t, raster.pixel(&canvas, 5, 5), [4]u8{0, 0, 0, 255})         // window background
	testing.expect_value(t, raster.pixel(&canvas, 60, 40), [4]u8{255, 0, 0, 255})     // fill
	testing.expect_value(t, raster.pixel(&canvas, 60, 11), [4]u8{0, 255, 0, 255})     // top border
	testing.expect_value(t, raster.pixel(&canvas, 10, 10), [4]u8{0, 0, 0, 255})       // outside the rounded corner
	corner := raster.pixel(&canvas, 16, 15)                                           // on the outer arc
	testing.expectf(t, corner[1] > 0 && corner[1] < 255, "corner pixel %v should be anti-aliased", corner)
	testing.expect_value(t, raster.pixel(&canvas, 10, 90), [4]u8{128, 128, 128, 255}) // 50% white over black
}

@(test)
render_text_and_screenshots :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff; color: #000000 }
#root { align-items: flex-start; padding: 8px }
#label { font-size: 24px }
#btn { width: 80px }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.text("Skald", id = "label"), sk.button("Go", Msg.Inc, id = "btn")}))
	canvas := sk.render(ui)
	defer raster.destroy_canvas(&canvas)

	label := sk.rect(ui, sk.find(ui, "label"))
	btn := sk.rect(ui, sk.find(ui, "btn"))
	ink_inside, ink_outside := 0, 0
	for y in 0 ..< int(btn.y) {
		for x in 0 ..< 200 {
			p := raster.pixel(&canvas, x, y)
			if p[0] > 128 do continue
			fx, fy := f32(x), f32(y)
			if fx >= label.x && fx < label.x + label.w && fy >= label.y && fy < label.y + label.h {
				ink_inside += 1
			} else {
				ink_outside += 1
			}
		}
	}
	testing.expectf(t, ink_inside > 100, "expected glyph pixels inside the label, got %d", ink_inside)
	testing.expect_value(t, ink_outside, 0)

	png1, ok1 := sk.screenshot_png(ui, sk.find(ui, "btn"))
	defer delete(png1)
	png2, ok2 := sk.screenshot_png(ui, sk.find(ui, "btn"))
	defer delete(png2)
	testing.expect(t, ok1 && ok2)
	testing.expect(t, len(png1) > 24 && string(png1[1:4]) == "PNG")
	testing.expect(t, string(png1) == string(png2)) // deterministic
	// IHDR width (big endian) matches the button's snapped box.
	w := int(png1[16]) << 24 | int(png1[17]) << 16 | int(png1[18]) << 8 | int(png1[19])
	testing.expect_value(t, w, int(btn.w))
}

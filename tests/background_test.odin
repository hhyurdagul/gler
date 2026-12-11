package skald_tests

import "core:fmt"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

@(private = "file")
close :: proc(a, b: [4]u8, tol := 2) -> bool {
	for k in 0 ..< 4 do if abs(int(a[k]) - int(b[k])) > tol do return false
	return true
}

@(private = "file")
scene :: proc(css: string, size: [2]int = {200, 60}) -> ^sk.UI {
	ui := new_ui(fmt.tprintf(":root {{ background: #ffffff }} #root {{ align-items: flex-start }} %s", css), size)
	root := sk.mount(ui, sk.col(id = "root"))
	sk.add(ui, root, sk.col(id = "b"))
	sk.update(ui)
	return ui
}

@(test)
gradients_paint_their_stops :: proc(t: ^testing.T) {
	Case :: struct {
		css:  string,
		at:   [2]int,
		want: [4]u8,
	}
	cases := []Case {
		{"#b { width: 100px; height: 10px; background: linear-gradient(to right, #000, #fff) }", {0, 5}, {1, 1, 1, 255}},
		{"#b { width: 100px; height: 10px; background: linear-gradient(to right, #000, #fff) }", {50, 5}, {129, 129, 129, 255}},
		{"#b { width: 100px; height: 10px; background: linear-gradient(90deg, red 50%, blue 50%) }", {49, 5}, {255, 0, 0, 255}},
		{"#b { width: 100px; height: 10px; background: linear-gradient(90deg, red 50%, blue 50%) }", {50, 5}, {0, 0, 255, 255}},
		{"#b { width: 41px; height: 41px; background: radial-gradient(circle closest-side, #fff, #000) }", {20, 20}, {255, 255, 255, 255}},
		{"#b { width: 41px; height: 41px; background: radial-gradient(circle closest-side, #fff, #000) }", {0, 0}, {0, 0, 0, 255}},
		{"#b { width: 100px; height: 10px; background: repeating-linear-gradient(to right, #000 0 10px, #fff 10px 20px) }", {25, 5}, {0, 0, 0, 255}},
		{"#b { width: 100px; height: 10px; background: repeating-linear-gradient(to right, #000 0 10px, #fff 10px 20px) }", {35, 5}, {255, 255, 255, 255}},
		// A hint at 20% puts the halfway color there.
		{"#b { width: 100px; height: 10px; background: linear-gradient(to right, #000, 20%, #fff) }", {19, 5}, {124, 124, 124, 255}},
		// Conic: from the top, clockwise.
		{"#b { width: 40px; height: 40px; background: conic-gradient(red 0 25%, blue 0 50%, lime 0) }", {30, 10}, {255, 0, 0, 255}},
		{"#b { width: 40px; height: 40px; background: conic-gradient(red 0 25%, blue 0 50%, lime 0) }", {30, 30}, {0, 0, 255, 255}},
		{"#b { width: 40px; height: 40px; background: conic-gradient(red 0 25%, blue 0 50%, lime 0) }", {10, 30}, {0, 255, 0, 255}},
	}
	for c in cases {
		ui := scene(c.css)
		testing.expectf(t, len(sk.style_errors(ui)) == 0, "%s: %v", c.css, sk.style_errors(ui))
		canvas := sk.render(ui)
		got := raster.pixel(&canvas, c.at.x, c.at.y)
		testing.expectf(t, close(got, c.want, 4), "%s at %v: got %v, want %v", c.css, c.at, got, c.want)
		raster.destroy_canvas(&canvas)
		sk.destroy(ui)
	}
}

@(test)
background_tiles_position_and_clip :: proc(t: ^testing.T) {
	// A 2x2 red image, tiled.
	src := raster.make_canvas(2, 2, {255, 0, 0, 255})
	png, ok := raster.encode_png(&src, context.temp_allocator)
	raster.destroy_canvas(&src)
	testing.expect(t, ok)

	ui := new_ui(`
:root { background: #ffffff }
#root { align-items: flex-start; gap: 10px }
#tiles { width: 40px; height: 20px; background: url(dot) 0 0 / 4px 4px }
#corner { width: 40px; height: 40px; background: linear-gradient(#00f, #00f) right 5px bottom / 10px 10px no-repeat }
#clip { width: 40px; height: 40px; padding: 10px; border: 5px solid transparent; background: #0f0 content-box }
`, {200, 200})
	defer sk.destroy(ui)
	testing.expect_value(t, sk.add_image(ui, "dot", png), "")
	root := sk.mount(ui, sk.col(id = "root"))
	sk.add(ui, root, sk.col(id = "tiles"))
	sk.add(ui, root, sk.col(id = "corner"))
	sk.add(ui, root, sk.col(id = "clip"))
	sk.update(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	canvas := sk.render(ui)
	defer raster.destroy_canvas(&canvas)
	at :: proc(c: ^raster.Canvas, ui: ^sk.UI, id: string, dx, dy: f32) -> [4]u8 {
		r := sk.rect(ui, sk.find(ui, id))
		return raster.pixel(c, int(r.x + dx), int(r.y + dy))
	}
	// Repeated over the whole box.
	testing.expect(t, close(at(&canvas, ui, "tiles", 1, 1), {255, 0, 0, 255}))
	testing.expect(t, close(at(&canvas, ui, "tiles", 38, 18), {255, 0, 0, 255}))
	// One tile, 5px from the right, at the bottom.
	testing.expect(t, close(at(&canvas, ui, "corner", 30, 35), {0, 0, 255, 255}))
	testing.expect(t, close(at(&canvas, ui, "corner", 37, 35), {255, 255, 255, 255}))
	testing.expect(t, close(at(&canvas, ui, "corner", 30, 25), {255, 255, 255, 255}))
	// Color only in the content box.
	testing.expect(t, close(at(&canvas, ui, "clip", 7, 7), {255, 255, 255, 255}))
	testing.expect(t, close(at(&canvas, ui, "clip", 20, 20), {0, 255, 0, 255}))
}

@(test)
background_values_are_validated :: proc(t: ^testing.T) {
	good := []string {
		"background: none",
		"background: #fff",
		"background: url(a.png), linear-gradient(red, blue) center / cover no-repeat padding-box #eee",
		"background: url(\"a b.png\") left 10px top 5% / 20px auto repeat-x fixed",
		"background-image: radial-gradient(ellipse 40% 20% at right bottom, red, transparent), conic-gradient(from 45deg at 10px 20px, red, blue 90deg, red)",
		"background-image: repeating-radial-gradient(circle 10px, red, blue 2px 4px)",
		"background-position: right 10px bottom 20px, center",
		"background-position: center left 10px",
		"background-position: top 5px center",
		"background-size: contain, 50%, 10px 20px",
		"background-repeat: space round, repeat-y",
		"background-origin: content-box; background-clip: padding-box",
		"color: magenta; border-color: RebeccaPurple; outline-color: LightGoldenRodYellow",
	}
	bad := []string {
		"background: red, blue",
		"background: center / ",
		"background-image: linear-gradient(red)",
		"background-image: linear-gradient(to middle, red, blue)",
		"background-image: radial-gradient(circle 10% , red, blue)",
		"background-image: image-set(\"a.png\" 1x)",
		"background-position: 10px left",
		"background-position: center center left",
		"background-size: 10px 20px 30px",
		"background-repeat: tile",
		"background-clip: text",
		"background-attachment: local",
		"color: notacolor",
	}
	for decl in good {
		ui := new_ui(fmt.tprintf("#x {{ %s }}", decl), {100, 100})
		testing.expectf(t, len(sk.style_errors(ui)) == 0, "%s: %v", decl, sk.style_errors(ui))
		sk.destroy(ui)
	}
	for decl in bad {
		ui := new_ui(fmt.tprintf("#x {{ %s }}", decl), {100, 100})
		testing.expectf(t, len(sk.style_errors(ui)) == 1, "%s should fail once, got %v", decl, sk.style_errors(ui))
		sk.destroy(ui)
	}
}

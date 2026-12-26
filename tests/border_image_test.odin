package gler_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "../gler"
import raster "../gler/raster"

// A 30x30 image of nine 10px cells, each in four shades (so stretched,
// repeated, rounded and spaced slices differ).
@(private = "file")
nine_png :: proc() -> []byte {
	cells := [3][3][3]u8{{{255, 0, 0}, {0, 160, 0}, {0, 0, 255}}, {{255, 200, 0}, {255, 255, 255}, {160, 0, 160}}, {{0, 200, 200}, {90, 90, 90}, {255, 120, 0}}}
	shade := [2][2]f32{{1, 0.5}, {0.75, 0.25}}
	c := raster.make_canvas(30, 30, {}, context.temp_allocator)
	for y in 0 ..< 30 do for x in 0 ..< 30 {
		base := cells[y / 10][x / 10]
		f := shade[(y % 10) / 5][(x % 10) / 5]
		c.pixels[y * 30 + x] = {u8(f32(base[0]) * f), u8(f32(base[1]) * f), u8(f32(base[2]) * f), 255}
	}
	data, ok := raster.encode_png(&c, context.temp_allocator)
	assert(ok)
	return data
}

// Pixels Chromium paints for the same boxes (137x83 at 20,20).
@(test)
border_image_matches_chromium :: proc(t: ^testing.T) {
	Case :: struct {
		css: string,
		px:  [][5]int, // x, y in the box, r, g, b
	}
	cases := []Case {
		{`border: 10px solid; border-image: linear-gradient(to right, red, blue) 1`, {{7, 2, 254, 0, 1}, {15, 2, 241, 0, 14}, {23, 2, 224, 0, 31}, {37, 2, 194, 0, 61}, {68, 7, 128, 0, 128}, {99, 2, 61, 0, 194}, {118, 6, 20, 0, 235}, {65, 40, 255, 255, 255}, {70, 45, 255, 255, 255}}},
		{`border: 10px solid; border-image: url(nine.png) 10 stretch`, {{2, 2, 255, 0, 0}, {7, 2, 127, 0, 0}, {15, 2, 0, 160, 0}, {23, 2, 0, 160, 0}, {37, 2, 0, 160, 0}, {52, 4, 0, 160, 0}, {68, 2, 0, 120, 0}, {68, 7, 0, 80, 0}, {99, 2, 0, 80, 0}, {118, 6, 0, 40, 0}, {134, 2, 0, 0, 127}, {2, 16, 255, 200, 0}, {2, 33, 255, 200, 0}, {7, 47, 63, 50, 0}, {65, 40, 255, 255, 255}, {70, 45, 255, 255, 255}, {134, 40, 66, 0, 66}}},
		{`border: 10px solid; border-image: url(nine.png) 10 repeat`, {{2, 2, 255, 0, 0}, {7, 2, 127, 0, 0}, {15, 2, 0, 160, 0}, {37, 2, 0, 160, 0}, {52, 4, 0, 80, 0}, {68, 2, 0, 120, 0}, {68, 7, 0, 80, 0}, {99, 2, 0, 80, 0}, {118, 6, 0, 80, 0}, {134, 2, 0, 0, 127}, {2, 33, 191, 150, 0}, {7, 47, 127, 100, 0}, {65, 40, 255, 255, 255}, {70, 45, 255, 255, 255}, {134, 40, 80, 0, 80}}},
		{`border: 10px solid; border-image: url(nine.png) 10 round`, {{2, 2, 255, 0, 0}, {7, 2, 127, 0, 0}, {15, 2, 0, 80, 0}, {23, 2, 0, 160, 0}, {37, 2, 0, 80, 0}, {52, 4, 0, 160, 0}, {99, 2, 0, 160, 0}, {118, 6, 0, 120, 0}, {134, 2, 0, 0, 127}, {2, 16, 191, 150, 0}, {2, 33, 255, 200, 0}, {65, 40, 255, 255, 255}, {70, 45, 255, 255, 255}, {134, 40, 40, 0, 40}}},
		{`border: 10px solid; border-image: url(nine.png) 10 space`, {{2, 2, 255, 0, 0}, {7, 2, 127, 0, 0}, {23, 2, 0, 160, 0}, {99, 2, 0, 160, 0}, {118, 6, 0, 120, 0}, {134, 2, 0, 0, 127}, {2, 33, 255, 200, 0}, {65, 40, 255, 255, 255}, {70, 45, 255, 255, 255}}},
		{`border: 10px solid; border-image: url(nine.png) 10 fill / 20px / 5px`, {{2, 2, 255, 0, 0}, {7, 2, 127, 0, 0}, {15, 2, 0, 160, 0}, {23, 2, 0, 160, 0}, {37, 2, 0, 160, 0}, {52, 4, 0, 150, 0}, {68, 2, 0, 120, 0}, {68, 7, 0, 80, 0}, {99, 2, 0, 80, 0}, {118, 6, 0, 40, 0}, {134, 2, 0, 0, 127}, {2, 16, 255, 200, 0}, {2, 33, 255, 200, 0}, {7, 47, 63, 50, 0}, {65, 40, 207, 207, 207}, {70, 45, 103, 103, 103}, {-3, -3, 255, 0, 0}, {-2, 40, 235, 184, 0}}},
		{`border: 15px solid; border-image: url(nine.png) 33.333% round stretch`, {{2, 2, 255, 0, 0}, {7, 2, 191, 0, 0}, {15, 2, 0, 160, 0}, {37, 2, 0, 142, 0}, {68, 2, 0, 120, 0}, {68, 7, 0, 100, 0}, {99, 2, 0, 98, 0}, {118, 6, 0, 80, 0}, {134, 2, 0, 0, 127}, {2, 16, 255, 200, 0}, {2, 33, 255, 200, 0}, {7, 47, 127, 100, 0}, {65, 40, 255, 255, 255}, {70, 45, 255, 255, 255}}},
		{`border: 12px solid; border-image: radial-gradient(circle, #fc0, #036) 30% fill`, {{7, 2, 76, 97, 71}, {23, 2, 120, 123, 54}, {37, 2, 130, 129, 50}, {99, 2, 130, 129, 50}, {118, 6, 137, 133, 47}, {2, 16, 59, 86, 78}, {2, 33, 64, 89, 77}, {65, 40, 250, 201, 2}, {70, 45, 247, 199, 3}, {134, 40, 64, 89, 76}}},
	}
	for cs in cases {
		ui := new_ui(fmt.tprintf("#root {{ align-items: flex-start; padding: 20px; background: #ffffff }} #b {{ width: 137px; height: 83px; %s }}", cs.css), {200, 140})
		testing.expect_value(t, gler.add_image(ui, "nine.png", nine_png()), "")
		root := gler.mount(ui, gler.col(id = "root"))
		gler.add(ui, root, gler.col(id = "b"))
		c := gler.render(ui)
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%s: %v", cs.css, gler.style_errors(ui))
		for p in cs.px {
			got := raster.pixel(&c, 20 + p[0], 20 + p[1])
			// (A gradient's values lie between two colors, mixed: raster.dither.)
			near := strings.contains(cs.css, "gradient")
			testing.expectf(t, max(abs(int(got.r) - p[2]), abs(int(got.g) - p[3]), abs(int(got.b) - p[4])) <= int(near), "%s at %d,%d: %v, want %v %v %v", cs.css, p[0], p[1], got.rgb, p[2], p[3], p[4])
		}
		raster.destroy_canvas(&c)
		gler.destroy(ui)
	}
}

@(test)
border_image_falls_back_and_resets :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: flex-start; background: #ffffff }
#missing { width: 40px; height: 40px; border: 4px solid #0000ff; border-image: url(nope.png) 10 }
#reset { width: 40px; height: 40px; border-image: linear-gradient(red, red) 1; border: 4px solid #00ff00 }
`)
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	gler.add(ui, root, gler.col(id = "missing"))
	gler.add(ui, root, gler.col(id = "reset"))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	// A missing image: the border's own style draws.
	testing.expect_value(t, raster.pixel(&c, 20, 1).rgb, [3]u8{0, 0, 255})
	// `border` after `border-image` resets it (CSS).
	testing.expect_value(t, raster.pixel(&c, 20, 41).rgb, [3]u8{0, 255, 0})

	errs := gler.add_stylesheet(ui, "bad.css", `col { border-image-slice: 10px }
col { border-image-repeat: stretch stretch stretch }
col { border-image: url(a.png) url(b.png) }
col { border-image-width: -1 }`)
	testing.expect_value(t, len(errs), 4)
}

// `/ width` and `/ outset` stop at an unquoted url(); a dangling `/` is an
// error.
@(test)
border_image_slash_forms :: proc(t: ^testing.T) {
	for decl in ([]string{"border-image: 27 / 10px url(a.png) round", "border-image: url(a.png) 27 / 1 / 2px stretch", "border-image: 27 / / 4px url(a.png)"}) {
		ui := new_ui(fmt.tprintf("#x {{ %s }}", decl))
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%s: %v", decl, gler.style_errors(ui))
		gler.destroy(ui)
	}
	for decl in ([]string{"border-image: url(a.png) 27 /", "border-image: linear-gradient(red, blue) 27 / / ", "border-image: 27 / round url(a.png)"}) {
		ui := new_ui(fmt.tprintf("#x {{ %s }}", decl))
		testing.expectf(t, len(gler.style_errors(ui)) == 1, "%s should fail once, got %v", decl, gler.style_errors(ui))
		gler.destroy(ui)
	}
}

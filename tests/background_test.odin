package gler_tests

import "core:fmt"
import "core:testing"
import "core:time"
import "../gler"
import raster "../gler/raster"

@(private = "file")
close :: proc(a, b: [4]u8, tol := 2) -> bool {
	for k in 0 ..< 4 do if abs(int(a[k]) - int(b[k])) > tol do return false
	return true
}

@(private = "file")
scene :: proc(css: string, size: [2]f32 = {200, 60}) -> ^gler.UI {
	ui := new_ui(fmt.tprintf(":root {{ background: #ffffff }} #root {{ align-items: flex-start }} %s", css), size)
	root := gler.mount(ui, gler.col(id = "root"))
	gler.add(ui, root, gler.col(id = "b"))
	gler.update(ui)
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
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%s: %v", c.css, gler.style_errors(ui))
		canvas := gler.render(ui)
		got := raster.pixel(&canvas, c.at.x, c.at.y)
		testing.expectf(t, close(got, c.want, 4), "%s at %v: got %v, want %v", c.css, c.at, got, c.want)
		raster.destroy_canvas(&canvas)
		gler.destroy(ui)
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
	defer gler.destroy(ui)
	testing.expect_value(t, gler.add_image(ui, "dot", png), "")
	root := gler.mount(ui, gler.col(id = "root"))
	gler.add(ui, root, gler.col(id = "tiles"))
	gler.add(ui, root, gler.col(id = "corner"))
	gler.add(ui, root, gler.col(id = "clip"))
	gler.update(ui)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
	canvas := gler.render(ui)
	defer raster.destroy_canvas(&canvas)
	at :: proc(c: ^raster.Canvas, ui: ^gler.UI, id: string, dx, dy: f32) -> [4]u8 {
		r := gler.rect(ui, gler.find(ui, id))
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
		"background-image: linear-gradient(in oklch longer hue, red, blue), linear-gradient(45deg in srgb-linear, red, blue), linear-gradient(in hwb to left, red, blue)",
		"background-image: radial-gradient(circle at 10px 20px in lab, red, blue), conic-gradient(in xyz-d50 from 30deg, red, blue), radial-gradient(in display-p3, red, blue)",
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
		"background-image: linear-gradient(in rec2020, red, blue)",
		"background-image: linear-gradient(in oklab longer hue, red, blue)",
		"background-image: linear-gradient(in oklch sideways hue, red, blue)",
		"background-image: linear-gradient(to in oklch right, red, blue)",
		"background-image: linear-gradient(in, red, blue)",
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
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%s: %v", decl, gler.style_errors(ui))
		gler.destroy(ui)
	}
	for decl in bad {
		ui := new_ui(fmt.tprintf("#x {{ %s }}", decl), {100, 100})
		testing.expectf(t, len(gler.style_errors(ui)) == 1, "%s should fail once, got %v", decl, gler.style_errors(ui))
		gler.destroy(ui)
	}
}

// Gradients interpolate in the color space `in` names, with its hue
// method, premultiplied, also in radial and conic ones; without `in`, in
// Oklab when a stop is not a legacy color, else in sRGB. Colors over white
// at seven points of a 400px line, from Chromium 158; the last two have an
// achromatic stop, whose powerless hue takes the other stop's (CSS Color 4
// §12.4, as Gler's color-mix()): from the spec's formulas, as Chromium
// keeps a gray's computed hue there.
@(test)
gradients_interpolate_in_their_color_space :: proc(t: ^testing.T) {
	Case :: struct {
		gradient: string,
		want:     [7][3]u8,
	}
	cases := []Case {
		{"to right, red, blue", {{223, 0, 32}, {190, 0, 64}, {159, 0, 96}, {127, 0, 127}, {95, 0, 159}, {63, 0, 191}, {31, 0, 223}}},
		{"to right in oklab, red, blue", {{226, 56, 75}, {197, 73, 109}, {169, 81, 137}, {140, 83, 162}, {110, 80, 186}, {80, 71, 209}, {47, 53, 232}}},
		{"to right in oklch, red, blue", {{247, 0, 81}, {232, 0, 123}, {211, 0, 160}, {185, 0, 194}, {156, 0, 222}, {122, 0, 243}, {82, 0, 255}}},
		{"to right in oklch longer hue, red, blue", {{234, 56, 0}, {187, 99, 0}, {109, 130, 0}, {0, 146, 0}, {0, 148, 98}, {0, 130, 178}, {0, 91, 234}}},
		{"to right in oklch increasing hue, red, blue", {{234, 56, 0}, {187, 99, 0}, {109, 130, 0}, {0, 146, 0}, {0, 148, 98}, {0, 130, 178}, {0, 91, 234}}},
		{"to right in oklch decreasing hue, red, blue", {{247, 0, 81}, {232, 0, 123}, {211, 0, 160}, {185, 0, 194}, {156, 0, 222}, {122, 0, 243}, {82, 0, 255}}},
		{"to right in lab, red, blue", {{241, 0, 49}, {226, 0, 79}, {211, 0, 108}, {192, 0, 136}, {171, 0, 165}, {144, 0, 194}, {106, 0, 224}}},
		{"to right in lch, red, blue", {{255, 0, 44}, {255, 0, 72}, {255, 0, 102}, {244, 0, 134}, {221, 0, 167}, {187, 0, 200}, {135, 0, 230}}},
		{"to right in srgb-linear, red, blue", {{240, 0, 99}, {224, 0, 137}, {207, 0, 165}, {187, 0, 187}, {164, 0, 207}, {136, 0, 224}, {98, 0, 240}}},
		{"to right in display-p3, red, blue", {{223, 4, 55}, {191, 7, 87}, {159, 9, 117}, {127, 9, 145}, {96, 9, 173}, {64, 7, 200}, {32, 5, 228}}},
		{"to right in xyz, red, blue", {{240, 0, 99}, {224, 0, 137}, {207, 0, 165}, {187, 0, 187}, {164, 0, 207}, {136, 0, 224}, {98, 0, 240}}},
		{"to right in xyz-d50, red, blue", {{240, 0, 99}, {224, 0, 137}, {207, 0, 165}, {187, 0, 187}, {164, 0, 207}, {136, 0, 224}, {98, 0, 240}}},
		{"to right in hsl, red, blue", {{255, 0, 64}, {255, 0, 128}, {255, 0, 192}, {254, 0, 255}, {190, 0, 255}, {126, 0, 255}, {63, 0, 255}}},
		{"to right in hwb, red, blue", {{255, 0, 64}, {255, 0, 128}, {255, 0, 192}, {254, 0, 255}, {190, 0, 255}, {126, 0, 255}, {63, 0, 255}}},
		{"to right in hsl longer hue, red, blue", {{255, 129, 0}, {253, 255, 0}, {126, 255, 0}, {0, 255, 1}, {0, 255, 129}, {0, 253, 255}, {0, 126, 255}}},
		{"to right in oklab, red, transparent", {{255, 32, 32}, {255, 64, 64}, {255, 96, 96}, {255, 128, 128}, {255, 160, 160}, {255, 192, 192}, {255, 223, 223}}},
		{"to right, red, oklch(0.5 0.2 260)", {{230, 56, 64}, {206, 75, 93}, {181, 86, 116}, {156, 92, 137}, {130, 96, 156}, {101, 96, 174}, {68, 94, 192}}},
		{"in oklch to right, #ff8000, #0080ff 80%, #80ff00", {{255, 105, 91}, {249, 93, 143}, {225, 92, 190}, {190, 98, 228}, {143, 109, 253}, {73, 122, 255}, {0, 197, 243}}},
		{"to right in oklch, red, 30%, blue", {{225, 0, 138}, {197, 0, 180}, {170, 0, 210}, {144, 0, 231}, {118, 0, 245}, {93, 0, 253}, {63, 0, 255}}},
		{"to right in hsl, rgba(255,0,0,0.5), rgba(0,0,255,1)", {{255, 111, 147}, {255, 95, 175}, {255, 79, 211}, {254, 63, 255}, {202, 47, 255}, {142, 32, 255}, {75, 16, 255}}},
		{"to right, lab(50 60 40), lab(70 -40 30)", {{206, 85, 63}, {198, 104, 70}, {188, 121, 77}, {177, 136, 84}, {164, 150, 92}, {148, 164, 99}, {128, 177, 106}}},
		{"to right in oklch, transparent, blue", {{223, 223, 255}, {191, 191, 255}, {159, 159, 255}, {127, 127, 255}, {95, 95, 255}, {63, 63, 255}, {32, 32, 255}}},
		{"to right in oklch, white, blue", {{219, 233, 255}, {184, 210, 255}, {149, 187, 255}, {115, 162, 255}, {82, 137, 255}, {48, 108, 255}, {12, 74, 255}}},
		{"to right in oklch, red, gray, blue", {{227, 73, 58}, {197, 99, 86}, {165, 116, 108}, {128, 128, 128}, {93, 117, 164}, {58, 100, 196}, {20, 74, 226}}},
	}
	xs := [7]int{50, 100, 150, 200, 250, 300, 350}
	for c in cases {
		ui := scene(fmt.tprintf("#b {{ width: 400px; height: 8px; background: linear-gradient(%s) }}", c.gradient), {400, 8})
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%s: %v", c.gradient, gler.style_errors(ui))
		canvas := gler.render(ui)
		for x, k in xs {
			got := raster.pixel(&canvas, x, 4)
			w := c.want[k]
			testing.expectf(t, close(got, {w.r, w.g, w.b, 255}), "%s at x %d: got %v, want %v", c.gradient, x, got, w)
		}
		raster.destroy_canvas(&canvas)
		gler.destroy(ui)
	}
	// Radial and conic gradients interpolate the same way (Chromium 158).
	Point :: struct {
		css:  string,
		at:   [2]int,
		want: [3]u8,
	}
	points := []Point {
		{"radial-gradient(circle in oklch longer hue, red, blue)", {60, 50}, {227, 65, 0}},
		{"radial-gradient(circle in oklch longer hue, red, blue)", {80, 50}, {43, 139, 0}},
		{"radial-gradient(circle in oklch longer hue, red, blue)", {90, 50}, {0, 149, 52}},
		{"conic-gradient(from 90deg in hsl, red, blue)", {50, 10}, {126, 0, 255}},
		{"conic-gradient(from 90deg in hsl, red, blue)", {80, 20}, {62, 0, 255}},
		{"conic-gradient(from 90deg in hsl, red, blue)", {50, 70}, {255, 0, 125}},
		{"conic-gradient(from 90deg in hsl, red, blue)", {10, 50}, {255, 0, 254}},
	}
	for p in points {
		ui := scene(fmt.tprintf("#b {{ width: 100px; height: 100px; background: %s }}", p.css), {100, 100})
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%s: %v", p.css, gler.style_errors(ui))
		canvas := gler.render(ui)
		got := raster.pixel(&canvas, p.at.x, p.at.y)
		testing.expectf(t, close(got, {p.want.r, p.want.g, p.want.b, 255}), "%s at %v: got %v, want %v", p.css, p.at, got, p.want)
		raster.destroy_canvas(&canvas)
		gler.destroy(ui)
	}
}

// Gradients in every color space draw the same on the GPU: linear, radial,
// conic and repeating ones, hue methods, translucent and achromatic stops,
// a hint, under a transform.
@(test)
gradients_in_color_spaces_match_on_the_gpu :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
#root { padding: 6px; gap: 4px; flex-direction: row; flex-wrap: wrap; align-content: flex-start }
.g { width: 90px; height: 40px; flex-shrink: 0 }
#g0 { background: linear-gradient(to right in oklab, red, blue) }
#g1 { background: linear-gradient(to right in oklch longer hue, red, 30%, blue) }
#g2 { background: linear-gradient(in lab, #ff8000, rgba(0, 128, 255, 0.4), #80ff00) }
#g3 { background: linear-gradient(to right in lch decreasing hue, gray, lime) }
#g4 { background: linear-gradient(to right in srgb-linear, red, blue) }
#g5 { background: linear-gradient(to right in display-p3, transparent, blue) }
#g6 { background: linear-gradient(to right in xyz, red, blue) }
#g7 { background: linear-gradient(to right in xyz-d50, white, black) }
#g8 { background: radial-gradient(circle in hsl longer hue, red, blue) }
#g9 { background: conic-gradient(from 30deg in hwb increasing hue, red, blue, red) }
#g10 { background: repeating-linear-gradient(45deg in oklch, red 0 10px, blue 20px) }
#g11 { background: linear-gradient(to right, red, oklch(0.5 0.2 260)); transform: rotate(10deg) scale(0.9) }
`, {300, 200})
	defer gler.destroy(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	kids := make([dynamic]gler.Desc, context.temp_allocator)
	for k in 0 ..< 12 do append(&kids, gler.col(id = fmt.tprintf("g%d", k), class = "g"))
	gler.mount(ui, gler.col(id = "root", children = kids[:]))
	gpu_matches_cpu(t, ui)
}

// A slow gradient mixes the two colors around each of its values instead of
// showing bands of one, right on average; colors that are exact stay so.
@(test)
gradients_are_dithered :: proc(t: ^testing.T) {
	ui := new_ui(`
#a { width: 64px; height: 320px; flex-shrink: 0; background: linear-gradient(#141414, #1c1c1c) }
#b { width: 64px; height: 16px; flex-shrink: 0; background: linear-gradient(#3366cc, #3366cc) }
`, {64, 336})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "a"), gler.col(id = "b")}))
	c := gler.render(ui, context.temp_allocator)
	mixed := 0
	for y := 0; y < 320; y += 8 {
		sum: f32
		differs := false
		for k in 0 ..< 512 {
			p := raster.pixel(&c, k % 64, y + k / 64)
			sum += f32(p.r)
			differs ||= p != raster.pixel(&c, 0, y)
		}
		mixed += int(differs)
		want := 0x14 + 8 * (f32(y) + 4) / 320
		testing.expectf(t, abs(sum / 512 - want) < 0.1, "rows from %d are %v on average, not %v", y, sum / 512, want)
	}
	testing.expectf(t, mixed > 30, "%d of 40 stretches are a mix", mixed)
	for y in 320 ..< 336 do for x in 0 ..< 64 do if p := raster.pixel(&c, x, y); !testing.expect_value(t, p, [4]u8{0x33, 0x66, 0xcc, 255}) do return
	gpu_matches_cpu(t, ui)
}

// A `space` pattern of thousands of tiles is drawn too, as one that repeats:
// its gaps are under a 60th of a tile. A side of few tiles keeps its gaps.
@(test)
spaced_patterns_of_many_tiles_are_drawn :: proc(t: ^testing.T) {
	ui := scene("#b { width: 1000px; height: 700px; background: linear-gradient(#ff0000, #ff0000) 0 0 / 8px 8px space }", {1000, 700})
	defer gler.destroy(ui)
	c := gler.render(ui, context.temp_allocator)
	for p in ([][2]int{{1, 1}, {500, 350}, {998, 698}}) do testing.expect_value(t, raster.pixel(&c, p.x, p.y), [4]u8{255, 0, 0, 255})
	gpu_matches_cpu(t, ui)

	rows := scene("#b { width: 1000px; height: 70px; background: linear-gradient(#ff0000, #ff0000) 0 0 / 0.1px 20px space }", {1000, 100})
	defer gler.destroy(rows)
	c = gler.render(rows, context.temp_allocator)
	testing.expect_value(t, raster.pixel(&c, 500, 10), [4]u8{255, 0, 0, 255})
	testing.expect_value(t, raster.pixel(&c, 500, 22), [4]u8{255, 255, 255, 255}) // three rows, 5px between
	testing.expect_value(t, raster.pixel(&c, 500, 35), [4]u8{255, 0, 0, 255})
}

// Tiles larger than the box on one side, and too fine to count on the other, are a
// pattern that repeats as well: not one drawing for each (a frame took 80 seconds).
@(test)
spaced_patterns_fine_on_one_side_are_drawn_at_once :: proc(t: ^testing.T) {
	for size in ([]string{"0.001px 200%", "200% 0.001px"}) {
		ui := scene(fmt.tprintf("#b {{ width: 800px; height: 600px; background: linear-gradient(#ff0000, #ff0000) 0 0 / %s space }}", size), {800, 600})
		defer gler.destroy(ui)
		start := time.tick_now()
		c := gler.render(ui, context.temp_allocator)
		testing.expectf(t, time.tick_since(start) < 2 * time.Second, "%s: drawn in %v", size, time.tick_since(start))
		testing.expect_value(t, raster.pixel(&c, 50, 50), [4]u8{255, 0, 0, 255})
	}
}

// Each tile of a pattern costs its own pixels, not the whole area's: 1250
// tiles over 600 × 300 are drawn at once (they took a minute).
@(test)
spaced_gradient_tiles_cost_their_own_pixels :: proc(t: ^testing.T) {
	ui := scene("#b { width: 600px; height: 300px; background: radial-gradient(circle, #3366cc 40%, transparent 42%) 0 0 / 12px 12px space #eeeeff }", {600, 300})
	defer gler.destroy(ui)
	start := time.tick_now()
	c := gler.render(ui, context.temp_allocator)
	took := time.tick_since(start)
	testing.expectf(t, took < 5 * time.Second, "drawn in %v", took)
	testing.expect_value(t, raster.pixel(&c, 6, 6), [4]u8{0x33, 0x66, 0xcc, 255})
}

// Gradient tiles that do not repeat, on one axis or both, inside and past the
// area, rounded and turned, are cut to the tile the same by both renderers.
@(test)
single_gradient_tiles_match_on_the_gpu :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
#root { padding: 10px; gap: 10px; flex-direction: row; flex-wrap: wrap; align-content: flex-start }
.g { width: 80px; height: 50px; flex-shrink: 0 }
#g0 { background: linear-gradient(red, blue) 10.5px 7.25px / 30.5px 20px no-repeat }
#g1 { background: radial-gradient(red, blue) -10px -5px / 40px 30px no-repeat; border-radius: 12px }
#g2 { background: conic-gradient(red, blue) 5px 60% / 13px 21px repeat-x }
#g3 { background: linear-gradient(45deg, red, blue) 30% 5px / 17px 13px repeat-y; transform: rotate(20deg) }
#g4 { background: radial-gradient(circle, red 40%, transparent 45%) 0 0 / 12px 11px space; border-radius: 50% }
#g5 { background: linear-gradient(red, blue) 100px 100px / 20px 20px no-repeat #dddddd }
#g6 { background: linear-gradient(red, blue) 10px 10px / 25px 15px no-repeat; transform: rotate(-33deg) scale(1.4) }
#g7 { background: linear-gradient(to right, red, blue) 70px 40px / 30px 30px no-repeat }
`, {300, 260})
	defer gler.destroy(ui)
	kids := make([dynamic]gler.Desc, context.temp_allocator)
	for k in 0 ..< 8 do append(&kids, gler.col(id = fmt.tprintf("g%d", k), class = "g"))
	gler.mount(ui, gler.col(id = "root", children = kids[:]))
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	gpu_matches_cpu(t, ui)
}

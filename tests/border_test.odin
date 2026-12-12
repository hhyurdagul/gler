package skald_tests

import "core:strings"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

// Boxes at the window's top-left (each its own UI), rendered on white.
@(private = "file")
render_box :: proc(css: string, size := [2]int{200, 100}) -> (^sk.UI, raster.Canvas) {
	ui := new_ui(strings.concatenate({"#root { align-items: flex-start; background: #ffffff } ", css}, context.temp_allocator), size)
	root := sk.mount(ui, sk.col(id = "root"))
	sk.add(ui, root, sk.col(id = "b"))
	return ui, sk.render(ui)
}

@(private = "file")
rgb :: proc(c: ^raster.Canvas, x, y: int) -> [3]u8 {
	p := raster.pixel(c, x, y)
	return {p[0], p[1], p[2]}
}

// Dark runs along a row from x0 for n pixels.
@(private = "file")
runs :: proc(c: ^raster.Canvas, y, x0, n: int) -> int {
	count, inside := 0, false
	for x in x0 ..< x0 + n {
		dark := raster.pixel(c, x, y)[0] < 128
		if dark && !inside do count += 1
		inside = dark
	}
	return count
}

@(test)
border_sides_take_their_own_colors :: proc(t: ^testing.T) {
	ui, c := render_box("#b { width: 100px; height: 60px; border: 8px solid; border-color: #ff0000 #008000 #0000ff #ffa500; background: #eeeeee }")
	defer sk.destroy(ui)
	defer raster.destroy_canvas(&c)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	testing.expect_value(t, rgb(&c, 50, 3), [3]u8{255, 0, 0})
	testing.expect_value(t, rgb(&c, 96, 30), [3]u8{0, 128, 0})
	testing.expect_value(t, rgb(&c, 50, 56), [3]u8{0, 0, 255})
	testing.expect_value(t, rgb(&c, 3, 30), [3]u8{255, 165, 0})
	testing.expect_value(t, rgb(&c, 50, 30), [3]u8{238, 238, 238})
	// The corner splits on the line from the outer to the inner corner.
	testing.expect_value(t, rgb(&c, 6, 1), [3]u8{255, 0, 0})
	testing.expect_value(t, rgb(&c, 1, 6), [3]u8{255, 165, 0})
}

// Faces as Chromium paints them (sampled from its screenshots).
@(test)
border_3d_styles_match_chromium :: proc(t: ^testing.T) {
	Case :: struct {
		css:                   string,
		top_outer, top_inner:  u8,
		bottom_outer:          u8,
	}
	cases := []Case {
		{"outset #808080", 212, 212, 44},
		{"inset #000000", 84, 84, 168},
		{"outset #202020", 200, 200, 116}, // very dark: both faces lighten
		{"outset #f0f0f0", 240, 240, 156}, // very light: the lit face keeps its color
		{"outset #ebebeb", 255, 255, 151},
		{"groove #ffffff", 171, 255, 255},
		{"ridge #404040", 148, 0, 0},
	}
	for cs in cases {
		ui, c := render_box(strings.concatenate({"#b { width: 100px; height: 60px; border: 20px ", cs.css, " }"}, context.temp_allocator))
		testing.expectf(t, rgb(&c, 50, 4)[0] == cs.top_outer, "%s: top outer %v, want %v", cs.css, rgb(&c, 50, 4), cs.top_outer)
		testing.expectf(t, rgb(&c, 50, 15)[0] == cs.top_inner, "%s: top inner %v, want %v", cs.css, rgb(&c, 50, 15), cs.top_inner)
		testing.expectf(t, rgb(&c, 50, 55)[0] == cs.bottom_outer, "%s: bottom outer %v, want %v", cs.css, rgb(&c, 50, 55), cs.bottom_outer)
		raster.destroy_canvas(&c)
		sk.destroy(ui)
	}
}

// Dash, dot and double geometry as Chromium fits it to a 101px side.
@(test)
dashed_dotted_and_double_match_chromium :: proc(t: ^testing.T) {
	Case :: struct {
		css:  string,
		row:  int,
		runs: int,
	}
	cases := []Case {
		{"1px dashed", 0, 21}, // 3px dashes, gaps stretched from 2px
		{"4px dashed", 2, 9},  // 8px dashes, 4px gaps
		{"10px dashed", 5, 4},
		{"10px dotted", 5, 6}, // round dots
		{"2px dotted", 1, 26},
	}
	for cs in cases {
		ui, c := render_box(strings.concatenate({"#b { width: 101px; height: 60px; border: ", cs.css, " #000000 }"}, context.temp_allocator))
		got := runs(&c, cs.row, 0, 101)
		testing.expectf(t, got == cs.runs, "%s: %d runs along the top, want %d", cs.css, got, cs.runs)
		// A side starts and ends on a dash.
		testing.expectf(t, raster.pixel(&c, 0, cs.row)[0] < 128 && raster.pixel(&c, 100, cs.row)[0] < 128, "%s: the top's ends", cs.css)
		raster.destroy_canvas(&c)
		sk.destroy(ui)
	}

	// Double: thirds rounded to whole pixels (3 / 4 / 3 for 10px); solid under 3px.
	ui, c := render_box("#b { width: 100px; height: 60px; border: 10px double #000000 }")
	column: [10]bool
	for y in 0 ..< 10 do column[y] = raster.pixel(&c, 50, y)[0] < 128
	testing.expect_value(t, column, [10]bool{true, true, true, false, false, false, false, true, true, true})
	raster.destroy_canvas(&c)
	sk.destroy(ui)
	ui, c = render_box("#b { width: 100px; height: 60px; border: 2px double #000000 }")
	testing.expect(t, raster.pixel(&c, 50, 0)[0] < 128 && raster.pixel(&c, 50, 1)[0] < 128)
	raster.destroy_canvas(&c)
	sk.destroy(ui)
}

@(test)
percentage_and_elliptical_radii :: proc(t: ^testing.T) {
	ui, c := render_box("#b { width: 100px; height: 60px; border-radius: 50%; background: #3366cc }")
	defer sk.destroy(ui)
	defer raster.destroy_canvas(&c)
	blue := [3]u8{0x33, 0x66, 0xcc}
	testing.expect_value(t, rgb(&c, 50, 1), blue)
	testing.expect_value(t, rgb(&c, 1, 30), blue)
	testing.expect_value(t, rgb(&c, 1, 1), [3]u8{255, 255, 255})
	// Outside the 50px x 30px ellipse, inside a 30px circle's corner.
	testing.expect_value(t, rgb(&c, 14, 6), [3]u8{255, 255, 255})

	sk.add_stylesheet(ui, "r.css", "#b { border-radius: 10px 20px / 5px 10% }")
	sk.update(ui)
	s := sk.computed_style(ui, sk.find(ui, "b"))
	px :: proc(v: f32) -> sk.Length {return {v, .Px}}
	pct :: proc(v: f32) -> sk.Length {return {v, .Percent}}
	testing.expect_value(t, sk.style_records(ui, s).radius, [4]sk.Length_Pair{{px(10), px(5)}, {px(20), pct(10)}, {px(10), px(5)}, {px(20), pct(10)}})

	errs := sk.add_stylesheet(ui, "bad.css", `#b { border-radius: 1px / }
#b { border-style: wavy }
#b { border-top-left-radius: 1px 2px 3px }`)
	testing.expect_value(t, len(errs), 3)
}

@(test)
elliptical_clip_rejects_hits_outside_the_ellipse :: proc(t: ^testing.T) {
	ui := new_ui("#root { align-items: flex-start } #clip { width: 100px; height: 60px; overflow: hidden; border-radius: 50% } #fill { height: 60px }")
	defer sk.destroy(ui)
	root := sk.mount(ui, sk.col(id = "root"))
	clip := sk.add(ui, root, sk.col(id = "clip"))
	fill := sk.add(ui, clip, sk.col(id = "fill"))
	sk.update(ui)
	center, _ := sk.node_at(ui, {50, 30})
	testing.expect_value(t, center, fill)
	corner, _ := sk.node_at(ui, {14.5, 6.5})
	testing.expect(t, corner != fill)
}

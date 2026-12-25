package gler_tests

import "core:fmt"
import "core:math"
import "core:testing"
import "core:time"
import "../gler"
import raster "../gler/raster"

// Huge or non-finite lengths, huge fonts and huge blurs: all stay bounded in
// size and time (docs/CSS.md "Limits").

@(private = "file")
BUDGET :: 10 * time.Second // minutes when nothing bounds it; a slow machine in debug takes 2

// 1e45 written out: an f32 infinity once parsed.
@(private = "file")
BIG :: "1000000000000000000000000000000000000000000000"

@(private = "file")
render_css :: proc(css: string, build: proc(ui: ^gler.UI), size := [2]int{320, 240}) -> (c: raster.Canvas, took: time.Duration) {
	ui := new_ui(css, size)
	defer gler.destroy(ui)
	build(ui)
	start := time.tick_now()
	c = gler.render(ui)
	took = time.tick_since(start)
	return
}

@(private = "file")
same_pixels :: proc(a, b: ^raster.Canvas) -> bool {
	if len(a.pixels) != len(b.pixels) do return false
	for p, k in a.pixels do if p != b.pixels[k] do return false
	return true
}

@(private = "file")
finite_rect :: proc(r: gler.Rect) -> bool {
	for v in ([4]f32{r.x, r.y, r.w, r.h}) do if math.is_nan(v) || math.is_inf(v) do return false
	return true
}

// A long digit string (infinity as an f32), an exponent and units that
// multiply all clamp to ±MAX_LENGTH instead of reaching layout as Inf.
@(test)
limits_huge_lengths_are_clamped :: proc(t: ^testing.T) {
	ui := new_ui(fmt.tprintf(`
#a {{
	width: %[0]spx;
	height: %[0]spx;
	margin-left: -%[0]spx;
	padding-top: %[0]sem;
	min-width: %[0]srem;
	max-height: %[0]svh;
	flex-basis: %[0]s%%;
	gap: %[0]spx;
	flex-grow: %[0]s;
}}
`, BIG))
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	gler.add(ui, root, gler.col(id = "a", children = {gler.text("x"), gler.text("y")}))
	gler.update(ui)
	s := gler.computed_style(ui, gler.find(ui, "a"))
	testing.expect_value(t, s.width, gler.Length{gler.MAX_LENGTH, .Px})
	testing.expect_value(t, s.height, gler.Length{gler.MAX_LENGTH, .Px})
	testing.expect_value(t, s.margin[3], -gler.MAX_LENGTH)
	testing.expect_value(t, s.padding[0], gler.MAX_LENGTH)
	testing.expect_value(t, s.min_width, gler.Length{gler.MAX_LENGTH, .Px})
	testing.expect_value(t, s.max_height, gler.Length{gler.MAX_LENGTH, .Px})
	testing.expect_value(t, s.gap[0], gler.MAX_LENGTH)
	testing.expect_value(t, s.flex_grow, gler.MAX_LENGTH)
	for n in ([]string{"root", "a"}) {
		r := gler.rect(ui, gler.find(ui, n))
		testing.expectf(t, finite_rect(r), "%s: rect %v is not finite", n, r)
	}
	r := gler.rect(ui, gler.find(ui, "a"))
	testing.expect_value(t, r.w, gler.MAX_LENGTH)
	testing.expect_value(t, r.h, gler.MAX_LENGTH)
	c := gler.render(ui)
	raster.destroy_canvas(&c)
}

// An exponent in a number (`1e30px`) is read as one huge length, clamped.
@(test)
limits_exponent_lengths_are_clamped :: proc(t: ^testing.T) {
	ui := new_ui(`#a { width: 1e30px; height: 1e400px; margin-left: -1e+30px; padding-top: 1e1px }`)
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	gler.add(ui, root, gler.col(id = "a"))
	gler.update(ui)
	s := gler.computed_style(ui, gler.find(ui, "a"))
	testing.expect_value(t, s.width, gler.Length{gler.MAX_LENGTH, .Px})
	testing.expect_value(t, s.height, gler.Length{gler.MAX_LENGTH, .Px})
	testing.expect_value(t, s.margin[3], -gler.MAX_LENGTH)
	testing.expect_value(t, s.padding[0], 10)
}

// The review's trigger: a button in a row with an infinite height (its label
// is centred in the box) crashed the glyph blit.
@(test)
limits_button_in_row_with_huge_height_renders :: proc(t: ^testing.T) {
	ui := new_ui("#b1 { height: 999999999999999999999px }")
	defer gler.destroy(ui)
	gler.mount(ui, gler.row(children = {gler.button("Go", Msg.Inc, id = "b1")}))
	gler.update(ui)
	r := gler.rect(ui, gler.find(ui, "b1"))
	testing.expectf(t, finite_rect(r), "button rect %v is not finite", r)
	testing.expect_value(t, r.h, gler.MAX_LENGTH)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	testing.expect_value(t, c.w, 400)
	testing.expect_value(t, c.h, 300)
}

// Boxes the rasterizer is handed that are huge, infinite or not a number do
// not wrap row arithmetic: a rect around the canvas covers it, one far away
// or not a number draws nothing.
@(test)
limits_rasterizer_survives_huge_geometry :: proc(t: ^testing.T) {
	c := raster.make_canvas(20, 10, {255, 255, 255, 255})
	defer raster.destroy_canvas(&c)
	fill :: proc(c: ^raster.Canvas, r: raster.Rect) {
		raster.fill_box(c, raster.Box{rect = r, fill = {10, 20, 30, 255}, opacity = 1})
	}
	black := [4]u8{10, 20, 30, 255}
	white := [4]u8{255, 255, 255, 255}
	inf := math.inf_f32(1)
	nan := math.nan_f32()
	fill(&c, {1e30, 1e30, 1e30, 1e30})
	fill(&c, {nan, nan, nan, nan})
	fill(&c, {-1e30, 0, 5, 5})
	fill(&c, {inf, 0, inf, 5})
	for p in c.pixels do if p != white {
		testing.expect(t, false, "something drew outside the huge or NaN rects")
		break
	}
	fill(&c, {-1e30, -1e30, 2e30, 2e30})
	testing.expect_value(t, raster.pixel(&c, 0, 0), black)
	testing.expect_value(t, raster.pixel(&c, 19, 9), black)

	d := raster.make_canvas(20, 10, {255, 255, 255, 255})
	defer raster.destroy_canvas(&d)
	mask := make([]u8, 4 * 4)
	defer delete(mask)
	for &m in mask do m = 255
	raster.blend_mask(&d, -(1 << 31), 1 << 31, 4, 4, mask, {0, 0, 0, 255}, 1)
	raster.blend_mask(&d, 1 << 31, -(1 << 31), 4, 4, mask, {0, 0, 0, 255}, 1)
	raster.blend_mask(&d, -2, -2, 4, 4, mask, {0, 0, 0, 255}, 1)
	testing.expect_value(t, raster.pixel(&d, 0, 0), [4]u8{0, 0, 0, 255})
	testing.expect_value(t, raster.pixel(&d, 1, 1), [4]u8{0, 0, 0, 255})
	testing.expect_value(t, raster.pixel(&d, 2, 2), white)
	raster.set_clip(&d, {-1e30, -1e30, 2e30, 2e30})
	raster.set_clip(&d, {nan, 0, inf, 5})
	e := raster.crop(&d, {-1e30, -1e30, 2e30, 2e30}, context.temp_allocator)
	testing.expect_value(t, e.w, 20)
	testing.expect_value(t, e.h, 10)
}

// Font sizes above 10000px compute to 10000px, and a glyph too large for a
// mask (the GPU atlas side, 2048px) is not drawn: huge text renders, in
// bounded time, instead of overflowing the bitmap size.
@(test)
limits_huge_font_sizes_render :: proc(t: ^testing.T) {
	for size in ([]string{"100000px", "1000000px", BIG + "px", "99999999999999999999em", "10000px"}) {
		css := fmt.tprintf("#t {{ font-size: %s; position: absolute; left: 0; top: 0 }}", size)
		ui := new_ui(css, {320, 240})
		gler.mount(ui, gler.col(id = "root", children = {gler.text("Wg", id = "t")}))
		gler.update(ui)
		testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "t")).font_size, gler.MAX_FONT_SIZE)
		r := gler.rect(ui, gler.find(ui, "t"))
		testing.expectf(t, finite_rect(r), "%s: rect %v is not finite", size, r)
		start := time.tick_now()
		c := gler.render(ui)
		took := time.tick_since(start)
		testing.expectf(t, took < BUDGET, "%s: render took %v", size, took)
		raster.destroy_canvas(&c)
		gler.destroy(ui)
	}
}

// Large text that fits a mask still draws.
@(test)
limits_large_font_still_draws :: proc(t: ^testing.T) {
	ui := new_ui("#root { background: #fff } #t { font-size: 1500px; line-height: 1; position: absolute; left: 0; top: -600px; color: #000 }", {320, 240})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.text("I", id = "t")}))
	start := time.tick_now()
	c := gler.render(ui)
	took := time.tick_since(start)
	defer raster.destroy_canvas(&c)
	testing.expectf(t, took < BUDGET, "render took %v", took)
	dark := 0
	for p in c.pixels do if p[0] < 64 do dark += 1
	testing.expectf(t, dark > 1000, "a 1500px glyph shows %d dark pixels", dark)
}

// A blur beyond MAX_BLUR_SIGMA blurs by exactly that (so the CPU and the GPU,
// which gets the clamped sigma, agree), in a time that does not grow with it.
@(test)
limits_filter_blur_is_clamped :: proc(t: ^testing.T) {
	Case :: struct {
		huge, limit: string,
		replaces:    bool, // blur() replaces the box; drop-shadow() leaves it over its shadow
	}
	cases := []Case{
		{"blur(2000px)", "blur(532px)", true},
		{"blur(" + BIG + "px)", "blur(532px)", true},
		{"drop-shadow(0 0 100000px red)", "drop-shadow(0 0 532px red)", false},
	}
	build :: proc(ui: ^gler.UI) {
		gler.mount(ui, gler.col(id = "root", children = {gler.col(id = "x", class = "box")}))
	}
	for cs in cases {
		base := `#root { background: #fff } .box { position: absolute; left: 100px; top: 80px; width: 120px; height: 90px; background: #204080 }`
		a, took := render_css(fmt.tprintf("%s .box {{ filter: %s }}", base, cs.huge), build)
		b, _ := render_css(fmt.tprintf("%s .box {{ filter: %s }}", base, cs.limit), build)
		testing.expectf(t, took < BUDGET, "%s took %v", cs.huge, took)
		testing.expectf(t, same_pixels(&a, &b), "%s differs from %s", cs.huge, cs.limit)
		// A blur this wide has spread the box into a faint haze: the box's
		// color is gone, and what is left is smooth. A shadow this wide is
		// too faint to color the page.
		center := raster.pixel(&a, 160, 125)
		corner := raster.pixel(&a, 5, 5)
		if cs.replaces {
			testing.expectf(t, center.r > 200 && center.b > 200, "%s: center %v", cs.huge, center)
		} else {
			testing.expectf(t, center == [4]u8{32, 64, 128, 255}, "%s: center %v", cs.huge, center)
			testing.expectf(t, corner.r == 255 && corner.g > 240 && corner.b > 240, "%s: corner %v", cs.huge, corner)
		}
		if cs.replaces do for k in 0 ..< 3 do testing.expectf(t, abs(int(center[k]) - int(corner[k])) < 40, "%s: center %v vs corner %v", cs.huge, center, corner)
		raster.destroy_canvas(&a)
		raster.destroy_canvas(&b)
	}
}

// backdrop-filter: blur() of any size averages the backdrop (the box's edges
// mirrored) in bounded time, as MAX_BLUR_SIGMA does.
@(test)
limits_backdrop_blur_is_clamped :: proc(t: ^testing.T) {
	build :: proc(ui: ^gler.UI) {
		gler.mount(ui, gler.row(id = "root", children = {gler.col(id = "l", class = "half"), gler.col(id = "r", class = "half"), gler.col(id = "glass")}))
	}
	base := `
#root { background: #fff; width: 320px; height: 240px }
.half { width: 160px; height: 240px; background: #000 }
#r { background: #fff }
#glass { position: absolute; left: 60px; top: 40px; width: 200px; height: 120px; background: rgba(255, 255, 255, 0.01) }
`
	a, took := render_css(fmt.tprintf("%s #glass {{ backdrop-filter: blur(100000px) }}", base), build)
	b, _ := render_css(fmt.tprintf("%s #glass {{ backdrop-filter: blur(532px) }}", base), build)
	defer raster.destroy_canvas(&a)
	defer raster.destroy_canvas(&b)
	testing.expectf(t, took < BUDGET, "render took %v", took)
	testing.expect(t, same_pixels(&a, &b))
	// Black left, white right: inside the glass both are averaged to one grey.
	left, right := raster.pixel(&a, 70, 100), raster.pixel(&a, 250, 100)
	testing.expectf(t, left.r > 40 && left.r < 215, "glass pixel %v is not a blur of the backdrop", left)
	testing.expectf(t, abs(int(left.r) - int(right.r)) < 30, "glass pixels %v and %v differ", left, right)
	outside := raster.pixel(&a, 10, 10)
	testing.expect_value(t, outside, [4]u8{0, 0, 0, 255})
}

// The blur's output does not depend on how it walks the kernel: taps outside
// the buffer count as transparent, or reflect (with mirrored edges), also
// when the kernel is wider than the buffer; a blur large enough for the
// pyramid (raster.blur_plan) stays within its 2/255 of the convolution.
@(test)
limits_blur_matches_a_plain_convolution :: proc(t: ^testing.T) {
	// Reference: every tap of every pixel, edges as the GPU's filter_src does.
	reference :: proc(buf: [][4]f32, w, h: int, sigma: f32, mirror_edges: bool) -> [][4]f32 {
		r := int(math.ceil(3 * sigma))
		k := make([]f32, 2 * r + 1, context.temp_allocator)
		sum: f32
		for &v, j in k {
			d := f32(j - r)
			v = math.exp(-d * d / (2 * sigma * sigma))
			sum += v
		}
		for &v in k do v /= sum
		at :: proc(i, n: int, mirror_edges: bool) -> (int, bool) {
			if !mirror_edges do return i, i >= 0 && i < n
			m := i %% (2 * n)
			return m if m < n else 2 * n - 1 - m, true
		}
		tmp := make([][4]f32, w * h, context.temp_allocator)
		for y in 0 ..< h do for x in 0 ..< w {
			acc: [4]f32
			for v, j in k {
				if sx, ok := at(x + j - r, w, mirror_edges); ok do acc += buf[y * w + sx] * v
			}
			tmp[y * w + x] = acc
		}
		out := make([][4]f32, w * h, context.temp_allocator)
		for y in 0 ..< h do for x in 0 ..< w {
			acc: [4]f32
			for v, j in k {
				if sy, ok := at(y + j - r, h, mirror_edges); ok do acc += tmp[sy * w + x] * v
			}
			out[y * w + x] = acc
		}
		return out
	}
	w, h := 13, 9
	for mirror_edges in ([]bool{false, true}) {
		for sigma in ([]f32{0.5, 2, 5, 11, 40, 300}) {
			buf := make([][4]f32, w * h, context.temp_allocator)
			for &p, k in buf do p = {f32(k * 7 % 11) / 11, f32(k * 5 % 7) / 7, f32(k % 3) / 3, f32(k * 3 % 13) / 13}
			want := reference(buf, w, h, sigma, mirror_edges)
			f := raster.Filters{count = 1}
			f.ops[0] = {kind = .Blur, amount = sigma}
			raster.filter_buffer(buf, w, h, &f, mirror_edges)
			worst: f32
			for p, k in buf do for c in 0 ..< 4 do worst = max(worst, abs(p[c] - want[k][c]))
			bound: f32 = 1e-4 if raster.blur_plan(sigma, w, h).levels == 0 else 2.0 / 255
			testing.expectf(t, worst < bound, "sigma %v, mirror %v: off by %v", sigma, mirror_edges, worst)
		}
	}
}

// A text-shadow blur of any size blurs by MAX_TEXT_BLUR_SIGMA at most: bounded
// memory and time per glyph, a faint red haze where it falls.
@(test)
limits_text_shadow_blur_is_clamped :: proc(t: ^testing.T) {
	build :: proc(ui: ^gler.UI) {
		gler.mount(ui, gler.col(id = "root", children = {gler.text("HH", id = "t")}))
	}
	base := `#root { background: #fff } #t { position: absolute; left: 20px; top: 20px; font-size: 110px; line-height: 1; color: transparent }`
	limit := fmt.tprintf("%vpx", 2 * gler.MAX_TEXT_BLUR_SIGMA)
	a, took := render_css(fmt.tprintf("%s #t {{ text-shadow: 0 0 20000px red }}", base), build)
	b, _ := render_css(fmt.tprintf("%s #t {{ text-shadow: 0 0 %s red }}", base, limit), build)
	defer raster.destroy_canvas(&a)
	defer raster.destroy_canvas(&b)
	testing.expectf(t, took < BUDGET, "render took %v", took)
	testing.expect(t, same_pixels(&a, &b))
	p := raster.pixel(&a, 120, 70)
	testing.expectf(t, p.r == 255 && p.g < 250 && p.g > 150, "shadow pixel %v is not a faint red", p)
}

// A transition of text-shadow passes through many blur sizes; blurred glyphs
// are cached per step of the size, not per pixel fraction, so the cache stays
// small.
@(test)
limits_text_shadow_transition_does_not_fill_the_glyph_cache :: proc(t: ^testing.T) {
	ui := new_ui("", {160, 60})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.text("I", id = "t")}))
	for k in 1 ..= 400 {
		gler.add_stylesheet(ui, "a.css", fmt.tprintf("#t {{ font-size: 12px; text-shadow: 0 0 %vpx red }}", f32(k) / 4))
		c := gler.render(ui)
		raster.destroy_canvas(&c)
	}
	blurred := 0
	for key in ui.fonts.glyphs do if key.blur > 0 do blurred += 1
	// 400 blur sizes from 0.25 to 100px (sigma up to 50): 1/8 px steps to 8,
	// 6% ratios beyond.
	testing.expectf(t, blurred > 0 && blurred <= 100, "%d blurred glyphs cached", blurred)
}

// Numbers past what f32 holds (an infinity once parsed) reach layout, matrices
// and filters as finite values: no NaN from infinity times zero or over
// infinity.
@(test)
limits_huge_numbers_are_bounded :: proc(t: ^testing.T) {
	ui := new_ui(`
#a { white-space: pre; tab-size: 1e40; aspect-ratio: 1e40 / 1e40; z-index: 2147483647;
	filter: contrast(1e39) hue-rotate(1e39deg);
	border-image: linear-gradient(red, blue) 10 / 1 / 1e39; counter-reset: c 1e39 }
`)
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	gler.add(ui, root, gler.text("a\tb", id = "a"))
	gler.update(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	s := gler.computed_style(ui, gler.find(ui, "a"))
	testing.expect_value(t, s.tab_size, gler.Length{gler.MAX_LENGTH, .Auto})
	testing.expect_value(t, s.aspect_ratio, 1)
	testing.expectf(t, s.z_index >= 2147483520, "z-index %v", s.z_index)
	rec := gler.style_records(ui, s)
	testing.expect_value(t, rec.filter.ops[0].amount, gler.MAX_LENGTH)
	angle := rec.filter.ops[1].amount
	testing.expectf(t, !math.is_nan(angle) && !math.is_inf(angle), "hue-rotate angle %v", angle)
	testing.expect_value(t, rec.border_image.outset.lengths[0].value, gler.MAX_LENGTH)
	r := gler.rect(ui, gler.find(ui, "a"))
	testing.expectf(t, finite_rect(r), "rect %v is not finite", r)
	c := gler.render(ui)
	raster.destroy_canvas(&c)
}

// A tile count is checked per axis before the axes multiply: 4e9 tiles by
// 4e9 wrapped an int negative and slipped under the cap.
@(test)
limits_tiny_tiles_are_skipped :: proc(t: ^testing.T) {
	for repeat in ([]string{"space", "round", "repeat"}) {
		c, took := render_css(
			fmt.tprintf("#a {{ width: 100px; height: 100px; background: linear-gradient(red, blue) 0 0 / 0.000000025px 0.000000025px %s; border: 10px solid; border-image: linear-gradient(red, blue) 0.0000000001 %s }}", repeat, repeat),
			proc(ui: ^gler.UI) {gler.mount(ui, gler.col(id = "a"))},
		)
		raster.destroy_canvas(&c)
		testing.expectf(t, took < BUDGET, "%s: render took %v", repeat, took)
	}
}

// Glass much smaller than its blur shows its backdrop's average, as in Chromium: a
// third red is a third red, wherever in the glass the red is.
@(test)
backdrop_of_a_small_box_is_its_average :: proc(t: ^testing.T) {
	build :: proc(ui: ^gler.UI) {
		gler.mount(ui, gler.col(id = "root", children = {gler.col(id = "red"), gler.col(id = "glass")}))
	}
	for left in ([]string{"20px", "60px"}) {
		c, _ := render_css(fmt.tprintf(`#root {{ background: #00f; width: 320px; height: 240px; }} #root > * {{ position: absolute; top: 100px; height: 60px; }}
#red {{ left: %s; width: 20px; background: #f00; }} #glass {{ left: 20px; width: 60px; backdrop-filter: blur(60px); }}`, left), build)
		defer raster.destroy_canvas(&c)
		for p in ([][2]int{{22, 102}, {78, 102}, {50, 130}, {22, 158}, {78, 158}}) {
			got := raster.pixel(&c, p.x, p.y)
			testing.expectf(t, abs(int(got.r) - 85) <= 1 && abs(int(got.b) - 170) <= 1, "red at %s: %v is %v", left, p, got)
		}
	}
}

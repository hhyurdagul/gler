package gler_tests

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import "../gler"
import raster "../gler/raster"
import svg_format "../gler/formats/svg"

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
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "a"), gler.col(id = "b")}))
	c := gler.render(ui, context.temp_allocator)
	red :: proc(c: ^raster.Canvas, r: gler.Rect) -> (box: [4]int) {
		box = {1000, 1000, -1, -1}
		for y in int(r.y) ..< int(r.y + r.h) do for x in int(r.x) ..< int(r.x + r.w) {
			if raster.pixel(c, x, y) != {255, 0, 0, 255} do continue
			box = {min(box[0], x), min(box[1], y), max(box[2], x + 1), max(box[3], y + 1)}
		}
		return
	}
	// 100 - 20 less 20px of offset; 5% of the 80px left is 4px: 10px.
	testing.expect_value(t, red(&c, gler.rect(ui, gler.find(ui, "a"))), [4]int{60, 0, 80, 20})
	testing.expect_value(t, red(&c, gler.rect(ui, gler.find(ui, "b"))), [4]int{70, 55, 90, 75})
}

// Container units mixed with a percentage leave a computed calc() in the
// lists of backgrounds, clip shapes and grids: a sweep of the expressions
// (a container that is resized makes a new one per size) keeps those.
@(test)
review_render_container_calcs_in_lists_survive_a_sweep :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #fff }
#box { container-type: inline-size; width: 100% }
#still { container-type: inline-size; width: 200px }
#bg { height: 20px; background: linear-gradient(#f00, #f00) calc(50% + 10cqw) 0px / 20px 20px no-repeat }
#clip { height: 20px; background: #f00; clip-path: inset(0px calc(10% + 10cqw) 0px 0px) }
#grid { grid-template-columns: calc(10% + 10cqw) 1fr; display: grid }
.cell { height: 20px; background: #00f }
.w { height: 1px; width: calc(10% + 1cqw); min-width: calc(1% + 1cqw); margin-left: calc(2% + 1cqw) }
`, {400, 200})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.col(id = "still", children = {gler.col(id = "bg"), gler.col(id = "clip"), gler.col(id = "grid", children = {gler.col(id = "c0", class = "cell"), gler.col(class = "cell")})}),
		gler.col(id = "box", children = {gler.col(class = "w")}),
	}))
	first := gler.render(ui, context.temp_allocator)
	for k in 0 ..< 400 {
		gler.set_window_size(ui, {401 + f32(k), 200})
		gler.update(ui)
	}
	gler.set_window_size(ui, {400, 200})
	last := gler.render(ui, context.temp_allocator)
	worst, at := max_diff(&first, &last)
	testing.expectf(t, worst == 0, "(%d,%d): %v, then %v", at % first.w, at / first.w, first.pixels[at], last.pixels[at])
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "c0")).w, 40)
}

// A large blur's pyramid reaches past the box: in a small window its levels
// are larger than the window, and so must the GPU's textures of them be.
@(test)
review_render_gpu_large_blur_in_a_small_window_matches_cpu :: proc(t: ^testing.T) {
	s: gler.Gpu_Session
	defer gler.end_gpu_session(&s)
	for css in ([]string {
		`#a { filter: blur(20px) }`,
		`#a { filter: blur(60px) }`,
		`#a { filter: blur(300px) }`,
		`#a { filter: drop-shadow(4px 3px 25px #00f) }`,
		`#b { backdrop-filter: blur(24px) }`,
	}) {
		ui := new_ui(`:root { background: #fff } #a { width: 30px; height: 34px; background: #f00 } #b { width: 30px; height: 20px; margin-top: -25px; opacity: 0.9 }`, {40, 44})
		defer gler.destroy(ui)
		gler.add_stylesheet(ui, "more.css", css)
		gler.mount(ui, gler.col(children = {gler.col(id = "a"), gler.col(id = "b")}))
		if _, ok := gpu_matches_cpu(t, ui, css, s = &s); !ok do return
	}
}

// A gradient whose area starts or ends mid-pixel (a content box after a
// fractional padding, a border image's fractional widths) covers the pixels
// at its edges in part on the GPU too.
@(test)
review_render_gpu_gradients_with_fractional_edges_match_cpu :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #fff }
#a { width: 60px; height: 40px; padding: 5.3px 7.4px 3.6px 4.7px; background: linear-gradient(#000, #00f) content-box }
#b { width: 61px; height: 37px; border: 10px solid red; border-image: linear-gradient(red, blue) 13.4% / 7.3px 5.6px 6.7px 4.4px round }
#c { width: 60px; height: 30px; padding: 2.7px; background: radial-gradient(#f00, #0f0) content-box, conic-gradient(#00f, #ff0) }
`, {120, 130})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "a"), gler.col(id = "b"), gler.col(id = "c")}))
	gpu_matches_cpu(t, ui)
}

// A drop shadow thrown far off the left (or top) leaves the box itself
// whole: its reach on that side does not round the right edge away.
@(test)
review_render_far_drop_shadow_keeps_its_box :: proc(t: ^testing.T) {
	for shadow in ([]string{"-99999999px 0px", "0px -99999999px", "-30000001px -30000001px", "99999999px 99999999px"}) {
		ui := new_ui(`:root { background: #fff } #a { margin: 10px; width: 50px; height: 50px; background: #f00 }`, {80, 80})
		defer gler.destroy(ui)
		gler.mount(ui, gler.col(id = "a"))
		plain := gler.render(ui, context.temp_allocator)
		gler.add_stylesheet(ui, "shadow.css", fmt.tprintf("#a {{ filter: drop-shadow(%s 0px #00f) }}", shadow))
		c := gler.render(ui, context.temp_allocator)
		worst, at := max_diff(&plain, &c)
		testing.expectf(t, worst == 0, "%s: (%d,%d) is %v, not %v", shadow, at % c.w, at / c.w, c.pixels[at], plain.pixels[at])
		if _, ok := gpu_matches_cpu(t, ui, shadow); !ok do return
	}
}

// ...and what is drawn after it in a blurred group is still drawn again as
// far as the blur spreads it.
@(test)
review_render_partial_frame_after_a_far_drop_shadow :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #fff }
#g { filter: blur(2.5px); width: 100px; height: 100px }
#far { width: 10px; height: 10px; background: #0a0 }
#b { width: 20px; height: 20px; margin: 20px; background: #f00; position: relative; z-index: 1 }
#b.on { background: #00f }
`, {400, 400})
	defer gler.destroy(ui)
	FAR :: "drop-shadow(-33554400px -33554400px 0px #00f) "
	gler.add_stylesheet(ui, "far.css", "#far { filter: " + FAR + FAR + FAR + FAR + FAR + FAR + FAR + FAR + " }")
	gler.mount(ui, gler.col(id = "g", children = {gler.col(id = "far"), gler.col(id = "b")}))
	partial_equals_whole(t, ui, "far shadow", {proc(ui: ^gler.UI) {
		n := gler.find(ui, "b")
		gler.set_class(ui, n, "on", !gler.has_class(ui, n, "on"))
	}})
}

// Draws `ui` after each of `steps` over the frame before (partly) on one
// GPU and whole on another, and expects the same px (a blur's to 2 levels:
// it works in a box of what the frame draws, which moves its samples).
@(private = "file")
partial_equals_whole :: proc(t: ^testing.T, ui: ^gler.UI, what: string, steps: []proc(ui: ^gler.UI), loc := #caller_location) {
	part_s, whole_s: gler.Gpu_Session
	defer gler.end_gpu_session(&part_s)
	defer gler.end_gpu_session(&whole_s)
	whole_s.full = true
	for k in 0 ..= len(steps) {
		if k > 0 do steps[k - 1](ui)
		part, ok := gler.render_gpu(ui, context.temp_allocator, session = &part_s)
		if !ok {
			no_gpu(t, loc.procedure)
			return
		}
		whole, whole_ok := gler.render_gpu(ui, context.temp_allocator, session = &whole_s)
		if !testing.expect(t, whole_ok && len(part.pixels) == len(whole.pixels), what, loc = loc) do return
		worst, at := max_diff(&whole, &part)
		testing.expectf(t, worst <= 2, "%s, step %d: (%d,%d) is %v drawn in part, %v whole", what, k, at % part.w, at / part.w, part.pixels[at], whole.pixels[at], loc = loc)
	}
}

// The non-separable blend modes clip a gray that rounding left a hair out
// of range: not to a NaN, which turned a whole pixel black under a source
// of any alpha.
@(test)
review_render_luminosity_of_grays_is_a_number :: proc(t: ^testing.T) {
	for mode in ([]string{"luminosity", "color", "hue", "saturation"}) {
		ui := new_ui(fmt.tprintf(`
:root {{ background: #fff }}
#root {{ width: 256px; height: 8px; background: url(grays) }}
.over {{ height: 2px; background: rgba(0, 0, 0, 0.004); mix-blend-mode: %s }}
.mid {{ background: rgba(128, 128, 128, 0.004) }}
.light {{ background: rgba(255, 255, 255, 0.004) }}
`, mode), {256, 8})
		defer gler.destroy(ui)
		grays: [256 * 8 * 4]u8
		for k in 0 ..< 256 * 8 do grays[4 * k], grays[4 * k + 1], grays[4 * k + 2], grays[4 * k + 3] = u8(k), u8(k), u8(k), 255
		testing.expect_value(t, gler.add_rgba_image(ui, "grays", 256, 8, grays[:]), "")
		gler.mount(ui, gler.col(id = "root", children = {gler.col(class = "over"), gler.col(class = "over mid"), gler.col(class = "over light")}))
		cpu := gler.render(ui, context.temp_allocator)
		bad := 0
		for p, k in cpu.pixels do if abs(int(p[0]) - k % 256) > 2 do bad += 1
		testing.expectf(t, bad == 0, "%s: %d px far from the gray under them", mode, bad)
		if _, ok := gpu_matches_cpu(t, ui, mode); !ok do return
	}
}

// A radial gradient whose shape has no size (a radius of 0, the closest
// side at the box's edge) is the last color all over, as in browsers, and
// stops at lengths keep their distances.
@(test)
review_render_radial_gradients_of_no_size :: proc(t: ^testing.T) {
	RED, BLUE :: [4]u8{255, 0, 0, 255}, [4]u8{0, 0, 255, 255}
	cases := []struct {
		image: string,
		at:    [2]int,
		want:  [4]u8,
	} {
		{"radial-gradient(circle 0px, red, blue)", {20, 20}, BLUE},
		{"radial-gradient(circle 0px, red, blue)", {50, 50}, BLUE}, // its center
		{"radial-gradient(closest-side at left, red, blue)", {20, 20}, BLUE},
		{"radial-gradient(circle closest-side at top left, red, blue)", {90, 90}, BLUE},
		{"radial-gradient(0px 20px, red, blue)", {30, 70}, BLUE},
		{"radial-gradient(20px 0px, red, blue)", {30, 70}, BLUE},
		{"radial-gradient(20px 0px, red, blue)", {50, 50}, BLUE},
		{"repeating-radial-gradient(circle 0px, #ff0001, #0100ff)", {30, 70}, {128, 0, 128, 255}}, // the average
		{"radial-gradient(circle 0px, red 30px, blue 30px)", {50, 70}, RED},
		{"radial-gradient(circle 0px, red 30px, blue 30px)", {50, 90}, BLUE},
		{"radial-gradient(0px 20px, red 30px, blue 30px)", {70, 5}, RED}, // bands along y
		{"radial-gradient(0px 20px, red 30px, blue 30px)", {90, 5}, BLUE},
	}
	for c in cases {
		ui := new_ui(fmt.tprintf(`:root {{ background: #fff }} #a {{ width: 101px; height: 101px; background: %s }}`, c.image), {110, 110})
		defer gler.destroy(ui)
		gler.mount(ui, gler.col(id = "a"))
		cpu := gler.render(ui, context.temp_allocator)
		testing.expectf(t, raster.pixel(&cpu, c.at.x, c.at.y) == c.want, "%s at %v: %v, not %v", c.image, c.at, raster.pixel(&cpu, c.at.x, c.at.y), c.want)
		if _, ok := gpu_matches_cpu(t, ui, c.image); !ok do return
	}
}

// A `use` draws what it references again: a small file repeats a long path,
// or a gradient's stops, thousands of times. The memory it takes stays that
// of one drawing, and past what it may read in all the rest is not drawn.
@(test)
review_render_svg_uses_do_not_multiply_memory :: proc(t: ^testing.T) {
	file :: proc(attrs: string, points, doublings: int, allocator := context.temp_allocator) -> string {
		b := strings.builder_make(allocator)
		strings.write_string(&b, `<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><defs><path id="g0" `)
		strings.write_string(&b, attrs)
		strings.write_string(&b, ` d="M0 0`)
		for k in 0 ..< points do fmt.sbprintf(&b, "a5 5 0 0 1 %d 1", 1 - 2 * (k % 2))
		strings.write_string(&b, `"/>`)
		for k in 1 ..= doublings do fmt.sbprintf(&b, `<g id="g%d"><use href="#g%d"/><use href="#g%d"/></g>`, k, k - 1, k - 1)
		fmt.sbprintf(&b, `</defs><rect width="4" height="4" fill="red"/><use href="#g%d"/></svg>`, doublings)
		return strings.to_string(b)
	}
	peak :: proc(t: ^testing.T, svg: string) -> i64 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		arena: mem.Dynamic_Arena
		mem.dynamic_arena_init(&arena, mem.tracking_allocator(&track), mem.tracking_allocator(&track))
		defer mem.dynamic_arena_destroy(&arena)
		context.temp_allocator = mem.dynamic_arena_allocator(&arena)
		pixels, _, err := svg_format.render(transmute([]u8)svg, 16, 16, {0, 0, 0, 255}, context.temp_allocator)
		testing.expect_value(t, err, "")
		testing.expect(t, len(pixels) == 256 && pixels[17] == {255, 0, 0, 255}, "what comes before is drawn")
		return track.peak_memory_allocated
	}
	for attrs in ([]string{`fill="none"`, `fill="none" stroke="#000" stroke-width="0.01" stroke-dasharray="1 2 3"`, `transform="translate(100 0)"`}) {
		one, many := peak(t, file(attrs, 400, 0)), peak(t, file(attrs, 400, 8))
		testing.expectf(t, many < 2 * one + 5_000_000, "%s: 256 uses take %d bytes, one %d", attrs, many, one)
	}
	// 2^15 uses of a 400 KB path: 13 GB to read.
	peak(t, file(`fill="none" stroke="#000" transform="translate(100 0)"`, 24_000, 15))
}

// A CMYK JPEG shows its colors: its four samples were taken for red, green,
// blue and an alpha. (halves-cmyk.jpg: 16 × 16, #c01020 then #1040d0, by
// ImageMagick.)
@(test)
review_render_cmyk_jpeg_is_converted :: proc(t: ^testing.T) {
	img, err := raster.decode_image(#load("data/formats/halves-cmyk.jpg"), 64, context.temp_allocator)
	testing.expect_value(t, err, "")
	testing.expect_value(t, [2]int{img.w, img.h}, [2]int{16, 16})
	for want, k in ([2][4]u8{{0xc0, 0x10, 0x20, 255}, {0x10, 0x40, 0xd0, 255}}) {
		got := img.pixels[8 * 16 + 3 + 9 * k]
		for c in 0 ..< 4 do testing.expectf(t, abs(int(got[c]) - int(want[c])) <= 3, "%v, not %v", got, want)
	}
}

// One SVG shown in more colors (and sizes) than four at a time: each is in
// its own, where the fifth on showed the natural raster, black and scaled.
@(test)
review_render_svg_in_many_colors_at_once :: proc(t: ^testing.T) {
	COLORS := [?]gler.Color{{255, 0, 0, 255}, {0, 200, 0, 255}, {0, 0, 255, 255}, {255, 200, 0, 255}, {0, 200, 200, 255}, {200, 0, 200, 255}, {120, 60, 0, 255}}
	ui := new_ui(`:root { background: #fff } #root { flex-direction: row } image { width: 16px; height: 16px }`, {200, 40})
	defer gler.destroy(ui)
	testing.expect_value(t, gler.add_image(ui, "dot", transmute([]u8)string(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><rect width="24" height="24" fill="currentColor"/></svg>`)), "")
	icons: [len(COLORS)]gler.Desc
	for c, k in COLORS {
		gler.add_stylesheet(ui, fmt.tprintf("c%d.css", k), fmt.tprintf("#i%d {{ color: rgb(%d, %d, %d) }}", k, c.r, c.g, c.b))
		icons[k] = gler.image("dot", id = fmt.tprintf("i%d", k))
	}
	gler.mount(ui, gler.row(id = "root", children = icons[:]))
	for _ in 0 ..< 3 {
		canvas := gler.render(ui, context.temp_allocator)
		for c, k in COLORS {
			r := gler.rect(ui, gler.find(ui, fmt.tprintf("i%d", k)))
			testing.expect_value(t, raster.pixel(&canvas, int(r.x) + 8, int(r.y) + 8), c)
		}
	}
}

// A drop shadow at the window's edge is what it is in a larger window: the
// part of the image its offset moves out still blurs into the window.
@(test)
review_render_drop_shadow_at_the_window_edge :: proc(t: ^testing.T) {
	for shadow in ([]string{"10px 12px 3px #f00", "9px 14px 8px #f00", "-8px -9px 4px #00f", "-12px -8px 9px #00f", "6px 5px 0px #0a0"}) {
		crop :: proc(shadow: string, window, at: int) -> (ui: ^gler.UI) {
			ui = new_ui(fmt.tprintf(`:root {{ background: #fff }} #a {{ position: absolute; left: %dpx; top: %dpx; width: 24px; height: 20px; background: #888; filter: drop-shadow(%s) }}`, at, at + 2, shadow), {f32(window), f32(window)})
			gler.mount(ui, gler.col(id = "a"))
			return
		}
		small, large := crop(shadow, 40, 9), crop(shadow, 120, 9 + 40)
		defer gler.destroy(small)
		defer gler.destroy(large)
		a, b := gler.render(small, context.temp_allocator), gler.render(large, context.temp_allocator)
		worst, at := 0, [2]int{}
		for y in 0 ..< 40 do for x in 0 ..< 40 {
			p, q := a.pixels[y * 40 + x], b.pixels[(y + 40) * 120 + x + 40]
			for c in 0 ..< 4 do if d := abs(int(p[c]) - int(q[c])); d > worst do worst, at = d, {x, y}
		}
		testing.expectf(t, worst <= 3, "%s: %v at %v, %v in the larger window", shadow, a.pixels[at.y * 40 + at.x], at, b.pixels[(at.y + 40) * 120 + at.x + 40])
		if _, ok := gpu_matches_cpu(t, small, shadow); !ok do return
	}
}

// A frame larger than 8192 px a side (a window across several screens),
// and one of a fraction of a px, on the GPU as on the CPU.
@(test)
review_render_gpu_frames_of_odd_sizes :: proc(t: ^testing.T) {
	for size in ([][2]f32{{9000, 12}, {12, 9000}, {0.4, 0.4}, {30.5, 20.25}}) {
		ui := new_ui(`:root { background: #fff } #a { width: 100%; height: 100%; background: linear-gradient(to right, #f00, #00f) }`, {30, 20})
		defer gler.destroy(ui)
		gler.set_window_size(ui, size)
		gler.mount(ui, gler.col(id = "a"))
		if _, ok := gpu_matches_cpu(t, ui, fmt.tprint(size)); !ok do return
	}
}

// A lossless WebP of one color takes no bits per pixel: 34 bytes asked for
// 16384 × 16384 px, over 2 GB to decode. It is refused, as a PNG or JPEG of
// that size is; one within the limit still loads.
@(test)
review_render_webp_pixel_limit :: proc(t: ^testing.T) {
	file :: proc(w, h: u64) -> (d: [34]u8) {
		// 'VP8L': width and height less one, no alpha, version 0; no
		// transform, no color cache, one code group; five codes of one symbol.
		bits := (w - 1) | (h - 1) << 14
		for k in 0 ..< 5 do bits |= 1 << uint(35 + 4 * k)
		copy(d[:], "RIFF")
		copy(d[8:], "WEBPVP8L")
		d[4], d[16], d[20] = 26, 14, 0x2f
		for k in 0 ..< 8 do d[21 + k] = u8(bits >> uint(8 * k))
		return
	}
	bomb, small := file(16384, 16384), file(300, 200)
	_, err := raster.decode_image(bomb[:], 2048, context.temp_allocator)
	testing.expect_value(t, err, "WebP image too large")
	img, serr := raster.decode_image(small[:], 2048, context.temp_allocator)
	testing.expect_value(t, serr, "")
	testing.expect_value(t, [2]int{img.w, img.h}, [2]int{300, 200})
}

// An arc of millions of px of radius keeps its curve: it took one line,
// its chord, where the angle of a line rounded to nothing.
@(test)
review_render_huge_arcs_are_not_chords :: proc(t: ^testing.T) {
	for r in ([]f32{1e5, 1e6, 3e6, 1e8}) {
		arcs := make([dynamic]raster.Path_Seg, context.temp_allocator)
		raster.path_arc(&arcs, {r, 0}, {0, r}, r, r, 0, false, true)
		points := make([dynamic][2]f32, context.temp_allocator)
		for a in arcs do raster.flatten_segment(&points, a, raster.PATH_TOLERANCE)
		testing.expectf(t, len(points) == raster.PATH_MAX_LINES, "radius %v: %d lines", r, len(points))
	}
}

// A path drawn into a canvas mirrored by a negative scale is as smooth as
// the path itself.
@(test)
review_render_canvas_path_mirrored :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	PATH :: "M0 -1 C 0.6 -1 1 -0.6 1 0 C 1 0.6 0.6 1 0 1 C -0.6 1 -1 0.6 -1 0 C -1 -0.6 -0.6 -1 0 -1 Z"
	plain, err := gler.add_canvas(ui, "plain", 120, 120)
	mirrored, err2 := gler.add_canvas(ui, "mirrored", 120, 120)
	testing.expect(t, err == "" && err2 == "")
	testing.expect_value(t, gler.canvas_path(plain, PATH, {255, 0, 0, 255}, {60, 60}, 50), "")
	testing.expect_value(t, gler.canvas_path(mirrored, PATH, {255, 0, 0, 255}, {60, 60}, -50), "")
	a, _, _ := gler.canvas_pixels(plain)
	b, _, _ := gler.canvas_pixels(mirrored)
	worst := 0
	for p, k in a do for c in 0 ..< 4 do worst = max(worst, abs(int(p[c]) - int(b[k][c])))
	testing.expectf(t, worst <= 2, "the two differ by %d", worst)
}

// The pixel at `x`, `y` of the first element of `css` on a white page.
@(private = "file")
pixel_of :: proc(css: string, x, y: int) -> [4]u8 {
	ui := new_ui(fmt.tprintf(":root {{ background: #fff }} #a {{ width: 80px; height: 50px; margin: 25px 30px; %s }}", css), {140, 100})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "a"))
	c := gler.render(ui, context.temp_allocator)
	return c.pixels[y * c.w + x]
}

// A corner radius smaller than what grows it (a shadow's spread, the margin
// of clip-path's margin box) grows by less, and none stays none: 3px and a
// spread of 12px is a radius of 9.9px, not 15 (values from Chromium).
@(test)
review_render_grown_radii :: proc(t: ^testing.T) {
	RED :: [4]u8{255, 0, 0, 255}
	testing.expect_value(t, pixel_of("box-shadow: 0 0 0 12px red; border-radius: 3px", 22, 16), RED)
	testing.expect_value(t, pixel_of("box-shadow: 0 0 0 12px red; border-radius: 3px", 18, 13), [4]u8{255, 255, 255, 255})
	// The margin box of a sharp box: sharp too.
	testing.expect_value(t, pixel_of("clip-path: margin-box; box-shadow: 0 0 0 60px red", 0, 0), RED)
	// The hole of an inset shadow, grown by a negative spread.
	testing.expect_value(t, pixel_of("box-shadow: inset 12px 12px 0 -4px red", 38, 33), [4]u8{255, 255, 255, 255})
}

// A repeating gradient whose stops are all in one place is its last color
// (it was drawn as one that does not repeat), and one of a period too fine
// to draw its average.
@(test)
review_render_repeating_gradients_of_no_period :: proc(t: ^testing.T) {
	BLUE, PURPLE :: [4]u8{0, 0, 255, 255}, [4]u8{128, 0, 128, 255}
	for css in ([]string{"linear-gradient(90deg, red 5px, blue 5px)", "radial-gradient(red 5px, blue 5px)", "conic-gradient(red 20deg, blue 20deg)"}) {
		for x in ([]int{31, 72, 108}) do testing.expect_value(t, pixel_of(fmt.tprintf("background: repeating-%s", css), x, 40), BLUE)
	}
	testing.expect_value(t, pixel_of("background: repeating-radial-gradient(circle 0px, #ff0001, #0100ff)", 50, 40), PURPLE)
}

// The half covered pixels at the edge of a rotated or shifted gradient or
// image take the color just inside: their centers lie outside, where the
// next tile's other end showed (blue at the red end). An edge the tile and
// its area share is anti-aliased once.
@(test)
review_render_edges_of_repeated_backgrounds :: proc(t: ^testing.T) {
	pixels := [8]u8{255, 0, 0, 255, 0, 0, 255, 255}
	for css in ([]string {
			"background: linear-gradient(red 50%, blue 50%); transform: rotate(30deg)",
			"background: linear-gradient(red 50%, blue 50%) no-repeat; transform: rotate(30deg)",
			"background: url(two) 0 0 / 100% 100%; transform: rotate(30deg)",
			"background: linear-gradient(red 50%, blue 50%); transform: translate(.4px, .4px)",
		}) {
		ui := new_ui(fmt.tprintf(":root {{ background: #fff }} #a {{ width: 80px; height: 50px; margin: 25px 30px; %s }}", css), {140, 100})
		defer gler.destroy(ui)
		_ = gler.add_rgba_image(ui, "two", 1, 2, pixels[:])
		gler.mount(ui, gler.col(id = "a"))
		c := gler.render(ui, context.temp_allocator)
		// Above the middle (along the box's own y) all is red over white.
		sn, cs: f32 = 0.5, 0.8660254
		if strings.contains(css, "translate") do sn, cs = 0, 1
		blue := 0
		for p, k in c.pixels {
			x, y := f32(k % c.w) + 0.5 - 70, f32(k / c.w) + 0.5 - 50
			if y * cs - x * sn < -15 && p.r < 250 do blue += 1
		}
		testing.expectf(t, blue == 0, "%s: %d px of the other end", css, blue)
		if strings.contains(css, "gradient") && strings.contains(css, "rotate") {
			// (Over white, the red's cover is how little green is left: 80 × 50 px in all.)
			cover := 0
			for p in c.pixels do cover += 255 - int(p.g)
			testing.expectf(t, abs(f32(cover) / 255 - 4000) < 12, "%s: covers %v px, not 4000", css, f32(cover) / 255)
		}
		if _, ok := gpu_matches_cpu(t, ui, css, 6); !ok do return
	}
}

// An SVG without a viewBox is stretched over the size it is drawn at (as
// browsers do); one with a viewBox keeps its ratio.
@(test)
review_render_svg_without_a_viewbox_stretches :: proc(t: ^testing.T) {
	for box in ([]string{"", `viewBox="0 0 20 20"`}) {
		ui := new_ui(`:root { background: #fff } #a { width: 80px; height: 20px; background: url(sq) 0 0 / 100% 100% }`, {80, 20})
		defer gler.destroy(ui)
		svg := fmt.tprintf(`<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20" %s><rect width="20" height="20" fill="red"/></svg>`, box)
		testing.expect_value(t, gler.add_image(ui, "sq", transmute([]u8)svg), "")
		gler.mount(ui, gler.col(id = "a"))
		c := gler.render(ui, context.temp_allocator)
		testing.expect_value(t, raster.pixel(&c, 5, 10), [4]u8{255, 0, 0, 255} if box == "" else [4]u8{255, 255, 255, 255})
		testing.expect_value(t, raster.pixel(&c, 40, 10), [4]u8{255, 0, 0, 255})
	}
}

// The first element of `css`, on the CPU and (compared) the GPU.
@(private = "file")
render_of :: proc(t: ^testing.T, css: string) -> raster.Canvas {
	ui := new_ui(fmt.tprintf(":root {{ background: #fff }} #a {{ width: 80px; height: 50px; margin: 25px 30px; %s }}", css), {140, 100})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "a"))
	c := gler.render(ui, context.temp_allocator)
	gpu_matches_cpu(t, ui, css, 4)
	return c
}

// A corner's radius can pass the middle of its box where its neighbors' are
// smaller: a quarter of an ellipse, a leaf. Only the part in the corner's own
// quarter was cut, and a border's inner edge took a rounder curve.
@(test)
review_render_corners_past_the_middle :: proc(t: ^testing.T) {
	WHITE, RED, BLUE :: [4]u8{255, 255, 255, 255}, [4]u8{255, 0, 0, 255}, [4]u8{0, 0, 255, 255}
	// The ellipse around (110, 75) by 80 × 50: at x = 80, down to y = 28.6.
	c := render_of(t, "background: red; border-radius: 100% 0 0 0")
	testing.expect_value(t, raster.pixel(&c, 78, 26), WHITE)
	testing.expect_value(t, raster.pixel(&c, 32, 55), WHITE)
	testing.expect_value(t, raster.pixel(&c, 80, 30), RED)
	c = render_of(t, "background: linear-gradient(red, red); transform: scaleX(-1); border-radius: 100% 0 0 0")
	testing.expect_value(t, raster.pixel(&c, 61, 26), WHITE)
	testing.expect_value(t, raster.pixel(&c, 59, 30), RED)
	// A leaf with a border as wide along its curves as along its sides.
	c = render_of(t, "background: red; border-radius: 50px 0; border: 5px solid blue")
	d: f32 = 47.5 * 0.70710678
	testing.expect_value(t, raster.pixel(&c, int(80 - d), int(75 - d)), BLUE)
	testing.expect_value(t, raster.pixel(&c, int(80 - d + 4), int(75 - d + 4)), RED)
	d = 46 * 0.70710678 // near the inner edge
	testing.expect_value(t, raster.pixel(&c, int(80 - d), int(75 - d)), BLUE)
	render_of(t, "background: linear-gradient(red, green) content-box; border-radius: 50px 0; border: 5px solid blue; padding: 4px 9px 2px")
	// Its overflow is cut there too.
	testing.expect_value(t, raster.pixel(&c, 32, 28), WHITE)
}

// A blurred shadow follows each corner: a leaf's was that of its middle's
// quarters, an ellipse's that of a rounder box (values from Chromium, within
// what 4 rows of samples give).
@(test)
review_render_blurred_shadow_corners :: proc(t: ^testing.T) {
	near :: proc(t: ^testing.T, c: ^raster.Canvas, x, y, want: int, loc := #caller_location) {
		p := raster.pixel(c, x, y)
		testing.expectf(t, abs(int(p.g) - want) <= 32, "(%d, %d): %d, not %d", x, y, p.g, want, loc = loc)
	}
	c := render_of(t, "box-shadow: 5px 5px 8px red; border-radius: 0 100% 0 100%")
	near(t, &c, 96, 38, 249)
	near(t, &c, 86, 72, 241)
	c = render_of(t, "box-shadow: 0 0 10px red; border-radius: 50%")
	near(t, &c, 40, 32, 165)
}

// A color hint at the very start (or end) of its part is a sharp edge, and
// one near it keeps its curve.
@(test)
review_render_gradient_hints_at_the_ends :: proc(t: ^testing.T) {
	RED, BLUE :: [4]u8{255, 0, 0, 255}, [4]u8{0, 0, 255, 255}
	testing.expect_value(t, pixel_of("background: linear-gradient(red, 0%, blue)", 40, 27), BLUE)
	testing.expect_value(t, pixel_of("background: linear-gradient(red, 100%, blue)", 40, 72), RED)
	testing.expect_value(t, pixel_of("background: linear-gradient(red 20%, 20%, blue 60%)", 40, 37), BLUE)
	// Chromium's (174, 0, 80) at 7% with a hint at 20%.
	p := pixel_of("background: linear-gradient(red, 20%, blue)", 40, 28)
	testing.expectf(t, abs(int(p.r) - 174) < 4, "%v, not 174 red", p)
}

// Dashes as Chromium fits them: the count whose gap is nearer to the wanted
// one, and two shorter ones on a side too short for two and a gap.
@(test)
review_render_dashes_are_fitted :: proc(t: ^testing.T) {
	runs :: proc(c: ^raster.Canvas, x: int) -> (n: int) {
		was := false
		for y in 0 ..< c.h {
			on := raster.pixel(c, x, y).g < 128
			if on && !was do n += 1
			was = on
		}
		return
	}
	// 50px in dashes of 16: three with 1px gaps, not two with 18.
	c := render_of(t, "border-left: 8px dashed red")
	testing.expect_value(t, runs(&c, 33), 3)
	// 24px dashes and a gap of 12 in 50px: 20, 10 and 20.
	c = render_of(t, "border-left: 12px dashed red")
	testing.expect_value(t, runs(&c, 33), 2)
	testing.expect_value(t, raster.pixel(&c, 33, 46), [4]u8{255, 255, 255, 255})
}

// A negative outline-offset larger than the box leaves the outline's own
// two lines on each axis, in the middle, rather than nothing.
@(test)
review_render_outline_offset_past_the_middle :: proc(t: ^testing.T) {
	RED, WHITE :: [4]u8{255, 0, 0, 255}, [4]u8{255, 255, 255, 255}
	c := render_of(t, "outline: 4px solid red; outline-offset: -30px")
	testing.expect_value(t, raster.pixel(&c, 70, 47), RED)
	testing.expect_value(t, raster.pixel(&c, 57, 53), RED)
	testing.expect_value(t, raster.pixel(&c, 70, 44), WHITE)
	c = render_of(t, "outline: 4px solid red; outline-offset: -3000px")
	testing.expect_value(t, raster.pixel(&c, 70, 50), RED)
	testing.expect_value(t, raster.pixel(&c, 64, 50), WHITE)
}

// A fixed background under a transform is the box's own, as in browsers.
@(test)
review_render_fixed_background_under_a_transform :: proc(t: ^testing.T) {
	c := render_of(t, "background: linear-gradient(red 20%, blue 20%) fixed; transform: translate(0, 20px)")
	testing.expect_value(t, raster.pixel(&c, 70, 53), [4]u8{255, 0, 0, 255}) // the window's: blue from 40
	testing.expect_value(t, raster.pixel(&c, 70, 57), [4]u8{0, 0, 255, 255})
}

// A groove or ridge of an odd width splits on a whole pixel, as Chromium
// does (the middle pixel is the outer line's at the top and left, the inner
// one's at the bottom and right and all around a rounded box), rather than
// mixing both shades in the middle one; one of 1px is solid.
@(test)
review_render_ridges_of_odd_widths :: proc(t: ^testing.T) {
	for rounded in ([]bool{false, true}) do for w in ([]int{1, 3, 5}) {
		lit := [4]u8{0, 170 if w == 1 else 255, 0, 255}
		c := render_of(t, fmt.tprintf("border: %dpx groove #00aa00; border-radius: %dpx", w, 8 if rounded else 0))
		for d in 0 ..< w {
			top, bottom := raster.pixel(&c, 70, 25 + d), raster.pixel(&c, 70, 74 - d)
			dark_top := w > 1 && (d < w / 2 || (d == w / 2 && !rounded))
			dark_bottom := w > 1 && d >= w / 2
			testing.expectf(t, top == ([4]u8{0, 86, 0, 255} if dark_top else lit), "%dpx, top line %d: %v", w, d, top)
			testing.expectf(t, bottom == ([4]u8{0, 86, 0, 255} if dark_bottom else lit), "%dpx, bottom line %d: %v", w, d, bottom)
		}
	}
}

// An SVG of another shape than its two sides' steps (past 64 px each side
// was rounded up by itself: 120 × 90 drew 120 × 92) is drawn in its own
// shape: preserveAspectRatio centered a smaller one in it, all edges soft.
@(test)
review_render_svg_keeps_its_shape_at_any_size :: proc(t: ^testing.T) {
	SVG :: `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 4 3"><rect width="4" height="3" fill="red"/></svg>`
	for size in ([][2]f32{{120, 90}, {90, 120}, {200, 150}, {1000, 750}}) {
		ui := new_ui(fmt.tprintf(":root {{ background: #fff }} #a {{ width: %dpx; height: %dpx }}", size.x, size.y), size)
		defer gler.destroy(ui)
		svg := SVG if size.x > size.y else `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 3 4"><rect width="3" height="4" fill="red"/></svg>`
		testing.expect_value(t, gler.add_image(ui, "pic", transmute([]u8)svg), "")
		gler.mount(ui, gler.image("pic", id = "a"))
		c := gler.render(ui, context.temp_allocator)
		other := 0
		for p in c.pixels do if p != {255, 0, 0, 255} do other += 1
		testing.expectf(t, other == 0, "%v: %d px not fully red", size, other)
	}
}

// A closed subpath of one point is a dot under a round or square cap.
@(test)
review_render_svg_closed_point_is_a_dot :: proc(t: ^testing.T) {
	ui := new_ui(`:root { background: #fff } #a { width: 40px; height: 40px }`, {40, 40})
	defer gler.destroy(ui)
	SVG :: `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 40 40" stroke="red" stroke-width="10" stroke-linecap="round"><path d="M10 10z"/><path d="M30 30"/></svg>`
	testing.expect_value(t, gler.add_image(ui, "dot", transmute([]u8)string(SVG)), "")
	gler.mount(ui, gler.image("dot", id = "a"))
	c := gler.render(ui, context.temp_allocator)
	testing.expect_value(t, raster.pixel(&c, 10, 10), [4]u8{255, 0, 0, 255})
	testing.expect_value(t, raster.pixel(&c, 30, 30), [4]u8{255, 255, 255, 255})
}

// Dots (dashes of no length under a round cap) begin with the first one, at
// the line's start.
@(test)
review_render_svg_first_dot_of_a_dotted_line :: proc(t: ^testing.T) {
	ui := new_ui(`:root { background: #fff } #a { width: 40px; height: 20px }`, {40, 20})
	defer gler.destroy(ui)
	SVG :: `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 40 20"><path d="M10 10h25" stroke="red" stroke-width="6" stroke-linecap="round" stroke-dasharray="0 10"/></svg>`
	testing.expect_value(t, gler.add_image(ui, "dots", transmute([]u8)string(SVG)), "")
	gler.mount(ui, gler.image("dots", id = "a"))
	c := gler.render(ui, context.temp_allocator)
	for x in ([]int{10, 20, 30}) do testing.expect_value(t, raster.pixel(&c, x, 10), [4]u8{255, 0, 0, 255})
	testing.expect_value(t, raster.pixel(&c, 15, 10), [4]u8{255, 255, 255, 255})
}

// An image in a leaf with a border, drawn alike by both renderers.
@(test)
review_render_image_in_uneven_corners :: proc(t: ^testing.T) {
	for css in ([]string{"border-radius: 50px 0; border: 5px solid blue", "border-radius: 0 100% 0 100%; padding: 6px; border: 3px solid blue", "border-radius: 9999px; border: 2.5px solid blue"}) {
		ui := new_ui(fmt.tprintf(":root {{ background: #fff }} #a {{ width: 80px; height: 50px; margin: 10px; %s }}", css), {100, 70})
		defer gler.destroy(ui)
		RED := [4]u8{255, 0, 0, 255}
		_ = gler.add_rgba_image(ui, "red", 1, 1, RED[:])
		gler.mount(ui, gler.image("red", id = "a"))
		if _, ok := gpu_matches_cpu(t, ui, css, 4); !ok do return
	}
}

// The pieces of a border image, and a gradient's tiles in them, meet on whole
// pixels: with widths like 6.5px (or a scaled window) the page showed through
// as a grid of light lines.
@(test)
review_render_border_image_has_no_seams :: proc(t: ^testing.T) {
	for v in ([]string{"30% fill / 6.5px", "30% fill / 13% / 2.3px", "30% fill / 6px / 0 round", "30% fill / 6px / 0 repeat", "30% fill / 6.5px / 3.2px round repeat"}) {
		c := render_of(t, fmt.tprintf("border: 4px solid; border-image: linear-gradient(red, red) %s", v))
		seams := 0
		for y in 27 ..< 73 do for x in 32 ..< 108 do if raster.pixel(&c, x, y) != {255, 0, 0, 255} do seams += 1
		testing.expectf(t, seams == 0, "border-image %s: %d px not covered", v, seams)
	}
}

// A border image over a background color replaces the border's own style:
// that was drawn under it, where the image is translucent or has gaps.
@(test)
review_render_border_image_over_a_color :: proc(t: ^testing.T) {
	c := render_of(t, "background: white; border: 9px solid blue; border-image: linear-gradient(90deg, red 50%, transparent 50%) 20%")
	testing.expect_value(t, raster.pixel(&c, 35, 50), [4]u8{255, 0, 0, 255})
	testing.expect_value(t, raster.pixel(&c, 105, 50), [4]u8{255, 255, 255, 255})
	c = render_of(t, "background: lime; border: 9px solid; border-image: linear-gradient(transparent, transparent) 20%")
	testing.expect_value(t, raster.pixel(&c, 35, 50), [4]u8{0, 255, 0, 255})
}

// A blending child of a box with a backdrop-filter blends with the box's own
// content (it is a stacking context), not with the filtered backdrop.
@(test)
review_render_blending_over_a_backdrop_filter :: proc(t: ^testing.T) {
	ui := new_ui(`:root { background: #fff } #a { width: 60px; height: 40px; backdrop-filter: blur(3px) } #b { width: 30px; height: 40px; background: #0a0; mix-blend-mode: overlay } #a.on { background: white }`, {60, 40})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "a", children = {gler.col(id = "b")}))
	c := gler.render(ui, context.temp_allocator)
	testing.expect_value(t, raster.pixel(&c, 10, 20), [4]u8{0, 170, 0, 255})
	gpu_matches_cpu(t, ui)
	gler.set_class(ui, gler.find(ui, "a"), "on", true)
	c = gler.render(ui, context.temp_allocator)
	testing.expect_value(t, raster.pixel(&c, 10, 20), [4]u8{255, 255, 255, 255})
}

// A filter is part of its box: under a transform a drop shadow's offset
// turns with it, and offset and blur scale (they stayed as in the window).
@(test)
review_render_filters_under_a_transform :: proc(t: ^testing.T) {
	RED, BLUE, WHITE :: [4]u8{255, 0, 0, 255}, [4]u8{0, 0, 255, 255}, [4]u8{255, 255, 255, 255}
	// Turned a quarter: right is down, the box at 45..95 × 10..90.
	c := render_of(t, "background: red; transform: rotate(90deg); filter: drop-shadow(8px 0 0 blue)")
	testing.expect_value(t, raster.pixel(&c, 70, 94), BLUE)
	testing.expect_value(t, raster.pixel(&c, 98, 50), WHITE)
	c = render_of(t, "background: red; transform: scale(-0.5, 0.5); filter: drop-shadow(20px 0 0 blue)")
	testing.expect_value(t, raster.pixel(&c, 45, 50), BLUE)
	testing.expect_value(t, raster.pixel(&c, 38, 50), WHITE)
	// An ancestor's transform too, and a blur: 12px at half the size is 6.
	page := `:root { background: #fff } #out { width: 100px; height: 80px; transform: scale(.5) } #a { margin: 20px; width: 60px; height: 40px; background: red; filter: blur(12px) } #b { position: absolute; left: 35px; top: 30px; width: 30px; height: 20px; background: red; filter: blur(6px) }`
	pics: [2]raster.Canvas
	for &pic, k in pics {
		ui := new_ui(page, {100, 80})
		defer gler.destroy(ui)
		gler.mount(ui, gler.col(id = "out", children = {gler.col(id = "a")}) if k == 0 else gler.col(id = "b"))
		pic = gler.render(ui, context.temp_allocator)
		gpu_matches_cpu(t, ui, "a scaled blur", 3)
	}
	worst, at := max_diff(&pics[0], &pics[1])
	testing.expectf(t, worst <= 3, "a blur of 12px at half the size is not one of 6: %d off at (%d, %d)", worst, at % 100, at / 100)
}

// The middle of a border image tiles at the edges' scale: its rows go on
// from those of the left and right edges.
@(test)
review_render_border_image_middle_lines_up :: proc(t: ^testing.T) {
	ui := new_ui(`:root { background: #fff } #a { width: 80px; height: 50px; border: 4px solid; border-image: url(rows) 1 2 fill / 6.5px / 0 stretch repeat }`, {80, 50})
	defer gler.destroy(ui)
	rows: [8 * 8][4]u8
	for &p, k in rows do p = {u8(k / 8 * 30), 0, 0, 255}
	testing.expect_value(t, gler.add_rgba_image(ui, "rows", 8, 8, ([^]u8)(&rows)[:size_of(rows)]), "")
	gler.mount(ui, gler.col(id = "a"))
	c := gler.render(ui, context.temp_allocator)
	for y in 8 ..< 42 do testing.expectf(t, raster.pixel(&c, 2, y) == raster.pixel(&c, 40, y), "row %d: %v at the edge, %v in the middle", y, raster.pixel(&c, 2, y), raster.pixel(&c, 40, y))
}

// A gradient filling a box whose size is no whole number of px ends in its
// last color, not in the start of the next tile, where the box is painted
// up to the next px.
@(test)
review_render_gradient_ends_at_a_rounded_edge :: proc(t: ^testing.T) {
	ui := new_ui(`:root { background: #fff } #a { width: 100%; height: 100%; background: linear-gradient(to right, #f00, #00f) }`, {30, 20})
	defer gler.destroy(ui)
	gler.set_window_size(ui, {30.5, 20})
	gler.mount(ui, gler.col(id = "a"))
	c := gler.render(ui, context.temp_allocator)
	testing.expectf(t, c.pixels[30][2] > 240, "the last column: %v", c.pixels[30])
}

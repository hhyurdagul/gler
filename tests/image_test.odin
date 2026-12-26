package gler_tests

import "core:os"
import "core:strings"
import "core:math"
import "core:testing"
import "../gler"
import raster "../gler/raster"

// A w x h PNG: left half red, right half blue.
@(private)
halves_png :: proc(w, h: int) -> []byte {
	c := raster.make_canvas(w, h, {0, 0, 255, 255}, context.temp_allocator)
	for y in 0 ..< h do for x in 0 ..< w / 2 do c.pixels[y * w + x] = {255, 0, 0, 255}
	data, ok := raster.encode_png(&c, context.temp_allocator)
	assert(ok)
	return data
}

RED :: [4]u8{255, 0, 0, 255}
BLUE :: [4]u8{0, 0, 255, 255}

@(test)
image_sizes_and_fits :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: flex-start; gap: 0 }
#wide { width: 80px }
#short { height: 10px }
.box { width: 80px; height: 80px }
#contain { object-fit: contain }
#cover { object-fit: cover }
`, {400, 400})
	defer gler.destroy(ui)
	testing.expect_value(t, gler.add_image(ui, "halves", halves_png(40, 20)), "")
	testing.expect_value(t, gler.add_image(ui, "junk", {1, 2, 3}) != "", true)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.image("halves", id = "natural"),
		gler.image("halves", id = "wide"),
		gler.image("halves", id = "short"),
		gler.image("halves", id = "contain", class = "box"),
		gler.image("halves", id = "cover", class = "box"),
	}))
	gler.update(ui)
	// Natural size; a set width or height scales the other by the aspect ratio.
	expect_rect(t, ui, "natural", {0, 0, 40, 20})
	expect_rect(t, ui, "wide", {0, 20, 80, 40})
	expect_rect(t, ui, "short", {0, 60, 20, 10})
	testing.expect_value(t, gler.image_size(ui, gler.find(ui, "wide")), [2]int{40, 20})

	canvas := gler.render(ui)
	defer raster.destroy_canvas(&canvas)
	at :: proc(c: ^raster.Canvas, r: gler.Rect, x, y: f32) -> [4]u8 {
		return raster.pixel(c, int(r.x + x), int(r.y + y))
	}
	n := gler.rect(ui, gler.find(ui, "natural"))
	testing.expect_value(t, at(&canvas, n, 5, 10), RED)
	testing.expect_value(t, at(&canvas, n, 35, 10), BLUE)
	// contain: 80x40 in the middle of the 80x80 box, white above and below.
	c := gler.rect(ui, gler.find(ui, "contain"))
	testing.expect_value(t, at(&canvas, c, 40, 10), WHITE)
	testing.expect_value(t, at(&canvas, c, 10, 40), RED)
	testing.expect_value(t, at(&canvas, c, 40, 70), WHITE)
	// cover: 160x80, its middle shows; the box's edges are red and blue, no white.
	v := gler.rect(ui, gler.find(ui, "cover"))
	testing.expect_value(t, at(&canvas, v, 2, 2), RED)
	testing.expect_value(t, at(&canvas, v, 77, 77), BLUE)
}

@(test)
image_broken_until_added :: proc(t: ^testing.T) {
	ui := new_ui(`#wrap { align-items: flex-start }`, {200, 100})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "wrap", children = {gler.image("not-there.png", id = "pic")}))
	tree := gler.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, `image #pic src="not-there.png" broken [0,0 0x0]`), "%s", tree)
	// Registering the name fixes the nodes that use it.
	testing.expect_value(t, gler.add_image(ui, "not-there.png", halves_png(10, 6)), "")
	tree = gler.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, `image #pic src="not-there.png" [0,0 10x6]`), "%s", tree)
	// Larger than MAX_IMAGE_SIDE: scaled down by a whole factor when loaded.
	testing.expect_value(t, gler.add_image(ui, "huge", halves_png(gler.MAX_IMAGE_SIDE * 2 + 2, 6)), "")
	gler.set_text(ui, gler.find(ui, "pic"), "huge")
	testing.expect_value(t, gler.image_size(ui, gler.find(ui, "pic")), [2]int{(gler.MAX_IMAGE_SIDE * 2 + 2) / 3, 2})
}

// Same pixels from the GPU as from the CPU rasterizer: scaled (bilinear),
// rounded, contained, covered, translucent. Skipped without a GPU adapter.
@(test)
image_gpu_matches_cpu :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { padding: 7px; gap: 6px; align-items: flex-start; background: #fafafa }
#big { width: 123px; border-radius: 18px }
.box { width: 70px; height: 50px; background: #ddeeff; padding: 3px; border: 2px solid #333; border-radius: 12px }
#contain { object-fit: contain }
#cover { object-fit: cover; opacity: 0.6 }
`, {300, 300})
	defer gler.destroy(ui)
	_ = gler.add_image(ui, "halves", halves_png(9, 5))
	gler.mount(ui, gler.col(id = "root", children = {
		gler.image("halves", id = "big"),
		gler.image("halves", id = "contain", class = "box"),
		gler.image("halves", id = "cover", class = "box"),
	}))
	// Filtering hardware weighs texels with 8-bit fractions: a level or two of drift.
	gpu_matches_cpu(t, ui, tolerance = 3)
}

// Scaling down a skinny image by a whole factor averages the pixels that are
// there: a 1-pixel-wide column keeps its color (it is not halved, as if the
// missing neighbor were transparent black).
@(test)
image_skinny_scaled_down_keeps_color :: proc(t: ^testing.T) {
	ui := new_ui("", {100, 100})
	defer gler.destroy(ui)
	w, h := 1, gler.MAX_IMAGE_SIDE * 2
	testing.expect_value(t, gler.add_image(ui, "skinny", halves_png(w, h)), "")
	slot := ui.images["skinny"]
	testing.expect_value(t, slot.w, 1)
	testing.expect_value(t, slot.h, gler.MAX_IMAGE_SIDE)
	for p in slot.pixels do if p != BLUE {
		testing.expectf(t, false, "pixel %v, want %v", p, BLUE)
		break
	}
}

// A w x h PNG of one color.
@(private = "file")
image_png :: proc(w, h: int, color: [4]u8) -> []byte {
	c := raster.make_canvas(w, h, color, context.temp_allocator)
	data, ok := raster.encode_png(&c, context.temp_allocator)
	assert(ok)
	return data
}

// A new image whose pixels land where a replaced image's were, with the
// same per-name version the old one had, is not the old one to the GPU's
// image atlas: every image revision has a version of its own.
@(test)
image_revisions_have_their_own_versions :: proc(t: ^testing.T) {
	ui := new_ui(`:root { background: #fff } #root { padding: 10px; flex-direction: row; gap: 4px; align-items: flex-start } image { width: 20px; height: 10px }`, {120, 40})
	defer gler.destroy(ui)
	testing.expect_value(t, gler.add_image(ui, "a", image_png(20, 10, {255, 0, 0, 255})), "")
	gler.mount(ui, gler.col(id = "root", children = {gler.image("a")}))
	first := ui.images["a"].version
	testing.expect_value(t, gler.add_image(ui, "a", image_png(20, 10, {0, 255, 0, 255})), "")
	second := ui.images["a"].version
	testing.expect_value(t, gler.add_image(ui, "b", image_png(20, 10, {0, 0, 255, 255})), "")
	third := ui.images["b"].version
	testing.expect(t, first != second && first != third && second != third, "versions repeat")

	// On a GPU that keeps its atlas from frame to frame: the frame after
	// the new image shows is the CPU's.
	ui2 := new_ui(`:root { background: #fff } #root { padding: 10px; flex-direction: row; gap: 4px; align-items: flex-start } image { width: 20px; height: 10px }`, {120, 40})
	defer gler.destroy(ui2)
	testing.expect_value(t, gler.add_image(ui2, "a", image_png(20, 10, {255, 0, 0, 255})), "")
	root2 := gler.mount(ui2, gler.col(id = "root", children = {gler.image("a")}))
	s: gler.Gpu_Session
	defer gler.end_gpu_session(&s)
	frame, ok := gler.render_gpu(ui2, session = &s)
	raster.destroy_canvas(&frame)
	if !ok {
		no_gpu(t, "image_revisions_have_their_own_versions")
		return
	}
	testing.expect_value(t, gler.add_image(ui2, "a", image_png(20, 10, {0, 255, 0, 255})), "")
	testing.expect_value(t, gler.add_image(ui2, "b", image_png(20, 10, {0, 0, 255, 255})), "")
	gler.add(ui2, root2, gler.image("b"))
	gpu, gpu_ok := gler.render_gpu(ui2, session = &s)
	defer raster.destroy_canvas(&gpu)
	cpu := gler.render(ui2)
	defer raster.destroy_canvas(&cpu)
	testing.expect(t, gpu_ok)
	b := gler.rect(ui2, gler.children(ui2, root2)[1])
	at := int(b.y + b.h / 2) * cpu.w + int(b.x + b.w / 2)
	testing.expectf(t, gpu.pixels[at] == cpu.pixels[at], "the GPU shows %v where the CPU shows %v", gpu.pixels[at], cpu.pixels[at])
}

// Pixels the app has, as they are: straight alpha, row-major from the top
// left, premultiplied when registered (half-transparent blue over white is
// (127, 127, 255)); nil is a transparent image. update_rgba_image replaces
// a rect of them in place: the node shows the new pixels at the same size.
// Sizes and byte counts that do not fit, a rect outside the image and an
// unknown name are errors that change nothing.
@(test)
image_rgba_pixels_register_and_update_in_place :: proc(t: ^testing.T) {
	ui := new_ui(`#root { align-items: flex-start }`, {50, 50})
	defer gler.destroy(ui)
	px := []u8{
		255, 0, 0, 255, 0, 0, 255, 128, 0, 0, 0, 0, 0, 255, 0, 255,
		0, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255,
	}
	testing.expect_value(t, gler.add_rgba_image(ui, "px", 4, 2, px), "")
	testing.expect_value(t, gler.add_rgba_image(ui, "clear", 3, 3, nil), "")
	testing.expect(t, gler.add_rgba_image(ui, "bad", 4, 2, px[:31]) != "")
	testing.expect(t, gler.add_rgba_image(ui, "bad", 0, 2, nil) != "")
	testing.expect(t, gler.add_rgba_image(ui, "bad", gler.MAX_LARGE_IMAGE_SIDE + 1, 1, nil) != "")
	gler.mount(ui, gler.col(id = "root", children = {gler.image("px", id = "px"), gler.image("clear", id = "clear")}))
	gler.update(ui)
	testing.expect_value(t, gler.image_size(ui, gler.find(ui, "px")), [2]int{4, 2})
	testing.expect_value(t, gler.image_size(ui, gler.find(ui, "clear")), [2]int{3, 3})
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	testing.expect_value(t, raster.pixel(&c, 0, 0), RED)
	testing.expect_value(t, raster.pixel(&c, 1, 0), [4]u8{127, 127, 255, 255})
	testing.expect_value(t, raster.pixel(&c, 2, 0), [4]u8{255, 255, 255, 255})
	testing.expect_value(t, raster.pixel(&c, 3, 1), [4]u8{0, 255, 0, 255})
	testing.expect_value(t, raster.pixel(&c, 1, 3), [4]u8{255, 255, 255, 255}) // the clear image

	yellow := []u8{255, 255, 0, 255, 255, 255, 0, 255}
	testing.expect_value(t, gler.update_rgba_image(ui, "px", 2, 1, 2, 1, yellow), "")
	testing.expect(t, gler.update_rgba_image(ui, "px", 3, 1, 2, 1, yellow) != "") // past the right edge
	testing.expect(t, gler.update_rgba_image(ui, "px", -1, 0, 2, 1, yellow) != "")
	testing.expect(t, gler.update_rgba_image(ui, "px", 0, 0, 1, 1, yellow) != "") // 8 bytes for 1 px
	testing.expect(t, gler.update_rgba_image(ui, "nope", 0, 0, 2, 1, yellow) != "")
	d := gler.render(ui)
	defer raster.destroy_canvas(&d)
	testing.expect_value(t, raster.pixel(&d, 0, 0), RED)
	testing.expect_value(t, raster.pixel(&d, 1, 1), [4]u8{0, 255, 0, 255})
	testing.expect_value(t, raster.pixel(&d, 2, 1), [4]u8{255, 255, 0, 255})
	testing.expect_value(t, raster.pixel(&d, 3, 1), [4]u8{255, 255, 0, 255})
	testing.expect_value(t, gler.image_size(ui, gler.find(ui, "px")), [2]int{4, 2})
}

// A canvas is pixels the app draws into: a rect, a line, a path, another
// image and pixels written directly land where their coordinates say, over
// what is there, and its node shows them; a canvas made again is cleared.
// Path data that does not parse, an unknown image and the canvas itself as
// its own source are errors that draw nothing.
@(test)
canvas_draws_shapes_paths_images_and_pixels :: proc(t: ^testing.T) {
	ui := new_ui(`#root { align-items: flex-start }`, {80, 60})
	defer gler.destroy(ui)
	c, err := gler.add_canvas(ui, "c", 40, 30)
	testing.expect_value(t, err, "")
	testing.expect_value(t, gler.add_rgba_image(ui, "blue", 2, 2, []u8{0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255, 255}), "")
	gler.canvas_clear(c, {255, 255, 255, 255})
	gler.canvas_rect(c, {0, 0, 20, 10}, {255, 0, 0, 255})
	gler.canvas_line(c, {0, 20}, {40, 20}, {0, 0, 0, 255}, 2)
	testing.expect_value(t, gler.canvas_path(c, "M0 0 H10 V10 H0 Z", {0, 160, 0, 255}, at = {30, 0}), "")
	testing.expect_value(t, gler.canvas_image(c, "blue", {20, 10, 4, 4}), "")
	px, w, h := gler.canvas_pixels(c)
	testing.expect_value(t, [2]int{w, h}, [2]int{40, 30})
	px[29 * w + 39] = {255, 0, 255, 255}
	gler.canvas_changed(c, {39, 29, 1, 1})
	testing.expect(t, gler.canvas_path(c, "M0 0 X", {0, 0, 0, 255}) != "")
	testing.expect(t, gler.canvas_image(c, "c", {0, 0, 4, 4}) != "")
	testing.expect(t, gler.canvas_image(c, "no such image", {0, 0, 4, 4}) != "")
	gler.mount(ui, gler.col(id = "root", children = {gler.canvas("c", id = "c")}))
	r := gler.render(ui)
	defer raster.destroy_canvas(&r)
	testing.expect_value(t, raster.pixel(&r, 5, 5), RED)
	testing.expect_value(t, raster.pixel(&r, 25, 5), WHITE)
	testing.expect_value(t, raster.pixel(&r, 5, 19), [4]u8{0, 0, 0, 255}) // the line's two rows
	testing.expect_value(t, raster.pixel(&r, 5, 20), [4]u8{0, 0, 0, 255})
	testing.expect_value(t, raster.pixel(&r, 5, 21), WHITE)
	testing.expect_value(t, raster.pixel(&r, 35, 5), [4]u8{0, 160, 0, 255})
	testing.expect_value(t, raster.pixel(&r, 21, 11), BLUE)
	testing.expect_value(t, raster.pixel(&r, 39, 29), [4]u8{255, 0, 255, 255})
	testing.expect_value(t, raster.pixel(&r, 45, 5), WHITE) // past the canvas

	again, _ := gler.add_canvas(ui, "c", 40, 30)
	testing.expect(t, again.image == c.image, "the same canvas, made again")
	s := gler.render(ui)
	defer raster.destroy_canvas(&s)
	testing.expect_value(t, raster.pixel(&s, 5, 5), WHITE) // transparent over the white window
}

// A canvas is drawn again only when the app changes it: a frame with no
// change draws and uploads nothing; a small rect drawn into it draws the
// canvas's box again (not the window) and uploads the rect alone; the GPU's
// frames are the CPU's.
@(test)
canvas_is_drawn_again_only_when_changed :: proc(t: ^testing.T) {
	ui := new_ui(`:root { background: #f0f0f0 } #root { padding: 10px; align-items: flex-start } #c { width: 120px; height: 90px }`, {300, 200})
	defer gler.destroy(ui)
	c, _ := gler.add_canvas(ui, "c", 120, 90)
	gler.canvas_clear(c, {255, 255, 255, 255})
	gler.mount(ui, gler.col(id = "root", children = {gler.canvas("c", id = "c")}))
	s: gler.Gpu_Session
	defer gler.end_gpu_session(&s)
	if _, ok := gpu_matches_cpu(t, ui, "first", s = &s); !ok do return
	stats: gler.Gpu_Stats
	if _, ok := gpu_matches_cpu(t, ui, "unchanged", s = &s, stats = &stats); !ok do return
	testing.expect_value(t, stats.drawn_px, 0)
	testing.expect_value(t, stats.bytes, 0)
	gler.canvas_rect(c, {30, 20, 6, 4}, {200, 30, 30, 255}, radius = 2)
	stats = {}
	if _, ok := gpu_matches_cpu(t, ui, "a rect drawn", s = &s, stats = &stats); !ok do return
	testing.expectf(t, stats.drawn_px > 0 && stats.drawn_px <= 124 * 94, "%d px drawn", stats.drawn_px)
	testing.expectf(t, stats.bytes > 0 && stats.bytes <= 8 * 6 * 4, "%d bytes uploaded", stats.bytes)
}

// Scaling down by a whole factor covers the whole image: a last column and
// a last row the factor does not divide still show (as partial cells).
@(test)
image_scaled_down_keeps_its_last_row_and_column :: proc(t: ^testing.T) {
	ui := new_ui("", {100, 100})
	defer gler.destroy(ui)
	w, h := gler.MAX_IMAGE_SIDE + 1, 3
	c := raster.make_canvas(w, h, {255, 255, 255, 255}, context.temp_allocator)
	for y in 0 ..< h do c.pixels[y * w + w - 1] = {255, 0, 0, 255}
	for x in 0 ..< w do c.pixels[(h - 1) * w + x] = {255, 0, 0, 255}
	data, ok := raster.encode_png(&c, context.temp_allocator)
	assert(ok)
	testing.expect_value(t, gler.add_image(ui, "edges", data), "")
	slot := ui.images["edges"]
	testing.expect_value(t, slot.w, (w + 1) / 2)
	testing.expect_value(t, slot.h, (h + 1) / 2)
	last_col := slot.pixels[slot.w - 1] // the first row's last cell: the red column alone
	testing.expectf(t, last_col == {255, 0, 0, 255}, "the last column's cell is %v", last_col)
	last_row := slot.pixels[(slot.h - 1) * slot.w] // the last row's first cell: the red row alone
	testing.expectf(t, last_row == {255, 0, 0, 255}, "the last row's cell is %v", last_row)
	first := slot.pixels[0]
	testing.expectf(t, first == {255, 255, 255, 255}, "the first cell is %v", first)
}

// Text drawn in a canvas is what a text node at the same place shows.
@(test)
canvas_text_is_text :: proc(t: ^testing.T) {
	ui := new_ui("col { width: 200px; height: 60px; background: white; } text { position: absolute; left: 10px; top: 20px; font: italic 600 18px Inter; line-height: normal; color: rgb(10, 20, 200); }", {200, 60})
	defer gler.destroy(ui)
	BLUE_INK :: gler.Color{10, 20, 200, 255}
	col := gler.mount(ui, gler.col(children = {gler.text("Wave Ağ 12%")}))
	node, _ := gler.first_child(ui, col)
	gler.update(ui)
	want := gler.render(ui, context.temp_allocator)
	r := gler.rect(ui, node)

	c, err := gler.add_canvas(ui, "c", 200, 60)
	testing.expect_value(t, err, "")
	gler.canvas_clear(c, {255, 255, 255, 255})
	box := gler.canvas_text_size(gler.Canvas{ui = ui}, "Wave Ağ 12%", 18, 600, true, "Nope, Inter")
	testing.expect(t, abs(box.x - r.w) < 1 && box.x > 80, "as wide as the node")
	top := r.y + math.floor((r.h - box.y) / 2) // its half-leading
	same :: proc(c: gler.Canvas, want: raster.Canvas) -> bool {
		pixels, _, _ := gler.canvas_pixels(c)
		for p, k in pixels do if p != want.pixels[k] do return false
		return true
	}
	gler.canvas_text(c, "Wave Ağ 12%", {10, top}, BLUE_INK, 18, weight = 600, italic = true)
	testing.expect(t, same(c, want), "from its top left corner")
	gler.canvas_clear(c, {255, 255, 255, 255})
	gler.canvas_text(c, "Wave Ağ 12%", {10 + box.x, top + box.y / 2}, BLUE_INK, 18, {1, 0.5}, 600, true, "Inter")
	testing.expect(t, same(c, want), "from the middle of its right edge")

	// Nothing to draw, or nowhere: nothing happens.
	gler.canvas_text(c, "", {}, BLUE_INK)
	gler.canvas_text(c, "far", {-5000, 9000}, BLUE_INK)
	gler.canvas_text(gler.Canvas{}, "none", {}, BLUE_INK)
	testing.expect(t, same(c, want))
}

// An image between two pixels (centered in an odd height, say) lies on whole
// ones, as boxes do: its texels are the screen's, not each spread over two.
// So does a background image that does not repeat.
@(test)
images_lie_on_whole_pixels :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #fff }
#root { flex-direction: row; align-items: flex-start }
.box { width: 21px; height: 21px; align-items: center; justify-content: center }
#bg { background: url(checks) center no-repeat }
`, {42, 21})
	defer gler.destroy(ui)
	c := raster.make_canvas(8, 8, {255, 255, 255, 255}, context.temp_allocator)
	for &p, k in c.pixels do if (k + k / 8) % 2 == 0 do p = {0, 0, 0, 255}
	data, _ := raster.encode_png(&c, context.temp_allocator)
	testing.expect_value(t, gler.add_image(ui, "checks", data), "")
	gler.mount(ui, gler.col(id = "root", children = {gler.col(class = "box", children = {gler.image("checks")}), gler.col(id = "bg", class = "box")}))
	drawn := gler.render(ui, context.temp_allocator)
	for left in ([]int{7, 28}) do for y in 0 ..< 8 do for x in 0 ..< 8 {
		got, want := raster.pixel(&drawn, left + x, 7 + y), c.pixels[y * 8 + x]
		if !testing.expectf(t, got == want, "(%d, %d) of the image at %d is %v, not %v", x, y, left, got, want) do return
	}
	gpu_matches_cpu(t, ui)
}

// Setting an image's source again looks for a file that was not there.
@(test)
image_source_set_again_loads_the_file :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	path := tmp_path("gler-late-again-%d.png", os.get_pid())
	defer os.remove(path)
	node := gler.mount(ui, gler.image(path))
	gler.update(ui)
	testing.expect_value(t, gler.image_size(ui, node), [2]int{})
	testing.expect(t, os.write_entire_file(path, halves_png(20, 10)) == nil)
	gler.set_text(ui, node, path)
	gler.update(ui)
	testing.expect(t, gler.image_size(ui, node).x > 0)
}

package skald_tests

import "core:strings"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

// A w x h PNG: left half red, right half blue.
@(private = "file")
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
	defer sk.destroy(ui)
	testing.expect_value(t, sk.add_image(ui, "halves", halves_png(40, 20)), "")
	testing.expect_value(t, sk.add_image(ui, "junk", {1, 2, 3}) != "", true)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.image("halves", id = "natural"),
		sk.image("halves", id = "wide"),
		sk.image("halves", id = "short"),
		sk.image("halves", id = "contain", class = "box"),
		sk.image("halves", id = "cover", class = "box"),
	}))
	sk.update(ui)
	// Natural size; a set width or height scales the other by the aspect ratio.
	expect_rect(t, ui, "natural", {0, 0, 40, 20})
	expect_rect(t, ui, "wide", {0, 20, 80, 40})
	expect_rect(t, ui, "short", {0, 60, 20, 10})
	testing.expect_value(t, sk.image_size(ui, sk.find(ui, "wide")), [2]int{40, 20})

	canvas := sk.render(ui)
	defer raster.destroy_canvas(&canvas)
	at :: proc(c: ^raster.Canvas, r: sk.Rect, x, y: f32) -> [4]u8 {
		return raster.pixel(c, int(r.x + x), int(r.y + y))
	}
	n := sk.rect(ui, sk.find(ui, "natural"))
	testing.expect_value(t, at(&canvas, n, 5, 10), RED)
	testing.expect_value(t, at(&canvas, n, 35, 10), BLUE)
	// contain: 80x40 in the middle of the 80x80 box, white above and below.
	c := sk.rect(ui, sk.find(ui, "contain"))
	testing.expect_value(t, at(&canvas, c, 40, 10), WHITE)
	testing.expect_value(t, at(&canvas, c, 10, 40), RED)
	testing.expect_value(t, at(&canvas, c, 40, 70), WHITE)
	// cover: 160x80, its middle shows; the box's edges are red and blue, no white.
	v := sk.rect(ui, sk.find(ui, "cover"))
	testing.expect_value(t, at(&canvas, v, 2, 2), RED)
	testing.expect_value(t, at(&canvas, v, 77, 77), BLUE)
}

@(test)
image_broken_until_added :: proc(t: ^testing.T) {
	ui := new_ui(`#wrap { align-items: flex-start }`, {200, 100})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "wrap", children = {sk.image("not-there.png", id = "pic")}))
	tree := sk.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, `image #pic src="not-there.png" broken [0,0 0x0]`), "%s", tree)
	// Registering the name fixes the nodes that use it.
	testing.expect_value(t, sk.add_image(ui, "not-there.png", halves_png(10, 6)), "")
	tree = sk.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, `image #pic src="not-there.png" [0,0 10x6]`), "%s", tree)
	// Larger than MAX_IMAGE_SIDE: scaled down by a whole factor when loaded.
	testing.expect_value(t, sk.add_image(ui, "huge", halves_png(sk.MAX_IMAGE_SIDE * 2 + 2, 6)), "")
	sk.set_text(ui, sk.find(ui, "pic"), "huge")
	testing.expect_value(t, sk.image_size(ui, sk.find(ui, "pic")), [2]int{(sk.MAX_IMAGE_SIDE * 2 + 2) / 3, 2})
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
	defer sk.destroy(ui)
	sk.add_image(ui, "halves", halves_png(9, 5))
	sk.mount(ui, sk.col(id = "root", children = {
		sk.image("halves", id = "big"),
		sk.image("halves", id = "contain", class = "box"),
		sk.image("halves", id = "cover", class = "box"),
	}))
	cpu := sk.render(ui)
	defer raster.destroy_canvas(&cpu)
	gpu, ok := sk.render_gpu(ui)
	if !ok {
		no_gpu(t, "image_gpu_matches_cpu")
		return
	}
	defer raster.destroy_canvas(&gpu)
	worst, spot := 0, 0
	for p, k in cpu.pixels {
		for ch in 0 ..< 4 {
			if d := abs(int(p[ch]) - int(gpu.pixels[k][ch])); d > worst do worst, spot = d, k
		}
	}
	// Filtering hardware weighs texels with 8-bit fractions: a level or two of drift.
	testing.expectf(t, worst <= 3, "pixel (%d,%d) differs by %d: cpu %v, gpu %v", spot % cpu.w, spot / cpu.w, worst, cpu.pixels[spot], gpu.pixels[spot])
}

// Scaling down a skinny image by a whole factor averages the pixels that are
// there: a 1-pixel-wide column keeps its color (it is not halved, as if the
// missing neighbor were transparent black).
@(test)
image_skinny_scaled_down_keeps_color :: proc(t: ^testing.T) {
	ui := new_ui("", {100, 100})
	defer sk.destroy(ui)
	w, h := 1, sk.MAX_IMAGE_SIDE * 2
	testing.expect_value(t, sk.add_image(ui, "skinny", halves_png(w, h)), "")
	slot := ui.images["skinny"]
	testing.expect_value(t, slot.w, 1)
	testing.expect_value(t, slot.h, sk.MAX_IMAGE_SIDE)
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
	defer sk.destroy(ui)
	testing.expect_value(t, sk.add_image(ui, "a", image_png(20, 10, {255, 0, 0, 255})), "")
	sk.mount(ui, sk.col(id = "root", children = {sk.image("a")}))
	first := ui.images["a"].version
	testing.expect_value(t, sk.add_image(ui, "a", image_png(20, 10, {0, 255, 0, 255})), "")
	second := ui.images["a"].version
	testing.expect_value(t, sk.add_image(ui, "b", image_png(20, 10, {0, 0, 255, 255})), "")
	third := ui.images["b"].version
	testing.expect(t, first != second && first != third && second != third, "versions repeat")

	// On a GPU that keeps its atlas from frame to frame: the frame after
	// the new image shows is the CPU's.
	ui2 := new_ui(`:root { background: #fff } #root { padding: 10px; flex-direction: row; gap: 4px; align-items: flex-start } image { width: 20px; height: 10px }`, {120, 40})
	defer sk.destroy(ui2)
	testing.expect_value(t, sk.add_image(ui2, "a", image_png(20, 10, {255, 0, 0, 255})), "")
	root2 := sk.mount(ui2, sk.col(id = "root", children = {sk.image("a")}))
	s: sk.Gpu_Session
	defer sk.end_gpu_session(&s)
	frame, ok := sk.render_gpu(ui2, session = &s)
	raster.destroy_canvas(&frame)
	if !ok {
		no_gpu(t, "image_revisions_have_their_own_versions")
		return
	}
	testing.expect_value(t, sk.add_image(ui2, "a", image_png(20, 10, {0, 255, 0, 255})), "")
	testing.expect_value(t, sk.add_image(ui2, "b", image_png(20, 10, {0, 0, 255, 255})), "")
	sk.add(ui2, root2, sk.image("b"))
	gpu, gpu_ok := sk.render_gpu(ui2, session = &s)
	defer raster.destroy_canvas(&gpu)
	cpu := sk.render(ui2)
	defer raster.destroy_canvas(&cpu)
	testing.expect(t, gpu_ok)
	b := sk.rect(ui2, sk.children(ui2, root2)[1])
	at := int(b.y + b.h / 2) * cpu.w + int(b.x + b.w / 2)
	testing.expectf(t, gpu.pixels[at] == cpu.pixels[at], "the GPU shows %v where the CPU shows %v", gpu.pixels[at], cpu.pixels[at])
}

// Scaling down by a whole factor covers the whole image: a last column and
// a last row the factor does not divide still show (as partial cells).
@(test)
image_scaled_down_keeps_its_last_row_and_column :: proc(t: ^testing.T) {
	ui := new_ui("", {100, 100})
	defer sk.destroy(ui)
	w, h := sk.MAX_IMAGE_SIDE + 1, 3
	c := raster.make_canvas(w, h, {255, 255, 255, 255}, context.temp_allocator)
	for y in 0 ..< h do c.pixels[y * w + w - 1] = {255, 0, 0, 255}
	for x in 0 ..< w do c.pixels[(h - 1) * w + x] = {255, 0, 0, 255}
	data, ok := raster.encode_png(&c, context.temp_allocator)
	assert(ok)
	testing.expect_value(t, sk.add_image(ui, "edges", data), "")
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

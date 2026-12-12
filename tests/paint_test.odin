package skald_tests

import "core:fmt"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

// Regressions of the CPU rasterizer and the GPU renderer (drawing commands,
// the draw list and its damage). Scenes that must look the same on both
// renderers go through `same_on_gpu`.

// The most a channel of a pixel of `a` differs from `b` (same size), and
// where.
@(private = "file")
max_diff :: proc(a, b: ^raster.Canvas) -> (worst, at: int) {
	for p, k in a.pixels {
		q := b.pixels[k]
		for c in 0 ..< 4 do if d := abs(int(p[c]) - int(q[c])); d > worst do worst, at = d, k
	}
	return
}

// Renders `ui` on the CPU and on the GPU: whether the GPU drew, and the
// pixels of both are within `tolerance` (a failure says where). Skipped
// (with a warning) when no GPU adapter exists.
@(private = "file")
same_on_gpu :: proc(t: ^testing.T, ui: ^sk.UI, test: string, tolerance := 2) -> bool {
	cpu := sk.render(ui)
	defer raster.destroy_canvas(&cpu)
	gpu, ok := sk.render_gpu(ui)
	if !ok {
		no_gpu(t, test)
		return false
	}
	defer raster.destroy_canvas(&gpu)
	if !testing.expectf(t, gpu.w == cpu.w && gpu.h == cpu.h, "%s: the GPU frame is %dx%d, the CPU's %dx%d", test, gpu.w, gpu.h, cpu.w, cpu.h) do return true
	worst, at := max_diff(&cpu, &gpu)
	testing.expectf(t, worst <= tolerance, "%s: pixel (%d,%d) differs by %d: cpu %v, gpu %v", test, at % cpu.w, at / cpu.w, worst, cpu.pixels[at], gpu.pixels[at])
	return true
}

// A 4x4 image whose texels are all different.
@(private = "file")
quad_image :: proc() -> raster.Image {
	img := raster.Image{w = 4, h = 4, pixels = make([][4]u8, 16, context.temp_allocator)}
	for &p, k in img.pixels do p = {u8(10 + 20 * (k % 4)), u8(10 + 20 * (k / 4)), 200, 255}
	return img
}

// A 30x30 PNG that changes along both axes (red with x, blue with y).
@(private = "file")
gradient_png :: proc() -> []byte {
	c := raster.make_canvas(30, 30, {}, context.temp_allocator)
	for y in 0 ..< 30 do for x in 0 ..< 30 do c.pixels[y * 30 + x] = {u8(x * 8), 40, u8(y * 8), 255}
	data, ok := raster.encode_png(&c, context.temp_allocator)
	assert(ok)
	return data
}

// A part of an image thinner than a texel (border-image-slice: 0.5, 1% of a
// small image) is drawn from the texel it lies in, and a part outside the
// image from the nearest edge: the sample was at -0.9 and read the pixel
// before the first (a bounds panic).
@(test)
draw_image_with_a_source_thinner_than_a_texel :: proc(t: ^testing.T) {
	img := quad_image()
	at :: proc(img: ^raster.Image, src: raster.Rect) -> [4]u8 {
		c := raster.make_canvas(4, 4, {0, 0, 0, 255}, context.temp_allocator)
		raster.draw_image(&c, img, {0, 0, 4, 4}, {0, 0, 4, 4}, {}, 1, src = src)
		return raster.pixel(&c, 1, 1)
	}
	testing.expect_value(t, at(&img, {0, 0, 0.5, 0.5}), [4]u8{10, 10, 200, 255}) // texel (0, 0)
	testing.expect_value(t, at(&img, {3.7, 3.7, 0.3, 0.3}), [4]u8{70, 70, 200, 255}) // texel (3, 3)
	testing.expect_value(t, at(&img, {1.4, 2.4, 0.2, 0.2}), [4]u8{30, 50, 200, 255}) // texel (1, 2), sampled at its center
	testing.expect_value(t, at(&img, {3, 3, 4, 4}), [4]u8{70, 70, 200, 255}) // past the image: its last texel
	testing.expect_value(t, at(&img, {-9, -9, 2, 2}), [4]u8{10, 10, 200, 255}) // before it: its first
}

@(test)
border_image_slices_thinner_than_a_texel_draw_the_same_on_both_renderers :: proc(t: ^testing.T) {
	for slice in ([]string{"0.5", "1%", "0.5 3 1% 2"}) {
		ui := new_ui(fmt.tprintf("#root {{ align-items: flex-start; padding: 8px; background: #fff }} #b {{ width: 60px; height: 40px; border: 8px solid; border-image: url(grad.png) %s round stretch }}", slice), {100, 70})
		defer sk.destroy(ui)
		testing.expect_value(t, sk.add_image(ui, "grad.png", gradient_png()), "")
		root := sk.mount(ui, sk.col(id = "root"))
		sk.add(ui, root, sk.col(id = "b"))
		testing.expectf(t, len(sk.style_errors(ui)) == 0, "%s: %v", slice, sk.style_errors(ui))
		same_on_gpu(t, ui, fmt.tprintf("border-image-slice: %s", slice))
	}
}

// The background extends under the border (background-clip: border-box): a
// border with gaps (dashes, dots, the space between double lines) or
// translucent shows the box's color there, not the page's.
@(test)
background_shows_through_borders_with_gaps_or_alpha :: proc(t: ^testing.T) {
	Case :: struct {
		border: string,
		x, y:   int, // a pixel of the ring, in the box
		want:   [3]u8,
		slack:  int,
	}
	cases := []Case {
		{"6px double #00f", 20, 3, {255, 0, 0}, 0},    // the gap between the two lines of the top side
		{"6px dashed #00f", 14, 3, {255, 0, 0}, 0},    // between two dashes: 12px dashes, 6px gaps from the left
		{"6px dotted #00f", 7, 3, {255, 0, 0}, 0},     // beside the first dot, in the corner
		{"6px solid rgba(0, 0, 255, 0.5)", 20, 3, {128, 0, 128}, 1}, // blue over the box's red, not over white
		{"6px solid #00f", 20, 3, {0, 0, 255}, 0},     // opaque and solid: the border alone
	}
	for cs in cases {
		ui := new_ui(fmt.tprintf("#root {{ align-items: flex-start; padding: 10px; background: #fff }} #b {{ width: 60px; height: 40px; background: #f00; border: %s }}", cs.border), {100, 80})
		defer sk.destroy(ui)
		sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "b")}))
		c := sk.render(ui)
		defer raster.destroy_canvas(&c)
		got := raster.pixel(&c, 10 + cs.x, 10 + cs.y)
		d := max(abs(int(got.r) - int(cs.want.r)), abs(int(got.g) - int(cs.want.g)), abs(int(got.b) - int(cs.want.b)))
		testing.expectf(t, d <= cs.slack, "border: %s at %d,%d: %v, want %v", cs.border, cs.x, cs.y, got.rgb, cs.want)
	}
}

// A mask layer that is `none` composited by intersect or subtract leaves
// nothing of the mask below it (the element is gone); exclude and add leave
// it as it was. The empty layer's group must survive end_group.
@(test)
empty_mask_layers_still_composite :: proc(t: ^testing.T) {
	Case :: struct {
		composite: string,
		visible:   bool,
	}
	cases := []Case{{"intersect", false}, {"subtract", false}, {"exclude", true}, {"add", true}}
	for cs in cases {
		ui := new_ui(fmt.tprintf("#root {{ align-items: flex-start; padding: 10px; background: #fff }} #b {{ width: 30px; height: 30px; background: #f00; mask-image: none, linear-gradient(#000, #000); mask-composite: %s }}", cs.composite), {50, 50})
		defer sk.destroy(ui)
		sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "b")}))
		testing.expectf(t, len(sk.style_errors(ui)) == 0, "%s: %v", cs.composite, sk.style_errors(ui))
		c := sk.render(ui)
		defer raster.destroy_canvas(&c)
		want := [3]u8{255, 0, 0} if cs.visible else {255, 255, 255}
		testing.expectf(t, raster.pixel(&c, 25, 25).rgb == want, "mask-composite: %s: the center is %v, want %v", cs.composite, raster.pixel(&c, 25, 25).rgb, want)
		same_on_gpu(t, ui, fmt.tprintf("mask-composite: %s with a none layer", cs.composite))
	}
}

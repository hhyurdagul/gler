package skald_tests

import "core:fmt"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"
import "vendor:wgpu"

// Regressions of the CPU rasterizer and the GPU renderer (drawing commands,
// the draw list and its damage). Scenes that must look the same on both
// renderers go through `same_on_gpu`.

// The most a channel of a pixel of `a` differs from `b` (same size), and
// where.
@(private)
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

// A text-bearing node with no text of its own but a ::before or ::after (an
// icon button, a counter label) still paints its generated text.
@(test)
generated_text_paints_on_a_node_without_text :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: flex-start; font-size: 20px; line-height: 24px; color: #000; background: #fff }
#label::before { content: "WW"; color: #f00 }
#icon { background: #fff; border: none; padding: 0; color: #000 }
#icon::after { content: "WW"; color: #00f }
`, {120, 80})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.text("", id = "label"), sk.button("", Msg.Inc, id = "icon")}))
	c := sk.render(ui)
	defer raster.destroy_canvas(&c)
	ink :: proc(c: ^raster.Canvas, r: sk.Rect, want: [3]u8) -> (n: int) {
		for y in int(r.y) ..< int(r.y + r.h) do for x in int(r.x) ..< int(r.x + r.w) {
			p := raster.pixel(c, x, y)
			if p.rgb == want do n += 1
		}
		return
	}
	label, icon := sk.rect(ui, sk.find(ui, "label")), sk.rect(ui, sk.find(ui, "icon"))
	testing.expectf(t, label.w > 0, "the empty label has the width of its ::before: %v", label)
	testing.expectf(t, ink(&c, label, {255, 0, 0}) > 20, "the ::before of an empty text node paints: %d red px", ink(&c, label, {255, 0, 0}))
	testing.expectf(t, ink(&c, icon, {0, 0, 255}) > 20, "the ::after of an empty button paints: %d blue px", ink(&c, icon, {0, 0, 255}))
}

// A textarea's text is cut by its padding box as the box is drawn: rounded
// corners, and borders in whole device px. A selection's highlight on the
// first line reaches into the corner of the (square) padding box, which the
// rounded one cuts.
@(test)
textarea_content_is_clipped_by_the_rounded_padding_box :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: flex-start; padding: 10px; background: #fff }
#ta { width: 120px; height: 70px; padding: 0; border: 2px solid #ccc; border-radius: 24px; background: #fff; color: #000; font-size: 20px; accent-color: #f00 }
`, {160, 100})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.textarea(value = "WWWWWWWWWW WWWWWWWWWW", id = "ta")}))
	ta := sk.find(ui, "ta")
	sk.focus(ui, ta)
	sk.set_selection(ui, ta, 0, 21)
	c := sk.render(ui)
	defer raster.destroy_canvas(&c)
	r := sk.rect(ui, ta)
	corner := raster.pixel(&c, int(r.x) + 3, int(r.y) + 3) // inside the square padding box, outside its rounded edge
	testing.expectf(t, corner.rgb != [3]u8{255, 0, 0}, "the highlight reaches the padding box's square corner: %v", corner.rgb)
	red := 0
	for y in int(r.y) ..< int(r.y + r.h) do for x in int(r.x) ..< int(r.x + r.w) do if raster.pixel(&c, x, y).rgb == ([3]u8{255, 0, 0}) do red += 1
	testing.expectf(t, red > 500, "the highlight shows inside the box: %d px", red)
}

// A box squeezed on one axis (scaleX(0.015) is 3px of 200) has an
// anti-aliasing ramp stretched over several px along the other: both
// renderers draw it as far out as it reaches.
@(test)
lopsided_scales_draw_the_same_on_both_renderers :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #fff }
#root { padding: 20px; gap: 14px; align-items: flex-start }
#bar { width: 200px; height: 40px; background: #36c; transform-origin: 0 0; transform: scaleX(0.015) }
#flat { width: 120px; height: 60px; background: #c33; border-radius: 6px; scale: 1 0.02 }
#thin { width: 100px; height: 30px; background: #3a3; border: 2px solid #000; transform-origin: 0 0; transform: scale(0.03, 1.2) rotate(4deg) }
`, {260, 220})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "bar"), sk.col(id = "flat"), sk.col(id = "thin")}))
	same_on_gpu(t, ui, "lopsided scales")
}

// Dashes and dots are fitted to the side's length the same on both: sides
// whose count is a half (1px dots on 8px, 4px dots on 8, 16 and 24px, 2px
// dashes on 11 and 21px) round alike.
@(test)
dashed_and_dotted_borders_fit_alike_on_both_renderers :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #fff }
#root { padding: 6px; gap: 6px; flex-direction: row; flex-wrap: wrap; align-items: flex-start }
#root > col { box-sizing: border-box; background: #fff }
#b0 { width: 8px; height: 8px; border: 1px dotted #000 }
#b1 { width: 8px; height: 17px; border: 1px dotted #000 }
#b2 { width: 16px; height: 24px; border: 4px dotted #00c }
#b3 { width: 24px; height: 16px; border: 4px dotted #00c }
#b4 { width: 8px; height: 32px; border: 4px dotted #00c }
#b5 { width: 11px; height: 21px; border: 2px dashed #c00 }
#b6 { width: 21px; height: 11px; border: 2px dashed #c00 }
#b7 { width: 13px; height: 18px; border: 1px dashed #070 }
`, {180, 120})
	defer sk.destroy(ui)
	kids := make([]sk.Desc, 8, context.temp_allocator)
	for &kid, k in kids do kid = sk.col(id = fmt.tprintf("b%d", k))
	sk.mount(ui, sk.col(id = "root", children = kids))
	same_on_gpu(t, ui, "dashed and dotted borders")
}

// A backdrop-filter over a transformed box blurs what is under the box's
// outline, whose edges the blur mirrors: the same box on both.
@(test)
transformed_backdrop_filters_draw_the_same_on_both_renderers :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #fff }
#stage { position: relative; width: 300px; height: 200px; background: repeating-linear-gradient(90deg, #e33 0 5px, #33e 5px 10px) }
.glass { position: absolute; width: 80px; height: 60px; backdrop-filter: blur(5px); border-radius: 10px }
#g1 { left: 20px; top: 20px; transform: rotate(10deg) }
#g2 { left: 130px; top: 30px; transform: scale(1.2, 0.8) }
#g3 { left: 220px; top: 20px; transform: scale(0); background: #000 }
#g4 { left: 30px; top: 120px; transform: scale(0.00001, 1) }
#g5 { left: 140px; top: 120px; backdrop-filter: blur(3px) brightness(1.5); transform: skewX(20deg) }
`, {300, 200})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "stage", children = {sk.col(id = "g1", class = "glass"), sk.col(id = "g2", class = "glass"), sk.col(id = "g3", class = "glass"), sk.col(id = "g4", class = "glass"), sk.col(id = "g5", class = "glass")}))
	same_on_gpu(t, ui, "transformed backdrop-filters", 3)
}

// A backdrop-filter drop-shadow over a backdrop with transparent parts (the
// backdrop of a box in a group is what the group holds so far): the shadow
// of what lies outside the box is nothing, on both.
@(test)
backdrop_drop_shadow_draws_the_same_on_both_renderers :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #fff }
#g { position: relative; opacity: 0.9; width: 160px; height: 100px }
#bar { position: absolute; left: 96px; top: 0; width: 60px; height: 100px; background: #e33 }
#glass { position: absolute; left: 20px; top: 20px; width: 80px; height: 60px; backdrop-filter: drop-shadow(-8px 0 0 #000) }
`, {180, 120})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "g", children = {sk.col(id = "bar"), sk.col(id = "glass")}))
	same_on_gpu(t, ui, "backdrop-filter: drop-shadow")
}

// A window surface that does not offer BGRA8Unorm (OpenGL ES, some browsers
// list RGBA8Unorm first or alone) is configured with a format it has, one
// that does not encode again if it can.
@(test)
the_surface_format_is_one_the_surface_offers :: proc(t: ^testing.T) {
	F :: wgpu.TextureFormat
	testing.expect_value(t, sk.surface_format({.RGBA8Unorm, .BGRA8Unorm}), F.BGRA8Unorm)
	testing.expect_value(t, sk.surface_format({.RGBA8UnormSrgb, .RGBA8Unorm}), F.RGBA8Unorm)
	testing.expect_value(t, sk.surface_format({.RGBA8Unorm}), F.RGBA8Unorm)
	testing.expect_value(t, sk.surface_format({.BGRA8UnormSrgb, .RGBA16Float}), F.RGBA16Float)
	testing.expect_value(t, sk.surface_format({.RGBA8UnormSrgb, .BGRA8UnormSrgb}), F.RGBA8UnormSrgb)
	testing.expect_value(t, sk.surface_format({}), F.BGRA8Unorm)
}

// A window that is not visible keeps trying to show the current frame, less
// often than one whose surface was just configured again.
@(test)
occluded_window_retries_less_often :: proc(t: ^testing.T) {
	ui := new_ui(`#a { width: 10px; height: 10px; background: #f00 }`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "a"))
	sk.update(ui)
	w := &ui.window
	w.presented_frame, w.needs_redraw = ui.frame - 1, false
	w.gpu.occluded = true
	retry := sk.present_retry_ms(ui)
	testing.expectf(t, retry > sk.PRESENT_RETRY_MS, "an occluded window waits longer than a failed present: %d ms", retry)
	w.presented_frame = ui.frame
	testing.expect_value(t, sk.present_retry_ms(ui), -1) // when the screen shows the frame nothing is pending
}

// A repeating gradient has a color at every pixel: where the wrapped
// position lands on the end of its span by rounding (periods of 1px, 0.5px,
// 0.25px put pixel centers right on it), the first or last color shows, as
// on the CPU, not a hole. (Which of the two colors a pixel exactly on a hard
// stop has is the arithmetic's choice, so the pixels are not compared, only
// that none is left out.) Radial and conic ones too, their center included.
@(test)
repeating_gradients_have_no_holes_on_the_gpu :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #fff }
#root { padding: 6px; gap: 6px; align-items: flex-start }
.g { width: 90px; height: 24px }
#a { background: repeating-linear-gradient(90deg, #e33 0 0.5px, #33e 0.5px 1px) }
#b { background: repeating-linear-gradient(90deg, #e33 0 0.25px, #33e 0.25px 0.5px) }
#c { background: repeating-linear-gradient(45deg, #e33 0 1px, #33e 1px 2px) }
#d { background: repeating-radial-gradient(circle at 0 0, #e33 0 1px, #33e 1px 2px) }
#e { background: repeating-conic-gradient(from 90deg at 50% 50%, #e33 0 10%, #33e 10% 20%) }
#f { background: conic-gradient(from 0deg at 0 0, #e33, #33e) }
`, {110, 220})
	defer sk.destroy(ui)
	ids := []string{"a", "b", "c", "d", "e", "f"}
	kids := make([]sk.Desc, len(ids), context.temp_allocator)
	for &kid, k in kids do kid = sk.col(id = ids[k], class = "g")
	sk.mount(ui, sk.col(id = "root", children = kids))
	cpu := sk.render(ui)
	defer raster.destroy_canvas(&cpu)
	gpu, ok := sk.render_gpu(ui)
	if !ok {
		no_gpu(t, "repeating_gradients_have_no_holes_on_the_gpu")
		return
	}
	defer raster.destroy_canvas(&gpu)
	for id in ids {
		r := sk.rect(ui, sk.find(ui, id))
		holes := [2]int{}
		for y in int(r.y) ..< int(r.y + r.h) do for x in int(r.x) ..< int(r.x + r.w) {
			if raster.pixel(&cpu, x, y).rgb == ([3]u8{255, 255, 255}) do holes[0] += 1
			if raster.pixel(&gpu, x, y).rgb == ([3]u8{255, 255, 255}) do holes[1] += 1
		}
		testing.expectf(t, holes == {}, "#%s: pixels with no color, on the CPU %d, on the GPU %d", id, holes[0], holes[1])
	}
}

// The point a conic gradient turns around has a position (atan2(0, 0) is
// not defined in WGSL): the GPU draws the same there as the CPU, with the
// center on a pixel center.
@(test)
conic_gradient_center_draws_the_same_on_both_renderers :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #fff }
#root { padding: 4px; gap: 4px; align-items: flex-start }
#a { width: 91px; height: 25px; background: conic-gradient(from 0deg at 50% 50%, #e33, #33e, #e33) }
#b { width: 21px; height: 21px; background: conic-gradient(from 30deg at 50% 50%, #e33 0 25%, #33e 25% 50%, #3a3 50% 75%, #e33 75%) }
`, {110, 70})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "a"), sk.col(id = "b")}))
	same_on_gpu(t, ui, "conic gradient center")
}

// The inside of a box the CPU fills without its coverage math (a box's
// solid interior) has the same pixels as when the coverage is taken at every
// pixel (a shaped clip around the whole canvas, which lets everything
// through, makes fill_box do that): fractional edges, radii, borders, clips,
// translucent fills over a background that varies.
@(test)
box_interiors_fill_as_their_coverage_does :: proc(t: ^testing.T) {
	Case :: struct {
		rect:    raster.Rect,
		radius:  f32,
		border:  f32,
		alpha:   u8,
		clipped: bool,
	}
	cases := []Case {
		{{3.3, 4.7, 40.2, 20.9}, 0, 0, 255, false},
		{{10.5, 2.5, 33, 41}, 6.4, 0, 255, false},
		{{-5.25, 30.75, 60, 25.5}, 12, 2.5, 200, false},
		{{20.9, 10.1, 7.2, 6.3}, 1, 1, 255, false},
		{{8, 8, 50, 50}, 25, 3, 128, true},
		{{0.49, 0.51, 79.02, 63.97}, 3.3, 1.2, 255, true},
		{{30.1, 20.2, 2.6, 2.6}, 0, 0, 77, false},
	}
	draw :: proc(per_pixel: bool, cases: []Case) -> raster.Canvas {
		c := raster.make_canvas(80, 64, {}, context.temp_allocator)
		for &p, k in c.pixels do p = {u8(k * 7), u8(k * 13), u8(k * 3), 255}
		if per_pixel do raster.set_clip_shape(&c, {-1e5, -1e5, 2e5, 2e5}, {}, raster.IDENTITY)
		for cs in cases {
			if cs.clipped do raster.set_clip(&c, {5.5, 6.2, 60, 40})
			r := cs.radius
			raster.fill_box(&c, raster.Box {
				rect = cs.rect,
				radii = {{r, r}, {r, r * 0.5}, {r, r}, {0, 0}},
				border = {cs.border, cs.border, cs.border, cs.border},
				border_colors = {{200, 30, 30, 255}, {200, 30, 30, 255}, {200, 30, 30, 255}, {200, 30, 30, 255}},
				fill = {40, 120, 220, cs.alpha},
				opacity = 1,
			})
			raster.clear_clip(&c)
		}
		return c
	}
	fast, slow := draw(false, cases), draw(true, cases)
	worst, at := max_diff(&fast, &slow)
	testing.expectf(t, worst == 0, "pixel (%d,%d) differs by %d: %v, per pixel %v", at % fast.w, at / fast.w, worst, fast.pixels[at], slow.pixels[at])
}

// Blurs wide enough that most of a pass's taps land inside its box (the
// GPU reads those two texels at a time) draw the same on both renderers:
// a filtered group with sharp stripes and text, a backdrop over stripes
// whose edges mirror, and a drop-shadow.
@(test)
wide_blurs_draw_the_same_on_both_renderers :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #fff; color: #102030 }
#root { padding: 6px; gap: 6px; align-items: flex-start }
.stripes { background: repeating-linear-gradient(90deg, #202020 0 7px, #f0e0a0 7px 13px, #c03030 13px 17px) }
#a { width: 160px; height: 70px; filter: blur(9px); font-size: 22px }
#b { position: relative; width: 200px; height: 90px }
#glass { position: absolute; left: 20px; top: 10px; width: 150px; height: 70px; backdrop-filter: blur(14px) }
#c { width: 90px; height: 40px; margin: 20px; background: #3060d0; filter: drop-shadow(5px 7px 11px rgba(0, 0, 0, 0.7)) }
`, {240, 320})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.col(id = "a", class = "stripes", children = {sk.text("Blurred")}),
		sk.col(id = "b", class = "stripes", children = {sk.col(id = "glass")}),
		sk.col(id = "c"),
	}))
	same_on_gpu(t, ui, "wide blurs")
}

// Gradients of more stops than one texel of the GPU's data holds positions
// for (four), with hard stops, transparency, a repeating one and two on one
// box, draw the same on both renderers.
@(test)
gradients_of_many_stops_draw_the_same_on_both_renderers :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #fff }
#root { padding: 4px; gap: 4px; align-items: flex-start }
#a { width: 150px; height: 30px; background: linear-gradient(90deg, red, orange 15%, yellow 30% 40%, green 40%, transparent 55%, blue 70%, indigo 85%, violet) }
#b { width: 60px; height: 60px; border-radius: 12px; background: repeating-radial-gradient(circle, #e33 0 3px, #33e 3px 6px, #3a3 6px 9px, #fe3 9px 12px, #e33 12px 15px, #333 15px 18px) }
#c { width: 90px; height: 40px; background: linear-gradient(45deg, rgba(255, 0, 0, 0.5), #00f 20%, #0f0 40%, #ff0 60%, #0ff 80%, #f0f), conic-gradient(red, lime, blue, red) }
`, {170, 180})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "a"), sk.col(id = "b"), sk.col(id = "c")}))
	same_on_gpu(t, ui, "gradients of many stops")
}

// Corner radii past what a half float holds (65504) do not turn a box to
// nothing: a box 140000px square with the largest radius, seen through its
// left edge's middle, is its fill.
@(test)
huge_corner_radii_draw_the_same_on_both_renderers :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #fff }
#big { position: absolute; left: -20px; top: -69950px; width: 140000px; height: 140000px; border-radius: 70000px; background: #36c }
`, {120, 100})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "big"))
	same_on_gpu(t, ui, "radii past a half float")
	c := sk.render(ui)
	defer raster.destroy_canvas(&c)
	testing.expect_value(t, raster.pixel(&c, 60, 50).rgb, [3]u8{0x33, 0x66, 0xcc})
}

// A background tile repeated over a box that is shrunk (scale(0.1): a pixel
// is 10 units) fills the box to its edges as an unrepeated one does: the
// tile's own box does not fade it there.
@(test)
repeated_backgrounds_do_not_fade_at_small_scales :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #fff }
#root { padding: 10.3px; gap: 40px; align-items: flex-start }
.b { width: 400px; height: 120px; transform-origin: 0 0; transform: scale(0.1) }
#plain { background: #f00 }
#tiled { background: linear-gradient(#f00, #f00) 0 0 / 20px 20px repeat }
#image { background: url(red.png) 0 0 / 20px 20px repeat }
`, {60, 460})
	defer sk.destroy(ui)
	c0 := raster.make_canvas(4, 4, {255, 0, 0, 255}, context.temp_allocator)
	png, ok := raster.encode_png(&c0, context.temp_allocator)
	assert(ok)
	testing.expect_value(t, sk.add_image(ui, "red.png", png), "")
	sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "plain", class = "b"), sk.col(id = "tiled", class = "b"), sk.col(id = "image", class = "b")}))
	cpu := sk.render(ui)
	defer raster.destroy_canvas(&cpu)
	plain, tiled, image := sk.rect(ui, sk.find(ui, "plain")), sk.rect(ui, sk.find(ui, "tiled")), sk.rect(ui, sk.find(ui, "image"))
	// (the box starts a third of a px into its first pixel: the edge's px
	// are partly covered, and a faded tile shows there)
	for y in 0 ..< 14 do for x in 0 ..< 44 {
		want := raster.pixel(&cpu, int(plain.x) + x, int(plain.y) + y)
		for other, k in ([2]sk.Rect{tiled, image}) {
			name := "tiled gradient" if k == 0 else "tiled image"
			// the same offset in the box, the same place within its px grid
			got := raster.pixel(&cpu, int(other.x) + x, int(other.y) + y)
			d := max(abs(int(got.r) - int(want.r)), abs(int(got.g) - int(want.g)), abs(int(got.b) - int(want.b)))
			if !testing.expectf(t, d <= 2, "%s at %d,%d: %v, unrepeated %v", name, x, y, got, want) do return
		}
	}
	same_on_gpu(t, ui, "repeated backgrounds at scale 0.1")
}

// The longest horizontal run of `want` pixels in a row of `r`.
@(private = "file")
longest_run :: proc(c: ^raster.Canvas, r: sk.Rect, want: [3]u8) -> (longest: int) {
	for y in int(r.y) ..< int(r.y + r.h) {
		run := 0
		for x in int(r.x) ..< int(r.x + r.w) {
			run = run + 1 if raster.pixel(c, x, y).rgb == want else 0
			longest = max(longest, run)
		}
	}
	return
}

// The underline of an IME composition in right-to-left text runs from its
// end to its start on screen (the start is the right one): it is drawn, in
// an input and in a textarea, not a rect of negative width.
@(test)
ime_underline_is_drawn_in_right_to_left_text :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #fff }
#root { padding: 10px; gap: 10px; align-items: flex-start }
.f { width: 220px; direction: rtl; font-size: 16px; color: #f00; background: #fff; border: 1px solid #ccc; caret-color: transparent }
#ta { height: 50px }
`, {260, 130})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.input(value = "", id = "in", class = "f"), sk.textarea(value = "", id = "ta", class = "f")}))
	for id in ([]string{"in", "ta"}) {
		sk.focus(ui, sk.find(ui, id))
		sk.set_preedit(ui, "\u05D0\u05D1\u05D2\u05D3\u05D4\u05D5\u05D6\u05D7")
		c := sk.render(ui)
		r := sk.rect(ui, sk.find(ui, id))
		// glyph boxes (or nothing, without Hebrew in the font) are far shorter
		// than eight advances
		testing.expectf(t, longest_run(&c, r, {255, 0, 0}) >= 40, "#%s: the composition's underline is not drawn", id)
		raster.destroy_canvas(&c)
		sk.set_preedit(ui, "")
	}
}

// A text shadow's blur on a glyph whose mask is 1024px or more (the size
// the blurred mask may reach in all) is not dropped: its edges are soft.
@(test)
text_shadow_blurs_a_glyph_past_the_blur_size :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #fff }
#t { font-size: 1500px; line-height: 1; margin: -600px 0 0 -50px; color: transparent; text-shadow: 0 0 20px #000 }
`, {600, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.text("I", id = "t")}))
	c := sk.render(ui)
	defer raster.destroy_canvas(&c)
	soft := 0 // the most pixels of a row that are neither the shadow's ink nor the page
	for y in 0 ..< c.h {
		n := 0
		for x in 0 ..< c.w do if p := raster.pixel(&c, x, y); p.r > 30 && p.r < 225 do n += 1
		soft = max(soft, n)
	}
	testing.expectf(t, soft >= 15, "the shadow's edges are soft over %d px of a row, sharp edges would take 2", soft)
}

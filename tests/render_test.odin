package skald_tests

import "core:log"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

@(test)
render_boxes_borders_and_radii :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #000000 }
#wrap { align-items: flex-start }
#box { width: 100px; height: 60px; margin: 10px; background: #ff0000; border: 4px solid #00ff00; border-radius: 20px }
#faded { width: 20px; height: 20px; background: #ffffff; opacity: 0.5 }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "wrap", children = {sk.col(id = "box"), sk.col(id = "faded")}))
	canvas := sk.render(ui)
	defer raster.destroy_canvas(&canvas)

	testing.expect_value(t, canvas.w, 400)
	testing.expect_value(t, canvas.h, 300)
	testing.expect_value(t, raster.pixel(&canvas, 5, 5), [4]u8{0, 0, 0, 255})         // window background
	testing.expect_value(t, raster.pixel(&canvas, 60, 40), [4]u8{255, 0, 0, 255})     // fill
	testing.expect_value(t, raster.pixel(&canvas, 60, 11), [4]u8{0, 255, 0, 255})     // top border
	testing.expect_value(t, raster.pixel(&canvas, 10, 10), [4]u8{0, 0, 0, 255})       // outside the rounded corner
	corner := raster.pixel(&canvas, 16, 15)                                           // on the outer arc
	testing.expectf(t, corner[1] > 0 && corner[1] < 255, "corner pixel %v should be anti-aliased", corner)
	testing.expect_value(t, raster.pixel(&canvas, 10, 90), [4]u8{128, 128, 128, 255}) // 50% white over black
}

@(test)
render_text_and_screenshots :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff; color: #000000 }
#root { align-items: flex-start; padding: 8px }
#label { font-size: 24px }
#btn { width: 80px }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.text("Skald", id = "label"), sk.button("Go", Msg.Inc, id = "btn")}))
	canvas := sk.render(ui)
	defer raster.destroy_canvas(&canvas)

	label := sk.rect(ui, sk.find(ui, "label"))
	btn := sk.rect(ui, sk.find(ui, "btn"))
	ink_inside, ink_outside := 0, 0
	for y in 0 ..< int(btn.y) {
		for x in 0 ..< 200 {
			p := raster.pixel(&canvas, x, y)
			if p[0] > 128 do continue
			fx, fy := f32(x), f32(y)
			if fx >= label.x && fx < label.x + label.w && fy >= label.y && fy < label.y + label.h {
				ink_inside += 1
			} else {
				ink_outside += 1
			}
		}
	}
	testing.expectf(t, ink_inside > 100, "expected glyph pixels inside the label, got %d", ink_inside)
	testing.expect_value(t, ink_outside, 0)

	png1, ok1 := sk.screenshot_png(ui, sk.find(ui, "btn"))
	defer delete(png1)
	png2, ok2 := sk.screenshot_png(ui, sk.find(ui, "btn"))
	defer delete(png2)
	testing.expect(t, ok1 && ok2)
	testing.expect(t, len(png1) > 24 && string(png1[1:4]) == "PNG")
	testing.expect(t, string(png1) == string(png2)) // deterministic
	// IHDR width (big endian) matches the button's snapped box.
	w := int(png1[16]) << 24 | int(png1[17]) << 16 | int(png1[18]) << 8 | int(png1[19])
	testing.expect_value(t, w, int(btn.w))
}

@(test)
render_labels_tag_controls_with_their_keys :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
#root { padding: 30px; gap: 30px; align-items: flex-start }
#hide { display: none }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.button("Go", Msg.Inc, id = "go"),
		sk.button("Off", Msg.Inc, id = "off", disabled = true),
		sk.button("Hide", Msg.Inc, id = "hide"),
	}))
	plain := sk.render(ui)
	defer raster.destroy_canvas(&plain)
	labeled := sk.render(ui, labels = true)
	defer raster.destroy_canvas(&labeled)

	count :: proc(c: ^raster.Canvas, color: [4]u8, r: sk.Rect) -> int {
		n := 0
		for y in int(r.y) ..< int(r.y + r.h) do for x in int(r.x) ..< int(r.x + r.w) do if raster.pixel(c, x, y) == color do n += 1
		return n
	}
	magenta := [4]u8{214, 36, 127, 255}
	grey := [4]u8{128, 128, 128, 255}
	go := sk.rect(ui, sk.find(ui, "go"))
	off := sk.rect(ui, sk.find(ui, "off"))
	above_go := sk.Rect{go.x, go.y - 16, 30, 16}
	above_off := sk.Rect{off.x, off.y - 16, 30, 16}
	// The tag sits above the box: solid label color behind white text.
	testing.expect(t, count(&labeled, magenta, above_go) > 100)
	testing.expect(t, count(&labeled, grey, above_off) > 100) // disabled: grey
	testing.expect_value(t, count(&plain, magenta, above_go), 0)
	// The outline: the box's left edge column is the label color.
	testing.expect_value(t, raster.pixel(&labeled, int(go.x), int(go.y + go.h / 2)), magenta)
	// No magenta from the disabled button down: the hidden button gets no tag.
	testing.expect_value(t, count(&labeled, magenta, {0, off.y, 400, 300 - off.y}), 0)
}

// The wgpu renderer must draw the same pixels as the CPU rasterizer (up to
// rounding at anti-aliased edges). Skipped when no GPU adapter is available.
@(test)
render_gpu_matches_cpu :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #20242c; color: #e8e8e8 }
#root { padding: 12px; gap: 8px; align-items: flex-start }
#card { width: 180px; height: 70px; background: #3a6ea5; border: 3px solid #f0c040; border-radius: 14px 4px 24px 0; box-shadow: 0 4px 12px rgba(0, 0, 0, 0.6), inset 0 0 6px 2px rgba(255, 255, 255, 0.5) }
#ghost { width: 60px; height: 30px; background: #ffffff; opacity: 0.4; border-radius: 15px; box-shadow: 3px 3px 0 1px #ff4040; transform: rotate(-8deg) scale(1.1) }
#label { font-size: 20px }
#tilt { font-size: 18px; transform: skewX(-12deg) rotate(3deg); text-decoration: underline }
#list { height: 40px; width: 120px; overflow: auto; background: #303540; border: 1px solid #f0c040; border-radius: 10px; rotate: 4deg }
.row { height: 16px; flex-shrink: 0; background: #c05050; border-radius: 4px; margin: 2px }
#grad { width: 120px; height: 40px; border-radius: 8px; border: 3px solid #f0c040; background: repeating-linear-gradient(30deg, #c33 0 6px, #fff 6px 12px), radial-gradient(circle at 20% 30%, #fff, #36c) padding-box }
#cone { width: 40px; height: 40px; border-radius: 20px; background: conic-gradient(from 30deg, red, blue 40%, lime 40% 70%, red) }
#dots { width: 60px; height: 30px; background: radial-gradient(circle, #36c 40%, transparent 42%) 0 0 / 12px 12px space #eef }
#shapes { height: 50px; width: 120px; overflow: auto; flex-shrink: 0 }
.star { width: 40px; height: 40px; flex-shrink: 0; margin-left: 0.37px; background: #f0c040; clip-path: polygon(50% 0, 61% 35%, 98% 35%, 68% 57%, 79% 91%, 50% 70%, 21% 91%, 32% 57%, 2% 35%, 39% 35%) }
`, {420, 600})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.col(id = "card"),
		sk.col(id = "ghost"),
		sk.text("Skald GPU, AVA wavy", id = "label"),
		sk.text("Tilted text", id = "tilt"),
		sk.button("Press", Msg.Inc, id = "btn"),
		sk.input(value = "a value much wider than the input box", id = "field"),
		sk.col(id = "list", children = {sk.col(class = "row"), sk.col(class = "row"), sk.col(class = "row"), sk.col(class = "row")}),
		sk.col(id = "grad"),
		sk.col(id = "cone"),
		sk.col(id = "dots"),
		// Polygons scrolled to a fractional offset (edges relative to the shape).
		sk.col(id = "shapes", children = {sk.col(class = "star"), sk.col(class = "star")}),
	}))
	shapes := sk.rect(ui, sk.find(ui, "shapes"))
	sk.pointer_wheel(ui, {shapes.x + 10, shapes.y + 10}, {0, 17.5})
	// Rows cut by the list's rounded, rotated edges (nested clip with the input's).
	list := sk.rect(ui, sk.find(ui, "list"))
	sk.pointer_wheel(ui, {list.x + list.w / 2, list.y + list.h / 2}, {0, 13})
	// Focused (outline), part selected (accent highlight), scrolled and clipped.
	field := sk.find(ui, "field")
	sk.focus(ui, field)
	sk.set_selection(ui, field, 30, 34)
	// A selected label (highlight under glyphs); triple click selects it all.
	label := sk.rect(ui, sk.find(ui, "label"))
	sk.pointer_down(ui, {label.x + 4, label.y + 4}, 3)
	sk.pointer_up(ui, {label.x + 4, label.y + 4})
	sk.focus(ui, field)
	cpu := sk.render(ui)
	defer raster.destroy_canvas(&cpu)
	gpu, ok := sk.render_gpu(ui)
	if !ok {
		log.info("no GPU adapter; skipping")
		return
	}
	defer raster.destroy_canvas(&gpu)

	testing.expect_value(t, gpu.w, cpu.w)
	testing.expect_value(t, gpu.h, cpu.h)
	if gpu.w != cpu.w || gpu.h != cpu.h do return
	worst, at := 0, 0
	for p, k in cpu.pixels {
		q := gpu.pixels[k]
		for c in 0 ..< 4 {
			if d := abs(int(p[c]) - int(q[c])); d > worst {
				worst, at = d, k
			}
		}
	}
	testing.expectf(t, worst <= 2, "pixel (%d,%d) differs by %d: cpu %v, gpu %v", at % cpu.w, at / cpu.w, worst, cpu.pixels[at], gpu.pixels[at])
}

// Pixels darker than mid grey (black text on white).
@(private = "file")
ink :: proc(c: ^raster.Canvas) -> int {
	n := 0
	for p in c.pixels do if p[0] < 128 do n += 1
	return n
}

// Glyph masks that do not fit the 2048² atlas are left out of the GPU frame
// (the CPU draws them), the rest of the frame is still drawn and submitted.
// 26 distinct glyphs at 600px need more than one atlas: the frame must end
// well-formed, with the glyphs that fit drawn. Skipped without an adapter.
@(test)
render_gpu_glyphs_past_the_atlas :: proc(t: ^testing.T) {
	ui := new_ui(`:root { background: #fff; color: #000 } #t { font-size: 600px; line-height: 1 }`, {1200, 800})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.text("ABCDEFGHIJKLMNOPQRSTUVWXYZ", id = "t")}))
	cpu := sk.render(ui)
	defer raster.destroy_canvas(&cpu)
	gpu, ok := sk.render_gpu(ui)
	if !ok {
		log.info("no GPU adapter; skipping")
		return
	}
	defer raster.destroy_canvas(&gpu)
	testing.expect_value(t, gpu.w, cpu.w)
	testing.expect_value(t, gpu.h, cpu.h)
	// Parity exception: the GPU leaves out glyphs that do not fit, so it
	// draws some of the CPU's ink but not all of it.
	testing.expect(t, ink(&gpu) > 0)
	testing.expect(t, ink(&gpu) <= ink(&cpu))
}

// A glyph larger than the atlas itself is left out on both renderers (its
// mask would pass MAX_GLYPH_SIDE); the frame is the background, not an
// aborted process.
@(test)
render_gpu_glyph_larger_than_the_atlas :: proc(t: ^testing.T) {
	ui := new_ui(`:root { background: #fff; color: #000 } #t { font-size: 2600px; line-height: 1 }`, {3000, 2800})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.text("W", id = "t")}))
	cpu := sk.render(ui)
	defer raster.destroy_canvas(&cpu)
	gpu, ok := sk.render_gpu(ui)
	if !ok {
		log.info("no GPU adapter; skipping")
		return
	}
	defer raster.destroy_canvas(&gpu)
	testing.expect_value(t, gpu.w, cpu.w)
	testing.expect_value(t, ink(&cpu), 0)
	testing.expect_value(t, ink(&gpu), 0)
}

// More nested groups than a u8 surface index holds, each its own texture:
// a 260-deep frame must render, and the same as the CPU.
@(test)
render_gpu_deep_groups_match_cpu :: proc(t: ^testing.T) {
	ui := new_ui(`:root { background: #fff } .n { opacity: 0.99; padding: 0px; min-height: 10px; background: #f00 } .x { width: 10px; height: 10px; background: #f00 }`, {100, 100})
	defer sk.destroy(ui)
	d := sk.col(class = "x")
	for _ in 0 ..< 260 {
		ch := make([]sk.Desc, 2, context.temp_allocator)
		ch[0] = d
		ch[1] = sk.col(class = "x")
		d = sk.col(class = "n", children = ch)
	}
	sk.mount(ui, d)
	cpu := sk.render(ui)
	defer raster.destroy_canvas(&cpu)
	gpu, ok := sk.render_gpu(ui)
	if !ok {
		log.info("no GPU adapter; skipping")
		return
	}
	defer raster.destroy_canvas(&gpu)
	testing.expect_value(t, gpu.w, cpu.w)
	worst, at := 0, 0
	for p, k in cpu.pixels {
		q := gpu.pixels[k]
		for c in 0 ..< 4 do if d := abs(int(p[c]) - int(q[c])); d > worst {
			worst, at = d, k
		}
	}
	testing.expectf(t, worst <= 3, "pixel (%d,%d) differs by %d: cpu %v, gpu %v", at % cpu.w, at / cpu.w, worst, cpu.pixels[at], gpu.pixels[at])
	// Red all through (260 blends only round it a little toward the white
	// under it): not blank, not a wrapped layer.
	testing.expect(t, gpu.pixels[0][0] == 255 && gpu.pixels[0][1] < 16 && gpu.pixels[0][2] < 16)
}

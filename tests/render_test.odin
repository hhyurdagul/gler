package skald_tests

import "core:fmt"
import "core:log"
import "core:slice"
import "core:strings"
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
// 26 distinct glyphs at 800px (all of them painted: one line, though cut by
// the window) need more than one atlas: the frame must end
// well-formed, with the glyphs that fit drawn. Skipped without an adapter.
@(test)
render_gpu_glyphs_past_the_atlas :: proc(t: ^testing.T) {
	ui := new_ui(`:root { background: #fff; color: #000 } #t { font-size: 800px; line-height: 1; white-space: nowrap }`, {500, 400})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.text("ABCDEFGHIJKLMNOPQRSTUVWXYZ", id = "t")}))
	cpu := sk.render(ui)
	defer raster.destroy_canvas(&cpu)
	testing.expect(t, ui.fonts.glyph_bytes > sk.ATLAS_SIZE * sk.ATLAS_SIZE, "the masks need more than one atlas")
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

// The most a pixel of `a` differs from `b` (same size), and where.
@(private = "file")
worst_diff :: proc(a, b: ^raster.Canvas) -> (worst, at: int) {
	for p, k in a.pixels {
		q := b.pixels[k]
		for c in 0 ..< 4 do if d := abs(int(p[c]) - int(q[c])); d > worst {
			worst, at = d, k
		}
	}
	return
}

// A glyph whose mask would pass MAX_GLYPH_SIDE (the atlas's size) draws as
// tiles of its mask, the ones in view: ink on both renderers, and the same.
// The 'W' is 2600px, mostly off the window.
@(test)
render_gpu_glyph_larger_than_the_atlas :: proc(t: ^testing.T) {
	ui := new_ui(HUGE_CSS, {800, 600})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.text("W", id = "t")}))
	cpu := sk.render(ui)
	defer raster.destroy_canvas(&cpu)
	testing.expect(t, ink(&cpu) > 20000)
	testing.expect(t, ink(&cpu) < 400000) // not the whole window
	gpu, ok := sk.render_gpu(ui)
	if !ok {
		log.info("no GPU adapter; skipping")
		return
	}
	defer raster.destroy_canvas(&gpu)
	testing.expect_value(t, gpu.w, cpu.w)
	testing.expect_value(t, gpu.h, cpu.h)
	worst, at := worst_diff(&cpu, &gpu)
	testing.expectf(t, worst <= 8, "pixel (%d,%d) differs by %d: cpu %v, gpu %v", at % cpu.w, at / cpu.w, worst, cpu.pixels[at], gpu.pixels[at])
}

// The same glyph with a text shadow (offset, blurred): its tiles are blurred
// with the blur's reach around them, so the shadow is soft and offset, on
// both renderers.
@(test)
render_gpu_huge_glyph_shadow_matches_cpu :: proc(t: ^testing.T) {
	ui := new_ui(HUGE_CSS + `#t { text-shadow: 60px 60px 20px #00f }`, {800, 600})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.text("W", id = "t")}))
	cpu := sk.render(ui)
	defer raster.destroy_canvas(&cpu)
	// Blue shadow pixels (not black ink, not white) show, some of them soft.
	blue, soft := 0, 0
	for p in cpu.pixels {
		if p[2] > 200 && p[0] < 100 do blue += 1
		if p[2] > p[0] + 40 && p[0] > 60 do soft += 1
	}
	testing.expect(t, blue > 5000)
	testing.expect(t, soft > 1000)
	gpu, ok := sk.render_gpu(ui)
	if !ok {
		log.info("no GPU adapter; skipping")
		return
	}
	defer raster.destroy_canvas(&gpu)
	worst, at := worst_diff(&cpu, &gpu)
	testing.expectf(t, worst <= 8, "pixel (%d,%d) differs by %d: cpu %v, gpu %v", at % cpu.w, at / cpu.w, worst, cpu.pixels[at], gpu.pixels[at])
}

// A 2600px glyph placed so that its top left is 700px left of and 400px above
// the window.
@(private = "file")
HUGE_CSS :: `:root { background: #fff; color: #000 } #root { align-items: flex-start } #t { font-size: 2600px; line-height: 1; margin: -400px 0 0 -700px }
`

// How many tiles of huge glyphs the cache holds.
@(private = "file")
tile_count :: proc(ui: ^sk.UI) -> (n: int) {
	for key in ui.fonts.glyphs do if key.tiled do n += 1
	return
}

// Tiles are rasterized apart but join without a seam: a stem crossing the
// tile grid in both directions is solid, with one edge profile all along;
// and what a clipped box shows of a glyph is what the unclipped window shows
// there (the tiles are the same, only fewer are made).
@(test)
render_huge_glyph_tiles_join_seamlessly :: proc(t: ^testing.T) {
	// 'I' is a plain stem, about 330px wide and 2600px tall at 3600px: it
	// crosses the tile grid (every 127px from the pen) on both axes.
	ui := new_ui(HUGE_CSS + `#t { font-size: 3600px; margin: -300px 0 0 -100px }`, {900, 1700})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.text("I", id = "t")}))
	canvas := sk.render(ui)
	defer raster.destroy_canvas(&canvas)
	row_span :: proc(c: ^raster.Canvas, y: int) -> (left, right: int) {
		left, right = -1, -1
		for x in 0 ..< c.w do if raster.pixel(c, x, y)[0] < 255 {
			if left < 0 do left = x
			right = x
		}
		return
	}
	top, bottom := -1, -1
	for y in 0 ..< canvas.h do if l, _ := row_span(&canvas, y); l >= 0 {
		if top < 0 do top = y
		bottom = y
	}
	rows := bottom - top + 1
	first, last := row_span(&canvas, top + 2) // the glyph's own top and bottom edges are not full rows
	edges := [2][4]u8{raster.pixel(&canvas, first, top + 2), raster.pixel(&canvas, last, top + 2)}
	for y in top + 2 ..= bottom - 2 {
		left, right := row_span(&canvas, y)
		// The same stem, edge pixels included (its edges are vertical), in
		// every row and all of it black between.
		testing.expectf(t, left == first && right == last && [2][4]u8{raster.pixel(&canvas, left, y), raster.pixel(&canvas, right, y)} == edges, "row %d: ink from %d to %d, expected %d to %d", y, left, right, first, last)
		for x in left + 1 ..< right do if p := raster.pixel(&canvas, x, y); p != {0, 0, 0, 255} {
			testing.expectf(t, false, "row %d: pixel %d is %v inside the stem", y, x, p)
			return
		}
	}
	testing.expect(t, rows > 1000, "the stem spans the tile rows")
	testing.expect(t, last - first > 100, "the stem spans the tile columns' edge")
}

@(test)
render_huge_glyph_clipped_box_matches_window :: proc(t: ^testing.T) {
	plain := new_ui(HUGE_CSS, {1400, 1000})
	defer sk.destroy(plain)
	sk.mount(plain, sk.col(id = "root", children = {sk.text("W", id = "t")}))
	full := sk.render(plain)
	defer raster.destroy_canvas(&full)

	// The glyph at the same place, inside a box that shows 300×200 of it.
	boxed := new_ui(HUGE_CSS + `#box { margin: 150px 0 0 250px; width: 300px; height: 200px; overflow: hidden; flex-shrink: 0 } #t { margin: -550px 0 0 -950px }`, {1400, 1000})
	defer sk.destroy(boxed)
	sk.mount(boxed, sk.col(id = "root", children = {sk.col(id = "box", children = {sk.text("W", id = "t")})}))
	clipped := sk.render(boxed)
	defer raster.destroy_canvas(&clipped)

	diff, shown := 0, 0
	for y in 150 ..< 350 do for x in 250 ..< 550 {
		a, b := raster.pixel(&full, x, y), raster.pixel(&clipped, x, y)
		if a != b do diff += 1
		if a[0] < 255 do shown += 1
	}
	testing.expect(t, shown > 1000, "the box shows part of the glyph")
	testing.expect_value(t, diff, 0)
	testing.expectf(t, tile_count(boxed) > 0 && tile_count(boxed) <= 12, "the box needs at most 4 × 3 tiles, made %d", tile_count(boxed))
	testing.expectf(t, tile_count(boxed) < tile_count(plain), "the window shows %d tiles, the box %d", tile_count(plain), tile_count(boxed))
}

// A huge heading rasterizes its tiles once: later frames find them in the
// glyph cache (same masks, same entries), also after the cache is trimmed,
// and a scroll only adds the tiles that come into view.
@(test)
render_huge_glyph_tiles_are_cached :: proc(t: ^testing.T) {
	ui := new_ui(HUGE_CSS + `#box { width: 400px; height: 300px; overflow: auto; flex-shrink: 0 }`, {800, 600})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "box", children = {sk.text("@", id = "t")})}))
	first := sk.render(ui)
	defer raster.destroy_canvas(&first)
	tiles := tile_count(ui)
	bytes := ui.fonts.glyph_bytes
	testing.expect(t, tiles > 0 && tiles <= 20) // 400 × 300 px of 127 px tiles
	masks := make(map[rawptr]struct{}, context.temp_allocator)
	for key, g in ui.fonts.glyphs do if key.tiled && len(g.alpha) > 0 do masks[raw_data(g.alpha)] = {}

	sk.update(ui)
	second := sk.render(ui)
	defer raster.destroy_canvas(&second)
	testing.expect_value(t, tile_count(ui), tiles)
	testing.expect_value(t, ui.fonts.glyph_bytes, bytes)
	for key, g in ui.fonts.glyphs do if key.tiled && len(g.alpha) > 0 {
		_, same := masks[raw_data(g.alpha)]
		testing.expect(t, same, "a later frame made a new mask")
	}
	testing.expect(t, slice.equal(first.pixels, second.pixels))

	// Scrolled 1000px down: other tiles, each made once.
	sk.scroll_to(ui, sk.find(ui, "box"), {0, 1000})
	sk.update(ui)
	scrolled := sk.render(ui)
	defer raster.destroy_canvas(&scrolled)
	testing.expect(t, tile_count(ui) > tiles)
	testing.expectf(t, tile_count(ui) <= 3 * tiles, "%d tiles after the scroll, %d before", tile_count(ui), tiles)
	testing.expect(t, !slice.equal(first.pixels, scrolled.pixels))
}

// A shape of more than 512 edges (40 cubic curves, 16 edges each) does not
// fit one atlas row: it spans several, and draws like on the CPU.
@(test)
render_gpu_polygon_with_many_edges_matches_cpu :: proc(t: ^testing.T) {
	path := strings.concatenate({"M0 0 ", strings.repeat("c 0.8 0 1.6 0 2.5 0 ", 40, context.temp_allocator), "L100 100 L0 100 Z"}, context.temp_allocator)
	css := strings.concatenate({`:root { background: #fff } #s { width: 100px; height: 100px; background: #f00; clip-path: path("`, path, `") }`}, context.temp_allocator)
	ui := new_ui(css, {120, 120})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "s")}))
	cpu := sk.render(ui)
	defer raster.destroy_canvas(&cpu)
	testing.expect_value(t, raster.pixel(&cpu, 50, 50), [4]u8{255, 0, 0, 255})
	gpu, ok := sk.render_gpu(ui)
	if !ok {
		log.info("no GPU adapter; skipping")
		return
	}
	defer raster.destroy_canvas(&gpu)
	testing.expect_value(t, raster.pixel(&gpu, 50, 50), [4]u8{255, 0, 0, 255})
	worst, at := worst_diff(&cpu, &gpu)
	testing.expectf(t, worst <= 3, "pixel (%d,%d) differs by %d: cpu %v, gpu %v", at % cpu.w, at / cpu.w, worst, cpu.pixels[at], gpu.pixels[at])
}

@(private = "file")
flat_png :: proc(w, h: int, color: [4]u8) -> []byte {
	c := raster.make_canvas(w, h, color, context.temp_allocator)
	data, ok := raster.encode_png(&c, context.temp_allocator)
	assert(ok)
	return data
}

// The window skips a frame that hashes like the one it shows: the hash must
// change with whatever the GPU reads, also what the draw list only points
// to (an image's pixels replaced in place, polygon edges in the paint arena,
// where the next paint puts the same addresses).
@(test)
frame_hash_follows_image_pixels_and_polygon_edges :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #fff }
#root { align-items: flex-start }
image { width: 20px; height: 10px }
.p { width: 40px; height: 40px; background: #f00; clip-path: polygon(0 0, 100% 0, 100% 100%) }
.q { clip-path: polygon(0 0, 100% 0, 0 100%) }
.m { margin-left: 10px }
`)
	defer sk.destroy(ui)
	testing.expect_value(t, sk.add_image(ui, "art", flat_png(20, 10, {255, 0, 0, 255})), "")
	sk.mount(ui, sk.col(id = "root", children = {sk.image("art", id = "img"), sk.col(class = "p", id = "poly")}))
	sk.update(ui)
	base := sk.frame_hash(ui)
	// A frame that draws the same is skipped.
	testing.expect_value(t, sk.frame_hash(ui), base)

	// Same size, other pixels.
	testing.expect_value(t, sk.add_image(ui, "art", flat_png(20, 10, {0, 255, 0, 255})), "")
	sk.update(ui)
	recolored := sk.frame_hash(ui)
	testing.expect(t, recolored != base)
	testing.expect_value(t, sk.frame_hash(ui), recolored)

	// Same number of points, another shape.
	poly := sk.find(ui, "poly")
	sk.set_class(ui, poly, "q", true)
	sk.update(ui)
	reshaped := sk.frame_hash(ui)
	testing.expect(t, reshaped != recolored)

	// Same shape, moved (the polygon is all that draws of the box).
	sk.set_class(ui, poly, "q", false)
	sk.set_class(ui, poly, "m", true)
	sk.update(ui)
	testing.expect(t, sk.frame_hash(ui) != recolored)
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

// The tiled glyph is the glyph: at twice a size that is one mask, each 2×2
// block of its pixels averages to the whole mask's pixel (up to the glyph's
// own rounding of its place). The 800px window has tile joins in both ways;
// the variants are synthesized oblique and the two sideways turns.
@(test)
render_huge_glyph_matches_the_whole_mask :: proc(t: ^testing.T) {
	render :: proc(size: int, margin: [2]int, window: int, extra: string) -> raster.Canvas {
		ui := new_ui(fmt.tprintf(":root {{ background: #fff; color: #000 }} #root {{ align-items: flex-start }} #t {{ font-size: %dpx; line-height: 1; margin: %dpx 0 0 %dpx; %s }}", size, margin.y, margin.x, extra), {window, window})
		defer sk.destroy(ui)
		sk.mount(ui, sk.col(id = "root", children = {sk.text("W", id = "t")}))
		return sk.render(ui)
	}
	// The top of the glyph, and (plain and turned) its feet: the baseline,
	// which tiles start at, is in view. Each with the window offset that
	// lines the two renders up (the size's rounding of the baseline, which
	// turned text rounds along x).
	Case :: struct {
		place: [2]int,
		extra: string,
		shift: [2]int,
	}
	for v in ([?]Case{
		{{-250, -250}, "", {0, -2}},
		{{-250, -250}, "font-style: oblique 20deg", {0, -2}},
		{{-250, -250}, "writing-mode: sideways-rl", {1, 0}},
		{{-250, -250}, "writing-mode: sideways-lr", {-2, 0}},
		{{-250, -900}, "", {0, -2}},
		{{-250, -900}, "writing-mode: sideways-lr", {-2, 0}},
	}) {
		place := v.place
		whole := render(1300, place, 400, v.extra)
		defer raster.destroy_canvas(&whole)
		tiled := render(2600, 2 * place + v.shift, 800, v.extra)
		defer raster.destroy_canvas(&tiled)
		sum: f32
		for y in 0 ..< 400 do for x in 0 ..< 400 {
			a := f32(raster.pixel(&whole, x, y)[0])
			b: f32
			for j in 0 ..< 2 do for i in 0 ..< 2 do b += f32(raster.pixel(&tiled, 2 * x + i, 2 * y + j)[0])
			sum += abs(a - b / 4)
		}
		testing.expectf(t, sum / 160000 < 0.5 && ink(&whole) > 5000, "%v %q: mean difference %v (ink %d)", place, v.extra, sum / 160000, ink(&whole))
	}
}

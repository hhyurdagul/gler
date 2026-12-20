package skald_tests

import "base:runtime"
import "core:fmt"
import "core:log"
import "core:os"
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
	gpu_matches_cpu(t, ui)
}

// Paragraphs of spans (runs.odin) draw the same on the GPU: span
// backgrounds, borders and rounded corners, decorations of every style,
// opacity, text shadows, a focused link's outline around each of its boxes
// (it wraps), a right-to-left paragraph and a selection across spans.
@(test)
render_gpu_matches_cpu_spans :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff; color: #1b1d22 }
#root { padding: 10px; gap: 10px; align-items: flex-start; font-size: 15px }
#p { width: 220px; line-height: 1.6 }
.code { font-size: 13px; background: #eef0f4; border: 1px solid #c9ccd3; border-radius: 4px; padding: 0 4px; margin: 0 2px }
.b { font-weight: 700; text-decoration: line-through wavy #d03030 }
.dot { text-decoration: underline dotted #3060d0; opacity: 0.6 }
.dbl { text-decoration: overline double; text-shadow: 1px 2px 2px rgba(0, 0, 0, 0.5) }
.big { font-size: 24px; color: #308040 }
#r { direction: rtl; width: 220px }
.pill { background: #ffe08a; border-radius: 8px; padding: 2px 6px }
`, {280, 260})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.para(id = "p", children = {
			sk.span("Call "), sk.span("render(ui)", class = "code"), sk.span(" with "), sk.span("bold", class = "b"),
			sk.span(" and "), sk.span("dotted", class = "dot"), sk.span(" or "), sk.span("double", class = "dbl"),
			sk.span(" BIG ", class = "big"), sk.link("a link that wraps to the next line", Msg.Inc, id = "l"),
		}),
		sk.para(id = "r", children = {sk.span("one "), sk.span("two", class = "pill"), sk.span(" three")}),
	}))
	sk.update(ui)
	// A selection from the first span into the big one, then the link
	// focused from the keyboard (:focus-visible: the UA outline).
	p := sk.rect(ui, sk.find(ui, "p"))
	sk.pointer_down(ui, {p.x + 2, p.y + 8})
	sk.pointer_move(ui, {p.x + p.w - 10, p.y + 30})
	sk.pointer_up(ui, {p.x + p.w - 10, p.y + 30})
	sk.focus(ui, sk.find(ui, "l"))
	gpu_matches_cpu(t, ui)
}

// The tests' OpenGL is Mesa's oldest that wgpu's GL backend takes (3.3, GLSL
// 3.30), as on a machine whose driver offers no more: a shader that needs a
// later GLSL (half floats, integer mix) or texture bindings in the shader
// (4.20) fails there (render_gpu_opengl_matches_cpu). Mesa reads these when a
// context is made; set before the test threads start, and only where the
// caller has not chosen them. Other drivers ignore them.
@(init)
pin_old_opengl :: proc "contextless" () {
	context = runtime.default_context()
	if _, set := os.lookup_env("MESA_GL_VERSION_OVERRIDE", context.temp_allocator); !set {
		_ = os.set_env("MESA_GL_VERSION_OVERRIDE", "3.3")
		_ = os.set_env("MESA_GLSL_VERSION_OVERRIDE", "330")
	}
	free_all(context.temp_allocator)
}

// The wgpu-native library binds GL textures itself where the GLSL version
// cannot (the flake patches it; the Makefile sets this from
// SKALD_WGPU_GL_BINDINGS). Without it every texture reads unit 0 on GL 3.3
// drivers with compute shaders (Mesa's, NVIDIA's): the frame is white.
@(private = "file")
SKALD_WGPU_GL_BINDINGS :: #config(SKALD_WGPU_GL_BINDINGS, false)

// The OpenGL fallback (gpu_start's last resort, when Vulkan cannot start)
// draws as the CPU does: rounded corners of every radius (half floats
// decoded in the shader), border styles inset from them, shadows, gradients,
// text, a polygon, a filter chain and a backdrop blur whose edges mirror.
@(test)
render_gpu_opengl_matches_cpu :: proc(t: ^testing.T) {
	if !SKALD_WGPU_GL_BINDINGS {
		log.warn("render_gpu_opengl_matches_cpu: this wgpu-native leaves GL texture bindings to shaders that cannot hold them (not the flake's, or a shell entered before the flake patched it); the OpenGL comparison did NOT run")
		return
	}
	ui := new_ui(`
:root { background: #20242c; color: #e8e8e8 }
#root { padding: 8px; gap: 6px; align-items: flex-start }
#card { width: 160px; height: 60px; background: #3a6ea5; border: 3px solid #f0c040; border-radius: 14px 4.5px 24px 0 / 9px 4.5px 30px 0; box-shadow: 0 4px 12px rgba(0, 0, 0, 0.6), inset 0 0 6px 2px rgba(255, 255, 255, 0.5) }
#ghost { width: 60px; height: 26px; background: #ffffff; opacity: 0.4; border-radius: 13px; transform: rotate(-8deg) scale(1.1) }
#label { font-size: 18px }
#sides { width: 120px; height: 44px; border: 5px dashed #f0c040; border-left: 7px double #40f0c0; border-bottom: 6px groove #c0c0c0; border-right: 4px dotted #ff8080; border-radius: 12px 3px 9.5px 20px }
#grad { width: 120px; height: 34px; border-radius: 8px; background: repeating-linear-gradient(30deg, #c33 0 6px, #fff 6px 12px) }
#blur { width: 80px; height: 30px; background: #36c; border-radius: 10px; filter: blur(2px) drop-shadow(2px 2px 3px #000) }
#stripes { width: 200px; height: 50px; background: repeating-linear-gradient(90deg, #202020 0 8px, #f0e0a0 8px 16px) }
#glass { margin: 10px 0 0 140px; width: 60px; height: 30px; border-radius: 6px; backdrop-filter: blur(4px) }
.star { width: 40px; height: 40px; background: #f0c040; clip-path: polygon(50% 0, 61% 35%, 98% 35%, 68% 57%, 79% 91%, 50% 70%, 21% 91%, 32% 57%, 2% 35%, 39% 35%) }
`, {300, 400})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.col(id = "card"),
		sk.col(id = "ghost"),
		sk.text("OpenGL, AVA wavy", id = "label"),
		sk.col(id = "sides"),
		sk.col(id = "grad"),
		sk.col(id = "blur"),
		sk.col(id = "stripes", children = {sk.col(id = "glass")}),
		sk.col(class = "star"),
	}))
	// Not starting is reported as no GPU: no libEGL or GL driver, or a
	// shader this GLSL rejects (its pipelines fail to build; the errors are
	// in the log).
	s := sk.Gpu_Session{gl = true}
	defer sk.end_gpu_session(&s)
	gpu_matches_cpu(t, ui, s = &s)
}

// Pixels darker than mid grey (black text on white).
@(private = "file")
ink :: proc(c: ^raster.Canvas) -> int {
	n := 0
	for p in c.pixels do if p[0] < 128 do n += 1
	return n
}

// Masks the glyph cache frees reset the GPU's atlases (a new mask may take a
// freed one's address): the frames after upload into them again, one write
// per atlas shelf their new masks are in (not one per mask), and draw as the
// CPU does. The text changes size every frame (a transition does), so each
// frame has new masks and the cache is trimmed every few.
@(test)
render_gpu_uploads_again_after_an_atlas_reset :: proc(t: ^testing.T) {
	ui := new_ui("", {1800, 120})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.text("Hamburg", id = "t")}))
	s: sk.Gpu_Session
	defer sk.end_gpu_session(&s)
	epoch := ui.fonts.atlas_epoch
	for k in 0 ..< 24 {
		sk.add_stylesheet(ui, "size.css", fmt.tprintf("#root {{ align-items: start }} #t {{ font-size: %vpx; line-height: 1; color: #000000 }}", 300 + f32(k)))
		stats: sk.Gpu_Stats
		if _, ok := gpu_matches_cpu(t, ui, fmt.tprintf("size %d", k), s = &s, stats = &stats); !ok do return
		// Seven new masks of up to about 250 px a side: one shelf, or two.
		testing.expectf(t, stats.uploads >= 1 && stats.uploads <= 2, "size %d: %d uploads", k, stats.uploads)
	}
	testing.expect(t, ui.fonts.atlas_epoch != epoch, "the glyph cache was trimmed, the atlases reset")
}

// The glyph atlas's texture starts a few rows tall and grows as its shelves
// fill, keeping the masks it has: each frame adds a line of larger text (the
// shelves pass 64 rows, then 128) and recolors every line, so the lines
// before are drawn again from their old slots after the texture grew, and
// the frame equals the same frame drawn on a fresh GPU. Only the new masks
// upload.
@(test)
render_gpu_atlas_grows_keeping_its_masks :: proc(t: ^testing.T) {
	ui := new_ui(`:root { background: #fff } #root { align-items: start } .l { line-height: 1 }`, {700, 500})
	defer sk.destroy(ui)
	s: sk.Gpu_Session
	defer sk.end_gpu_session(&s)
	epoch := ui.fonts.atlas_epoch
	sk.mount(ui, sk.col(id = "root"))
	for k in 0 ..< 6 {
		size := 16 + 16 * k
		sk.add_stylesheet(ui, fmt.tprintf("l%d.css", k), fmt.tprintf(".l%d {{ font-size: %dpx }}", k, size))
		sk.add_stylesheet(ui, "color.css", fmt.tprintf("#root {{ color: #%02x0000 }}", 40 * k))
		sk.add(ui, sk.find(ui, "root"), sk.text(fmt.tprintf("Line %d of growing text", k), class = fmt.tprintf("l l%d", k)))
		stats: sk.Gpu_Stats
		kept, ok := sk.render_gpu(ui, stats = &stats, session = &s)
		if !ok {
			no_gpu(t, "render_gpu_atlas_grows_keeping_its_masks")
			return
		}
		defer raster.destroy_canvas(&kept)
		fresh, _ := sk.render_gpu(ui)
		defer raster.destroy_canvas(&fresh)
		worst, at := max_diff(&fresh, &kept)
		testing.expectf(t, worst == 0, "line %d: pixel (%d,%d) differs by %d: fresh %v, kept %v", k, at % fresh.w, at / fresh.w, worst, fresh.pixels[at], kept.pixels[at])
		// One shelf of new masks (two where it wraps), never the old ones again.
		testing.expectf(t, stats.uploads >= 1 && stats.uploads <= 2, "line %d: %d uploads", k, stats.uploads)
	}
	testing.expect_value(t, ui.fonts.atlas_epoch, epoch)
}

// Glyph masks that do not fit the 2048² atlas are left out of the GPU frame
// (the CPU draws them), the rest of the frame is still drawn and submitted.
// 62 distinct glyphs at 600px (all of them painted: lines of a few
// letters, the last cut by the window, in view across: paint leaves out
// glyphs beside the view) need more than one atlas: the frame must end
// well-formed, with the glyphs that fit drawn. Skipped without an adapter.
@(test)
render_gpu_glyphs_past_the_atlas :: proc(t: ^testing.T) {
	ui := new_ui(`:root { background: #fff; color: #000 } #t { font-size: 600px; line-height: 1 }`, {3000, 2600})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.text("ABCDE FGHIJ KLMNO PQRST UVWXY Zabcd efghi jklmn opqrs tuvwx yz012 34567 89", id = "t")}))
	cpu := sk.render(ui)
	defer raster.destroy_canvas(&cpu)
	testing.expect(t, ui.fonts.glyph_bytes > sk.ATLAS_SIZE * sk.ATLAS_SIZE, "the masks need more than one atlas")
	gpu, ok := sk.render_gpu(ui)
	if !ok {
		no_gpu(t, "render_gpu_glyphs_past_the_atlas")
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

// The CPU/GPU parity check. Draws `ui` on the CPU and on the GPU, and
// expects the two frames within `tolerance` per channel; a failure says
// where, after `what` (else the test's name). The GPU is session `s` when
// given: a test's GPU over several frames, its device started by the first
// one and kept for the later ones, which draw over the frame before only
// where it changed, as a window does (the test ends it with
// `sk.end_gpu_session`); else one for this frame. Returns the GPU's frame
// (temp memory), and false when there is none: no GPU adapter (`no_gpu`
// reports it for the calling test, which returns), or a started GPU that
// drew none (a failure).
@(private)
gpu_matches_cpu :: proc(t: ^testing.T, ui: ^sk.UI, what := "", tolerance := 2, s: ^sk.Gpu_Session = nil, stats: ^sk.Gpu_Stats = nil, loc := #caller_location) -> (gpu: raster.Canvas, ok: bool) {
	name := what if what != "" else loc.procedure
	own: sk.Gpu_Session
	s := s
	if s == nil do s = &own
	defer sk.end_gpu_session(&own)
	started := s.gpu.ready
	gpu, ok = sk.render_gpu(ui, context.temp_allocator, stats = stats, session = s)
	if !ok {
		if started {
			testing.expectf(t, false, "%s: the GPU drew no frame", name, loc = loc)
		} else {
			no_gpu(t, loc.procedure)
		}
		return
	}
	cpu := sk.render(ui, context.temp_allocator)
	if !testing.expectf(t, gpu.w == cpu.w && gpu.h == cpu.h, "%s: the GPU frame is %dx%d, the CPU's %dx%d", name, gpu.w, gpu.h, cpu.w, cpu.h, loc = loc) do return
	worst, at := max_diff(&cpu, &gpu)
	testing.expectf(t, worst <= tolerance, "%s: pixel (%d,%d) differs by %d: cpu %v, gpu %v", name, at % cpu.w, at / cpu.w, worst, cpu.pixels[at], gpu.pixels[at], loc = loc)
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
	gpu_matches_cpu(t, ui, tolerance = 8)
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
	gpu_matches_cpu(t, ui, tolerance = 8)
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

// A shape of more than 128 edges (40 wavy cubic curves, 8 edges each at
// this size) does not fit one atlas row (512 texels, 4 to an edge): it
// spans several, and draws like on the CPU.
@(test)
render_gpu_polygon_with_many_edges_matches_cpu :: proc(t: ^testing.T) {
	path := strings.concatenate({"M0 0 ", strings.repeat("c 0 8 2.5 8 2.5 0 ", 40, context.temp_allocator), "L100 100 L0 100 Z"}, context.temp_allocator)
	css := strings.concatenate({`:root { background: #fff } #s { width: 100px; height: 100px; background: #f00; clip-path: path("`, path, `") }`}, context.temp_allocator)
	ui := new_ui(css, {120, 120})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "s")}))
	cpu := sk.render(ui)
	defer raster.destroy_canvas(&cpu)
	testing.expect_value(t, raster.pixel(&cpu, 50, 50), [4]u8{255, 0, 0, 255})
	gpu, ok := gpu_matches_cpu(t, ui, tolerance = 3)
	if !ok do return
	testing.expect_value(t, raster.pixel(&gpu, 50, 50), [4]u8{255, 0, 0, 255})
}

// A path's curves are flattened by the size they show at: a circle drawn as
// a path of two arcs 200px across, and one 40px across scaled up 5 times,
// stay within an eighth of a px of the circle, so they cover as
// `clip-path: circle()` beside them does (at most 0.125 of a px's
// coverage, plus the two ramps' rounding). A turn of π/16 per line, at any
// size, was 0.5 px off there (about 120 levels). The same on the GPU.
@(test)
render_paths_are_flattened_by_their_size :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
.b { position: absolute; width: 200px; height: 200px; background: #ff0000 }
.s { position: absolute; width: 40px; height: 40px; background: #ff0000; transform: scale(5); transform-origin: 0 0 }
#p { left: 0; top: 0; clip-path: path("M0 100 A100 100 0 0 1 200 100 A100 100 0 0 1 0 100 Z") }
#c { left: 210px; top: 0; clip-path: circle(100px) }
#ps { left: 0; top: 210px; clip-path: path("M0 20 A20 20 0 0 1 40 20 A20 20 0 0 1 0 20 Z") }
#cs { left: 210px; top: 210px; clip-path: circle(20px) }
`, {420, 420})
	defer sk.destroy(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "p", class = "b"), sk.col(id = "c", class = "b"), sk.col(id = "ps", class = "s"), sk.col(id = "cs", class = "s")}))
	cpu := sk.render(ui)
	defer raster.destroy_canvas(&cpu)
	for top in ([]int{0, 210}) {
		worst := 0
		for y in top ..< top + 200 do for x in 0 ..< 200 {
			a, b := raster.pixel(&cpu, x, y), raster.pixel(&cpu, x + 210, y)
			worst = max(worst, abs(int(a[1]) - int(b[1])))
		}
		testing.expectf(t, worst <= 40, "the path at y %d differs from the circle by up to %d", top, worst)
	}
	gpu_matches_cpu(t, ui, tolerance = 3)
}

@(private = "file")
flat_png :: proc(w, h: int, color: [4]u8) -> []byte {
	c := raster.make_canvas(w, h, color, context.temp_allocator)
	data, ok := raster.encode_png(&c, context.temp_allocator)
	assert(ok)
	return data
}

// Layers inside rounded and rotated clipping boxes are cut to the shape on
// the GPU as on the CPU (a faded child, a relative one, a nested rounded
// clip, a turned box with a layer in it).
@(test)
render_gpu_layers_in_shaped_clips_match_cpu :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #101820 }
#root { width: 300px; height: 200px }
.card { position: absolute; top: 10px; width: 80px; height: 80px; border-radius: 40px; overflow: hidden; border: 4px solid #f0c040 }
.fill { width: 80px; height: 80px; background: linear-gradient(135deg, #ffffff, #3a6ea5) }
#a { left: 10px } #a .fill { opacity: 0.9 }
#b { left: 110px } #b .fill { position: relative; z-index: 1 }
#c { left: 210px; border-radius: 30px } #c .fill { position: relative; border-radius: 20px }
#outer { position: absolute; left: 10px; top: 110px; width: 80px; height: 80px; border-radius: 40px; overflow: hidden; background: #800000 }
#inner { margin: 8px; width: 64px; height: 64px; border-radius: 32px; overflow: hidden }
#inner .fill { width: 64px; height: 64px; opacity: 0.99 }
#turn { position: absolute; left: 130px; top: 110px; width: 70px; height: 70px; overflow: hidden; transform: rotate(30deg); border-radius: 10px }
#turn .fill { position: relative; width: 70px; height: 70px }
`, {300, 200})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.col(class = "card", id = "a", children = {sk.col(class = "fill")}),
		sk.col(class = "card", id = "b", children = {sk.col(class = "fill")}),
		sk.col(class = "card", id = "c", children = {sk.col(class = "fill")}),
		sk.col(id = "outer", children = {sk.col(id = "inner", children = {sk.col(class = "fill")})}),
		sk.col(id = "turn", children = {sk.col(class = "fill")}),
	}))
	// The card's corner (inside its square, outside its circle) is the
	// window background, not the fill, on both.
	cpu := sk.render(ui)
	defer raster.destroy_canvas(&cpu)
	testing.expect_value(t, raster.pixel(&cpu, 16, 16).rgb, [3]u8{0x10, 0x18, 0x20})
	gpu_matches_cpu(t, ui, tolerance = 3)
}

// Nested rounded and rotated clips cut by all their shapes (CSS: each
// clipping ancestor clips its descendants), not by the innermost alone:
// a box with small radii inside a circle shows nothing outside the circle
// (its corner, inside its own small radius, was red), nor does a
// positioned layer in it (painted in the root's stacking context, through
// its clip chain); a turned box inside a rounded one, and a positioned
// layer inside both, are cut by both; a clip-path inside a rounded clip
// inside a clip-path too. The pointer goes through where they cut. The
// same on the GPU.
@(test)
render_nested_shaped_clips_intersect :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
.clip { position: absolute; overflow: hidden }
.fill { width: 100px; height: 100px; background: #ff0000 }
#circle { left: 10px; top: 10px; width: 100px; height: 100px; border-radius: 50px }
#square { width: 100px; height: 100px; border-radius: 10px; overflow: hidden; position: relative }
#dot { position: absolute; left: 0; top: 50px; width: 100px; height: 50px; background: #00ff00 }
#card { left: 130px; top: 10px; width: 100px; height: 100px; border-radius: 30px }
#turn { margin: -20px; width: 140px; height: 140px; transform: rotate(10deg); position: relative; overflow: hidden }
#layer { position: absolute; left: -20px; top: -20px; width: 140px; height: 140px; background: #0000ff }
#path { left: 10px; top: 130px; width: 100px; height: 100px; clip-path: circle(50px) }
#inside { width: 100px; height: 100px; border-radius: 0 40px 0 40px; overflow: hidden }
#inside .fill { clip-path: inset(10px round 20px) }
`, {250, 250})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.col(id = "circle", class = "clip", children = {sk.col(id = "square", children = {sk.col(id = "red", class = "fill"), sk.col(id = "dot")})}),
		sk.col(id = "card", class = "clip", children = {sk.col(id = "turn", children = {sk.col(class = "fill"), sk.col(id = "layer")})}),
		sk.col(id = "path", class = "clip", children = {sk.col(id = "inside", children = {sk.col(class = "fill")})}),
	}))
	cpu := sk.render(ui)
	defer raster.destroy_canvas(&cpu)
	white :: [4]u8{255, 255, 255, 255}
	// Inside the square's small corner radius, outside the circle.
	testing.expect_value(t, raster.pixel(&cpu, 10 + 8, 10 + 8), white)
	testing.expect_value(t, raster.pixel(&cpu, 10 + 8, 10 + 92), white) // the layer
	testing.expect_value(t, raster.pixel(&cpu, 10 + 50, 10 + 40), RED)
	testing.expect_value(t, raster.pixel(&cpu, 10 + 50, 10 + 60), [4]u8{0, 255, 0, 255})
	// The card's rounded corner cuts the turned box and the layer in it.
	testing.expect_value(t, raster.pixel(&cpu, 130 + 3, 10 + 3), white)
	testing.expect_value(t, raster.pixel(&cpu, 130 + 50, 10 + 50).a, 255)
	// Outside the circle clip-path, inside the inner one's inset.
	testing.expect_value(t, raster.pixel(&cpu, 10 + 85, 130 + 85), white)
	testing.expect_value(t, raster.pixel(&cpu, 10 + 50, 130 + 50), RED)
	hit, _ := sk.node_at(ui, {130 + 3, 10 + 3})
	testing.expect(t, hit != sk.find(ui, "layer"), "the layer is not hit outside the card's rounded corner")
	hit, _ = sk.node_at(ui, {130 + 50, 10 + 50})
	testing.expect_value(t, hit, sk.find(ui, "layer"))
	hit, _ = sk.node_at(ui, {10 + 8, 10 + 8})
	testing.expect(t, hit != sk.find(ui, "red"), "the red box is not hit outside the circle")
	hit, _ = sk.node_at(ui, {10 + 8, 10 + 92})
	testing.expect(t, hit != sk.find(ui, "dot"), "the layer is not hit outside the circle")
	hit, _ = sk.node_at(ui, {10 + 50, 10 + 60})
	testing.expect_value(t, hit, sk.find(ui, "dot"))
	gpu_matches_cpu(t, ui, tolerance = 3)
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
	gpu, ok := gpu_matches_cpu(t, ui, tolerance = 3)
	if !ok do return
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

// A w x h PNG that changes along both axes (red with x, blue with y).
@(private = "file")
ramp_png :: proc(w, h: int) -> []byte {
	c := raster.make_canvas(w, h, {0, 0, 0, 255}, context.temp_allocator)
	for y in 0 ..< h do for x in 0 ..< w do c.pixels[y * w + x] = {u8(x * 255 / w), 40, u8(y * 255 / h), 255}
	data, ok := raster.encode_png(&c, context.temp_allocator)
	assert(ok)
	return data
}

// Two images of 1100² together do not fit the 2048² image atlas, though CSS
// shows them as 100px thumbnails: the second used to vanish and both atlases
// were reset and uploaded again every frame. Each image too large for the
// atlas gets a texture of its own, drawn in paint order between the atlas's
// own images and boxes, the same as the CPU; the frame drawn again uploads
// nothing.
@(test)
render_gpu_large_images_match_cpu_and_stay_uploaded :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #fff }
#root { flex-direction: row; padding: 4px; gap: 4px; align-items: flex-start }
.i { width: 100px; height: 100px }
#small { width: 24px; height: 24px; margin-left: -30px; margin-top: 10px }
#p1 { margin-left: -10px; opacity: 0.8 }
#box { width: 30px; height: 60px; background: #0a0; margin-left: -50px; margin-top: 20px }
`, {400, 120})
	defer sk.destroy(ui)
	testing.expect_value(t, sk.add_image(ui, "p0", ramp_png(1100, 1100)), "")
	testing.expect_value(t, sk.add_image(ui, "p1", flat_png(1100, 1100, {0, 200, 0, 255})), "")
	testing.expect_value(t, sk.add_image(ui, "small", ramp_png(12, 12)), "")
	sk.mount(ui, sk.col(id = "root", children = {
		sk.image("p0", id = "p0", class = "i"),
		sk.image("small", id = "small"),
		sk.image("p1", id = "p1", class = "i"),
		sk.col(id = "box"),
	}))
	stats: sk.Gpu_Stats
	gpu, ok := gpu_matches_cpu(t, ui, tolerance = 3, stats = &stats)
	if !ok do return
	// A pixel of the second image (flat green at 80%, under nothing else).
	testing.expect(t, gpu.pixels[60 * gpu.w + 190][1] > 150 && gpu.pixels[60 * gpu.w + 190][0] > 40, "the second large image is drawn")
	testing.expect_value(t, stats.uploads, 3) // the two large images, and the small one in the atlas

	again := sk.Gpu_Stats{}
	repeat, ok2 := sk.render_gpu(ui, frames = 3, stats = &again)
	testing.expect(t, ok2)
	defer raster.destroy_canvas(&repeat)
	testing.expect_value(t, again.uploads, 0)
	testing.expect_value(t, again.bytes, 0)
	worst, _ := max_diff(&gpu, &repeat)
	testing.expect_value(t, worst, 0)
}

// A w x h checkerboard of 1px squares, black and white, opaque, as
// add_rgba_image's straight-alpha bytes.
@(private = "file")
checker_rgba :: proc(w, h: int) -> []u8 {
	out := make([]u8, w * h * 4, context.temp_allocator)
	for y in 0 ..< h do for x in 0 ..< w {
		v := u8(255 if (x + y) % 2 == 0 else 0)
		copy(out[4 * (y * w + x):][:4], []u8{v, v, v, 255})
	}
	return out
}

// A w x h ramp (red with x, blue with y), translucent toward the bottom
// right, as add_rgba_image's straight-alpha bytes.
@(private = "file")
ramp_rgba :: proc(w, h: int) -> []u8 {
	out := make([]u8, w * h * 4, context.temp_allocator)
	for y in 0 ..< h do for x in 0 ..< w do copy(out[4 * (y * w + x):][:4], []u8{u8(x * 255 / w), 40, u8(y * 255 / h), u8(255 - (x + y) * 120 / (w + h))})
	return out
}

// An image drawn smaller than its size is the mean of the image px each
// window px covers, as a browser downscales: a checkerboard of 1px squares
// at a third and at a seventh of its size is an even grey (127.5), where
// sampling the image alone, between 4 px around a point, gave black and
// white stripes. Drawn at its size or larger it takes no mip chain.
@(test)
render_images_drawn_smaller_average_their_pixels :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ff0000 }
#root { flex-direction: row; gap: 4px; padding: 4px; align-items: flex-start }
#third { width: 21px; height: 21px }
#seventh { width: 9px; height: 9px }
#big { width: 126px; height: 126px }
`, {300, 160})
	defer sk.destroy(ui)
	testing.expect_value(t, sk.add_rgba_image(ui, "chk", 63, 63, checker_rgba(63, 63)), "")
	testing.expect_value(t, sk.add_rgba_image(ui, "same", 63, 63, checker_rgba(63, 63)), "")
	sk.mount(ui, sk.col(id = "root", children = {
		sk.image("chk", id = "third"),
		sk.image("chk", id = "seventh"),
		sk.image("same", id = "natural"),
		sk.image("same", id = "big"),
	}))
	canvas := sk.render(ui)
	defer raster.destroy_canvas(&canvas)
	for id in ([]string{"third", "seventh"}) {
		r := sk.rect(ui, sk.find(ui, id))
		// Inside its edges (the chain's odd last column and row cover one
		// image px less there).
		for y in int(r.y) + 2 ..< int(r.y + r.h) - 2 do for x in int(r.x) + 2 ..< int(r.x + r.w) - 2 {
			p := raster.pixel(&canvas, x, y)
			ok := p[3] == 255 && p[0] == p[1] && p[1] == p[2] && abs(int(p[0]) - 128) <= 2
			if !testing.expectf(t, ok, "%s: px %d,%d is %v, not grey", id, x, y, p) do return
		}
	}
	testing.expect(t, ui.images["chk"].mips != nil)
	testing.expect(t, ui.images["same"].mips == nil, "an image drawn at its size or larger makes no mip chain")
}

// The GPU samples the same mip levels as the CPU and mixes them alike:
// images at a third and a seventh of their size, in the image atlas and in
// textures of their own (over 256 px), turned, translucent, a part of one
// (border-image slices) and a background pattern of small tiles.
@(test)
render_gpu_images_drawn_smaller_match_cpu :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
#root { flex-direction: row; flex-wrap: wrap; gap: 6px; padding: 5px; align-items: flex-start }
#a { width: 21px; height: 21px }
#b { width: 9px; height: 9px }
#c { width: 100px; height: 43px }
#d { width: 43px; height: 18.4px; transform: rotate(25deg) }
#e { width: 33px; height: 33px; transform: scale(0.4, 0.9) }
#f { width: 90px; height: 40px; background: url(chk) 0 0 / 9px 9px }
#g { width: 60px; height: 60px; border: 14px solid; border-image: url(ramp) 90 / 14px round }
#h { width: 64px; height: 64px; opacity: 0.7; border-radius: 12px }
`, {340, 240})
	defer sk.destroy(ui)
	testing.expect_value(t, sk.add_rgba_image(ui, "chk", 63, 63, checker_rgba(63, 63)), "")
	testing.expect_value(t, sk.add_rgba_image(ui, "ramp", 300, 129, ramp_rgba(300, 129)), "")
	testing.expect_value(t, sk.add_rgba_image(ui, "small", 200, 200, ramp_rgba(200, 200)), "")
	sk.mount(ui, sk.col(id = "root", children = {
		sk.image("chk", id = "a"),
		sk.image("chk", id = "b"),
		sk.image("ramp", id = "c"),
		sk.image("ramp", id = "d"),
		sk.image("small", id = "e"),
		sk.col(id = "f"),
		sk.col(id = "g"),
		sk.image("small", id = "h"),
	}))
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	gpu_matches_cpu(t, ui, tolerance = 3)
}

// An image changed in place (update_rgba_image) goes to the GPU as what
// changed alone: the rect into its atlas slot, into its texture of its own,
// and (drawn smaller) into its mip chain beside it, each level's part; the
// frame is the CPU's. More changes between two frames than an image keeps
// a record of (8) still all arrive, and a frame with none uploads nothing.
@(test)
render_gpu_images_updated_in_place_upload_what_changed :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
#root { flex-direction: row; gap: 4px; padding: 4px; align-items: flex-start }
#b { width: 100px; height: 100px }
#c { width: 40px; height: 40px }
`, {400, 220})
	defer sk.destroy(ui)
	testing.expect_value(t, sk.add_rgba_image(ui, "a", 200, 200, ramp_rgba(200, 200)), "")
	testing.expect_value(t, sk.add_rgba_image(ui, "b", 300, 300, ramp_rgba(300, 300)), "")
	testing.expect_value(t, sk.add_rgba_image(ui, "c", 120, 120, checker_rgba(120, 120)), "")
	sk.mount(ui, sk.col(id = "root", children = {sk.image("a", id = "a"), sk.image("b", id = "b"), sk.image("c", id = "c")}))
	s: sk.Gpu_Session
	defer sk.end_gpu_session(&s)
	if _, ok := gpu_matches_cpu(t, ui, "first", s = &s); !ok do return
	square := make([]u8, 4 * 4 * 4, context.temp_allocator)
	for k in 0 ..< 16 do copy(square[4 * k:][:4], []u8{30, 200, 90, 255})
	for name in ([]string{"a", "b", "c"}) do testing.expect_value(t, sk.update_rgba_image(ui, name, 10, 10, 4, 4, square), "")
	stats: sk.Gpu_Stats
	if _, ok := gpu_matches_cpu(t, ui, "a square each", s = &s, stats = &stats); !ok do return
	// 3 × 64 bytes, and the mip chains' parts (up to 4 px a level).
	testing.expectf(t, stats.bytes >= 3 * 64 && stats.bytes <= 3 * 64 + 2 * 10 * 4 * 4, "%d bytes uploaded", stats.bytes)
	for k in 0 ..< 10 do testing.expect_value(t, sk.update_rgba_image(ui, "c", 7 * k, 5 + 9 * k, 4, 4, square), "")
	stats = {}
	if _, ok := gpu_matches_cpu(t, ui, "ten squares", s = &s, stats = &stats); !ok do return
	testing.expectf(t, stats.bytes > 0 && stats.bytes < 120 * 120 * 4, "%d bytes uploaded", stats.bytes)
	stats = {}
	if _, ok := gpu_matches_cpu(t, ui, "unchanged", s = &s, stats = &stats); !ok do return
	testing.expect_value(t, stats.bytes, 0)
}

// Each nesting depth of groups has a texture. It covers what the groups at
// that depth draw, not the window: 120 nested opacity groups of about 30px in
// a 1200² window kept 120 full-window textures (690 MB), and the same drawing
// is within a few MB now, and the same as the CPU's.
@(test)
render_gpu_deep_groups_take_memory_by_their_size :: proc(t: ^testing.T) {
	ui := new_ui(`:root { background: #fff } .n { opacity: 0.99; width: 30px; height: 20px; padding: 0px; background: #f00 } .x { width: 10px; height: 10px; background: #f00 }`, {1200, 1200})
	defer sk.destroy(ui)
	d := sk.col(class = "x")
	for _ in 0 ..< 120 {
		ch := make([]sk.Desc, 2, context.temp_allocator)
		ch[0] = d
		ch[1] = sk.col(class = "x")
		d = sk.col(class = "n", children = ch)
	}
	sk.mount(ui, d)
	stats: sk.Gpu_Stats
	gpu, ok := gpu_matches_cpu(t, ui, tolerance = 3, stats = &stats)
	if !ok do return
	// A texture per depth (and a few idle ones), each a step or two of 128px,
	// never the window's 5.7 MB.
	testing.expectf(t, stats.layer_bytes > 0 && stats.layer_bytes < 16 * 1024 * 1024, "group textures take %d bytes", stats.layer_bytes)
	// Red all through the stack, white around it.
	testing.expect(t, gpu.pixels[5 * gpu.w + 5][0] > 240 && gpu.pixels[5 * gpu.w + 5][1] < 30)
	testing.expect_value(t, gpu.pixels[100 * gpu.w + 600], [4]u8{255, 255, 255, 255})
}

// A group's texture covers only the part of the window its content draws in,
// from its own corner: opacity, blend modes, filters (blur, drop-shadow),
// backdrop-filter and a clip-path (a masked group), nested, away from the
// window's corner and partly out of the window, all as the CPU draws them.
@(test)
render_gpu_group_textures_cover_their_content :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #fff }
#root { padding: 24px 10px; gap: 8px; align-items: flex-start }
.g { opacity: 0.5; width: 80px; height: 40px }
.a { width: 60px; height: 30px; background: #f00 }
.b { width: 60px; height: 30px; background: #00f; margin-top: -15px; margin-left: 15px }
#m { mix-blend-mode: multiply; width: 60px; height: 30px; background: #0f0; margin-top: -20px }
#f { filter: blur(3px); width: 60px; height: 30px; background: #808 }
#ds { filter: drop-shadow(5px 4px 3px #000); width: 40px; height: 24px; background: #fa0 }
#bd { backdrop-filter: blur(4px); width: 60px; height: 40px; margin-top: -30px; background: rgba(255, 255, 255, 0.3) }
#cp { clip-path: circle(22px); width: 44px; height: 44px; background: #0aa }
#off { opacity: 0.6; width: 70px; height: 20px; background: #f80; margin-left: -30px }
#nest { opacity: 0.9; width: 70px; height: 50px; background: #ccc; margin-left: 60px }
#nest > div { opacity: 0.5; width: 40px; height: 30px; background: #05f; margin: 5px 40px 0 -20px }
`, {260, 560})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.col(class = "g", children = {sk.col(class = "a"), sk.col(class = "b")}),
		sk.col(id = "m"),
		sk.col(id = "f"),
		sk.col(id = "ds"),
		sk.col(id = "bd"),
		sk.col(id = "cp"),
		sk.col(id = "off"),
		sk.col(id = "nest", children = {sk.col()}),
	}))
	gpu_matches_cpu(t, ui, tolerance = 4)
}

// Every border style, its four sides in translucent colors of their own over
// a backdrop that varies, square and with radii, thick and thin (uneven
// sides), and the styles mixed on one box: the same on both renderers.
@(test)
render_gpu_border_styles_with_alpha_match_cpu :: proc(t: ^testing.T) {
	STYLES :: [?]string{"solid", "dashed", "dotted", "double", "groove", "ridge", "inset", "outset", "solid dashed dotted double", "groove ridge inset outset"}
	css := strings.builder_make(context.temp_allocator)
	strings.write_string(&css, `
:root { background: linear-gradient(90deg, #202020, #e8e8e8) }
#root { flex-direction: row; flex-wrap: wrap; padding: 5px; gap: 6px; align-items: flex-start }
.b { width: 34px; height: 24px; border-width: 7px; background: rgba(255, 255, 255, 0.25); border-color: rgba(220, 30, 30, 0.6) rgba(30, 170, 60, 0.5) rgba(40, 70, 230, 0.75) rgba(250, 190, 20, 0.4) }
.r { border-radius: 14px 3px 18px 9px }
.thin { border-width: 3px 2px 4px 1px; border-radius: 6px 0 10px 4px }
`)
	kids := make([dynamic]sk.Desc, context.temp_allocator)
	for style, k in STYLES {
		fmt.sbprintf(&css, ".s%d {{ border-style: %s }}\n", k, style)
		for variant in ([]string{"", " r", " thin"}) do append(&kids, sk.col(class = fmt.tprintf("b s%d%s", k, variant)))
	}
	ui := new_ui(strings.to_string(css), {360, 130})
	defer sk.destroy(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	sk.mount(ui, sk.col(id = "root", children = kids[:]))
	gpu_matches_cpu(t, ui)
}

// Every mix-blend-mode, a translucent gradient box with text in it blended
// over a backdrop of its own (a gradient across hues and lightness).
@(test)
render_gpu_blend_modes_match_cpu :: proc(t: ^testing.T) {
	MODES :: [?]string {
		"normal", "multiply", "screen", "overlay", "darken", "lighten", "color-dodge", "color-burn", "hard-light",
		"soft-light", "difference", "exclusion", "hue", "saturation", "color", "luminosity", "plus-lighter",
	}
	css := strings.builder_make(context.temp_allocator)
	strings.write_string(&css, `
:root { background: #ffffff }
#root { flex-direction: row; flex-wrap: wrap; padding: 4px; gap: 4px; align-items: flex-start }
.cell { width: 64px; height: 44px; background: linear-gradient(90deg, #0a1428, #d03020 30%, #f0d040 55%, #30c0a0 80%, #f8f8f8) }
.m { margin: 6px; width: 50px; height: 32px; border-radius: 8px; color: #ffffff; font-size: 14px; background: linear-gradient(rgba(255, 40, 120, 0.85), rgba(40, 255, 90, 0.6) 50%, rgba(30, 60, 220, 0.9)) }
`)
	kids := make([]sk.Desc, len(MODES), context.temp_allocator)
	for mode, k in MODES {
		fmt.sbprintf(&css, "#m%d {{ mix-blend-mode: %s }}\n", k, mode)
		kids[k] = sk.col(class = "cell", children = {sk.col(id = fmt.tprintf("m%d", k), class = "m", children = {sk.text("Ag")})})
	}
	ui := new_ui(strings.to_string(css), {350, 200})
	defer sk.destroy(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	sk.mount(ui, sk.col(id = "root", children = kids))
	gpu_matches_cpu(t, ui)
}

// Repeating gradients where each period ends and the next begins: periods
// of fractional px at angles, a soft one whose seam is a hard step from its
// last color to its first, radial (circle, ellipse, off center) and conic
// ones (a period that does not divide the turn: its last repeat is cut).
@(test)
render_gpu_repeating_gradient_seams_match_cpu :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
#root { flex-direction: row; flex-wrap: wrap; padding: 4px; gap: 4px; align-items: flex-start }
.g { width: 70px; height: 46px }
#l0 { background: repeating-linear-gradient(90deg, #e33 0 3.37px, #33e 3.37px 7.43px) }
#l1 { background: repeating-linear-gradient(30deg, #e33, #33e 6.7px) }
#l2 { background: repeating-linear-gradient(135deg, #e33 2px, #fd3 5.5px, #33e 9.1px) }
#l3 { background: repeating-linear-gradient(-17deg, rgba(220, 30, 30, 0.2), #36c 4.4px, rgba(220, 30, 30, 0.2) 8.8px) }
#r0 { background: repeating-radial-gradient(circle at 30% 40%, #e33 0 2.6px, #33e 2.6px 5.9px) }
#r1 { background: repeating-radial-gradient(ellipse at 70% 20%, #e33, #fd3 4.2px, #33e 7.7px) }
#r2 { background: repeating-radial-gradient(closest-side circle at 10px 10px, #33e 1px, #e33 3.5px) }
#c0 { background: repeating-conic-gradient(from 13deg at 40% 60%, #e33 0 7%, #33e 7% 13%) }
#c1 { background: repeating-conic-gradient(at 50% 50%, #e33, #fd3 11%, #33e 17%) }
#c2 { border-radius: 23px; background: repeating-conic-gradient(from 90deg at 30px 20px, rgba(30, 60, 220, 0.3) 0 9deg, #e33 9deg 25deg) }
`, {310, 160})
	defer sk.destroy(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	ids := []string{"l0", "l1", "l2", "l3", "r0", "r1", "r2", "c0", "c1", "c2"}
	kids := make([]sk.Desc, len(ids), context.temp_allocator)
	for &kid, k in kids do kid = sk.col(id = ids[k], class = "g")
	sk.mount(ui, sk.col(id = "root", children = kids))
	gpu_matches_cpu(t, ui)
}

// A frame the window could not present (an outdated or lost surface) is not
// on the screen: the wait for events must be short then, or it stays blank
// until the next input. When the screen shows the frame the wait is not cut.
@(test)
present_failure_retries_soon :: proc(t: ^testing.T) {
	ui := new_ui(`#a { width: 10px; height: 10px; background: #f00 }`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "a"))
	sk.update(ui)
	w := &ui.window
	w.presented_frame, w.needs_redraw = ui.frame, false
	testing.expect_value(t, sk.present_retry_ms(ui), -1)
	w.presented_frame = ui.frame - 1 // the present of this frame failed
	testing.expect_value(t, sk.present_retry_ms(ui), sk.PRESENT_RETRY_MS)
	w.presented_frame, w.needs_redraw = ui.frame, true // exposed or resized, not drawn yet
	testing.expect_value(t, sk.present_retry_ms(ui), sk.PRESENT_RETRY_MS)
}

// Edges under a transform ramp over one window px across themselves,
// whatever the scale on each axis or the skew (raster.Ramp): a box scaled
// 4x wide and 4x flat (its determinant 1) with edges a quarter px into a
// pixel, and a box skewed 45deg, whose slanted edge's ramp runs across
// its normal (half a px from the edge along a row is 0.354 px across).
// Black on white: a pixel is 255 times what it leaves uncovered.
@(test)
transformed_edges_ramp_over_one_px :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
.b { position: absolute; width: 40px; height: 40px; background: #000000; transform-origin: 0 0 }
#wide { left: 20px; top: 20px; transform: translate(0.25px, 0.25px) scale(4, 0.25) }
#skew { left: 40px; top: 60px; transform: translate(0.5px, 0) skewX(45deg) }
`, {220, 120})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "wide", class = "b"), sk.col(id = "skew", class = "b")}))
	c := sk.render(ui, context.temp_allocator)
	Probe :: struct {
		at:   [2]int,
		want: u8,
	}
	// Covered c: 255 (1 - c), c = clamp(0.5 - d) for d px from the edge.
	probes := []Probe {
		{{19, 25}, 255}, // the left edge (x 20.25): 1.25 px out
		{{20, 25}, 64}, //  0.25 px in: 0.75 covered
		{{21, 25}, 0},
		{{100, 19}, 255}, // the top edge (y 20.25)
		{{100, 20}, 64},
		{{100, 21}, 0},
		// The skewed box's left edge runs through (40.5 + (y - 60), y): at
		// row 80's centers through x 61; px 60's center is half a px out
		// along the row, px 61's half a px in.
		{{60, 80}, 218},
		{{61, 80}, 37},
		{{59, 80}, 255},
		{{62, 80}, 0},
	}
	for p in probes {
		got := raster.pixel(&c, p.at.x, p.at.y).r
		testing.expectf(t, abs(int(got) - int(p.want)) <= 1, "px %v: %d, want %d", p.at, got, p.want)
	}
	gpu_matches_cpu(t, ui)
}

// Text under a transform is rasterized through it (get_device_glyph): as
// sharp as text that size. 20px text scaled 2x has about as many partly
// covered px as 40px text (resampling the 20px masks doubled them), and
// the same ink; rotated, skewed, flattened and vertical text draw the same
// on the GPU.
@(test)
transformed_text_is_rasterized_through_its_transform :: proc(t: ^testing.T) {
	TEXT :: "Hamburgefonstiv 0123"
	edge_and_ink :: proc(css: string) -> (edge, ink: int) {
		ui := new_ui(fmt.tprintf(":root {{ background: #ffffff; color: #000000 }} #root {{ padding: 10px; align-items: flex-start }} %s", css), {520, 120})
		defer sk.destroy(ui)
		sk.mount(ui, sk.col(id = "root", children = {sk.text(TEXT, id = "t")}))
		c := sk.render(ui, context.temp_allocator)
		for p in c.pixels {
			v := 255 - int(p.r)
			ink += v
			if v > 25 && v < 230 do edge += 1
		}
		return
	}
	big_edge, big_ink := edge_and_ink("#t { font-size: 40px }")
	edge, ink := edge_and_ink("#t { font-size: 20px; transform-origin: 0 0; transform: scale(2) }")
	testing.expectf(t, abs(edge - big_edge) * 100 <= 15 * big_edge, "scaled text has %d partly covered px, 40px text %d", edge, big_edge)
	testing.expectf(t, abs(ink - big_ink) * 100 <= 3 * big_ink, "scaled text has %d ink, 40px text %d", ink, big_ink)

	ui := new_ui(`
:root { background: #ffffff; color: #1b1d22 }
#root { padding: 30px; gap: 30px; align-items: flex-start }
#rot { font-size: 15px; transform: rotate(17deg) }
#skew { font-size: 13px; transform: skewX(-20deg) scale(1.3) }
#flat { font-size: 24px; transform: scale(1.5, 0.4); text-shadow: 2px 2px 0 #c33, 1px 1px 3px #36c }
#vert { font-size: 14px; writing-mode: vertical-rl; height: 120px; transform: rotate(-8deg) scale(1.2) }
#move { font-size: 14px; transform: translate(0.3px, 0.6px) }
`, {420, 360})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.text("Rotated text, AVA 0123", id = "rot"),
		sk.text("Skewed and scaled text", id = "skew"),
		sk.text("Flattened, shadowed", id = "flat"),
		sk.text("縦書き vertical", id = "vert"),
		sk.text("Moved by a fraction", id = "move"),
	}))
	gpu_matches_cpu(t, ui)
}

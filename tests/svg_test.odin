package gler_tests

import "core:fmt"
import "core:image/png"
import "core:math"
import "core:math/rand"
import "core:strings"
import "core:testing"
import "core:time"
import "../gler"
import svg "../gler/formats/svg"
import raster "../gler/raster"

// SVG images (gler/formats/svg): drawn against Chromium's drawings of the
// same files at the same sizes, geometry checked exactly, the image node's
// sizing and currentColor, the rasters kept per size, damaged and hostile
// files, and the outline coverage strokes and overlapping paths are filled
// by (raster.region_mask).
//
// The fixtures in tests/data/svg: icons in the styles of Feather (strokes,
// round caps and joins) and Material (filled paths with arcs, even-odd),
// shapes, strokes, gradients and structure (use, symbol, nested svg,
// transforms, group opacity); NAME-WxH.png is headless Chromium's drawing
// of NAME.svg as a W × H <img> (tools/svg_refs.sh).

@(private = "file")
DATA :: "data/svg/"

@(private = "file")
BLACK :: [4]u8{0, 0, 0, 255}

// Draws `src` at w × h, black as its currentColor (Chromium's in an <img>).
@(private = "file")
draw :: proc(t: ^testing.T, src: string, w, h: int, color := BLACK, loc := #caller_location) -> (px: [][4]u8, uses_color: bool) {
	err: string
	px, uses_color, err = svg.render(transmute([]u8)src, w, h, color, context.temp_allocator)
	testing.expectf(t, err == "", "%s", err, loc = loc)
	return
}

// The cases compared with Chromium. Both draw with anti-aliasing, not the
// same: Chromium (Skia) covers each pixel by the area inside, Gler by a
// one-px ramp across the outline (raster.region_mask, as Gler's own
// shapes). Along an edge they agree within about 18/255 per channel (at
// 45°, where the area of a half-plane in a px differs most from the ramp),
// a curve's stroke dashes fall within a fraction of a px of Chromium's
// (each measures the curve's length on its own flattening), and where a
// feature is thinner than a px (a miter's spike, a hairline, a dash's end)
// the ramp gives it up to half a px's coverage where its area is near none:
// up to 128 off there, at few pixels. So each case's mean (of each pixel's
// largest channel difference, premultiplied) is at most MEAN_ERROR, no
// pixel is off by more than MAX_ERROR, and at most FAR_SHARE of the
// pixels are off by more than 32.
@(private = "file")
MEAN_ERROR :: 4.0
@(private = "file")
MAX_ERROR :: 136
@(private = "file")
FAR_SHARE :: 0.03

@(private = "file")
Chromium_Case :: struct {
	name:      string,
	svg, ref:  string,
	w, h:      int,
}

@(private = "file")
CASES := [?]Chromium_Case {
	{"feather", #load(DATA + "feather.svg", string), #load(DATA + "feather-24x24.png", string), 24, 24},
	{"feather, letterboxed", #load(DATA + "feather.svg", string), #load(DATA + "feather-48x32.png", string), 48, 32},
	{"material", #load(DATA + "material.svg", string), #load(DATA + "material-24x24.png", string), 24, 24},
	{"material, scaled", #load(DATA + "material.svg", string), #load(DATA + "material-64x64.png", string), 64, 64},
	{"settings", #load(DATA + "settings.svg", string), #load(DATA + "settings-96x96.png", string), 96, 96},
	{"shapes", #load(DATA + "shapes.svg", string), #load(DATA + "shapes-96x64.png", string), 96, 64},
	{"strokes", #load(DATA + "strokes.svg", string), #load(DATA + "strokes-96x96.png", string), 96, 96},
	{"gradients", #load(DATA + "gradients.svg", string), #load(DATA + "gradients-96x96.png", string), 96, 96},
	{"structure", #load(DATA + "structure.svg", string), #load(DATA + "structure-96x96.png", string), 96, 96},
}

@(test)
svg_matches_chromium :: proc(t: ^testing.T) {
	for c in CASES {
		px, _ := draw(t, c.svg, c.w, c.h)
		ref, err := png.load_from_bytes(transmute([]u8)c.ref, {.alpha_add_if_missing}, context.temp_allocator)
		if !testing.expectf(t, err == nil && ref.width == c.w && ref.height == c.h && ref.depth == 8, "%s: reference %v", c.name, err) do continue
		sum: f64
		worst, at, far := 0, 0, 0
		for p, k in px {
			q := ref.pixels[4 * k:][:4]
			e := 0
			for ch in 0 ..< 4 {
				want := int(q[3]) if ch == 3 else (int(q[ch]) * int(q[3]) + 127) / 255
				e = max(e, abs(int(p[ch]) - want))
			}
			sum += f64(e)
			if e > worst do worst, at = e, k
			if e > 32 do far += 1
		}
		mean := sum / f64(len(px))
		testing.expectf(t, mean <= MEAN_ERROR, "%s: mean error %.2f", c.name, mean)
		testing.expectf(t, worst <= MAX_ERROR, "%s: pixel (%d,%d) off by %d", c.name, at % c.w, at / c.w, worst)
		testing.expectf(t, f64(far) <= FAR_SHARE * f64(len(px)), "%s: %d pixels off by more than 32", c.name, far)
	}
}

// Exact geometry: a viewBox mapped by preserveAspectRatio (meet, slice,
// none), shapes on whole pixels fully covered and their outside empty.
@(test)
svg_view_box :: proc(t: ^testing.T) {
	// A 10 × 10 viewBox holding a full red square, drawn at 20 × 10.
	doc :: `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10" preserveAspectRatio="%s"><rect width="10" height="10" fill="red"/></svg>`
	RED :: [4]u8{255, 0, 0, 255}
	px, _ := draw(t, fmt.tprintf(doc, "xMidYMid meet"), 20, 10)
	for x in 0 ..< 20 do testing.expectf(t, px[5 * 20 + x] == (RED if x >= 5 && x < 15 else [4]u8{}), "meet: x %d is %v", x, px[5 * 20 + x])
	px, _ = draw(t, fmt.tprintf(doc, "xMinYMin meet"), 20, 10)
	for x in 0 ..< 20 do testing.expectf(t, px[5 * 20 + x] == (RED if x < 10 else [4]u8{}), "xMinYMin: x %d is %v", x, px[5 * 20 + x])
	px, _ = draw(t, fmt.tprintf(doc, "none"), 20, 10)
	for p in px do testing.expect_value(t, p, RED)
	// slice: the square fills the image, cut at the top and bottom; a
	// circle of radius 5 at its center reaches past them.
	px, _ = draw(t, `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10" preserveAspectRatio="xMidYMid slice"><circle cx="5" cy="5" r="5"/></svg>`, 20, 10)
	testing.expect_value(t, px[0], [4]u8{})
	testing.expect_value(t, px[5 * 20 + 1], BLACK)
	testing.expect_value(t, px[0 * 20 + 10], BLACK)
	// No viewBox: the natural size is mapped into the image as a viewBox.
	px, _ = draw(t, `<svg xmlns="http://www.w3.org/2000/svg" width="4" height="4"><rect x="2" width="2" height="4" fill="red"/></svg>`, 8, 8)
	testing.expect_value(t, px[3 * 8 + 3], [4]u8{})
	testing.expect_value(t, px[3 * 8 + 4], RED)
}

// The natural size: width and height (in their units), one of them with
// the viewBox's ratio, the viewBox's size, else 300 × 150.
@(test)
svg_natural_size :: proc(t: ^testing.T) {
	size :: proc(t: ^testing.T, attrs: string) -> [2]int {
		s, err := svg.decode(transmute([]u8)fmt.tprintf(`<svg xmlns="http://www.w3.org/2000/svg" %s/>`, attrs), context.temp_allocator)
		testing.expectf(t, err == "", "%s", err)
		return {s.w, s.h}
	}
	testing.expect_value(t, size(t, `width="30" height="20"`), [2]int{30, 20})
	testing.expect_value(t, size(t, `width="1in" height="12pt"`), [2]int{96, 16})
	testing.expect_value(t, size(t, `width="40" viewBox="0 0 10 5"`), [2]int{40, 20})
	testing.expect_value(t, size(t, `height="40" viewBox="0 0 10 5"`), [2]int{80, 40})
	testing.expect_value(t, size(t, `viewBox="0 0 24 24"`), [2]int{24, 24})
	testing.expect_value(t, size(t, `width="100%" viewBox="0 0 24 12"`), [2]int{24, 12})
	testing.expect_value(t, size(t, ``), [2]int{300, 150})
}

// Group opacity: two overlapping squares in a group at 50% composite as
// one (their overlap is not darker), while a fill and a stroke at 50% on
// one shape overlap as a group too; currentColor is the color given.
@(test)
svg_opacity_and_current_color :: proc(t: ^testing.T) {
	px, uses := draw(t, `<svg xmlns="http://www.w3.org/2000/svg" width="30" height="10"><g opacity="0.5"><rect width="20" height="10"/><rect x="10" width="20" height="10"/></g></svg>`, 30, 10)
	testing.expect(t, !uses)
	testing.expect_value(t, px[5 * 30 + 5], [4]u8{0, 0, 0, 128})
	testing.expect_value(t, px[5 * 30 + 15], [4]u8{0, 0, 0, 128})
	BLUE :: [4]u8{0, 0, 255, 255}
	px, uses = draw(t, `<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10" fill="currentColor"/></svg>`, 10, 10, BLUE)
	testing.expect(t, uses)
	for p in px do testing.expect_value(t, p, BLUE)
	// `color` on an element sets what currentColor is below it.
	px, _ = draw(t, `<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><g style="color: lime"><rect width="10" height="10" fill="currentColor"/></g></svg>`, 10, 10, BLUE)
	testing.expect_value(t, px[55], [4]u8{0, 255, 0, 255})
}

// Overlapping contours and stroke pieces leave no seam: a nonzero path of
// two overlapping squares is solid where they overlap, the joins of a
// stroke along a curve are solid, and region_mask is polygon_coverage at
// every pixel.
@(test)
svg_region_mask :: proc(t: ^testing.T) {
	px, _ := draw(t, `<svg xmlns="http://www.w3.org/2000/svg" width="40" height="40"><path d="M5 5H25V25H5z M15.5 15.5H35V35H15.5z"/></svg>`, 40, 40)
	// Square 2's top and left edges (y = 15.5, x = 15.5) run inside square 1.
	for x in 5 ..< 25 do testing.expectf(t, px[15 * 40 + x] == BLACK, "seam at %d,15: %v", x, px[15 * 40 + x])
	for y in 5 ..< 25 do testing.expectf(t, px[y * 40 + 15] == BLACK, "seam at 15,%d: %v", y, px[y * 40 + 15])
	// A thick arc: its middle line is solid all along.
	px, _ = draw(t, `<svg xmlns="http://www.w3.org/2000/svg" width="64" height="64"><path d="M52 32A20 20 0 0 1 32 52" fill="none" stroke="black" stroke-width="6"/></svg>`, 64, 64)
	for k in 1 ..< 20 {
		a := f32(k) / 20 * math.PI / 2
		x, y := int(32 + 20 * math.cos(a)), int(32 + 20 * math.sin(a))
		testing.expectf(t, px[y * 64 + x] == BLACK, "arc at %d,%d: %v", x, y, px[y * 64 + x])
	}
	// region_mask against polygon_coverage on random overlapping triangles,
	// and on squares whose edges run through pixel centers.
	r := rand.create(7)
	context.random_generator = rand.default_random_generator(&r)
	edges := make([dynamic][4]f32, context.temp_allocator)
	for _ in 0 ..< 6 {
		p: [3][2]f32
		for &q in p do q = {rand.float32() * 24, rand.float32() * 24}
		for k in 0 ..< 3 do append(&edges, [4]f32{p[k].x, p[k].y, p[(k + 1) % 3].x, p[(k + 1) % 3].y})
	}
	squares := [][4]f32{{2.5, 2.5, 14.5, 2.5}, {14.5, 2.5, 14.5, 14.5}, {14.5, 14.5, 2.5, 14.5}, {2.5, 14.5, 2.5, 2.5}, {8.5, 8.5, 20.5, 8.5}, {20.5, 8.5, 20.5, 20.5}, {20.5, 20.5, 8.5, 20.5}, {8.5, 20.5, 8.5, 8.5}}
	for shape in ([2][][4]f32{edges[:], squares}) do for evenodd in ([2]bool{false, true}) {
		mask := make([]f32, 24 * 24, context.temp_allocator)
		raster.region_mask(shape, evenodd, mask, 24, {0, 0, 24, 24})
		worst: f32
		at: [2]int
		for y in 0 ..< 24 do for x in 0 ..< 24 {
			if d := abs(mask[y * 24 + x] - raster.polygon_coverage(shape, evenodd, {f32(x) + 0.5, f32(y) + 0.5}, raster.RAMP_NONE)); d > worst do worst, at = d, {x, y}
		}
		testing.expectf(t, worst < 1e-3, "evenodd %v: region_mask off by %f at %v", evenodd, worst, at)
	}
}

// Damaged files do not load (an error says why); what SVG skips (text,
// filters, clip paths, scripts, other files) draws nothing; hostile files
// stay within their limits.
@(test)
svg_damaged_and_hostile :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	for bad in ([?]string{`<svg xmlns="http://www.w3.org/2000/svg"><rect></svg>`, `<svg xmlns="http://www.w3.org/2000/svg" width="10"`, `<svg width=10/>`, `<svg/><svg/>`}) {
		err := gler.add_image(ui, "bad", transmute([]u8)bad)
		testing.expectf(t, strings.has_prefix(err, "damaged SVG image"), "%q: %q", bad, err)
	}
	testing.expect_value(t, gler.add_image(ui, "html", transmute([]u8)string(`<html><svg/></html>`)), "not an SVG image (its root is <html>)")
	testing.expect(t, strings.has_prefix(gler.add_image(ui, "text", transmute([]u8)string("svg")), "not an image of a format Gler reads"))
	// Without the format: "not enabled".
	_, err := raster.decode_image_with(transmute([]u8)string(`<?xml version="1.0"?><!-- an icon --><svg xmlns="http://www.w3.org/2000/svg"/>`), nil, 64, context.temp_allocator)
	testing.expect_value(t, err, "format not enabled: import gler/formats/svg")
	// Skipped content, entities left as they are.
	px, _ := draw(t, `<!DOCTYPE svg [<!ENTITY a "&a;&a;">]><svg xmlns="http://www.w3.org/2000/svg" width="8" height="8"><text>&a;</text><script>x()</script><filter id="f"/><clipPath id="c"><rect/></clipPath><image href="other.png" width="8" height="8"/><use href="other.svg#x"/><rect width="8" height="8" fill="url(other.svg#g)"/></svg>`, 8, 8)
	for p in px do testing.expect_value(t, p, [4]u8{})
	// A use that references its own ancestor, and uses doubling 40 times
	// (MAX_USE_DEPTH and MAX_DRAWN cut them short).
	draw(t, `<svg xmlns="http://www.w3.org/2000/svg" width="8" height="8"><g id="g"><rect width="1" height="1"/><use href="#g" x="1"/></g></svg>`, 8, 8)
	bomb := strings.builder_make(context.temp_allocator)
	strings.write_string(&bomb, `<svg xmlns="http://www.w3.org/2000/svg" width="64" height="64"><defs><rect id="u0" width="64" height="64" opacity="0.5"/>`)
	for k in 1 ..< 40 do fmt.sbprintf(&bomb, `<g id="u%d"><use href="#u%d"/><use href="#u%d"/></g>`, k, k - 1, k - 1)
	strings.write_string(&bomb, `</defs><use href="#u39"/></svg>`)
	draw(t, strings.to_string(bomb), 64, 64)
	// Groups whose layers are the whole image though they draw two px, strokes
	// too thin to have an area, and text that is all `&`: each would take minutes.
	layers := strings.builder_make(context.temp_allocator)
	group := strings.repeat(`<g opacity=".9">`, 8, context.temp_allocator)
	fmt.sbprintf(&layers, `<svg xmlns="http://www.w3.org/2000/svg" width="2048" height="2048"><defs><g id="u0">%s<path d="M0 0h1v1z"/><path d="M2047 2047h1v1z"/>%s</g>`, group, strings.repeat("</g>", 8, context.temp_allocator))
	for k in 1 ..< 5 do fmt.sbprintf(&layers, `<g id="u%d">%s</g>`, k, strings.repeat(fmt.tprintf(`<use href="#u%d"/>`, k - 1), 10, context.temp_allocator))
	strings.write_string(&layers, `</defs><use href="#u4"/></svg>`)
	thin := strings.concatenate({`<svg xmlns="http://www.w3.org/2000/svg" width="8" height="8"><defs><path id="p" fill="none" stroke="red" stroke-width="1e-30" transform="scale(1e4)" d="M0 0q`, strings.repeat("9 0 9 9 ", 16000, context.temp_allocator), `"/></defs>`, strings.repeat(`<use href="#p"/>`, 500, context.temp_allocator), `</svg>`}, context.temp_allocator)
	amps := strings.concatenate({`<svg xmlns="http://www.w3.org/2000/svg" a="`, strings.repeat("&", 4 << 20, context.temp_allocator), `"/>`}, context.temp_allocator)
	start := time.tick_now()
	draw(t, strings.to_string(layers), 2048, 2048)
	draw(t, thin, 8, 8)
	draw(t, amps, 8, 8)
	testing.expectf(t, time.tick_since(start) < 20 * time.Second, "took %v", time.tick_since(start))
	// Nesting past MAX_DEPTH, a stroke of many long edges (past
	// MAX_EDGE_WORK: not drawn), enormous numbers.
	deep := strings.concatenate({`<svg xmlns="http://www.w3.org/2000/svg">`, strings.repeat("<g>", svg.MAX_DEPTH, context.temp_allocator), strings.repeat("</g>", svg.MAX_DEPTH, context.temp_allocator), "</svg>"}, context.temp_allocator)
	_, _, derr := svg.render(transmute([]u8)deep, 8, 8, BLACK, context.temp_allocator)
	testing.expect(t, strings.has_prefix(derr, "damaged SVG image (elements nested more than"))
	zigzag := strings.builder_make(context.temp_allocator)
	strings.write_string(&zigzag, `<svg xmlns="http://www.w3.org/2000/svg" width="256" height="256"><path fill="none" stroke="red" stroke-width="3" d="M0 0`)
	for k in 0 ..< 50000 do fmt.sbprintf(&zigzag, " L%d %d", (k * 7) % 256, 256 * (k % 2))
	strings.write_string(&zigzag, `"/></svg>`)
	draw(t, strings.to_string(zigzag), 256, 256)
	draw(t, `<svg xmlns="http://www.w3.org/2000/svg" width="1e30" height="1e-30"><circle r="1e38" stroke-width="1e38" stroke="red" stroke-dasharray="1e-30"/><path d="M0 0 A1e-30 1e30 0 1 1 1e38 1e38" stroke="red"/></svg>`, 64, 64)
	s, _ := svg.decode(transmute([]u8)string(`<svg xmlns="http://www.w3.org/2000/svg" width="1e30" height="1e-30"/>`), context.temp_allocator)
	testing.expect_value(t, [2]int{s.w, s.h}, [2]int{int(svg.MAX_COORD), 1})
	// The image is scaled down to MAX_IMAGE_SIDE when loaded.
	testing.expect_value(t, gler.add_image(ui, "huge", transmute([]u8)string(`<svg xmlns="http://www.w3.org/2000/svg" width="100000" height="50000"/>`)), "")
	gler.mount(ui, gler.image("huge", id = "huge"))
	gler.update(ui)
	testing.expect_value(t, gler.image_size(ui, gler.find(ui, "huge")), [2]int{gler.MAX_IMAGE_SIDE, gler.MAX_IMAGE_SIDE / 2})
}

// An image node draws an SVG again at the size it shows at (sharp, not
// scaled from its natural raster), with its CSS color as currentColor;
// each size is kept while drawn (raster.vector_raster).
@(test)
svg_image_node :: proc(t: ^testing.T) {
	icon := `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><circle cx="12" cy="12" r="9" fill="none" stroke="currentColor" stroke-width="2"/></svg>`
	ui := new_ui(`#root { align-items: flex-start } #big { width: 96px; color: rgb(200, 0, 0) } #small { width: 24px; color: black }`, {200, 200})
	defer gler.destroy(ui)
	testing.expect_value(t, gler.add_image(ui, "icon", transmute([]u8)icon), "")
	gler.mount(ui, gler.col(id = "root", children = {gler.image("icon", id = "big"), gler.image("icon", id = "small")}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "big")), gler.Rect{0, 0, 96, 96})
	// The big one is the drawing at 96 px, on white.
	want, _ := draw(t, icon, 96, 96, {200, 0, 0, 255})
	worst := 0
	for y in 0 ..< 96 do for x in 0 ..< 96 {
		p, q := raster.pixel(&c, x, y), want[y * 96 + x]
		for ch in 0 ..< 3 do worst = max(worst, abs(int(p[ch]) - (int(q[ch]) + 255 - int(q[3]))))
	}
	testing.expectf(t, worst <= 1, "the 96 px image differs from its drawing at 96 px by %d", worst)
	// The small one at its natural size, black.
	want, _ = draw(t, icon, 24, 24)
	r := gler.rect(ui, gler.find(ui, "small"))
	p := raster.pixel(&c, int(r.x) + 12, int(r.y) + 3)
	testing.expect_value(t, p, [4]u8{255 - want[3 * 24 + 12][3], 255 - want[3 * 24 + 12][3], 255 - want[3 * 24 + 12][3], 255})
	// Its pixels cannot be changed in place: it is drawn from its file.
	px := make([]u8, 4 * 4, context.temp_allocator)
	err := gler.update_rgba_image(ui, "icon", 0, 0, 2, 2, px)
	testing.expect(t, strings.has_prefix(err, `the image "icon" is a vector image (SVG)`), err)
}

// Rasters per size: the same size and color give the same raster, a raster
// drawn in this paint or the one before stays, the oldest other one goes
// for a new size, and an image of pixels is itself.
@(test)
svg_rasters_per_size :: proc(t: ^testing.T) {
	img, err := raster.decode_image(transmute([]u8)string(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 8 8"><rect width="8" height="8" fill="currentColor"/></svg>`), 2048, context.allocator)
	testing.expect_value(t, err, "")
	img.mip_allocator = context.allocator
	defer raster.delete_image(&img)
	testing.expect_value(t, [2]int{img.w, img.h}, [2]int{8, 8})
	testing.expect(t, raster.vector_raster(&img, {8, 8}, BLACK, 1, 2048) == &img)
	a := raster.vector_raster(&img, {16, 16}, BLACK, 1, 2048)
	testing.expect(t, a != &img && a.w == 16 && a.h == 16)
	testing.expect(t, raster.vector_raster(&img, {15.6, 16}, BLACK, 2, 2048) == a)
	red := raster.vector_raster(&img, {8, 8}, {255, 0, 0, 255}, 2, 2048)
	testing.expect(t, red != &img && red.pixels[0] == {255, 0, 0, 255})
	// Buckets past 64 px: 16 steps per doubling, the shape kept.
	b := raster.vector_raster(&img, {100, 130}, BLACK, 2, 2048)
	testing.expect_value(t, [2]int{b.w, b.h}, [2]int{105, 136})
	raster.vector_raster(&img, {32, 32}, BLACK, 2, 2048)
	// All four in use in paints 1 and 2: a fifth size is one more.
	c := raster.vector_raster(&img, {40, 40}, BLACK, 3, 2048)
	testing.expect(t, c != &img && c.w == 40 && a.w == 16 && b.w == 105)
	testing.expect_value(t, len(img.vector.rasters), 5)
	// In paint 4, those last drawn in paint 2 may go: the oldest for the new
	// one, and what is past VECTOR_RASTERS.
	d := raster.vector_raster(&img, {50, 50}, BLACK, 4, 2048)
	testing.expect(t, d != &img && d.w == 50 && c.w == 40)
	testing.expect_value(t, len(img.vector.rasters), raster.VECTOR_RASTERS)
	small := raster.make_canvas(4, 2, {255, 0, 0, 255}, context.temp_allocator)
	data, _ := raster.encode_png(&small, context.temp_allocator)
	png_img, perr := raster.decode_image(data, 2048, context.temp_allocator)
	testing.expect_value(t, perr, "")
	testing.expect(t, raster.vector_raster(&png_img, {40, 20}, BLACK, 1, 2048) == &png_img)
}

// The GPU draws an SVG's rasters as the CPU does: icons in the image
// atlas, one past ATLAS_IMAGE_SIDE in a texture of its own, a background
// of tiles and one shrunk by a transform (its raster's mip chain).
@(test)
svg_gpu_matches_cpu :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff; color: #1b4f9c }
#root { flex-direction: row; flex-wrap: wrap; gap: 6px; padding: 6px; align-items: flex-start }
#a { width: 24px } #b { width: 64px; color: #c03030 } #c { width: 300px }
#d { width: 90px; height: 40px; background: url(gradients) 0 0 / 30px 20px }
#e { width: 120px; transform: scale(0.3) rotate(10deg) }
`, {460, 360})
	defer gler.destroy(ui)
	testing.expect_value(t, gler.add_image(ui, "feather", #load(DATA + "feather.svg")), "")
	testing.expect_value(t, gler.add_image(ui, "gradients", #load(DATA + "gradients.svg")), "")
	gler.mount(ui, gler.col(id = "root", children = {
		gler.image("feather", id = "a"),
		gler.image("feather", id = "b"),
		gler.image("gradients", id = "c"),
		gler.col(id = "d"),
		gler.image("gradients", id = "e"),
	}))
	gpu_matches_cpu(t, ui)
}

// `pathLength` says how long a shape's line counts as: its dashes and their
// offset are given in that length, over all of its subpaths.
@(test)
svg_dashes_follow_path_length :: proc(t: ^testing.T) {
	doc :: `<svg xmlns="http://www.w3.org/2000/svg" width="100" height="10" fill="none" stroke="black" stroke-width="10">%s</svg>`
	Case :: struct {
		shape: string,
		on:    [2]int, // the px of the middle row that are painted
	}
	for c in ([]Case {
		{`<path d="M0 5H100" pathLength="10" stroke-dasharray="3 10"/>`, {0, 30}},
		{`<line x2="100" y1="5" y2="5" pathLength="1" stroke-dasharray="1" stroke-dashoffset="0.6"/>`, {0, 40}},
		{`<path d="M0 5H40M40 5H100" pathLength="10" stroke-dasharray="4 20"/>`, {0, 80}},
		{`<path d="M0 5H100" pathLength="0" stroke-dasharray="30 100"/>`, {0, 30}},
		{`<path d="M0 5H100" stroke-dasharray="30 100"/>`, {0, 30}},
	}) {
		px, _ := draw(t, fmt.tprintf(doc, c.shape), 100, 10)
		for x in 0 ..< 100 do if on := px[5 * 100 + x] == BLACK; !testing.expectf(t, on == (x >= c.on[0] && x < c.on[1]), "%s: x %d is %v", c.shape, x, px[5 * 100 + x]) do break
	}
}

// A `use` that gives one of width and height takes the other from the symbol
// or svg it draws.
@(test)
svg_use_sizes_each_side_on_its_own :: proc(t: ^testing.T) {
	doc :: `<svg xmlns="http://www.w3.org/2000/svg" width="40" height="40"><defs><%s id="s" width="10" height="10" viewBox="0 0 10 10" preserveAspectRatio="none"><rect width="10" height="10"/></%s></defs><use href="#s" %s/></svg>`
	Case :: struct {
		attrs: string,
		size:  [2]int,
	}
	for name in ([]string{"symbol", "svg"}) do for c in ([]Case{{``, {10, 10}}, {`width="20"`, {20, 10}}, {`height="30"`, {10, 30}}, {`width="20" height="5"`, {20, 5}}}) {
		px, _ := draw(t, fmt.tprintf(doc, name, name, c.attrs), 40, 40)
		w, h := 0, 0
		for w < 40 && px[w] == BLACK do w += 1
		for h < 40 && px[h * 40] == BLACK do h += 1
		testing.expectf(t, [2]int{w, h} == c.size, "%s, use %s: %d × %d", name, c.attrs, w, h)
	}
}

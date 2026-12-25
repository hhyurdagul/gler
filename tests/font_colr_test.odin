package gler_tests

import "core:fmt"
import "core:math"
import "core:log"
import "core:os"
import "core:strings"
import "core:testing"
import "../gler"
import raster "../gler/raster"

// COLR/CPAL color fonts against small fonts built here: a TrueType font of
// rectangle glyphs and a COLR table (version 0 layers, or version 1 paint
// graphs built paint by paint below) with a four-color palette. Each base
// glyph is drawn at 100px (0.1 px per font unit, so the rectangles' edges
// fall on whole pixels and a solid fill has exact colors) in its own text
// node; the checks read the pixels back.

@(private = "file")
RED :: [4]u8{255, 0, 0, 255}
@(private = "file")
GREEN :: [4]u8{0, 255, 0, 255}
@(private = "file")
BLUE :: [4]u8{0, 0, 255, 255}
@(private = "file")
MAGENTA :: [4]u8{255, 0, 255, 255}

// Palette 0: red, green, blue, black (CPAL stores BGRA).
@(private = "file")
cpal_table :: proc() -> []byte {
	b := synthetic_buf(32)
	for v in ([?]int{0, 4, 1, 4}) do synthetic_put16(&b, v) // version, entries, palettes, records
	synthetic_put32(&b, 14) // records at
	synthetic_put16(&b, 0) // palette 0's first record
	for c in ([4][4]u8{RED, GREEN, BLUE, {0, 0, 0, 255}}) do append(&b, c[2], c[1], c[0], c[3])
	return b[:]
}

// A glyph that is the rectangle (x0, y0)-(x1, y1) in font units, as 'glyf' data.
@(private = "file")
rect_glyph :: proc(r: [4]int) -> []byte {
	g := synthetic_buf(36)
	for v in ([?]int{1, r[0], r[1], r[2], r[3], 3, 0}) do synthetic_put16(&g, v & 0xFFFF)
	append(&g, 1, 1, 1, 1) // on curve, 16-bit coordinates
	for v in ([4]int{r[0], 0, r[2] - r[0], 0}) do synthetic_put16(&g, v & 0xFFFF)
	for v in ([4]int{r[1], r[3] - r[1], 0, r[1] - r[3]}) do synthetic_put16(&g, v & 0xFFFF)
	for len(g) % 4 != 0 do append(&g, 0)
	return g[:]
}

// The rectangles of glyphs SHAPE + 0 ... (the glyphs before them, 0 to
// SHAPE - 1, are empty: the base glyphs).
@(private = "file")
SHAPE :: 20
@(private = "file")
RECTS := [?][4]int {
	{0, 0, 400, 400}, // R0 + 0
	{200, 200, 600, 600}, // 1
	{0, 0, 1000, 600}, // 2
	{0, 0, 300, 300}, // 3
	{500, -200, 800, 100}, // 4
	{200, 100, 600, 500}, // 5
	{0, 0, 200, 200}, // 6
}

// A COLR font: base glyph `k` (1 ... 16) is U+E000 + `k`. `colr`: the COLR table.
@(private = "file")
colr_font :: proc(colr: []byte) -> []byte {
	return color_font({"COLR", "CPAL"}, {colr, cpal_table()})
}

// The font: glyphs 1 to 19 are empty (the base glyphs), U+E001 ... U+E010 map
// to the first 16, SHAPE + k is rectangle RECTS[k] and U+E020 maps to
// rectangle 0; `tags` and `tables` are the color tables.
@(private = "file")
color_font :: proc(tags: []string, tables: [][]byte, emoji: rune = 0) -> []byte {
	n := SHAPE + len(RECTS)
	glyf := synthetic_buf(36 * len(RECTS))
	loca := synthetic_buf(2 * (n + 1))
	for g in 0 ..< n {
		synthetic_put16(&loca, len(glyf) / 2)
		if g >= SHAPE do append(&glyf, ..rect_glyph(RECTS[g - SHAPE]))
	}
	synthetic_put16(&loca, len(glyf) / 2)
	maxp := synthetic_buf(32)
	synthetic_put32(&maxp, 0x00010000)
	for v in ([?]int{n, 4, 1, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0}) do synthetic_put16(&maxp, v)
	// 'cmap' format 12: U+E001 ... U+E010 -> glyphs 1 ... 16.
	cmap := synthetic_buf(64)
	for v in ([?]int{0, 1, 3, 10}) do synthetic_put16(&cmap, v)
	synthetic_put32(&cmap, 12)
	synthetic_put16(&cmap, 12)
	synthetic_put16(&cmap, 0)
	synthetic_put32(&cmap, 16 + 24)
	synthetic_put32(&cmap, 0)
	synthetic_put32(&cmap, 2)
	// `emoji`: U+E001 is that character instead, for system fallback.
	groups := [?]int{0xE001, 0xE010, 1, 0xE020, 0xE020, SHAPE}
	if emoji != 0 do groups = {0xE020, 0xE020, SHAPE, int(emoji), int(emoji), 1}
	for v in groups do synthetic_put32(&cmap, v)
	all_tags := make([dynamic]string, context.temp_allocator)
	all_tables := make([dynamic][]byte, context.temp_allocator)
	append(&all_tags, "cmap", "maxp", "glyf", "loca")
	append(&all_tables, cmap[:], maxp[:], glyf[:], loca[:])
	append(&all_tags, ..tags)
	append(&all_tables, ..tables)
	return synthetic_glyf_font_with(0xE001, all_tags[:], all_tables[:])
}

// --- Version 0 ---------------------------------------------------------------

// Base glyph 1: layer glyph SHAPE + 0 in palette entry 0 (red), SHAPE + 1 in
// 0xFFFF (the text color). Base glyph 2: SHAPE + 3 in palette entry 2 (blue).
@(private = "file")
colr_v0 :: proc() -> []byte {
	b := synthetic_buf(64)
	for v in ([?]int{0, 2}) do synthetic_put16(&b, v)
	synthetic_put32(&b, 14) // base glyph records
	synthetic_put32(&b, 14 + 12) // layer records
	synthetic_put16(&b, 3)
	for v in ([?]int{1, 0, 2, 2, 2, 1}) do synthetic_put16(&b, v) // (gid, first layer, layers)
	for v in ([?]int{SHAPE, 0, SHAPE + 1, 0xFFFF, SHAPE + 3, 2}) do synthetic_put16(&b, v)
	return b[:]
}

// The bounding box of the pixels of canvas `c` near node rect `r` that are
// one of `colors` (white's complement for none), and how many there are.
@(private = "file")
Box :: struct {
	x0, y0, x1, y1: int, // [x0, x1) × [y0, y1); x1 < x0 when empty
	n:              int,
}

@(private = "file")
box_of :: proc(c: ^raster.Canvas, r: gler.Rect, colors: ..[4]u8) -> (b: Box) {
	b = {1 << 30, 1 << 30, -1, -1, 0}
	for y in max(int(r.y) - 40, 0) ..< min(int(r.y + r.h) + 40, c.h) do for x in max(int(r.x) - 45, 0) ..< min(int(r.x + r.w) + 50, c.w) {
		p := raster.pixel(c, x, y)
		hit := p.rgb != {255, 255, 255} if len(colors) == 0 else false
		for want in colors do hit ||= p == want
		if !hit do continue
		b.x0, b.y0, b.x1, b.y1 = min(b.x0, x), min(b.y0, y), max(b.x1, x + 1), max(b.y1, y + 1)
		b.n += 1
	}
	return
}

// A UI of text nodes, one per base glyph `ids[k]` (U+E000 + ids[k]) in a row
// 160px apart, `colors[k]` the text color of each (black without).
@(private = "file")
colr_ui :: proc(t: ^testing.T, font: []byte, ids: []int, colors: [][4]u8 = nil) -> ^gler.UI {
	ui := gler.create({size = {2700, 160}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	testing.expect(t, gler.add_font(ui, "C", font) == "")
	css := "#root { background: #ffffff }\ntext { position: absolute; top: 20px; font-family: C; font-size: 100px; line-height: 100px; color: #000000 }\n"
	for k in 0 ..< len(ids) {
		c := colors[k] if colors != nil else [4]u8{0, 0, 0, 255}
		css = fmt.tprintf("%s#n%d {{ left: %dpx; color: rgb(%d, %d, %d) }}\n", css, k, 20 + 160 * k, c.r, c.g, c.b)
	}
	gler.add_stylesheet(ui, "t.css", css)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "style errors: %v", gler.style_errors(ui))
	kids := make([dynamic]gler.Desc, context.temp_allocator)
	for id, k in ids do append(&kids, gler.text(fmt.tprintf("%c", rune(0xE000 + id)), id = fmt.tprintf("n%d", k)))
	gler.mount(ui, gler.col(id = "root", children = kids[:]))
	return ui
}

@(private = "file")
node_rect :: proc(ui: ^gler.UI, k: int) -> gler.Rect {
	return gler.rect(ui, gler.find(ui, fmt.tprintf("n%d", k)))
}

// Layers draw in order, in their palette colors: base glyph 1's red 40 px
// square, then its 40 px square (20 px right and up) in the text color over
// it; the layer in 0xFFFF follows the text color of its node, so the same
// glyph in another color is drawn in that one (and cached apart); a glyph with
// one layer is blue.
@(test)
colr_v0_layers_draw_in_palette_and_text_colors :: proc(t: ^testing.T) {
	green := [4]u8{0, 128, 0, 255}
	ui := colr_ui(t, colr_font(colr_v0()), {1, 1, 2}, {MAGENTA, green, MAGENTA})
	defer gler.destroy(ui)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	for k in 0 ..< 2 {
		want := MAGENTA if k == 0 else green
		red := box_of(&c, node_rect(ui, k), RED)
		// The text color layer is over the red one's corner: red keeps 1200 of 1600 px.
		testing.expectf(t, red.n == 1200 && red.x1 - red.x0 == 40 && red.y1 - red.y0 == 40, "node %d red: %v", k, red)
		fg := box_of(&c, node_rect(ui, k), want)
		testing.expectf(t, fg.n == 1600 && fg.x1 - fg.x0 == 40 && fg.y1 - fg.y0 == 40, "node %d text color layer: %v", k, fg)
		// Its corner is 20 px right of and 20 px above the red square's.
		testing.expect_value(t, fg.x0 - red.x0, 20)
		testing.expect_value(t, red.y0 - fg.y0, 20)
	}
	blue := box_of(&c, node_rect(ui, 2), BLUE)
	testing.expectf(t, blue.n == 900 && blue.x1 - blue.x0 == 30, "blue square: %v", blue)
}

// --- Version 1 ---------------------------------------------------------------

// A COLR version 1 table under construction: its paints (each child's
// offset counts from its parent, which comes before it), the LayerList, the
// base glyphs and the clip boxes.
@(private = "file")
Paints :: struct {
	b:      [dynamic]byte,
	layers: [dynamic]int, // paint offsets
	bases:  [dynamic][2]int, // glyph, paint offset
	clips:  [dynamic][5]int, // first glyph, last glyph, box (x0, y0, x1, y1 as one 4-array index into `boxes`)
	boxes:  [dynamic][4]int,
}

@(private = "file")
f14 :: proc(v: f32) -> int {
	return int(math.round(v * 16384)) & 0xFFFF
}

// Sets the 24-bit child offset at `field` of the paint at `at` to `child`.
@(private = "file")
child_of :: proc(p: ^Paints, at, field, child: int) {
	off := child - at
	p.b[at + field], p.b[at + field + 1], p.b[at + field + 2] = byte(off >> 16), byte(off >> 8), byte(off)
}

@(private = "file")
put16_at :: proc(p: ^Paints, v: int) {
	append(&p.b, byte(v >> 8), byte(v))
}

@(private = "file")
put32_at :: proc(p: ^Paints, v: int) {
	append(&p.b, byte(v >> 24), byte(v >> 16), byte(v >> 8), byte(v))
}

@(private = "file")
off24 :: proc(p: ^Paints) {
	append(&p.b, 0, 0, 0)
}

// PaintSolid: palette entry `index`, `alpha`.
@(private = "file")
p_solid :: proc(p: ^Paints, index: int, alpha: f32 = 1) -> int {
	at := len(p.b)
	append(&p.b, 2)
	put16_at(p, index)
	put16_at(p, f14(alpha))
	return at
}

// A ColorLine of `stops` (offset, palette index, alpha), `extend` 0 pad, 1
// repeat, 2 reflect; returns its position.
@(private = "file")
color_line :: proc(p: ^Paints, extend: int, stops: [][3]f32) -> int {
	at := len(p.b)
	append(&p.b, byte(extend))
	put16_at(p, len(stops))
	for s in stops {
		put16_at(p, f14(s[0]))
		put16_at(p, int(s[1]))
		put16_at(p, f14(s[2]))
	}
	return at
}

@(private = "file")
p_linear :: proc(p: ^Paints, pts: [6]int, extend: int, stops: [][3]f32) -> int {
	at := len(p.b)
	append(&p.b, 4)
	off24(p)
	for v in pts do put16_at(p, v & 0xFFFF)
	child_of(p, at, 1, color_line(p, extend, stops))
	return at
}

@(private = "file")
p_radial :: proc(p: ^Paints, c0: [2]int, r0: int, c1: [2]int, r1: int, extend: int, stops: [][3]f32) -> int {
	at := len(p.b)
	append(&p.b, 6)
	off24(p)
	for v in ([?]int{c0[0], c0[1], r0, c1[0], c1[1], r1}) do put16_at(p, v & 0xFFFF)
	child_of(p, at, 1, color_line(p, extend, stops))
	return at
}

@(private = "file")
p_sweep :: proc(p: ^Paints, center: [2]int, start, end: f32, extend: int, stops: [][3]f32) -> int {
	at := len(p.b)
	append(&p.b, 8)
	off24(p)
	for v in ([?]int{center[0], center[1], f14(start), f14(end)}) do put16_at(p, v & 0xFFFF)
	child_of(p, at, 1, color_line(p, extend, stops))
	return at
}

// The common case: a rectangle in one palette entry.
@(private = "file")
p_rect :: proc(p: ^Paints, shape, index: int, alpha: f32 = 1) -> int {
	at := len(p.b)
	append(&p.b, 10)
	off24(p)
	put16_at(p, SHAPE + shape)
	child_of(p, at, 1, p_solid(p, index, alpha))
	return at
}

// A Paint with a child: format `format`, then `fields` as 16-bit values,
// the child last (built by `child`).
@(private = "file")
p_wrap :: proc(p: ^Paints, format: int, fields: []int, child: proc(p: ^Paints) -> int) -> int {
	at := len(p.b)
	append(&p.b, byte(format))
	off24(p)
	for f in fields do put16_at(p, f & 0xFFFF)
	child_of(p, at, 1, child(p))
	return at
}

@(private = "file")
p_composite :: proc(p: ^Paints, mode: int, source, backdrop: proc(p: ^Paints) -> int) -> int {
	at := len(p.b)
	append(&p.b, 32)
	off24(p)
	append(&p.b, byte(mode))
	off24(p)
	child_of(p, at, 1, source(p))
	child_of(p, at, 5, backdrop(p))
	return at
}

// The COLR table: header, BaseGlyphList, LayerList, ClipList, then the paints.
@(private = "file")
colr_v1 :: proc(p: ^Paints) -> []byte {
	out := synthetic_buf(256)
	n := len(p.bases)
	base_list := 34
	layer_list := base_list + 4 + 6 * n
	clip_list := layer_list + 4 + 4 * len(p.layers)
	boxes := clip_list + 5 + 7 * len(p.clips)
	paints := boxes + 9 * len(p.boxes)
	for v in ([?]int{1, 0}) do synthetic_put16(&out, v) // version, no v0 base glyph records
	synthetic_put32(&out, 34)
	synthetic_put32(&out, 34)
	synthetic_put16(&out, 0)
	synthetic_put32(&out, base_list)
	synthetic_put32(&out, layer_list)
	synthetic_put32(&out, clip_list if len(p.clips) > 0 else 0)
	synthetic_put32(&out, 0) // no variation index map
	synthetic_put32(&out, 0) // no item variation store
	synthetic_put32(&out, n)
	for b in p.bases {
		synthetic_put16(&out, b[0])
		synthetic_put32(&out, paints + b[1] - base_list)
	}
	synthetic_put32(&out, len(p.layers))
	for at in p.layers do synthetic_put32(&out, paints + at - layer_list)
	if len(p.clips) > 0 {
		append(&out, 1)
		synthetic_put32(&out, len(p.clips))
		for c in p.clips {
			synthetic_put16(&out, c[0])
			synthetic_put16(&out, c[1])
			off := boxes + 9 * c[2] - clip_list
			append(&out, byte(off >> 16), byte(off >> 8), byte(off))
		}
		for box in p.boxes {
			append(&out, 1)
			for v in box do synthetic_put16(&out, v & 0xFFFF)
		}
	}
	append(&out, ..p.b[:])
	return out[:]
}

// Paints for the glyphs of `paint_font`.
@(private = "file")
r0_red :: proc(p: ^Paints) -> int {return p_rect(p, 0, 0)}
@(private = "file")
r1_blue :: proc(p: ^Paints) -> int {return p_rect(p, 1, 2)}
@(private = "file")
r3_red :: proc(p: ^Paints) -> int {return p_rect(p, 3, 0)}

@(private = "file")
RED_BLUE :: [][3]f32{{0, 0, 1}, {1, 2, 1}}

// Base glyphs (U+E000 + id) of the version 1 font:
//  1 layers: R0 red, R1 green        2 R1 in red at half alpha
//  3 R2 in a linear gradient         4 radial          5 sweep
//  6 R3 turned 90deg about (500, 300) 7 the rectangle it lands on
//  8 R0 moved by (200, 100)          9 the rectangle it lands on
// 10 R0 red SrcIn R1 blue           11 Xor            12 Multiply
// 13 R0 red clipped to a clip box of 300 units
// 14 a PaintColrGlyph of 1          15 R0 scaled by 0.5, 16 skewed 45deg
@(private = "file")
paint_font :: proc() -> []byte {
	p: Paints
	p.b = make([dynamic]byte, context.temp_allocator)
	p.layers = make([dynamic]int, context.temp_allocator)
	p.bases = make([dynamic][2]int, context.temp_allocator)
	p.clips = make([dynamic][5]int, context.temp_allocator)
	p.boxes = make([dynamic][4]int, context.temp_allocator)
	base :: proc(p: ^Paints, glyph, paint: int) {
		append(&p.bases, [2]int{glyph, paint})
	}
	// 1: PaintColrLayers over the LayerList's first two paints.
	{
		at := len(p.b)
		append(&p.b, 1, 2)
		synth32(&p.b, 0)
		append(&p.layers, p_rect(&p, 0, 0), p_rect(&p, 1, 1))
		base(&p, 1, at)
	}
	base(&p, 2, p_rect(&p, 1, 0, 0.5))
	// 3 to 5: the rectangle R2 filled with gradients.
	base(&p, 3, p_rect_with(&p, 2, p_linear(&p, {0, 0, 1000, 0, 0, 1000}, 0, RED_BLUE)))
	base(&p, 4, p_rect_with(&p, 2, p_radial(&p, {500, 300}, 0, {500, 300}, 300, 0, RED_BLUE)))
	base(&p, 5, p_rect_with(&p, 2, p_sweep(&p, {500, 300}, 0, 1.99994, 0, RED_BLUE)))
	base(&p, 6, p_wrap(&p, 26, {f14(0.5), 500, 300}, r3_red))
	base(&p, 7, p_rect(&p, 4, 0))
	base(&p, 8, p_wrap(&p, 14, {200, 100}, r0_red))
	base(&p, 9, p_rect(&p, 5, 0))
	base(&p, 10, p_composite(&p, 5, r0_red, r1_blue))
	base(&p, 11, p_composite(&p, 11, r0_red, r1_blue))
	base(&p, 12, p_composite(&p, 23, r0_red, r1_blue))
	base(&p, 13, p_rect(&p, 0, 0))
	append(&p.boxes, [4]int{0, 0, 300, 300})
	append(&p.clips, [5]int{13, 13, 0, 0, 0})
	{
		at := len(p.b)
		append(&p.b, 11)
		put16_at(&p, 1)
		base(&p, 14, at)
	}
	base(&p, 15, p_wrap(&p, 20, {f14(0.5)}, r0_red))
	base(&p, 16, p_wrap(&p, 28, {f14(0.25), 0}, r0_red))
	return colr_font(colr_v1(&p))
}

@(private = "file")
synth32 :: proc(b: ^[dynamic]byte, v: int) {
	append(b, byte(v >> 24), byte(v >> 16), byte(v >> 8), byte(v))
}

// PaintGlyph of rectangle `shape` over the paint at `child` (already built,
// so before it in the table; a PaintGlyph's child is built after it, so the
// child is copied in after the glyph's own bytes).
@(private = "file")
p_rect_with :: proc(p: ^Paints, shape, child: int) -> int {
	// The child was appended at `child` ... the end: move it behind a new
	// PaintGlyph (offsets inside it are its own, relative: they survive).
	moved := make([]byte, len(p.b) - child, context.temp_allocator)
	copy(moved, p.b[child:])
	resize(&p.b, child)
	at := len(p.b)
	append(&p.b, 10)
	off24(p)
	put16_at(p, SHAPE + shape)
	child_of(p, at, 1, len(p.b))
	append(&p.b, ..moved)
	return at
}

// Which pixel of node `k`'s glyph is at (`dx`, `dy`) from the top left of its
// ink: its color.
@(private = "file")
at :: proc(c: ^raster.Canvas, b: Box, dx, dy: int) -> [4]u8 {
	return raster.pixel(c, b.x0 + dx, b.y0 + dy)
}

@(private = "file")
near :: proc(t: ^testing.T, got: [4]u8, want: [3]f32, what: string, tol: f32 = 2) {
	ok := got.a == 255
	for k in 0 ..< 3 do ok &&= abs(f32(got[k]) - want[k]) <= tol
	testing.expectf(t, ok, "%s: %v, want %v", what, got, want)
}

// Solid paints: layers in a PaintColrLayers list draw in order, a paint's
// alpha is blended with what is under it (red at 0.5 over white: 255, 127,
// 127), and an upright 40 px square of palette color is exact at 100px.
@(test)
colr_v1_layers_and_alpha :: proc(t: ^testing.T) {
	ui := colr_ui(t, paint_font(), {1, 2})
	defer gler.destroy(ui)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	red := box_of(&c, node_rect(ui, 0), RED)
	green := box_of(&c, node_rect(ui, 0), GREEN)
	testing.expectf(t, red.n == 1200 && green.n == 1600, "layers: %d red and %d green px", red.n, green.n)
	half := box_of(&c, node_rect(ui, 1), [4]u8{255, 127, 127, 255}, [4]u8{255, 128, 128, 255})
	testing.expectf(t, half.n == 1600 && half.x1 - half.x0 == 40 && half.y1 - half.y0 == 40, "half-transparent red: %v", half)
}

// Gradients, in glyph space (y up): linear along x (t = x / 1000 at a pixel's
// center), radial from a point (t = distance / 300 units, blue beyond the
// radius: pad), and sweep (counter-clockwise from the +x axis: the pixel up
// and to the right of the center is at 45deg, t = 0.125).
@(test)
colr_v1_gradients :: proc(t: ^testing.T) {
	ui := colr_ui(t, paint_font(), {3, 4, 5})
	defer gler.destroy(ui)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	lin := box_of(&c, node_rect(ui, 0))
	testing.expectf(t, lin.x1 - lin.x0 == 100 && lin.y1 - lin.y0 == 60, "linear: %v", lin)
	for col in ([?]int{0, 9, 25, 50, 74, 99} ) {
		tt := (f32(col) + 0.5) / 100
		near(t, at(&c, lin, col, 30), {255 * (1 - tt), 0, 255 * tt}, fmt.tprintf("linear column %d", col))
	}
	rad := box_of(&c, node_rect(ui, 1))
	cx, cy := 50, 30 // the circles' center, from the rectangle's corner
	near(t, at(&c, rad, cx - 1, cy - 1), {255 * (1 - 0.7 / 30), 0, 255 * 0.7 / 30}, "radial near the center")
	near(t, at(&c, rad, cx + 14, cy), {255 * (1 - 14.51 / 30), 0, 255 * 14.51 / 30}, "radial halfway")
	near(t, at(&c, rad, cx + 40, cy), {0, 0, 255}, "radial past the circle")
	sw := box_of(&c, node_rect(ui, 2))
	for q in ([?]struct {
		dx, dy: int,
		t:      f32,
	}{{14, -15, 0.125}, {-15, -15, 0.375}, {-15, 14, 0.625}, {14, 14, 0.875}}) {
		near(t, at(&c, sw, cx + q.dx, cy + q.dy), {255 * (1 - q.t), 0, 255 * q.t}, fmt.tprintf("sweep at (%d, %d)", q.dx, q.dy), 3)
	}
}

// Transforms: a quarter turn counter-clockwise about (500, 300) puts R3 where
// R4 is, a translation moves a rectangle as R5 is placed, a uniform scale of
// 0.5 gives a 20 px square, and a skew of 45deg (counter-clockwise: the
// top moves left) makes the square's top row start 40 px left of its bottom
// row. Compared against the rectangles drawn plainly at the places they
// should land.
@(test)
colr_v1_transforms :: proc(t: ^testing.T) {
	ui := colr_ui(t, paint_font(), {6, 7, 8, 9, 15, 16})
	defer gler.destroy(ui)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	rel :: proc(ui: ^gler.UI, k: int, b: Box) -> [4]int {
		r := node_rect(ui, k)
		return {b.x0 - int(r.x), b.y0, b.x1 - int(r.x), b.y1}
	}
	turned := box_of(&c, node_rect(ui, 0), RED)
	plain := box_of(&c, node_rect(ui, 1), RED)
	testing.expectf(t, turned.n == 900 && rel(ui, 0, turned) == rel(ui, 1, plain), "turned %v, rectangle %v", rel(ui, 0, turned), rel(ui, 1, plain))
	moved := box_of(&c, node_rect(ui, 2), RED)
	placed := box_of(&c, node_rect(ui, 3), RED)
	testing.expectf(t, moved.n == 1600 && rel(ui, 2, moved) == rel(ui, 3, placed), "translated %v, rectangle %v", rel(ui, 2, moved), rel(ui, 3, placed))
	scaled := box_of(&c, node_rect(ui, 4), RED)
	testing.expectf(t, scaled.n == 400 && scaled.x0 == int(node_rect(ui, 4).x), "scaled: %v", scaled)
	skewed := box_of(&c, node_rect(ui, 5), RED)
	row_left :: proc(c: ^raster.Canvas, y, x0, x1: int) -> int {
		for x in x0 ..< x1 do if raster.pixel(c, x, y) == RED do return x
		return -1
	}
	top := row_left(&c, skewed.y0 + 1, skewed.x0, skewed.x1)
	bottom := row_left(&c, skewed.y1 - 1, skewed.x0, skewed.x1)
	testing.expectf(t, bottom - top >= 36 && bottom - top <= 40, "the skewed square's top row starts %d px left of its bottom row (want about 40: %v)", bottom - top, skewed)
}

// Composites combine a source with a backdrop on a canvas of their own: R0
// red SrcIn R1 blue leaves the 20 px square both cover, in red; Xor leaves
// the parts only one covers (1200 px each); Multiply keeps each color alone
// and blends the overlap, red times blue, to black.
@(test)
colr_v1_composites :: proc(t: ^testing.T) {
	ui := colr_ui(t, paint_font(), {10, 11, 12})
	defer gler.destroy(ui)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	r := node_rect(ui, 0)
	srcin_red, srcin_blue := box_of(&c, r, RED), box_of(&c, r, BLUE)
	testing.expectf(t, srcin_red.n == 400 && srcin_blue.n == 0, "SrcIn: %d red, %d blue px", srcin_red.n, srcin_blue.n)
	xor_red, xor_blue := box_of(&c, node_rect(ui, 1), RED), box_of(&c, node_rect(ui, 1), BLUE)
	testing.expectf(t, xor_red.n == 1200 && xor_blue.n == 1200, "Xor: %d red, %d blue px", xor_red.n, xor_blue.n)
	m := node_rect(ui, 2)
	black := box_of(&c, m, [4]u8{0, 0, 0, 255})
	mred, mblue := box_of(&c, m, RED), box_of(&c, m, BLUE)
	testing.expectf(t, black.n == 400 && mred.n == 1200 && mblue.n == 1200, "Multiply: %d black, %d red, %d blue px", black.n, mred.n, mblue.n)
}

// A clip box cuts the glyph (the 40 px square is 30 px wide and tall), a
// PaintColrGlyph draws another base glyph's graph.
@(test)
colr_v1_clip_box_and_colr_glyph :: proc(t: ^testing.T) {
	ui := colr_ui(t, paint_font(), {13, 14, 1})
	defer gler.destroy(ui)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	clipped := box_of(&c, node_rect(ui, 0), RED)
	testing.expectf(t, clipped.n == 900 && clipped.x1 - clipped.x0 == 30 && clipped.y1 - clipped.y0 == 30, "clipped: %v", clipped)
	reused, original := box_of(&c, node_rect(ui, 1)), box_of(&c, node_rect(ui, 2))
	testing.expectf(t, reused.n == original.n && reused.n > 0 && reused.y1 - reused.y0 == original.y1 - original.y0, "reused %v, original %v", reused, original)
}

// --- sbix ----------------------------------------------------------------------

// An 'sbix' table of one strike (ppem 20) with: glyph 1 a 20 × 20 red PNG at
// origin offset (5, 3), glyph 3 a 'dupe' of glyph 1, glyph 4 a JPEG-less record
// of an unknown type (no image); `strikes_extra`: another strike of ppem
// 40 with glyph 1 a 40 × 40 blue PNG at origin offset (0, 0).
@(private = "file")
sbix_table :: proc(extra_strike: bool) -> []byte {
	NUM_GLYPHS :: SHAPE + len(RECTS)
	record :: proc(b: ^[dynamic]byte, ox, oy: int, kind: string, data: []byte) {
		synthetic_put16(b, ox & 0xFFFF)
		synthetic_put16(b, oy & 0xFFFF)
		append(b, ..transmute([]byte)kind)
		append(b, ..data)
	}
	Rec :: struct {
		g:    int,
		data: []byte,
	}
	strike :: proc(ppem: int, records: []Rec) -> []byte {
		offsets := synthetic_buf(4 * NUM_GLYPHS + 8)
		body := synthetic_buf(256)
		head := 4 + 4 * (NUM_GLYPHS + 1)
		for g in 0 ..= NUM_GLYPHS {
			synthetic_put32(&offsets, head + len(body))
			for rec in records do if rec.g == g do append(&body, ..rec.data)
		}
		out := synthetic_buf(512)
		synthetic_put16(&out, ppem)
		synthetic_put16(&out, 72)
		append(&out, ..offsets[:])
		append(&out, ..body[:])
		return out[:]
	}
	r1, r3, r4 := synthetic_buf(256), synthetic_buf(16), synthetic_buf(16)
	record(&r1, 5, 3, "png ", synthetic_solid_png(20, 20, RED))
	record(&r3, 0, 0, "dupe", {0, 1})
	record(&r4, 0, 0, "tiff", {0, 0, 0, 0})
	first := strike(20, {{1, r1[:]}, {3, r3[:]}, {4, r4[:]}})
	r2 := synthetic_buf(256)
	record(&r2, 0, 0, "png ", synthetic_solid_png(40, 40, BLUE))
	second := strike(40, {{1, r2[:]}})
	n := 2 if extra_strike else 1
	out := synthetic_buf(1024)
	synthetic_put16(&out, 1)
	synthetic_put16(&out, 1)
	synthetic_put32(&out, n)
	synthetic_put32(&out, 8 + 4 * n)
	if extra_strike do synthetic_put32(&out, 8 + 4 * n + len(first))
	append(&out, ..first)
	if extra_strike do append(&out, ..second)
	return out[:]
}

// Where the baseline lies near node rect `r` (the bottom of its black
// reference square U+E020, 40 units tall, sitting on it).
@(private = "file")
baseline_of :: proc(c: ^raster.Canvas, r: gler.Rect) -> int {
	return box_of(c, r, [4]u8{0, 0, 0, 255}).y1
}

// sbix: the strike best for the size (the smallest with a ppem of at least
// that, else the largest) is drawn, its PNG's bottom left corner at the
// origin offset from the pen on the baseline (y up), scaled by size / ppem;
// a 'dupe' glyph shows the image of the glyph it names; a glyph of an unknown
// graphic type has none and is drawn as its outline.
@(test)
sbix_glyphs_draw_their_strike_at_the_origin_offset :: proc(t: ^testing.T) {
	font := color_font({"sbix"}, {sbix_table(false)})
	ui := gler.create({size = {800, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	testing.expect(t, gler.add_font(ui, "C", font) == "")
	gler.add_stylesheet(ui, "t.css", `
#root { background: #ffffff }
text { position: absolute; top: 20px; font-family: C; font-size: 20px; line-height: 20px; color: #000000 }
#a { left: 20px }
#b { left: 120px; font-size: 40px; line-height: 40px }
#c { left: 220px }
#d { left: 320px }
#ra { left: 420px }
#rb { left: 520px; font-size: 40px; line-height: 40px }
`)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.text("\uE001", id = "a"), gler.text("\uE001", id = "b"), gler.text("\uE003", id = "c"), gler.text("\uE004", id = "d"),
		gler.text("\uE020", id = "ra"), gler.text("\uE020", id = "rb"),
	}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	for case_ in ([?]struct {
		id:       string,
		size, ox: int, // the node's font size, the offset's px
	}{{"a", 20, 5}, {"b", 40, 10}}) {
		r := gler.rect(ui, gler.find(ui, case_.id))
		red := box_of(&c, r, RED)
		base := baseline_of(&c, gler.rect(ui, gler.find(ui, "ra" if case_.id == "a" else "rb")))
		testing.expectf(t, red.n == case_.size * case_.size && red.x1 - red.x0 == case_.size, "%s: %v", case_.id, red)
		testing.expectf(t, red.x0 - int(r.x) == case_.ox, "%s: the image starts %d px right of the pen, want %d", case_.id, red.x0 - int(r.x), case_.ox)
		// The image's bottom edge is 3 units (scaled) above the baseline.
		testing.expectf(t, base - red.y1 == 3 * case_.size / 20, "%s: the image ends %d px above the baseline, want %d", case_.id, base - red.y1, 3 * case_.size / 20)
	}
	dupe := box_of(&c, gler.rect(ui, gler.find(ui, "c")), RED)
	testing.expectf(t, dupe.n == 400 && dupe.x0 - int(gler.rect(ui, gler.find(ui, "c")).x) == 5, "dupe: %v", dupe)
	// Glyph 4's record is of a type Gler does not draw, and the glyph has no
	// outline either: nothing.
	nothing := box_of(&c, gler.rect(ui, gler.find(ui, "d")))
	testing.expectf(t, nothing.n == 0, "a record of an unknown type draws %d px", nothing.n)
}

// With two strikes the largest is the one drawn, scaled to the size (as
// CBDT's: its image is decoded once and area-averaged down): blue, at 10px
// 10 px wide.
@(test)
sbix_scales_its_largest_strike_to_the_size :: proc(t: ^testing.T) {
	font := color_font({"sbix"}, {sbix_table(true)})
	ui := gler.create({size = {800, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	testing.expect(t, gler.add_font(ui, "C", font) == "")
	gler.add_stylesheet(ui, "t.css", `
#root { background: #ffffff }
text { position: absolute; top: 20px; font-family: C; color: #000000 }
#s10 { left: 20px; font-size: 10px; line-height: 10px }
#s20 { left: 120px; font-size: 20px; line-height: 20px }
#s30 { left: 220px; font-size: 30px; line-height: 30px }
#s40 { left: 320px; font-size: 40px; line-height: 40px }
`)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.text("\uE001", id = "s10"), gler.text("\uE001", id = "s20"), gler.text("\uE001", id = "s30"), gler.text("\uE001", id = "s40"),
	}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	for want in ([?]struct {
		id:    string,
		color: [4]u8,
		side:  int,
	}{{"s10", BLUE, 10}, {"s20", BLUE, 20}, {"s30", BLUE, 30}, {"s40", BLUE, 40}}) {
		b := box_of(&c, gler.rect(ui, gler.find(ui, want.id)), want.color)
		testing.expectf(t, b.x1 - b.x0 == want.side && b.y1 - b.y0 == want.side && b.n == want.side * want.side, "%s: %v, want a %d px square", want.id, b, want.side)
	}
}

// Both renderers draw COLR glyphs (gradients, composites, the text color,
// opacity and a text shadow, which is the glyph's silhouette) and sbix
// glyphs as the same pixels. Skipped without a GPU adapter.
@(test)
colr_gpu_matches_cpu :: proc(t: ^testing.T) {
	ui := colr_ui(t, paint_font(), {1, 3, 4, 5, 10, 11, 14}, {MAGENTA, MAGENTA, MAGENTA, MAGENTA, MAGENTA, MAGENTA, MAGENTA})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "more.css", `
#n1 { opacity: 0.6 }
#n2 { text-shadow: 6px 8px 3px #4488ff }
#n6 { transform: rotate(7deg) }
`)
	gpu_matches_cpu(t, ui, "COLR glyphs", tolerance = 3)
}

// A color font for emoji character `cp` (glyph 1: a 40 px red square at 100px
// in version 0 layers), for the tests of system fallback.
synthetic_colr_emoji_font :: proc(cp: rune) -> []byte {
	b := synthetic_buf(32)
	for v in ([?]int{0, 1}) do synthetic_put16(&b, v)
	synthetic_put32(&b, 14)
	synthetic_put32(&b, 14 + 6)
	synthetic_put16(&b, 1)
	for v in ([?]int{1, 0, 1, SHAPE, 0}) do synthetic_put16(&b, v)
	return color_font({"COLR", "CPAL"}, {b[:], cpal_table()}, cp)
}

// An author's COLR font in the family list draws the emoji (not the first
// family, Inter, which has none), as a color bitmap font does.
@(test)
colr_font_in_the_family_list_draws_emoji :: proc(t: ^testing.T) {
	ui := gler.create({size = {400, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	testing.expect(t, gler.add_font(ui, "Emo", synthetic_colr_emoji_font(0x1F600)) == "")
	gler.add_stylesheet(ui, "t.css", `#root { background: #ffffff } #t { position: absolute; left: 20px; top: 20px; font-size: 100px; line-height: 100px; color: #000000; font-family: Inter, Emo }`)
	gler.mount(ui, gler.col(id = "root", children = {gler.text("\U0001F600", id = "t")}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	red := box_of(&c, gler.rect(ui, gler.find(ui, "t")), RED)
	testing.expectf(t, red.n == 1600, "%d red px, want a 40 px square", red.n)
}

// Tables that are damaged or hostile are left unused or draw nothing, within
// limits: a COLR table too short to read leaves the font loading (as its
// outlines, empty here), a glyph that names itself with PaintColrGlyph, a
// layer list whose first layer is the PaintColrLayers that names it, a
// translation that needs a canvas wider than a glyph may be, and a color
// line with no stops all draw nothing, and promptly.
@(test)
colr_damaged_and_hostile_tables_draw_nothing :: proc(t: ^testing.T) {
	p: Paints
	p.b = make([dynamic]byte, context.temp_allocator)
	p.layers = make([dynamic]int, context.temp_allocator)
	p.bases = make([dynamic][2]int, context.temp_allocator)
	p.clips = make([dynamic][5]int, context.temp_allocator)
	p.boxes = make([dynamic][4]int, context.temp_allocator)
	{
		at := len(p.b)
		append(&p.b, 11)
		put16_at(&p, 1)
		append(&p.bases, [2]int{1, at})
	}
	{
		at := len(p.b)
		append(&p.b, 1, 1)
		synth32(&p.b, 0)
		append(&p.layers, at)
		append(&p.bases, [2]int{2, at})
	}
	append(&p.bases, [2]int{3, p_wrap(&p, 14, {32000, 0}, r0_red)})
	{
		// A linear gradient whose color line has no stops.
		at := len(p.b)
		append(&p.b, 4)
		off24(&p)
		for _ in 0 ..< 6 do put16_at(&p, 0)
		child_of(&p, at, 1, len(p.b))
		append(&p.b, 0, 0, 0)
		append(&p.bases, [2]int{4, p_rect_with(&p, 2, at)})
	}
	ui := colr_ui(t, colr_font(colr_v1(&p)), {1, 2, 3, 4})
	defer gler.destroy(ui)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	for k in 0 ..< 4 {
		b := box_of(&c, node_rect(ui, k))
		testing.expectf(t, b.n == 0, "glyph %d draws %d px", k + 1, b.n)
	}
	// Cut off: the font loads, and draws the glyphs it has (nothing in color).
	whole := colr_v0()
	for cut in ([?]int{0, 2, 13, 20, 30}) {
		font := colr_font(whole[:cut])
		testing.expect(t, gler.add_font(ui, fmt.tprintf("Cut%d", cut), font) == "")
	}
}

// Real color fonts, when the machine has one (a path in GLER_COLR_FONTS, a
// list separated by ':', or the usual places): every glyph of a COLR or
// sbix font that has color draws in more than the text color.
@(test)
colr_real_fonts_draw_in_color :: proc(t: ^testing.T) {
	paths := make([dynamic]string, context.temp_allocator)
	if list, ok := os.lookup_env("GLER_COLR_FONTS", context.temp_allocator); ok {
		for part in strings.split(list, ":", context.temp_allocator) do if part != "" do append(&paths, part)
	}
	known := [?]string {
		"/usr/share/fonts/truetype/twemoji/Twemoji.Mozilla.ttf", "/usr/share/fonts/twemoji/Twemoji.Mozilla.ttf", "/usr/share/fonts/TTF/TwemojiMozilla.ttf",
		"/usr/share/fonts/noto/NotoColorEmoji-COLRv1.ttf", "/usr/share/fonts/truetype/noto/NotoColorEmoji-COLRv1.ttf", "/usr/share/fonts/google-noto-color-emoji-fonts/Noto-COLRv1.ttf",
	}
	for path in known do if os.exists(path) do append(&paths, path)
	if len(paths) == 0 {
		log.warn("colr_real_fonts_draw_in_color: no COLR or sbix font found (set GLER_COLR_FONTS=path[:path...]): skipped")
		return
	}
	for path in paths {
		data, err := os.read_entire_file(path, context.temp_allocator)
		if err != nil do continue
		ui := gler.create({size = {400, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
		defer gler.destroy(ui)
		if gler.add_font(ui, "Real", data) != "" {
			testing.expectf(t, false, "%s did not load", path)
			continue
		}
		gler.add_stylesheet(ui, "t.css", `#root { background: #ffffff } #t { position: absolute; left: 20px; top: 20px; font-size: 100px; line-height: 120px; color: #3366cc; font-family: Real }`)
		gler.mount(ui, gler.col(id = "root", children = {gler.text("\U0001F600\U0001F389", id = "t")}))
		c := gler.render(ui)
		defer raster.destroy_canvas(&c)
		colors := make(map[[3]u8]int, context.temp_allocator)
		for p in c.pixels do if p[3] == 255 do colors[raster.unpremultiply(p).rgb] += 1
		testing.expectf(t, len(colors) > 20, "%s: %d distinct colors in two emoji", path, len(colors))
	}
}

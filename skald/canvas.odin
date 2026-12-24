package skald

import "core:math"
import css "css"
import raster "raster"

// Canvases: images the app draws into. A canvas is a w × h image of pixels
// of its own (add_rgba_image), shown by `canvas(name)` nodes, or by any
// image node, background or border image naming it: CSS sizes it
// (object-fit, as an <img> or an HTML <canvas>), it is sampled from its mip
// chain when drawn smaller, and both renderers draw it alike. The app draws
// into it with the procedures below, on the CPU, at once (the same
// rasterizer as everything else), or writes its pixels itself
// (`canvas_pixels`, then `canvas_changed`). Each change is in place: the
// canvas shows it from the next frame on, which draws again only the boxes
// showing it, and the GPU uploads only the rect that changed (as
// update_rgba_image's). While it does not change, nothing of it is drawn
// again or uploaded. Coordinates are canvas px from its top left; colors
// straight alpha.

// A canvas to draw into: from `add_canvas` or `find_canvas`. It stays valid
// while its UI lives (add_image or add_rgba_image on its name puts other
// pixels in it); the zero value draws nothing.
Canvas :: struct {
	ui:    ^UI,
	image: ^raster.Image,
}

// A node showing the canvas `name` (an image node, as `image(name)`): make
// the canvas with `add_canvas` before mounting it.
canvas :: proc(name: string, id := "", class := "", tooltip := "", label := "", labelled_by := "", ref: ^Node = nil) -> Desc {
	return image(name, id, class, tooltip, label, labelled_by, ref)
}

// Makes the canvas `name`, w × h px, transparent (again, when there is
// one: what shows it shows the new one). Returns an error message for a
// size that cannot be (add_rgba_image), "" when made.
@(require_results)
add_canvas :: proc(ui: ^UI, name: string, w, h: int) -> (Canvas, string) {
	if err := add_rgba_image(ui, name, w, h, nil); err != "" do return {}, err
	return {ui, ui.images[name]}, ""
}

// The canvas named `name`: any image registered under it (add_canvas,
// add_rgba_image, add_image) but a GPU canvas. False when there is none.
find_canvas :: proc(ui: ^UI, name: string) -> (Canvas, bool) {
	p, ok := ui.images[name]
	if !ok || p.w == 0 || p.drawn != nil do return {}, false
	return {ui, p}, true
}

// Fills the whole canvas with `color` (transparent by default).
canvas_clear :: proc(c: Canvas, color := Color{}) {
	if !canvas_ok(c) do return
	p := raster.premultiply(color, 1)
	px := [4]u8{u8(p[0] * 255 + 0.5), u8(p[1] * 255 + 0.5), u8(p[2] * 255 + 0.5), u8(p[3] * 255 + 0.5)}
	for &dst in c.image.pixels[:c.image.w * c.image.h] do dst = px
	image_touched(c.ui, c.image, {0, 0, c.image.w, c.image.h})
}

// Draws the rect `r` in `color` over what is there, its corners rounded by
// `radius`, with a border `border` px wide inside it in `border_color`;
// edges anti-aliased as a box's.
canvas_rect :: proc(c: Canvas, r: Rect, color: Color, radius: f32 = 0, border: f32 = 0, border_color := Color{}) {
	t, ok := canvas_target(c)
	if !ok do return
	rad := [2]f32{radius, radius}
	raster.fill_box(&t, raster.Box {
		rect = raster.Rect(r),
		radii = {rad, rad, rad, rad},
		border = {border, border, border, border},
		fill = color,
		border_colors = {border_color, border_color, border_color, border_color},
		opacity = 1,
	})
	canvas_touched(c, raster.Rect(r))
}

// Draws a line `width` px wide from `from` to `to` (square ends at the two
// points) in `color`.
canvas_line :: proc(c: Canvas, from, to: [2]f32, color: Color, width: f32 = 1) {
	t, ok := canvas_target(c)
	if !ok || from == to || !(width > 0) do return
	d := to - from
	n := [2]f32{-d.y, d.x} * (width / 2 / math.sqrt(d.x * d.x + d.y * d.y))
	q := [4][2]f32{from + n, to + n, to - n, from - n}
	edges: [4][4]f32
	for k in 0 ..< 4 do edges[k] = {q[k].x, q[k].y, q[(k + 1) % 4].x, q[(k + 1) % 4].y}
	raster.fill_polygon(&t, edges[:], false, color, 1)
	canvas_touched(c, raster.edges_bounds(edges[:]))
}

// Fills the SVG path data `path` (as CSS's path(): every command, each
// subpath closed) in `color`, by the nonzero rule or `evenodd`, its
// coordinates times `scale` (negative: turned half around) from `at`; curves are flattened within 1/8 px
// at that scale. Returns an error message for path data that does not
// parse (nothing is drawn then), "" when drawn.
@(require_results)
canvas_path :: proc(c: Canvas, path: string, color: Color, at := [2]f32{}, scale: f32 = 1, evenodd := false) -> string {
	t, ok := canvas_target(c)
	if !ok do return ""
	segs, err := parse_path(path)
	if err != "" do return err
	edges := raster.flatten_path(segs, {}, raster.PATH_TOLERANCE / abs(scale) if scale != 0 else raster.PATH_TOLERANCE)
	for &e in edges do e = e * scale + {at.x, at.y, at.x, at.y}
	raster.fill_polygon(&t, edges, evenodd, color, 1)
	canvas_touched(c, raster.edges_bounds(edges))
	return ""
}

// Draws the image `src` (a name given to add_image, add_rgba_image or
// add_canvas, else a file, as `image(src)` takes) stretched over `dest`, at
// `opacity`: sampled from its mip chain when it is drawn smaller. Returns an
// error message when there is no such image, or it is this canvas.
@(require_results)
canvas_image :: proc(c: Canvas, src: string, dest: Rect, opacity: f32 = 1) -> string {
	t, ok := canvas_target(c)
	if !ok do return ""
	img := lookup_image(c.ui, src)
	if img.w == 0 do return "no image to draw"
	if img == c.image do return "a canvas cannot draw itself"
	if img.drawn != nil do return "a GPU canvas has no pixels to draw"
	raster.draw_image(&t, img, raster.Rect(dest), raster.Rect(dest), {}, opacity)
	canvas_touched(c, raster.Rect(dest))
	return ""
}

// Draws one line of `text` in `color`, its font `size` canvas px, with every
// script and emoji a text node shows (UTF-8; a line break shows nothing).
// `align` is the point of the text's box (canvas_text_size) that goes to `at`:
// {0, 0} its top left corner, {0.5, 0.5} its middle, {1, 0.5} the middle of
// its right edge, as a label left of an axis wants. `family` is a CSS
// font-family list; "" is the window's.
//
// A canvas is pixels: for sharp text on a dense screen make it as much larger
// (`window_scale`) and let CSS size it. Text to
// select, or for assistive technology, is a text node beside or over it.
canvas_text :: proc(c: Canvas, text: string, at: [2]f32, color: Color, size: f32 = 14, align := [2]f32{}, weight: u16 = 400, italic := false, family := "") {
	px := limit_font_size(size) // (0 for NaN)
	t, ok := canvas_target(c)
	if !ok || text == "" || px == 0 do return
	s := canvas_style(c.ui, px, weight, italic, family)
	box, ascent := canvas_text_box(c.ui, &s, text)
	x, y := at.x - align.x * box.x, at.y - align.y * box.y
	face := style_face(c.ui, &s)
	draw := make([dynamic]Draw_Cmd, context.temp_allocator)
	// What shows is the canvas: the glyphs, and a huge one's tiles, outside it
	// are left out (paint_visible).
	ps := Paint_State{xf = raster.IDENTITY}
	was, window := c.ui.paint_ps, c.ui.paint_window
	c.ui.paint_ps, c.ui.paint_window = &ps, {0, 0, f32(t.w), f32(t.h)}
	defer c.ui.paint_ps, c.ui.paint_window = was, window
	paint_line(c.ui, face, px, text, x, y + ascent, color, 1, &draw, style_run(c.ui, face, &s))
	for cmd in draw {
		r: raster.Rect
		#partial switch d in cmd {
		case Draw_Glyph:
			raster.blend_mask(&t, int(d.x), int(d.y), int(d.w), int(d.h), d.alpha, d.color, d.opacity, d.blurred, d.device)
			r = {f32(d.x), f32(d.y), f32(d.w), f32(d.h)}
		case Draw_Image: // a color emoji
			r = raster.Rect(d.dest)
			raster.draw_image(&t, d.image, r, raster.Rect(d.mask), d.radii, d.opacity)
		case:
			continue
		}
		canvas_touched(c, r)
	}
}

// The size of the box `canvas_text` puts `text` in: its width, and the font's
// ascent and descent together.
canvas_text_size :: proc(c: Canvas, text: string, size: f32 = 14, weight: u16 = 400, italic := false, family := "") -> [2]f32 {
	px := limit_font_size(size)
	if px == 0 || c.ui == nil do return {}
	s := canvas_style(c.ui, px, weight, italic, family)
	box, _ := canvas_text_box(c.ui, &s, text)
	return box
}

@(private = "file")
canvas_style :: proc(ui: ^UI, size: f32, weight: u16, italic: bool, family: string) -> Style {
	// The window's font as its style has it now: before the first frame, or after
	// a sheet came, it is not worked out yet.
	if family == "" && ui.dirty & {.Style, .Nodes} != {} do update(ui)
	s := initial_style(.Text)
	s.font = ui.nodes[ui.root].style.font
	s.font_size, s.font_weight = size, weight
	if italic do s.font_style, s.oblique_angle = .Italic, DEFAULT_OBLIQUE
	if family != "" {
		value := make([dynamic]Prop_Value, context.temp_allocator)
		errors := make([dynamic]css.Error, context.temp_allocator)
		toks := css.tokenize(family, &errors, context.temp_allocator) // (its last one is the end)
		if parse_font_family(ui, toks[:len(toks) - 1], &value) == "" do if id, ok := value[0].value.(Keyword); ok do s.font = Font_Id(id)
	}
	return s
}

@(private = "file")
canvas_text_box :: proc(ui: ^UI, s: ^Style, text: string) -> (box: [2]f32, ascent: f32) {
	index := style_face(ui, s)
	face := ui.fonts.faces[index]
	k := face.em_scale * s.font_size
	ascent = math.round(face.ascent * k)
	return {line_width(ui, face, k, text, style_run(ui, index, s).opts), ascent + math.round(-face.descent * k)}, ascent
}

// The canvas's pixels to write directly: w × h, row-major from the top
// left, premultiplied RGBA8 (a color's channels times its alpha). Report
// what was written with `canvas_changed`. Valid until the canvas is made
// again (add_canvas, add_rgba_image, add_image on its name).
canvas_pixels :: proc(c: Canvas) -> (pixels: [][4]u8, w, h: int) {
	if !canvas_ok(c) do return nil, 0, 0
	return c.image.pixels[:c.image.w * c.image.h], c.image.w, c.image.h
}

// The pixels in `r` (canvas px) were written through `canvas_pixels`: the
// canvas shows them from the next frame on.
canvas_changed :: proc(c: Canvas, r: Rect) {
	if !canvas_ok(c) do return
	canvas_touched(c, raster.Rect(r))
}

@(private)
canvas_ok :: proc(c: Canvas) -> bool {
	return c.ui != nil && c.image != nil && c.image.w > 0 && len(c.image.pixels) >= c.image.w * c.image.h
}

// The rasterizer's canvas over `c`'s pixels.
@(private)
canvas_target :: proc(c: Canvas) -> (raster.Canvas, bool) {
	if !canvas_ok(c) do return {}, false
	return raster.Canvas{w = c.image.w, h = c.image.h, pixels = c.image.pixels, xf = raster.IDENTITY, inv = raster.IDENTITY}, true
}

// `r` (and its anti-aliased edge px) of `c` changed.
@(private)
canvas_touched :: proc(c: Canvas, r: raster.Rect) {
	x0, y0 := raster.px_floor(r.x) - 1, raster.px_floor(r.y) - 1
	x1, y1 := raster.px_ceil(r.x + r.w) + 1, raster.px_ceil(r.y + r.h) + 1
	image_touched(c.ui, c.image, {x0, y0, x1, y1})
}

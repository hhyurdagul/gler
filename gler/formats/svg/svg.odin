// SVG images, opted into: importing this package registers the format, so
// `image(src)`, `add_image`, `background-image`, `mask-image` and the rest
// read .svg files too. An app that does not import it carries no SVG
// reader, and its SVG files are not loaded ("format not enabled: import
// gler/formats/svg").
//
//	import _ "gler/formats/svg"
//
// An SVG image is drawn on the CPU with gler/raster at the size it shows
// at (raster.vector_raster), so it stays sharp at any size, and both
// renderers then draw it as the pixels of any image. Its natural size is
// the root's width and height (px, pt, mm...; one missing follows the
// viewBox's aspect ratio), else its viewBox's size, else 300 × 150; an
// image node, background or mask of another size draws it again there,
// its viewBox mapped by preserveAspectRatio. `currentColor` is the CSS
// `color` of the node that draws it (black where none does: a cursor,
// border-image).
//
// Read: the root (width, height, viewBox, preserveAspectRatio); g, a,
// switch (its first child), defs, use (of elements, symbols and nested svg
// elements in the same file), nested svg (cut to its viewport where it
// stays a rect); path (every command, arcs too), rect (rx, ry), circle,
// ellipse, line, polyline, polygon; fill, stroke, stroke-width,
// stroke-linecap, stroke-linejoin, stroke-miterlimit, stroke-dasharray,
// stroke-dashoffset, pathLength, fill-rule, opacity (group opacity),
// fill-opacity, stroke-opacity, color, display, visibility; transform (matrix,
// translate, scale, rotate, skewX, skewY); linearGradient and
// radialGradient (stops, gradientUnits, gradientTransform, spreadMethod,
// fx, fy, fr, href); colors (hex, rgb(), hsl(), names, currentColor);
// presentation attributes and the `style` attribute's declarations.
// Not read, and skipped without harm: text, raster images, clipPath, mask,
// filter, pattern, marker, `<style>` sheets, scripts, animation, and
// references to other files. Malformed XML does not load, as in a browser
// ("damaged SVG image: ..."); other errors leave what they touch undrawn.
package gler_svg

import "base:runtime"
import "core:fmt"
import raster "../../raster"

@(init, private)
register :: proc "contextless" () {
	raster.register_image_format({"svg", raster.svg_sniff, decode, render})
}

// The natural size of the SVG `data` (Image_Samples.w, h; no pixels).
decode :: proc(data: []byte, allocator: runtime.Allocator) -> (raster.Image_Samples, string) {
	doc, err := parse_xml(data)
	if err != "" do return {}, fmt.tprintf("damaged SVG image (%s)", err)
	root := &doc.elements[0]
	if root.name != "svg" do return {}, fmt.tprintf("not an SVG image (its root is <%s>)", root.name)
	size := natural_size(root)
	w, h := raster.px_round(size.x), raster.px_round(size.y)
	return {w = max(w, 1), h = max(h, 1), channels = 4, depth = 8}, ""
}

// The root's size in px: width and height (not percentages), one missing
// taken from the viewBox's aspect ratio, both from its size; 300 × 150
// without either.
@(private)
natural_size :: proc(root: ^Element) -> [2]f32 {
	get :: proc(e: ^Element, name: string) -> (f32, bool) {
		v, has := attr(e, name)
		if !has do return 0, false
		for c in v do if c == '%' do return 0, false
		l, ok := parse_length(v, 0)
		return l, ok && l > 0
	}
	w, has_w := get(root, "width")
	h, has_h := get(root, "height")
	vb, has_vb := view_box(root)
	switch {
	case has_w && has_h:
	case has_w && has_vb: h = w * vb[3] / vb[2]
	case has_h && has_vb: w = h * vb[2] / vb[3]
	case has_vb: w, h = vb[2], vb[3]
	case:
		if !has_w do w = 300
		if !has_h do h = 150
	}
	return {clamp(w, 1, MAX_COORD), clamp(h, 1, MAX_COORD)}
}

// The SVG `data` drawn at w × h px (premultiplied RGBA8, made with
// `allocator`), `color` its currentColor; whether it painted with it.
render :: proc(data: []byte, w, h: int, color: [4]u8, allocator: runtime.Allocator) -> (pixels: [][4]u8, uses_color: bool, err: string) {
	if w <= 0 || h <= 0 do return nil, false, fmt.tprintf("an SVG image drawn at %dx%d", w, h)
	doc, perr := parse_xml(data)
	if perr != "" do return nil, false, fmt.tprintf("damaged SVG image (%s)", perr)
	root := &doc.elements[0]
	if root.name != "svg" do return nil, false, fmt.tprintf("not an SVG image (its root is <%s>)", root.name)
	pixels = make([][4]u8, w * h, allocator)
	ctx := Ctx {
		doc    = &doc,
		w      = w,
		h      = h,
		target = pixels,
		box    = {w, h, 0, 0},
		alpha  = 1,
		clip   = {0, 0, w, h},
		color  = color,
	}
	ctx.ids = make(map[string]i32, 16, context.temp_allocator)
	ctx.stops = make(map[i32][]Stop, 8, context.temp_allocator)
	for &e, k in doc.elements {
		if id, ok := attr(&e, "id"); ok && id not_in ctx.ids do ctx.ids[id] = i32(k)
	}
	ctx.out = make([dynamic][4]f32, 0, 256, context.temp_allocator)
	ctx.pts = make([dynamic][2]f32, 0, 64, context.temp_allocator)
	ctx.corners = make([dynamic]bool, 0, 64, context.temp_allocator)
	ctx.poly = make([dynamic][2]f32, 0, 64, context.temp_allocator)
	ctx.dash_pts = make([dynamic][2]f32, 0, 64, context.temp_allocator)
	ctx.dash_flags = make([dynamic]bool, 0, 64, context.temp_allocator)
	ctx.dash_lens = make([dynamic]f32, 0, 8, context.temp_allocator)
	// The root's viewport is the image; without a viewBox its natural
	// size is stretched over it, as in browsers.
	natural := natural_size(root)
	vb, has_vb := view_box(root)
	if !has_vb {
		if has_view_box(root) do return pixels, false, "" // a viewBox of no area: nothing drawn
		vb = {0, 0, natural.x, natural.y}
	}
	xf := view_box_transform(vb, {f32(w), f32(h)}, attr_or(root, "preserveAspectRatio") if has_vb else "none")
	base := initial_style(color)
	st := element_style(root, &base, {vb[2], vb[3]})
	if st.display_none do return pixels, false, ""
	if t, has := attr(root, "transform"); has {
		if tm, ok := parse_transform(t); ok do xf = raster.affine_mul(tm, xf)
	}
	g := begin_group(&ctx, st.opacity)
	draw_children(&ctx, 0, &st, xf, {vb[2], vb[3]})
	end_group(&ctx, g, st.opacity)
	return pixels, ctx.uses_color, ""
}

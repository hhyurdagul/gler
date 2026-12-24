package skald

import "base:intrinsics"
import "base:runtime"
import "core:math"
import "core:mem"
import raster "raster"
import stbtt "vendor:stb/truetype"

// A color glyph's image at a font size: a bitmap font's (CBDT, sbix)
// area-averaged down from its largest strike, decoded once, with that
// strike's metrics, or a COLR glyph (`vector`) rendered at the size, with
// the offset of its top left from the pen.
@(private)
Color_Glyph :: struct {
	image:  ^raster.Image,
	strike: Cbdt_Glyph,
	origin: [2]i32, // vector: the image's top left from the pen on the baseline, px (y down)
	vector: bool,
	fg:     bool, // vector, no image: the glyph paints with the text color, so its images are cached by color (Glyph_Key.fg)
	used:   u64, // the frame that last drew it (cache eviction)
}

// The color glyph `g` of face `face_index` at `size` px, for text of color
// `fg` (only a COLR glyph that paints with it depends on it).
@(private)
color_glyph :: proc(ui: ^UI, face_index: int, g: i32, size: f32, fg: Color) -> (Color_Glyph, bool) {
	face := ui.fonts.faces[face_index]
	if .Colr in face.colors && colr_has(&face.colr, int(g)) do return colr_color_glyph(ui, face_index, g, size, fg)
	return bitmap_color_glyph(ui, face_index, g, size)
}

@(private)
colr_color_glyph :: proc(ui: ^UI, face_index: int, g: i32, size: f32, fg: Color) -> (Color_Glyph, bool) {
	probe := Glyph_Key{face = u16(face_index), glyph = g, size = glyph_size_key(size)}
	if probe.size == 0 do return {}, false
	cached, hit := color_glyph_cache_get(ui, probe)
	if hit && !cached.fg do return cached, cached.image != nil
	// A glyph that paints with the text color has an image per color (the
	// entry at fg 0 only says so).
	key := probe
	key.fg = u32(fg[0]) | u32(fg[1]) << 8 | u32(fg[2]) << 16 | u32(fg[3]) << 24
	if hit {
		if by_color, found := color_glyph_cache_get(ui, key); found do return by_color, by_color.image != nil
	}
	img, ok := colr_render(ui.fonts.faces[face_index], int(g), size, fg, ui.allocator)
	cg: Color_Glyph
	if ok do cg = Color_Glyph{image = new_clone(img.image, ui.allocator), origin = img.origin, vector = true}
	if ok && img.uses_fg {
		if !hit do color_glyph_cache_put(ui, probe, Color_Glyph{fg = true, vector = true})
		cg = color_glyph_cache_put(ui, key, cg)
	} else {
		cg = color_glyph_cache_put(ui, probe, cg)
	}
	return cg, cg.image != nil
}

// A bitmap font's glyph: 'sbix' first, then CBDT.
@(private)
bitmap_strike :: proc(face: ^Font_Face, g: i32, ppem: f32) -> (Cbdt_Glyph, bool) {
	if .Sbix in face.colors {
		if strike, ok := sbix_glyph(&face.sbix, int(g), ppem); ok do return strike, true
	}
	if .Cbdt in face.colors do return cbdt_glyph(&face.cbdt, int(g), ppem)
	return {}, false
}

@(private)
bitmap_color_glyph :: proc(ui: ^UI, face_index: int, g: i32, size: f32) -> (Color_Glyph, bool) {
	key := Glyph_Key{face = u16(face_index), glyph = g, size = glyph_size_key(size)}
	if cached, ok := color_glyph_cache_get(ui, key); ok do return cached, cached.image != nil
	cg: Color_Glyph
	if key.size == 0 {
		if strike, ok := bitmap_strike(ui.fonts.faces[face_index], g, max(f32)); ok {
			if decoded, err := raster.decode_image(strike.png, MAX_IMAGE_SIDE, ui.allocator); err == "" && decoded.vector != nil {
				raster.delete_image(&decoded, ui.allocator) // a bitmap glyph is pixels: an SVG there is not read
			} else if err == "" {
				// sbix gives the bitmap's bottom edge: the top is its height more.
				if strike.sbix do strike.bearing_y += i32(decoded.h)
				cg = Color_Glyph{image = new_clone(decoded, ui.allocator), strike = strike}
			}
		}
	} else if full, ok := bitmap_color_glyph(ui, face_index, g, 0); ok {
		k := size / full.strike.ppem
		w, h := max(raster.px_round(f32(full.image.w) * k), 1), max(raster.px_round(f32(full.image.h) * k), 1)
		if glyph_fits(w, h) do cg = Color_Glyph{image = new_clone(raster.downscale_image(full.image, w, h, ui.allocator), ui.allocator), strike = full.strike}
	}
	// Each bitmap has a version of its own (raster.next_image_version): an
	// evicted glyph's address comes back for another one, which must not
	// take the old one's texture or atlas slot.
	cg = color_glyph_cache_put(ui, key, cg)
	return cg, cg.image != nil
}

// A font size of `size` physical px as a Glyph_Key's `size` (1/64 px),
// limited to 2^31 (no glyph near that is drawn: a mask or tile that size
// does not fit anything), so a huge or NaN size never leaves the range of a
// u32 (converting out of it traps on the web).
@(private)
glyph_size_key :: proc(size: f32) -> u32 {
	if !(size > 0) do return 0
	return u32(min(size * 64 + 0.5, f32(1 << 31)))
}

// A glyph's alpha mask, slanted by `slant` degrees (synthesized oblique:
// each row shifts right by its height above the baseline times tan(slant),
// split between two pixels), then blurred by `blur` sigma. A color glyph's
// is its bitmap's alpha (text shadows).
@(private)
get_glyph :: proc(ui: ^UI, face_index: int, g: i32, size: f32, sub: u8, slant: i8 = 0, blur: f32 = 0, turn: u8 = 0) -> Glyph {
	key := Glyph_Key{face = u16(face_index), sub_x = sub, slant = slant, turn = turn, glyph = g, size = glyph_size_key(size), blur = glyph_blur_step(blur)}
	if cached, ok := glyph_cache_get(ui, key); ok do return cached
	if key.blur > 0 {
		glyph := blur_glyph(get_glyph(ui, face_index, g, size, sub, slant, 0, turn), glyph_blur_sigma(key.blur), ui.allocator)
		return glyph_cache_put(ui, key, glyph)
	}
	if turn != 0 {
		// Vertical text: the upright mask, a quarter turn.
		glyph := turn_glyph(get_glyph(ui, face_index, g, size, sub, slant), turn, ui.allocator)
		return glyph_cache_put(ui, key, glyph)
	}

	face := ui.fonts.faces[face_index]
	scale := face.em_scale * size
	shift := f32(sub) / 4
	glyph: Glyph
	// A shadow of a color glyph is its image's alpha (COLR and sbix glyphs
	// have outlines too: the image is what shows).
	colored := false
	if face.kind != .Color_Bitmap && glyph_has_color(face, int(g)) {
		if cg, ok := color_glyph(ui, face_index, g, size, {0, 0, 0, 255}); ok {
			glyph, colored = color_glyph_mask(cg, size, ui.allocator), true
		}
	}
	if !colored do switch face.kind {
	case .Glyf, .Variable:
		glyph = rasterize_shape(gvar_glyph_shape(&face.gvar, int(g), face.coords, context.temp_allocator), scale, {shift, 0}, ui.allocator)
	case .Cff:
		glyph = rasterize_shape(cff2_glyph_shape(&face.cff, int(g), face.coords, context.temp_allocator), scale, {shift, 0}, ui.allocator)
	case .Color_Bitmap:
		if cg, ok := color_glyph(ui, face_index, g, size, {0, 0, 0, 255}); ok do glyph = color_glyph_mask(cg, size, ui.allocator)
	}
	if slant != 0 && glyph.w > 0 && glyph.h > 0 do glyph = slant_glyph(glyph, math.tan(f32(slant) * f32(math.PI) / 180), ui.allocator)
	return glyph_cache_put(ui, key, glyph)
}

// Glyph `g` as a transformed text draws it (paint_line under a transform):
// its outline mapped through `xf` (the transform's linear part: a, b, c, d;
// window px per local px) after the slant and the quarter `turn`, and
// rasterized in window px, so its coverage is the true coverage of each
// window px (a mask drawn upright and resampled through the transform is
// blurred where it is stretched and aliased where it is squeezed). `sub`
// is the pen's quarter px offset (x, y) in the window. Empty when the mask
// would not fit MAX_GLYPH_SIDE (the caller draws it the upright way) or
// has no ink. Cached by all of these (Glyph_Key.xf).
@(private)
get_device_glyph :: proc(ui: ^UI, face_index: int, g: i32, size: f32, sub: [2]u8, slant: i8, turn: u8, xf: [4]f32) -> (glyph: Glyph, fits: bool) {
	key := Glyph_Key{face = u16(face_index), sub_x = sub.x, sub_y = sub.y, slant = slant, turn = turn, glyph = g, size = glyph_size_key(size), xf = xf}
	if cached, ok := glyph_cache_get(ui, key); ok do return cached, cached.w >= 0
	face := ui.fonts.faces[face_index]
	verts: []stbtt.vertex
	switch face.kind {
	case .Glyf, .Variable: verts = gvar_glyph_shape(&face.gvar, int(g), face.coords, context.temp_allocator)
	case .Cff:             verts = cff2_glyph_shape(&face.cff, int(g), face.coords, context.temp_allocator)
	case .Color_Bitmap:
	}
	// Font units (y up) to window px (y down) over s: the slant (x moves
	// right by y tan), local y down, the turn, then xf.
	t := glyph_slant_tan(slant)
	r := [4]f32{1, 0, 0, 1} // the turn (a, b, c, d)
	switch turn {
	case 1: r = {0, 1, -1, 0} // (x, y) to (-y, x)
	case 3: r = {0, -1, 1, 0} // (x, y) to (y, -x)
	}
	mul :: proc(m, n: [4]f32) -> [4]f32 {
		return {m[0] * n[0] + m[2] * n[1], m[1] * n[0] + m[3] * n[1], m[0] * n[2] + m[2] * n[3], m[1] * n[2] + m[3] * n[3]}
	}
	b := mul(mul(xf, r), [4]f32{1, 0, t, -1})
	// The points scaled up by k (as far as they fit 16 bits, at most 64),
	// y negated for stb_truetype's flip: rounding them costs at most 1/(2k)
	// of a unit.
	reach: f32 = 1
	for v in verts {
		for q in ([3][2]f32{{f32(v.x), f32(v.y)}, {f32(v.cx), f32(v.cy)}, {f32(v.cx1), f32(v.cy1)}}) {
			reach = max(reach, abs(b[0] * q.x + b[2] * q.y), abs(b[1] * q.x + b[3] * q.y))
		}
	}
	k := min(32000 / reach, 64)
	shape := make([]stbtt.vertex, len(verts), context.temp_allocator)
	conv :: proc(x, y: stbtt.vertex_type, b: [4]f32, k: f32) -> (stbtt.vertex_type, stbtt.vertex_type) {
		px, py := f32(x), f32(y)
		return stbtt.vertex_type(clamp(math.round((b[0] * px + b[2] * py) * k), -32767, 32767)), stbtt.vertex_type(clamp(math.round(-(b[1] * px + b[3] * py) * k), -32767, 32767))
	}
	for v, j in verts {
		shape[j] = v
		shape[j].x, shape[j].y = conv(v.x, v.y, b, k)
		shape[j].cx, shape[j].cy = conv(v.cx, v.cy, b, k)
		shape[j].cx1, shape[j].cy1 = conv(v.cx1, v.cy1, b, k)
	}
	s := face.em_scale * size / k
	glyph = rasterize_shape(shape, s, {f32(sub.x) / 4, f32(sub.y) / 4}, ui.allocator)
	fits = glyph.alpha != nil || len(shape) == 0 || !rasterize_too_large(shape, s, {f32(sub.x) / 4, f32(sub.y) / 4})
	if !fits do glyph = Glyph{w = -1}
	return glyph_cache_put(ui, key, glyph), fits
}

// The bounds of an outline's points (font units, y up).
@(private)
shape_bounds :: proc(verts: []stbtt.vertex) -> (lo, hi: [2]f32) {
	lo, hi = {max(f32), max(f32)}, {min(f32), min(f32)}
	for v in verts {
		pts := [3][2]f32{{f32(v.x), f32(v.y)}, {f32(v.cx), f32(v.cy)}, {f32(v.cx1), f32(v.cy1)}}
		n := 1
		switch stbtt.vmove(v.type) {
		case .vcurve:      n = 2
		case .vcubic:      n = 3
		case .none, .vmove, .vline:
		}
		for p in pts[:n] do lo, hi = {min(lo.x, p.x), min(lo.y, p.y)}, {max(hi.x, p.x), max(hi.y, p.y)}
	}
	return
}

// The outline of glyph `g` (font units, y up) when its mask is too large
// for MAX_GLYPH_SIDE (and so empty: get_glyph leaves it out), else nil. The
// outline's points are 16-bit font units, so no glyph can pass the limit
// below a scale (px per unit) of MAX_GLYPH_SIDE / 65535 (the slant widens a
// mask, so it is always looked at): spaces and the like are not parsed
// again at ordinary sizes.
@(private)
huge_glyph_outline :: proc(face: ^Font_Face, g: i32, scale: f32, slant: i8) -> []stbtt.vertex {
	if slant == 0 && scale * 65535 <= MAX_GLYPH_SIDE do return nil
	verts: []stbtt.vertex
	switch face.kind {
	case .Glyf, .Variable: verts = gvar_glyph_shape(&face.gvar, int(g), face.coords, context.temp_allocator)
	case .Cff:             verts = cff2_glyph_shape(&face.cff, int(g), face.coords, context.temp_allocator)
	case .Color_Bitmap:
	}
	if len(verts) == 0 do return nil
	lo, hi := shape_bounds(verts)
	if raster.px_ceil(hi.x * scale) - raster.px_floor(lo.x * scale) <= 0 || raster.px_ceil(-lo.y * scale) - raster.px_floor(-hi.y * scale) <= 0 do return nil
	return verts
}

@(private)
glyph_slant_tan :: proc(slant: i8) -> f32 {
	return math.tan(f32(slant) * f32(math.PI) / 180) if slant != 0 else 0
}

// An outline (font units, y up) sheared by `t` (x moves right by y times t),
// for synthesized oblique at any size: the 16-bit points are scaled up by `k`
// (as far as they fit, at most 64) so that rounding them to whole units costs
// at most 1/(2k) of a font unit. `k` is 1 for t = 0, and `verts` is returned.
@(private)
shear_shape :: proc(verts: []stbtt.vertex, t: f32) -> (shape: []stbtt.vertex, k: f32) {
	if t == 0 do return verts, 1
	reach: f32 = 1
	for v in verts {
		for p in ([3][2]f32{{f32(v.x), f32(v.y)}, {f32(v.cx), f32(v.cy)}, {f32(v.cx1), f32(v.cy1)}}) {
			reach = max(reach, abs(p.x + p.y * t), abs(p.y))
		}
	}
	k = min(32000 / reach, 64)
	shape = make([]stbtt.vertex, len(verts), context.temp_allocator)
	conv :: proc(x, y, k, t: f32) -> (stbtt.vertex_type, stbtt.vertex_type) {
		return stbtt.vertex_type(clamp(math.round((x + y * t) * k), -32767, 32767)), stbtt.vertex_type(clamp(math.round(y * k), -32767, 32767))
	}
	for v, j in verts {
		shape[j] = v
		shape[j].x, shape[j].y = conv(f32(v.x), f32(v.y), k, t)
		shape[j].cx, shape[j].cy = conv(f32(v.cx), f32(v.cy), k, t)
		shape[j].cx1, shape[j].cy1 = conv(f32(v.cx1), f32(v.cy1), k, t)
	}
	return
}

// A huge glyph's outline as tiles of its mask drawn at `pen` (the glyph's
// origin in the current space, whole px), as one ordinary mask draw each. Only
// the tiles in view (paint_visible) are made, each rasterized by itself, so
// the cost follows the outline's size and the area shown, not the glyph's
// size; the glyph cache keeps them (the tile's index is in the key). A text
// shadow's tiles are rasterized with the blur's reach around them, blurred
// and cut back, so they join without a seam.
@(private)
paint_glyph_tiles :: proc(ui: ^UI, face_index: int, verts: []stbtt.vertex, g: i32, size: f32, pen: [2]i32, sub: u8, slant: i8, turn: u8, blur: f32, color: Color, opacity: f32, out: ^[dynamic]Draw_Cmd) {
	view, shown := paint_visible(ui)
	if !shown do return
	face := ui.fonts.faces[face_index]
	shape, k := shear_shape(verts, glyph_slant_tan(slant))
	s := face.em_scale * size / k // px per point unit
	shift := f32(sub) / 4
	lo, hi := shape_bounds(shape)
	// The upright glyph's pixels (x0..x1, y0..y1 from its pen), then the
	// turned glyph's, as turn_glyph maps them.
	ux0, ux1 := math.floor(lo.x * s + shift), math.ceil(hi.x * s + shift)
	uy0, uy1 := math.floor(-hi.y * s), math.ceil(-lo.y * s)
	bx0, bx1, by0, by1 := ux0, ux1, uy0, uy1
	switch turn {
	case 1: bx0, bx1, by0, by1 = -uy1, -uy0, ux0, ux1
	case 3: bx0, bx1, by0, by1 = uy0, uy1, -ux1, -ux0
	}
	key := Glyph_Key{face = u16(face_index), sub_x = sub, slant = slant, turn = turn, glyph = g, size = glyph_size_key(size), blur = glyph_blur_step(blur), tiled = true}
	reach: int
	radii: [3]int
	if key.blur > 0 do radii, reach = box_blur_radii(glyph_blur_sigma(key.blur))
	pad := f32(reach)
	// What shows of the glyph (and its blur), relative to the pen, in tiles.
	x0, x1 := max(bx0 - pad, view.x - f32(pen.x)), min(bx1 + pad, view.x + view.w - f32(pen.x))
	y0, y1 := max(by0 - pad, view.y - f32(pen.y)), min(by1 + pad, view.y + view.h - f32(pen.y))
	if !(x1 > x0 && y1 > y0) do return
	T :: f32(GLYPH_TILE)
	// Limited like raster pixels, so that neither the conversion nor the
	// product below can wrap (an int is 32 bits on the web).
	tx0, tx1 := raster.px_floor(x0 / T), raster.px_ceil(x1 / T)
	ty0, ty1 := raster.px_floor(y0 / T), raster.px_ceil(y1 / T)
	if min(tx0, ty0) < -32768 || max(tx1, ty1) > 32767 || i64(tx1 - tx0) * i64(ty1 - ty0) > MAX_GLYPH_TILES do return
	for ty in ty0 ..< ty1 do for tx in tx0 ..< tx1 {
		key.tile = {i16(tx), i16(ty)}
		tile, cached := glyph_cache_get(ui, key)
		if !cached {
			// The tile's cell within the glyph's box (grown by the blur).
			cx0, cx1 := max(f32(tx) * T, bx0 - pad), min(f32(tx + 1) * T, bx1 + pad)
			cy0, cy1 := max(f32(ty) * T, by0 - pad), min(f32(ty + 1) * T, by1 + pad)
			if cx1 > cx0 && cy1 > cy0 do tile = rasterize_tile(shape, s, shift, turn, {i32(cx0), i32(cy0), i32(cx1), i32(cy1)}, radii, reach, ui.allocator)
			tile = glyph_cache_put(ui, key, tile)
		}
		if tile.w > 0 && tile.h > 0 {
			mask := tile.alpha
			if tile.solid {
				if ui.fonts.solid == nil {
					ui.fonts.solid = make([]u8, GLYPH_TILE * GLYPH_TILE, ui.allocator)
					mem.set(raw_data(ui.fonts.solid), 255, len(ui.fonts.solid))
				}
				mask = ui.fonts.solid
			}
			append(out, Draw_Glyph{x = pen.x + tile.x0, y = pen.y + tile.y0, w = tile.w, h = tile.h, alpha = mask, color = color, opacity = opacity, blurred = key.blur > 0})
		}
	}
}

// The pixels `rect` (x0, y0, x1, y1 from the pen, in the glyph as drawn) of an
// outline scaled by `s` px per point unit and shifted right by `shift`,
// turned by `turn` (as turn_glyph), blurred by boxes of `radii` (reach px
// in all: the outline is rasterized that far around the rect) and cut to the
// rect. Empty (no ink) when nothing of it shows.
@(private)
rasterize_tile :: proc(shape: []stbtt.vertex, s, shift: f32, turn: u8, rect: [4]i32, radii: [3]int, reach: int, allocator: runtime.Allocator) -> Glyph {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	r := i32(reach)
	px0, py0, px1, py1 := rect[0] - r, rect[1] - r, rect[2] + r, rect[3] + r
	// The same pixels before the turn.
	ux0, uy0, ux1, uy1 := px0, py0, px1, py1
	switch turn {
	case 1: ux0, uy0, ux1, uy1 = py0, -px1, py1, -px0
	case 3: ux0, uy0, ux1, uy1 = -py1, px0, -py0, px1
	}
	w, h := ux1 - ux0, uy1 - uy0
	// stb_truetype lets edges start above a bitmap that does not begin at
	// y = 0 (it expects the rest of a glyph there) but not above one that
	// does: that one is made a row taller, from the row above.
	above := i32(1 if uy0 == 0 else 0)
	direct := turn == 0 && reach == 0 && above == 0
	alpha := make([]u8, int(w) * int(h + above), allocator if direct else context.temp_allocator)
	bm := stbtt._bitmap{w = w, h = h + above, stride = w, pixels = raw_data(alpha)}
	stbtt.Rasterize(&bm, 0.35, raw_data(shape), i32(len(shape)), s, s, shift, 0, ux0, uy0 - above, true, nil)
	alpha = alpha[int(above * w):]
	pixels := Glyph{alpha = alpha, w = w, h = h, x0 = ux0, y0 = uy0}
	if turn != 0 do pixels = turn_glyph(pixels, turn, context.temp_allocator)
	if reach > 0 {
		pixels.alpha = box_blur_alpha(pixels.alpha, int(pixels.w), int(pixels.h), radii)
		pixels = crop_glyph(pixels, rect[0], rect[1], rect[2], rect[3])
	}
	ink, full := false, true
	for v in pixels.alpha {
		ink ||= v != 0
		full &&= v == 255
	}
	if !ink {
		if direct do delete(alpha, allocator)
		return {}
	}
	if full && pixels.w == GLYPH_TILE && pixels.h == GLYPH_TILE {
		// Inside the glyph: no mask of its own, all of them are the same.
		if direct do delete(alpha, allocator)
		return Glyph{w = pixels.w, h = pixels.h, x0 = pixels.x0, y0 = pixels.y0, solid = true}
	}
	if !direct {
		owned := make([]u8, len(pixels.alpha), allocator)
		copy(owned, pixels.alpha)
		pixels.alpha = owned
	}
	return pixels
}

// The part of a mask within x0..x1, y0..y1 (a copy in the temp allocator).
@(private)
crop_glyph :: proc(g: Glyph, x0, y0, x1, y1: i32) -> Glyph {
	out := Glyph{w = x1 - x0, h = y1 - y0, x0 = x0, y0 = y0}
	out.alpha = make([]u8, int(out.w) * int(out.h), context.temp_allocator)
	for row in 0 ..< int(out.h) {
		src := (row + int(y0 - g.y0)) * int(g.w) + int(x0 - g.x0)
		copy(out.alpha[row * int(out.w):][:out.w], g.alpha[src:][:out.w])
	}
	return out
}

// The radii of three box blurs (widths 2r + 1) that together approximate a
// Gaussian of `sigma` (the widths that match its variance, as in "Fastest
// Gaussian blur" by Ivan Kutskir), and their reach: how far from a pixel the
// blur takes ink (at most 3 sigma). Unlike a Gaussian kernel, they cost the
// same at any sigma, which a tile of a huge glyph needs.
@(private)
box_blur_radii :: proc(sigma: f32) -> (radii: [3]int, reach: int) {
	v := 12 * sigma * sigma
	narrow := max(int(math.floor(math.sqrt(v / 3 + 1))), 1)
	if narrow % 2 == 0 do narrow -= 1
	n := f32(narrow)
	wide_count := math.round((v - 3 * n * n - 12 * n - 9) / (-4 * n - 4))
	for j in 0 ..< 3 {
		radii[j] = (narrow - 1) / 2 if f32(j) < wide_count else (narrow + 1) / 2
		reach += radii[j]
	}
	return
}

// A copy of the w×h mask `alpha` blurred by boxes of `radii` along x, then
// along y (outside the mask is empty), in the temp allocator.
@(private)
box_blur_alpha :: proc(alpha: []u8, w, h: int, radii: [3]int) -> []u8 {
	a, b := make([]f32, w * h, context.temp_allocator), make([]f32, w * h, context.temp_allocator)
	for v, j in alpha do a[j] = f32(v)
	// One line of n values `step` apart from `base`, summed over a window of
	// 2 rr + 1 that slides along it.
	line :: proc(src, dst: []f32, base, step, n, rr: int) {
		inv := 1 / f32(2 * rr + 1)
		sum: f32
		for i in 0 ..< min(rr + 1, n) do sum += src[base + i * step]
		for i in 0 ..< n {
			dst[base + i * step] = sum * inv
			if i + rr + 1 < n do sum += src[base + (i + rr + 1) * step]
			if i - rr >= 0 do sum -= src[base + (i - rr) * step]
		}
	}
	for rr in radii do if rr > 0 {
		for y in 0 ..< h do line(a, b, y * w, 1, w, rr)
		a, b = b, a
	}
	for rr in radii do if rr > 0 {
		for x in 0 ..< w do line(a, b, x, w, h, rr)
		a, b = b, a
	}
	out := make([]u8, w * h, context.temp_allocator)
	for v, j in a do out[j] = u8(clamp(math.round(v), 0, 255))
	return out
}

// An outline (font units, y up) rasterized at `scale` px per unit, shifted
// right by `shift` px, as stb_truetype does its own glyphs.
@(private)
rasterize_shape :: proc(verts: []stbtt.vertex, scale: f32, shift: [2]f32, allocator := context.allocator) -> Glyph {
	if len(verts) == 0 do return {}
	x0, y0, x1, y1 := shape_px(verts, scale, shift)
	glyph := Glyph{w = x1 - x0, h = y1 - y0, x0 = x0, y0 = y0}
	if !glyph_fits(int(glyph.w), int(glyph.h)) do return {}
	glyph.alpha = make([]u8, int(glyph.w) * int(glyph.h), allocator)
	bm := stbtt._bitmap{w = glyph.w, h = glyph.h, stride = glyph.w, pixels = raw_data(glyph.alpha)}
	stbtt.Rasterize(&bm, 0.35, raw_data(verts), i32(len(verts)), scale, scale, shift.x, shift.y, x0, y0, true, nil)
	return glyph
}

// The px an outline covers scaled by `scale` and moved by `shift` (y
// flipped: x0, y0, x1, y1).
@(private)
shape_px :: proc(verts: []stbtt.vertex, scale: f32, shift: [2]f32) -> (x0, y0, x1, y1: i32) {
	lo, hi := shape_bounds(verts)
	x0, x1 = i32(raster.px_floor(lo.x * scale + shift.x)), i32(raster.px_ceil(hi.x * scale + shift.x))
	y0, y1 = i32(raster.px_floor(-hi.y * scale + shift.y)), i32(raster.px_ceil(-lo.y * scale + shift.y))
	return
}

// Whether rasterize_shape left the outline out for its size.
@(private)
rasterize_too_large :: proc(verts: []stbtt.vertex, scale: f32, shift: [2]f32) -> bool {
	x0, y0, x1, y1 := shape_px(verts, scale, shift)
	return int(x1 - x0) > MAX_GLYPH_SIDE || int(y1 - y0) > MAX_GLYPH_SIDE
}

// A color glyph's alpha (at its size) as a mask, for text shadows.
@(private)
color_glyph_mask :: proc(cg: Color_Glyph, size: f32, allocator := context.allocator) -> Glyph {
	img := cg.image
	glyph := Glyph{w = i32(img.w), h = i32(img.h), x0 = cg.origin.x, y0 = cg.origin.y}
	if !cg.vector {
		k := size / cg.strike.ppem
		glyph.x0, glyph.y0 = i32(math.round(f32(cg.strike.bearing_x) * k)), -i32(math.round(f32(cg.strike.bearing_y) * k))
	}
	glyph.alpha = make([]u8, img.w * img.h, allocator)
	for p, j in img.pixels do glyph.alpha[j] = p[3]
	return glyph
}

// The widest and tallest a glyph's mask gets, in px: the GPU atlas's size.
// A glyph that would be bigger (text of about 2000px and up) is drawn as
// tiles of GLYPH_TILE px (paint_glyph_tiles), only those in view.
@(private)
MAX_GLYPH_SIDE :: ATLAS_SIZE

// The side of a tile of a huge glyph, in px. The tile grid is the glyph's own
// (counted from its pen), so scrolling does not move it and the cache keeps
// the tiles. Tiles with no ink are not drawn and tiles of nothing but ink
// share one mask, so what the GPU atlas holds is the glyph's edges: small
// tiles keep that little (a 2600px '@' over a 3000 × 2800 window fits one
// atlas), and 127 + the atlas's 1px gap makes 16 of them fit a row.
@(private)
GLYPH_TILE :: 127

// The most tiles one glyph is drawn with: a glyph of this many tiles in view
// (a window of about 16K × 16K px) is left out rather than allowed to stall a frame.
@(private)
MAX_GLYPH_TILES :: 16384

// The widest and tallest a blurred glyph's mask grows by blurring, in px:
// the blur is cut short (a glyph this large blurs by less) rather than the
// mask growing.
@(private)
MAX_BLUR_SIDE :: MAX_GLYPH_SIDE / 2

// The largest sigma of a text-shadow blur, in device px (a `blur radius` of
// 128px). Past the size of text a blurred glyph is nearly flat, and each
// glyph's mask grows by 3 sigma on every side.
MAX_TEXT_BLUR_SIGMA :: 64

@(private)
glyph_fits :: #force_inline proc(w, h: int) -> bool {
	return w > 0 && h > 0 && w <= MAX_GLYPH_SIDE && h <= MAX_GLYPH_SIDE
}

// Blur sigmas share cache entries: steps of 1/8 px up to 8 px, then of 6.25%,
// so a transition cannot fill the glyph cache with a mask per frame (about 100
// steps at most).
@(private)
GLYPH_BLUR_EXACT :: 8
@(private)
GLYPH_BLUR_RATIO :: 1.0625

// The cache step (0 = sharp) of a text-shadow `sigma`, limited to MAX_TEXT_BLUR_SIGMA.
@(private)
glyph_blur_step :: proc(sigma: f32) -> u32 {
	if !(sigma > 0) do return 0
	s := min(sigma, MAX_TEXT_BLUR_SIGMA)
	if s <= GLYPH_BLUR_EXACT do return u32(s * 8 + 0.5)
	return GLYPH_BLUR_EXACT * 8 + u32(math.ln(s / GLYPH_BLUR_EXACT) / math.ln(f32(GLYPH_BLUR_RATIO)) + 0.5)
}

// The sigma a cache step stands for.
@(private)
glyph_blur_sigma :: proc(step: u32) -> f32 {
	if step <= GLYPH_BLUR_EXACT * 8 do return f32(step) / 8
	return GLYPH_BLUR_EXACT * math.pow(f32(GLYPH_BLUR_RATIO), f32(step - GLYPH_BLUR_EXACT * 8))
}

// dst += src * k, element by element.
@(private = "file")
add_scaled :: proc(dst, src: []f32, k: f32) {
	V :: #simd[4]f32
	n := min(len(dst), len(src))
	#no_bounds_check {
		i := 0
		for ; i + 4 <= n; i += 4 {
			to := &dst[i]
			sum := intrinsics.unaligned_load((^V)(to)) + intrinsics.unaligned_load((^V)(&src[i])) * V(k)
			intrinsics.unaligned_store((^V)(to), sum)
		}
		for ; i < n; i += 1 do dst[i] += src[i] * k
	}
}

// A copy of a glyph's mask blurred by a Gaussian of `sigma` px (at most
// MAX_TEXT_BLUR_SIGMA), grown by 3 sigma on each side, as far as
// MAX_BLUR_SIDE allows (separable: rows, then columns). A mask that cannot
// grow is still blurred, its edges spilling out of the mask.
@(private)
blur_glyph :: proc(g: Glyph, sigma: f32, allocator: runtime.Allocator) -> Glyph {
	if g.w <= 0 || g.h <= 0 do return {}
	gw, gh := int(g.w), int(g.h)
	reach := int(math.ceil(3 * sigma)) // the kernel's
	r := min(reach, max(MAX_BLUR_SIDE - max(gw, gh), 0) / 2) // what the mask grows by
	kernel := make([]f32, 2 * reach + 1, context.temp_allocator)
	sum: f32
	for &k, j in kernel {
		d := f32(j - reach)
		k = math.exp(-d * d / (2 * sigma * sigma))
		sum += k
	}
	for &k in kernel do k /= sum
	kw, kh := gw + 2 * reach, gh + 2 * reach
	rows := make([]f32, kw * gh, context.temp_allocator)
	for y in 0 ..< gh do for x in 0 ..< gw {
		v := f32(g.alpha[y * gw + x])
		if v != 0 do add_scaled(rows[y * kw + x:][:len(kernel)], kernel, v)
	}
	cols := make([]f32, kw * kh, context.temp_allocator)
	for y in 0 ..< gh do for k, j in kernel do add_scaled(cols[(y + j) * kw:][:kw], rows[y * kw:][:kw], k)
	w, h, trim := gw + 2 * r, gh + 2 * r, reach - r
	out := Glyph{w = i32(w), h = i32(h), x0 = g.x0 - i32(r), y0 = g.y0 - i32(r)}
	out.alpha = make([]u8, w * h, allocator)
	for y in 0 ..< h do for x in 0 ..< w do out.alpha[y * w + x] = u8(min(255, math.round(cols[(y + trim) * kw + x + trim])))
	return out
}

@(private)
slant_glyph :: proc(g: Glyph, t: f32, allocator: runtime.Allocator) -> Glyph {
	offset :: proc(y0: i32, row: int, t: f32) -> f32 {return -(f32(y0) + f32(row) + 0.5) * t}
	a, b := offset(g.y0, 0, t), offset(g.y0, int(g.h) - 1, t)
	left := math.floor(min(a, b))
	wide := f32(g.w) + (math.ceil(max(a, b)) - left) + 1
	if !(wide <= MAX_GLYPH_SIDE) { // also catches NaN: an extreme slant of a tall glyph
		delete(g.alpha, allocator)
		return {}
	}
	w := int(wide)
	acc := make([]f32, w * int(g.h), context.temp_allocator)
	for row in 0 ..< int(g.h) {
		s := offset(g.y0, row, t) - left
		si := int(math.floor(s))
		f := s - f32(si)
		for x in 0 ..< int(g.w) {
			v := f32(g.alpha[row * int(g.w) + x])
			acc[row * w + x + si] += v * (1 - f)
			acc[row * w + x + si + 1] += v * f
		}
	}
	out := Glyph{w = i32(w), h = g.h, x0 = g.x0 + i32(left), y0 = g.y0}
	out.alpha = make([]u8, len(acc), allocator)
	for v, k in acc do out.alpha[k] = u8(min(255, math.round(v)))
	delete(g.alpha, allocator)
	return out
}

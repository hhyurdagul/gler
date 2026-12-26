package gler

import "base:runtime"
import "core:math"
import raster "raster"
import stbtt "vendor:stb/truetype"

// COLR/CPAL color glyphs (OpenType 1.9): version 0's layers (glyphs, each in
// a palette color) and version 1's paint graph (solid colors, linear, radial
// and sweep gradients, glyph outlines as clips, affine transforms, composites
// of two sub-graphs, clip boxes; the variable 'Var' formats at the face's
// instance). A glyph is rasterized on the CPU, once per face, glyph and size
// (and text color, for a glyph whose paint names the foreground color), into
// a premultiplied RGBA image the two renderers then draw as they draw any
// image (CBDT and sbix bitmaps go the same way: glyph_raster.odin's
// color_glyph), so both show the same pixels.
//
// The graph is read by walking it with bounds-checked reads: a field outside
// the table reads as 0, and a graph deeper than COLR_MAX_DEPTH, of more
// than COLR_MAX_PAINTS paints or COLR_MAX_POINTS points, or whose glyph needs a canvas of more than
// COLR_MAX_PIXELS or paints its canvas more than COLR_MAX_COVERS times over
// draws nothing, so a damaged or hostile table costs a bounded amount of
// work. Each paint gives back the temp memory it took.

// Where a glyph's color comes from, in the order they are tried.
@(private)
Color_Source :: enum u8 {
	Colr,
	Sbix,
	Cbdt,
}

@(private)
Colr :: struct {
	data:          []byte, // the COLR table; nil: the font has none that Gler can read
	version:       int,
	base_records:  int, // version 0: BaseGlyphRecords (gid, first layer, layers: 6 bytes each), sorted by gid
	n_base:        int,
	layer_records: int, // LayerRecords (gid, palette index: 4 bytes each)
	n_layers:      int,
	base_paints:   int, // version 1: BaseGlyphList (a count, then gid and paint offset: 6 bytes each); 0: none
	n_base_paints: int,
	layer_list:    int, // LayerList (a count, then paint offsets); 0: none
	n_layer_list:  int,
	clip_list:     int, // ClipList (format, a count, then gid range and clip box offset: 7 bytes each); 0: none
	n_clips:       int,
	var_map:       int, // DeltaSetIndexMap of the 'Var' formats' indices; 0: the index is the outer and inner index itself
	var_store:     int, // their ItemVariationStore; 0: none
	palette:       []byte, // CPAL's palette 0: BGRA entries
}

// The most paints one glyph's graph may visit, how deep it may nest, and the
// largest canvas it may need (px): a limit reached draws no glyph.
@(private)
COLR_MAX_PAINTS :: 1 << 14
// The most points its outlines may have together.
@(private)
COLR_MAX_POINTS :: 1 << 21
@(private)
COLR_MAX_DEPTH :: 64
@(private)
COLR_MAX_PIXELS :: 1 << 21
// How many times over a graph may paint its canvas (masks, fills, a
// gradient's stops and composites counted).
@(private)
COLR_MAX_COVERS :: 2000
// Composites open a canvas each: this many at once.
@(private)
COLR_MAX_GROUPS :: 12

// `colr` and `cpal` are the whole COLR and CPAL tables (slices of the font file).
@(private)
colr_init :: proc(colr, cpal: []byte) -> (c: Colr, ok: bool) {
	version := sfnt_u16(colr, 0) or_return
	if version > 1 do return
	c.data, c.version = colr, version
	c.n_base = sfnt_u16(colr, 2) or_return
	base_at := sfnt_offset(colr, 4) or_return
	layer_at := sfnt_offset(colr, 8) or_return
	c.n_layers = sfnt_u16(colr, 12) or_return
	if c.n_base > 0 {
		sfnt_slice(colr, base_at, 6 * c.n_base) or_return
		c.base_records = base_at
	}
	if c.n_layers > 0 {
		sfnt_slice(colr, layer_at, 4 * c.n_layers) or_return
		c.layer_records = layer_at
	}
	if version == 1 {
		// Each list: its offset, and room for what its count says.
		list :: proc(colr: []byte, at: int, head, item: int) -> (n: int, ok: bool) {
			if at == 0 do return 0, true
			n = sfnt_offset(colr, at + head - 4) or_return
			if u64(n) * u64(item) > u64(len(colr)) do return 0, false
			sfnt_slice(colr, at + head, n * item) or_return
			return n, true
		}
		base_paints := sfnt_offset(colr, 14) or_return
		layer_list := sfnt_offset(colr, 18) or_return
		clip_list := sfnt_offset(colr, 22) or_return
		c.var_map = sfnt_offset(colr, 26) or_return
		c.var_store = sfnt_offset(colr, 30) or_return
		c.n_base_paints = list(colr, base_paints, 4, 6) or_return
		c.base_paints = base_paints
		c.n_layer_list = list(colr, layer_list, 4, 4) or_return
		c.layer_list = layer_list
		if clip_list != 0 {
			format := sfnt_u8(colr, clip_list) or_return
			if format != 1 do return
			c.n_clips = list(colr, clip_list, 5, 7) or_return
			c.clip_list = clip_list
		}
		if c.var_store >= len(colr) || c.var_map >= len(colr) do return
	}
	// CPAL: version, entries per palette, palettes, color records, their
	// offset, then each palette's first record. The first palette is used.
	entries := sfnt_u16(cpal, 2) or_return
	palettes := sfnt_u16(cpal, 4) or_return
	records := sfnt_u16(cpal, 6) or_return
	records_at := sfnt_offset(cpal, 8) or_return
	if palettes < 1 do return
	first := sfnt_u16(cpal, 12) or_return
	if first + entries > records do return
	c.palette = sfnt_slice(cpal, records_at + 4 * first, 4 * entries) or_return
	return c, true
}

// What `colr_base` finds for a glyph: its version 1 paint (`paint`, absolute
// in the table), or version 0's layers (`first`, `count`).
@(private)
Colr_Base :: struct {
	paint:        int, // version 1; 0 for a version 0 glyph
	first, count: int,
}

@(private)
colr_base :: proc(c: ^Colr, glyph: int) -> (b: Colr_Base, ok: bool) {
	search :: proc(data: []byte, at, n, stride, glyph: int) -> (rec: int, ok: bool) {
		lo, hi := 0, n
		for lo < hi {
			mid := (lo + hi) / 2
			g, _ := sfnt_u16(data, at + mid * stride)
			switch {
			case g < glyph: lo = mid + 1
			case g > glyph: hi = mid
			case:           return at + mid * stride, true
			}
		}
		return
	}
	if c.n_base_paints > 0 {
		if rec, found := search(c.data, c.base_paints + 4, c.n_base_paints, 6, glyph); found {
			off, _ := sfnt_offset(c.data, rec + 2)
			return {paint = c.base_paints + off}, off != 0
		}
	}
	if c.n_base > 0 {
		if rec, found := search(c.data, c.base_records, c.n_base, 6, glyph); found {
			first, _ := sfnt_u16(c.data, rec + 2)
			count, _ := sfnt_u16(c.data, rec + 4)
			return {first = first, count = count}, first + count <= c.n_layers
		}
	}
	return
}

// Whether glyph `glyph` has color layers or a paint graph.
@(private)
colr_has :: proc(c: ^Colr, glyph: int) -> bool {
	_, ok := colr_base(c, glyph)
	return ok
}

// Whether `face` draws glyph `g` in color, and from which source.
@(private)
glyph_color_source :: proc(face: ^Font_Face, g: int) -> (Color_Source, bool) {
	if face.colors == {} do return {}, false
	switch {
	case .Colr in face.colors && colr_has(&face.colr, g): return .Colr, true
	case .Sbix in face.colors && sbix_has(&face.sbix, g): return .Sbix, true
	case .Cbdt in face.colors && cbdt_has(&face.cbdt, g): return .Cbdt, true
	}
	return {}, false
}

@(private)
glyph_has_color :: proc(face: ^Font_Face, g: int) -> bool {
	_, ok := glyph_color_source(face, g)
	return ok
}

// --- Drawing ----------------------------------------------------------------

@(private)
Colr_Mode :: enum u8 {
	Bounds, // only measures: the pixels the glyph's outlines reach
	Draw,
}

// The part of the canvas a clip lets through (`a`: its alpha, `w` × `h` from
// (`x`, `y`), nil: all of the rect); outside the rect nothing.
@(private)
Colr_Clip :: struct {
	x, y, w, h: int,
	a:          []u8,
	has:        bool, // false: the whole canvas
}

@(private)
Colr_Ctx :: struct {
	face:    ^Font_Face,
	c:       ^Colr,
	mode:    Colr_Mode,
	w, h:    int, // the canvas
	cv:      [][4]f32, // the group being drawn into (premultiplied)
	fg:      [4]f32, // the text color (straight alpha, 0..1)
	uses_fg: bool,
	paints:  int, // visited so far
	points:  int, // of the outlines read so far
	painted: int, // px, by all of them (colr_spend)
	groups:  int, // composite canvases open
	lo, hi:  [2]f32, // Bounds: the reach in px
	failed:  bool, // a limit was reached
}

// A glyph drawn at a size (px per em): its image, and where the image's
// top left lies from the pen on the baseline (px, y down).
@(private)
Colr_Image :: struct {
	image:   raster.Image,
	origin:  [2]i32,
	uses_fg: bool,
}

// Draws glyph `g` of `face` at `size` px, its foreground color (palette
// entry 0xFFFF) `fg`. The pixels are made with `allocator`; false when the
// glyph draws nothing or a limit is reached.
@(private)
colr_render :: proc(face: ^Font_Face, g: int, size: f32, fg: Color, allocator := context.allocator) -> (out: Colr_Image, ok: bool) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = allocator == context.temp_allocator)
	c := &face.colr
	base, found := colr_base(c, g)
	if !found do return
	k := face.em_scale * size
	if !(k > 0) || k > 1e4 do return
	// font units, y up -> px from the pen, y down
	root := raster.Affine{k, 0, 0, -k, 0, 0}
	ctx := Colr_Ctx{face = face, c = c, fg = {f32(fg[0]), f32(fg[1]), f32(fg[2]), f32(fg[3])} / 255}
	// The canvas: the clip box when the glyph has one, else what its
	// outlines reach.
	box, boxed := colr_clip_box(&ctx, g, root)
	if !boxed {
		ctx.mode, ctx.lo, ctx.hi = .Bounds, {max(f32), max(f32)}, {-max(f32), -max(f32)}
		colr_walk(&ctx, base, root, {})
		if ctx.failed || ctx.lo.x > ctx.hi.x || ctx.lo.y > ctx.hi.y do return
		box = {ctx.lo, ctx.hi}
	}
	x0, y0 := math.floor(box[0].x), math.floor(box[0].y)
	x1, y1 := math.ceil(box[1].x), math.ceil(box[1].y)
	if !(x1 > x0 && y1 > y0) || x1 - x0 > MAX_GLYPH_SIDE || y1 - y0 > MAX_GLYPH_SIDE do return
	w, h := int(x1 - x0), int(y1 - y0)
	if w * h > COLR_MAX_PIXELS do return
	ctx = Colr_Ctx{face = face, c = c, fg = ctx.fg, mode = .Draw, w = w, h = h}
	ctx.cv = make([][4]f32, w * h, context.temp_allocator)
	colr_walk(&ctx, base, raster.affine_mul(raster.affine_translate(-x0, -y0), root), {})
	if ctx.failed do return
	pixels := make([][4]u8, w * h, allocator)
	ink := false
	for p, j in ctx.cv {
		a := clamp(p[3], 0, 1)
		pixels[j] = {u8(clamp(p[0], 0, a) * 255 + 0.5), u8(clamp(p[1], 0, a) * 255 + 0.5), u8(clamp(p[2], 0, a) * 255 + 0.5), u8(a * 255 + 0.5)}
		ink ||= pixels[j][3] != 0
	}
	if !ink {
		delete(pixels, allocator)
		return
	}
	return {image = raster.Image{w = w, h = h, pixels = pixels, version = raster.next_image_version()}, origin = {i32(x0), i32(y0)}, uses_fg = ctx.uses_fg}, true
}

// The clip box of glyph `g` (ClipList) in px under `root`, when it has one.
@(private)
colr_clip_box :: proc(ctx: ^Colr_Ctx, g: int, root: raster.Affine) -> (box: [2][2]f32, ok: bool) {
	c := ctx.c
	if c.n_clips == 0 do return
	for i in 0 ..< c.n_clips {
		rec := c.clip_list + 5 + 7 * i
		first, _ := sfnt_u16(c.data, rec)
		last, _ := sfnt_u16(c.data, rec + 2)
		if g < first || g > last do continue
		off, _ := sfnt_u24(c.data, rec + 4)
		at := c.clip_list + off
		format, _ := sfnt_u8(c.data, at)
		if format != 1 && format != 2 do return
		v: [4]f32
		for j in 0 ..< 4 {
			n, _ := sfnt_i16(c.data, at + 1 + 2 * j)
			v[j] = f32(n)
		}
		if format == 2 {
			base, _ := sfnt_u32(c.data, at + 9)
			for j in 0 ..< 4 do v[j] += colr_delta(ctx, base, j)
		}
		// (xMin, yMin) and (xMax, yMax), y up.
		a, b := raster.affine_apply(root, v[0], v[1]), raster.affine_apply(root, v[2], v[3])
		return {{min(a.x, b.x), min(a.y, b.y)}, {max(a.x, b.x), max(a.y, b.y)}}, true
	}
	return
}

@(private)
sfnt_u24 :: #force_inline proc(b: []byte, pos: int) -> (v: int, ok: bool) {
	if pos < 0 || pos > len(b) - 3 do return
	return int(b[pos]) << 16 | int(b[pos + 1]) << 8 | int(b[pos + 2]), true
}

// The delta the variation index `base` + `k` gives at the face's
// instance, in the units of the field (0 without variations or for the
// 'no variation' index 0xFFFFFFFF).
@(private)
colr_delta :: proc(ctx: ^Colr_Ctx, base: u32, k: int) -> f32 {
	c := ctx.c
	if ctx.face.coords == nil || base == 0xFFFFFFFF || c.var_store == 0 do return 0
	index := int(u64(base) + u64(k))
	outer, inner := index >> 16, index & 0xFFFF
	if c.var_map != 0 {
		ok: bool
		outer, inner, ok = delta_set_index(c.data, c.var_map, index)
		if !ok do return 0
	}
	delta, _ := ivs_delta(c.data[c.var_store:], outer, inner, ctx.face.coords)
	return delta
}

// Reads at `at` in the table (0 where it does not reach).
@(private)
colr_u8 :: proc(c: ^Colr, at: int) -> int {
	v, _ := sfnt_u8(c.data, at)
	return v
}

@(private)
colr_u16 :: proc(c: ^Colr, at: int) -> int {
	v, _ := sfnt_u16(c.data, at)
	return v
}

@(private)
colr_off24 :: proc(c: ^Colr, at: int) -> int {
	v, _ := sfnt_u24(c.data, at)
	return v
}

// A FWORD or UFWORD field (font units) at `at`; `var`: the index base of the
// 'Var' format (`k`th delta).
@(private)
colr_fword :: proc(ctx: ^Colr_Ctx, at: int, unsigned: bool, base: u32, k: int) -> f32 {
	v: int
	if unsigned {
		v = colr_u16(ctx.c, at)
	} else {
		v, _ = sfnt_i16(ctx.c.data, at)
	}
	return f32(v) + colr_delta(ctx, base, k)
}

// An F2DOT14 field at `at`.
@(private)
colr_f2dot14 :: proc(ctx: ^Colr_Ctx, at: int, base: u32, k: int) -> f32 {
	v, _ := sfnt_i16(ctx.c.data, at)
	return (f32(v) + colr_delta(ctx, base, k)) / 16384
}

// The variation index base at `at` (0xFFFFFFFF, none, where unreadable).
@(private)
colr_var_base :: proc(c: ^Colr, at: int) -> u32 {
	v, ok := sfnt_u32(c.data, at)
	return v if ok else 0xFFFFFFFF
}

// A palette entry as straight RGBA 0..1 (the foreground color for 0xFFFF; an
// entry the palette lacks is clear).
@(private)
colr_palette :: proc(ctx: ^Colr_Ctx, index: int) -> [4]f32 {
	if index == 0xFFFF {
		ctx.uses_fg = true
		return ctx.fg
	}
	if 4 * index + 4 > len(ctx.c.palette) do return {}
	p := ctx.c.palette[4 * index:]
	return {f32(p[2]), f32(p[1]), f32(p[0]), f32(p[3])} / 255
}

// A paint's color: palette entry `index` at `alpha`, premultiplied.
@(private)
colr_color :: proc(ctx: ^Colr_Ctx, index: int, alpha: f32) -> [4]f32 {
	col := colr_palette(ctx, index)
	a := clamp(col.a * alpha, 0, 1)
	return {col.r * a, col.g * a, col.b * a, a}
}

// Walks the paint at `at` (version 1) or `base`'s layers (version 0) under
// `xf` (font units, y up, to canvas px), clipped by `clip`.
@(private)
colr_walk :: proc(ctx: ^Colr_Ctx, base: Colr_Base, xf: raster.Affine, clip: Colr_Clip, depth := 0) {
	if base.paint != 0 {
		colr_paint(ctx, base.paint, xf, clip, depth)
		return
	}
	// Version 0: each layer's glyph in its palette color, in order.
	ctx.paints += base.count
	if ctx.paints > COLR_MAX_PAINTS {
		ctx.failed = true
		return
	}
	for j in 0 ..< base.count {
		rec := ctx.c.layer_records + 4 * (base.first + j)
		glyph := colr_u16(ctx.c, rec)
		color := colr_color(ctx, colr_u16(ctx.c, rec + 2), 1)
		colr_glyph_fill(ctx, glyph, xf, clip, Colr_Fill{kind = .Solid, color = color})
		if ctx.failed do return
	}
}

@(private)
Colr_Fill_Kind :: enum u8 {
	Solid,
	Linear,
	Radial,
	Sweep,
}

// What a leaf paint draws: a color, or a gradient (its geometry in glyph
// space, y up) with its color line.
@(private)
Colr_Fill :: struct {
	kind:   Colr_Fill_Kind,
	color:  [4]f32, // Solid, premultiplied
	extend: u8, // 0 pad, 1 repeat, 2 reflect
	stops:  []raster.Gradient_Stop,
	p:      [6]f32, // Linear: x0 y0 x1 y1 x2 y2; Radial: x0 y0 r0 x1 y1 r1; Sweep: cx cy start end (degrees)
}

@(private)
colr_paint :: proc(ctx: ^Colr_Ctx, at: int, xf: raster.Affine, clip: Colr_Clip, depth: int) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ctx.paints += 1
	if ctx.paints > COLR_MAX_PAINTS || depth > COLR_MAX_DEPTH {
		ctx.failed = true
		return
	}
	c := ctx.c
	format := colr_u8(c, at)
	child :: proc(c: ^Colr, at, field: int) -> int {return at + colr_off24(c, at + field)}
	// A transform of the sub-graph at `at`'s first child: `local` applies first.
	sub :: proc(ctx: ^Colr_Ctx, at: int, local, xf: raster.Affine, clip: Colr_Clip, depth: int) {
		colr_paint(ctx, at + colr_off24(ctx.c, at + 1), raster.affine_mul(xf, local), clip, depth + 1)
	}
	around :: proc(m: raster.Affine, cx, cy: f32) -> raster.Affine {
		return raster.affine_mul(raster.affine_translate(cx, cy), raster.affine_mul(m, raster.affine_translate(-cx, -cy)))
	}
	switch format {
	case 1:
		// PaintColrLayers: layers numLayers from firstLayerIndex, in order.
		n := colr_u8(c, at + 1)
		first, _ := sfnt_u32(c.data, at + 2)
		for j in 0 ..< n {
			index := int(first) + j
			if index >= c.n_layer_list do return
			off, _ := sfnt_offset(c.data, c.layer_list + 4 + 4 * index)
			colr_paint(ctx, c.layer_list + off, xf, clip, depth + 1)
			if ctx.failed do return
		}
	case 2, 3:
		var := colr_var_base(c, at + 5) if format == 3 else 0xFFFFFFFF
		colr_fill(ctx, {kind = .Solid, color = colr_color(ctx, colr_u16(c, at + 1), colr_f2dot14(ctx, at + 3, var, 0))}, xf, clip)
	case 4, 5:
		var := colr_var_base(c, at + 16) if format == 5 else 0xFFFFFFFF
		fill := Colr_Fill{kind = .Linear}
		for j in 0 ..< 6 do fill.p[j] = colr_fword(ctx, at + 4 + 2 * j, false, var, j)
		if !colr_color_line(ctx, child(c, at, 1), format == 5, &fill) do return
		colr_fill(ctx, fill, xf, clip)
	case 6, 7:
		var := colr_var_base(c, at + 16) if format == 7 else 0xFFFFFFFF
		fill := Colr_Fill{kind = .Radial}
		fill.p[0], fill.p[1] = colr_fword(ctx, at + 4, false, var, 0), colr_fword(ctx, at + 6, false, var, 1)
		fill.p[2] = colr_fword(ctx, at + 8, true, var, 2)
		fill.p[3], fill.p[4] = colr_fword(ctx, at + 10, false, var, 3), colr_fword(ctx, at + 12, false, var, 4)
		fill.p[5] = colr_fword(ctx, at + 14, true, var, 5)
		if !colr_color_line(ctx, child(c, at, 1), format == 7, &fill) do return
		colr_fill(ctx, fill, xf, clip)
	case 8, 9:
		var := colr_var_base(c, at + 12) if format == 9 else 0xFFFFFFFF
		fill := Colr_Fill{kind = .Sweep}
		fill.p[0], fill.p[1] = colr_fword(ctx, at + 4, false, var, 0), colr_fword(ctx, at + 6, false, var, 1)
		fill.p[2], fill.p[3] = colr_f2dot14(ctx, at + 8, var, 2) * 180, colr_f2dot14(ctx, at + 10, var, 3) * 180
		if !colr_color_line(ctx, child(c, at, 1), format == 9, &fill) do return
		colr_fill(ctx, fill, xf, clip)
	case 10:
		// PaintGlyph: the glyph's outline clips its child paint.
		colr_glyph_clip(ctx, colr_u16(c, at + 4), xf, clip, child(c, at, 1), depth)
	case 11:
		// PaintColrGlyph: another base glyph's graph (its clip box is not applied).
		if inner, ok := colr_base(c, colr_u16(c, at + 1)); ok do colr_walk(ctx, inner, xf, clip, depth + 1)
	case 12, 13:
		// PaintTransform: an Affine2x3 (xx, yx, xy, yy, dx, dy: Fixed).
		m := at + colr_off24(c, at + 4)
		var := colr_var_base(c, m + 24) if format == 13 else 0xFFFFFFFF
		v: [6]f32
		for j in 0 ..< 6 {
			n, _ := sfnt_i32(c.data, m + 4 * j)
			v[j] = (f32(n) + colr_delta(ctx, var, j)) / 65536
		}
		sub(ctx, at, {v[0], v[1], v[2], v[3], v[4], v[5]}, xf, clip, depth)
	case 14, 15:
		var := colr_var_base(c, at + 8) if format == 15 else 0xFFFFFFFF
		sub(ctx, at, raster.affine_translate(colr_fword(ctx, at + 4, false, var, 0), colr_fword(ctx, at + 6, false, var, 1)), xf, clip, depth)
	case 16 ..= 23:
		// PaintScale (16), ...AroundCenter (18), ...Uniform (20), ...UniformAroundCenter (22), each with a Var format after it.
		is_var := format & 1 == 1
		form := (format - 16) / 2
		var_at := [4]int{8, 12, 6, 10}
		var := colr_var_base(c, at + var_at[form]) if is_var else 0xFFFFFFFF
		sx, sy: f32
		center: [2]f32
		switch form {
		case 0, 1:
			sx, sy = colr_f2dot14(ctx, at + 4, var, 0), colr_f2dot14(ctx, at + 6, var, 1)
			if form == 1 do center = {colr_fword(ctx, at + 8, false, var, 2), colr_fword(ctx, at + 10, false, var, 3)}
		case:
			sx = colr_f2dot14(ctx, at + 4, var, 0)
			sy = sx
			if form == 3 do center = {colr_fword(ctx, at + 6, false, var, 1), colr_fword(ctx, at + 8, false, var, 2)}
		}
		sub(ctx, at, around({sx, 0, 0, sy, 0, 0}, center.x, center.y), xf, clip, depth)
	case 24 ..= 27:
		is_var := format & 1 == 1
		centered := format >= 26
		var := colr_var_base(c, at + (10 if centered else 6)) if is_var else 0xFFFFFFFF
		angle := colr_f2dot14(ctx, at + 4, var, 0) * math.PI
		center: [2]f32
		if centered do center = {colr_fword(ctx, at + 6, false, var, 1), colr_fword(ctx, at + 8, false, var, 2)}
		s, co := math.sin(angle), math.cos(angle)
		sub(ctx, at, around({co, s, -s, co, 0, 0}, center.x, center.y), xf, clip, depth)
	case 28 ..= 31:
		is_var := format & 1 == 1
		centered := format >= 30
		var := colr_var_base(c, at + (12 if centered else 8)) if is_var else 0xFFFFFFFF
		ax := colr_f2dot14(ctx, at + 4, var, 0) * math.PI
		ay := colr_f2dot14(ctx, at + 6, var, 1) * math.PI
		center: [2]f32
		if centered do center = {colr_fword(ctx, at + 8, false, var, 2), colr_fword(ctx, at + 10, false, var, 3)}
		// x' = x - tan(ax) y, y' = y + tan(ay) x (counter-clockwise angles, y up)
		sub(ctx, at, around({1, math.tan(ay), -math.tan(ax), 1, 0, 0}, center.x, center.y), xf, clip, depth)
	case 32:
		colr_composite(ctx, at, xf, clip, depth)
	}
}

// A color line at `at` (ColorLine, or VarColorLine for `is_var`): its extend
// mode and stops, sorted by offset, premultiplied, into `fill`.
@(private)
colr_color_line :: proc(ctx: ^Colr_Ctx, at: int, is_var: bool, fill: ^Colr_Fill) -> bool {
	c := ctx.c
	fill.extend = u8(colr_u8(c, at))
	n := colr_u16(c, at + 1)
	size := 10 if is_var else 6
	if _, ok := sfnt_slice(c.data, at + 3, n * size); !ok || n == 0 do return false
	stops := make([]raster.Gradient_Stop, n, context.temp_allocator)
	for j in 0 ..< n {
		s := at + 3 + size * j
		var := colr_var_base(c, s + 6) if is_var else 0xFFFFFFFF
		stops[j] = {color = colr_color(ctx, colr_u16(c, s + 2), colr_f2dot14(ctx, s + 4, var, 1)), pos = colr_f2dot14(ctx, s, var, 0)}
	}
	sort_by(stops, proc(a, b: raster.Gradient_Stop) -> bool {return a.pos < b.pos})
	fill.stops = stops
	return true
}

// Paints glyph `glyph`'s outline as a clip over `child` (PaintGlyph), a
// glyph the font has no outline for drawing nothing.
@(private)
colr_glyph_clip :: proc(ctx: ^Colr_Ctx, glyph: int, xf: raster.Affine, clip: Colr_Clip, child: int, depth: int) {
	verts := colr_outline(ctx, glyph)
	if len(verts) == 0 do return
	if ctx.mode == .Bounds {
		lo, hi := shape_bounds(verts)
		for p in ([4][2]f32{{lo.x, lo.y}, {hi.x, lo.y}, {lo.x, hi.y}, {hi.x, hi.y}}) {
			q := raster.affine_apply(xf, p.x, p.y)
			ctx.lo, ctx.hi = {min(ctx.lo.x, q.x), min(ctx.lo.y, q.y)}, {max(ctx.hi.x, q.x), max(ctx.hi.y, q.y)}
		}
		return
	}
	inner, ok := colr_glyph_mask(ctx, verts, xf, clip)
	if !ok do return
	colr_paint(ctx, child, xf, inner, depth + 1)
}

// A layer of version 0: the glyph's outline filled with `fill`.
@(private)
colr_glyph_fill :: proc(ctx: ^Colr_Ctx, glyph: int, xf: raster.Affine, clip: Colr_Clip, fill: Colr_Fill) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	verts := colr_outline(ctx, glyph)
	if len(verts) == 0 do return
	if ctx.mode == .Bounds {
		lo, hi := shape_bounds(verts)
		for p in ([4][2]f32{{lo.x, lo.y}, {hi.x, lo.y}, {lo.x, hi.y}, {hi.x, hi.y}}) {
			q := raster.affine_apply(xf, p.x, p.y)
			ctx.lo, ctx.hi = {min(ctx.lo.x, q.x), min(ctx.lo.y, q.y)}, {max(ctx.hi.x, q.x), max(ctx.hi.y, q.y)}
		}
		return
	}
	inner, ok := colr_glyph_mask(ctx, verts, xf, clip)
	if !ok do return
	colr_fill(ctx, fill, xf, inner)
}

// The outline of glyph `g` (font units, y up) at the face's instance.
@(private)
colr_outline :: proc(ctx: ^Colr_Ctx, g: int) -> (verts: []stbtt.vertex) {
	face := ctx.face
	switch face.kind {
	case .Glyf, .Variable: verts = gvar_glyph_shape(&face.gvar, g, face.coords, context.temp_allocator)
	case .Cff:             verts = cff2_glyph_shape(&face.cff, g, face.coords, context.temp_allocator)
	case .Color_Bitmap:
	}
	ctx.points += len(verts)
	if ctx.points > COLR_MAX_POINTS do ctx.failed = true
	return nil if ctx.failed else verts
}

// The coverage of an outline under `xf`, within `clip`, as a clip of its own
// (false when nothing of it shows). The outline is moved to canvas px,
// scaled up (as far as 16-bit points allow, at most 64) so that rounding to
// whole units costs at most 1/(2k) px, and rasterized by stb_truetype.
@(private)
colr_glyph_mask :: proc(ctx: ^Colr_Ctx, verts: []stbtt.vertex, xf: raster.Affine, clip: Colr_Clip) -> (out: Colr_Clip, ok: bool) {
	// The canvas pixels the outline reaches (and the clip lets through).
	lo, hi := shape_bounds(verts)
	px0, py0, px1, py1 := max(f32), max(f32), -max(f32), -max(f32)
	for p in ([4][2]f32{{lo.x, lo.y}, {hi.x, lo.y}, {lo.x, hi.y}, {hi.x, hi.y}}) {
		q := raster.affine_apply(xf, p.x, p.y)
		px0, py0, px1, py1 = min(px0, q.x), min(py0, q.y), max(px1, q.x), max(py1, q.y)
	}
	x0, y0 := int(clamp(math.floor(px0), 0, f32(ctx.w))), int(clamp(math.floor(py0), 0, f32(ctx.h)))
	x1, y1 := int(clamp(math.ceil(px1), 0, f32(ctx.w))), int(clamp(math.ceil(py1), 0, f32(ctx.h)))
	if clip.has {
		x0, y0, x1, y1 = max(x0, clip.x), max(y0, clip.y), min(x1, clip.x + clip.w), min(y1, clip.y + clip.h)
	}
	if x1 <= x0 || y1 <= y0 do return
	w, h := x1 - x0, y1 - y0
	if !colr_spend(ctx, w * h) do return
	// Points in 1/k px, relative to the rect.
	reach := max(abs(px0), abs(py0), abs(px1), abs(py1), f32(max(ctx.w, ctx.h))) + 2
	k := min(32000 / reach, 64)
	shape := make([]stbtt.vertex, len(verts), context.temp_allocator)
	conv :: proc(x, y: f32, xf: raster.Affine, k: f32, ox, oy: int) -> (stbtt.vertex_type, stbtt.vertex_type) {
		q := raster.affine_apply(xf, x, y)
		return stbtt.vertex_type(clamp(math.round((q.x - f32(ox)) * k), -32767, 32767)), stbtt.vertex_type(clamp(math.round((q.y - f32(oy)) * k), -32767, 32767))
	}
	for v, j in verts {
		shape[j] = v
		shape[j].x, shape[j].y = conv(f32(v.x), f32(v.y), xf, k, x0, y0)
		shape[j].cx, shape[j].cy = conv(f32(v.cx), f32(v.cy), xf, k, x0, y0)
		shape[j].cx1, shape[j].cy1 = conv(f32(v.cx1), f32(v.cy1), xf, k, x0, y0)
	}
	// stb_truetype takes edges starting above a bitmap that begins at y = 0
	// badly (rasterize_tile): this one starts a row (two, from y 1) above.
	above := 1 if y0 != 1 else 2
	alpha := make([]u8, w * (h + above), context.temp_allocator)
	bm := stbtt._bitmap{w = i32(w), h = i32(h + above), stride = i32(w), pixels = raw_data(alpha)}
	stbtt.Rasterize(&bm, 0.35, raw_data(shape), i32(len(shape)), 1 / k, 1 / k, 0, 0, 0, i32(-above), false, nil)
	out = Colr_Clip{x = x0, y = y0, w = w, h = h, a = alpha[above * w:], has = true}
	if clip.has && clip.a != nil {
		for row in 0 ..< h do for col in 0 ..< w {
			outer := clip.a[(y0 + row - clip.y) * clip.w + x0 + col - clip.x]
			out.a[row * w + col] = u8((u32(out.a[row * w + col]) * u32(outer) + 127) / 255)
		}
	}
	return out, true
}

// Counts `px` more pixels painted; false when the graph paints too many
// (COLR_MAX_COVERS), and the glyph then draws nothing.
@(private)
colr_spend :: proc(ctx: ^Colr_Ctx, px: int) -> bool {
	ctx.painted += px
	if ctx.painted > COLR_MAX_COVERS * ctx.w * ctx.h do ctx.failed = true
	return !ctx.failed
}

// Fills what `clip` lets through with `fill` (source over), the gradient
// laid out in glyph space: the pixel centers are mapped back through `xf`.
@(private)
colr_fill :: proc(ctx: ^Colr_Ctx, fill: Colr_Fill, xf: raster.Affine, clip: Colr_Clip) {
	if ctx.mode == .Bounds do return
	x0, y0, x1, y1 := 0, 0, ctx.w, ctx.h
	if clip.has do x0, y0, x1, y1 = clip.x, clip.y, clip.x + clip.w, clip.y + clip.h
	inv, invertible := raster.affine_invert(xf)
	if !invertible || !colr_spend(ctx, (x1 - x0) * (y1 - y0) * (1 + len(fill.stops) / 8)) do return
	f := fill
	// Per-gradient constants.
	linear_dir: [2]f32
	linear_scale: f32
	if f.kind == .Linear {
		p01 := [2]f32{f.p[2] - f.p[0], f.p[3] - f.p[1]}
		p02 := [2]f32{f.p[4] - f.p[0], f.p[5] - f.p[1]}
		perp := [2]f32{-p02.y, p02.x}
		denom := p01.x * perp.x + p01.y * perp.y
		if abs(denom) < 1e-9 do return // degenerate: nothing
		linear_dir, linear_scale = perp, 1 / denom
	}
	if f.kind == .Sweep && abs(f.p[3] - f.p[2]) < 1e-6 do return
	for y in y0 ..< y1 do for x in x0 ..< x1 {
		cov: f32 = 1
		if clip.has && clip.a != nil {
			a := clip.a[(y - clip.y) * clip.w + x - clip.x]
			if a == 0 do continue
			cov = f32(a) / 255
		}
		src: [4]f32
		if f.kind == .Solid {
			src = f.color
		} else {
			q := raster.affine_apply(inv, f32(x) + 0.5, f32(y) + 0.5)
			t: f32
			switch f.kind {
			case .Solid:
			case .Linear:
				t = ((q.x - f.p[0]) * linear_dir.x + (q.y - f.p[1]) * linear_dir.y) * linear_scale
			case .Radial:
				ok: bool
				t, ok = radial_t(f.p, q)
				if !ok do continue
			case .Sweep:
				deg := math.atan2(q.y - f.p[1], q.x - f.p[0]) * 180 / math.PI
				if deg < 0 do deg += 360
				t = (deg - f.p[2]) / (f.p[3] - f.p[2])
			}
			src = colr_line_color(&f, t)
		}
		colr_over(&ctx.cv[y * ctx.w + x], src, cov)
	}
}

// Source over: `src` (premultiplied) at coverage `cov` onto `dst`.
@(private)
colr_over :: #force_inline proc(dst: ^[4]f32, src: [4]f32, cov: f32) {
	s := src * cov
	dst^ = s + dst^ * (1 - s.a)
}

// The color line's color at `t` with its extend mode.
@(private)
colr_line_color :: proc(f: ^Colr_Fill, t: f32) -> [4]f32 {
	t := t
	first, last := f.stops[0].pos, f.stops[len(f.stops) - 1].pos
	period := last - first
	if period > 1e-6 {
		switch f.extend {
		case 1: t = first + (t - first) - math.floor((t - first) / period) * period
		case 2:
			u := (t - first) / period
			u -= math.floor(u / 2) * 2
			if u > 1 do u = 2 - u
			t = first + u * period
		}
	}
	return raster.gradient_color(f.stops, t, false)
}

// The parameter of the two-circle gradient (centers, radii `p`: x0 y0 r0 x1
// y1 r1) at `q`: the largest t whose circle (center and radius moved from
// the first circle by t) passes through `q` with a radius of 0 or more; false
// where no circle does.
@(private)
radial_t :: proc(p: [6]f32, q: [2]f32) -> (t: f32, ok: bool) {
	cd := [2]f32{p[3] - p[0], p[4] - p[1]}
	dr := p[5] - p[2]
	pd := [2]f32{q.x - p[0], q.y - p[1]}
	a := cd.x * cd.x + cd.y * cd.y - dr * dr
	b := pd.x * cd.x + pd.y * cd.y + p[2] * dr
	c := pd.x * pd.x + pd.y * pd.y - p[2] * p[2]
	if abs(a) < 1e-9 {
		if abs(b) < 1e-9 do return
		t = c / (2 * b)
		return t, p[2] + t * dr >= 0
	}
	disc := b * b - a * c
	if disc < 0 do return
	root := math.sqrt(disc)
	t1, t2 := (b + root) / a, (b - root) / a
	hi, lo := max(t1, t2), min(t1, t2)
	if p[2] + hi * dr >= 0 do return hi, true
	if p[2] + lo * dr >= 0 do return lo, true
	return
}

// PaintComposite: the backdrop and the source each drawn on a canvas of their own, combined by the mode, the result over the canvas.
@(private)
colr_composite :: proc(ctx: ^Colr_Ctx, at: int, xf: raster.Affine, clip: Colr_Clip, depth: int) {
	c := ctx.c
	if ctx.mode == .Bounds {
		colr_paint(ctx, at + colr_off24(c, at + 1), xf, clip, depth + 1)
		colr_paint(ctx, at + colr_off24(c, at + 5), xf, clip, depth + 1)
		return
	}
	if ctx.groups >= COLR_MAX_GROUPS || !colr_spend(ctx, 3 * ctx.w * ctx.h) {
		ctx.failed = true
		return
	}
	ctx.groups += 1
	defer ctx.groups -= 1
	parent := ctx.cv
	backdrop := make([][4]f32, len(parent), context.temp_allocator)
	source := make([][4]f32, len(parent), context.temp_allocator)
	ctx.cv = backdrop
	colr_paint(ctx, at + colr_off24(c, at + 5), xf, clip, depth + 1)
	ctx.cv = source
	colr_paint(ctx, at + colr_off24(c, at + 1), xf, clip, depth + 1)
	ctx.cv = parent
	mode := colr_u8(c, at + 4)
	for j in 0 ..< len(parent) {
		s, b := source[j], backdrop[j]
		if s == {} && b == {} do continue
		parent[j] = colr_over_group(parent[j], colr_composite_pixel(mode, s, b))
	}
}

@(private)
colr_over_group :: #force_inline proc(dst, group: [4]f32) -> [4]f32 {
	return group + dst * (1 - group.a)
}

// `s` (source) composited with `b` (backdrop) by COLR composite mode `mode`
// (premultiplied pixels): the Porter-Duff operators, then the blend modes
// (raster's blend_pixel).
@(private)
colr_composite_pixel :: proc(mode: int, s, b: [4]f32) -> [4]f32 {
	sa, ba := s.a, b.a
	switch mode {
	case 0:  return {}
	case 1:  return s
	case 2:  return b
	case 3:  return s + b * (1 - sa)
	case 4:  return b + s * (1 - ba)
	case 5:  return s * ba
	case 6:  return b * sa
	case 7:  return s * (1 - ba)
	case 8:  return b * (1 - sa)
	case 9:  return s * ba + b * (1 - sa)
	case 10: return b * sa + s * (1 - ba)
	case 11: return s * (1 - ba) + b * (1 - sa)
	case 12: return {min(1, s.r + b.r), min(1, s.g + b.g), min(1, s.b + b.b), min(1, s.a + b.a)}
	}
	modes := [?]raster.Blend_Mode{
		.Screen, .Overlay, .Darken, .Lighten, .Color_Dodge, .Color_Burn, .Hard_Light, .Soft_Light, .Difference, .Exclusion, .Multiply, .Hue,
		.Saturation, .Color, .Luminosity,
	}
	if mode < 13 || mode - 13 >= len(modes) do return s + b * (1 - sa)
	return raster.blend_pixel(modes[mode - 13], s, b)
}

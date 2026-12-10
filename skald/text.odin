package skald

import "core:strings"
import stbtt "vendor:stb/truetype"
import kbts "vendor:kb_text_shape"

// The bundled Inter weights carry no TrueType hinting (stb_truetype never
// runs it) and no glyph names: `pyftsubset Inter-<w>.ttf --glyphs='*'
// --unicodes='*' --layout-features='*' --layout-scripts='*' --name-IDs='*'
// --name-languages='*' --notdef-outline --no-glyph-names --no-hinting
// --legacy-kern`; outlines, metrics and layout tables are unchanged.
@(private)
inter_regular := #load("../assets/fonts/Inter-Regular.ttf")
@(private)
inter_semibold := #load("../assets/fonts/Inter-SemiBold.ttf")
@(private)
inter_bold := #load("../assets/fonts/Inter-Bold.ttf")

@(private)
Face_Kind :: enum u8 {
	Outline,      // TrueType or CFF outlines (stb_truetype)
	Variable,     // TrueType outlines with gvar variations, at `coords` (font_gvar.odin)
	Cff2,         // CFF2 outlines at `coords` (font_cff2.odin)
	Color_Bitmap, // CBDT color bitmaps (font_cbdt.odin)
}

@(private)
Font_Face :: struct {
	info:      stbtt.fontinfo, // cmap and metrics for every kind
	kind:      Face_Kind,
	cff2:      Cff2,
	gvar:      Gvar,
	coords:    []f32, // variation coordinates (normalized) for `weight`
	cbdt:      Cbdt,
	data:      []byte, // owned when `owned` is set
	owned:     bool,
	weight:    u16,
	stretch:   f32, // percent (font-stretch); 100 = normal
	italic:    bool,
	underline: [2]f32, // position (top of the stroke, y up) and thickness, font units ('post')
	strike:    [2]f32, // the same for line-through ('OS/2')
	ascent:    f32, // font units
	descent:   f32, // font units, negative
	line_gap:  f32, // font units
	em_scale:  f32, // px per font unit at font-size 1px
	index:     int, // in ui.fonts.faces
	shaper:    ^kbts.shape_context, // shape.odin
}

@(private)
Font_Family :: struct {
	name:  string,
	faces: [dynamic]int,
}

Fonts :: struct {
	faces:         [dynamic]Font_Face,
	families:      [dynamic]Font_Family,
	glyphs:        map[Glyph_Key]Glyph,
	color_glyphs:  map[Glyph_Key]Color_Glyph, // emoji bitmaps (paint.odin)
	shaped:        map[Shape_Key]Shaped, // shape.odin
	breaks:        map[string]Text_Breaks, // segmentation per text (shape.odin)
	break_bytes:   int, // text bytes `breaks` holds
	lists:         [dynamic]Font_List, // resolved font-family lists (fallback.odin)
	feature_lists: [dynamic]Feature_List, // font-feature-settings lists (0: normal)
	system:        [dynamic]System_Font,
	system_listed: bool,
	fallback:      map[Fallback_Key]i32, // system face per character (-1: none)
}

// Rasterized glyph alpha mask, cached per face, glyph, size, subpixel offset
// and synthetic slant.
@(private)
Glyph_Key :: struct {
	face:  u16,
	sub_x: u8, // horizontal subpixel offset in quarters of a pixel
	slant: i8, // synthesized oblique, degrees (0 = upright)
	turn:  u8, // vertical text: 1 a clockwise quarter turn, 3 counterclockwise
	glyph: i32,
	size:  u32, // font size in 1/64 px
	blur:  u32, // Gaussian sigma in 1/8 px (text-shadow; 0 = sharp)
}

@(private)
Glyph :: struct {
	alpha:  []u8,
	w, h:   i32,
	x0, y0: i32, // offset of the bitmap from the pen position on the baseline
}

// Registers a TrueType/OpenType face under `family`. The data is copied.
// Add fonts before the stylesheets that name them. An `italic` face serves
// `font-style: italic` and `oblique`; without one, they are synthesized.
// `stretch` (percent) is the face's width for font-stretch; a variable font
// is instanced at `weight` and `stretch`.
add_font :: proc(ui: ^UI, family: string, data: []byte, weight: u16 = 400, italic := false, stretch: f32 = 100) -> bool {
	owned := make([]byte, len(data), ui.allocator)
	copy(owned, data)
	if !add_face(ui, family, owned, weight, italic, true, stretch) {
		delete(owned, ui.allocator)
		return false
	}
	ui.dirty = DIRTY_ALL
	return true
}

@(private)
fonts_init :: proc(ui: ^UI) {
	f := &ui.fonts
	f.faces = make([dynamic]Font_Face, 0, MAX_FACES, ui.allocator)
	f.families = make([dynamic]Font_Family, ui.allocator)
	f.glyphs = make(map[Glyph_Key]Glyph, ui.allocator)
	f.lists = make([dynamic]Font_List, ui.allocator)
	append(&f.lists, Font_List{count = 1}) // the initial font-family: Inter
	f.feature_lists = make([dynamic]Feature_List, ui.allocator)
	append(&f.feature_lists, Feature_List{})
	ok := add_face(ui, "Inter", inter_regular, 400, false, false)
	ok &&= add_face(ui, "Inter", inter_semibold, 600, false, false)
	ok &&= add_face(ui, "Inter", inter_bold, 700, false, false)
	assert(ok, "skald: bundled fonts failed to load")
}

@(private)
fonts_destroy :: proc(ui: ^UI) {
	f := &ui.fonts
	for face in f.faces {
		if face.owned do delete(face.data, ui.allocator)
		delete(face.coords, ui.allocator)
		kb_free(face.shaper)
	}
	shape_cache_clear(ui)
	delete(f.shaped)
	breaks_clear(ui)
	delete(f.breaks)
	for fam in f.families {
		delete(fam.name, ui.allocator)
		delete(fam.faces)
	}
	for _, g in f.glyphs do delete(g.alpha, ui.allocator)
	for _, g in f.color_glyphs do if g.image != nil {
		delete(g.image.pixels, ui.allocator)
		free(g.image, ui.allocator)
	}
	for sf in f.system {
		delete(sf.path, ui.allocator)
		delete(sf.ranges, ui.allocator)
	}
	delete(f.faces)
	delete(f.families)
	delete(f.glyphs)
	delete(f.color_glyphs)
	delete(f.lists)
	delete(f.feature_lists)
	delete(f.system)
	delete(f.fallback)
}

@(private)
add_face :: proc(ui: ^UI, family: string, data: []byte, weight: u16, italic, owned: bool, stretch: f32 = 100) -> bool {
	face, ok := load_face(data, weight, italic, owned, stretch, ui.allocator)
	if !ok do return false
	face_index := register_face(ui, face)
	if face_index < 0 {
		kb_free(face.shaper)
		return false
	}
	for &fam in ui.fonts.families {
		if strings.equal_fold(fam.name, family) {
			append(&fam.faces, face_index)
			return true
		}
	}
	fam := Font_Family{name = clone(family, ui.allocator), faces = make([dynamic]int, ui.allocator)}
	append(&fam.faces, face_index)
	append(&ui.fonts.families, fam)
	return true
}

// A face from font data (the first font of a collection): TrueType and CFF
// outlines through stb_truetype (variable TrueType fonts at `weight`), CFF2
// outlines (variable fonts at `weight`), or CBDT color bitmaps.
@(private)
load_face :: proc(data: []byte, weight: u16, italic, owned: bool, stretch: f32 = 100, allocator := context.allocator) -> (face: Font_Face, ok: bool) {
	face = Font_Face{data = data, owned = owned, weight = weight, italic = italic, stretch = stretch}
	offset := stbtt.GetFontOffsetForIndex(raw_data(data), 0)
	if offset < 0 do return
	if stbtt.InitFont(&face.info, raw_data(data), offset) {
		if gv, has := gvar_init(data, int(offset)); has {
			if coords := variation_coords(data, int(offset), f32(weight), stretch, allocator); coords != nil {
				face.gvar, face.coords, face.kind = gv, coords, .Variable
			}
		}
	} else {
		tables := bare_font_info(&face.info, data, int(offset)) or_return
		switch {
		case tables.cff2 != nil:
			face.cff2 = cff2_init(tables.cff2) or_return
			face.coords = variation_coords(data, int(offset), f32(weight), stretch, allocator)
			face.kind = .Cff2
		case tables.cblc != nil && tables.cbdt != nil:
			face.cbdt = cbdt_init(tables.cblc, tables.cbdt) or_return
			face.kind = .Color_Bitmap
		case:
			return
		}
	}
	asc, desc, gap: i32
	stbtt.GetFontVMetrics(&face.info, &asc, &desc, &gap)
	face.ascent, face.descent, face.line_gap = f32(asc), f32(desc), f32(gap)
	face.em_scale = stbtt.ScaleForMappingEmToPixels(&face.info, 1)
	line_metrics(&face, int(offset))
	if !shaper_init(&face) do return
	return face, true
}

// Faces never move (pointers to them are held while shaping loads fallback
// faces): their array is allocated once.
@(private)
MAX_FACES :: 256

// Adds a face (no family: fallback faces are found by coverage), or -1
// when there are MAX_FACES already. Shapes already cached stay valid: a
// fallback face is loaded while shaping the first text that needs it.
@(private)
register_face :: proc(ui: ^UI, face: Font_Face) -> int {
	f := &ui.fonts
	if len(f.faces) >= MAX_FACES do return -1
	append(&f.faces, face)
	f.faces[len(f.faces) - 1].index = len(f.faces) - 1
	return len(f.faces) - 1
}

@(private)
Font_Tables :: struct {
	cff2, cblc, cbdt: []byte,
}

// stb_truetype's font info for what it reads without outlines (cmap,
// metrics), for fonts whose glyphs it cannot draw; their outline tables.
// Its glyph lookups find no glyph data (index-to-loc format 2).
@(private)
bare_font_info :: proc(info: ^stbtt.fontinfo, data: []byte, start: int) -> (tables: Font_Tables, ok: bool) {
	if start + 12 > len(data) do return
	n := int(be16(data, start + 4))
	if start + 12 + 16 * n > len(data) do return
	cmap: int
	info^ = {data = raw_data(data), fontstart = i32(start), indexToLocFormat = 2}
	for k in 0 ..< n {
		rec := start + 12 + 16 * k
		at, size := int(be32(data, rec + 8)), int(be32(data, rec + 12))
		if at + size > len(data) do continue
		switch string(data[rec:][:4]) {
		case "cmap": cmap = at
		case "head": info.head = i32(at)
		case "hhea": info.hhea = i32(at)
		case "hmtx": info.hmtx = i32(at)
		case "maxp": if size >= 6 do info.numGlyphs = i32(be16(data, at + 4))
		case "CFF2": tables.cff2 = data[at:][:size]
		case "CBLC": tables.cblc = data[at:][:size]
		case "CBDT": tables.cbdt = data[at:][:size]
		}
	}
	if cmap == 0 || info.head == 0 || info.hhea == 0 || info.hmtx == 0 || cmap + 4 > len(data) do return
	// The Unicode subtable, as stb_truetype picks it.
	for k in 0 ..< int(be16(data, cmap + 2)) {
		rec := cmap + 4 + 8 * k
		if rec + 8 > len(data) do break
		platform, encoding := be16(data, rec), be16(data, rec + 2)
		if platform == 0 || (platform == 3 && (encoding == 1 || encoding == 10)) do info.index_map = i32(cmap + int(be32(data, rec + 4)))
	}
	return tables, info.index_map != 0
}

// Reads the underline ('post') and strikeout ('OS/2') metrics from the font's
// table directory at `start`; a missing table leaves typical values.
@(private)
line_metrics :: proc(face: ^Font_Face, start: int) {
	upem := 1 / face.em_scale
	face.underline = {-upem * 0.1, upem / 14}
	face.strike = {upem * 0.3, upem / 14}
	d := face.data
	be16 :: proc(d: []byte, at: int) -> int {return int(d[at]) << 8 | int(d[at + 1])}
	signed :: proc(v: int) -> f32 {return f32(v - 0x10000 if v >= 0x8000 else v)}
	if start + 12 > len(d) do return
	for k in 0 ..< be16(d, start + 4) {
		rec := start + 12 + 16 * k
		if rec + 16 > len(d) do return
		at := be16(d, rec + 8) << 16 | be16(d, rec + 10)
		switch string(d[rec:rec + 4]) {
		case "post":
			if at + 12 <= len(d) do face.underline = {signed(be16(d, at + 8)), signed(be16(d, at + 10))}
		case "OS/2":
			if at + 30 <= len(d) do face.strike = {signed(be16(d, at + 28)), signed(be16(d, at + 26))}
		}
	}
	face.underline[1] = max(face.underline[1], 1)
	face.strike[1] = max(face.strike[1], 1)
}

// The index of family `name` in ui.fonts.families.
@(private)
font_family_index :: proc(ui: ^UI, name: string) -> (int, bool) {
	switch strings.to_lower(name, context.temp_allocator) {
	case "sans-serif", "system-ui", "ui-sans-serif":
		return 0, true
	}
	for fam, i in ui.fonts.families {
		if strings.equal_fold(fam.name, name) do return i, true
	}
	return 0, false
}

@(private)
font_family_list :: proc(ui: ^UI) -> string {
	names := make([dynamic]string, context.temp_allocator)
	for fam in ui.fonts.families do append(&names, fam.name)
	return strings.join(names[:], ", ", context.temp_allocator)
}

// Face of font list `font`'s first family closest to `weight` (see
// family_face).
@(private)
face_for :: proc(ui: ^UI, font: Font_Id, weight: u16, italic := false, stretch: f32 = 100) -> int {
	list := ui.fonts.lists[int(font) if int(font) < len(ui.fonts.lists) else 0]
	return family_face(ui, int(list.ids[0]), weight, italic, stretch)
}

// Face of family `family` closest to `stretch`, then italic or upright as
// asked (an italic request falls back to upright faces, which paint then
// slants), then `weight` (CSS font matching's order).
@(private)
family_face :: proc(ui: ^UI, family: int, weight: u16, italic := false, stretch: f32 = 100) -> int {
	fam := ui.fonts.families[family if family < len(ui.fonts.families) else 0]
	best, best_dist := fam.faces[0], max(int)
	for fi in fam.faces {
		f := &ui.fonts.faces[fi]
		d := int(abs(f.stretch - stretch) * 100) * 100_000 + (0 if f.italic == italic else 10_000) + abs(int(f.weight) - int(weight))
		if d < best_dist {
			best, best_dist = fi, d
		}
	}
	return best
}

// The face a style's text uses.
@(private)
style_face :: proc(ui: ^UI, s: ^Style) -> int {
	return face_for(ui, s.font, s.font_weight, s.font_style != .Normal, s.font_stretch)
}

// Line height in px: the style's, or with line-height: normal the face's
// ascent + descent + line gap, the largest of `face` and the fallback faces
// `extra` (face + 1; 0 ends) the text uses.
@(private)
line_height_px :: proc(ui: ^UI, face: ^Font_Face, s: ^Style, extra: []u16 = nil) -> f32 {
	switch s.line_height.unit {
	case .Px:          return s.line_height.value
	case .Em:          return s.line_height.value * s.font_size
	case .Rem, .Vw, .Vh, .Vmin, .Vmax: // px after styling
	case .Auto, .Percent:
	}
	asc, desc, gap := face.ascent * face.em_scale, -face.descent * face.em_scale, face.line_gap * face.em_scale
	for e in extra {
		if e == 0 do break
		f := &ui.fonts.faces[e - 1]
		asc, desc, gap = max(asc, f.ascent * f.em_scale), max(desc, -f.descent * f.em_scale), max(gap, f.line_gap * f.em_scale)
	}
	return (asc + desc + gap) * s.font_size
}

// Width of one line of text in px (no wrapping), shaped.
@(private)
line_width :: proc(ui: ^UI, face: ^Font_Face, scale: f32, line: string, opts := Shape_Opts{}) -> f32 {
	return shape(ui, face, line, opts).width * scale
}

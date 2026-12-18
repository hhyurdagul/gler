package skald

import "core:math"
import "core:slice"
import "core:strings"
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
	Glyf,         // static TrueType outlines (font_gvar.odin's reader, no variations)
	Variable,     // TrueType outlines with gvar variations, at `coords` (font_gvar.odin)
	Cff,          // CFF or CFF2 outlines, at `coords` for CFF2 (font_cff2.odin)
	Color_Bitmap, // CBDT color bitmaps (font_cbdt.odin)
}

@(private)
Font_Face :: struct {
	kind:      Face_Kind,
	cff:       Cff2,
	start:     int, // the font's table directory in `data`
	index_in_file: int, // which font of a collection `data` is (0 for a single font)
	cmap:      []byte, // codepoint subtable to the end of 'cmap' (sfnt.odin)
	latin:     [256]u16, // the glyphs of the first 256 codepoints, looked up once (face_glyph)
	hmtx:      []byte,
	h_metrics: int, // hhea.numberOfHMetrics
	space:     int, // the space's advance, font units (tab stops, shape_opts)
	glyphs:    int, // maxp.numGlyphs
	gvar:      Gvar,
	coords:    []f32, // variation coordinates (normalized) for `weight`
	hvar:      []byte, // 'HVAR' of a variable CFF2 face: its advances at `coords` (font_cff2.odin)
	cbdt:      Cbdt,
	data:      []byte, // owned when `owned` is set
	shaper_data: []byte, // the copy of `data` the shaper reads, when it hides a table (shaper_font_data); heap-allocated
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
	glyph_bytes:   int, // what `glyphs` holds (glyph_cost), trimmed at GLYPH_CACHE_BYTES
	color_glyphs:  map[Glyph_Key]Color_Glyph, // emoji bitmaps (paint.odin)
	solid:         []u8, // GLYPH_TILE² px of full ink: the mask of every tile that is all ink (paint.odin)
	color_bytes:   int, // what `color_glyphs` holds, trimmed at COLOR_GLYPH_CACHE_BYTES
	// Counts the trims that freed a mask or bitmap: the GPU atlases key them
	// by address, which a new one may reuse (a GPU that saw another count
	// resets them, gpu_sync_atlas).
	atlas_epoch:   u64,
	shaped:        map[Shape_Key]Shaped, // shape.odin
	breaks:        map[string]Text_Breaks, // segmentation per text (shape.odin)
	break_bytes:   int, // text bytes `breaks` holds
	shape_limit:   int, // entries `shaped` may hold before the next update trims it (SHAPE_CACHE_MAX)
	break_limit:   int, // text bytes `breaks` may hold before the next update trims it (BREAK_CACHE_BYTES)
	segment_bytes: int, // a left-to-right run longer than this is shaped in pieces (SHAPE_SEGMENT_BYTES, shape_split.odin)
	shape_cuts:    int, // the cuts taken so far (statistics)
	lists:         [dynamic]Font_List, // resolved font-family lists (fallback.odin)
	feature_lists: [dynamic]Feature_List, // font-feature-settings lists (0: normal)
	system:        [dynamic]System_Font,
	system_listed: bool,
	fallback:      map[Fallback_Key]i32, // system face per character (-1: none)
}

// Rasterized glyph alpha mask, cached per face, glyph, size, subpixel offset
// and synthetic slant. A glyph too large for one mask is cached as tiles
// (`tiled`): `tile` is a tile's index in the grid of GLYPH_TILE cells over the
// glyph's own pixels, counted from its pen position.
@(private)
Glyph_Key :: struct {
	face:  u16,
	sub_x: u8, // horizontal subpixel offset in quarters of a pixel
	slant: i8, // synthesized oblique, degrees (0 = upright)
	turn:  u8, // vertical text: 1 a clockwise quarter turn, 3 counterclockwise
	tiled: bool,
	tile:  [2]i16,
	glyph: i32,
	size:  u32, // font size in 1/64 px
	blur:  u32, // Gaussian sigma in 1/8 px (text-shadow; 0 = sharp)
}

@(private)
Glyph :: struct {
	alpha:  []u8,
	w, h:   i32,
	x0, y0: i32, // offset of the bitmap from the pen position on the baseline
	used:   u64, // the frame that last drew it (cache eviction)
	solid:  bool, // a GLYPH_TILE² tile of nothing but ink: `alpha` is empty, Fonts.solid stands for it
}

// Rasterized masks (and the emoji bitmaps) are cached for the life of the
// app until a cache outgrows its budget; the next `update` then frees the
// ones least recently drawn, down to half the budget. Whatever the last
// frame drew stays (its draw list points at the masks).
GLYPH_CACHE_BYTES :: 4 << 20
COLOR_GLYPH_CACHE_BYTES :: 16 << 20

// What a cache entry counts for: its map slot and its pixels.
@(private)
GLYPH_ENTRY_BYTES :: size_of(Glyph_Key) + size_of(Glyph)

@(private)
glyph_cost :: proc(g: Glyph) -> int {
	return GLYPH_ENTRY_BYTES + len(g.alpha)
}

@(private)
color_glyph_cost :: proc(g: Color_Glyph) -> int {
	return GLYPH_ENTRY_BYTES + (4 * len(g.image.pixels) if g.image != nil else 0)
}

// The cached mask for `key`, marked as drawn in this frame.
@(private)
glyph_cache_get :: proc(ui: ^UI, key: Glyph_Key) -> (Glyph, bool) {
	g, ok := &ui.fonts.glyphs[key]
	if !ok do return {}, false
	g.used = ui.frame
	return g^, true
}

// Caches `glyph` (not cached yet) for `key`, drawn in this frame.
@(private)
glyph_cache_put :: proc(ui: ^UI, key: Glyph_Key, glyph: Glyph) -> Glyph {
	g := glyph
	g.used = ui.frame
	ui.fonts.glyphs[key] = g
	ui.fonts.glyph_bytes += glyph_cost(g)
	return g
}

@(private)
color_glyph_cache_get :: proc(ui: ^UI, key: Glyph_Key) -> (Color_Glyph, bool) {
	g, ok := &ui.fonts.color_glyphs[key]
	if !ok do return {}, false
	g.used = ui.frame
	return g^, true
}

@(private)
color_glyph_cache_put :: proc(ui: ^UI, key: Glyph_Key, glyph: Color_Glyph) -> Color_Glyph {
	g := glyph
	g.used = ui.frame
	ui.fonts.color_glyphs[key] = g
	ui.fonts.color_bytes += color_glyph_cost(g)
	return g
}

// Called at the start of `update`, when the last draw list is done with: over
// budget, frees the entries least recently drawn (never one drawn in the
// current frame) until half the budget is left.
@(private)
glyph_cache_trim :: proc(ui: ^UI) {
	f := &ui.fonts
	Stale :: struct {
		used: u64,
		key:  Glyph_Key,
	}
	if f.glyph_bytes > GLYPH_CACHE_BYTES {
		line_masks_mark(ui) // the masks lines drew without a lookup
		old := make([dynamic]Stale, 0, len(f.glyphs), context.temp_allocator)
		for key, g in f.glyphs do if g.used < ui.frame do append(&old, Stale{g.used, key})
		sort_by(old[:], proc(a, b: Stale) -> bool {return a.used < b.used})
		for e in old {
			if f.glyph_bytes <= GLYPH_CACHE_BYTES / 2 do break
			g := f.glyphs[e.key]
			f.glyph_bytes -= glyph_cost(g)
			delete(g.alpha, ui.allocator)
			delete_key(&f.glyphs, e.key)
			f.atlas_epoch += 1
		}
	}
	if f.color_bytes > COLOR_GLYPH_CACHE_BYTES {
		old := make([dynamic]Stale, 0, len(f.color_glyphs), context.temp_allocator)
		for key, g in f.color_glyphs do if g.used < ui.frame do append(&old, Stale{g.used, key})
		sort_by(old[:], proc(a, b: Stale) -> bool {return a.used < b.used})
		for e in old {
			if f.color_bytes <= COLOR_GLYPH_CACHE_BYTES / 2 do break
			g := f.color_glyphs[e.key]
			f.color_bytes -= color_glyph_cost(g)
			if g.image != nil {
				delete(g.image.pixels, ui.allocator)
				free(g.image, ui.allocator)
			}
			delete_key(&f.color_glyphs, e.key)
			f.atlas_epoch += 1
		}
	}
}

// Registers a TrueType/OpenType face under `family`. The data is copied.
// Of a collection (.ttc, .otc) the font whose 'name' table gives `family`
// as its family is read (the nearest in italic, then weight, when several
// do), else its first. Adding a face the family already has (same font,
// weight, italic and stretch) changes nothing: a stylesheet's @font-face
// reloads with it.
// Add fonts before the stylesheets that name them. An `italic` face serves
// `font-style: italic` and `oblique`; without one, they are synthesized.
// `stretch` (percent) is the face's width for font-stretch; a variable font
// is instanced at `weight` and `stretch`.
add_font :: proc(ui: ^UI, family: string, data: []byte, weight: u16 = 400, italic := false, stretch: f32 = 100) -> bool {
	return add_font_checked(ui, family, data, weight, italic, stretch) == ""
}

// `add_font`, returning why the font did not load ("" when it did).
@(private)
add_font_checked :: proc(ui: ^UI, family: string, data: []byte, weight: u16, italic: bool, stretch: f32) -> string {
	index := collection_font(data, family, {weight, weight}, italic)
	if family_has_face(ui, family, data, index, weight, italic, stretch) do return ""
	owned := make([]byte, len(data), ui.allocator)
	copy(owned, data)
	if err := add_face(ui, family, owned, weight, italic, true, stretch, index = index); err != "" {
		delete(owned, ui.allocator)
		return err
	}
	ui.dirty = DIRTY_ALL
	return ""
}

// Whether family `family` has a face of exactly this font (file and
// collection index) and style.
@(private)
family_has_face :: proc(ui: ^UI, family: string, data: []byte, index: int, weight: u16, italic: bool, stretch: f32) -> bool {
	for fam in ui.fonts.families do if strings.equal_fold(fam.name, family) {
		for fi in fam.faces {
			f := &ui.fonts.faces[fi]
			if f.index_in_file == index && f.weight == weight && f.italic == italic && f.stretch == stretch && slice.equal(f.data, data) do return true
		}
	}
	return false
}

@(private)
fonts_init :: proc(ui: ^UI) {
	f := &ui.fonts
	f.faces = make([dynamic]Font_Face, 0, MAX_FACES, ui.allocator)
	f.families = make([dynamic]Font_Family, ui.allocator)
	// Every cache lives on ui.allocator, whatever allocator is current when
	// it first fills.
	f.glyphs = make(map[Glyph_Key]Glyph, ui.allocator)
	f.color_glyphs = make(map[Glyph_Key]Color_Glyph, ui.allocator)
	f.shaped = make(map[Shape_Key]Shaped, ui.allocator)
	f.shape_limit, f.break_limit, f.segment_bytes = SHAPE_CACHE_MAX, BREAK_CACHE_BYTES, SHAPE_SEGMENT_BYTES
	f.breaks = make(map[string]Text_Breaks, ui.allocator)
	f.fallback = make(map[Fallback_Key]i32, ui.allocator)
	f.lists = make([dynamic]Font_List, ui.allocator)
	append(&f.lists, Font_List{count = 1}) // the initial font-family: Inter
	f.feature_lists = make([dynamic]Feature_List, ui.allocator)
	append(&f.feature_lists, Feature_List{})
	ok := add_face(ui, "Inter", inter_regular, 400, false, false, lazy_shaper = true) == ""
	ok &&= add_face(ui, "Inter", inter_semibold, 600, false, false, lazy_shaper = true) == ""
	ok &&= add_face(ui, "Inter", inter_bold, 700, false, false, lazy_shaper = true) == ""
	assert(ok, "skald: bundled fonts failed to load")
}

@(private)
fonts_destroy :: proc(ui: ^UI) {
	f := &ui.fonts
	for &face in f.faces {
		if face.owned do delete(face.data, ui.allocator)
		delete(face.coords, ui.allocator)
		shaper_free(&face)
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
	delete(f.solid, ui.allocator)
	delete(f.glyphs)
	delete(f.color_glyphs)
	delete(f.lists)
	delete(f.feature_lists)
	delete(f.system)
	delete(f.fallback)
}

@(private)
add_face :: proc(ui: ^UI, family: string, data: []byte, weight: u16, italic, owned: bool, stretch: f32 = 100, lazy_shaper := false, index := 0) -> (err: string) {
	face, load_err := load_face(data, weight, italic, owned, stretch, ui.allocator, lazy_shaper, index)
	if load_err != "" do return load_err
	face_index := register_face(ui, face)
	if face_index < 0 {
		delete(face.coords, ui.allocator)
		shaper_free(&face)
		return "too many fonts are loaded"
	}
	for &fam in ui.fonts.families {
		if strings.equal_fold(fam.name, family) {
			append(&fam.faces, face_index)
			return ""
		}
	}
	fam := Font_Family{name = clone(family, ui.allocator), faces = make([dynamic]int, ui.allocator)}
	append(&fam.faces, face_index)
	append(&ui.fonts.families, fam)
	return ""
}

// A face from font `index` of font data (a collection's, else 0), after `sfnt_parse`
// has checked it: TrueType outlines (variable fonts at `weight`), CFF
// outlines, CFF2 outlines (variable fonts at `weight`), or CBDT color
// bitmaps. A font that does not load gives `err` (temp-allocated), the face
// owning nothing.
@(private)
load_face :: proc(data: []byte, weight: u16, italic, owned: bool, stretch: f32 = 100, allocator := context.allocator, lazy_shaper := false, index := 0) -> (face: Font_Face, err: string) {
	s, parse_err := sfnt_parse(data, index)
	if parse_err != "" do return face, parse_err
	face = Font_Face {
		data      = data,
		owned     = owned,
		weight    = weight,
		italic    = italic,
		stretch   = stretch,
		start     = s.start,
		index_in_file = index,
		cmap      = s.cmap,
		hmtx      = s.tables[.Hmtx],
		h_metrics = s.h_metrics,
		glyphs    = s.glyphs,
		ascent    = f32(s.ascent),
		descent   = f32(s.descent),
		line_gap  = f32(s.line_gap),
		em_scale  = 1 / f32(s.upem),
	}
	for cp in 0 ..< len(face.latin) {
		g := cmap_glyph(face.cmap, rune(cp))
		face.latin[cp] = u16(g) if g >= 0 && g < face.glyphs else 0
	}
	switch {
	case .Glyf in s.has:
		face.kind = .Glyf
		face.gvar = Gvar{glyf = s.tables[.Glyf], loca = s.tables[.Loca], long_loca = s.long_loca, glyphs = s.glyphs}
		if gv, has := gvar_init(data, s.start); has {
			if coords := variation_coords(data, s.start, f32(weight), stretch, allocator); coords != nil {
				face.gvar, face.coords, face.kind = gv, coords, .Variable
			}
		}
	case .Cff in s.has:
		ok: bool
		face.cff, ok = cff1_init(s.tables[.Cff])
		if !ok do return face, "table 'CFF ' is damaged"
		face.kind = .Cff
	case .Cff2 in s.has:
		ok: bool
		face.cff, ok = cff2_init(s.tables[.Cff2])
		if !ok do return face, "table 'CFF2' is damaged"
		face.coords = variation_coords(data, s.start, f32(weight), stretch, allocator)
		if face.coords != nil do face.hvar, _ = cff2_table(data, s.start, "HVAR")
		face.kind = .Cff
	case:
		ok: bool
		face.cbdt, ok = cbdt_init(s.tables[.Cblc], s.tables[.Cbdt])
		if !ok do return face, "tables 'CBLC' and 'CBDT' are damaged"
		face.kind = .Color_Bitmap
	}
	line_metrics(&face, s.start)
	face.space = int(math.round(face_h_advance(&face, face_glyph(&face, ' '))))
	if !lazy_shaper && !shaper_init(&face) {
		delete(face.coords, allocator)
		return face, "the text shaper cannot read the font"
	}
	return face, ""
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

// Reads the underline ('post') and strikeout ('OS/2') metrics from the font's
// table directory at `start`; a missing table leaves typical values.
@(private)
line_metrics :: proc(face: ^Font_Face, start: int) {
	upem := 1 / face.em_scale
	face.underline = {-upem * 0.1, upem / 14}
	face.strike = {upem * 0.3, upem / 14}
	signed :: proc(v: int) -> f32 {return f32(v - 0x10000 if v >= 0x8000 else v)}
	// Each table must hold the fields read: its own length, not the file's.
	if post, ok := cff2_table(face.data, start, "post"); ok && len(post) >= 12 {
		thickness, _ := sfnt_u16(post, 10)
		position, _ := sfnt_u16(post, 8)
		face.underline = {signed(position), signed(thickness)}
	}
	if os2, ok := cff2_table(face.data, start, "OS/2"); ok && len(os2) >= 30 {
		thickness, _ := sfnt_u16(os2, 26)
		position, _ := sfnt_u16(os2, 28)
		face.strike = {signed(position), signed(thickness)}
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
	best, best_dist := fam.faces[0], max(i64)
	for fi in fam.faces {
		f := &ui.fonts.faces[fi]
		// 64-bit: `int` is 32 bits on wasm, where a stretch far from the face's
		// (a percentage in the thousands) would overflow it; the clamp keeps
		// the float conversion in range.
		d := i64(min(abs(f.stretch - stretch), 1e6) * 100) * 100_000 + (0 if f.italic == italic else 10_000) + i64(abs(int(f.weight) - int(weight)))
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
	case .Em:          return em_px(s.line_height.value, s.font_size)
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

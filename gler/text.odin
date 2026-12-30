package gler

import "base:runtime"
import "core:math"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import kbts "vendor:kb_text_shape"

// The bundled Inter weights carry no TrueType hinting (stb_truetype never
// runs it) and no glyph names: `pyftsubset Inter-<w>.ttf --glyphs='*'
// --unicodes='*' --layout-features='*' --layout-scripts='*' --name-IDs='*'
// --name-languages='*' --notdef-outline --no-glyph-names --no-hinting
// --legacy-kern`; outlines, metrics and layout tables are unchanged.
@(private)
inter_regular := #load("../assets/fonts/Inter-Regular.ttf")

// Compile the bundled semibold and bold in (default) or out:
// -define:GLER_BOLD_FONTS=false makes an app 0.6 MB smaller. Bold text then
// draws in Inter Regular unless the app brings a face for it (`add_font`):
// for apps with fonts of their own, or that use one weight.
GLER_BOLD_FONTS :: #config(GLER_BOLD_FONTS, true)

when GLER_BOLD_FONTS {
	@(private)
	inter_semibold := #load("../assets/fonts/Inter-SemiBold.ttf")
	@(private)
	inter_bold := #load("../assets/fonts/Inter-Bold.ttf")
}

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
	// What the face is registered for (Face_Desc); its instance's `weight`,
	// `stretch` and `slant` lie in these ranges.
	weights:   [2]u16,
	stretches: [2]f32,
	slants:    [2]f32, // oblique angles, degrees clockwise; {0, 0}: upright (or italic)
	slant:     f32, // the instance's oblique angle (a variable font with a 'slnt' axis is instanced at it)
	slnt:      bool, // the font has a 'slnt' axis
	ital_axis: bool, // the font has an 'ital' axis
	opsz_axis: bool, // the font has an 'opsz' axis
	ital:      bool, // the instance's 'ital' axis is at 1
	opsz:      u16, // the instance's 'opsz' (font-optical-sizing: the font size, whole CSS px); 0: its default
	vars:      Variation_Ref, // the font-variation-settings the instance was made with (ui.fonts.variation_lists)
	italic_dir: i8, // an italic face's slant: 1 clockwise (CSS `left`), -1 counter-clockwise (`right`), 0 unknown (taken as clockwise)
	auto:      bit_set[Face_Auto], // the ranges the font gave (Face_Desc)
	ranges:    [][2]rune, // unicode-range, sorted and merged; nil: every character (owned by the face with `base` -1)
	family:    int, // in ui.fonts.families; -1: none (system faces)
	composite: bool, // its family has other faces of the same weights, stretches and style (unicode-range pieces: face_for_cluster)
	base:      int, // the face this is an instance of (face_instance); -1: a face of its own
	cmap:      []byte, // codepoint subtable to the end of 'cmap' (sfnt.odin)
	latin:     [256]u16, // the glyphs of the first 256 codepoints, each looked up once (face_glyph), GLYPH_UNKNOWN before
	hmtx:      []byte,
	h_metrics: int, // hhea.numberOfHMetrics
	space:     int, // the space's advance, font units (tab stops, shape_opts)
	glyphs:    int, // maxp.numGlyphs
	gvar:      Gvar,
	coords:    []f32, // variation coordinates (normalized) for `weight`
	hvar:      []byte, // 'HVAR' of a variable CFF2 face: its advances at `coords` (font_cff2.odin)
	vvar:      []byte, // 'VVAR' of a variable face: its vertical advances at `coords` (vertical_advance)
	cbdt:      Cbdt,
	colr:      Colr, // COLR/CPAL color layers and paints (font_colr.odin)
	sbix:      Sbix, // 'sbix' bitmaps (font_sbix.odin)
	colors:    bit_set[Color_Source], // the color glyph sources the face has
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
	heap:      ^runtime.Allocator, // the UI's allocator: the shaper lives on it (kbts_heap)
}

@(private)
Font_Family :: struct {
	name:  string,
	faces: [dynamic]int,
}

@(private)
Fonts :: struct {
	faces:         [dynamic]^Font_Face, // each allocated on its own: a face never moves (register_face)
	families:      [dynamic]Font_Family,
	glyphs:        map[Glyph_Key]Glyph,
	glyph_bytes:   int, // what `glyphs` holds (glyph_cost), trimmed at GLYPH_CACHE_BYTES
	color_glyphs:  map[Glyph_Key]Color_Glyph, // emoji bitmaps (glyph_raster.odin)
	solid:         []u8, // GLYPH_TILE² px of full ink: the mask of every tile that is all ink (glyph_raster.odin)
	color_bytes:   int, // what `color_glyphs` holds, trimmed at COLOR_GLYPH_CACHE_BYTES
	// Counts the trims that freed a mask or bitmap: the GPU atlases key them
	// by address, which a new one may reuse (a GPU that saw another count
	// resets them, gpu_sync_atlas).
	atlas_epoch:   u64,
	shaped:        map[Shape_Key]Shaped, // shape.odin
	no_text:       Shaped, // the shape of ""
	shape_bytes:   int, // what `shaped` holds (shaped_cost), trimmed at SHAPE_CACHE_BYTES
	shape_look:    u64, // the frame to look through it again at: what was in use may be no more
	shape_mark:    int, // ...or, once it was trimmed, at these: what was in use then and some more
	breaks:        map[string]Text_Breaks, // segmentation per text (shape.odin)
	break_bytes:   int, // text bytes `breaks` holds
	shapes_stale:  bool, // a feature list was freed: `shaped` holds shapes made with its ref (lists_sweep); shape_cache_trim drops them all
	shape_limit:   int, // entries `shaped` may hold before the next update trims it (SHAPE_CACHE_MAX)
	break_limit:   int, // text bytes `breaks` may hold before the next update trims it (BREAK_CACHE_BYTES)
	segment_bytes: int, // a left-to-right run longer than this is shaped in pieces (SHAPE_SEGMENT_BYTES, shape_split.odin)
	shape_cuts:    int, // the cuts taken so far (statistics)
	wrap_steps:    int, // positions the line breaker visited, plus the runs it checked to find a tab's (tests: work stays linear in the text)
	lists:         [dynamic]Font_List, // resolved font-family lists (fallback.odin)
	feature_lists: [dynamic]Feature_List, // font-feature-settings lists (0: normal)
	variation_lists: [dynamic]Variation_List, // font-variation-settings lists (0: normal)
	system:        [dynamic]System_Font, // read so far, best first: the first system_known in their final order (fallback.odin)
	system_known:  int,
	system_files:  [dynamic]System_File, // by bound: the first system_read read
	system_read:   int,
	system_listed: bool,
	fallback:      map[Fallback_Key]i32, // system face per character (-1: none)
	instances:     map[Instance_Key]i32, // variable faces' instances at other weights and stretches (face_instance)
	instanced:     int, // instances made (face_instance, MAX_INSTANCES)
	matched:       [16]struct {key: Face_Match, face: int}, // family_face's last answers
	generics:      [Generic_Group]i32, // the family each generic names: 0 not looked up yet, else its index + 1 (font_generic.odin)
}

@(private)
Instance_Key :: struct {
	base:    i32,
	weight:  u16,
	stretch: f32,
	slant:   f32,
	ital:    bool,
	opsz:    u16,
	vars:    Variation_Ref,
}

// What a face serves in font matching (`add_font`'s arguments, an
// `@font-face`'s descriptors): ranges of weight, stretch and oblique angle
// (a single value is a range of one; an upright face is oblique 0deg),
// italic, and the characters it is used for. `auto`: descriptors the font
// itself gives (CSS Fonts 4's `auto`, filled in when it loads: face_auto).
@(private)
Face_Desc :: struct {
	weights:   [2]u16,
	stretches: [2]f32, // percent
	slants:    [2]f32, // degrees clockwise
	italic:    bool,
	italic_dir: i8, // an italic face's slant (font-style: left, right): 1 clockwise, -1 counter-clockwise; 0: the font's own ('post' italicAngle)
	auto:      bit_set[Face_Auto],
	ranges:    [][2]rune, // sorted and merged; nil: every character
}

@(private)
Face_Auto :: enum u8 {
	Weight,
	Stretch,
	Style,
}

// A style's font-style as font matching asks for it: italic, else an
// oblique angle (degrees clockwise; normal is 0). `left` and `right` are
// italic with a direction (`dir`: 1 clockwise, -1 counter-clockwise; 0:
// either) and the angle of the oblique that stands in for a missing italic.
@(private)
Style_Slant :: struct {
	italic: bool,
	angle:  f32,
	dir:    i8,
}

@(private)
style_slant :: proc(s: ^Style) -> Style_Slant {
	switch s.font_style {
	case .Normal:  return {}
	case .Italic:  return {italic = true}
	case .Left:    return {italic = true, angle = s.oblique_angle, dir = 1}
	case .Right:   return {italic = true, angle = s.oblique_angle, dir = -1}
	case .Oblique: return {angle = s.oblique_angle}
	}
	return {}
}

// Rasterized glyph alpha mask, cached per face, glyph, size, subpixel offset
// and synthetic slant. A glyph too large for one mask is cached as tiles
// (`tiled`): `tile` is a tile's index in the grid of GLYPH_TILE cells over the
// glyph's own pixels, counted from its pen position.
@(private)
Glyph_Key :: struct {
	face:  u16,
	sub_x: u8, // horizontal subpixel offset in quarters of a pixel
	sub_y: u8, // drawn through a transform (xf): the vertical one
	slant: i8, // synthesized oblique, degrees (0 = upright)
	turn:  u8, // vertical text: 1 a clockwise quarter turn, 3 counterclockwise
	tiled: bool,
	tile:  [2]i16,
	glyph: i32,
	size:  u32, // font size in 1/64 px
	blur:  u32, // Gaussian sigma in 1/8 px (text-shadow; 0 = sharp)
	fg:    u32, // a COLR glyph that paints with the text color: that color (packed RGBA), else 0
	xf:    [4]f32, // rasterized in window px through this linear map (get_device_glyph), else 0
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
// frame drew stays (its draw list points at the masks), and all of them while
// a picture of what went shows (leave.odin), whose commands point at masks too.
GLYPH_CACHE_BYTES :: 4 << 20
@(private)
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
	// A picture draws its masks each frame without asking for them: none is
	// freed while one shows. Pictures that follow each other without end do
	// not keep a cache growing: at twice its budget they go.
	if len(ui.leaving) > 0 {
		if f.glyph_bytes <= 2 * GLYPH_CACHE_BYTES && f.color_bytes <= 2 * COLOR_GLYPH_CACHE_BYTES do return
		leave_clear(ui)
	}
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

// Registers a TrueType/OpenType face under `family` (or a WOFF or WOFF2 one
// once its package is imported: decode_font_file). The data is copied.
// Of a collection (.ttc, .otc) the font whose 'name' table gives `family`
// as its family is read (the nearest in italic, then weight, when several
// do), else its first. Adding a face the family already has (same font,
// weight, italic and stretch) changes nothing: a stylesheet's @font-face
// reloads with it.
// Add fonts before the stylesheets that name them. An `italic` face serves
// `font-style: italic` and `oblique`; without one, they are synthesized.
// `stretch` (percent) is the face's width for font-stretch; a variable font
// is instanced at `weight` and `stretch`. Returns why it did not load, "" when
// it did.
@(require_results)
add_font :: proc(ui: ^UI, family: string, data: []byte, weight: u16 = 400, italic := false, stretch: f32 = 100) -> string {
	return add_font_checked(ui, family, data, {weights = {weight, weight}, stretches = {stretch, stretch}, italic = italic})
}

// `add_font` for a face of `desc` (its ranges are copied), returning why the
// font did not load ("" when it did).
@(private)
add_font_checked :: proc(ui: ^UI, family: string, file: []byte, desc: Face_Desc) -> string {
	data, derr := decode_font_file(file, ui.allocator)
	if derr != "" do return derr
	decoded := raw_data(data) != raw_data(file) // then `data` is ours (ui.allocator)
	weights := desc.weights
	if .Weight in desc.auto do weights = {400, 400}
	index := collection_font(data, family, weights, desc.italic || desc.slants != {})
	d := face_auto(data, index, desc)
	if family_has_face(ui, family, data, index, d) {
		if decoded do delete(data, ui.allocator)
		return ""
	}
	owned := data
	if !decoded {
		owned = make([]byte, len(data), ui.allocator)
		copy(owned, data)
	}
	if d.ranges != nil do d.ranges = slice.clone(d.ranges, ui.allocator)
	if err := add_face(ui, family, owned, d, true, index = index); err != "" {
		delete(owned, ui.allocator)
		delete(d.ranges, ui.allocator)
		return err
	}
	ui.dirty = DIRTY_ALL
	return ""
}

// Whether family `family` has a face of exactly this font (file and
// collection index) and descriptors.
@(private)
family_has_face :: proc(ui: ^UI, family: string, data: []byte, index: int, desc: Face_Desc) -> bool {
	for fam in ui.fonts.families do if strings.equal_fold(fam.name, family) {
		for fi in fam.faces {
			f := ui.fonts.faces[fi]
			if f.index_in_file == index && same_style(face_desc(f), desc) && slice.equal(f.ranges, desc.ranges) && slice.equal(f.data, data) do return true
		}
	}
	return false
}

// A face's descriptors, its unicode-range left out.
@(private)
face_desc :: proc(f: ^Font_Face) -> Face_Desc {
	return {weights = f.weights, stretches = f.stretches, slants = f.slants, italic = f.italic, italic_dir = f.italic_dir, auto = f.auto}
}

// Whether two descriptors are written alike (their unicode-ranges aside):
// the same values, or `auto` for the same ones (unicode-range pieces of one
// font may be files whose own ranges differ).
@(private)
same_style :: proc(a, b: Face_Desc) -> bool {
	if a.auto != b.auto do return false
	if .Weight not_in a.auto && a.weights != b.weights do return false
	if .Stretch not_in a.auto && a.stretches != b.stretches do return false
	return .Style in a.auto || (a.slants == b.slants && a.italic == b.italic)
}

// `desc` with the values of its `auto` descriptors (CSS Fonts 4) read from
// font `index` of `data`: a variable font's own range of its 'wght', 'wdth'
// or 'slnt' axis (oblique angles the negated 'slnt' values), else normal
// (400, 100%, upright). It stays `auto` for same_style.
@(private)
face_auto :: proc(data: []byte, index: int, desc: Face_Desc) -> Face_Desc {
	d := desc
	if d.auto == {} do return d
	start, _ := sfnt_font_start(data, index)
	if .Weight in d.auto {
		d.weights = {400, 400}
		if lo, hi, ok := fvar_axis(data, start, "wght"); ok do d.weights = {u16(clamp(math.round(lo), 1, 1000)), u16(clamp(math.round(hi), 1, 1000))}
	}
	if .Stretch in d.auto {
		d.stretches = {100, 100}
		if lo, hi, ok := fvar_axis(data, start, "wdth"); ok && lo > 0 do d.stretches = {lo, hi}
	}
	if .Style in d.auto {
		d.slants, d.italic = {}, false
		if lo, hi, ok := fvar_axis(data, start, "slnt"); ok do d.slants = {clamp(-hi, -90, 90), clamp(-lo, -90, 90)}
	}
	return d
}

@(private)
fonts_init :: proc(ui: ^UI) {
	f := &ui.fonts
	f.faces = make([dynamic]^Font_Face, ui.allocator)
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
	f.variation_lists = make([dynamic]Variation_List, ui.allocator)
	append(&f.variation_lists, Variation_List{})
	f.instances = make(map[Instance_Key]i32, ui.allocator)
	add_inter :: proc(ui: ^UI, data: []byte, weight: u16) {
		err := add_face(ui, "Inter", data, {weights = {weight, weight}, stretches = {100, 100}}, false, lazy_shaper = true)
		assert(err == "", "gler: bundled fonts failed to load")
	}
	add_inter(ui, inter_regular, 400)
	when GLER_BOLD_FONTS {
		add_inter(ui, inter_semibold, 600)
		add_inter(ui, inter_bold, 700)
	}
}

@(private)
fonts_destroy :: proc(ui: ^UI) {
	f := &ui.fonts
	for face in f.faces {
		if face.owned do delete(face.data, ui.allocator)
		if face.base < 0 do delete(face.ranges, ui.allocator)
		delete(face.coords, ui.allocator)
		shaper_free(face)
		free(face, ui.allocator)
	}
	delete(f.instances)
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
	for sf in f.system do delete(sf.ranges, ui.allocator)
	for file in f.system_files do delete(file.path, ui.allocator)
	delete(f.faces)
	delete(f.families)
	delete(f.solid, ui.allocator)
	delete(f.glyphs)
	delete(f.color_glyphs)
	delete(f.lists)
	delete(f.feature_lists)
	delete(f.variation_lists)
	delete(f.system)
	delete(f.system_files)
	delete(f.fallback)
}

// Registers font `index` of `data` under `family` as a face of `desc` (its
// ranges then belong to the face), instanced (a variable font) at the
// weight, stretch and oblique angle of its ranges nearest 400, 100% and 0.
@(private)
add_face :: proc(ui: ^UI, family: string, data: []byte, desc: Face_Desc, owned: bool, lazy_shaper := false, index := 0) -> (err: string) {
	weight := clamp(400, desc.weights[0], desc.weights[1])
	stretch := clamp(100, desc.stretches[0], desc.stretches[1])
	slant := clamp(0, desc.slants[0], desc.slants[1])
	slnt: Maybe(f32)
	if desc.slants != {} do slnt = slant
	face, load_err := load_face(ui, data, weight, desc.italic, owned, stretch, lazy_shaper, index, slnt)
	if load_err != "" do return load_err
	face.weights, face.stretches, face.slants, face.slant, face.auto, face.ranges = desc.weights, desc.stretches, desc.slants, slant, desc.auto, desc.ranges
	if desc.italic do face.italic_dir = desc.italic_dir if desc.italic_dir != 0 else italic_direction(&face)
	face_index := register_face(ui, face)
	if face_index < 0 {
		delete(face.coords, ui.allocator)
		shaper_free(&face)
		return "too many fonts are loaded"
	}
	family_index := -1
	for fam, k in ui.fonts.families do if strings.equal_fold(fam.name, family) do family_index = k
	if family_index < 0 {
		family_index = len(ui.fonts.families)
		append(&ui.fonts.families, Font_Family{name = clone(family, ui.allocator), faces = make([dynamic]int, ui.allocator)})
	}
	fam := &ui.fonts.families[family_index]
	f := ui.fonts.faces[face_index]
	f.family = family_index
	for other in fam.faces {
		o := ui.fonts.faces[other]
		if !same_style(face_desc(o), face_desc(f)) do continue
		// A composite: which face draws a character now depends on the
		// characters, for its instances and the shapes made so far too.
		if !o.composite {
			for g in ui.fonts.faces do if g.index == other || g.base == other do g.composite = true
			shape_cache_clear(ui)
		}
		f.composite = true
	}
	append(&fam.faces, face_index)
	return ""
}

// The most instances of variable faces made (face_instance), as a
// font-weight transition over a variable face asks for every weight on its
// way.
@(private)
MAX_INSTANCES :: 192

// What a style asks of a variable face besides its weight, stretch and
// oblique angle (face_instance).
@(private)
Face_Axes :: struct {
	italic: bool, // font-style: italic (left, right): an 'ital' axis goes to 1
	vars:   Variation_Ref, // font-variation-settings
	opsz:   f32, // font-optical-sizing: auto: the font size in CSS px; 0: none
}

@(private)
style_axes :: proc(s: ^Style) -> Face_Axes {
	return {italic = s.font_style == .Italic || s.font_style == .Left || s.font_style == .Right, vars = s.font_variations, opsz = s.font_size if s.font_optical == .Auto else 0}
}

// The settings of variation list `ref` (a ref that names no list gives none).
@(private)
variation_settings :: proc(ui: ^UI, ref: Variation_Ref) -> []Variation_Setting {
	if int(ref) >= len(ui.fonts.variation_lists) do return nil
	list := &ui.fonts.variation_lists[ref]
	return list.items[:list.count]
}

// Face `base` instanced at `weight`, `stretch`, oblique angle `slant` and
// `axes` (a variable font's instance, sharing its data, made once and
// kept), or `base` itself for a static font or its own instance. Instances
// are made at weights rounded to a multiple of 10, whole percents of
// stretch, whole degrees (within the face's ranges when the asked values
// are; the angle only for a face registered oblique whose font has a 'slnt'
// axis) and whole px of optical size (only for a font with an 'opsz' axis;
// an 'ital' axis only for a face registered `auto` for its style), so a
// transition makes some dozens; past MAX_INSTANCES the nearest instance
// made already (or `base`) serves.
@(private)
face_instance :: proc(ui: ^UI, base: int, asked_weight: u16, asked_stretch: f32, asked_slant: f32, axes := Face_Axes{}) -> int {
	b := ui.fonts.faces[base]
	if b.coords == nil do return base
	weight := u16(clamp((int(asked_weight) + 5) / 10 * 10, 1, 1000))
	stretch := math.round(asked_stretch)
	slant := b.slant
	if b.slnt && b.slants != {} do slant = clamp(math.round(asked_slant), b.slants[0], b.slants[1])
	if asked_weight >= b.weights[0] && asked_weight <= b.weights[1] do weight = clamp(weight, b.weights[0], b.weights[1])
	if asked_stretch >= b.stretches[0] && asked_stretch <= b.stretches[1] do stretch = clamp(stretch, b.stretches[0], b.stretches[1])
	ital := b.ital_axis && (b.italic || (.Style in b.auto && axes.italic))
	opsz := u16(clamp(math.round(axes.opsz), 0, 65535)) if b.opsz_axis else 0
	if b.weight == weight && b.stretch == stretch && b.slant == slant && b.ital == ital && b.opsz == opsz && b.vars == axes.vars do return base
	key := Instance_Key{i32(base), weight, stretch, slant, ital, opsz, axes.vars}
	if hit, ok := ui.fonts.instances[key]; ok do return int(hit)
	if ui.fonts.instanced >= MAX_INSTANCES {
		distance :: proc(f: ^Font_Face, weight: u16, stretch, slant: f32, opsz: u16) -> f32 {return abs(f32(f.weight) - f32(weight)) + abs(f.stretch - stretch) + abs(f.slant - slant) + abs(f32(f.opsz) - f32(opsz))}
		nearest, nearest_d := base, distance(b, weight, stretch, slant, opsz)
		for k, v in ui.fonts.instances do if k.base == i32(base) && k.vars == axes.vars && k.ital == ital {
			// Ties go to the face made first: map order is not an order.
			d := distance(ui.fonts.faces[v], weight, stretch, slant, opsz)
			if d < nearest_d || (d == nearest_d && int(v) < nearest) do nearest, nearest_d = int(v), d
		}
		ui.fonts.instances[key] = i32(nearest)
		return nearest
	}
	v := b^
	v.owned, v.weight, v.stretch, v.slant, v.base = false, weight, stretch, slant, base
	v.ital, v.opsz, v.vars = ital, opsz, axes.vars
	v.shaper = nil // made at first use
	req := Variation_Request{wght = f32(weight), wdth = stretch, ital = ital, opsz = f32(opsz), settings = variation_settings(ui, axes.vars)}
	if b.slants != {} do req.slnt = slant
	v.coords = variation_coords(b.data, b.start, req, ui.allocator)
	face_metrics(&v)
	v.space = int(math.round(face_h_advance(&v, face_glyph(&v, ' '))))
	index := register_face(ui, v)
	if index < 0 {
		delete(v.coords, ui.allocator)
		index = base
	} else {
		ui.fonts.instanced += 1
	}
	ui.fonts.instances[key] = i32(index)
	return index
}

// A face from font `index` of font data (a collection's, else 0), after `sfnt_parse`
// has checked it: TrueType outlines (variable fonts at `weight`, `stretch`
// and, when given, the oblique angle `slant`), CFF outlines, CFF2 outlines
// (variable fonts likewise), or CBDT color bitmaps, its memory on
// ui.allocator. A font that does not load gives `err` (temp-allocated), the
// face owning nothing.
@(private)
load_face :: proc(ui: ^UI, data: []byte, weight: u16, italic, owned: bool, stretch: f32 = 100, lazy_shaper := false, index := 0, slant: Maybe(f32) = nil) -> (face: Font_Face, err: string) {
	s, parse_err := sfnt_parse(data, index)
	if parse_err != "" do return face, parse_err
	face = Font_Face {
		data      = data,
		heap      = &ui.allocator,
		owned     = owned,
		weight    = weight,
		italic    = italic,
		stretch   = stretch,
		weights   = {weight, weight},
		stretches = {stretch, stretch},
		family    = -1,
		base      = -1,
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
	for &g in face.latin do g = GLYPH_UNKNOWN
	req := Variation_Request{wght = f32(weight), wdth = stretch, slnt = slant, ital = italic}
	switch {
	case .Glyf in s.has:
		face.kind = .Glyf
		face.gvar = Gvar{glyf = s.tables[.Glyf], loca = s.tables[.Loca], long_loca = s.long_loca, glyphs = s.glyphs}
		if gv, has := gvar_init(data, s.start); has {
			if coords := variation_coords(data, s.start, req, ui.allocator); coords != nil {
				face.gvar, face.coords, face.kind = gv, coords, .Variable
				face.vvar, _ = sfnt_table(data, s.start, "VVAR")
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
		face.coords = variation_coords(data, s.start, req, ui.allocator)
		if face.coords != nil {
			face.hvar, _ = sfnt_table(data, s.start, "HVAR")
			face.vvar, _ = sfnt_table(data, s.start, "VVAR")
		}
		face.kind = .Cff
	case:
		ok: bool
		face.cbdt, ok = cbdt_init(s.tables[.Cblc], s.tables[.Cbdt])
		if !ok do return face, "tables 'CBLC' and 'CBDT' are damaged"
		face.kind = .Color_Bitmap
		face.colors += {.Cbdt}
	}
	// Color layers and bitmaps beside outlines: a table that is damaged is
	// left unused, the glyphs drawing as their outlines.
	if face.kind != .Color_Bitmap {
		if colr, has := sfnt_table(data, s.start, "COLR"); has {
			cpal, _ := sfnt_table(data, s.start, "CPAL")
			if c, ok := colr_init(colr, cpal); ok do face.colr, face.colors = c, face.colors + {.Colr}
		}
		if sbix, has := sfnt_table(data, s.start, "sbix"); has {
			if b, ok := sbix_init(sbix, s.glyphs); ok do face.sbix, face.colors = b, face.colors + {.Sbix}
		}
	}
	if face.coords != nil {
		_, _, face.slnt = fvar_axis(data, s.start, "slnt")
		_, _, face.ital_axis = fvar_axis(data, s.start, "ital")
		_, _, face.opsz_axis = fvar_axis(data, s.start, "opsz")
		face.ital = italic && face.ital_axis
	}
	face_metrics(&face)
	face.space = int(math.round(face_h_advance(&face, face_glyph(&face, ' '))))
	if !lazy_shaper && !shaper_init(&face) {
		delete(face.coords, ui.allocator)
		return face, "the text shaper cannot read the font"
	}
	return face, ""
}

// The most faces: glyph and shape keys hold a face index in 16 bits, a
// node's fallback faces the index + 1.
@(private)
MAX_FACES :: 1 << 16 - 1

// Adds a face (no family: fallback faces are found by coverage), or -1
// when there are MAX_FACES already. Each face is allocated on its own and
// never moves, as pointers to faces are held while shaping loads a fallback
// face; shapes already cached stay valid: a fallback face is loaded while
// shaping the first text that needs it.
@(private)
register_face :: proc(ui: ^UI, face: Font_Face) -> int {
	f := &ui.fonts
	if len(f.faces) >= MAX_FACES do return -1
	p := new_clone(face, ui.allocator)
	p.index = len(f.faces)
	append(&f.faces, p)
	return p.index
}

// Reads the face's line metrics: hhea's ascent, descent and line gap (OS/2's
// when they are 0), the underline's and strikeout's (line_metrics), each
// moved at a variable
// instance by the deltas 'MVAR' gives ('hasc', 'hdsc', 'hlgp', 'undo',
// 'unds', 'stro', 'strs'). `vertical_advance` (a font without 'vmtx') and
// every line's height read them, so a variable font's metrics follow its
// instance.
@(private)
face_metrics :: proc(face: ^Font_Face) {
	hhea, _ := sfnt_table(face.data, face.start, "hhea")
	asc, _ := sfnt_i16(hhea, 4)
	desc, _ := sfnt_i16(hhea, 6)
	gap, _ := sfnt_i16(hhea, 8)
	if asc == 0 && desc == 0 {
		// Some fonts leave them to 'OS/2': the typographic ones, else Windows'.
		os2, _ := sfnt_table(face.data, face.start, "OS/2")
		asc, _ = sfnt_i16(os2, 68)
		desc, _ = sfnt_i16(os2, 70)
		gap, _ = sfnt_i16(os2, 72)
		if asc == 0 && desc == 0 {
			asc, _ = sfnt_u16(os2, 74)
			desc, _ = sfnt_u16(os2, 76)
		}
	}
	// Some have the descent's sign wrong.
	face.ascent, face.descent, face.line_gap = f32(abs(asc)), f32(-abs(desc)), f32(gap)
	line_metrics(face, face.start)
	if face.coords == nil do return
	mvar, has := sfnt_table(face.data, face.start, "MVAR")
	if !has do return
	face.ascent += mvar_delta(mvar, "hasc", face.coords)
	face.descent += mvar_delta(mvar, "hdsc", face.coords)
	face.line_gap += mvar_delta(mvar, "hlgp", face.coords)
	face.underline[0] += mvar_delta(mvar, "undo", face.coords)
	face.underline[1] = max(face.underline[1] + mvar_delta(mvar, "unds", face.coords), 1)
	face.strike[0] += mvar_delta(mvar, "stro", face.coords)
	face.strike[1] = max(face.strike[1] + mvar_delta(mvar, "strs", face.coords), 1)
}

// The delta 'MVAR' table `mvar` gives metric `tag` at `coords`, in font
// units; 0 when it has none for the tag or is damaged.
@(private)
mvar_delta :: proc(mvar: []byte, tag: string, coords: []f32) -> f32 {
	size, _ := sfnt_u16(mvar, 6)
	count, _ := sfnt_u16(mvar, 8)
	store_at, _ := sfnt_u16(mvar, 10)
	if size < 8 || store_at == 0 || store_at >= len(mvar) do return 0
	for k in 0 ..< count {
		rec, ok := sfnt_slice(mvar, 12 + k * size, 8)
		if !ok do return 0
		if string(rec[:4]) != tag do continue
		outer, _ := sfnt_u16(rec, 4)
		inner, _ := sfnt_u16(rec, 6)
		delta, _ := ivs_delta(mvar[store_at:], outer, inner, coords)
		return delta
	}
	return 0
}

// The way an italic face leans (Face_Desc.italic_dir) by its 'post'
// italicAngle (counter-clockwise from vertical: a right-leaning italic has a
// negative one): 1 clockwise, -1 counter-clockwise, 0 for an upright design.
@(private)
italic_direction :: proc(face: ^Font_Face) -> i8 {
	post, _ := sfnt_table(face.data, face.start, "post")
	angle, _ := sfnt_fixed(post, 4)
	switch {
	case angle < 0: return 1
	case angle > 0: return -1
	}
	return 0
}

// Reads the underline ('post') and strikeout ('OS/2') metrics from the font's
// table directory at `start`; a missing table leaves typical values.
@(private)
line_metrics :: proc(face: ^Font_Face, start: int) {
	upem := 1 / face.em_scale
	face.underline = {-upem * 0.1, upem / 14}
	face.strike = {upem * 0.3, upem / 14}
	// Each table must hold the fields read: its own length, not the file's.
	if post, ok := sfnt_table(face.data, start, "post"); ok && len(post) >= 12 {
		thickness, _ := sfnt_i16(post, 10)
		position, _ := sfnt_i16(post, 8)
		face.underline = {f32(position), f32(thickness)}
	}
	if os2, ok := sfnt_table(face.data, start, "OS/2"); ok && len(os2) >= 30 {
		thickness, _ := sfnt_i16(os2, 26)
		position, _ := sfnt_i16(os2, 28)
		face.strike = {f32(position), f32(thickness)}
	}
	face.underline[1] = max(face.underline[1], 1)
	face.strike[1] = max(face.strike[1], 1)
}

// The index of family `name` in ui.fonts.families: a registered family of
// that name, else for a bare identifier (`bare`: not a quoted string) a
// generic family's (font_generic.odin).
@(private)
font_family_index :: proc(ui: ^UI, name: string, bare: bool) -> (int, bool) {
	for fam, i in ui.fonts.families {
		if strings.equal_fold(fam.name, name) do return i, true
	}
	if bare do if g, ok := generic_group(name); ok do return resolve_generic(ui, g), true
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
face_for :: proc(ui: ^UI, font: Font_Id, weight: u16, style := Style_Slant{}, stretch: f32 = 100, axes := Face_Axes{}) -> int {
	list := ui.fonts.lists[int(font) if int(font) < len(ui.fonts.lists) else 0]
	return family_face(ui, int(list.ids[0]), weight, style, stretch, axes)
}

// Face of family `family` for a style, by CSS Fonts 4 font matching (§5.2):
// the faces nearest in stretch, then in style (italic, oblique angle; an
// italic or oblique request falls back to upright faces, which paint then
// slants: style_distance), then in weight, a face registered for a range
// of weights, stretches or angles matching every value in it. Among faces
// that match alike (unicode-range pieces of one font: a composite) the
// last registered whose range has the space (the first available font,
// which sets the line's metrics). A variable face is instanced at the
// asked weight and stretch, each clamped to its range, and at the angle
// matched in its range (face_instance).
@(private)
family_face :: proc(ui: ^UI, family: int, weight: u16, style := Style_Slant{}, stretch: f32 = 100, axes := Face_Axes{}) -> (best: int) {
	// Every text painted asks, most for the same few styles.
	recent := &ui.fonts.matched[(family + int(weight) / 100 + int(axes.opsz)) % len(ui.fonts.matched)]
	key := Face_Match{family = family, weight = weight, style = style, stretch = stretch, axes = axes, faces = len(ui.fonts.faces)}
	known := axes.vars == 0 // (a list's number is used again)
	if known && recent.key == key do return recent.face
	defer if known do recent^ = {key, best}
	fam := ui.fonts.families[family if family < len(ui.fonts.families) else 0]
	has_space :: proc(f: ^Font_Face) -> bool {return f.ranges == nil || ranges_have(f.ranges, ' ')}
	nearer :: proc(a, b: [3]f32) -> bool {
		for k in 0 ..< 3 do if a[k] != b[k] do return a[k] < b[k]
		return false
	}
	best = fam.faces[0]
	best_key, best_angle := match_key(ui.fonts.faces[best], weight, style, stretch)
	for fi in fam.faces[1:] {
		f := ui.fonts.faces[fi]
		key, angle := match_key(f, weight, style, stretch)
		if nearer(key, best_key) || (key == best_key && (has_space(f) || !has_space(ui.fonts.faces[best]))) do best, best_key, best_angle = fi, key, angle
	}
	b := ui.fonts.faces[best]
	best = face_instance(ui, best, clamp(weight, b.weights[0], b.weights[1]), clamp(stretch, b.stretches[0], b.stretches[1]), best_angle, axes)
	key.faces = len(ui.fonts.faces) // (it can have made an instance)
	return best
}

// What family_face was asked, and how many faces there were then (more may
// match better).
@(private)
Face_Match :: struct {
	family:  int,
	weight:  u16,
	style:   Style_Slant,
	stretch: f32,
	axes:    Face_Axes,
	faces:   int,
}

// How far face `f` is from a style, for font matching, compared in order:
// stretch, style, weight; 0 where it matches. Each distance ranks the
// values CSS Fonts 4 tries first lowest: for a stretch of 100% or less the
// narrower ones (nearest first) before the wider ones, else the wider ones
// first; styles as style_distance; for a weight from 400 to 500 the
// heavier ones up to 500, then the lighter ones, then those over 500;
// below 400 the lighter ones first, over 500 the heavier ones first. A
// range's value nearest the asked one counts. `angle`: the oblique angle
// in `f`'s range the style matched.
@(private)
match_key :: proc(f: ^Font_Face, weight: u16, style: Style_Slant, stretch: f32) -> (key: [3]f32, angle: f32) {
	FAR :: 1e6 // past any distance of the first kind
	s := clamp(stretch, f.stretches[0], f.stretches[1])
	narrower := s < stretch
	switch {
	case s == stretch:                        key[0] = 0
	case (stretch <= 100) == narrower:        key[0] = abs(s - stretch)
	case:                                     key[0] = FAR + abs(s - stretch)
	}
	key[1], angle = style_distance(f.italic, f.italic_dir, f.ital_axis && .Style in f.auto, f.slants, style)
	w, want := f32(clamp(weight, f.weights[0], f.weights[1])), f32(weight)
	switch {
	case w == want:                         key[2] = 0
	case want >= 400 && want <= 500:
		switch {
		case w > want && w <= 500: key[2] = w - want
		case w < want:             key[2] = FAR + want - w
		case:                      key[2] = 2 * FAR + w - want
		}
	case want < 400: key[2] = want - w if w < want else FAR + w - want
	case:            key[2] = w - want if w > want else FAR + want - w
	}
	return
}

// How far a face (`italic`, else oblique at the angles `slants`; an upright
// face is oblique 0deg) is from a style's font-style, ranked as CSS Fonts 4
// tries them (§5.2), and the angle of `slants` that ranks best. Asked for
// oblique at an angle of 11deg or more: the angles from it up, then those
// below it down to 0 (excluded), then italic faces, then the angles from 0
// down; under 11deg: the angles below it down to 0 (excluded), then those
// above it up, then italic faces, then the angles from 0 down. Normal is
// oblique 0deg. A negative angle mirrors the order. Asked for italic:
// italic faces, then the angles from 11deg up, then those below it down to
// 0 (excluded), then the angles from 0 down. `left` and `right` ask for
// italic faces of one direction (`italic_dir`; a face that leans the other
// way comes after the obliques of the direction asked for), and the
// obliques of that sign. A face with an 'ital' axis registered `auto`
// (`ital_axis`) is an italic face when italic is asked, an upright one
// else.
@(private)
style_distance :: proc(italic: bool, italic_dir: i8, ital_axis: bool, slants: [2]f32, style: Style_Slant) -> (d, angle: f32) {
	FAR :: 1e6
	if italic || (ital_axis && style.italic) {
		if !style.italic do return FAR, 0
		if style.dir != 0 && style.dir != (italic_dir if italic_dir != 0 else 1) do return FAR + 300, 0
		return 0, 0
	}
	// Mirrored for a negative angle: the order then runs over -v.
	sign: f32 = -1 if style.angle < 0 else 1
	want := style.angle * sign
	lo, hi := min(slants[0] * sign, slants[1] * sign), max(slants[0] * sign, slants[1] * sign)
	rank :: proc(v, want: f32, italic: bool) -> f32 {
		switch {
		case v <= 0 && !(v == want && !italic): return 2 * FAR - v
		case italic && v >= 11:                 return FAR + v - 11
		case italic:                            return FAR + 200 + 11 - v
		case v == want:                         return 0
		case want >= 11 && v > want:            return v - want
		case want >= 11:                        return 200 + want - v
		case v < want:                          return want - v
		}
		return 200 + v - want
	}
	d = max(f32)
	for v in ([5]f32{lo, hi, clamp(want, lo, hi), clamp(11, lo, hi), clamp(0, lo, hi)}) {
		r := rank(v, want, style.italic)
		if r < d do d, angle = r, v * sign
	}
	return
}

// The face that draws grapheme `cluster` for face `face` (a family's face
// or its instance): `face` when it covers the cluster's first character,
// else -1; for a face of a composite (unicode-range pieces), the composite's
// last registered face that covers it, instanced at `weight` and `stretch`
// (as `face` is when they are 0). `color`: only a color bitmap face that
// draws the whole cluster counts (face_covers_cluster).
@(private)
face_for_cluster :: proc(ui: ^UI, face: int, cluster: string, color: bool, weight: u16, stretch: f32) -> int {
	covers :: proc(f: ^Font_Face, cluster: string, color: bool) -> bool {
		if color do return f.colors != {} && face_covers_cluster(f, cluster)
		cp, _ := utf8.decode_rune_in_string(cluster)
		return face_covers(f, cp)
	}
	f := ui.fonts.faces[face]
	if !f.composite do return face if covers(f, cluster, color) else -1
	desc := face_desc(f)
	w, s := weight if weight != 0 else f.weight, stretch if weight != 0 else f.stretch
	#reverse for fi in ui.fonts.families[f.family].faces {
		g := ui.fonts.faces[fi]
		if same_style(face_desc(g), desc) && covers(g, cluster, color) do return face_instance(ui, fi, clamp(w, g.weights[0], g.weights[1]), clamp(s, g.stretches[0], g.stretches[1]), f.slant, {italic = f.ital, vars = f.vars, opsz = f32(f.opsz)})
	}
	return -1
}

// The face a style's text uses.
@(private)
style_face :: proc(ui: ^UI, s: ^Style) -> int {
	return face_for(ui, s.font, s.font_weight, style_slant(s), s.font_stretch, style_axes(s))
}

// Line height in px: the style's, or with line-height: normal the face's
// ascent + descent + line gap, the largest of `face` and the fallback faces
// `extra` (face + 1; 0 ends) the text uses.
@(private)
line_height_px :: proc(ui: ^UI, face: ^Font_Face, s: ^Style, extra: []u16 = nil) -> f32 {
	switch s.line_height.unit {
	case .Px:          return s.line_height.value
	case .Em:          return em_px(s.line_height.value, s.font_size)
	case .Rem, .Vw, .Vh, .Vmin, .Vmax, .Cqw, .Cqh, .Cqi, .Cqb, .Cqmin, .Cqmax, .Calc: // px after styling
	case .Auto, .Percent:
	}
	asc, desc, gap := face.ascent * face.em_scale, -face.descent * face.em_scale, face.line_gap * face.em_scale
	for e in extra {
		if e == 0 do break
		f := ui.fonts.faces[e - 1]
		asc, desc, gap = max(asc, f.ascent * f.em_scale), max(desc, -f.descent * f.em_scale), max(gap, f.line_gap * f.em_scale)
	}
	return max(asc + desc + gap, 0) * s.font_size
}

// Width of one line of text in px (no wrapping), shaped.
@(private)
line_width :: proc(ui: ^UI, face: ^Font_Face, scale: f32, line: string, opts := Shape_Opts{}) -> f32 {
	return shape(ui, face, line, opts).width * scale
}

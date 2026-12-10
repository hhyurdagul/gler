package skald

import "core:strings"
import stbtt "vendor:stb/truetype"
import kbts "vendor:kb_text_shape"

@(private)
inter_regular := #load("../assets/fonts/Inter-Regular.ttf")
@(private)
inter_semibold := #load("../assets/fonts/Inter-SemiBold.ttf")
@(private)
inter_bold := #load("../assets/fonts/Inter-Bold.ttf")

@(private)
Font_Face :: struct {
	info:      stbtt.fontinfo,
	data:      []byte, // owned when `owned` is set
	owned:     bool,
	weight:    u16,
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
	faces:    [dynamic]Font_Face,
	families: [dynamic]Font_Family,
	glyphs:   map[Glyph_Key]Glyph,
	shaped:   map[Shape_Key]Shaped, // shape.odin
}

// Rasterized glyph alpha mask, cached per face, glyph, size, subpixel offset
// and synthetic slant.
@(private)
Glyph_Key :: struct {
	face:  u16,
	sub_x: u8, // horizontal subpixel offset in quarters of a pixel
	slant: i8, // synthesized oblique, degrees (0 = upright)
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
add_font :: proc(ui: ^UI, family: string, data: []byte, weight: u16 = 400, italic := false) -> bool {
	owned := make([]byte, len(data), ui.allocator)
	copy(owned, data)
	if !add_face(ui, family, owned, weight, italic, true) {
		delete(owned, ui.allocator)
		return false
	}
	ui.dirty = DIRTY_ALL
	return true
}

@(private)
fonts_init :: proc(ui: ^UI) {
	f := &ui.fonts
	f.faces = make([dynamic]Font_Face, ui.allocator)
	f.families = make([dynamic]Font_Family, ui.allocator)
	f.glyphs = make(map[Glyph_Key]Glyph, ui.allocator)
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
		kb_free(face.shaper)
	}
	shape_cache_clear(ui)
	delete(f.shaped)
	for fam in f.families {
		delete(fam.name, ui.allocator)
		delete(fam.faces)
	}
	for _, g in f.glyphs do delete(g.alpha, ui.allocator)
	delete(f.faces)
	delete(f.families)
	delete(f.glyphs)
}

@(private)
add_face :: proc(ui: ^UI, family: string, data: []byte, weight: u16, italic, owned: bool) -> bool {
	face := Font_Face{data = data, owned = owned, weight = weight, italic = italic}
	offset := stbtt.GetFontOffsetForIndex(raw_data(data), 0)
	if offset < 0 || !stbtt.InitFont(&face.info, raw_data(data), offset) do return false
	asc, desc, gap: i32
	stbtt.GetFontVMetrics(&face.info, &asc, &desc, &gap)
	face.ascent, face.descent, face.line_gap = f32(asc), f32(desc), f32(gap)
	face.em_scale = stbtt.ScaleForMappingEmToPixels(&face.info, 1)
	line_metrics(&face, int(offset))
	if !shaper_init(&face) do return false

	f := &ui.fonts
	face.index = len(f.faces)
	append(&f.faces, face)
	face_index := face.index
	for &fam in f.families {
		if strings.equal_fold(fam.name, family) {
			append(&fam.faces, face_index)
			return true
		}
	}
	fam := Font_Family{name = clone(family, ui.allocator), faces = make([dynamic]int, ui.allocator)}
	append(&fam.faces, face_index)
	append(&f.families, fam)
	return true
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

@(private)
font_family_id :: proc(ui: ^UI, name: string) -> (Font_Id, bool) {
	switch strings.to_lower(name, context.temp_allocator) {
	case "sans-serif", "system-ui", "ui-sans-serif":
		return 0, true
	}
	for fam, i in ui.fonts.families {
		if strings.equal_fold(fam.name, name) do return Font_Id(i), true
	}
	return 0, false
}

@(private)
font_family_list :: proc(ui: ^UI) -> string {
	names := make([dynamic]string, context.temp_allocator)
	for fam in ui.fonts.families do append(&names, fam.name)
	return strings.join(names[:], ", ", context.temp_allocator)
}

// Face of `font` closest to `weight`, italic or upright as asked when the
// family has both (an italic request falls back to upright faces, which
// paint then slants).
@(private)
face_for :: proc(ui: ^UI, font: Font_Id, weight: u16, italic := false) -> int {
	fam := ui.fonts.families[int(font) if int(font) < len(ui.fonts.families) else 0]
	best, best_dist := fam.faces[0], max(int)
	for fi in fam.faces {
		f := &ui.fonts.faces[fi]
		d := abs(int(f.weight) - int(weight)) + (0 if f.italic == italic else 10_000)
		if d < best_dist {
			best, best_dist = fi, d
		}
	}
	return best
}

// The face a style's text uses.
@(private)
style_face :: proc(ui: ^UI, s: ^Style) -> int {
	return face_for(ui, s.font, s.font_weight, s.font_style != .Normal)
}

@(private)
line_height_px :: proc(face: ^Font_Face, s: ^Style) -> f32 {
	switch s.line_height.unit {
	case .Px:          return s.line_height.value
	case .Em:          return s.line_height.value * s.font_size
	case .Rem, .Vw, .Vh, .Vmin, .Vmax: // px after styling
	case .Auto, .Percent:
	}
	return (face.ascent - face.descent + face.line_gap) * face.em_scale * s.font_size
}

// Width of one line of text in px (no wrapping), shaped.
@(private)
line_width :: proc(ui: ^UI, face: ^Font_Face, scale: f32, line: string, opts := Shape_Opts{}) -> f32 {
	return shape(ui, face, line, opts).width * scale
}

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

// Rasterized glyph alpha mask, cached per face, glyph, size and subpixel offset.
@(private)
Glyph_Key :: struct {
	face:  u16,
	sub_x: u8, // horizontal subpixel offset in quarters of a pixel
	glyph: i32,
	size:  u32, // font size in 1/64 px
}

@(private)
Glyph :: struct {
	alpha:  []u8,
	w, h:   i32,
	x0, y0: i32, // offset of the bitmap from the pen position on the baseline
}

// Registers a TrueType/OpenType face under `family`. The data is copied.
// Add fonts before the stylesheets that name them.
add_font :: proc(ui: ^UI, family: string, data: []byte, weight: u16 = 400) -> bool {
	owned := make([]byte, len(data), ui.allocator)
	copy(owned, data)
	if !add_face(ui, family, owned, weight, true) {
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
	ok := add_face(ui, "Inter", inter_regular, 400, false)
	ok &&= add_face(ui, "Inter", inter_semibold, 600, false)
	ok &&= add_face(ui, "Inter", inter_bold, 700, false)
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
add_face :: proc(ui: ^UI, family: string, data: []byte, weight: u16, owned: bool) -> bool {
	face := Font_Face{data = data, owned = owned, weight = weight}
	offset := stbtt.GetFontOffsetForIndex(raw_data(data), 0)
	if offset < 0 || !stbtt.InitFont(&face.info, raw_data(data), offset) do return false
	asc, desc, gap: i32
	stbtt.GetFontVMetrics(&face.info, &asc, &desc, &gap)
	face.ascent, face.descent, face.line_gap = f32(asc), f32(desc), f32(gap)
	face.em_scale = stbtt.ScaleForMappingEmToPixels(&face.info, 1)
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

// Face of `font` closest to `weight`.
@(private)
face_for :: proc(ui: ^UI, font: Font_Id, weight: u16) -> int {
	fam := ui.fonts.families[int(font) if int(font) < len(ui.fonts.families) else 0]
	best, best_dist := fam.faces[0], max(int)
	for fi in fam.faces {
		d := abs(int(ui.fonts.faces[fi].weight) - int(weight))
		if d < best_dist {
			best, best_dist = fi, d
		}
	}
	return best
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
line_width :: proc(ui: ^UI, face: ^Font_Face, scale: f32, line: string) -> f32 {
	return shape(ui, face, line).width * scale
}

// Size of `text` laid out on explicit lines (split at '\n'). Empty text is one empty line.
@(private)
measure_text :: proc(ui: ^UI, text: string, s: ^Style) -> [2]f32 {
	face := &ui.fonts.faces[face_for(ui, s.font, s.font_weight)]
	scale := face.em_scale * s.font_size
	lh := line_height_px(face, s)
	size: [2]f32
	lines := 0
	rest := text
	for {
		nl := strings.index_byte(rest, '\n')
		line := rest if nl < 0 else rest[:nl]
		size.x = max(size.x, line_width(ui, face, scale, line))
		lines += 1
		if nl < 0 do break
		rest = rest[nl + 1:]
	}
	size.y = f32(lines) * lh
	return size
}

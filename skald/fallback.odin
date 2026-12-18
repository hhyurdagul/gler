package skald

import "core:hash"
import "core:strings"
import "core:unicode/utf8"

// Font fallback: a character the style's face lacks is drawn with the next
// family of its font-family list that has it, else with a system font
// (desktop: the fontconfig directories, read lazily by coverage). Emoji
// presentation sequences prefer a color emoji font. Glyphs keep the
// primary face's metrics for line height.

// One resolved font-family list: its available families (indices in
// ui.fonts.families). A style's Font_Id indexes these lists; 0 is Inter.
@(private)
MAX_FONT_LIST :: 4

@(private)
Font_List :: struct {
	ids:   [MAX_FONT_LIST]u8,
	count: u8,
}

// A system font (a file, or one font of a collection file): its cmap
// coverage is read when the list is made, its face loaded on first use.
@(private)
System_Font :: struct {
	path:    string,
	index:   int, // the font of a collection (.ttc, .otc); 0 for a single font
	rank:    int, // by name: lower first
	covered: int, // codepoints it maps
	usable:  bool, // has outlines or bitmaps Skald draws
	color:   bool, // CBDT color bitmaps (emoji)
	ranges:  [][2]rune, // covered codepoints, sorted
	face:    int, // index in ui.fonts.faces; -1 until loaded (-2: failed)
	bold:    int, // its bold face (a variable font's instance; else `face`), -1 until made
}

@(private)
Fallback_Key :: struct {
	cp:    rune,
	emoji: bool,
	bold:  bool,
	seq:   u32, // a multi-codepoint emoji sequence: a hash of it (else 0), as its letters alone may have no bitmap
}

// The index of `list` in the UI's font lists (added when new; the initial
// list when there are 256).
@(private)
font_list_ref :: proc(ui: ^UI, list: Font_List) -> Font_Id {
	for l, k in ui.fonts.lists do if l == list do return Font_Id(k)
	if len(ui.fonts.lists) >= 256 do return 0
	append(&ui.fonts.lists, list)
	return Font_Id(len(ui.fonts.lists) - 1)
}

// The faces of a style's other families, for its weight and style (face
// index + 1; 0 ends the list).
@(private)
list_fallbacks :: proc(ui: ^UI, s: ^Style) -> (out: [MAX_FONT_LIST - 1]u16) {
	if int(s.font) >= len(ui.fonts.lists) do return
	l := ui.fonts.lists[s.font]
	for k in 1 ..< int(l.count) do out[k - 1] = u16(family_face(ui, int(l.ids[k]), s.font_weight, s.font_style != .Normal, s.font_stretch) + 1)
	return
}

// Whether `face` has a glyph it can draw for `cp`.
@(private)
face_covers :: proc(face: ^Font_Face, cp: rune) -> bool {
	g := face_glyph(face, cp)
	if g == 0 do return false
	if face.kind == .Color_Bitmap do return cbdt_has(&face.cbdt, g)
	return true
}

// Whether `face` draws grapheme `cluster`: its first character (`face_covers`),
// or, for color bitmaps, what the font's substitutions make of the whole
// cluster: a flag or a keycap is one ligature glyph with a bitmap, while the
// regional indicators or the digit alone may have none.
@(private)
face_covers_cluster :: proc(face: ^Font_Face, cluster: string) -> bool {
	cp, size := utf8.decode_rune_in_string(cluster)
	if face_covers(face, cp) do return true
	if face.kind != .Color_Bitmap || size >= len(cluster) do return false
	glyphs := make([dynamic]Shaped_Glyph, context.temp_allocator)
	runs := make([dynamic][2]int, context.temp_allocator)
	shape_segment(face, face, cluster, 0, nil, false, &glyphs, &runs)
	for g in glyphs do if g.id == 0 || !cbdt_has(&face.cbdt, int(g.id)) do return false
	return len(glyphs) > 0
}

// The face for grapheme `cluster` of text set in `primary` with list
// fallbacks `fallbacks`; system faces are bold when `primary` is.
@(private)
cluster_face :: proc(ui: ^UI, primary: int, fallbacks: []u16, cluster: string) -> int {
	cp, size := utf8.decode_rune_in_string(cluster)
	if cp < 0x20 || (cp >= 0x7f && cp < 0xa0) do return primary
	emoji := emoji_presentation(cluster)
	bold := ui.fonts.faces[primary].weight >= 600
	if emoji {
		// A color font the author put first (or listed) beats the system's.
		if f := &ui.fonts.faces[primary]; f.kind == .Color_Bitmap && face_covers_cluster(f, cluster) do return primary
		for fb in fallbacks {
			if fb == 0 do break
			if f := &ui.fonts.faces[fb - 1]; f.kind == .Color_Bitmap && face_covers_cluster(f, cluster) do return int(fb - 1)
		}
		if f := system_fallback(ui, cp, true, bold, cluster if size < len(cluster) else ""); f >= 0 && ui.fonts.faces[f].kind == .Color_Bitmap do return f
	}
	if face_covers(&ui.fonts.faces[primary], cp) do return primary
	for fb in fallbacks {
		if fb == 0 do break
		if face_covers(&ui.fonts.faces[fb - 1], cp) do return int(fb - 1)
	}
	if f := system_fallback(ui, cp, emoji, bold); f >= 0 do return f
	return primary // drawn as the primary face's missing glyph
}

// Whether a grapheme shows as emoji by default: an emoji variation selector
// (U+FE0F), a keycap, or a character emoji-presented by default (not after
// a text variation selector, U+FE0E).
@(private)
emoji_presentation :: proc(cluster: string) -> bool {
	first := true
	cp0: rune
	for cp in cluster {
		if first {
			cp0, first = cp, false
			continue
		}
		switch cp {
		case 0xFE0F, 0x20E3: return true
		case 0xFE0E:         return false
		}
	}
	return default_emoji(cp0)
}

// Emoji_Presentation=Yes (Unicode 15), ranges merged where nothing
// text-presented lies between.
@(private)
default_emoji :: proc(cp: rune) -> bool {
	switch cp {
	case 0x231A ..= 0x231B, 0x23E9 ..= 0x23EC, 0x23F0, 0x23F3, 0x25FD ..= 0x25FE, 0x2614 ..= 0x2615, 0x2648 ..= 0x2653,
	     0x267F, 0x2693, 0x26A1, 0x26AA ..= 0x26AB, 0x26BD ..= 0x26BE, 0x26C4 ..= 0x26C5, 0x26CE, 0x26D4, 0x26EA,
	     0x26F2 ..= 0x26F3, 0x26F5, 0x26FA, 0x26FD, 0x2705, 0x270A ..= 0x270B, 0x2728, 0x274C, 0x274E, 0x2753 ..= 0x2755,
	     0x2757, 0x2795 ..= 0x2797, 0x27B0, 0x27BF, 0x2B1B ..= 0x2B1C, 0x2B50, 0x2B55,
	     0x1F004, 0x1F0CF, 0x1F18E, 0x1F191 ..= 0x1F19A, 0x1F1E6 ..= 0x1F1FF, 0x1F201, 0x1F21A, 0x1F22F, 0x1F232 ..= 0x1F236,
	     0x1F238 ..= 0x1F23A, 0x1F250 ..= 0x1F251, 0x1F300 ..= 0x1F320, 0x1F32D ..= 0x1F335, 0x1F337 ..= 0x1F37C,
	     0x1F37E ..= 0x1F393, 0x1F3A0 ..= 0x1F3CA, 0x1F3CF ..= 0x1F3D3, 0x1F3E0 ..= 0x1F3F0, 0x1F3F4, 0x1F3F8 ..= 0x1F43E,
	     0x1F440, 0x1F442 ..= 0x1F4FC, 0x1F4FF ..= 0x1F53D, 0x1F54B ..= 0x1F54E, 0x1F550 ..= 0x1F567, 0x1F57A,
	     0x1F595 ..= 0x1F596, 0x1F5A4, 0x1F5FB ..= 0x1F64F, 0x1F680 ..= 0x1F6C5, 0x1F6CC, 0x1F6D0 ..= 0x1F6D2,
	     0x1F6D5 ..= 0x1F6D7, 0x1F6DC ..= 0x1F6DF, 0x1F6EB ..= 0x1F6EC, 0x1F6F4 ..= 0x1F6FC, 0x1F7E0 ..= 0x1F7EB, 0x1F7F0,
	     0x1F90C ..= 0x1F93A, 0x1F93C ..= 0x1F945, 0x1F947 ..= 0x1F9FF, 0x1FA70 ..= 0x1FAFF:
		return true
	}
	return false
}

// A system face with a glyph for `cp` (color fonts first for emoji, last
// otherwise), at weight 700 when `bold` and the font is variable, or -1. For
// an emoji sequence (`sequence`, more than one character) a color font
// qualifies when it draws the whole sequence (`face_covers_cluster`).
@(private)
system_fallback :: proc(ui: ^UI, cp: rune, emoji, bold: bool, sequence := "") -> int {
	f := &ui.fonts
	key := Fallback_Key{cp, emoji, bold, hash.fnv32a(transmute([]byte)sequence) if sequence != "" else 0}
	if hit, ok := f.fallback[key]; ok do return int(hit)
	if !f.system_listed do list_system_fonts(ui)
	found := -1
	passes := [2]bool{true, false} if emoji else [2]bool{false, true}
	search: for color in passes {
		for &sf in f.system {
			if !sf.usable || sf.color != color || !ranges_have(sf.ranges, cp) do continue
			if sf.face == -1 do sf.face = load_system_face(ui, sf.path, sf.index)
			if sf.face < 0 do continue
			if face_covers(&f.faces[sf.face], cp) || (sequence != "" && face_covers_cluster(&f.faces[sf.face], sequence)) {
				found = sf.face
				if bold {
					if sf.bold == -1 do sf.bold = bold_variant(ui, sf.face)
					found = sf.bold
				}
				break search
			}
		}
	}
	f.fallback[key] = i32(found)
	return found
}

// A variable face's weight-700 instance (sharing its data), or the face
// itself for other fonts.
@(private)
bold_variant :: proc(ui: ^UI, regular: int) -> int {
	base := ui.fonts.faces[regular]
	if (base.kind != .Cff && base.kind != .Variable) || base.coords == nil do return regular
	v := base
	v.owned, v.weight, v.shaper = false, 700, nil // shaper: made at first use
	v.coords = variation_coords(base.data, base.start, 700, base.stretch, ui.allocator)
	if index := register_face(ui, v); index >= 0 do return index
	delete(v.coords, ui.allocator)
	return regular
}

@(private)
ranges_have :: proc(ranges: [][2]rune, cp: rune) -> bool {
	lo, hi := 0, len(ranges)
	for lo < hi {
		m := (lo + hi) / 2
		switch {
		case cp < ranges[m][0]: hi = m
		case cp > ranges[m][1]: lo = m + 1
		case:                   return true
		}
	}
	return false
}

// The system's fonts (every font of a collection file), best first: regular
// upright sans faces before styled ones, last-resort fonts last, and among
// equals the broadest (a pan-script font before one made for a few of its
// characters), then a collection's in its order.
@(private)
list_system_fonts :: proc(ui: ^UI) {
	f := &ui.fonts
	f.system_listed = true
	f.system = make([dynamic]System_Font, ui.allocator)
	if ui.config.no_system_fonts do return
	for path in sys_font_files(context.temp_allocator) {
		starts := system_font_starts(path)
		for start, index in starts {
			sf := System_Font{path = clone(path, ui.allocator), index = index, face = -1, bold = -1}
			full_name := read_system_font(&sf, start, len(starts) > 1, ui.allocator)
			// A collection's fonts differ in their names, not the file's.
			sf.rank = font_file_rank(strings.concatenate({path, " ", full_name}, context.temp_allocator) if full_name != "" else path)
			append(&f.system, sf)
		}
	}
	sort_by(f.system[:], proc(a, b: System_Font) -> bool {
		if a.rank != b.rank do return a.rank < b.rank
		if a.covered != b.covered do return a.covered > b.covered
		if a.path != b.path do return a.path < b.path
		return a.index < b.index
	})
}

// Where each font of file `path` starts (its table directory): one 0 for a
// single font, a collection's offsets (as many as the file holds, at most
// SFNT_MAX_COLLECTION); none for a file too short to be a font.
@(private)
system_font_starts :: proc(path: string) -> []int {
	head := sys_read_at(path, 0, 12, context.temp_allocator)
	if len(head) < 12 do return nil
	if string(head[:4]) != "ttcf" do return make([]int, 1, context.temp_allocator)
	count := min(int(be32(head, 8)), SFNT_MAX_COLLECTION)
	offsets := sys_read_at(path, 12, 4 * count, context.temp_allocator)
	starts := make([]int, len(offsets) / 4, context.temp_allocator)
	for &s, k in starts do s = int(be32(offsets, 4 * k))
	return starts
}

@(private)
font_file_rank :: proc(path: string) -> int {
	name := strings.to_lower(path[strings.last_index_any(path, `/\`) + 1:], context.temp_allocator)
	rank := 0
	STYLED :: [?]string{"bold", "italic", "oblique", "light", "thin", "black", "heavy", "medium", "semibold", "extrabold", "condensed", "narrow", "demi", "book", "rotated"}
	for s in STYLED do if strings.contains(name, s) {
		rank += 100
		break
	}
	// Fonts for notation, not text: their letters lack the script's shaping.
	SPECIAL :: [?]string{"math", "symbol", "music", "signwriting", "braille"}
	for s in SPECIAL do if strings.contains(name, s) {
		rank += 30
		break
	}
	if strings.contains(name, "mono") do rank += 20
	if strings.contains(name, "serif") && !strings.contains(name, "sans") do rank += 10
	if strings.contains(name, "unifont") || strings.contains(name, "lastresort") do rank += 50
	if strings.has_prefix(name, "noto") do rank -= 5
	if strings.has_prefix(name, "dejavu") do rank -= 3
	return rank
}

@(private)
load_system_face :: proc(ui: ^UI, path: string, font: int) -> int {
	data, err := sys_read_file(path, ui.allocator)
	if err != "" do return -2
	face, load_err := load_face(data, 400, false, true, 100, ui.allocator, index = font)
	if load_err == "" {
		if index := register_face(ui, face); index >= 0 do return index
		delete(face.coords, ui.allocator)
		shaper_free(&face)
	}
	delete(data, ui.allocator)
	return -2
}

// The largest 'cmap' table a system font may have for its coverage to be read
// (real ones are some hundred KB; a corrupt length must not size an allocation).
@(private)
SYSTEM_CMAP_MAX :: 16 << 20

// Reads the table directory and cmap (not the whole file) of the system font
// whose directory is at `start` of its file, and with `full_name` its full
// name ('name' 4, temp-allocated; "" when it has none). A font that is not
// sfnt, or whose tables lie outside its file, is not usable.
@(private)
read_system_font :: proc(sf: ^System_Font, start: int, full_name: bool, allocator := context.allocator) -> (name: string) {
	head := sys_read_at(sf.path, start, 12, context.temp_allocator)
	if len(head) < 12 || !sfnt_signature(string(head[:4])) do return
	n := int(be16(head, 4))
	dir := sys_read_at(sf.path, start + 12, 16 * n, context.temp_allocator)
	if len(dir) < 16 * n do return
	cmap_at, cmap_len := -1, 0
	name_at, name_len := -1, 0
	outlines := false
	for k in 0 ..< n {
		tag := string(dir[16 * k:][:4])
		switch tag {
		case "cmap":                 cmap_at, cmap_len = int(be32(dir, 16 * k + 8)), int(be32(dir, 16 * k + 12))
		case "name":                 name_at, name_len = int(be32(dir, 16 * k + 8)), int(be32(dir, 16 * k + 12))
		case "glyf", "CFF ", "CFF2": outlines = true
		case "CBDT":                 sf.color = true
		}
	}
	if cmap_at < 0 || cmap_len <= 0 || cmap_len > SYSTEM_CMAP_MAX || (!outlines && !sf.color) do return
	cmap := sys_read_at(sf.path, cmap_at, cmap_len, context.temp_allocator)
	sf.ranges = cmap_ranges(cmap, allocator)
	for r in sf.ranges do sf.covered += int(r[1] - r[0]) + 1
	sf.usable = len(sf.ranges) > 0
	if full_name && name_at >= 0 && name_len > 0 {
		// Its strings lie within 192 KiB (16-bit offsets and lengths after a
		// 16-bit storage offset): a corrupt length reads no more.
		at := 0
		name, _ = sfnt_name_next(sys_read_at(sf.path, name_at, min(name_len, 3 << 16), context.temp_allocator), 4, &at)
	}
	return
}

@(private)
be16 :: #force_inline proc(b: []byte, at: int) -> u16 {
	return u16(b[at]) << 8 | u16(b[at + 1])
}

@(private)
be32 :: #force_inline proc(b: []byte, at: int) -> u32 {
	return u32(b[at]) << 24 | u32(b[at + 1]) << 16 | u32(b[at + 2]) << 8 | u32(b[at + 3])
}

// The codepoint ranges a cmap table maps (its Unicode subtable, the one
// `sfnt_cmap` reads, when that is format 4, 12 or 13), sorted, overlapping or
// touching ranges merged (`ranges_have` bisects them).
@(private)
cmap_ranges :: proc(cmap: []byte, allocator := context.allocator) -> [][2]rune {
	best, _, _ := cmap_subtables(cmap)
	if best < 0 do return nil
	best_format := int(be16(cmap, best))
	out := make([dynamic][2]rune, allocator)
	switch best_format {
	case 12, 13:
		if best + 16 > len(cmap) do break
		groups := min(int(be32(cmap, best + 12)), (len(cmap) - best - 16) / 12)
		for g in 0 ..< groups {
			at := best + 16 + 12 * g
			lo, hi := be32(cmap, at), be32(cmap, at + 4)
			if lo > hi || hi > 0x10FFFF do continue
			append(&out, [2]rune{rune(lo), rune(hi)})
		}
	case 4:
		if best + 14 > len(cmap) do break
		segs := int(be16(cmap, best + 6)) / 2
		ends, starts := best + 14, best + 16 + 2 * segs
		if starts + 2 * segs > len(cmap) do break
		for s in 0 ..< segs {
			lo, hi := rune(be16(cmap, starts + 2 * s)), rune(be16(cmap, ends + 2 * s))
			if lo == 0xFFFF || lo > hi do continue
			append(&out, [2]rune{lo, hi})
		}
	}
	sort_by(out[:], proc(a, b: [2]rune) -> bool {return a[0] < b[0]})
	merged := 0
	for r in out {
		if merged > 0 && r[0] <= out[merged - 1][1] + 1 {
			out[merged - 1][1] = max(out[merged - 1][1], r[1])
		} else {
			out[merged] = r
			merged += 1
		}
	}
	resize(&out, merged)
	return out[:]
}

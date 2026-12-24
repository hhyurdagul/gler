package skald

import "base:runtime"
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
	ids:   [MAX_FONT_LIST]u16,
	count: u8,
}

// A system font (a file, or one font of a collection file): its cmap
// coverage is read with its rank's tier (read_system_tier), its face loaded
// on first use.
@(private)
System_Font :: struct {
	path:    string, // its System_File's
	index:   int, // the font of a collection (.ttc, .otc); 0 for a single font
	rank:    int, // by name: lower first
	covered: int, // codepoints it maps
	usable:  bool, // has outlines or bitmaps Skald draws
	color:   bool, // color glyphs: CBDT or sbix bitmaps, COLR layers (emoji)
	ranges:  [][2]rune, // covered codepoints, sorted
	face:    int, // index in ui.fonts.faces; -1 until loaded (-2: failed)
	// Where its cmap lies while it waits for its rank's tier (a collection's
	// font ranked past its file's bound); cmap_len 0 once read.
	cmap_at:  int,
	cmap_len: int,
}

// A system font file found in the font directories, read when fallback
// needs fonts ranked `bound`.
@(private)
System_File :: struct {
	path:  string,
	rank:  int, // its name's (font_file_rank)
	bound: int, // the best rank its fonts can have (system_file)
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
	for k in 1 ..< int(l.count) do out[k - 1] = u16(family_face(ui, int(l.ids[k]), s.font_weight, style_slant(s), s.font_stretch, style_axes(s)) + 1)
	return
}

// Whether `face` has a glyph it can draw for `cp`, and is used for it (its
// unicode-range has it).
@(private)
face_covers :: proc(face: ^Font_Face, cp: rune) -> bool {
	if face.ranges != nil && !ranges_have(face.ranges, cp) do return false
	g := face_glyph(face, cp)
	if g == 0 do return false
	if face.kind == .Color_Bitmap do return cbdt_has(&face.cbdt, g)
	return true // COLR and sbix glyphs have outlines too
}

// Whether `face` draws grapheme `cluster` in color: its first character
// (`face_covers`; for a font with color layers or bitmaps beside outlines,
// when that character's glyph has color), or what the font's substitutions
// make of the whole cluster: a flag or a keycap is one ligature glyph with
// color, while the regional indicators or the digit alone may have none.
@(private)
face_covers_cluster :: proc(face: ^Font_Face, cluster: string) -> bool {
	cp, size := utf8.decode_rune_in_string(cluster)
	if face_covers(face, cp) && (face.kind == .Color_Bitmap || glyph_has_color(face, face_glyph(face, cp))) do return true
	if face.colors == {} || size >= len(cluster) do return false
	glyphs := make([dynamic]Shaped_Glyph, context.temp_allocator)
	runs := make([dynamic]Kb_Run, context.temp_allocator)
	shape_segment(face, face, cluster, 0, nil, false, &glyphs, &runs)
	for g in glyphs do if g.id == 0 || !glyph_has_color(face, int(g.id)) do return false
	return len(glyphs) > 0
}

// The face for grapheme `cluster` of text set in `primary` with list
// fallbacks `fallbacks` (each one's composite of unicode-range faces
// included, at `weight` and `stretch`: face_for_cluster); system faces are
// bold when `primary` is.
@(private)
cluster_face :: proc(ui: ^UI, primary: int, fallbacks: []u16, cluster: string, weight: u16, stretch: f32) -> int {
	if len(cluster) == 1 { // ASCII: most text, and never emoji
		if f := ui.fonts.faces[primary]; !f.composite && face_covers(f, rune(cluster[0])) do return primary
	}
	cp, size := utf8.decode_rune_in_string(cluster)
	if cp < 0x20 || (cp >= 0x7f && cp < 0xa0) do return primary
	emoji := emoji_presentation(cluster)
	bold := ui.fonts.faces[primary].weight >= 600
	if emoji {
		// A color font the author put first (or listed) beats the system's.
		if f := face_for_cluster(ui, primary, cluster, true, weight, stretch); f >= 0 do return f
		for fb in fallbacks {
			if fb == 0 do break
			if f := face_for_cluster(ui, int(fb - 1), cluster, true, weight, stretch); f >= 0 do return f
		}
		if f := system_fallback(ui, cp, true, bold, cluster if size < len(cluster) else ""); f >= 0 && ui.fonts.faces[f].colors != {} do return f
	}
	if f := face_for_cluster(ui, primary, cluster, false, weight, stretch); f >= 0 do return f
	for fb in fallbacks {
		if fb == 0 do break
		if f := face_for_cluster(ui, int(fb - 1), cluster, false, weight, stretch); f >= 0 do return f
	}
	if f := system_fallback(ui, cp, emoji, bold); f >= 0 do return f
	// Drawn as a missing glyph: the first face's whose unicode-range takes
	// the character (one that leaves it out may have a glyph for it).
	admits :: proc(f: ^Font_Face, cp: rune) -> bool {return f.ranges == nil || ranges_have(f.ranges, cp)}
	if admits(ui.fonts.faces[primary], cp) do return primary
	for fb in fallbacks {
		if fb == 0 do break
		if admits(ui.fonts.faces[fb - 1], cp) do return int(fb - 1)
	}
	return primary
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
		// The fonts in their final order, their files read a rank tier at a
		// time as the search reaches them.
		for k := 0; ; k += 1 {
			for k >= f.system_known && read_system_tier(ui) {}
			if k >= f.system_known do break
			sf := &f.system[k]
			if !sf.usable || sf.color != color || !ranges_have(sf.ranges, cp) do continue
			if sf.face == -1 do sf.face = load_system_face(ui, sf.path, sf.index)
			if sf.face < 0 do continue
			if face_covers(f.faces[sf.face], cp) || (sequence != "" && face_covers_cluster(f.faces[sf.face], sequence)) {
				found = face_instance(ui, sf.face, 700, f.faces[sf.face].stretch, f.faces[sf.face].slant) if bold else sf.face
				break search
			}
		}
	}
	f.fallback[key] = i32(found)
	return found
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

// Lists the system's font files, none read yet, by the rank their names give
// their fonts. ui.fonts.system, read a tier at a time, holds the fonts (every
// font of a collection file) best first: regular upright sans faces before
// styled ones, last-resort fonts last, and among equals the broadest (a
// pan-script font before one made for a few of its characters), then a
// collection's in its order.
@(private)
list_system_fonts :: proc(ui: ^UI) {
	f := &ui.fonts
	f.system_listed = true
	f.system = make([dynamic]System_Font, ui.allocator)
	f.system_files = make([dynamic]System_File, ui.allocator)
	if ui.config.no_system_fonts do return
	paths := sys_font_files(ui.allocator)
	defer delete(paths, ui.allocator)
	reserve(&f.system_files, len(paths))
	for path in paths do append(&f.system_files, system_file(path))
	sort_by(f.system_files[:], proc(a, b: System_File) -> bool {return a.bound < b.bound})
}

// Font file `path` ranked by its name. The best rank a font in it can have
// is the name's, but for a collection: its fonts add their names to the
// file's (system_font_rank), which can take away the serif penalty (a "Sans"
// font in a file named "Serif").
@(private)
system_file :: proc(path: string) -> System_File {
	name := strings.to_lower(path[strings.last_index_any(path, `/\`) + 1:], context.temp_allocator)
	file := System_File{path = path, rank = font_name_rank(name)}
	file.bound = file.rank
	if (strings.has_suffix(name, ".ttc") || strings.has_suffix(name, ".otc")) && strings.contains(name, "serif") && !strings.contains(name, "sans") do file.bound -= 10
	return file
}

// The rank of the font of `file` with full name `full_name` ("" for a single
// font: a collection's fonts differ in their names, not the file's), never
// better than the file's bound (only a collection not named .ttc or .otc
// could be).
@(private)
system_font_rank :: proc(file: System_File, full_name: string) -> int {
	if full_name == "" do return file.rank
	return max(font_file_rank(strings.concatenate({file.path, " ", full_name}, context.temp_allocator)), file.bound)
}

// Reads the files of the next bound (ui.fonts.system_files are sorted by it)
// and the cmaps left for fonts ranked better than the next unread file's
// bound, and orders the fonts read so far: those are in their final order
// (system_known), as no unread font can come before them. False when every
// file is read.
@(private)
read_system_tier :: proc(ui: ^UI) -> bool {
	f := &ui.fonts
	if f.system_read == len(f.system_files) do return false
	bound := f.system_files[f.system_read].bound
	for f.system_read < len(f.system_files) && f.system_files[f.system_read].bound == bound {
		read_system_file(ui, f.system_files[f.system_read])
		f.system_read += 1
	}
	next := f.system_files[f.system_read].bound if f.system_read < len(f.system_files) else max(int)
	for &sf in f.system[f.system_known:] do if sf.cmap_len > 0 && sf.rank < next do read_system_cmap(ui, &sf)
	sort_by(f.system[f.system_known:], proc(a, b: System_Font) -> bool {
		if a.rank != b.rank do return a.rank < b.rank
		if a.covered != b.covered do return a.covered > b.covered
		if a.path != b.path do return a.path < b.path
		return a.index < b.index
	})
	for f.system_known < len(f.system) && f.system[f.system_known].rank < next do f.system_known += 1
	return true
}

// Reads the cmap read_system_font left for system font `sf`'s tier.
@(private)
read_system_cmap :: proc(ui: ^UI, sf: ^System_Font) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	at, n := sf.cmap_at, sf.cmap_len
	sf.cmap_at, sf.cmap_len = 0, 0
	r: Font_File_Reader
	ok: bool
	if r.file, r.size, ok = sys_open_read(sf.path); !ok do return
	defer sys_close(r.file)
	system_font_coverage(sf, font_file_read(&r, at, n), ui.allocator)
}

// The first bytes of a font file read at once: its header and table
// directories (a collection's too) lie there, often its cmap.
@(private)
SYSTEM_HEAD_BYTES :: 4096

// A system font file open for reading, its first SYSTEM_HEAD_BYTES read.
@(private)
Font_File_Reader :: struct {
	file: Sys_File,
	size: int,
	head: []byte,
}

// `n` bytes of the file from `offset` (fewer at its end; nil when none can be
// read, `offset` is negative or `n` is not positive), temp-allocated. Never
// more than the file holds, whatever `n` a damaged font's table directory
// asks.
@(private)
font_file_read :: proc(r: ^Font_File_Reader, offset, n: int) -> []byte {
	if offset < 0 || n <= 0 || offset >= r.size do return nil
	size := min(n, r.size - offset)
	if offset + size <= len(r.head) do return r.head[offset:][:size]
	return sys_read_at(r.file, offset, size, context.temp_allocator)
}

// Appends the fonts of system font file `file` to ui.fonts.system (every font
// of a collection; none for a file too short to be a font), opening it once.
@(private)
read_system_file :: proc(ui: ^UI, file: System_File) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	r: Font_File_Reader
	ok: bool
	if r.file, r.size, ok = sys_open_read(file.path); !ok do return
	defer sys_close(r.file)
	r.head = sys_read_at(r.file, 0, min(r.size, SYSTEM_HEAD_BYTES), context.temp_allocator)
	if len(r.head) < 12 do return
	// Where each font starts (its table directory): one 0 for a single font,
	// a collection's offsets (as many as the file holds, at most
	// SFNT_MAX_COLLECTION).
	starts := []int{0}
	if string(r.head[:4]) == "ttcf" {
		count, _ := sfnt_u32(r.head, 8)
		offsets := font_file_read(&r, 12, 4 * min(int(count), SFNT_MAX_COLLECTION))
		starts = make([]int, len(offsets) / 4, context.temp_allocator)
		for &s, k in starts {
			at, _ := sfnt_u32(offsets, 4 * k)
			s = int(at)
		}
	}
	for start, index in starts {
		sf := System_Font{path = file.path, index = index, rank = file.rank, face = -1}
		read_system_font(&r, file, &sf, start, len(starts) > 1, ui.allocator)
		append(&ui.fonts.system, sf)
	}
}

@(private)
font_file_rank :: proc(path: string) -> int {
	return font_name_rank(strings.to_lower(path[strings.last_index_any(path, `/\`) + 1:], context.temp_allocator))
}

// The rank of a font file's lowercase name: lower first.
@(private)
font_name_rank :: proc(name: string) -> int {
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
	face, load_err := load_face(ui, data, 400, false, true, 100, index = font)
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

// Reads the table directory and cmap (not the whole file) of the font of
// `file` (open as `r`) whose directory is at `start`, ranked with its full
// name ('name' 4) when `full_name`. A font ranked past the file's bound (the
// tier being read) keeps where its cmap lies for its own tier instead
// (read_system_cmap). A font that is not sfnt, or whose tables lie outside
// its file, is not usable.
@(private)
read_system_font :: proc(r: ^Font_File_Reader, file: System_File, sf: ^System_Font, start: int, full_name: bool, allocator := context.allocator) {
	head := font_file_read(r, start, 12)
	if len(head) < 12 || !sfnt_signature(string(head[:4])) do return
	n, _ := sfnt_u16(head, 4)
	dir := font_file_read(r, start + 12, 16 * n)
	if len(dir) < 16 * n do return
	cmap_at, cmap_len := -1, 0
	name_at, name_len := -1, 0
	outlines := false
	for k in 0 ..< n {
		rec := dir[16 * k:][:16]
		at, _ := sfnt_u32(rec, 8)
		size, _ := sfnt_u32(rec, 12)
		switch string(rec[:4]) {
		case "cmap":                 cmap_at, cmap_len = int(at), int(size)
		case "name":                 name_at, name_len = int(at), int(size)
		case "glyf", "CFF ", "CFF2": outlines = true
		case "CBDT", "COLR", "sbix": sf.color = true
		}
	}
	if cmap_at < 0 || cmap_len <= 0 || cmap_len > SYSTEM_CMAP_MAX || (!outlines && !sf.color) do return
	if full_name && name_at >= 0 && name_len > 0 {
		// Its strings lie within 192 KiB (16-bit offsets and lengths after a
		// 16-bit storage offset): a corrupt length reads no more.
		at := 0
		name, _ := sfnt_name_next(font_file_read(r, name_at, min(name_len, 3 << 16)), 4, &at)
		sf.rank = system_font_rank(file, name)
	}
	if sf.rank > file.bound {
		sf.cmap_at, sf.cmap_len = cmap_at, cmap_len
		return
	}
	system_font_coverage(sf, font_file_read(r, cmap_at, cmap_len), allocator)
}

// Sets system font `sf`'s coverage from its cmap table.
@(private)
system_font_coverage :: proc(sf: ^System_Font, cmap: []byte, allocator := context.allocator) {
	sf.ranges = cmap_ranges(cmap, allocator)
	for span in sf.ranges do sf.covered += int(span[1] - span[0]) + 1
	sf.usable = len(sf.ranges) > 0
}

// The codepoint ranges a cmap table maps (its Unicode subtable, the one
// `sfnt_cmap` reads, when that is format 4, 12 or 13), sorted, overlapping or
// touching ranges merged (`ranges_have` bisects them).
@(private)
cmap_ranges :: proc(cmap: []byte, allocator := context.allocator) -> [][2]rune {
	best, symbol, _ := cmap_subtable(cmap)
	if best < 0 || symbol do return nil
	best_format, _ := sfnt_u16(cmap, best)
	// Groups and segments come sorted, and most touch (Noto Sans CJK's 15,000
	// groups are 2,000 ranges): each is merged into the last range as it
	// comes, and only an unsorted table is sorted after.
	out := make([dynamic][2]rune, allocator)
	sorted := true
	add := #force_inline proc(out: ^[dynamic][2]rune, sorted: ^bool, lo, hi: rune) {
		if n := len(out); n > 0 {
			last := &out[n - 1]
			if lo < last[0] {
				sorted^ = false
			} else if lo <= last[1] + 1 {
				last[1] = max(last[1], hi)
				return
			}
		}
		append(out, [2]rune{lo, hi})
	}
	switch best_format {
	case 12, 13:
		count, ok := sfnt_u32(cmap, best + 12)
		if !ok do break
		groups := min(int(count), (len(cmap) - best - 16) / 12)
		for g in 0 ..< groups {
			at := best + 16 + 12 * g
			lo, _ := sfnt_u32(cmap, at)
			hi, _ := sfnt_u32(cmap, at + 4)
			if lo > hi || hi > 0x10FFFF do continue
			add(&out, &sorted, rune(lo), rune(hi))
		}
	case 4:
		if best + 14 > len(cmap) do break
		x2, _ := sfnt_u16(cmap, best + 6)
		segs := x2 / 2
		ends, starts := best + 14, best + 16 + 2 * segs
		if starts + 2 * segs > len(cmap) do break
		for s in 0 ..< segs {
			lo, _ := sfnt_u16(cmap, starts + 2 * s)
			hi, _ := sfnt_u16(cmap, ends + 2 * s)
			if lo == 0xFFFF || lo > hi do continue
			add(&out, &sorted, rune(lo), rune(hi))
		}
	}
	if sorted do return out[:]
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

package skald

import "core:strings"

// CSS Fonts 4's generic font families in `font-family` (bare identifiers;
// a quoted "serif" names a family): `serif`, `sans-serif`, `system-ui`,
// `cursive`, `fantasy`, `monospace`, `ui-serif`, `ui-sans-serif`,
// `ui-monospace`, `ui-rounded`, `emoji`, `math` and `fangsong`.
//
// A generic names, in this order:
//  1. a family the app registered under the generic's own name
//     (`add_font(ui, "monospace", ...)`, `@font-face { font-family: monospace }`),
//     which is how a web build, where only listed fonts exist, gives one a
//     font;
//  2. `sans-serif`, `system-ui` and `ui-sans-serif`: Inter, the bundled font;
//  3. on the desktop, a system font, found by its file name in the system
//     font directories (the places fallback reads, `list_system_fonts`):
//     the first family of the generic's preference list (GENERIC_FAMILIES,
//     a list in the order of fontconfig's 60-latin.conf, then the fonts the
//     other desktops ship) that the system has, every weight and style of it
//     (a variable font as one face with its ranges). Without one of them,
//     the first font whose file name holds a word the generic stands for
//     (GENERIC_WORDS: "mono", "serif"...), by name order. The family is
//     registered under the generic's name (`ui-monospace` shares
//     `monospace`'s, `ui-serif` `serif`'s) the first time a stylesheet
//     names it;
//  4. else Inter: a generic never leaves a `font-family` list without a font
//     (as in a browser), and a UI made with `no_system_fonts`, and the web,
//     have only Inter and the families the app registered.

// What generics resolve to: those that name one preference list share a group.
@(private)
Generic_Group :: enum u8 {
	Sans, // sans-serif, system-ui, ui-sans-serif: Inter
	Serif,
	Monospace,
	Cursive,
	Fantasy,
	Rounded,
	Emoji,
	Math,
	Fangsong,
}

// The group of generic family `name` (any case), false for an ordinary family.
@(private)
generic_group :: proc(name: string) -> (Generic_Group, bool) {
	switch strings.to_lower(name, context.temp_allocator) {
	case "sans-serif", "system-ui", "ui-sans-serif": return .Sans, true
	case "serif", "ui-serif":                        return .Serif, true
	case "monospace", "ui-monospace":                return .Monospace, true
	case "cursive":                                  return .Cursive, true
	case "fantasy":                                  return .Fantasy, true
	case "ui-rounded":                               return .Rounded, true
	case "emoji":                                    return .Emoji, true
	case "math":                                     return .Math, true
	case "fangsong":                                 return .Fangsong, true
	}
	return {}, false
}

// The name a group's family is registered under.
@(private)
generic_name :: proc(g: Generic_Group) -> string {
	switch g {
	case .Sans:      return "sans-serif"
	case .Serif:     return "serif"
	case .Monospace: return "monospace"
	case .Cursive:   return "cursive"
	case .Fantasy:   return "fantasy"
	case .Rounded:   return "ui-rounded"
	case .Emoji:     return "emoji"
	case .Math:      return "math"
	case .Fangsong:  return "fangsong"
	}
	return ""
}

// Family names, best first.
@(private)
GENERIC_FAMILIES := [Generic_Group][]string {
	.Sans = {},
	.Serif = {
		"DejaVu Serif", "Liberation Serif", "Noto Serif", "Tinos", "Times New Roman", "Nimbus Roman", "Nimbus Roman No9 L",
		"Source Serif 4", "Source Serif Pro", "Georgia", "Times", "New York",
	},
	.Monospace = {
		"DejaVu Sans Mono", "Liberation Mono", "Noto Sans Mono", "Cousine", "Inconsolata", "Ubuntu Mono", "Source Code Pro",
		"Fira Mono", "Fira Code", "JetBrains Mono", "Hack", "Menlo", "SF Mono", "Monaco", "Consolas", "Andale Mono",
		"Courier New", "Nimbus Mono PS", "Nimbus Mono L", "Courier",
	},
	.Cursive = {
		"Z003", "Comic Neue", "Comic Sans MS", "URW Chancery L", "ITC Zapf Chancery", "Apple Chancery", "Zapfino", "Segoe Script", "Brush Script MT",
	},
	.Fantasy = {"Impact", "Copperplate", "Papyrus", "Herculanum", "Haettenschweiler", "Chalkduster", "Luminari"},
	.Rounded = {"SF Pro Rounded", "Arial Rounded MT Bold", "Varela Round", "Nunito", "M PLUS Rounded 1c", "Quicksand", "Comfortaa"},
	.Emoji = {"Noto Color Emoji", "Apple Color Emoji", "Segoe UI Emoji", "Twemoji Mozilla", "Twemoji", "EmojiOne Color", "Noto Emoji"},
	.Math = {"STIX Two Math", "Latin Modern Math", "Cambria Math", "Noto Sans Math", "TeX Gyre Pagella Math", "XITS Math", "DejaVu Math TeX Gyre"},
	.Fangsong = {"FangSong", "STFangsong", "AR PL UMing CN", "Noto Serif CJK SC", "Noto Serif SC", "Source Han Serif SC", "SimSun"},
}

// Words in a font file's name (lowercase) that mark a font for a generic,
// when none of its families is installed.
@(private)
GENERIC_WORDS := [Generic_Group][]string {
	.Sans      = {},
	.Serif     = {"serif", "times", "georgia", "garamond", "palatino"},
	.Monospace = {"mono", "courier", "typewriter"},
	.Cursive   = {"script", "chancery", "handwrit"},
	.Fantasy   = {"impact", "fantasy"},
	.Rounded   = {"rounded"},
	.Emoji     = {"emoji"},
	.Math      = {"math"},
	.Fangsong  = {"fangsong"},
}

// Words that take a font file out of the search by word: styled and special
// faces, and fonts that cover one script (a generic stands for text).
@(private)
GENERIC_SKIP :: [?]string {
	"bold", "italic", "oblique", "light", "thin", "black", "heavy", "medium", "semibold", "extrabold", "condensed", "narrow", "demi", "book",
	"symbol", "music", "signwriting", "braille", "unifont", "lastresort", "cjk", "nerd", "sans", "rotated",
}

// The family a generic stands for in a stylesheet: index into
// ui.fonts.families (0, Inter, when none is found).
@(private)
resolve_generic :: proc(ui: ^UI, g: Generic_Group) -> int {
	slot := &ui.fonts.generics[g]
	if slot^ != 0 do return int(slot^ - 1)
	slot^ = 1 // Inter, until a system font is found
	if g == .Sans || ui.config.no_system_fonts do return 0
	if !ui.fonts.system_listed do list_system_fonts(ui)
	files := ui.fonts.system_files[:]
	name := generic_name(g)
	for want in GENERIC_FAMILIES[g] {
		if family, ok := load_generic_family(ui, name, want, name_key(want), files); ok {
			slot^ = i32(family + 1)
			return family
		}
	}
	// None of the families: the first font whose file name holds a word.
	best, best_stem := -1, ""
	search: for f, k in files {
		stem := file_stem(f.path)
		lower := strings.to_lower(stem, context.temp_allocator)
		for skip in GENERIC_SKIP do if strings.contains(lower, skip) do continue search
		for word in GENERIC_WORDS[g] do if strings.contains(lower, word) {
			if best < 0 || len(stem) < len(best_stem) || (len(stem) == len(best_stem) && stem < best_stem) do best, best_stem = k, stem
			continue search
		}
	}
	if best < 0 do return 0
	// Its family: read from the font itself, then every file of it.
	data, err := sys_read_file(files[best].path, context.temp_allocator)
	if err != "" do return 0
	start, start_err := sfnt_font_start(data, 0)
	if start_err != "" do return 0
	family_name := sfnt_family_name(data, start)
	if family_name == "" do return 0
	cut := strings.index_byte(best_stem, '-')
	stem_key := name_key(best_stem if cut < 0 else best_stem[:cut])
	if family, ok := load_generic_family(ui, name, family_name, stem_key, files); ok {
		slot^ = i32(family + 1)
		return family
	}
	return 0
}

// A file's name without its directory and extension.
@(private)
file_stem :: proc(path: string) -> string {
	base := path[strings.last_index_any(path, `/\`) + 1:]
	if dot := strings.last_index_byte(base, '.'); dot > 0 do base = base[:dot]
	return base
}

// `s` lowercase and without anything but letters and digits: "DejaVu Sans
// Mono" and "DejaVuSansMono-Bold" meet at "dejavusansmono".
@(private)
name_key :: proc(s: string) -> string {
	b := strings.builder_make(0, len(s), context.temp_allocator)
	for c in transmute([]u8)s {
		switch c {
		case 'a' ..= 'z', '0' ..= '9': strings.write_byte(&b, c)
		case 'A' ..= 'Z':              strings.write_byte(&b, c + 32)
		}
	}
	return strings.to_string(b)
}

// The family name ('name' 16, else 1) of the font at `start` in `data`
// (temp-allocated; "" when it has none).
@(private)
sfnt_family_name :: proc(data: []byte, start: int) -> string {
	name, ok := sfnt_table(data, start, "name")
	if !ok do return ""
	for id in ([2]int{16, 1}) {
		at := 0
		if text, found := sfnt_name_next(name, id, &at); found do return text
	}
	return ""
}

// Registers, under `family`, every font of the system files whose name
// starts with `key` (see name_key) and whose family is `want`; false when
// there is none. A variable font is one face with its own weight, width and
// style ranges; a static one has the weight, width and style its 'OS/2' gives.
@(private)
load_generic_family :: proc(ui: ^UI, family, want, key: string, files: []System_File) -> (int, bool) {
	added := false
	for f in files {
		if !strings.has_prefix(name_key(file_stem(f.path)), key) do continue
		data, err := sys_read_file(f.path, context.temp_allocator)
		if err != "" do continue
		for index in 0 ..< sfnt_font_count(data) {
			start, start_err := sfnt_font_start(data, index)
			if start_err != "" do continue
			name, has_name := sfnt_table(data, start, "name")
			if !has_name || !sfnt_names_family(name, want) do continue
			desc := face_auto(data, index, system_face_desc(data, start))
			if family_has_face(ui, family, data, index, desc) do continue
			owned := make([]byte, len(data), ui.allocator)
			copy(owned, data)
			if add_face(ui, family, owned, desc, true, index = index) != "" {
				delete(owned, ui.allocator)
				continue
			}
			added = true
		}
	}
	if !added do return 0, false
	for fam, k in ui.fonts.families do if strings.equal_fold(fam.name, family) do return k, true
	return 0, false
}

// The descriptors of a system font from its own tables: a variable font's
// ranges (`auto`), else the weight, width and style its 'OS/2' gives
// (usWeightClass, usWidthClass, fsSelection's italic and oblique bits).
@(private)
system_face_desc :: proc(data: []byte, start: int) -> Face_Desc {
	if _, has := sfnt_table(data, start, "fvar"); has do return {auto = {.Weight, .Stretch, .Style}}
	weight, width, selection := 400, 5, 0
	if os2, ok := sfnt_table(data, start, "OS/2"); ok {
		if w, w_ok := sfnt_u16(os2, 4); w_ok && w >= 1 && w <= 1000 do weight = w
		if w, w_ok := sfnt_u16(os2, 6); w_ok && w >= 1 && w <= 9 do width = w
		selection, _ = sfnt_u16(os2, 62)
	}
	widths := [9]f32{50, 62.5, 75, 87.5, 100, 112.5, 125, 150, 200}
	stretch := widths[width - 1]
	return {weights = {u16(weight), u16(weight)}, stretches = {stretch, stretch}, italic = selection & 0x201 != 0}
}

package skald

import "base:runtime"
import "core:fmt"
import "core:strings"
import css "css"

// Font file formats. TrueType and OpenType fonts and collections (sfnt) are
// read as they are; a font in another file format (WOFF, WOFF2) is read
// once a package registers it (Font_Format): the app imports
// `skald/formats/<name>` (`import _ "skald/formats/woff2"`), whose
// `@(init)` registers it, and its fonts load as the sfnt they hold, by
// add_font and @font-face alike. A file of a format Skald knows but nothing
// registered fails to load with "format not enabled: import
// skald/formats/woff2".

// A font file format: `name` ("woff2"; its package is
// skald/formats/<name>), whether bytes are of it (`sniff`), and its decoder:
// the sfnt (TrueType, OpenType or a collection of them) the file holds, made
// with `allocator`, or an error message (temp-allocated).
Font_Format :: struct {
	name:   string,
	sniff:  proc(data: []byte) -> bool,
	decode: proc(data: []byte, allocator: runtime.Allocator) -> ([]byte, string),
}

// The font formats Skald knows besides sfnt, each read once its package is
// imported, by their signatures.
@(private)
KNOWN_FONT_FORMATS := [?]struct {
	name, tag: string,
}{{"woff", "wOFF"}, {"woff2", "wOF2"}}

@(private)
font_formats: struct {
	count: int,
	items: [8]Font_Format,
}

// Registers font format `f` (a format's package does, from its `@(init)`);
// a format of the same name is replaced.
register_font_format :: proc "contextless" (f: Font_Format) {
	r := &font_formats
	for &g in r.items[:r.count] do if g.name == f.name {
		g = f
		return
	}
	assert_contextless(r.count < len(r.items), "too many font formats")
	r.items[r.count] = f
	r.count += 1
}

// The font formats registered so far.
@(private)
registered_font_formats :: proc() -> []Font_Format {
	return font_formats.items[:font_formats.count]
}

// The sfnt in font file `data`: `data` itself unless it is of a registered
// format, then the sfnt decoded from it (made with `allocator`). Returns an
// error message, "" when `sfnt` is the font.
// Internal: may change in any release.
decode_font_file :: proc(data: []byte, allocator := context.allocator) -> (sfnt: []byte, err: string) {
	return decode_font_file_with(data, registered_font_formats(), allocator)
}

// decode_font_file reading the formats in `formats` only (a file of another
// one is "not enabled").
// Internal: may change in any release.
decode_font_file_with :: proc(data: []byte, formats: []Font_Format, allocator := context.allocator) -> (sfnt: []byte, err: string) {
	for f in formats do if f.sniff(data) do return f.decode(data, allocator)
	if len(data) >= 4 do for f in KNOWN_FONT_FORMATS do if string(data[:4]) == f.tag do return nil, fmt.tprintf("format not enabled: import skald/formats/%s", f.name)
	return data, ""
}

// `@font-face { font-family; src; font-weight; font-style; font-stretch;
// unicode-range }`: adds the first `src` that loads (a font file path, read
// like an image's) as `add_font` would, as a face of the weights, stretches
// and oblique angles it gives (one value, or a range of two that a variable
// font is instanced in as styles ask; `auto`, the initial value: the
// font's own, face_auto) used for the characters of its unicode-range.
// font-style takes auto, normal, italic, left, right (an italic that leans
// clockwise or counter-clockwise) or oblique [angle{1,2}].
@(private)
load_font_face :: proc(ui: ^UI, ff: ^css.Font_Face) -> string {
	family: string
	desc := Face_Desc {
		auto = {.Weight, .Stretch, .Style},
	}
	srcs := make([dynamic]string, context.temp_allocator)
	for d in ff.decls {
		comps, err := descriptor_components(ui, d.value)
		if err != "" do return err
		switch strings.to_lower(d.name, context.temp_allocator) {
		case "font-family":
			if len(comps) == 1 && comps[0].tok.kind == .String {
				family = comps[0].tok.text
			} else {
				parts := make([dynamic]string, context.temp_allocator)
				for c in comps {
					if c.tok.kind != .Ident do return "@font-face font-family is a name or a string"
					append(&parts, c.tok.text)
				}
				family = strings.join(parts[:], " ", context.temp_allocator)
			}
		case "src":
			items, ierr := comma_items(comps, "src")
			if ierr != "" do return ierr
			for item in items {
				src, is_url, uerr := url_of(item[0])
				if uerr != "" do return uerr
				if !is_url {
					if item[0].tok.kind == .Function && strings.equal_fold(item[0].tok.text, "local") do continue // system fonts are not looked up
					return fmt.tprintf("@font-face src takes url(...) or local(...), got %s", css.token_string(item[0].tok))
				}
				append(&srcs, src) // format()/tech() hints after it are ignored
			}
		case "font-weight":
			if len(comps) == 0 || len(comps) > 2 do return "@font-face font-weight takes auto, a weight or a range of two"
			desc.auto -= {.Weight}
			if len(comps) == 1 && comps[0].tok.kind == .Ident && strings.equal_fold(comps[0].tok.text, "auto") {
				desc.auto += {.Weight}
				continue
			}
			for c, k in comps {
				w: u16
				switch {
				case c.tok.kind == .Number && c.tok.num >= 1 && c.tok.num <= 1000: w = u16(c.tok.num)
				case c.tok.kind == .Ident && strings.equal_fold(c.tok.text, "normal"): w = 400
				case c.tok.kind == .Ident && strings.equal_fold(c.tok.text, "bold"): w = 700
				case: return fmt.tprintf("invalid @font-face font-weight %s", css.token_string(c.tok))
				}
				desc.weights[k] = w
				if len(comps) == 1 do desc.weights[1] = w
			}
			// A range given high to low is the same range.
			if desc.weights[0] > desc.weights[1] do desc.weights[0], desc.weights[1] = desc.weights[1], desc.weights[0]
		case "font-style":
			if len(comps) == 0 || comps[0].tok.kind != .Ident do return "invalid @font-face font-style"
			keyword := strings.to_lower(comps[0].tok.text, context.temp_allocator)
			if keyword != "oblique" && len(comps) > 1 do return "@font-face font-style takes angles only after oblique"
			desc.auto -= {.Style}
			desc.italic, desc.italic_dir, desc.slants = false, 0, {}
			switch keyword {
			case "auto":    desc.auto += {.Style}
			case "normal":
			case "italic":  desc.italic = true
			case "left":    desc.italic, desc.italic_dir = true, 1
			case "right":   desc.italic, desc.italic_dir = true, -1
			case "oblique":
				// No angle: 14deg; one, or a range of two.
				if len(comps) > 3 do return "@font-face font-style: oblique takes an angle or a range of two"
				desc.slants = {DEFAULT_OBLIQUE, DEFAULT_OBLIQUE}
				for c, k in comps[1:] {
					angle, aerr := parse_angle(c, "@font-face font-style")
					if aerr != "" do return aerr
					if angle < -90 || angle > 90 do return "@font-face font-style: oblique angles must be between -90deg and 90deg"
					desc.slants[k] = angle
					if len(comps) == 2 do desc.slants[1] = angle
				}
				if desc.slants[0] > desc.slants[1] do desc.slants[0], desc.slants[1] = desc.slants[1], desc.slants[0]
			case:           return fmt.tprintf("invalid @font-face font-style '%s'", comps[0].tok.text)
			}
		case "font-stretch":
			if len(comps) == 0 || len(comps) > 2 do return "@font-face font-stretch takes auto, a width or a range of two"
			desc.auto -= {.Stretch}
			if len(comps) == 1 && comps[0].tok.kind == .Ident && strings.equal_fold(comps[0].tok.text, "auto") {
				desc.auto += {.Stretch}
				continue
			}
			for c, k in comps {
				v, serr := parse_font_stretch(c, "@font-face font-stretch")
				if serr != "" do return serr
				desc.stretches[k] = v
				if len(comps) == 1 do desc.stretches[1] = v
			}
			if desc.stretches[0] > desc.stretches[1] do desc.stretches[0], desc.stretches[1] = desc.stretches[1], desc.stretches[0]
		case "unicode-range":
			ranges, rerr := parse_unicode_range(d)
			if rerr != "" do return rerr
			desc.ranges = ranges
		case "font-display": // no effect: fonts load synchronously
		case:
			return fmt.tprintf("@font-face descriptor '%s' is not supported (font-family, src, font-weight, font-style, font-stretch, unicode-range, font-display)", d.name)
		}
	}
	if family == "" do return "@font-face needs font-family"
	if len(srcs) == 0 do return "@font-face needs a src url(...)"
	why := make([dynamic]string, context.temp_allocator)
	for src in srcs {
		data, err := sys_read_file(src, context.temp_allocator)
		if err != "" {
			append(&why, fmt.tprintf("%s: %s", src, err))
			continue
		}
		load_err := add_font_checked(ui, family, data, desc)
		if load_err == "" do return ""
		append(&why, fmt.tprintf("%s: %s", src, load_err))
	}
	return fmt.tprintf("@font-face '%s': no src loads (%s)", family, strings.join(why[:], "; ", context.temp_allocator))
}

// `unicode-range`'s comma-separated <urange>s (`U+26`, `U+0-7F`, `U+4??`),
// sorted, overlapping or touching ones merged (temp-allocated). A <urange>
// is read from the declaration's text, as CSS tokens split it apart.
@(private)
parse_unicode_range :: proc(d: css.Declaration) -> (ranges: [][2]rune, err: string) {
	out := make([dynamic][2]rune, context.temp_allocator)
	start := 0
	for k in 0 ..= len(d.value) {
		if k < len(d.value) && d.value[k].kind != .Comma do continue
		item := d.value[start:k]
		start = k + 1
		for len(item) > 0 && item[0].kind == .Whitespace do item = item[1:]
		for len(item) > 0 && item[len(item) - 1].kind == .Whitespace do item = item[:len(item) - 1]
		if len(item) == 0 do return nil, "empty item in @font-face unicode-range"
		text := d.value_text[item[0].pos - d.value[0].pos:item[len(item) - 1].end - d.value[0].pos]
		r, ok := parse_urange(text)
		if !ok do return nil, fmt.tprintf("invalid @font-face unicode-range '%s' (U+ then a hexadecimal codepoint, a range of two, or one with ? wildcards, at most U+10FFFF)", text)
		append(&out, r)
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
	return out[:merged], ""
}

// One <urange> (CSS Syntax 3): `U+` (either case), then 1 to 6 hex digits,
// then `?`s making it at most 6 (each any digit), or `-` and 1 to 6 more.
@(private)
parse_urange :: proc(text: string) -> (r: [2]rune, ok: bool) {
	if len(text) < 3 || (text[0] != 'u' && text[0] != 'U') || text[1] != '+' do return
	hex :: proc(s: string) -> (v: rune, n: int) {
		for n < len(s) && n < 6 {
			c := s[n]
			switch c {
			case '0' ..= '9': v = v << 4 | rune(c - '0')
			case 'a' ..= 'f': v = v << 4 | rune(c - 'a' + 10)
			case 'A' ..= 'F': v = v << 4 | rune(c - 'A' + 10)
			case:             return
			}
			n += 1
		}
		return
	}
	rest := text[2:]
	lo, n := hex(rest)
	rest = rest[n:]
	wild := 0
	for wild < len(rest) && rest[wild] == '?' do wild += 1
	switch {
	case wild > 0:
		if n + wild > 6 || wild < len(rest) do return
		shift := uint(4 * wild)
		r = {lo << shift, lo << shift | (1 << shift - 1)}
	case n == 0:
		return
	case rest == "":
		r = {lo, lo}
	case rest[0] == '-':
		hi, m := hex(rest[1:])
		if m == 0 || m + 1 < len(rest) do return
		r = {lo, hi}
	case:
		return
	}
	return r, r[0] <= r[1] && r[1] <= 0x10FFFF
}

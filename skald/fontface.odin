package skald

import "core:fmt"
import "core:strings"
import css "css"

// `@font-face { font-family; src; font-weight; font-style; font-stretch }`:
// adds the first `src` that loads (a font file path, read like an image's)
// as `add_font` would. A weight or stretch range (`100 900`) registers its
// first value.
@(private)
load_font_face :: proc(ui: ^UI, ff: ^css.Font_Face) -> string {
	family: string
	weight: u16 = 400
	italic := false
	stretch: f32 = 100
	srcs := make([dynamic]string, context.temp_allocator)
	for d in ff.decls {
		comps, err := split_components(d.value)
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
			c := comps[0]
			switch {
			case c.tok.kind == .Number && c.tok.num >= 1 && c.tok.num <= 1000: weight = u16(c.tok.num)
			case c.tok.kind == .Ident && strings.equal_fold(c.tok.text, "normal"): weight = 400
			case c.tok.kind == .Ident && strings.equal_fold(c.tok.text, "bold"): weight = 700
			case: return fmt.tprintf("invalid @font-face font-weight %s", css.token_string(c.tok))
			}
		case "font-style":
			if comps[0].tok.kind != .Ident do return "invalid @font-face font-style"
			switch strings.to_lower(comps[0].tok.text, context.temp_allocator) {
			case "normal":            italic = false
			case "italic", "oblique": italic = true
			case:                     return fmt.tprintf("invalid @font-face font-style '%s'", comps[0].tok.text)
			}
		case "font-stretch":
			v, serr := parse_font_stretch(comps[0], "@font-face font-stretch")
			if serr != "" do return serr
			stretch = v
		case "font-display": // no effect: fonts load synchronously
		case:
			return fmt.tprintf("@font-face descriptor '%s' is not supported (font-family, src, font-weight, font-style, font-stretch, font-display)", d.name)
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
		load_err := add_font_checked(ui, family, data, weight, italic, stretch)
		if load_err == "" do return ""
		append(&why, fmt.tprintf("%s: %s", src, load_err))
	}
	return fmt.tprintf("@font-face '%s': no src loads (%s)", family, strings.join(why[:], "; ", context.temp_allocator))
}

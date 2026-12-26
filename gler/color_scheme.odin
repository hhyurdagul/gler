package gler

import "core:fmt"
import "core:strings"
import css "css"

// `color-scheme` and `light-dark()`. The function is replaced by one of its
// two arguments before a value is parsed, so it works wherever a color does
// (gradients, shadows, color-mix(), custom properties). A declaration that
// has it is parsed once for each scheme when its sheet is compiled
// (Compiled_Decl.values, .dark), so choosing costs nothing per node; only a
// value with var() is chosen from after its substitution.

// The schemes a `color-scheme` names; none: `normal`, which is light.
@(private)
Color_Schemes :: bit_set[Color_Scheme; u8]

// Whether an element whose `color-scheme` is `s` is dark: the user's
// preference where it allows both, else the one it names.
@(private)
scheme_is_dark :: proc(ui: ^UI, s: Color_Schemes) -> bool {
	return .Dark in s && (.Light not_in s || ui.media_env.prefs.color_scheme == .Dark)
}

// `normal`, or `light` and `dark` in any order; `only` is accepted and
// changes nothing (Gler forces no scheme on an app).
@(private)
parse_color_scheme :: proc(comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	s: Color_Schemes
	normal, only := false, false
	for c in comps {
		word := strings.to_lower(c.tok.text, context.temp_allocator) if c.tok.kind == .Ident else ""
		switch {
		case word == "normal" && len(comps) == 1: normal = true
		case word == "light" && .Light not_in s:  s += {.Light}
		case word == "dark" && .Dark not_in s:    s += {.Dark}
		case word == "only" && !only:             only = true
		case: return "'color-scheme' is normal, light, dark or 'light dark'"
		}
	}
	if s == {} && !normal do return "'color-scheme' is normal, light, dark or 'light dark'"
	append(out, Prop_Value{.Color_Scheme, Keyword(transmute(u8)s)})
	return ""
}

@(private)
is_light_dark :: proc(t: css.Token) -> bool {
	return t.kind == .Function && strings.equal_fold(t.text, "light-dark")
}

@(private)
has_light_dark :: proc(toks: []css.Token) -> bool {
	for t in toks do if is_light_dark(t) do return true
	return false
}

// `toks` with every light-dark(light, dark) replaced by its argument for the
// scheme, in temp memory.
@(private)
choose_light_dark :: proc(toks: []css.Token, dark: bool) -> ([]css.Token, string) {
	out := make([dynamic]css.Token, 0, len(toks), context.temp_allocator)
	err := choose(toks, dark, 0, &out)
	return out[:], err

	choose :: proc(toks: []css.Token, dark: bool, depth: int, out: ^[dynamic]css.Token) -> string {
		if depth > COLOR_DEPTH_MAX do return fmt.tprintf("'light-dark()' is nested too deeply (at most %d levels)", COLOR_DEPTH_MAX)
		for i := 0; i < len(toks); i += 1 {
			if !is_light_dark(toks[i]) {
				append(out, toks[i])
				continue
			}
			start, comma, end := i + 1, -1, -1
			nest := 0
			for j in start ..< len(toks) {
				#partial switch toks[j].kind {
				case .Function, .Open_Paren: nest += 1
				case .Close_Paren:
					if nest == 0 do end = j
					nest -= 1
				case .Comma:
					if nest == 0 {
						if comma >= 0 do return "'light-dark()' takes two colors"
						comma = j
					}
				}
				if end >= 0 do break
			}
			if end < 0 do return "unclosed 'light-dark('"
			if comma < 0 || blank(toks[start:comma]) || blank(toks[comma + 1:end]) do return "'light-dark()' takes two colors"
			if err := choose(toks[comma + 1:end] if dark else toks[start:comma], dark, depth + 1, out); err != "" do return err
			i = end
		}
		return ""
	}

	blank :: proc(toks: []css.Token) -> bool {
		for t in toks do if t.kind != .Whitespace do return false
		return true
	}
}

// Whether node `i` (or its pseudo-element) is dark by the declarations
// `matches`, in cascade order: the last `color-scheme` among them, else its
// parent's.
@(private)
matches_dark :: proc(ui: ^UI, matches: []Match, parent: ^Style, env: ^Var_Env) -> bool {
	inherited := parent.color_scheme if parent != nil else {}
	s := inherited
	for &m in matches {
		if m.decl.custom || m.decl.decl.name != PROP_INFO[.Color_Scheme].name do continue
		values := m.decl.values
		if m.decl.has_var {
			// (cascade_matches reports what is wrong with it.)
			buf := make([dynamic]css.Token, context.temp_allocator)
			parsed := make([dynamic]Prop_Value, context.temp_allocator)
			if substitute_vars(ui, env, m.decl.decl.value, 0, &buf) != "" || parse_declaration(ui, m.decl.decl.name, buf[:], &parsed) != "" do continue
			values = parsed[:]
		}
		for pv in values {
			#partial switch v in pv.value {
			case Keyword: s = transmute(Color_Schemes)u8(v)
			case Global:  s = inherited if v == .Inherit else {}
			}
		}
	}
	return scheme_is_dark(ui, s)
}

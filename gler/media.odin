package gler

import "core:fmt"
import "core:math"
import "core:strings"
import css "css"

// @media queries read the window (size, pixel density) and the user's
// preferences: the system's (SDL's theme natively, matchMedia on the web)
// unless `emulate_media` (the `media` command) overrides them. @supports
// conditions are decided when a sheet is added.

@(private)
Color_Scheme :: enum u8 {
	Light,
	Dark,
}

@(private)
Contrast :: enum u8 {
	No_Preference,
	More,
	Less,
	Custom,
}

@(private)
Pointer_Kind :: enum u8 {
	None,
	Coarse,
	Fine,
}

// User preferences media queries read.
@(private)
Media_Prefs :: struct {
	color_scheme:         Color_Scheme,
	reduced_motion:       bool,
	reduced_transparency: bool,
	contrast:             Contrast,
	forced_colors:        bool,
	hover:                bool, // the primary pointer can hover
	pointer:              Pointer_Kind,
}

@(private)
DEFAULT_MEDIA_PREFS :: Media_Prefs {
	hover   = !MOBILE,
	pointer = .Coarse when MOBILE else .Fine,
}

@(private)
Media_Pref :: enum u8 {
	Color_Scheme,
	Reduced_Motion,
	Reduced_Transparency,
	Contrast,
	Forced_Colors,
	Hover,
	Pointer,
}

@(private)
MEDIA_PREF_FEATURES := [Media_Pref]string {
	.Color_Scheme         = "prefers-color-scheme",
	.Reduced_Motion       = "prefers-reduced-motion",
	.Reduced_Transparency = "prefers-reduced-transparency",
	.Contrast             = "prefers-contrast",
	.Forced_Colors        = "forced-colors",
	.Hover                = "hover",
	.Pointer              = "pointer",
}

// What queries evaluate against.
@(private)
Media_Env :: struct {
	size:  [2]f32,
	scale: f32,
	prefs: Media_Prefs,
	fullscreen: bool, // display-mode
}

// The preferences in effect: the system's, with the emulated ones.
@(private)
media_prefs :: proc(ui: ^UI) -> Media_Prefs {
	p := ui.media_system
	o := ui.media_override
	set := ui.media_overridden
	if .Color_Scheme in set do p.color_scheme = o.color_scheme
	if .Reduced_Motion in set do p.reduced_motion = o.reduced_motion
	if .Reduced_Transparency in set do p.reduced_transparency = o.reduced_transparency
	if .Contrast in set do p.contrast = o.contrast
	if .Forced_Colors in set do p.forced_colors = o.forced_colors
	if .Hover in set do p.hover = o.hover
	if .Pointer in set do p.pointer = o.pointer
	return p
}

@(private)
media_env :: proc(ui: ^UI) -> Media_Env {
	scale := ui.window.scale
	if scale <= 0 do scale = 1
	return Media_Env{size = ui.size, scale = scale, prefs = media_prefs(ui), fullscreen = ui.window.fullscreen}
}

// Re-evaluates the @media rules when what they read changed; a rule that
// turned on or off restyles the tree.
@(private)
media_sync :: proc(ui: ^UI, force := false) {
	env := media_env(ui)
	if !force && env == ui.media_env do return
	if env.prefs.color_scheme != ui.media_env.prefs.color_scheme do ui.dirty += {.Style} // what `color-scheme: light dark` computes to
	ui.media_env = env
	flipped := false
	for &s in ui.sheets do for c in s.parsed.conditions do if c.kind == .Media {
		holds := media_eval(c.root, &env)
		if holds != c.holds do flipped = true
		c.holds = holds
	}
	if !flipped && !force do return
	for &s in ui.sheets do for &r in s.rules {
		active := true
		for c in r.media do if !c.holds {
			active = false
			break
		}
		if active != r.active {
			r.active = active
			ui.dirty += {.Style}
		}
	}
	// Layers named in an @media block are ordered while it holds.
	layer_order(ui)
}

// Overrides a preference of the system's: how an app offers its own light,
// dark or system theme ("prefers-color-scheme"), and what a browser's
// devtools emulate. `feature` is a
// media feature (prefers-color-scheme, prefers-reduced-motion,
// prefers-reduced-transparency, prefers-contrast, forced-colors, hover,
// pointer) and `value` one of its values, or "auto" for the system's.
// Returns an error message, or "".
@(require_results)
emulate_media :: proc(ui: ^UI, feature, value: string) -> string {
	o := &ui.media_override
	pref: Media_Pref
	bad := false
	switch feature {
	case "prefers-color-scheme":
		pref = .Color_Scheme
		switch value {
		case "light": o.color_scheme = .Light
		case "dark":  o.color_scheme = .Dark
		case "auto":
		case:         bad = true
		}
	case "prefers-reduced-motion", "prefers-reduced-transparency":
		pref = .Reduced_Motion if feature == "prefers-reduced-motion" else .Reduced_Transparency
		v: bool
		switch value {
		case "no-preference": v = false
		case "reduce":        v = true
		case "auto":
		case:                 bad = true
		}
		if !bad {
			if pref == .Reduced_Motion do o.reduced_motion = v
			else do o.reduced_transparency = v
		}
	case "prefers-contrast":
		pref = .Contrast
		switch value {
		case "no-preference": o.contrast = .No_Preference
		case "more":          o.contrast = .More
		case "less":          o.contrast = .Less
		case "custom":        o.contrast = .Custom
		case "auto":
		case:                 bad = true
		}
	case "forced-colors":
		pref = .Forced_Colors
		switch value {
		case "none":   o.forced_colors = false
		case "active": o.forced_colors = true
		case "auto":
		case:          bad = true
		}
	case "hover":
		pref = .Hover
		switch value {
		case "none":  o.hover = false
		case "hover": o.hover = true
		case "auto":
		case:         bad = true
		}
	case "pointer":
		pref = .Pointer
		switch value {
		case "none":   o.pointer = .None
		case "coarse": o.pointer = .Coarse
		case "fine":   o.pointer = .Fine
		case "auto":
		case:          bad = true
		}
	case:
		return fmt.tprintf("cannot emulate '%s' (prefers-color-scheme, prefers-reduced-motion, prefers-reduced-transparency, prefers-contrast, forced-colors, hover, pointer)", feature)
	}
	if bad do return fmt.tprintf("invalid value '%s' for '%s' (or auto)", value, feature)
	if value == "auto" {
		ui.media_overridden -= {pref}
	} else {
		ui.media_overridden += {pref}
	}
	media_sync(ui)
	return ""
}

// Whether a media query list matches now, like window.matchMedia.
// Returns an error message for an invalid query.
@(require_results)
media_matches :: proc(ui: ^UI, query: string) -> (bool, string) {
	q := css.parse_media_queries(query, context.temp_allocator)
	defer css.destroy_media_queries(&q)
	if len(q.errors) > 0 do return false, fmt.tprintf("bad media query '%s': %s", query, q.errors[0].message)
	if err := media_validate(q.root); err != "" do return false, fmt.tprintf("bad media query '%s': %s", query, err)
	env := media_env(ui)
	return media_eval(q.root, &env), ""
}

// --- features ---------------------------------------------------------------

@(private)
Feature_Type :: enum u8 {
	Length,     // range
	Ratio,      // range
	Resolution, // range
	Integer,    // range
	Discrete,
}

@(private)
Feature_Info :: struct {
	name:   string,
	type:   Feature_Type,
	values: []string,
}

@(private)
MEDIA_FEATURES := []Feature_Info {
	{"width", .Length, nil},
	{"height", .Length, nil},
	{"device-width", .Length, nil},
	{"device-height", .Length, nil},
	{"aspect-ratio", .Ratio, nil},
	{"device-aspect-ratio", .Ratio, nil},
	{"resolution", .Resolution, nil},
	{"color", .Integer, nil},
	{"color-index", .Integer, nil},
	{"monochrome", .Integer, nil},
	{"grid", .Integer, nil},
	{"orientation", .Discrete, {"portrait", "landscape"}},
	{"prefers-color-scheme", .Discrete, {"light", "dark"}},
	{"prefers-reduced-motion", .Discrete, {"no-preference", "reduce"}},
	{"prefers-reduced-transparency", .Discrete, {"no-preference", "reduce"}},
	{"prefers-reduced-data", .Discrete, {"no-preference", "reduce"}},
	{"prefers-contrast", .Discrete, {"no-preference", "more", "less", "custom"}},
	{"forced-colors", .Discrete, {"none", "active"}},
	{"inverted-colors", .Discrete, {"none", "inverted"}},
	{"hover", .Discrete, {"none", "hover"}},
	{"any-hover", .Discrete, {"none", "hover"}},
	{"pointer", .Discrete, {"none", "coarse", "fine"}},
	{"any-pointer", .Discrete, {"none", "coarse", "fine"}},
	{"color-gamut", .Discrete, {"srgb", "p3", "rec2020"}},
	{"dynamic-range", .Discrete, {"standard", "high"}},
	{"video-dynamic-range", .Discrete, {"standard", "high"}},
	{"update", .Discrete, {"none", "slow", "fast"}},
	{"overflow-block", .Discrete, {"none", "scroll", "paged"}},
	{"overflow-inline", .Discrete, {"none", "scroll"}},
	{"scripting", .Discrete, {"none", "initial-only", "enabled"}},
	{"scan", .Discrete, {"interlace", "progressive"}},
	{"display-mode", .Discrete, {"fullscreen", "standalone", "minimal-ui", "browser", "picture-in-picture"}},
}

@(private)
feature_info :: proc(name: string) -> (Feature_Info, bool) {
	for f in MEDIA_FEATURES do if f.name == name do return f, true
	return {}, false
}

// A feature value as a number in the feature's unit (px, ratio, dppx,
// integer); for discrete features `ident` instead.
@(private)
feature_value :: proc(type: Feature_Type, toks: []css.Token) -> (v: f64, ident: string, err: string) {
	if len(toks) == 0 do return 0, "", "missing value"
	t := toks[0]
	switch type {
	case .Length:
		if len(toks) != 1 do return 0, "", "expected a length"
		#partial switch t.kind {
		case .Number:
			if t.num == 0 do return 0, "", ""
		case .Dimension:
			switch strings.to_lower(t.unit, context.temp_allocator) {
			case "px":       return t.num, "", ""
			case "em", "rem": return t.num * 16, "", ""
			case "pt":       return t.num * 4 / 3, "", ""
			case "cm":       return t.num * 96 / 2.54, "", ""
			case "mm":       return t.num * 96 / 25.4, "", ""
			case "in":       return t.num * 96, "", ""
			}
		}
		return 0, "", "expected a length (px, em, rem, pt, cm, mm, in)"
	case .Ratio:
		if t.kind != .Number do return 0, "", "expected a ratio like 16/9"
		if t.num < 0 do return 0, "", "expected a ratio like 16/9 (not negative)"
		if len(toks) == 1 do return t.num, "", ""
		if len(toks) == 3 && toks[1].kind == .Delim && toks[1].text == "/" && toks[2].kind == .Number && toks[2].num > 0 {
			return t.num / toks[2].num, "", ""
		}
		return 0, "", "expected a ratio like 16/9"
	case .Resolution:
		if len(toks) != 1 || t.kind != .Dimension do return 0, "", "expected a resolution (dppx, x, dpi, dpcm)"
		if t.num < 0 do return 0, "", "expected a resolution (not negative)"
		switch strings.to_lower(t.unit, context.temp_allocator) {
		case "dppx", "x": return t.num, "", ""
		case "dpi":       return t.num / 96, "", ""
		case "dpcm":      return t.num * 2.54 / 96, "", ""
		}
		return 0, "", "expected a resolution (dppx, x, dpi, dpcm)"
	case .Integer:
		if len(toks) != 1 || t.kind != .Number || t.num != math.trunc(t.num) do return 0, "", "expected an integer"
		return t.num, "", ""
	case .Discrete:
		if len(toks) != 1 || t.kind != .Ident do return 0, "", "expected a keyword"
		return 0, strings.to_lower(t.text, context.temp_allocator), ""
	}
	return 0, "", "invalid value"
}

// The feature's value now: a number (range features) or a keyword.
@(private)
feature_now :: proc(name: string, env: ^Media_Env) -> (f64, string) {
	p := env.prefs
	switch name {
	case "width", "device-width":   return f64(env.size.x), ""
	case "height", "device-height": return f64(env.size.y), ""
	case "aspect-ratio", "device-aspect-ratio":
		return f64(env.size.x) / f64(max(env.size.y, 1)), ""
	case "resolution":    return f64(env.scale), ""
	case "color":         return 8, ""
	case "color-index", "monochrome", "grid": return 0, ""
	case "orientation":   return 0, "portrait" if env.size.y >= env.size.x else "landscape"
	case "prefers-color-scheme": return 0, "dark" if p.color_scheme == .Dark else "light"
	case "prefers-reduced-motion": return 0, "reduce" if p.reduced_motion else "no-preference"
	case "prefers-reduced-transparency": return 0, "reduce" if p.reduced_transparency else "no-preference"
	case "prefers-reduced-data": return 0, "no-preference"
	case "prefers-contrast":
		switch p.contrast {
		case .No_Preference: return 0, "no-preference"
		case .More:          return 0, "more"
		case .Less:          return 0, "less"
		case .Custom:        return 0, "custom"
		}
	case "forced-colors":   return 0, "active" if p.forced_colors else "none"
	case "inverted-colors": return 0, "none"
	case "hover", "any-hover": return 0, "hover" if p.hover else "none"
	case "pointer", "any-pointer":
		switch p.pointer {
		case .None:   return 0, "none"
		case .Coarse: return 0, "coarse"
		case .Fine:   return 0, "fine"
		}
	case "color-gamut":     return 0, "srgb"
	case "dynamic-range", "video-dynamic-range": return 0, "standard"
	case "update":          return 0, "fast"
	case "overflow-block", "overflow-inline": return 0, "scroll"
	case "scripting":       return 0, "enabled"
	case "scan":            return 0, "progressive"
	case "display-mode":
		if env.fullscreen do return 0, "fullscreen"
		when ODIN_OS == .JS {
			return 0, "browser"
		} else {
			return 0, "standalone"
		}
	}
	return 0, ""
}

// Checks a media condition's features and values and returns the first
// error. A feature Gler does not know, or with a value it cannot read,
// becomes Unknown: neither true nor false (CSS's <general-enclosed>), so
// `((unknown) or (min-width: 100px))` still holds where the second part does.
// An invalid query in a list is `not all` (it parsed as Never).
@(private)
media_validate :: proc(c: ^css.Cond) -> string {
	first := ""
	#partial switch c.kind {
	case .Or, .And, .Not:
		for q in c.children do if err := media_validate(q); err != "" && first == "" do first = err
	case .Feature:
		if err := media_feature_error(c); err != "" {
			c.kind = .Unknown
			return err
		}
	}
	return first
}

@(private)
media_feature_error :: proc(c: ^css.Cond) -> string {
	f, known := feature_info(c.name)
	if !known do return fmt.tprintf("unknown media feature '%s'", c.name)
	if (c.prefixed || c.range) && f.type == .Discrete do return fmt.tprintf("'%s' takes no min-/max- prefix or range", c.name)
	for k in 0 ..< int(c.n) {
		_, ident, err := feature_value(f.type, c.values[k])
		if err != "" do return fmt.tprintf("'%s': %s", c.name, err)
		if f.type == .Discrete {
			ok := false
			for v in f.values do if v == ident do ok = true
			if !ok do return fmt.tprintf("invalid value '%s' for '%s' (%s)", ident, c.name, strings.join(f.values, ", ", context.temp_allocator))
		}
	}
	return ""
}

// Three-valued truth of a media condition.
@(private)
Truth :: enum u8 {
	False,
	True,
	Unknown,
}

@(private)
media_eval :: proc(c: ^css.Cond, env: ^Media_Env) -> bool {
	return media_truth(c, env) == .True
}

@(private)
media_truth :: proc(c: ^css.Cond, env: ^Media_Env) -> Truth {
	switch c.kind {
	case .Never, .Supports_Decl, .Supports_Selector, .Style_Feature:
		return .False
	case .Unknown:
		return .Unknown
	case .Media_Type:
		return .True if c.name == "all" || c.name == "screen" else .False
	case .And:
		out := Truth.True
		for q in c.children {
			switch media_truth(q, env) {
			case .False:   return .False
			case .Unknown: out = .Unknown
			case .True:
			}
		}
		return out
	case .Or:
		out := Truth.False
		for q in c.children {
			switch media_truth(q, env) {
			case .True:    return .True
			case .Unknown: out = .Unknown
			case .False:
			}
		}
		return out
	case .Not:
		switch media_truth(c.children[0], env) {
		case .False:   return .True
		case .True:    return .False
		case .Unknown: return .Unknown
		}
	case .Feature:
		f, _ := feature_info(c.name)
		now, now_ident := feature_now(c.name, env)
		if c.n == 0 {
			// Boolean context: anything but zero / none / no-preference.
			if f.type == .Discrete do return .True if now_ident != "none" && now_ident != "no-preference" else .False
			return .True if now != 0 else .False
		}
		for k in 0 ..< int(c.n) {
			v, ident, _ := feature_value(f.type, c.values[k])
			if f.type == .Discrete {
				if ident != now_ident do return .False
				continue
			}
			// The window's size and density are f32: values within f32's
			// rounding of each other are equal, so `1.8dppx` matches a 1.8
			// scale and exactly one of <, = and > holds.
			eps := 1e-6 * min(max(1, abs(v)), 1e30)
			ok: bool
			switch c.cmps[k] {
			case .Lt: ok = now < v - eps
			case .Le: ok = now <= v + eps
			case .Eq: ok = abs(now - v) <= eps
			case .Ge: ok = now >= v - eps
			case .Gt: ok = now > v + eps
			}
			if !ok do return .False
		}
		return .True
	}
	return .False
}

// @supports: a declaration Gler parses, a selector it knows.
@(private)
supports_eval :: proc(ui: ^UI, c: ^css.Cond) -> bool {
	switch c.kind {
	case .Supports_Decl:
		if strings.has_prefix(c.name, "--") do return true
		if contains_var(c.values[0]) do return is_known_property(c.name)
		value, err := choose_light_dark(c.values[0], false)
		if err != "" do return false
		out := make([dynamic]Prop_Value, context.temp_allocator)
		return parse_declaration(ui, c.name, value, &out) == ""
	case .Supports_Selector:
		for s in c.selectors do if _, bad := unknown_kind(s); bad do return false
		return true
	case .And:
		for q in c.children do if !supports_eval(ui, q) do return false
		return true
	case .Or:
		for q in c.children do if supports_eval(ui, q) do return true
		return false
	case .Not:
		return !supports_eval(ui, c.children[0])
	case .Never, .Unknown, .Media_Type, .Feature, .Style_Feature:
	}
	return false
}

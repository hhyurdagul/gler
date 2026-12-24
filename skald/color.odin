package skald

import "core:fmt"
import "core:math"
import "core:strings"
import css "css"

// CSS Color 4 functions: rgb(), hsl(), hwb(), lab(), lch(), oklab(),
// oklch(), color() (srgb, srgb-linear, display-p3, xyz, xyz-d50, xyz-d65)
// and color-mix(). A color function reads to its own space, unclipped and
// unrounded (Exact_Color); color-mix() mixes those, so nested mixes and
// colors past sRGB lose nothing between steps. Colors resolve when the
// stylesheet is parsed, to 8-bit sRGB, clipped per channel once at the end.
// `none` components count as 0 in a color and are carried forward in a mix.
// Relative colors (`rgb(from <color> r g b / alpha)`, in every function but
// color-mix()) take the origin color in the function's space; their
// components are channel keywords, numbers, percentages, `none` or
// calc()/min()/max()/clamp() over the keywords. currentcolor inside
// color-mix() or as an origin is not supported (colors resolve when the
// stylesheet is parsed, and currentcolor is the element's).

@(private)
Color_Space :: enum u8 {
	Srgb,
	Srgb_Linear,
	Display_P3,
	Xyz_D65,
	Xyz_D50,
	Lab,
	Lch,
	Oklab,
	Oklch,
	Hsl, // hue in degrees, saturation and lightness 0..1
	Hwb, // hue in degrees, whiteness and blackness 0..1
}

// A color in its space as authored or mixed: lab's lightness 0..100,
// oklab's 0..1, rgb channels 0..1 (beyond them past sRGB's gamut), hues in
// degrees 0..360. A missing component (`none`, or missing in both colors of
// a mix) holds 0; index 3 is the alpha.
@(private)
Exact_Color :: struct {
	v:       [3]f64,
	alpha:   f64,
	space:   Color_Space,
	missing: bit_set[0 ..< 4; u8],
	wide:    bool, // an hsl or hwb color of a relative color keeps the values past their range an out-of-gamut origin has
}

// The kinds of components a missing one is carried forward between when a
// mix converts a color to its space (CSS Color 4 §12.4, analogous components).
@(private)
Analog :: enum u8 {
	None,
	Red,
	Green,
	Blue,
	Lightness,
	Colorfulness,
	Hue,
	Opponent_A,
	Opponent_B,
}

@(private)
ANALOGS :: [Color_Space][3]Analog {
	.Srgb        = {.Red, .Green, .Blue},
	.Srgb_Linear = {.Red, .Green, .Blue},
	.Display_P3  = {.Red, .Green, .Blue},
	.Xyz_D65     = {.Red, .Green, .Blue},
	.Xyz_D50     = {.Red, .Green, .Blue},
	.Lab         = {.Lightness, .Opponent_A, .Opponent_B},
	.Lch         = {.Lightness, .Colorfulness, .Hue},
	.Oklab       = {.Lightness, .Opponent_A, .Opponent_B},
	.Oklch       = {.Lightness, .Colorfulness, .Hue},
	.Hsl         = {.Hue, .Colorfulness, .Lightness},
	.Hwb         = {.Hue, .None, .None},
}

// The index of a space's hue, -1 in a rectangular space.
@(private)
hue_index :: proc(space: Color_Space) -> int {
	#partial switch space {
	case .Hsl, .Hwb:   return 0
	case .Lch, .Oklch: return 2
	}
	return -1
}

@(private)
Channel_Kind :: enum u8 {
	Number,
	Percent,
	Angle, // degrees
	None,
}

@(private)
Channel :: struct {
	v:    f64,
	kind: Channel_Kind,
}

// The largest magnitude a color component takes: past it the conversions
// (cubes, products, sums of infinities) would overflow to NaN, and every
// color that large clips to the same channel anyway.
@(private)
COLOR_CHANNEL_MAX :: 1e12

@(private)
clamp_channel :: proc(v: f64) -> f64 {
	return clamp(v, -COLOR_CHANNEL_MAX, COLOR_CHANNEL_MAX) if v == v else 0
}

// The three channels and the alpha of a color function, in either the
// legacy comma syntax (when `legacy_ok`) or the space syntax with `/ alpha`.
@(private)
read_channels :: proc(comps: []Component, fn: string, legacy_ok: bool) -> (ch: [3]Channel, alpha: f64, alpha_none: bool, err: string) {
	alpha = 1
	legacy := false
	for c in comps do if c.tok.kind == .Comma do legacy = true
	if legacy && !legacy_ok do return {}, 0, false, fmt.tprintf("'%s()' takes space-separated values", fn)
	vals := make([dynamic]Channel, context.temp_allocator)
	if legacy {
		// Every value separated by a comma, no other separators.
		for c, k in comps do if (c.tok.kind == .Comma) != (k % 2 == 1) do return {}, 0, false, fmt.tprintf("'%s()' mixes commas and spaces", fn)
		if len(comps) % 2 == 0 do return {}, 0, false, fmt.tprintf("'%s()' ends with a comma", fn)
	}
	slash_at := -1
	for c in comps {
		t := c.tok
		#partial switch t.kind {
		case .Comma:
			continue
		case .Delim:
			if t.text == "/" && !legacy && slash_at < 0 {
				slash_at = len(vals)
				continue
			}
		case .Number:
			append(&vals, Channel{clamp_channel(t.num), .Number})
			continue
		case .Percentage:
			append(&vals, Channel{clamp_channel(t.num), .Percent})
			continue
		case .Dimension:
			a, aerr := parse_angle(c, fn)
			if aerr != "" do return {}, 0, false, aerr
			append(&vals, Channel{f64(a), .Angle})
			continue
		case .Ident:
			if strings.equal_fold(t.text, "none") {
				append(&vals, Channel{0, .None})
				continue
			}
		}
		return {}, 0, false, fmt.tprintf("unexpected %s in '%s()'", css.token_string(t), fn)
	}
	n := len(vals)
	has_alpha := (legacy && n == 4) || (slash_at == 3 && n == 4)
	if n != 3 && !has_alpha do return {}, 0, false, fmt.tprintf("'%s()' takes three values and an optional alpha", fn)
	if slash_at >= 0 && slash_at != 3 do return {}, 0, false, fmt.tprintf("the alpha in '%s()' comes after the three values", fn)
	for k in 0 ..< 3 do ch[k] = vals[k]
	if has_alpha {
		a := vals[3]
		#partial switch a.kind {
		case .Number:  alpha = a.v
		case .Percent: alpha = a.v / 100
		case .None:    alpha, alpha_none = 0, true
		case:          return {}, 0, false, fmt.tprintf("invalid alpha in '%s()'", fn)
		}
	}
	return ch, clamp(alpha, 0, 1), alpha_none, ""
}

// A channel as a number, percentages scaled so 100% is `full`.
@(private)
num :: proc(c: Channel, full: f64, fn: string) -> (f64, string) {
	switch c.kind {
	case .Number:  return c.v, ""
	case .Percent: return c.v / 100 * full, ""
	case .None:    return 0, ""
	case .Angle:
	}
	return 0, fmt.tprintf("unexpected angle in '%s()'", fn)
}

// A hue in degrees: a number or an angle.
@(private)
hue :: proc(c: Channel, fn: string) -> (f64, string) {
	switch c.kind {
	case .Number, .Angle: return c.v, ""
	case .None:           return 0, ""
	case .Percent:
	}
	return 0, fmt.tprintf("a hue in '%s()' is a number or an angle", fn)
}

// How deep color functions nest: each level (a color-mix() in a
// color-mix(), an origin color's) recurses, so a stylesheet could otherwise
// run out of stack.
@(private)
COLOR_DEPTH_MAX :: 32

// A color function as an 8-bit sRGB color.
@(private)
parse_color_function :: proc(c: Component) -> (Value, string) {
	depth := 1
	for t in c.args {
		#partial switch t.kind {
		case .Function, .Open_Paren: depth += 1
		case .Close_Paren:           depth -= 1
		}
		if depth > COLOR_DEPTH_MAX do return nil, fmt.tprintf("'%s()' is nested too deeply (at most %d levels)", c.tok.text, COLOR_DEPTH_MAX)
	}
	col, err := color_function(c)
	if err != "" do return nil, err
	return to_color(exact_to_srgb(col), col.alpha), ""
}

// A color function in its own space. rgb(), hsl() and hwb() clamp their
// components to sRGB's range, lab() and friends their lightness, and a
// negative chroma is 0, as CSS does when it parses them.
@(private)
color_function :: proc(c: Component) -> (col: Exact_Color, err: string) {
	fn := strings.to_lower(c.tok.text, context.temp_allocator)
	comps: []Component
	serr: string
	relative := is_relative_color(c.args) && fn != "color-mix"
	if relative {
		comps, serr = relative_components(c, fn)
	} else {
		comps, serr = split_components(c.args)
	}
	if serr != "" do return {}, serr
	if fn == "color-mix" do return color_mix(comps)
	ch: [3]Channel
	alpha_none: bool
	if fn == "color" {
		if len(comps) == 0 || comps[0].tok.kind != .Ident do return {}, "'color()' starts with a color space"
		space, ok := color_space_named(comps[0].tok.text)
		if !ok do return {}, fmt.tprintf("unsupported color space '%s' in 'color()' (srgb, srgb-linear, display-p3, xyz, xyz-d50, xyz-d65)", comps[0].tok.text)
		col.space = space
		ch, col.alpha, alpha_none, err = read_channels(comps[1:], fn, false)
		if err != "" do return {}, err
		for k in 0 ..< 3 {
			col.v[k], err = num(ch[k], 1, fn)
			if err != "" do return {}, err
		}
	} else {
		ch, col.alpha, alpha_none, err = read_channels(comps, fn, fn == "rgb" || fn == "rgba" || fn == "hsl" || fn == "hsla")
		if err != "" do return {}, err
		switch fn {
		case "rgb", "rgba":
			col.space = .Srgb
			for k in 0 ..< 3 {
				v, e := num(ch[k], 255, fn)
				if e != "" do return {}, e
				col.v[k] = clamp(v / 255, 0, 1)
			}
		case "hsl", "hsla", "hwb":
			col.space = .Hsl if fn != "hwb" else .Hwb
			h, e1 := hue(ch[0], fn)
			x, e2 := num(ch[1], 100, fn)
			y, e3 := num(ch[2], 100, fn)
			if e := first_error(e1, e2, e3); e != "" do return {}, e
			col.v = {h, clamp(x / 100, 0, 1), clamp(y / 100, 0, 1)}
			if relative {
				col.v = {h, x / 100, y / 100}
				col.wide = true
			}
		case "lab", "lch", "oklab", "oklch":
			ok_space := fn == "oklab" || fn == "oklch"
			col.space = .Lab if fn == "lab" else .Lch if fn == "lch" else .Oklab if fn == "oklab" else .Oklch
			full: f64 = 1 if ok_space else 100
			l, e1 := num(ch[0], full, fn)
			x, e2 := num(ch[1], 0.4 if ok_space else 125 if fn == "lab" else 150, fn)
			y: f64
			e3: string
			if fn == "lab" || fn == "oklab" {
				y, e3 = num(ch[2], 0.4 if ok_space else 125, fn)
			} else {
				y, e3 = hue(ch[2], fn)
				x = max(x, 0)
			}
			if e := first_error(e1, e2, e3); e != "" do return {}, e
			col.v = {clamp(l, 0, full), x, y}
		case:
			return {}, fmt.tprintf("unsupported color function '%s()'", c.tok.text)
		}
	}
	for k in 0 ..< 3 do if ch[k].kind == .None do col.missing += {k}
	if alpha_none do col.missing += {3}
	if h := hue_index(col.space); h >= 0 {
		col.v[h] = math.mod(col.v[h], 360)
		if col.v[h] < 0 do col.v[h] += 360
	}
	return col, ""
}

// The color space color() names.
@(private)
color_space_named :: proc(name: string) -> (Color_Space, bool) {
	switch strings.to_lower(name, context.temp_allocator) {
	case "srgb":           return .Srgb, true
	case "srgb-linear":    return .Srgb_Linear, true
	case "display-p3":     return .Display_P3, true
	case "xyz", "xyz-d65": return .Xyz_D65, true
	case "xyz-d50":        return .Xyz_D50, true
	}
	return {}, false
}

// Whether a color function's arguments `args` (or the tokens after its
// name, past its end too) start with `from`.
@(private)
is_relative_color :: proc(args: []css.Token) -> bool {
	for t in args {
		if t.kind == .Whitespace do continue
		return t.kind == .Ident && strings.equal_fold(t.text, "from")
	}
	return false
}

// The components of a relative color `fn(from <origin> ...)` as an
// absolute one's: the origin color converted to the function's space, its
// channels named (`r g b`, `h s l`, `h w b`, `l a b`, `l c h`, `x y z` in
// color(), and `alpha`; rgb() channels 0..255, hsl() and hwb() saturation,
// lightness, whiteness and blackness 0..100, as CSS Color 5 gives them) and
// replaced where the components use them, also inside calc(), min(), max()
// and clamp().
@(private)
relative_components :: proc(c: Component, fn: string) -> ([]Component, string) {
	comps, err := split_components(c.args, false)
	if err != "" do return nil, err
	for x in comps do if x.tok.kind == .Comma do return nil, fmt.tprintf("'%s(from ...)' takes space-separated components", fn)
	if len(comps) < 2 do return nil, fmt.tprintf("'%s(from ...)' needs an origin color", fn)
	origin, oerr := parse_exact_color(comps[1])
	if oerr != "" do return nil, oerr
	rest := comps[2:]
	space: Color_Space
	names: [3]string
	scale := [3]f64{1, 1, 1}
	switch fn {
	case "rgb", "rgba": space, names, scale = .Srgb, {"r", "g", "b"}, {255, 255, 255}
	case "hsl", "hsla": space, names, scale = .Hsl, {"h", "s", "l"}, {1, 100, 100}
	case "hwb":         space, names, scale = .Hwb, {"h", "w", "b"}, {1, 100, 100}
	case "lab":         space, names = .Lab, {"l", "a", "b"}
	case "lch":         space, names = .Lch, {"l", "c", "h"}
	case "oklab":       space, names = .Oklab, {"l", "a", "b"}
	case "oklch":       space, names = .Oklch, {"l", "c", "h"}
	case "color":
		if len(rest) == 0 || rest[0].tok.kind != .Ident do return nil, "'color()' starts with a color space"
		ok: bool
		space, ok = color_space_named(rest[0].tok.text)
		if !ok do return nil, fmt.tprintf("unsupported color space '%s' in 'color()' (srgb, srgb-linear, display-p3, xyz, xyz-d50, xyz-d65)", rest[0].tok.text)
		names = {"x", "y", "z"} if space == .Xyz_D65 || space == .Xyz_D50 else {"r", "g", "b"}
	case:
		return nil, fmt.tprintf("'%s()' has no relative form", fn)
	}
	o := convert_for_mix(origin, space, true)
	consts: [4]Calc_Const
	for k in 0 ..< 3 do consts[k] = {names[k], o.v[k] * scale[k]}
	consts[3] = {"alpha", 0 if 3 in o.missing else o.alpha}
	out := make([dynamic]Component, context.temp_allocator)
	if fn == "color" {
		append(&out, rest[0])
		rest = rest[1:]
	}
	for x in rest {
		t := x.tok
		switch {
		case t.kind == .Ident:
			for k in consts do if strings.equal_fold(t.text, k.name) {
				t.kind, t.num, t.text, t.unit = .Number, k.value, "", ""
				break
			}
		case t.kind == .Function && is_calc_function(t.text):
			folded, ferr := fold_calc_tokens(c.args[x.at:x.at + len(x.args) + 2], consts[:])
			if ferr != "" do return nil, ferr
			if len(folded) != 1 || folded[0].unit == CALC_UNIT do return nil, fmt.tprintf("a component of '%s()' is a number, a percentage or an angle, not %s()", fn, t.text)
			t = folded[0]
		}
		append(&out, Component{tok = t, at = x.at})
	}
	// Without an alpha, the origin's (`alpha`).
	have_alpha := false
	for x in out do have_alpha ||= x.tok.kind == .Delim && x.tok.text == "/"
	if !have_alpha {
		append(&out, Component{tok = css.Token{kind = .Delim, text = "/"}}, Component{tok = css.Token{kind = .Number, num = consts[3].value}})
	}
	return out[:], ""
}

// A color for color-mix(): a color function as it is, a hex or named color
// as sRGB.
@(private)
parse_exact_color :: proc(c: Component) -> (Exact_Color, string) {
	if c.tok.kind == .Function do return color_function(c)
	v, err := parse_color(c)
	if err != "" do return {}, err
	col, ok := v.(Color)
	if !ok {
		bound: bool
		col, bound = bound_current()
		if !bound do return {}, "currentcolor is not bound here"
	}
	return {v = {f64(col[0]) / 255, f64(col[1]) / 255, f64(col[2]) / 255}, alpha = f64(col[3]) / 255, space = .Srgb}, ""
}

@(private)
first_error :: proc(errs: ..string) -> string {
	for e in errs do if e != "" do return e
	return ""
}

// `color-mix(in <space> [<hue-method> hue], <color> [<p>], <color> [<p>])`,
// as CSS Color 4 §12 and CSS Color 5 interpolate: in the space, a component
// missing in one color taking the other's, premultiplied by alpha.
@(private)
color_mix :: proc(comps: []Component) -> (Exact_Color, string) {
	items, err := comma_items(comps, "color-mix")
	if err != "" do return {}, err
	if len(items) != 3 do return {}, "'color-mix()' takes 'in <space>' and two colors"
	head := items[0]
	if len(head) < 2 || head[0].tok.kind != .Ident || head[0].tok.text != "in" || head[1].tok.kind != .Ident do return {}, "'color-mix()' starts with 'in <color space>'"
	space: Color_Space
	switch strings.to_lower(head[1].tok.text, context.temp_allocator) {
	case "srgb":           space = .Srgb
	case "srgb-linear":    space = .Srgb_Linear
	case "display-p3":     space = .Display_P3
	case "xyz", "xyz-d65": space = .Xyz_D65
	case "xyz-d50":        space = .Xyz_D50
	case "lab":            space = .Lab
	case "lch":            space = .Lch
	case "oklab":          space = .Oklab
	case "oklch":          space = .Oklch
	case "hsl":            space = .Hsl
	case "hwb":            space = .Hwb
	case:                  return {}, fmt.tprintf("unsupported color space '%s' in 'color-mix()'", head[1].tok.text)
	}
	h := hue_index(space)
	method := "shorter"
	if len(head) == 4 && head[3].tok.kind == .Ident && head[3].tok.text == "hue" && head[2].tok.kind == .Ident {
		method = head[2].tok.text
		switch method {
		case "shorter", "longer", "increasing", "decreasing":
		case: return {}, fmt.tprintf("invalid hue method '%s' in 'color-mix()'", method)
		}
		if h < 0 do return {}, fmt.tprintf("'%s hue' in 'color-mix()' needs a polar color space (hsl, hwb, lch, oklch), not '%s'", method, head[1].tok.text)
	} else if len(head) != 2 {
		return {}, "'color-mix()' starts with 'in <color space> [<method> hue]'"
	}
	cols: [2]Exact_Color
	pct: [2]f64
	given: [2]bool
	for k in 0 ..< 2 {
		item := items[k + 1]
		have_color := false
		for p in item {
			if p.tok.kind == .Percentage && !given[k] {
				pct[k], given[k] = p.tok.num, true
				continue
			}
			if have_color do return {}, "'color-mix()' takes a color and an optional percentage per side"
			col, cerr := parse_exact_color(p)
			if cerr != "" do return {}, cerr
			cols[k], have_color = col, true
		}
		if !have_color do return {}, "'color-mix()' needs two colors"
	}
	switch {
	case !given[0] && !given[1]: pct = {50, 50}
	case !given[0]:              pct[0] = 100 - pct[1]
	case !given[1]:              pct[1] = 100 - pct[0]
	}
	if pct[0] < 0 || pct[1] < 0 || pct[0] > 100 || pct[1] > 100 do return {}, "percentages in 'color-mix()' are between 0% and 100%"
	sum := pct[0] + pct[1]
	if sum == 0 do return {}, "the percentages in 'color-mix()' add up to 0%"
	t := pct[1] / sum
	a, b := convert_for_mix(cols[0], space), convert_for_mix(cols[1], space)
	out := Exact_Color{space = space, missing = a.missing & b.missing}
	// A component missing in one color takes the other's.
	for k in 0 ..< 3 {
		if k in a.missing do a.v[k] = b.v[k]
		if k in b.missing do b.v[k] = a.v[k]
	}
	if 3 in a.missing do a.alpha = b.alpha
	if 3 in b.missing do b.alpha = a.alpha
	if h >= 0 && h not_in out.missing {
		h0, h1 := a.v[h], b.v[h]
		d := h1 - h0
		switch method {
		case "shorter":
			if d > 180 do h0 += 360
			else if d < -180 do h1 += 360
		case "longer":
			if d > 0 && d < 180 do h0 += 360
			else if d > -180 && d <= 0 do h1 += 360
		case "increasing":
			if d < 0 do h1 += 360
		case "decreasing":
			if d > 0 do h0 += 360
		}
		a.v[h], b.v[h] = h0, h1
	}
	// Premultiplied, but for the hue; with no alpha on either side, as is.
	alpha := a.alpha * (1 - t) + b.alpha * t
	premultiply := 3 not_in out.missing
	for k in 0 ..< 3 {
		if k in out.missing do continue
		if k == h || !premultiply {
			out.v[k] = a.v[k] * (1 - t) + b.v[k] * t
		} else if alpha > 0 {
			out.v[k] = (a.v[k] * a.alpha * (1 - t) + b.v[k] * b.alpha * t) / alpha
		}
	}
	if h >= 0 do out.v[h] = math.mod(out.v[h], 360)
	out.alpha = alpha * min(sum, 100) / 100
	return out, ""
}

// `c` in `space` for a mix: its missing components carried forward to the
// analogous ones there (CSS Color 4 §12.4), a powerless hue (a gray's,
// white's, black's or `transparent`'s) made missing so the mix takes the
// other color's instead of sweeping around the wheel.
@(private)
convert_for_mix :: proc(c: Exact_Color, space: Color_Space, wide := false) -> Exact_Color {
	out := Exact_Color{v = c.v, alpha = c.alpha, space = space, missing = c.missing, wide = wide || c.wide}
	if c.space != space {
		out.v = srgb_to_space(exact_to_srgb(c), space, wide)
		out.missing = c.missing & {3}
		analogs := ANALOGS
		for k in 0 ..< 3 do if k in c.missing && analogs[c.space][k] != .None {
			for j in 0 ..< 3 do if analogs[space][j] == analogs[c.space][k] do out.missing += {j}
		}
	}
	if h := hue_index(space); h >= 0 && hue_powerless(out.v, space) {
		out.missing += {h}
		if h == 2 do out.v[1] = 0 // lch, oklch: no chroma either
	}
	for k in 0 ..< 3 do if k in out.missing do out.v[k] = 0
	return out
}

// Whether a color in a polar space has no hue: its chroma or saturation is
// zero to the precision of the conversions (CSS Color 4's ε for lch and
// oklch).
@(private)
hue_powerless :: proc(v: [3]f64, space: Color_Space) -> bool {
	#partial switch space {
	case .Lch:   return v[1] <= ACHROMATIC_LCH
	case .Oklch: return v[1] <= ACHROMATIC_OKLCH
	case .Hsl:   return v[1] <= ACHROMATIC_RGB
	case .Hwb:   return v[1] + v[2] >= 1 - ACHROMATIC_RGB
	}
	return false
}

// A color as gamma-encoded sRGB, unclipped (missing components as 0).
@(private)
exact_to_srgb :: proc(c: Exact_Color) -> (rgb: [3]f64) {
	v := c.v
	switch c.space {
	case .Srgb:        rgb = v
	case .Srgb_Linear: rgb = gamma(v)
	case .Display_P3:  rgb = gamma(xyz_to_linear(mat3(P3_TO_XYZ, linear(v))))
	case .Xyz_D65:     rgb = gamma(xyz_to_linear(v))
	case .Xyz_D50:     rgb = gamma(xyz_to_linear(d50_to_d65(v)))
	case .Lab:         rgb = gamma(xyz_to_linear(d50_to_d65(lab_to_xyz_d50(v))))
	case .Lch:         rgb = gamma(xyz_to_linear(d50_to_d65(lab_to_xyz_d50(from_polar(v)))))
	case .Oklab:       rgb = gamma(oklab_to_linear(v))
	case .Oklch:       rgb = gamma(oklab_to_linear(from_polar(v)))
	case .Hsl:         rgb = hsl_to_rgb(v[0], v[1], v[2], c.wide)
	case .Hwb:         rgb = hwb_to_rgb(v[0], v[1], v[2], c.wide)
	}
	return
}

// Gamma-encoded sRGB in `space`; hsl and hwb hold only sRGB's gamut, so the
// color is clipped to it first.
@(private)
srgb_to_space :: proc(rgb: [3]f64, space: Color_Space, wide := false) -> (v: [3]f64) {
	switch space {
	case .Srgb:        v = rgb
	case .Srgb_Linear: v = linear(rgb)
	case .Display_P3:  v = gamma(xyz_to_p3(linear_to_xyz(linear(rgb))))
	case .Xyz_D65:     v = linear_to_xyz(linear(rgb))
	case .Xyz_D50:     v = d65_to_d50(linear_to_xyz(linear(rgb)))
	case .Lab:         v = xyz_d50_to_lab(d65_to_d50(linear_to_xyz(linear(rgb))))
	case .Lch:         v = to_polar(xyz_d50_to_lab(d65_to_d50(linear_to_xyz(linear(rgb)))))
	case .Oklab:       v = linear_to_oklab(linear(rgb))
	case .Oklch:       v = to_polar(linear_to_oklab(linear(rgb)))
	case .Hsl, .Hwb:
		c := rgb
		if !wide do for &x in c do x = clamp(x, 0, 1)
		v = rgb_to_hsl(c) if space == .Hsl else rgb_to_hwb(c)
	}
	return
}

// --- Conversions (CSS Color 4 sample code) ---

@(private)
M3 :: [3][3]f64

@(private)
mat3 :: proc(m: M3, v: [3]f64) -> [3]f64 {
	return {m[0][0] * v[0] + m[0][1] * v[1] + m[0][2] * v[2], m[1][0] * v[0] + m[1][1] * v[1] + m[1][2] * v[2], m[2][0] * v[0] + m[2][1] * v[1] + m[2][2] * v[2]}
}

@(private)
LINEAR_TO_XYZ :: M3{{0.41239079926595934, 0.357584339383878, 0.1804807884018343}, {0.21263900587151027, 0.715168678767756, 0.07219231536073371}, {0.01933081871559182, 0.11919477979462598, 0.9505321522496607}}
@(private)
XYZ_TO_LINEAR :: M3{{3.2409699419045226, -1.537383177570094, -0.4986107602930034}, {-0.9692436362808796, 1.8759675015077202, 0.04155505740717559}, {0.05563007969699366, -0.20397695888897652, 1.0569715142428786}}
@(private)
D50_TO_D65 :: M3{{0.955473421488075, -0.02309845494876471, 0.06325924320057072}, {-0.0283697093338637, 1.0099953980813041, 0.021041441191917323}, {0.012314014864481998, -0.020507649298898964, 1.330365926242124}}
@(private)
D65_TO_D50 :: M3{{1.0479297925449969, 0.022946870601609652, -0.05019226628920524}, {0.02962780877005599, 0.9904344267538799, -0.017073799063418826}, {-0.009243040646204504, 0.015055191490298152, 0.7518742814281371}}
@(private)
P3_TO_XYZ :: M3{{0.4865709486482162, 0.26566769316909306, 0.1982172852343625}, {0.2289745640697488, 0.6917385218365064, 0.079286914093745}, {0, 0.04511338185890264, 1.043944368900976}}
@(private)
XYZ_TO_P3 :: M3{{2.493496911941425, -0.9313836179191238, -0.40271078445071684}, {-0.8294889695615747, 1.762664060318346, 0.023624685841943584}, {0.03584583024378436, -0.07617238926804178, 0.9568845240076872}}
@(private)
OKLAB_TO_LMS :: M3{{1, 0.3963377773761749, 0.2158037573099136}, {1, -0.1055613458156586, -0.0638541728258133}, {1, -0.0894841775298119, -1.2914855480194092}}
@(private)
LMS_TO_XYZ :: M3{{1.2268798758459243, -0.5578149944602171, 0.2813910456659647}, {-0.0405757452148008, 1.1122868032803170, -0.0717110580655164}, {-0.0763729366746601, -0.4214933324022432, 1.5869240198367816}}
@(private)
XYZ_TO_LMS :: M3{{0.8190224379967030, 0.3619062600528904, -0.1288737815209879}, {0.0329836539323885, 0.9292868615863434, 0.0361446663506424}, {0.0481771893596242, 0.2642395317527308, 0.6335478284694309}}
@(private)
LMS_TO_OKLAB :: M3{{0.2104542683093140, 0.7936177747023054, -0.0040720430116193}, {1.9779985324311684, -2.4285922420485799, 0.4505937096174110}, {0.0259040424655478, 0.7827717124575296, -0.8086757660831525}}
@(private)
D50_WHITE :: [3]f64{0.3457 / 0.3585, 1, (1 - 0.3457 - 0.3585) / 0.3585}

@(private)
linear :: proc(c: [3]f64) -> (out: [3]f64) {
	for v, k in c {
		a := abs(v)
		out[k] = math.sign(v) * (a / 12.92 if a <= 0.04045 else math.pow((a + 0.055) / 1.055, 2.4))
	}
	return
}

@(private)
gamma :: proc(c: [3]f64) -> (out: [3]f64) {
	for v, k in c {
		a := abs(v)
		out[k] = math.sign(v) * (12.92 * a if a <= 0.0031308 else 1.055 * math.pow(a, 1 / 2.4) - 0.055)
	}
	return
}

@(private) linear_to_xyz :: proc(v: [3]f64) -> [3]f64 {return mat3(LINEAR_TO_XYZ, v)}
@(private) xyz_to_linear :: proc(v: [3]f64) -> [3]f64 {return mat3(XYZ_TO_LINEAR, v)}
@(private) d50_to_d65 :: proc(v: [3]f64) -> [3]f64 {return mat3(D50_TO_D65, v)}
@(private) d65_to_d50 :: proc(v: [3]f64) -> [3]f64 {return mat3(D65_TO_D50, v)}

@(private) xyz_to_p3 :: proc(v: [3]f64) -> [3]f64 {return mat3(XYZ_TO_P3, v)}

// The chroma at or below which a hue is powerless (CSS Color 4's ε): above
// what converting a gray leaves (1e-8 in oklch, 1e-13 in lch), below the
// chroma of the least colorful 8-bit non-gray (0.0015 in oklch, 0.2 in lch).
@(private)
ACHROMATIC_OKLCH :: 0.000004
@(private)
ACHROMATIC_LCH :: 0.0015
// The same for hsl and hwb: the spread of an sRGB color's channels (an
// 8-bit step is 0.004).
@(private)
ACHROMATIC_RGB :: 1e-5

@(private)
KAPPA :: 24389.0 / 27.0
@(private)
EPSILON :: 216.0 / 24389.0

@(private)
lab_to_xyz_d50 :: proc(lab: [3]f64) -> [3]f64 {
	f1 := (lab[0] + 16) / 116
	f0 := lab[1] / 500 + f1
	f2 := f1 - lab[2] / 200
	x := f0 * f0 * f0 if f0 * f0 * f0 > EPSILON else (116 * f0 - 16) / KAPPA
	y := math.pow((lab[0] + 16) / 116, 3) if lab[0] > KAPPA * EPSILON else lab[0] / KAPPA
	z := f2 * f2 * f2 if f2 * f2 * f2 > EPSILON else (116 * f2 - 16) / KAPPA
	return {x * D50_WHITE[0], y * D50_WHITE[1], z * D50_WHITE[2]}
}

@(private)
xyz_d50_to_lab :: proc(xyz: [3]f64) -> [3]f64 {
	f: [3]f64
	white := D50_WHITE
	for k in 0 ..< 3 {
		t := xyz[k] / white[k]
		f[k] = math.cbrt(t) if t > EPSILON else (KAPPA * t + 16) / 116
	}
	return {116 * f[1] - 16, 500 * (f[0] - f[1]), 200 * (f[1] - f[2])}
}

@(private)
oklab_to_linear :: proc(lab: [3]f64) -> [3]f64 {
	lms := mat3(OKLAB_TO_LMS, lab)
	for &v in lms do v = v * v * v
	return xyz_to_linear(mat3(LMS_TO_XYZ, lms))
}

@(private)
linear_to_oklab :: proc(rgb: [3]f64) -> [3]f64 {
	lms := mat3(XYZ_TO_LMS, linear_to_xyz(rgb))
	for &v in lms do v = math.cbrt(v)
	return mat3(LMS_TO_OKLAB, lms)
}

@(private)
polar_to_ab :: proc(c, h: f64) -> (f64, f64) {
	r := h * math.PI / 180
	return c * math.cos(r), c * math.sin(r)
}

@(private)
to_polar :: proc(v: [3]f64) -> [3]f64 {
	h := math.atan2(v[2], v[1]) * 180 / math.PI
	if h < 0 do h += 360
	return {v[0], math.sqrt(v[1] * v[1] + v[2] * v[2]), h}
}

@(private)
from_polar :: proc(v: [3]f64) -> [3]f64 {
	a, b := polar_to_ab(v[1], v[2])
	return {v[0], a, b}
}

@(private)
hsl_to_rgb :: proc(hue, sat, light: f64, wide := false) -> [3]f64 {
	h := math.mod(hue, 360)
	if h < 0 do h += 360
	f :: proc(n, h, s, l: f64) -> f64 {
		k := math.mod(n + h / 30, 12)
		a := s * min(l, 1 - l)
		return l - a * max(-1, min(k - 3, 9 - k, 1))
	}
	s, l := sat, light
	if !wide do s, l = clamp(sat, 0, 1), clamp(light, 0, 1)
	return {f(0, h, s, l), f(8, h, s, l), f(4, h, s, l)}
}

@(private)
hwb_to_rgb :: proc(h, white, black: f64, wide := false) -> [3]f64 {
	w, b := white, black
	if !wide do w, b = clamp(white, 0, 1), clamp(black, 0, 1)
	if w + b >= 1 {
		g := w / (w + b)
		return {g, g, g}
	}
	rgb := hsl_to_rgb(h, 1, 0.5)
	for &v in rgb do v = v * (1 - w - b) + w
	return rgb
}

@(private)
rgb_to_hsl :: proc(rgb: [3]f64) -> [3]f64 {
	hi, lo := max(rgb[0], rgb[1], rgb[2]), min(rgb[0], rgb[1], rgb[2])
	l := (hi + lo) / 2
	d := hi - lo
	h, s: f64
	if d > ACHROMATIC_RGB {
		s = 0 if l == 0 || l == 1 else (hi - l) / min(l, 1 - l)
		switch hi {
		case rgb[0]: h = (rgb[1] - rgb[2]) / d + (6 if rgb[1] < rgb[2] else 0)
		case rgb[1]: h = (rgb[2] - rgb[0]) / d + 2
		case:        h = (rgb[0] - rgb[1]) / d + 4
		}
		h *= 60
	}
	return {h, s, l}
}

@(private)
rgb_to_hwb :: proc(rgb: [3]f64) -> [3]f64 {
	hsl := rgb_to_hsl(rgb)
	return {hsl[0], min(rgb[0], rgb[1], rgb[2]), 1 - max(rgb[0], rgb[1], rgb[2])}
}

@(private)
to_color :: proc(rgb: [3]f64, alpha: f64) -> Color {
	c: Color
	to_u8 :: proc(v: f64) -> u8 {
		return u8(math.round(clamp(v, 0, 1) * 255)) if v == v else 0
	}
	for k in 0 ..< 3 do c[k] = to_u8(rgb[k])
	c[3] = to_u8(alpha)
	return c
}

@(private)
Named_Color :: struct {
	name:  string,
	color: Color,
}

@(private)
NAMED_COLORS := []Named_Color {
	{"transparent", {0, 0, 0, 0}},
	{"aliceblue", {240, 248, 255, 255}},
	{"antiquewhite", {250, 235, 215, 255}},
	{"aqua", {0, 255, 255, 255}},
	{"aquamarine", {127, 255, 212, 255}},
	{"azure", {240, 255, 255, 255}},
	{"beige", {245, 245, 220, 255}},
	{"bisque", {255, 228, 196, 255}},
	{"black", {0, 0, 0, 255}},
	{"blanchedalmond", {255, 235, 205, 255}},
	{"blue", {0, 0, 255, 255}},
	{"blueviolet", {138, 43, 226, 255}},
	{"brown", {165, 42, 42, 255}},
	{"burlywood", {222, 184, 135, 255}},
	{"cadetblue", {95, 158, 160, 255}},
	{"chartreuse", {127, 255, 0, 255}},
	{"chocolate", {210, 105, 30, 255}},
	{"coral", {255, 127, 80, 255}},
	{"cornflowerblue", {100, 149, 237, 255}},
	{"cornsilk", {255, 248, 220, 255}},
	{"crimson", {220, 20, 60, 255}},
	{"cyan", {0, 255, 255, 255}},
	{"darkblue", {0, 0, 139, 255}},
	{"darkcyan", {0, 139, 139, 255}},
	{"darkgoldenrod", {184, 134, 11, 255}},
	{"darkgray", {169, 169, 169, 255}},
	{"darkgreen", {0, 100, 0, 255}},
	{"darkgrey", {169, 169, 169, 255}},
	{"darkkhaki", {189, 183, 107, 255}},
	{"darkmagenta", {139, 0, 139, 255}},
	{"darkolivegreen", {85, 107, 47, 255}},
	{"darkorange", {255, 140, 0, 255}},
	{"darkorchid", {153, 50, 204, 255}},
	{"darkred", {139, 0, 0, 255}},
	{"darksalmon", {233, 150, 122, 255}},
	{"darkseagreen", {143, 188, 143, 255}},
	{"darkslateblue", {72, 61, 139, 255}},
	{"darkslategray", {47, 79, 79, 255}},
	{"darkslategrey", {47, 79, 79, 255}},
	{"darkturquoise", {0, 206, 209, 255}},
	{"darkviolet", {148, 0, 211, 255}},
	{"deeppink", {255, 20, 147, 255}},
	{"deepskyblue", {0, 191, 255, 255}},
	{"dimgray", {105, 105, 105, 255}},
	{"dimgrey", {105, 105, 105, 255}},
	{"dodgerblue", {30, 144, 255, 255}},
	{"firebrick", {178, 34, 34, 255}},
	{"floralwhite", {255, 250, 240, 255}},
	{"forestgreen", {34, 139, 34, 255}},
	{"fuchsia", {255, 0, 255, 255}},
	{"gainsboro", {220, 220, 220, 255}},
	{"ghostwhite", {248, 248, 255, 255}},
	{"gold", {255, 215, 0, 255}},
	{"goldenrod", {218, 165, 32, 255}},
	{"gray", {128, 128, 128, 255}},
	{"green", {0, 128, 0, 255}},
	{"greenyellow", {173, 255, 47, 255}},
	{"grey", {128, 128, 128, 255}},
	{"honeydew", {240, 255, 240, 255}},
	{"hotpink", {255, 105, 180, 255}},
	{"indianred", {205, 92, 92, 255}},
	{"indigo", {75, 0, 130, 255}},
	{"ivory", {255, 255, 240, 255}},
	{"khaki", {240, 230, 140, 255}},
	{"lavender", {230, 230, 250, 255}},
	{"lavenderblush", {255, 240, 245, 255}},
	{"lawngreen", {124, 252, 0, 255}},
	{"lemonchiffon", {255, 250, 205, 255}},
	{"lightblue", {173, 216, 230, 255}},
	{"lightcoral", {240, 128, 128, 255}},
	{"lightcyan", {224, 255, 255, 255}},
	{"lightgoldenrodyellow", {250, 250, 210, 255}},
	{"lightgray", {211, 211, 211, 255}},
	{"lightgreen", {144, 238, 144, 255}},
	{"lightgrey", {211, 211, 211, 255}},
	{"lightpink", {255, 182, 193, 255}},
	{"lightsalmon", {255, 160, 122, 255}},
	{"lightseagreen", {32, 178, 170, 255}},
	{"lightskyblue", {135, 206, 250, 255}},
	{"lightslategray", {119, 136, 153, 255}},
	{"lightslategrey", {119, 136, 153, 255}},
	{"lightsteelblue", {176, 196, 222, 255}},
	{"lightyellow", {255, 255, 224, 255}},
	{"lime", {0, 255, 0, 255}},
	{"limegreen", {50, 205, 50, 255}},
	{"linen", {250, 240, 230, 255}},
	{"magenta", {255, 0, 255, 255}},
	{"maroon", {128, 0, 0, 255}},
	{"mediumaquamarine", {102, 205, 170, 255}},
	{"mediumblue", {0, 0, 205, 255}},
	{"mediumorchid", {186, 85, 211, 255}},
	{"mediumpurple", {147, 112, 219, 255}},
	{"mediumseagreen", {60, 179, 113, 255}},
	{"mediumslateblue", {123, 104, 238, 255}},
	{"mediumspringgreen", {0, 250, 154, 255}},
	{"mediumturquoise", {72, 209, 204, 255}},
	{"mediumvioletred", {199, 21, 133, 255}},
	{"midnightblue", {25, 25, 112, 255}},
	{"mintcream", {245, 255, 250, 255}},
	{"mistyrose", {255, 228, 225, 255}},
	{"moccasin", {255, 228, 181, 255}},
	{"navajowhite", {255, 222, 173, 255}},
	{"navy", {0, 0, 128, 255}},
	{"oldlace", {253, 245, 230, 255}},
	{"olive", {128, 128, 0, 255}},
	{"olivedrab", {107, 142, 35, 255}},
	{"orange", {255, 165, 0, 255}},
	{"orangered", {255, 69, 0, 255}},
	{"orchid", {218, 112, 214, 255}},
	{"palegoldenrod", {238, 232, 170, 255}},
	{"palegreen", {152, 251, 152, 255}},
	{"paleturquoise", {175, 238, 238, 255}},
	{"palevioletred", {219, 112, 147, 255}},
	{"papayawhip", {255, 239, 213, 255}},
	{"peachpuff", {255, 218, 185, 255}},
	{"peru", {205, 133, 63, 255}},
	{"pink", {255, 192, 203, 255}},
	{"plum", {221, 160, 221, 255}},
	{"powderblue", {176, 224, 230, 255}},
	{"purple", {128, 0, 128, 255}},
	{"rebeccapurple", {102, 51, 153, 255}},
	{"red", {255, 0, 0, 255}},
	{"rosybrown", {188, 143, 143, 255}},
	{"royalblue", {65, 105, 225, 255}},
	{"saddlebrown", {139, 69, 19, 255}},
	{"salmon", {250, 128, 114, 255}},
	{"sandybrown", {244, 164, 96, 255}},
	{"seagreen", {46, 139, 87, 255}},
	{"seashell", {255, 245, 238, 255}},
	{"sienna", {160, 82, 45, 255}},
	{"silver", {192, 192, 192, 255}},
	{"skyblue", {135, 206, 235, 255}},
	{"slateblue", {106, 90, 205, 255}},
	{"slategray", {112, 128, 144, 255}},
	{"slategrey", {112, 128, 144, 255}},
	{"snow", {255, 250, 250, 255}},
	{"springgreen", {0, 255, 127, 255}},
	{"steelblue", {70, 130, 180, 255}},
	{"tan", {210, 180, 140, 255}},
	{"teal", {0, 128, 128, 255}},
	{"thistle", {216, 191, 216, 255}},
	{"tomato", {255, 99, 71, 255}},
	{"turquoise", {64, 224, 208, 255}},
	{"violet", {238, 130, 238, 255}},
	{"wheat", {245, 222, 179, 255}},
	{"white", {255, 255, 255, 255}},
	{"whitesmoke", {245, 245, 245, 255}},
	{"yellow", {255, 255, 0, 255}},
	{"yellowgreen", {154, 205, 50, 255}},
}

@(private)
has_currentcolor :: proc(toks: []css.Token) -> bool {
	for t in toks do if t.kind == .Ident && strings.equal_fold(t.text, "currentcolor") do return true
	return false
}

// `toks` as CSS text.
@(private)
tokens_css :: proc(toks: []css.Token, b: ^strings.Builder) {
	for t in toks {
		#partial switch t.kind {
		case .Whitespace:  strings.write_byte(b, ' ')
		case .Ident:       strings.write_string(b, t.text)
		case .Function:    fmt.sbprintf(b, "%s(", t.text)
		case .Close_Paren: strings.write_byte(b, ')')
		case .Open_Paren:  strings.write_byte(b, '(')
		case .Number:      fmt.sbprintf(b, "%v", t.num)
		case .Percentage:  fmt.sbprintf(b, "%v%%", t.num)
		case .Dimension:   fmt.sbprintf(b, "%v%s", t.num, t.unit)
		case .Hash:        fmt.sbprintf(b, "#%s", t.text)
		case .Comma:       strings.write_byte(b, ',')
		case .Delim:       strings.write_string(b, t.text)
		}
	}
}

// A color function that reads currentcolor, checked (against black) and kept
// as text for the compute stage (`eval_deferred_color`).
@(private)
defer_color :: proc(c: Component) -> (^Deferred_Color, string) {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "%s(", c.tok.text)
	tokens_css(c.args, &b)
	strings.write_byte(&b, ')')
	src := strings.to_string(b)
	if len(src) > 255 do return nil, "a color function with currentcolor takes at most 255 characters"
	if probe := eval_deferred_text(parsing_ui(), src, {0, 0, 0, 255}); probe.err != "" do return nil, probe.err
	d := new(Deferred_Color, context.temp_allocator)
	d.len = u8(len(src))
	copy(d.text[:], src)
	return d, "" // (the caller moves it into the values list)
}

@(private)
Color_Eval :: struct {
	color: Color,
	err:   string,
}

@(private)
eval_deferred_text :: proc(ui: ^UI, src: string, current: Color) -> Color_Eval {
	errs := make([dynamic]css.Error, context.temp_allocator)
	toks := css.tokenize(src, &errs, context.temp_allocator)
	if len(toks) < 2 do return {err = "empty color"}
	pc := Parse_Ctx{ui = ui, current = current, bound = true}
	context.user_ptr = &pc
	comps, serr := split_components(toks[:len(toks) - 1])
	if serr != "" do return {err = serr}
	if len(comps) != 1 do return {err = "a color function"}
	v, err := parse_color_function(comps[0])
	if err != "" do return {err = err}
	return {color = v.(Color)}
}

// The color of deferred color `d` where `currentcolor` is `current`.
@(private)
eval_deferred_color :: proc(ui: ^UI, d: ^Deferred_Color, current: Color) -> Color {
	r := eval_deferred_text(ui, string(d.text[:d.len]), current)
	return current if r.err != "" else r.color
}

@(private)
parse_color :: proc(c: Component, deferred := false) -> (Value, string) {
	t := c.tok
	#partial switch t.kind {
	case .Hash:
		hex := t.text
		digits: [8]u8
		if len(hex) != 3 && len(hex) != 4 && len(hex) != 6 && len(hex) != 8 {
			return nil, fmt.tprintf("invalid color '#%s' (expected 3, 4, 6 or 8 hex digits)", hex)
		}
		for ch, i in transmute([]u8)hex {
			switch ch {
			case '0' ..= '9': digits[i] = ch - '0'
			case 'a' ..= 'f': digits[i] = ch - 'a' + 10
			case 'A' ..= 'F': digits[i] = ch - 'A' + 10
			case:             return nil, fmt.tprintf("invalid color '#%s'", hex)
			}
		}
		col := Color{0, 0, 0, 255}
		switch len(hex) {
		case 3, 4:
			for i in 0 ..< len(hex) do col[i] = digits[i] * 17
		case 6, 8:
			for i in 0 ..< len(hex) / 2 do col[i] = digits[2 * i] * 16 + digits[2 * i + 1]
		}
		return col, ""
	case .Ident:
		if strings.equal_fold(t.text, "currentcolor") do return CURRENT_COLOR, ""
		for n in NAMED_COLORS do if len(n.name) == len(t.text) && strings.equal_fold(n.name, t.text) do return n.color, ""
		return nil, fmt.tprintf("unknown color '%s'", t.text)
	case .Function:
		if _, bound := bound_current(); !bound && is_color_function(t.text) && has_currentcolor(c.args) {
			if !deferred do return nil, fmt.tprintf("currentcolor inside '%s()' is not supported in this property (it is in color, border-color, background-color, outline-color, caret-color, accent-color, text-decoration-color and scrollbar-color)", t.text)
			d, derr := defer_color(c)
			if derr != "" do return nil, derr
			return d, ""
		}
		return parse_color_function(c)
	}
	return nil, fmt.tprintf("invalid color %s", css.token_string(t))
}

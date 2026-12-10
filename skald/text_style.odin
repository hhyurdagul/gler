package skald

import "core:fmt"
import "core:math"
import css "css"

// Parsing of the text properties that take several keywords: font-style
// (`oblique <angle>`), font-variant-numeric and text-decoration. Their
// painting is in decoration.odin and shape.odin.

@(private)
NUMERIC_OPTIONS := []Keyword_Option {
	{"lining-nums", u8(Numeric_Variant.Lining)},
	{"oldstyle-nums", u8(Numeric_Variant.Oldstyle)},
	{"proportional-nums", u8(Numeric_Variant.Proportional)},
	{"tabular-nums", u8(Numeric_Variant.Tabular)},
	{"diagonal-fractions", u8(Numeric_Variant.Diagonal_Fractions)},
	{"stacked-fractions", u8(Numeric_Variant.Stacked_Fractions)},
	{"ordinal", u8(Numeric_Variant.Ordinal)},
	{"slashed-zero", u8(Numeric_Variant.Slashed_Zero)},
}

// font-variant-numeric values that exclude each other.
@(private)
NUMERIC_GROUPS := [?]Numeric_Variants{{.Lining, .Oldstyle}, {.Proportional, .Tabular}, {.Diagonal_Fractions, .Stacked_Fractions}}

@(private)
DECORATION_LINE_OPTIONS := []Keyword_Option {
	{"underline", u8(Decoration_Line.Underline)},
	{"overline", u8(Decoration_Line.Overline)},
	{"line-through", u8(Decoration_Line.Line_Through)},
}

@(private)
DECORATION_STYLE_OPTIONS := []Keyword_Option {
	{"solid", u8(Decoration_Style.Solid)},
	{"double", u8(Decoration_Style.Double)},
	{"dotted", u8(Decoration_Style.Dotted)},
	{"dashed", u8(Decoration_Style.Dashed)},
	{"wavy", u8(Decoration_Style.Wavy)},
}

// The synthesized slant of `italic` and a bare `oblique` (CSS: 14deg).
DEFAULT_OBLIQUE :: 14

@(private)
keyword_in :: proc(options: []Keyword_Option, text: string) -> (u8, bool) {
	for o in options do if o.name == text do return o.value, true
	return 0, false
}

// `font: [style] [weight] [normal...] size[/line-height] family`; a system
// font keyword (caption, icon, menu, message-box, small-caption,
// status-bar) sets the initial font. It resets font-variant-numeric.
@(private)
parse_font :: proc(ui: ^UI, toks: []css.Token, comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	if len(comps) == 1 && comps[0].tok.kind == .Ident {
		switch comps[0].tok.text {
		case "caption", "icon", "menu", "message-box", "small-caption", "status-bar":
			for p in longhands_of("font") do append(out, Prop_Value{p, Global.Initial})
			return ""
		}
	}
	style: Value = Keyword(Font_Style.Normal)
	weight: Value = f32(400)
	have_style, have_weight := false, false
	k := 0
	prefix: for k < len(comps) {
		t := comps[k].tok
		#partial switch t.kind {
		case .Ident:
			switch t.text {
			case "normal":
			case "italic", "oblique":
				if have_style do return "two font styles in 'font'"
				have_style = true
				style = Keyword(Font_Style.Italic)
				if t.text == "oblique" {
					angle: f32 = DEFAULT_OBLIQUE
					if k + 1 < len(comps) && comps[k + 1].tok.kind == .Dimension {
						a, err := parse_angle(comps[k + 1], "font")
						if err != "" do return err
						angle = a
						k += 1
					}
					style = angle
				}
			case "bold":
				if have_weight do return "two font weights in 'font'"
				weight, have_weight = f32(700), true
			case "small-caps", "bolder", "lighter":
				return fmt.tprintf("'%s' is not supported in 'font'", t.text)
			case "ultra-condensed", "extra-condensed", "condensed", "semi-condensed", "semi-expanded", "expanded", "extra-expanded", "ultra-expanded":
				return fmt.tprintf("font stretch '%s' is not supported in 'font'", t.text)
			case:
				break prefix
			}
		case .Number:
			// A weight (a size would have a unit).
			if k + 1 >= len(comps) || t.num < 1 || t.num > 1000 do break prefix
			if have_weight do return "two font weights in 'font'"
			weight, have_weight = f32(t.num), true
		case:
			break prefix
		}
		k += 1
	}
	if k >= len(comps) do return "'font' needs a size and a family"
	size, err := parse_length(comps[k], "font", {.Percent})
	if err != "" do return err
	k += 1
	line_height: Value = NORMAL
	if k < len(comps) && comps[k].tok.kind == .Delim && comps[k].tok.text == "/" {
		if k + 1 >= len(comps) do return "'font' needs a line height after '/'"
		c := comps[k + 1]
		switch {
		case c.tok.kind == .Ident && c.tok.text == "normal": line_height = NORMAL
		case c.tok.kind == .Number:
			line_height, err = parse_number(c, "font", 0, max(f32))
		case:
			line_height, err = parse_length(c, "font", {.Percent})
		}
		if err != "" do return err
		k += 2
	}
	if k >= len(comps) do return "'font' needs a family after the size"
	// The family: the tokens from that component on.
	start := len(toks)
	for t, j in toks do if t.pos == comps[k].tok.pos {
		start = j
		break
	}
	if err = parse_font_family(ui, toks[start:], out); err != "" do return err
	append(out, Prop_Value{.Font_Style, style}, Prop_Value{.Font_Weight, weight}, Prop_Value{.Font_Size, size},
		Prop_Value{.Line_Height, line_height}, Prop_Value{.Font_Variant_Numeric, NORMAL})
	return ""
}

// `normal | italic | oblique [<angle>]`: a Keyword for the first two, the
// angle (degrees, f32) for oblique.
@(private)
parse_font_style :: proc(comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	EXPECTED :: "(expected normal, italic or oblique [angle])"
	if len(comps) == 0 || comps[0].tok.kind != .Ident do return "invalid value for 'font-style' " + EXPECTED
	switch comps[0].tok.text {
	case "normal", "italic":
		if len(comps) != 1 do return "'font-style' takes an angle only after oblique"
		append(out, Prop_Value{.Font_Style, Keyword(Font_Style.Normal if comps[0].tok.text == "normal" else Font_Style.Italic)})
		return ""
	case "oblique":
		angle: f32 = DEFAULT_OBLIQUE
		if len(comps) > 2 do return "'font-style: oblique' takes one angle"
		if len(comps) == 2 {
			err: string
			angle, err = parse_angle(comps[1], "font-style")
			if err != "" do return err
			if angle < -90 || angle > 90 do return "the angle in 'font-style: oblique' must be between -90deg and 90deg"
		}
		append(out, Prop_Value{.Font_Style, angle})
		return ""
	}
	return fmt.tprintf("invalid value '%s' for 'font-style' %s", comps[0].tok.text, EXPECTED)
}

// An angle in degrees (deg, grad, rad, turn; a bare 0).
@(private)
parse_angle :: proc(c: Component, name: string) -> (f32, string) {
	t := c.tok
	#partial switch t.kind {
	case .Number:
		if t.num == 0 do return 0, ""
	case .Dimension:
		switch t.unit {
		case "deg":  return f32(t.num), ""
		case "grad": return f32(t.num * 0.9), ""
		case "rad":  return f32(t.num * 180 / math.PI), ""
		case "turn": return f32(t.num * 360), ""
		}
	}
	return 0, fmt.tprintf("invalid angle %s in '%s' (use deg, rad, grad or turn)", css.token_string(t), name)
}

// `normal`, or values from different groups (tabular-nums slashed-zero).
@(private)
parse_font_variant_numeric :: proc(comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	name :: "font-variant-numeric"
	set: Numeric_Variants
	if len(comps) == 1 && comps[0].tok.kind == .Ident && comps[0].tok.text == "normal" {
		append(out, Prop_Value{.Font_Variant_Numeric, Keyword(0)})
		return ""
	}
	for c in comps {
		v, err := parse_keyword(c, name, NUMERIC_OPTIONS)
		if err != "" do return err
		f := Numeric_Variant(v.(Keyword))
		for g in NUMERIC_GROUPS {
			if f in g && card(set & g) > 0 do return fmt.tprintf("'%s' conflicts with another value in '%s'", c.tok.text, name)
		}
		if f in set do return fmt.tprintf("'%s' is repeated in '%s'", c.tok.text, name)
		set += {f}
	}
	append(out, Prop_Value{.Font_Variant_Numeric, Keyword(transmute(u8)set)})
	return ""
}

@(private)
parse_decoration_line :: proc(comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	lines: Decoration_Lines
	none := false
	for c in comps {
		if err := add_decoration_line(c, &lines, &none, "text-decoration-line"); err != "" do return err
	}
	append(out, Prop_Value{.Text_Decoration_Line, Keyword(transmute(u8)lines)})
	return ""
}

// One of `none | underline || overline || line-through` into `lines`.
@(private)
add_decoration_line :: proc(c: Component, lines: ^Decoration_Lines, none: ^bool, name: string) -> string {
	if c.tok.kind == .Ident {
		if c.tok.text == "none" {
			if none^ || lines^ != {} do return fmt.tprintf("'none' cannot be combined with other lines in '%s'", name)
			none^ = true
			return ""
		}
		if v, ok := keyword_in(DECORATION_LINE_OPTIONS, c.tok.text); ok {
			l := Decoration_Line(v)
			if none^ || l in lines^ do return fmt.tprintf("'%s' is repeated or combined with none in '%s'", c.tok.text, name)
			lines^ += {l}
			return ""
		}
		if c.tok.text == "blink" do return "'blink' is not supported (browsers do not blink either)"
	}
	return fmt.tprintf("invalid value %s for '%s' (expected none, underline, overline or line-through)", css.token_string(c.tok), name)
}

// `auto | from-font | <length> | <percentage>` (of 1em). `auto` is an Auto
// length of 0, `from-font` one of 1.
@(private)
parse_thickness :: proc(c: Component, name: string) -> (Value, string) {
	if c.tok.kind == .Ident && c.tok.text == "auto" do return Length{}, ""
	if c.tok.kind == .Ident && c.tok.text == "from-font" do return Length{1, .Auto}, ""
	if c.tok.kind == .Percentage {
		if c.tok.num < 0 do return nil, fmt.tprintf("negative value in '%s'", name)
		return Length{f32(c.tok.num) / 100, .Em}, ""
	}
	l, err := parse_length(c, name, {})
	return l, err
}

// The shorthand: lines, style, color and thickness in any order; the ones
// left out take their initial values.
@(private)
parse_text_decoration :: proc(comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	name :: "text-decoration"
	lines: Decoration_Lines
	none := false
	style: Value = Keyword(Decoration_Style.Solid)
	color: Value = CURRENT_COLOR
	thickness: Value = Length{}
	have_style, have_color, have_thickness := false, false, false
	for c in comps {
		t := c.tok
		is_thickness := t.kind == .Dimension || t.kind == .Number || t.kind == .Percentage || (t.kind == .Ident && (t.text == "auto" || t.text == "from-font"))
		if t.kind == .Ident && !is_thickness {
			if _, ok := keyword_in(DECORATION_LINE_OPTIONS, t.text); ok || t.text == "none" || t.text == "blink" {
				if err := add_decoration_line(c, &lines, &none, name); err != "" do return err
				continue
			}
			if v, ok := keyword_in(DECORATION_STYLE_OPTIONS, t.text); ok && !have_style {
				style, have_style = Keyword(v), true
				continue
			}
		}
		if is_thickness && !have_thickness {
			v, err := parse_thickness(c, name)
			if err != "" do return err
			thickness, have_thickness = v, true
			continue
		}
		if !is_thickness && !have_color {
			if v, err := parse_color(c); err == "" {
				color, have_color = v, true
				continue
			}
		}
		return fmt.tprintf("invalid value %s for '%s' (expected lines, a style, a color and a thickness)", css.token_string(t), name)
	}
	append(out,
		Prop_Value{.Text_Decoration_Line, Keyword(transmute(u8)lines)},
		Prop_Value{.Text_Decoration_Style, style},
		Prop_Value{.Text_Decoration_Color, color},
		Prop_Value{.Text_Decoration_Thickness, thickness},
	)
	return ""
}

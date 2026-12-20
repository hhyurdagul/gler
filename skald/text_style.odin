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

// The synthesized slant of `italic` and a bare `oblique` (CSS: 14deg).
@(private)
DEFAULT_OBLIQUE :: 14

@(private)
keyword_in :: proc(options: []Keyword_Option, text: string) -> (u8, bool) {
	for o in options do if o.name == text do return o.value, true
	return 0, false
}

// `font: [style] [variant] [weight] [stretch] size[/line-height] family`
// (variant: normal or small-caps); a system font keyword (caption, icon,
// menu, message-box, small-caption, status-bar) sets the initial font. It
// resets the font-variant longhands and font-stretch.
@(private)
parse_font :: proc(ui: ^UI, toks: []css.Token, comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	if len(comps) == 1 && comps[0].tok.kind == .Ident {
		switch comps[0].tok.text {
		case "caption", "icon", "menu", "message-box", "small-caption", "status-bar":
			for p in SHORTHAND_INFO[.Font].longhands do append(out, Prop_Value{p, Global.Initial})
			return ""
		}
	}
	style: Value = Keyword(Font_Style.Normal)
	weight: Value = f32(400)
	caps := Font_Caps.Normal
	stretch: f32 = 100
	have_style, have_weight, have_caps, have_stretch := false, false, false, false
	k := 0
	prefix: for k < len(comps) {
		t := comps[k].tok
		#partial switch t.kind {
		case .Ident:
			switch t.text {
			case "normal":
			case "italic", "oblique", "left", "right":
				if have_style do return "two font styles in 'font'"
				have_style = true
				style = Keyword(Font_Style.Italic)
				switch t.text {
				case "left":  style = Keyword(Font_Style.Left)
				case "right": style = Keyword(Font_Style.Right)
				}
				if t.text == "oblique" {
					angle: f32 = DEFAULT_OBLIQUE
					if k + 1 < len(comps) && comps[k + 1].tok.kind == .Dimension && is_angle_unit(comps[k + 1].tok.unit) {
						a, err := parse_angle(comps[k + 1], "font")
						if err != "" do return err
						if a < -90 || a > 90 do return "the angle in 'font: oblique' must be between -90deg and 90deg"
						angle = a
						k += 1
					}
					style = angle
				}
			case "bold":
				if have_weight do return "two font weights in 'font'"
				weight, have_weight = f32(700), true
			case "small-caps":
				if have_caps do return "two font variants in 'font'"
				caps, have_caps = .Small_Caps, true
			case "bolder", "lighter":
				return fmt.tprintf("'%s' is not supported in 'font'", t.text)
			case "ultra-condensed", "extra-condensed", "condensed", "semi-condensed", "semi-expanded", "expanded", "extra-expanded", "ultra-expanded":
				if have_stretch do return "two font stretches in 'font'"
				stretch, _ = parse_font_stretch(comps[k], "font")
				have_stretch = true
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
	if err = parse_font_family(ui, toks[comps[k].at:], out); err != "" do return err
	append(out, Prop_Value{.Font_Style, style}, Prop_Value{.Font_Weight, weight}, Prop_Value{.Font_Size, size},
		Prop_Value{.Line_Height, line_height}, Prop_Value{.Font_Variant_Numeric, NORMAL}, Prop_Value{.Font_Stretch, stretch},
		Prop_Value{.Font_Variant_Ligatures, NORMAL}, Prop_Value{.Font_Variant_Caps, Keyword(caps)},
		Prop_Value{.Font_Variant_East_Asian, NORMAL}, Prop_Value{.Font_Variant_Position, NORMAL},
		Prop_Value{.Font_Variation_Settings, Variation_Ref(0)}, Prop_Value{.Font_Optical_Sizing, Keyword(Font_Optical.Auto)})
	return ""
}

// `normal | italic | left | right | oblique [<angle>]`: a Keyword for all
// but oblique, the angle (degrees, f32) for oblique.
@(private)
parse_font_style :: proc(comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	EXPECTED :: "(expected normal, italic, left, right or oblique [angle])"
	if len(comps) == 0 || comps[0].tok.kind != .Ident do return "invalid value for 'font-style' " + EXPECTED
	switch comps[0].tok.text {
	case "normal", "italic", "left", "right":
		if len(comps) != 1 do return "'font-style' takes an angle only after oblique"
		keyword := Font_Style.Normal
		switch comps[0].tok.text {
		case "italic": keyword = .Italic
		case "left":   keyword = .Left
		case "right":  keyword = .Right
		}
		append(out, Prop_Value{.Font_Style, Keyword(keyword)})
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

@(private)
is_angle_unit :: proc(unit: string) -> bool {
	switch unit {
	case "deg", "grad", "rad", "turn": return true
	}
	return false
}

// `degrees` limited to ±MAX_LENGTH, as lengths are: sin and cos of an
// infinity are NaN.
@(private)
clamp_angle :: proc(degrees: f64) -> f32 {
	return f32(clamp(degrees, -MAX_LENGTH, MAX_LENGTH))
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
		case "deg":  return clamp_angle(t.num), ""
		case "grad": return clamp_angle(t.num * 0.9), ""
		case "rad":  return clamp_angle(t.num * 180 / math.PI), ""
		case "turn": return clamp_angle(t.num * 360), ""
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
		return Length{clamp_length(f32(c.tok.num) / 100), .Em}, ""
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
			if v, ok := keyword_in(PROP_INFO[.Text_Decoration_Style].options, t.text); ok && !have_style {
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
			if v, err := parse_color(c, true); err == "" {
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

// --- font-variant-*, font-feature-settings, font-stretch ---

Ligature :: enum u8 {
	No_Common,     // no-common-ligatures (liga, clig off)
	Discretionary, // discretionary-ligatures (dlig)
	Historical,    // historical-ligatures (hlig)
	No_Contextual, // no-contextual (calt off)
}
Ligatures :: bit_set[Ligature; u8]

Font_Caps :: enum u8 {
	Normal,
	Small_Caps,
	All_Small_Caps,
	Petite_Caps,
	All_Petite_Caps,
	Unicase,
	Titling_Caps,
}

Font_Position :: enum u8 {
	Normal,
	Sub,
	Super,
}

// font-variant-east-asian packed in a byte: the variant (bits 0-2: 0 none,
// jp78, jp83, jp90, jp04, simplified, traditional), the width (bits 3-4: 0
// none, full-width, proportional-width) and ruby (bit 5).
@(private)
EAST_ASIAN_VARIANTS := [?]string{"jp78", "jp83", "jp90", "jp04", "simplified", "traditional"}
@(private)
EAST_ASIAN_WIDTHS := [?]string{"full-width", "proportional-width"}

@(private)
CAPS_OPTIONS := []Keyword_Option {
	{"normal", u8(Font_Caps.Normal)},
	{"small-caps", u8(Font_Caps.Small_Caps)},
	{"all-small-caps", u8(Font_Caps.All_Small_Caps)},
	{"petite-caps", u8(Font_Caps.Petite_Caps)},
	{"all-petite-caps", u8(Font_Caps.All_Petite_Caps)},
	{"unicase", u8(Font_Caps.Unicase)},
	{"titling-caps", u8(Font_Caps.Titling_Caps)},
}

@(private)
STRETCH_OPTIONS := []struct {
	name:    string,
	percent: f32,
} {
	{"ultra-condensed", 50},
	{"extra-condensed", 62.5},
	{"condensed", 75},
	{"semi-condensed", 87.5},
	{"normal", 100},
	{"semi-expanded", 112.5},
	{"expanded", 125},
	{"extra-expanded", 150},
	{"ultra-expanded", 200},
}

// `normal` | a keyword | a percentage (50%-200%), as a percent.
@(private)
parse_font_stretch :: proc(c: Component, name: string) -> (f32, string) {
	if c.tok.kind == .Ident {
		for o in STRETCH_OPTIONS do if o.name == c.tok.text do return o.percent, ""
	} else if c.tok.kind == .Percentage && c.tok.num >= 0 && c.tok.num <= 1000 {
		return f32(c.tok.num), ""
	}
	return 0, fmt.tprintf("invalid value %s for '%s' (a stretch keyword or a percentage)", css.token_string(c.tok), name)
}

// The font-variant shorthand (normal, none, or values of its longhands in
// any order) and its ligatures, caps, east-asian and position longhands.
@(private)
parse_font_variant :: proc(name: string, comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	shorthand := name == "font-variant"
	ligatures: Ligatures
	caps := Font_Caps.Normal
	east: u8
	position := Font_Position.Normal
	numeric: Numeric_Variants
	have: bit_set[enum {Ligatures, Caps, East, Position, Numeric}]
	single := len(comps) == 1 && comps[0].tok.kind == .Ident
	if single && comps[0].tok.text == "normal" {
		// Every longhand back to normal.
	} else if single && comps[0].tok.text == "none" && (shorthand || name == "font-variant-ligatures") {
		ligatures = {.No_Common, .No_Contextual}
	} else {
		for c in comps {
			if c.tok.kind != .Ident do return fmt.tprintf("invalid value %s in '%s'", css.token_string(c.tok), name)
			t := c.tok.text
			lig: Maybe(Ligature)
			lig_on := true
			switch t {
			case "common-ligatures":         lig, lig_on = .No_Common, false
			case "no-common-ligatures":      lig = .No_Common
			case "discretionary-ligatures":  lig = .Discretionary
			case "no-discretionary-ligatures": lig, lig_on = .Discretionary, false
			case "historical-ligatures":     lig = .Historical
			case "no-historical-ligatures":  lig, lig_on = .Historical, false
			case "contextual":               lig, lig_on = .No_Contextual, false
			case "no-contextual":            lig = .No_Contextual
			}
			if l, ok := lig.?; ok && (shorthand || name == "font-variant-ligatures") {
				have += {.Ligatures}
				if lig_on do ligatures += {l}
				continue
			}
			if v, ok := keyword_in(CAPS_OPTIONS, t); ok && t != "normal" && (shorthand || name == "font-variant-caps") {
				if .Caps in have do return fmt.tprintf("two caps values in '%s'", name)
				caps, have = Font_Caps(v), have + {.Caps}
				continue
			}
			if (t == "sub" || t == "super") && (shorthand || name == "font-variant-position") {
				if .Position in have do return fmt.tprintf("two positions in '%s'", name)
				position, have = .Sub if t == "sub" else .Super, have + {.Position}
				continue
			}
			if shorthand || name == "font-variant-east-asian" {
				found := false
				for v, k in EAST_ASIAN_VARIANTS do if v == t {
					if east & 7 != 0 do return fmt.tprintf("two east asian variants in '%s'", name)
					east |= u8(k + 1)
					found = true
				}
				for v, k in EAST_ASIAN_WIDTHS do if v == t {
					if east & 0x18 != 0 do return fmt.tprintf("two east asian widths in '%s'", name)
					east |= u8(k + 1) << 3
					found = true
				}
				if t == "ruby" {
					east |= 0x20
					found = true
				}
				if found {
					have += {.East}
					continue
				}
			}
			if v, ok := keyword_in(NUMERIC_OPTIONS, t); ok && shorthand {
				f := Numeric_Variant(v)
				for g in NUMERIC_GROUPS do if f in g && card(numeric & g) > 0 do return fmt.tprintf("'%s' conflicts with another value in '%s'", t, name)
				numeric += {f}
				have += {.Numeric}
				continue
			}
			return fmt.tprintf("invalid value '%s' in '%s'", t, name)
		}
	}
	if shorthand || name == "font-variant-ligatures" do append(out, Prop_Value{.Font_Variant_Ligatures, Keyword(transmute(u8)ligatures)})
	if shorthand || name == "font-variant-caps" do append(out, Prop_Value{.Font_Variant_Caps, Keyword(caps)})
	if shorthand || name == "font-variant-east-asian" do append(out, Prop_Value{.Font_Variant_East_Asian, Keyword(east)})
	if shorthand || name == "font-variant-position" do append(out, Prop_Value{.Font_Variant_Position, Keyword(position)})
	if shorthand do append(out, Prop_Value{.Font_Variant_Numeric, Keyword(transmute(u8)numeric)})
	return ""
}

// One resolved font-feature-settings list (ui.fonts.feature_lists; 0 is
// `normal`, empty).
@(private)
MAX_FEATURES :: 8

@(private)
Feature_List :: struct {
	tags:   [MAX_FEATURES]u32, // little-endian packed, as kb_text_shape's
	values: [MAX_FEATURES]i32,
	count:  u8,
}

Feature_Ref :: distinct u16

// `normal`, or `"tag" [on | off | integer]`, comma-separated.
@(private)
parse_font_feature_settings :: proc(ui: ^UI, comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	name :: "font-feature-settings"
	if len(comps) == 1 && comps[0].tok.kind == .Ident && comps[0].tok.text == "normal" {
		append(out, Prop_Value{.Font_Feature_Settings, Feature_Ref(0)})
		return ""
	}
	items, err := comma_items(comps, name)
	if err != "" do return err
	if len(items) > MAX_FEATURES do return fmt.tprintf("'%s' takes at most %d features", name, MAX_FEATURES)
	list: Feature_List
	for item in items {
		if len(item) < 1 || len(item) > 2 || item[0].tok.kind != .String do return fmt.tprintf("each '%s' entry is a quoted 4-letter tag, then optionally on, off or an integer", name)
		tag := item[0].tok.text
		if len(tag) != 4 do return fmt.tprintf("'%s' in '%s' is not a 4-letter tag", tag, name)
		for ch in transmute([]u8)tag do if ch < 0x20 || ch > 0x7e do return fmt.tprintf("'%s' in '%s' is not a 4-letter tag", tag, name)
		value: i32 = 1
		if len(item) == 2 {
			c := item[1].tok
			switch {
			case c.kind == .Ident && c.text == "on":  value = 1
			case c.kind == .Ident && c.text == "off": value = 0
			case c.kind == .Number && is_integer(c.num, 0, 65535): value = i32(c.num)
			case: return fmt.tprintf("invalid value %s for a feature in '%s' (on, off or a non-negative integer)", css.token_string(c), name)
			}
		}
		list.tags[list.count] = u32(tag[0]) | u32(tag[1]) << 8 | u32(tag[2]) << 16 | u32(tag[3]) << 24
		list.values[list.count] = value
		list.count += 1
	}
	h := content_hash(&list)
	same :: proc(a, b: Feature_List) -> bool {return a == b}
	k, found := list_find(&ui.pools.lists.features, h, ui.fonts.feature_lists[:], list, same)
	if !found && len(ui.fonts.feature_lists) < 65536 {
		append(&ui.fonts.feature_lists, list)
		k, found = len(ui.fonts.feature_lists) - 1, true
		list_note(&ui.pools.lists.features, h, k, ui.allocator)
	}
	ref := Feature_Ref(k if found else 0)
	append(out, Prop_Value{.Font_Feature_Settings, ref})
	return ""
}

// One resolved font-variation-settings list (ui.fonts.variation_lists; 0 is
// `normal`, empty), its axes sorted by tag, each once.
@(private)
MAX_VARIATIONS :: 8

@(private)
Variation_List :: struct {
	items: [MAX_VARIATIONS]Variation_Setting,
	count: u8,
}

Variation_Ref :: distinct u16

// The values animated lists give are rounded to 1/32, so a transition makes
// some thousands of lists at most (each is kept for the life of the UI).
@(private)
VARIATION_STEP :: 32

// `normal`, or `"tag" <number>`, comma-separated.
@(private)
parse_font_variation_settings :: proc(ui: ^UI, comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	name :: "font-variation-settings"
	if len(comps) == 1 && comps[0].tok.kind == .Ident && comps[0].tok.text == "normal" {
		append(out, Prop_Value{.Font_Variation_Settings, Variation_Ref(0)})
		return ""
	}
	items, err := comma_items(comps, name)
	if err != "" do return err
	if len(items) > MAX_VARIATIONS do return fmt.tprintf("'%s' takes at most %d axes", name, MAX_VARIATIONS)
	list: Variation_List
	for item in items {
		if len(item) != 2 || item[0].tok.kind != .String || item[1].tok.kind != .Number do return fmt.tprintf("each '%s' entry is a quoted 4-letter axis tag and a number", name)
		tag := item[0].tok.text
		if len(tag) != 4 do return fmt.tprintf("'%s' in '%s' is not a 4-letter tag", tag, name)
		for ch in transmute([]u8)tag do if ch < 0x20 || ch > 0x7e do return fmt.tprintf("'%s' in '%s' is not a 4-letter tag", tag, name)
		set := Variation_Setting{variation_tag(tag), f32(clamp(item[1].tok.num, -MAX_LENGTH, MAX_LENGTH))}
		// An axis named twice takes the last value.
		at := -1
		for existing, k in list.items[:list.count] do if existing.tag == set.tag do at = k
		if at >= 0 {
			list.items[at] = set
		} else {
			list.items[list.count] = set
			list.count += 1
		}
	}
	append(out, Prop_Value{.Font_Variation_Settings, intern_variations(ui, list)})
	return ""
}

// The ref of `list` (its axes put in tag order), made when new; `normal`
// when there are 65536 lists already.
@(private)
intern_variations :: proc(ui: ^UI, list: Variation_List) -> Variation_Ref {
	list := list
	sort_by(list.items[:list.count], proc(a, b: Variation_Setting) -> bool {return a.tag < b.tag})
	if list.count == 0 do return 0
	h := content_hash(&list)
	same :: proc(a, b: Variation_List) -> bool {return a == b}
	k, found := list_find(&ui.pools.lists.variations, h, ui.fonts.variation_lists[:], list, same)
	if !found && len(ui.fonts.variation_lists) < 65536 {
		append(&ui.fonts.variation_lists, list)
		k, found = len(ui.fonts.variation_lists) - 1, true
		list_note(&ui.pools.lists.variations, h, k, ui.allocator)
	}
	return Variation_Ref(k if found else 0)
}

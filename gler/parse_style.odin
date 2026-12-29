package gler

import "core:fmt"
import "core:math"
import "core:strings"
import css "css"

// `auto | <ratio> | auto && <ratio>`, a ratio being `w [/ h]` (h defaults
// to 1; a zero side makes it auto). The value: 0 for auto, the ratio, or
// minus it with auto.
@(private)
parse_aspect_ratio :: proc(comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	EXPECTED :: "'aspect-ratio' takes auto, a ratio (width / height) or both"
	auto, have_ratio := false, false
	ratio: f32
	for k := 0; k < len(comps); k += 1 {
		c := comps[k]
		if c.tok.kind == .Ident && c.tok.text == "auto" && !auto {
			auto = true
			continue
		}
		if c.tok.kind != .Number || have_ratio do return EXPECTED
		w, h := c.tok.num, f64(1)
		if k + 1 < len(comps) && comps[k + 1].tok.kind == .Delim && comps[k + 1].tok.text == "/" {
			if k + 2 >= len(comps) || comps[k + 2].tok.kind != .Number do return EXPECTED
			h = comps[k + 2].tok.num
			k += 2
		}
		if w < 0 || h < 0 do return "a ratio in 'aspect-ratio' cannot be negative"
		// Sides past the largest length count as it (1e40 / 1e40 is 1, not
		// infinity over infinity); the ratio stays between 1/MAX and MAX.
		if w > 0 && h > 0 do ratio = f32(clamp(min(w, MAX_LENGTH) / min(h, MAX_LENGTH), 1.0 / MAX_LENGTH, MAX_LENGTH))
		have_ratio = true
	}
	if !auto && !have_ratio do return EXPECTED
	append(out, Prop_Value{.Aspect_Ratio, -ratio if auto else ratio})
	return ""
}

// The UI whose declaration is being parsed (parse_declaration puts it in
// the context): calc() expressions that stay expressions are stored in its
// pools, and parse_length has no UI of its own.
@(private)
parsing_ui :: #force_inline proc() -> ^UI {
	return (^Parse_Ctx)(context.user_ptr).ui
}

// What parsing a declaration carries in the context: the UI, and, while a
// deferred color is evaluated, the color `currentcolor` stands for.
@(private)
Parse_Ctx :: struct {
	ui:      ^UI,
	current: Color,
	bound:   bool,
}

// The components of a value read outside `parse_declaration`: a calc() in
// one needs the UI too.
@(private)
descriptor_components :: proc(ui: ^UI, toks: []css.Token) -> ([]Component, string) {
	pc := Parse_Ctx{ui = ui}
	context.user_ptr = &pc
	return split_components(toks)
}

// The color a deferred color's `currentcolor` is bound to, when it is.
@(private)
bound_current :: #force_inline proc() -> (Color, bool) {
	pc := (^Parse_Ctx)(context.user_ptr)
	if pc == nil do return {}, false
	return pc.current, pc.bound
}

@(private)
Length_Allow :: enum u8 {
	Auto,
	None,
	Percent,
	Negative,
	Intrinsic, // min-content, max-content, fit-content (and `content`, flex-basis's): INTRINSIC_*
}
@(private)
Length_Allows :: bit_set[Length_Allow; u8]

// Parses one declaration into longhands appended to `out`. Returns an error
// message (temp-allocated) or "" on success. `ui` resolves font families.
@(private, optimization_mode = "favor_size")
parse_declaration :: proc(ui: ^UI, name: string, toks: []css.Token, out: ^[dynamic]Prop_Value) -> string {
	pc := Parse_Ctx{ui = ui}
	context.user_ptr = &pc // parse_length stores calc() expressions in its UI (parsing_ui)
	sh, shorthand := find_shorthand(name)
	p, longhand := Prop{}, false
	if !shorthand do p, longhand = find_longhand(name)
	if name == "word-wrap" do p, longhand = .Overflow_Wrap, true // its older name (CSS Text)
	if !shorthand && !longhand do return unknown_property_message(name)
	if (SHORTHAND_INFO[sh].parse if shorthand else PROP_INFO[p].parse) == .Grid do return parse_grid(ui, name, toks, out) // line names use [brackets]

	comps, cerr := split_components(toks)
	if cerr != "" do return cerr
	if len(comps) == 0 do return fmt.tprintf("empty value for '%s'", name)

	if len(comps) == 1 && comps[0].tok.kind == .Ident {
		if taken, err := parse_css_wide(comps[0].tok.text, SHORTHAND_INFO[sh].longhands if shorthand else {p}, out); taken do return err
	}
	if shorthand do return parse_shorthand(ui, sh, name, toks, comps, out)

	info := &PROP_INFO[p]
	if info.parse == .Custom do return parse_longhand(ui, p, name, toks, comps, out)
	if len(comps) != 1 do return fmt.tprintf("'%s' takes a single value", name)
	v: Value
	err: string
	switch info.parse {
	case .Keyword:       v, err = parse_keyword(comps[0], name, info.options)
	case .Length:        v, err = parse_length(comps[0], name, info.allows)
	case .Color:         v, err = parse_color(comps[0], true)
	case .Line_Width:    v, err = parse_line_width(comps[0], name)
	case .Custom, .Grid: unreachable()
	}
	if err != "" do return err
	append(out, Prop_Value{p, v})
	return ""
}

// A shorthand's value, into its longhands (SHORTHAND_INFO).
@(private, optimization_mode = "favor_size")
parse_shorthand :: proc(ui: ^UI, sh: Shorthand, name: string, toks: []css.Token, comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	longhands := SHORTHAND_INFO[sh].longhands
	switch sh {
	case .Padding:
		return parse_sides(comps, name, {.Percent}, longhands, out)
	case .Margin:
		return parse_sides(comps, name, {.Negative, .Percent, .Auto}, longhands, out)
	case .Border_Width:
		return parse_sides(comps, name, {}, longhands, out)
	case .Inset:
		return parse_sides(comps, name, {.Auto, .Percent, .Negative}, longhands, out)
	case .Border_Radius:
		return parse_radius(comps, out)
	case .Border_Color:
		if len(comps) > 4 do return "'border-color' takes one to four colors"
		vals: [4]Value
		for c, k in comps {
			v, err := parse_color(c, true)
			if err != "" do return err
			vals[k] = v
		}
		expand_sides(&vals, len(comps))
		for p, k in longhands do append(out, Prop_Value{p, vals[k]})
		return ""
	case .Border_Style:
		if len(comps) > 4 do return "'border-style' takes one to four styles"
		vals: [4]Value
		for c, k in comps {
			v, err := parse_keyword(c, name, PROP_INFO[.Border_Top_Style].options)
			if err != "" do return err
			vals[k] = v
		}
		expand_sides(&vals, len(comps))
		for p, k in longhands do append(out, Prop_Value{p, vals[k]})
		return ""
	case .Border_Top, .Border_Right, .Border_Bottom, .Border_Left, .Outline:
		return parse_border(comps, name, longhands[:1], longhands[1:2], longhands[2:3], out)
	case .Border:
		if err := parse_border(comps, name, longhands[:4], longhands[4:8], longhands[8:12], out); err != "" do return err
		// The border shorthand resets border-image too (CSS).
		append(out, Prop_Value{.Border_Image_Source, Bg_Ref(0)}, Prop_Value{.Border_Image_Slice, value_ptr(out, BI_SLICE_INITIAL)}, Prop_Value{.Border_Image_Width, value_ptr(out, BI_WIDTH_INITIAL)},
			Prop_Value{.Border_Image_Outset, value_ptr(out, BI_OUTSET_INITIAL)}, Prop_Value{.Border_Image_Repeat, Keyword(0)})
		return ""
	case .Gap:
		if len(comps) > 2 do return fmt.tprintf("'gap' takes one or two lengths")
		row, err := parse_length(comps[0], name, {.Percent})
		if err != "" do return err
		column := row
		if len(comps) == 2 {
			column, err = parse_length(comps[1], name, {.Percent})
			if err != "" do return err
		}
		append(out, Prop_Value{.Row_Gap, row}, Prop_Value{.Column_Gap, column})
		return ""
	case .Border_Image:
		return parse_border_image(ui, name, comps, out)
	case .Flex:
		return parse_flex(comps, out)
	case .Font:
		return parse_font(ui, toks, comps, out)
	case .Font_Variant:
		return parse_font_variant(name, comps, out)
	case .Text_Decoration:
		return parse_text_decoration(comps, out)
	case .Flex_Flow:
		// A direction and a wrap, either order, either optional.
		if len(comps) > 2 do return "'flex-flow' takes a direction and a wrap"
		dir: Value = Keyword(Direction.Row)
		wrap: Value = Keyword(Flex_Wrap.No_Wrap)
		have_dir, have_wrap := false, false
		for c in comps {
			if v, err := parse_keyword(c, name, PROP_INFO[.Flex_Direction].options); err == "" && !have_dir {
				dir, have_dir = v, true
				continue
			}
			v, err := parse_keyword(c, name, PROP_INFO[.Flex_Wrap].options)
			if err != "" || have_wrap do return fmt.tprintf("invalid value %s for 'flex-flow' (expected a direction and a wrap)", css.token_string(c.tok))
			wrap, have_wrap = v, true
		}
		append(out, Prop_Value{.Flex_Direction, dir}, Prop_Value{.Flex_Wrap, wrap})
		return ""
	case .Overflow:
		if len(comps) > 2 do return "'overflow' takes one or two values (x then y)"
		options := PROP_INFO[.Overflow_X].options
		x, err := parse_keyword(comps[0], name, options)
		if err != "" do return err
		y := x
		if len(comps) == 2 {
			y, err = parse_keyword(comps[1], name, options)
			if err != "" do return err
		}
		append(out, Prop_Value{.Overflow_X, x}, Prop_Value{.Overflow_Y, y})
		return ""
	case .Scrollbar_Color:
		// `auto`, or the thumb color then the track color.
		if len(comps) == 1 && comps[0].tok.kind == .Ident && comps[0].tok.text == "auto" {
			append(out, Prop_Value{.Scrollbar_Thumb, Color{}}, Prop_Value{.Scrollbar_Track, Color{}})
			return ""
		}
		if len(comps) != 2 do return "'scrollbar-color' takes auto or two colors (thumb, then track)"
		thumb, err := parse_color(comps[0], true)
		if err != "" do return err
		track: Value
		track, err = parse_color(comps[1], true)
		if err != "" do return err
		append(out, Prop_Value{.Scrollbar_Thumb, thumb}, Prop_Value{.Scrollbar_Track, track})
		return ""
	case .Background:
		return parse_background(ui, name, comps, out)
	case .Mask:
		return parse_mask(ui, name, comps, out)
	case .Transition:
		return parse_transition(ui, name, comps, out)
	case .Animation:
		return parse_animation(ui, name, comps, out)
	case .Place_Items, .Place_Self, .Place_Content:
		// Align, then justify: one value sets both.
		if len(comps) > 2 do return fmt.tprintf("'%s' takes one or two values", name)
		for p, k in longhands {
			v, err := parse_keyword(comps[min(k, len(comps) - 1)], name, PROP_INFO[p].options)
			if err != "" do return err
			append(out, Prop_Value{p, v})
		}
		return ""
	case .Grid, .Grid_Template, .Grid_Row, .Grid_Column, .Grid_Area:
		unreachable() // parse_grid, on the tokens before they are split
	// imp/layoutfeat: logical shorthands.
	case .Margin_Block, .Margin_Inline, .Padding_Block, .Padding_Inline, .Inset_Block, .Inset_Inline,
	     .Border_Block_Width, .Border_Inline_Width, .Border_Block_Style, .Border_Inline_Style, .Border_Block_Color, .Border_Inline_Color:
		return parse_start_end(comps, name, longhands, out)
	case .Border_Block, .Border_Inline:
		return parse_border(comps, name, longhands[:2], longhands[2:4], longhands[4:6], out)
	case .Border_Block_Start, .Border_Block_End, .Border_Inline_Start, .Border_Inline_End:
		return parse_border(comps, name, longhands[:1], longhands[1:2], longhands[2:3], out)
	case .Container:
		return parse_container_shorthand(ui, comps, out)
	}
	return ""
}

// imp/layoutfeat: a logical shorthand's start and end values (one value
// sets both), each parsed as its longhand is.
@(private)
parse_start_end :: proc(comps: []Component, name: string, longhands: []Prop, out: ^[dynamic]Prop_Value) -> string {
	if len(comps) > 2 do return fmt.tprintf("'%s' takes one or two values (start, then end)", name)
	for p, k in longhands {
		c := comps[min(k, len(comps) - 1)]
		info := &PROP_INFO[p]
		v: Value
		err: string
		#partial switch info.parse {
		case .Length:     v, err = parse_length(c, name, info.allows)
		case .Line_Width: v, err = parse_line_width(c, name)
		case .Keyword:    v, err = parse_keyword(c, name, info.options)
		case .Color:      v, err = parse_color(c, true)
		case:             unreachable()
		}
		if err != "" do return err
		append(out, Prop_Value{p, v})
	}
	return ""
}

// A longhand that has a parser of its own (PROP_INFO's .Custom).
@(private, optimization_mode = "favor_size")
parse_longhand :: proc(ui: ^UI, p: Prop, name: string, toks: []css.Token, comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	// Lists, url()s and values of several parts.
	#partial switch p {
	case .Box_Shadow, .Text_Shadow:
		return parse_shadows(name, comps, out)
	case .Animation_Name, .Animation_Duration, .Animation_Timing_Function, .Animation_Delay,
	     .Animation_Iteration_Count, .Animation_Direction, .Animation_Fill_Mode, .Animation_Play_State:
		return parse_animation(ui, name, comps, out)
	case .Leave_Animation:
		return parse_leave_animation(ui, comps, out)
	case .Transition_Property, .Transition_Duration, .Transition_Timing_Function, .Transition_Delay:
		return parse_transition(ui, name, comps, out)
	case .Border_Top_Left_Radius, .Border_Top_Right_Radius, .Border_Bottom_Right_Radius, .Border_Bottom_Left_Radius:
		return parse_corner_radius(comps, name, out)
	case .Border_Image_Source, .Border_Image_Slice, .Border_Image_Width, .Border_Image_Outset, .Border_Image_Repeat:
		return parse_border_image(ui, name, comps, out)
	case .Aspect_Ratio:
		return parse_aspect_ratio(comps, out)
	case .Object_Position:
		pos, err := parse_bg_position(comps, name)
		if err != "" do return err
		append(out, Prop_Value{.Object_Position, value_ptr(out, Object_Position(pos))})
		return ""
	case .Font_Style:
		return parse_font_style(comps, out)
	case .Font_Variant_Numeric:
		return parse_font_variant_numeric(comps, out)
	case .Font_Variant_Ligatures, .Font_Variant_Caps, .Font_Variant_East_Asian, .Font_Variant_Position:
		return parse_font_variant(name, comps, out)
	case .Content:
		return parse_content(ui, comps, out)
	case .Quotes:
		return parse_quotes(ui, comps, out)
	case .Counter_Reset:
		return parse_counters(ui, .Counter_Reset, name, comps, 0, out)
	case .Counter_Increment:
		return parse_counters(ui, .Counter_Increment, name, comps, 1, out)
	case .Counter_Set:
		return parse_counters(ui, .Counter_Set, name, comps, 0, out)
	case .Font_Feature_Settings:
		return parse_font_feature_settings(ui, comps, out)
	case .Font_Variation_Settings:
		return parse_font_variation_settings(ui, comps, out)
	case .Text_Decoration_Line:
		return parse_decoration_line(comps, out)
	case .Transform:
		return parse_transform(comps, out)
	case .Translate:
		return parse_translate_prop(comps, out)
	case .Rotate:
		return parse_rotate_prop(comps, out)
	case .Scale:
		return parse_scale_prop(comps, out)
	case .Transform_Origin:
		return parse_transform_origin(comps, out)
	case .Background_Image, .Background_Size, .Background_Position, .Background_Repeat, .Background_Origin, .Background_Clip, .Background_Attachment:
		return parse_background(ui, name, comps, out)
	case .Cursor:
		return parse_cursor(ui, comps, out)
	case .Will_Change:
		return parse_will_change(comps, out)
	case .Color_Scheme:
		return parse_color_scheme(comps, out)
	case .Clip_Path:
		return parse_clip_path(ui, comps, out)
	case .Mask_Image, .Mask_Mode, .Mask_Repeat, .Mask_Position, .Mask_Size, .Mask_Origin, .Mask_Clip, .Mask_Composite:
		return parse_mask(ui, name, comps, out)
	case .Filter, .Backdrop_Filter:
		return parse_filters(name, comps, out)
	case .Font_Family: // a comma-separated list: several components
		return parse_font_family(ui, toks, out)
	case .Container_Name:
		return parse_container_name(ui, comps, out)
	}

	// The others take a single value.
	if len(comps) != 1 do return fmt.tprintf("'%s' takes a single value", name)
	c := comps[0]
	v: Value
	err: string
	#partial switch p {
	case .Order:
		n := calc_integer(c.tok, -1e6, 1e6)
		if c.tok.kind != .Number || !is_integer(n, -1e6, 1e6) do return fmt.tprintf("invalid value %s for 'order' (an integer)", css.token_string(c.tok))
		v = f32(n)
	case .Font_Stretch:
		stretch: f32
		stretch, err = parse_font_stretch(c, name)
		v = stretch
	case .Word_Spacing, .Letter_Spacing:
		if c.tok.kind == .Ident && c.tok.text == "normal" {
			v = Length{0, .Px}
		} else {
			v, err = parse_length(c, name, {.Negative})
		}
	case .Tab_Size: // a number of spaces, or a length
		if c.tok.kind == .Number {
			if c.tok.num < 0 do return "'tab-size' must not be negative"
			v = Length{clamp_length(f32(c.tok.num)), .Auto}
		} else {
			v, err = parse_length(c, name, {})
		}
	case .Line_Clamp:
		if c.tok.kind == .Ident && c.tok.text == "none" {
			v = f32(0)
		} else if n := calc_integer(c.tok, 1, 1e6); c.tok.kind != .Number || !is_integer(n, 1, 1e6) {
			return fmt.tprintf("invalid value %s for 'line-clamp' (none or a positive integer)", css.token_string(c.tok))
		} else {
			v = f32(n)
		}
	case .Text_Decoration_Thickness:
		v, err = parse_thickness(c, name)
	case .Z_Index:
		if c.tok.kind == .Ident && c.tok.text == "auto" {
			v = Keyword(0) // auto: anything but a number
		} else if n := calc_integer(c.tok, f64(min(i32)), f64(max(i32))); c.tok.kind == .Number && is_integer(n, f64(min(i32)), f64(max(i32))) {
			v = f32(n)
		} else {
			err = fmt.tprintf("'z-index' takes auto or an integer, got %s", css.token_string(c.tok))
		}
	case .White_Space:
		v, err = parse_keyword(c, name, WHITE_SPACE_OPTIONS)
		if err != "" && c.tok.kind == .Ident {
			switch c.tok.text {
			case "normal", "nowrap", "pre-line", "break-spaces":
				err = fmt.tprintf("'white-space: %s' is not supported: Gler shows text as written (no collapsing); use pre-wrap (wraps, the default) or pre (no wrapping)", c.tok.text)
			}
		}
	case .Flex_Grow, .Flex_Shrink:
		v, err = parse_number(c, name, 0, max(f32))
	case .Opacity:
		if c.tok.kind == .Percentage {
			v = clamp(f32(c.tok.num) / 100, 0, 1)
		} else {
			n: f32
			n, err = parse_number(c, name, min(f32), max(f32))
			v = clamp(n, 0, 1)
		}
	case .Caret_Color:
		if c.tok.kind == .Ident && c.tok.text == "auto" {
			v = CURRENT_COLOR
		} else {
			v, err = parse_color(c, true)
		}
	case .Font_Weight:
		if c.tok.kind == .Ident {
			switch c.tok.text {
			case "normal": v = f32(400)
			case "bold":   v = f32(700)
			case:          err = fmt.tprintf("invalid value '%s' for 'font-weight' (expected normal, bold or 1-1000)", c.tok.text)
			}
		} else {
			v, err = parse_number(c, name, 1, 1000)
		}
	case .Line_Height:
		if c.tok.kind == .Ident && c.tok.text == "normal" {
			v = NORMAL
		} else if c.tok.kind == .Number {
			v, err = parse_number(c, name, 0, max(f32))
		} else {
			v, err = parse_length(c, name, {.Percent})
		}
	case:
		panic(fmt.tprintf("gler: '%s' is parsed by its own parser (PROP_INFO) but parse_longhand has none", name))
	}
	if err != "" do return err
	append(out, Prop_Value{p, v})
	return ""
}

@(private)
RADIUS_PROPS :: [4]Prop{.Border_Top_Left_Radius, .Border_Top_Right_Radius, .Border_Bottom_Right_Radius, .Border_Bottom_Left_Radius}
@(private)
BORDER_COLOR_PROPS :: [4]Prop{.Border_Top_Color, .Border_Right_Color, .Border_Bottom_Color, .Border_Left_Color}

// Fills the sides (or corners) 1-3 values leave out, the CSS way.
@(private)
expand_sides :: proc(vals: ^[4]$T, n: int) {
	switch n {
	case 1: vals[1], vals[2], vals[3] = vals[0], vals[0], vals[0]
	case 2: vals[2], vals[3] = vals[0], vals[1]
	case 3: vals[3] = vals[1]
	}
}

// `border-radius: x{1,4} [/ y{1,4}]`: lengths or percentages per corner
// (top-left, top-right, bottom-right, bottom-left); y defaults to x.
@(private)
parse_radius :: proc(comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	slash := len(comps)
	for c, k in comps do if c.tok.kind == .Delim && c.tok.text == "/" {
		slash = k
		break
	}
	xs, ys := comps[:slash], comps[min(slash + 1, len(comps)):]
	if len(xs) == 0 || len(xs) > 4 || (slash < len(comps) && (len(ys) == 0 || len(ys) > 4)) do return "'border-radius' takes one to four radii, then optionally '/' and one to four vertical radii"
	x, y: [4]Length
	for c, k in xs {
		l, err := parse_length(c, "border-radius", {.Percent})
		if err != "" do return err
		x[k] = l
	}
	expand_sides(&x, len(xs))
	y = x
	if slash < len(comps) {
		for c, k in ys {
			l, err := parse_length(c, "border-radius", {.Percent})
			if err != "" do return err
			y[k] = l
		}
		expand_sides(&y, len(ys))
	}
	for p, k in RADIUS_PROPS do append(out, Prop_Value{p, Length_Pair{x[k], y[k]}})
	return ""
}

// A corner's `x [y]` radii.
@(private)
parse_corner_radius :: proc(comps: []Component, name: string, out: ^[dynamic]Prop_Value) -> string {
	if len(comps) == 0 || len(comps) > 2 do return fmt.tprintf("'%s' takes one or two radii", name)
	x, err := parse_length(comps[0], name, {.Percent})
	if err != "" do return err
	y := x
	if len(comps) == 2 {
		y, err = parse_length(comps[1], name, {.Percent})
		if err != "" do return err
	}
	p: Prop
	switch name {
	case "border-top-left-radius":     p = .Border_Top_Left_Radius
	case "border-top-right-radius":    p = .Border_Top_Right_Radius
	case "border-bottom-right-radius": p = .Border_Bottom_Right_Radius
	case:                              p = .Border_Bottom_Left_Radius
	}
	append(out, Prop_Value{p, Length_Pair{x, y}})
	return ""
}

// 1-4 values expanded the CSS way: all; vertical horizontal; top horizontal bottom; top right bottom left.
@(private)
parse_sides :: proc(comps: []Component, name: string, allow: Length_Allows, props: []Prop, out: ^[dynamic]Prop_Value) -> string {
	if len(comps) > 4 do return fmt.tprintf("'%s' takes one to four values", name)
	vals: [4]Length
	for c, i in comps {
		if name == "border-width" && c.tok.kind == .Ident {
			switch c.tok.text {
			case "thin":   vals[i] = {1, .Px}; continue
			case "medium": vals[i] = {3, .Px}; continue
			case "thick":  vals[i] = {5, .Px}; continue
			}
		}
		l, err := parse_length(c, name, allow)
		if err != "" do return err
		vals[i] = l
	}
	switch len(comps) {
	case 1: vals[1], vals[2], vals[3] = vals[0], vals[0], vals[0]
	case 2: vals[2], vals[3] = vals[0], vals[1]
	case 3: vals[3] = vals[1]
	}
	for p, i in props do append(out, Prop_Value{p, vals[i]})
	return ""
}

@(private)
parse_flex :: proc(comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	grow, shrink: f32 = 1, 1
	basis := Length{0, .Percent} // as browsers: 0% is the content's height in a column of auto height
	if len(comps) == 1 && comps[0].tok.kind == .Ident && comps[0].tok.text == "none" {
		grow, shrink, basis = 0, 0, {}
	} else {
		if len(comps) > 3 do return "'flex' takes at most three values"
		numbers := 0
		have_basis := false
		prev_number := false
		for c in comps {
			is_number := c.tok.kind == .Number && numbers < 2 && (numbers == 0 || prev_number)
			prev_number = is_number
			if is_number {
				n, err := parse_number(c, "flex", 0, max(f32))
				if err != "" do return err
				if numbers == 0 {
					grow = n
				} else {
					shrink = n
				}
				numbers += 1
				continue
			}
			if have_basis do return "'flex' takes a single basis"
			l, err := parse_length(c, "flex", {.Auto, .Percent, .Intrinsic})
			if err != "" do return err
			basis = l
			have_basis = true
		}
	}
	append(out, Prop_Value{.Flex_Grow, grow}, Prop_Value{.Flex_Shrink, shrink}, Prop_Value{.Flex_Basis, basis})
	return ""
}

// `box-shadow`: `none`, or comma-separated shadows, each `[inset] x y
// [blur [spread]] [color]` (color and inset anywhere; at most MAX_SHADOWS).
// `text-shadow`: the same without inset and spread.
@(private)
parse_shadows :: proc(name: string, comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	prop := Prop.Text_Shadow if name == "text-shadow" else Prop.Box_Shadow
	max_lengths := 3 if prop == .Text_Shadow else 4
	specs: Shadow_Specs
	if len(comps) == 1 && comps[0].tok.kind == .Ident && comps[0].tok.text == "none" {
		append(out, Prop_Value{prop, value_ptr(out, specs)})
		return ""
	}
	start := 0
	for k := 0; k <= len(comps); k += 1 {
		if k < len(comps) && comps[k].tok.kind != .Comma do continue
		group := comps[start:k]
		start = k + 1
		if len(group) == 0 do return fmt.tprintf("empty shadow in '%s'", name)
		if int(specs.count) == MAX_SHADOWS do return fmt.tprintf("'%s' takes at most %d shadows", name, MAX_SHADOWS)
		sp := Shadow_Spec{current = true}
		lengths := 0
		have_color := false
		lengths_ended := false // a color followed a length: no more lengths
		for c in group {
			if c.tok.kind == .Ident && c.tok.text == "inset" {
				if prop == .Text_Shadow do return "'text-shadow' has no 'inset'"
				if sp.inset do return "'inset' twice in one shadow"
				sp.inset = true
				continue
			}
			if c.tok.kind == .Dimension || c.tok.kind == .Number {
				if lengths_ended do return "the lengths of a shadow must be contiguous (no color between them)"
				if lengths == max_lengths {
					if prop == .Text_Shadow do return "a text shadow takes at most three lengths (x y blur)"
					return "a shadow takes at most four lengths (x y blur spread)"
				}
				l, err := parse_length(c, name, {.Negative})
				if err != "" do return err
				if lengths == 2 && l.value < 0 do return fmt.tprintf("negative blur in '%s'", name)
				sp.lengths[lengths] = l
				lengths += 1
				continue
			}
			if have_color do return "a shadow takes a single color"
			col, err := parse_color(c)
			if err != "" do return err
			if rgba, is_color := col.(Color); is_color {
				sp.color, sp.current = rgba, false
			}
			have_color = true
			if lengths > 0 do lengths_ended = true
		}
		if lengths < 2 do return "a shadow needs an x and a y offset"
		specs.items[specs.count] = sp
		specs.count += 1
	}
	append(out, Prop_Value{prop, value_ptr(out, specs)})
	return ""
}

// A style's box-shadow or text-shadow list.
@(private)
shadow_ref :: proc(s: ^Style, p: Prop) -> ^Shadow_Ref {
	return &s.text_shadows if p == .Text_Shadow else &s.shadows
}

// `will-change` bits: a property named there can make a stacking context, or
// a containing block for positioned descendants (CSS asks for both now).
@(private)
WILL_CHANGE_CONTEXT :: 1
@(private)
WILL_CHANGE_BLOCK :: 2

// `will-change`: `auto`, or comma-separated property names (any ident;
// unknown ones do nothing).
@(private)
parse_will_change :: proc(comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	if len(comps) == 1 && comps[0].tok.kind == .Ident && comps[0].tok.text == "auto" {
		append(out, Prop_Value{.Will_Change, Keyword(0)})
		return ""
	}
	bits: u8
	want := true // a name comes next
	for c in comps {
		if c.tok.kind == .Comma {
			if want do return "empty entry in 'will-change'"
			want = true
			continue
		}
		if c.tok.kind != .Ident || !want do return fmt.tprintf("invalid value %s for 'will-change' (expected property names)", css.token_string(c.tok))
		want = false
		switch c.tok.text {
		case "auto", "none", "all", "will-change":
			return fmt.tprintf("'%s' cannot be listed in 'will-change'", c.tok.text)
		case "transform", "translate", "rotate", "scale", "perspective", "filter", "backdrop-filter":
			bits |= WILL_CHANGE_CONTEXT | WILL_CHANGE_BLOCK
		case "opacity", "isolation", "mix-blend-mode", "clip-path", "mask", "z-index", "position":
			bits |= WILL_CHANGE_CONTEXT
		}
	}
	if want do return "empty entry in 'will-change'"
	append(out, Prop_Value{.Will_Change, Keyword(bits)})
	return ""
}

// `border` and `outline`: width, style and color in any order (the styles
// the style longhands take).
@(private)
parse_border :: proc(comps: []Component, name: string, width_props, style_props, color_props: []Prop, out: ^[dynamic]Prop_Value) -> string {
	styles := PROP_INFO[style_props[0]].options
	width := Length{3, .Px} // medium
	style := Border_Style.None
	color: Value = CURRENT_COLOR
	have_width, have_style, have_color := false, false, false
	for c in comps {
		if c.tok.kind == .Ident {
			found := false
			for o in styles {
				if o.name == c.tok.text {
					if have_style do return fmt.tprintf("'%s' takes a single style", name)
					style = Border_Style(o.value)
					have_style, found = true, true
				}
			}
			if found do continue
			switch c.tok.text {
			case "thin", "medium", "thick":
				if have_width do return fmt.tprintf("'%s' takes a single width", name)
				switch c.tok.text {
				case "thin":   width = {1, .Px}
				case "medium": width = {3, .Px}
				case "thick":  width = {5, .Px}
				}
				have_width = true
				continue
			}
		}
		if c.tok.kind == .Dimension || c.tok.kind == .Number {
			if have_width do return fmt.tprintf("'%s' takes a single width (per-side widths: use 'border-width')", name)
			l, err := parse_length(c, name, {})
			if err != "" do return err
			width = l
			have_width = true
			continue
		}
		if have_color do return fmt.tprintf("'%s' takes a single color", name)
		col, err := parse_color(c, true)
		if err != "" do return err
		color = col
		have_color = true
	}
	for p in width_props do append(out, Prop_Value{p, width})
	for p in style_props do append(out, Prop_Value{p, Keyword(style)})
	for p in color_props do append(out, Prop_Value{p, color})
	return ""
}

@(private)
parse_font_family :: proc(ui: ^UI, toks: []css.Token, out: ^[dynamic]Prop_Value) -> string {
	// Comma-separated list of strings or space-separated identifier runs. A
	// bare identifier may be a generic family (font_generic.odin).
	Item :: struct {
		name: string,
		bare: bool, // one identifier and nothing else
	}
	names := make([dynamic]string, context.temp_allocator)
	items := make([dynamic]Item, context.temp_allocator)
	b := strings.builder_make(context.temp_allocator)
	words, strings_seen := 0, 0
	end_item :: proc(items: ^[dynamic]Item, b: ^strings.Builder, words, strings_seen: int) {
		append(items, Item{strings.trim_space(strings.to_string(b^)), words == 1 && strings_seen == 0})
	}
	for t in toks {
		#partial switch t.kind {
		case .Comma:
			end_item(&items, &b, words, strings_seen)
			b = strings.builder_make(context.temp_allocator)
			words, strings_seen = 0, 0
		case .String, .Ident:
			if strings.builder_len(b) > 0 do strings.write_byte(&b, ' ')
			strings.write_string(&b, t.text)
			words += 1
			if t.kind == .String do strings_seen += 1
		case .Whitespace:
		case:
			return fmt.tprintf("unexpected %s in 'font-family'", css.token_string(t))
		}
	}
	end_item(&items, &b, words, strings_seen)
	for item in items do append(&names, item.name)
	// The available families, in order, as one font list (the first draws,
	// the others are fallbacks).
	list: Font_List
	for item in items {
		id, ok := font_family_index(ui, item.name, item.bare)
		if !ok || int(list.count) == MAX_FONT_LIST do continue
		dup := false
		for k in 0 ..< int(list.count) do dup ||= int(list.ids[k]) == id
		if dup do continue
		list.ids[list.count] = u16(id)
		list.count += 1
	}
	if list.count == 0 do return fmt.tprintf("no available font in '%s' (available: %s)", strings.join(names[:], ", ", context.temp_allocator), font_family_list(ui))
	append(out, Prop_Value{.Font_Family, Keyword(font_list_ref(ui, list))})
	return ""
}

@(private)
split_components :: proc(src: []css.Token, fold := true) -> ([]Component, string) {
	toks := src
	if fold { // an expression is one component
		ferr: string
		toks, ferr = fold_calc_tokens(src)
		if ferr != "" do return nil, ferr
	}
	out := make([dynamic]Component, context.temp_allocator)
	i := 0
	for i < len(toks) {
		t := toks[i]
		#partial switch t.kind {
		case .Whitespace:
			i += 1
			continue
		case .Function:
			depth := 1
			j := i + 1
			for j < len(toks) && depth > 0 {
				#partial switch toks[j].kind {
				case .Function, .Open_Paren: depth += 1
				case .Close_Paren:           depth -= 1
				}
				if depth > 0 do j += 1
			}
			if j >= len(toks) do return nil, fmt.tprintf("unclosed '%s('", t.text)
			append(&out, Component{tok = t, args = toks[i + 1:j], at = i})
			i = j + 1
			continue
		case .Open_Paren, .Open_Bracket, .Open_Brace, .Close_Paren, .Close_Bracket, .Semicolon, .Colon:
			return nil, fmt.tprintf("unexpected %s in value", css.token_string(t))
		}
		append(&out, Component{tok = t, at = i})
		i += 1
	}
	return out[:], ""
}

@(private)
parse_keyword :: proc(c: Component, name: string, options: []Keyword_Option) -> (Value, string) {
	if c.tok.kind == .Ident {
		for o in options do if o.name == c.tok.text do return Keyword(o.value), ""
	}
	b := strings.builder_make(context.temp_allocator)
	for o, i in options {
		if i > 0 do strings.write_string(&b, ", ")
		strings.write_string(&b, o.name)
	}
	return nil, fmt.tprintf("invalid value %s for '%s' (expected one of: %s)", css.token_string(c.tok), name, strings.to_string(b))
}

// The largest magnitude a length or number takes, in px for lengths: 2^25 - 1,
// what Chromium's layout units saturate at. Bigger values (and the infinity a
// long digit string parses to) are clamped to it, as browsers do, so layout
// and painting only see finite sizes.
MAX_LENGTH :: 33554431

// The largest font size, in px (Blink's limit): bigger sizes compute to it.
MAX_FONT_SIZE :: 10000
@(private)
MIN_FONT_SIZE :: 1.0 / 1024 // smaller is 0: text measures in font units, and spacing over such a unit is infinite

@(private)
limit_font_size :: proc(px: f32) -> f32 {
	return min(px, MAX_FONT_SIZE) if px >= MIN_FONT_SIZE else 0
}

// `x` limited to ±MAX_LENGTH (NaN becomes 0).
@(private)
clamp_length :: #force_inline proc(x: f32) -> f32 {
	if x != x do return 0
	return clamp(x, -MAX_LENGTH, MAX_LENGTH)
}

// The number of token `t` for a property that takes an integer in [lo, hi]:
// a calc() result is rounded to one (a half up) and clamped to the range
// (CSS Values 4), a written number is as it is.
@(private)
calc_integer :: #force_inline proc(t: css.Token, lo, hi: f64) -> f64 {
	return clamp(math.floor(t.num + 0.5), lo, hi) if t.text == "calc" else t.num
}

// Whether `n` is a whole number in [lo, hi]: checked before any integer cast,
// which is undefined (and traps on the web) for NaN and out of range values.
@(private)
is_integer :: #force_inline proc(n, lo, hi: f64) -> bool {
	return n >= lo && n <= hi && n == math.floor(n)
}

// `n` em at font size `fs`, in px.
@(private)
em_px :: #force_inline proc(n, fs: f32) -> f32 {
	return clamp_length(n * fs)
}

// `word` as the whole value of `props`, when it is one of the CSS-wide
// keywords (`taken`).
@(private)
parse_css_wide :: proc(word: string, props: []Prop, out: ^[dynamic]Prop_Value) -> (taken: bool, err: string) {
	switch word {
	case "inherit": for p in props do append(out, Prop_Value{p, Global.Inherit})
	case "initial": for p in props do append(out, Prop_Value{p, Global.Initial})
	case "unset":   for p in props do append(out, Prop_Value{p, Global.Inherit if .Inherited in PROP_INFO[p].flags else Global.Initial})
	case "revert", "revert-layer":
		return true, fmt.tprintf("'%s' is not supported (use inherit, initial or unset)", word)
	case: return false, ""
	}
	return true, ""
}

// The px in one of the absolute unit `unit` (CSS Values: 96 to the inch),
// but px itself.
@(private)
absolute_unit :: proc(unit: string) -> (px: f64, ok: bool) {
	switch unit {
	case "in": return 96, true
	case "cm": return 96 / 2.54, true
	case "mm": return 96 / 25.4, true
	case "q":  return 96 / 101.6, true
	case "pt": return 96.0 / 72, true
	case "pc": return 16, true
	}
	return
}

// A border or outline width: a length (not negative), or thin (1px), medium
// (3px) or thick (5px).
@(private)
parse_line_width :: proc(c: Component, name: string) -> (Length, string) {
	if c.tok.kind == .Ident {
		switch c.tok.text {
		case "thin":   return {1, .Px}, ""
		case "medium": return {3, .Px}, ""
		case "thick":  return {5, .Px}, ""
		}
	}
	return parse_length(c, name, {})
}

@(private)
parse_number :: proc(c: Component, name: string, lo, hi: f32) -> (f32, string) {
	if c.tok.kind != .Number do return 0, fmt.tprintf("invalid value %s for '%s' (expected a number)", css.token_string(c.tok), name)
	n := clamp_length(f32(c.tok.num))
	if c.tok.text == "calc" do return clamp(n, lo, hi), "" // an expression's result is clamped to what the property takes
	if n < lo || n > hi do return 0, fmt.tprintf("value %v for '%s' is out of range [%v, %v]", n, name, lo, hi)
	return n, ""
}

@(private)
parse_length :: proc(c: Component, name: string, allow: Length_Allows) -> (Length, string) {
	t := c.tok
	l: Length
	#partial switch t.kind {
	case .Dimension:
		switch t.unit {
		case "px":   l = {clamp_length(f32(t.num)), .Px}
		case "em":   l = {clamp_length(f32(t.num)), .Em}
		case "rem":  l = {clamp_length(f32(t.num)), .Rem}
		case "vw":   l = {clamp_length(f32(t.num)), .Vw}
		case "vh":   l = {clamp_length(f32(t.num)), .Vh}
		case "vmin": l = {clamp_length(f32(t.num)), .Vmin}
		case "vmax": l = {clamp_length(f32(t.num)), .Vmax}
		case CALC_UNIT: return calc_length(parsing_ui(), t, name, allow)
		case:
			if px, abs := absolute_unit(t.unit); abs {
				l = {clamp_length(f32(t.num * px)), .Px}
				break
			}
			u, ok := cq_unit(t.unit)
			if !ok do return {}, fmt.tprintf("unsupported unit '%s' in '%s' (use px, em, rem, vw, vh, vmin, vmax, cqw, cqh, cqi, cqb, cqmin, cqmax, in, cm, mm, q, pt, pc or %%)", t.unit, name)
			l = {clamp_length(f32(t.num)), u}
			parsing_ui().container_queries.units = true
		}
	case .Number:
		if t.num != 0 do return {}, fmt.tprintf("missing unit in '%s' (did you mean '%vpx'?)", name, t.num)
		l = {0, .Px}
	case .Percentage:
		if .Percent not_in allow do return {}, fmt.tprintf("percentages are not supported in '%s'", name)
		l = {clamp_length(f32(t.num)), .Percent}
	case .Ident:
		if t.text == "auto" && .Auto in allow do return {}, ""
		if t.text == "none" && .None in allow do return {}, ""
		if .Intrinsic in allow {
			switch t.text {
			case "min-content": return {INTRINSIC_MIN, .Auto}, ""
			case "max-content": return {INTRINSIC_MAX, .Auto}, ""
			case "fit-content": return {INTRINSIC_FIT, .Auto}, ""
			case "content":     if name == "flex-basis" || name == "flex" do return {INTRINSIC_MAX, .Auto}, ""
			}
		}
		return {}, fmt.tprintf("invalid value '%s' for '%s'", t.text, name)
	case:
		return {}, fmt.tprintf("invalid value %s for '%s' (expected a length)", css.token_string(t), name)
	}
	if l.value < 0 && .Negative not_in allow {
		if t.text == "calc" do l.value = 0 // an expression's result is clamped to what the property takes
		else do return {}, fmt.tprintf("negative value in '%s'", name)
	}
	return l, ""
}

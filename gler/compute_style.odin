package gler

import "base:intrinsics"
import "core:mem"
import raster "raster"

@(private)
initial_style :: proc(kind: Kind) -> Style {
	return Style {
		direction    = .Row if kind == .Row || kind == .Tab_List else .Column,
		flex_shrink  = 1,
		align_items  = .Stretch,
		justify_items = .Stretch,
		align_self   = .Auto,
		color        = {0, 0, 0, 255},
		opacity      = 1,
		font_weight  = 400,
		font_size    = 16,
		tab_size     = {8, .Auto},
		font_stretch = 100,
		accent_color = {47, 111, 237, 89}, // 35% blue: readable selection on light and dark
		outline_width = 3,                 // medium
		// The pooled values (transform, border-image sizes, object-position)
		// are their initial records at index 0.
	}
}

// What `rem`, viewport and container units resolve against while styles
// are computed.
@(private)
Unit_Base :: struct {
	root_font:     f32,    // rem: the root's font size (the initial 16px for its own font-size)
	viewport:      [2]f32, // vw, vh: the window
	used_viewport: bool,   // some value used vw/vh/vmin/vmax: a resize restyles
	// Container units (cq_px, container.odin) of the element being computed:
	// the first node that can be their container (its parent; its own node
	// for a pseudo-element), whether its writing mode is vertical (cqi,
	// cqb), and the sizes found along x and y, once asked.
	cq_from:       u32,
	cq_vertical:   bool,
	cq_found:      [2]bool,
	cq_size:       [2]f32,
}

// `l` with rem, viewport and container units turned into px; em and %
// stay. A calc() expression resolves whole (`fs` is its em): to px, or to a
// computed one that still depends on a percentage.
@(private)
resolve_units :: proc(ui: ^UI, l: Length, fs: f32) -> Length {
	u := &ui.units
	#partial switch l.unit {
	case .Calc:
		return calc_compute(ui, l, fs)
	case .Rem:
		return {em_px(l.value, u.root_font), .Px}
	case .Cqw, .Cqh, .Cqi, .Cqb, .Cqmin, .Cqmax:
		return {cq_px(ui, l.value, l.unit), .Px}
	case .Vw, .Vh, .Vmin, .Vmax:
		u.used_viewport = true
		v := u.viewport
		base := v.x
		#partial switch l.unit {
		case .Vh:   base = v.y
		case .Vmin: base = min(v.x, v.y)
		case .Vmax: base = max(v.x, v.y)
		}
		return {clamp_length(l.value * base / 100), .Px}
	}
	return l
}

// Computes a node's style from its specified values (nil = not set). The
// values stay as they are: rem and viewport units resolve on a copy. It
// starts from the parent's values of the inherited properties (INHERITED_WORDS,
// from PROP_INFO); what else reads the parent's style (`inherit`, text
// decorations) is here and in `apply_value`, and the animation tick
// (`tick_restyles`) relies on that being all. `set` holds the properties
// that have a specified value, and `order` says when each
// was declared (read where one is): logical properties
// become physical ones by it (logical.odin).
@(private)
compute_style :: proc(ui: ^UI, kind: Kind, specified: ^[Prop]^Value, set: ^Prop_Set, parent: ^Style, order: ^[Prop]u32) -> Style {
	initial := initial_style(kind)
	s := initial
	if parent != nil {
		from, to := (^Style_Words)(parent), (^Style_Words)(&s)
		for mask, w in INHERITED_WORDS do to[w] = to[w] &~ mask | from[w] & mask
	}
	if lists_logical(set^) do map_logical(ui, &s, specified, set, order, parent, &initial)
	// Container units read the writing mode (cqi, cqb): it goes first.
	if v := specified[.Writing_Mode]; v != nil do apply_specified(ui, &s, .Writing_Mode, v, parent, &initial)
	ui.units.cq_vertical = is_vertical(s.writing_mode)

	// font-size first (em units depend on it), then color (currentcolor depends on it).
	if v := specified[.Font_Size]; v != nil do apply_specified(ui, &s, .Font_Size, v, parent, &initial)
	// The root's own font-size takes rem as the initial size; its other
	// properties (and every other node) take it as the root's font size.
	if kind == .Root && parent == nil do ui.units.root_font = s.font_size
	if v := specified[.Color]; v != nil do apply_specified(ui, &s, .Color, v, parent, &initial)
	for word, w in set.bits do for bits := word; bits != 0; bits &= bits - 1 {
		prop := Prop(64 * w + int(intrinsics.count_trailing_zeros(bits)))
		if prop != .Font_Size && prop != .Color do apply_specified(ui, &s, prop, specified[prop], parent, &initial)
	}
	for p, k in BORDER_COLOR_PROPS do if specified[p] == nil do s.border_colors[k] = s.color
	if specified[.Caret_Color] == nil do s.caret_color = s.color
	if specified[.Outline_Color] == nil do s.outline_color = s.color
	if specified[.Text_Decoration_Color] == nil do s.decoration.color = s.color
	// Which of them are currentcolor (unset, `currentcolor`, `initial`):
	// they follow an animated `color` (current_colors_follow).
	s.current_colors = {}
	is_current :: proc(v: ^Value, c: Current_Color, parent: ^Style) -> bool {
		if v == nil do return true
		if k, ok := v^.(Keyword); ok do return k == CURRENT_COLOR
		if g, ok := v^.(Global); ok do return g == .Initial || parent == nil || c in parent.current_colors
		return false
	}
	for p, k in BORDER_COLOR_PROPS do if is_current(specified[p], Current_Color(k), parent) do s.current_colors += {Current_Color(k)}
	if is_current(specified[.Caret_Color], .Caret, parent) do s.current_colors += {.Caret}
	if is_current(specified[.Outline_Color], .Outline, parent) do s.current_colors += {.Outline}
	if is_current(specified[.Text_Decoration_Color], .Decoration, parent) do s.current_colors += {.Decoration}
	decorations_in_effect(ui, &s, parent)
	// An inherited currentcolor shadow takes this element's color (CSS keeps
	// currentcolor in the computed value).
	if s.text_shadows != 0 {
		l := ui.pools.shadows.items[s.text_shadows]
		recolored := false
		for &sh in l.items[:l.count] do if sh.current && sh.color != s.color {
			sh.color = s.color
			recolored = true
		}
		if recolored do s.text_shadows = intern_shadows(ui, l)
	}
	for st, k in s.border_styles do if st == .None || st == .Hidden do s.border_width[k] = 0
	if s.outline_style == .None do s.outline_width = 0
	// CSS: visible next to a non-visible axis computes to auto.
	for axis in 0 ..< 2 {
		if s.overflow[axis] == .Visible && s.overflow[1 - axis] != .Visible do s.overflow[axis] = .Auto
	}
	return s
}

// Applies specified value `v` with its rem and viewport units resolved
// (they do not depend on the node), on a copy: the value stays as it is.
// (`apply_value` resolves those of the large values, which it copies.)
@(private)
apply_specified :: proc(ui: ^UI, s: ^Style, prop: Prop, v: ^Value, parent, initial: ^Style) {
	fs := s.font_size
	if prop == .Font_Size do fs = parent.font_size if parent != nil else initial.font_size // its em is the parent's
	#partial switch x in v^ {
	case Length:
		if x.unit < .Rem do break
		apply_value(ui, s, prop, resolve_units(ui, x, fs), parent, initial)
		return
	case Length_Pair:
		r := x
		for &l in r do l = resolve_units(ui, l, fs)
		apply_value(ui, s, prop, r, parent, initial)
		return
	}
	apply_value(ui, s, prop, v^, parent, initial)
}

// The decorations a box's text shows: its in-flow parent's (CSS propagates
// them, each in its own color), then its own.
@(private)
decorations_in_effect :: proc(ui: ^UI, s: ^Style, parent: ^Style) {
	s.decorations = 0
	if parent != nil && s.position != .Absolute && s.position != .Fixed do s.decorations = parent.decorations
	if s.decoration.lines != {} {
		l := ui.pools.decorations.items[s.decorations]
		if l.count == MAX_DECORATIONS {
			copy(l.items[:], l.items[1:])
			l.count -= 1
		}
		l.items[l.count] = s.decoration
		l.count += 1
		s.decorations = intern_decorations(ui, l)
	}
}

@(private)
apply_value :: proc(ui: ^UI, s: ^Style, prop: Prop, v: Value, parent, initial: ^Style) {
	if g, is_global := v.(Global); is_global {
		src := initial
		if g == .Inherit && parent != nil do src = parent
		copy_prop(ui, s, src, prop)
		// The initial value of these colors is currentcolor, not transparent,
		// and a parent's currentcolor inherits as the keyword: this element's.
		current := Current_Colors{.Border_Top, .Border_Right, .Border_Bottom, .Border_Left, .Caret, .Outline, .Decoration} if src == initial else src.current_colors
		#partial switch prop {
		case .Border_Top_Color:      if .Border_Top in current do s.border_colors[0] = s.color
		case .Border_Right_Color:    if .Border_Right in current do s.border_colors[1] = s.color
		case .Border_Bottom_Color:   if .Border_Bottom in current do s.border_colors[2] = s.color
		case .Border_Left_Color:     if .Border_Left in current do s.border_colors[3] = s.color
		case .Caret_Color:           if .Caret in current do s.caret_color = s.color
		case .Outline_Color:         if .Outline in current do s.outline_color = s.color
		case .Text_Decoration_Color: if .Decoration in current do s.decoration.color = s.color
		}
		return
	}
	px :: proc(v: Value, font_size: f32) -> f32 {
		l := v.(Length)
		return em_px(l.value, font_size) if l.unit == .Em else l.value
	}
	// A padding or margin: px, or a percentage (of the containing block's
	// width, resolved at layout), or auto (margins), or a calc() that is
	// not `px + %` with both parts positive in a padding (an expression,
	// resolved at layout, where a negative result is 0).
	edge :: proc(ui: ^UI, v: Value, font_size: f32, padding: bool) -> (px_value, pct: f32, auto: bool, calc: u32) {
		l := v.(Length)
		#partial switch l.unit {
		case .Percent: return 0, l.value, false, 0
		case .Auto:    return 0, 0, true, 0
		case .Calc:
			if lpx, lpct, ok := calc_linear(ui, l); ok && (!padding || (lpx >= 0 && lpct >= 0)) do return lpx, lpct, false, 0
			return 0, 0, false, u32(l.value)
		}
		return em_px(l.value, font_size) if l.unit == .Em else l.value, 0, false, 0
	}
	// A gap: px, or a percentage stored negated (gap_along).
	// A calc() is an expression, resolved at layout (edge_calc).
	gap_value :: proc(v: Value, font_size: f32) -> (g: f32, calc: u32) {
		l := v.(Length)
		#partial switch l.unit {
		case .Percent: return -l.value, 0
		case .Calc:    return 0, u32(l.value)
		}
		return em_px(l.value, font_size) if l.unit == .Em else l.value, 0
	}
	len_value :: proc(v: Value, font_size: f32) -> Length {
		l := v.(Length)
		if l.unit == .Em do return {em_px(l.value, font_size), .Px}
		return l
	}
	pair_value :: proc(v: Value, font_size: f32) -> Length_Pair {
		p := v.(Length_Pair)
		for &l in p do if l.unit == .Em do l = {em_px(l.value, font_size), .Px}
		return p
	}
	color_value :: proc(ui: ^UI, v: Value, current: Color) -> Color {
		if k, ok := v.(Keyword); ok && k == CURRENT_COLOR do return current
		if d, ok := v.(^Deferred_Color); ok do return eval_deferred_color(ui, d, current)
		return v.(Color)
	}
	fs := s.font_size
	switch prop {
	case .Display:                    s.display = Display(v.(Keyword))
	case .Flex_Direction:             s.direction = Direction(v.(Keyword))
	case .Width:                      s.width = len_value(v, fs)
	case .Height:                     s.height = len_value(v, fs)
	case .Min_Width:                  s.min_width = len_value(v, fs)
	case .Min_Height:                 s.min_height = len_value(v, fs)
	case .Max_Width:                  s.max_width = len_value(v, fs)
	case .Max_Height:                 s.max_height = len_value(v, fs)
	case .Flex_Grow:                  s.flex_grow = v.(f32)
	case .Flex_Shrink:                s.flex_shrink = v.(f32)
	case .Flex_Basis:                 s.flex_basis = len_value(v, fs)
	case .Padding_Top:                s.padding[0], s.padding_pct[0], _, s.edge_calc[0] = edge(ui, v, fs, true)
	case .Padding_Right:              s.padding[1], s.padding_pct[1], _, s.edge_calc[1] = edge(ui, v, fs, true)
	case .Padding_Bottom:             s.padding[2], s.padding_pct[2], _, s.edge_calc[2] = edge(ui, v, fs, true)
	case .Padding_Left:               s.padding[3], s.padding_pct[3], _, s.edge_calc[3] = edge(ui, v, fs, true)
	case .Margin_Top:                 s.margin[0], s.margin_pct[0], s.margin_auto[0], s.edge_calc[4] = edge(ui, v, fs, false)
	case .Margin_Right:               s.margin[1], s.margin_pct[1], s.margin_auto[1], s.edge_calc[5] = edge(ui, v, fs, false)
	case .Margin_Bottom:              s.margin[2], s.margin_pct[2], s.margin_auto[2], s.edge_calc[6] = edge(ui, v, fs, false)
	case .Margin_Left:                s.margin[3], s.margin_pct[3], s.margin_auto[3], s.edge_calc[7] = edge(ui, v, fs, false)
	case .Row_Gap:                    s.gap[0], s.edge_calc[8] = gap_value(v, fs)
	case .Column_Gap:                 s.gap[1], s.edge_calc[9] = gap_value(v, fs)
	case .Align_Items:                s.align_items = Align(v.(Keyword))
	case .Justify_Items:              s.justify_items = Align(v.(Keyword))
	case .Justify_Self:               s.justify_self = Align(v.(Keyword))
	case .Box_Sizing:                 s.box_sizing = Box_Sizing(v.(Keyword))
	case .Order:                      s.order = i32(v.(f32))
	case .Aspect_Ratio:
		r := v.(f32)
		s.aspect_ratio, s.aspect_auto = abs(r), r < 0
	case .Object_Position:            s.object_position = intern_position(ui, computed_position(ui, ([2]Bg_Offset)(v.(^Object_Position)^), fs))
	case .Pointer_Events:             s.pointer_events = Pointer_Events(v.(Keyword))
	case .Isolation:                  s.isolate = v.(Keyword) == 1
	case .Mix_Blend_Mode:             s.blend = raster.Blend_Mode(v.(Keyword))
	case .Will_Change:                s.will_change = u8(v.(Keyword))
	case .Filter, .Backdrop_Filter:
		specs := v.(^Filter_Specs)^
		for &op in specs.ops[:specs.count] do for &l in op.lengths do l = resolve_units(ui, l, fs)
		ref := intern_filters(ui, filters_px(specs, fs, s.color))
		if prop == .Filter do s.filter = ref
		else do s.backdrop_filter = ref
	case .Clip_Path:                  s.clip_path = computed_clip_shape(ui, v.(Clip_Ref), fs)
	case .Mask_Image:                 s.mask_image = computed_bg_list(ui, v.(Bg_Ref), fs)
	case .Mask_Mode:                  s.mask_mode = v.(Bg_Ref)
	case .Mask_Repeat:                s.mask_repeat = v.(Bg_Ref)
	case .Mask_Position:              s.mask_position = computed_bg_list(ui, v.(Bg_Ref), fs)
	case .Mask_Size:                  s.mask_size = computed_bg_list(ui, v.(Bg_Ref), fs)
	case .Mask_Origin:                s.mask_origin = v.(Bg_Ref)
	case .Mask_Clip:                  s.mask_clip = v.(Bg_Ref)
	case .Mask_Composite:             s.mask_composite = v.(Bg_Ref)
	case .Resize:                     s.resize = Resize(v.(Keyword))
	case .Field_Sizing:               s.field_sizing = Field_Sizing(v.(Keyword))
	case .Scroll_Behavior:            s.scroll_behavior = Scroll_Behavior(v.(Keyword))
	case .Border_Image_Source:        s.border_image = computed_bg_list(ui, v.(Bg_Ref), fs)
	case .Border_Image_Slice, .Border_Image_Width, .Border_Image_Outset:
		b := style_border_image(ui, s)^
		sides := v.(^Border_Image_Sides)^
		for &l in sides.lengths do l = resolve_units(ui, l, fs)
		#partial switch prop {
		case .Border_Image_Slice: b.slice = sides
		case .Border_Image_Width: b.width = bi_px(sides, fs)
		case:                     b.outset = bi_px(sides, fs)
		}
		s.border_image_sizes = intern_border_image(ui, b)
	case .Border_Image_Repeat:
		k := u8(v.(Keyword))
		s.border_image_repeat = {Image_Repeat(k & 15), Image_Repeat(k >> 4)}
	case .Grid_Template_Columns:      s.grid_template[0] = computed_grid_list(ui, v.(Grid_Ref), fs)
	case .Grid_Template_Rows:         s.grid_template[1] = computed_grid_list(ui, v.(Grid_Ref), fs)
	case .Grid_Auto_Columns:          s.grid_auto[0] = computed_grid_list(ui, v.(Grid_Ref), fs)
	case .Grid_Auto_Rows:             s.grid_auto[1] = computed_grid_list(ui, v.(Grid_Ref), fs)
	case .Grid_Template_Areas:        s.grid_areas = v.(Grid_Ref)
	case .Grid_Auto_Flow:             s.grid_flow = transmute(Grid_Flows)u8(v.(Keyword))
	case .Grid_Column_Start:          s.grid_lines[0][0] = v.(Grid_Line)
	case .Grid_Column_End:            s.grid_lines[0][1] = v.(Grid_Line)
	case .Grid_Row_Start:             s.grid_lines[1][0] = v.(Grid_Line)
	case .Grid_Row_End:               s.grid_lines[1][1] = v.(Grid_Line)
	case .Align_Self:                 s.align_self = Align(v.(Keyword))
	case .Justify_Content:            s.justify = Justify(v.(Keyword))
	case .Background_Color:           s.background = color_value(ui, v, s.color)
	case .Color:                      s.color = color_value(ui, v, parent.color if parent != nil else initial.color)
	case .Border_Top_Color:           s.border_colors[0] = color_value(ui, v, s.color)
	case .Border_Right_Color:         s.border_colors[1] = color_value(ui, v, s.color)
	case .Border_Bottom_Color:        s.border_colors[2] = color_value(ui, v, s.color)
	case .Border_Left_Color:          s.border_colors[3] = color_value(ui, v, s.color)
	case .Border_Top_Style:           s.border_styles[0] = Border_Style(v.(Keyword))
	case .Border_Right_Style:         s.border_styles[1] = Border_Style(v.(Keyword))
	case .Border_Bottom_Style:        s.border_styles[2] = Border_Style(v.(Keyword))
	case .Border_Left_Style:          s.border_styles[3] = Border_Style(v.(Keyword))
	case .Border_Top_Width:           s.border_width[0] = px(v, fs)
	case .Border_Right_Width:         s.border_width[1] = px(v, fs)
	case .Border_Bottom_Width:        s.border_width[2] = px(v, fs)
	case .Border_Left_Width:          s.border_width[3] = px(v, fs)
	case .Border_Top_Left_Radius:     set_corner(ui, s, 0, pair_value(v, fs))
	case .Border_Top_Right_Radius:    set_corner(ui, s, 1, pair_value(v, fs))
	case .Border_Bottom_Right_Radius: set_corner(ui, s, 2, pair_value(v, fs))
	case .Border_Bottom_Left_Radius:  set_corner(ui, s, 3, pair_value(v, fs))
	case .Opacity:                    s.opacity = v.(f32)
	case .Font_Family:                s.font = Font_Id(v.(Keyword))
	case .Font_Weight:                s.font_weight = u16(v.(f32))
	case .Text_Align:                 s.text_align = Text_Align(v.(Keyword))
	case .Direction:                  s.text_dir = Text_Direction(v.(Keyword))
	case .Caret_Color:                s.caret_color = color_value(ui, v, s.color)
	case .Accent_Color:               s.accent_color = color_value(ui, v, s.color)
	case .Outline_Width:              s.outline_width = px(v, fs)
	case .Outline_Style:              s.outline_style = Border_Style(v.(Keyword))
	case .Outline_Color:              s.outline_color = color_value(ui, v, s.color)
	case .Outline_Offset:             s.outline_offset = px(v, fs)
	case .User_Select:                s.user_select = User_Select(v.(Keyword))
	case .Color_Scheme:               s.color_scheme = transmute(Color_Schemes)u8(v.(Keyword))
	case .Overflow_X:                 s.overflow[0] = Overflow(v.(Keyword))
	case .Overflow_Y:                 s.overflow[1] = Overflow(v.(Keyword))
	case .White_Space:                s.white_space = White_Space(v.(Keyword))
	case .Overflow_Wrap:              s.overflow_wrap = Overflow_Wrap(v.(Keyword))
	case .Cursor:
		switch x in v {
		case Cursor_Value: s.cursor, s.cursor_image = x.keyword, x.images
		case Length, f32, Color, Keyword, Global, Anim_Ref, ^Shadow_Specs, ^Transform_List, Length_Pair, Bg_Ref, Grid_Ref, Grid_Line, ^Object_Position, ^Border_Image_Sides, ^Filter_Specs, Clip_Ref, Feature_Ref, Variation_Ref, Content_Ref, Counter_Ref, Quotes_Ref, Container_Name_Ref, ^Deferred_Color:
			s.cursor, s.cursor_image = Cursor(v.(Keyword)), 0
		}
	case .Object_Fit:                 s.object_fit = Object_Fit(v.(Keyword))
	case .Transition_Property:        s.transition_property = v.(Anim_Ref)
	case .Transition_Duration:        s.transition_duration = v.(Anim_Ref)
	case .Transition_Timing_Function: s.transition_timing = v.(Anim_Ref)
	case .Transition_Delay:           s.transition_delay = v.(Anim_Ref)
	case .Animation_Name:             s.animation_name = v.(Anim_Ref)
	case .Animation_Duration:         s.animation_duration = v.(Anim_Ref)
	case .Animation_Timing_Function:  s.animation_timing = v.(Anim_Ref)
	case .Animation_Delay:            s.animation_delay = v.(Anim_Ref)
	case .Animation_Iteration_Count:  s.animation_count = v.(Anim_Ref)
	case .Animation_Direction:        s.animation_direction = v.(Anim_Ref)
	case .Animation_Fill_Mode:        s.animation_fill = v.(Anim_Ref)
	case .Animation_Play_State:       s.animation_state = v.(Anim_Ref)
	case .Leave_Animation:            s.leave_animation = v.(Anim_Ref)
	case .Background_Image:           s.bg_image = computed_bg_list(ui, v.(Bg_Ref), fs)
	case .Background_Size:            s.bg_size = computed_bg_list(ui, v.(Bg_Ref), fs)
	case .Background_Position:        s.bg_position = computed_bg_list(ui, v.(Bg_Ref), fs)
	case .Background_Repeat:          s.bg_repeat = v.(Bg_Ref)
	case .Background_Origin:          s.bg_origin = v.(Bg_Ref)
	case .Background_Clip:            s.bg_clip = v.(Bg_Ref)
	case .Background_Attachment:      s.bg_attachment = v.(Bg_Ref)
	case .Visibility:                 s.visibility = Visibility(v.(Keyword))
	case .Text_Overflow:              s.text_overflow = Text_Overflow(v.(Keyword))
	case .Flex_Wrap:                  s.wrap = Flex_Wrap(v.(Keyword))
	case .Align_Content:              s.align_content = Align_Content(v.(Keyword))
	case .Font_Style:
		switch x in v {
		case Keyword:
			s.font_style, s.oblique_angle = Font_Style(x), DEFAULT_OBLIQUE
			if s.font_style == .Right do s.oblique_angle = -DEFAULT_OBLIQUE
		case f32:     s.font_style, s.oblique_angle = .Oblique, x
		case Length, Color, Global, Anim_Ref, ^Shadow_Specs, ^Transform_List, Length_Pair, Bg_Ref, Cursor_Value, Grid_Ref, Grid_Line, ^Object_Position, ^Border_Image_Sides, ^Filter_Specs, Clip_Ref, Feature_Ref, Variation_Ref, Content_Ref, Counter_Ref, Quotes_Ref, Container_Name_Ref, ^Deferred_Color:
		}
	case .Font_Variant_Numeric:       s.font_numeric = transmute(Numeric_Variants)u8(v.(Keyword))
	case .Font_Stretch:               s.font_stretch = v.(f32)
	case .Font_Variant_Ligatures:     s.font_ligatures = transmute(Ligatures)u8(v.(Keyword))
	case .Font_Variant_Caps:          s.font_caps = Font_Caps(v.(Keyword))
	case .Font_Variant_East_Asian:    s.font_east_asian = u8(v.(Keyword))
	case .Font_Variant_Position:      s.font_position = Font_Position(v.(Keyword))
	case .Font_Feature_Settings:      s.font_features = v.(Feature_Ref)
	case .Font_Variation_Settings:    s.font_variations = v.(Variation_Ref)
	case .Font_Optical_Sizing:        s.font_optical = Font_Optical(v.(Keyword))
	case .Letter_Spacing:             s.letter_spacing = px(v, fs)
	case .Word_Spacing:               s.word_spacing = px(v, fs)
	case .Tab_Size:
		l := v.(Length)
		s.tab_size = l if l.unit == .Auto else Length{px(v, fs), .Px}
	case .Text_Transform:             s.text_transform = Text_Transform(v.(Keyword))
	case .Text_Indent:                s.text_indent = len_value(v, fs)
	case .Word_Break:                 s.word_break = Word_Break(v.(Keyword))
	case .Hyphens:                    s.hyphens = Hyphens(v.(Keyword))
	case .Writing_Mode:               s.writing_mode = Writing_Mode(v.(Keyword))
	case .Text_Orientation:           s.text_orientation = Text_Orientation(v.(Keyword))
	case .Content:                    s.content = v.(Content_Ref)
	case .Quotes:                     s.quotes = v.(Quotes_Ref)
	case .Counter_Reset:              s.counter_reset = v.(Counter_Ref)
	case .Counter_Increment:          s.counter_increment = v.(Counter_Ref)
	case .Counter_Set:                s.counter_set = v.(Counter_Ref)
	case FIRST_LOGICAL ..= LAST_LOGICAL: // set the physical ones (map_logical)
	case .Container_Type:             s.container_type = Container_Type(v.(Keyword))
	case .Container_Name:             s.container_name = v.(Container_Name_Ref)
	case .Line_Clamp:                 s.line_clamp = i32(v.(f32))
	case .Text_Align_Last:            s.text_align_last = Text_Align_Last(v.(Keyword))
	case .Text_Decoration_Line:       s.decoration.lines = transmute(Decoration_Lines)u8(v.(Keyword))
	case .Text_Decoration_Style:      s.decoration.style = Decoration_Style(v.(Keyword))
	case .Text_Decoration_Color:      s.decoration.color = color_value(ui, v, s.color)
	case .Text_Decoration_Thickness:  s.decoration.thickness = len_value(v, fs)
	case .Transform, .Translate, .Rotate, .Scale, .Transform_Origin:
		t := style_transform(ui, s)^
		#partial switch prop {
		case .Transform:
			t.list = v.(^Transform_List)^
			for &op in t.list.ops[:t.list.count] do if op.kind == .Translate {
				for a in 0 ..< 2 {
					l := resolve_units(ui, {op.v[a], op.units[a]}, fs)
					op.v[a], op.units[a] = l.value, l.unit
				}
			}
			for &op in t.list.ops[:t.list.count] do for a in 0 ..< 2 {
				if op.kind == .Translate && op.units[a] == .Em do op.v[a], op.units[a] = em_px(op.v[a], fs), .Px
			}
		case .Translate:
			p := v.(Length_Pair)
			t.translate = {len_value(p[0], fs), len_value(p[1], fs)}
		case .Rotate: t.rotate = v.(f32)
		case .Scale:  t.scale = {v.(Length_Pair)[0].value, v.(Length_Pair)[1].value}
		case:
			p := v.(Length_Pair)
			t.origin = {len_value(p[0], fs), len_value(p[1], fs)}
		}
		s.transform = intern_transform(ui, t)
	case .Box_Shadow, .Text_Shadow:
		specs := v.(^Shadow_Specs)^
		for k in 0 ..< int(specs.count) do for &l in specs.items[k].lengths do l = resolve_units(ui, l, fs)
		em :: proc(l: Length, fs: f32) -> f32 {
			return em_px(l.value, fs) if l.unit == .Em else l.value
		}
		list := Shadow_List{count = specs.count}
		for k in 0 ..< int(specs.count) {
			sp := &specs.items[k]
			l := sp.lengths
			list.items[k] = Shadow {
				offset  = {em(l[0], fs), em(l[1], fs)},
				blur    = em(l[2], fs),
				spread  = em(l[3], fs),
				color   = s.color if sp.current else sp.color,
				inset   = sp.inset,
				current = sp.current,
			}
		}
		shadow_ref(s, prop)^ = intern_shadows(ui, list)
	case .Scrollbar_Width:            s.scrollbar_width = Scrollbar_Width(v.(Keyword))
	case .Scrollbar_Thumb:            s.scrollbar_thumb = color_value(ui, v, s.color)
	case .Scrollbar_Track:            s.scrollbar_track = color_value(ui, v, s.color)
	case .Position:                   s.position = Position(v.(Keyword))
	case .Top:                        s.inset[0] = len_value(v, fs)
	case .Right:                      s.inset[1] = len_value(v, fs)
	case .Bottom:                     s.inset[2] = len_value(v, fs)
	case .Left:                       s.inset[3] = len_value(v, fs)
	case .Z_Index:
		if n, ok := v.(f32); ok {
			s.z_index, s.has_z = i32(clamp(n, -2147483520, 2147483520)), true // f32 rounds 2^31 - 1 up to 2^31
		} else {
			s.z_index, s.has_z = 0, false
		}
	case .Font_Size:
		parent_fs := parent.font_size if parent != nil else initial.font_size
		l := v.(Length)
		switch l.unit {
		case .Px:      s.font_size = l.value
		case .Em:      s.font_size = l.value * parent_fs
		case .Percent: s.font_size = l.value * parent_fs / 100
		case .Auto:    s.font_size = parent_fs
		case .Calc:    s.font_size = calc_px(ui, l, parent_fs)
		case .Rem, .Vw, .Vh, .Vmin, .Vmax, .Cqw, .Cqh, .Cqi, .Cqb, .Cqmin, .Cqmax: // resolved to px by compute_style
		}
		s.font_size = limit_font_size(s.font_size)
	case .Line_Height:
		// Numbers stay factors (unit Em) so children scale them with their own
		// font size; lengths resolve to px here, as in CSS.
		switch x in v {
		case Keyword: s.line_height = {}
		case f32:     s.line_height = {x, .Em}
		case Length:
			switch x.unit {
			case .Px:      s.line_height = {x.value, .Px}
			case .Em:      s.line_height = {em_px(x.value, fs), .Px}
			case .Percent: s.line_height = {clamp_length(x.value * fs / 100), .Px}
			case .Auto:    s.line_height = {}
			case .Calc:    s.line_height = {calc_px(ui, x, fs), .Px}
			case .Rem, .Vw, .Vh, .Vmin, .Vmax, .Cqw, .Cqh, .Cqi, .Cqb, .Cqmin, .Cqmax: // resolved to px by compute_style
			}
		case Color, Global, Anim_Ref, ^Shadow_Specs, ^Transform_List, Length_Pair, Bg_Ref, Cursor_Value, Grid_Ref, Grid_Line, ^Object_Position, ^Border_Image_Sides, ^Filter_Specs, Clip_Ref, Feature_Ref, Variation_Ref, Content_Ref, Counter_Ref, Quotes_Ref, Container_Name_Ref, ^Deferred_Color:
		}
	}
}

// Sets corner `k`'s radii of `s`.
@(private)
set_corner :: proc(ui: ^UI, s: ^Style, k: int, p: Length_Pair) {
	r := style_radius(ui, s)^
	p := p
	if mem.compare_ptrs(&r[k], &p, size_of(p)) == 0 do return
	r[k] = p
	s.radius = intern_radius(ui, r)
}

// Copies property `prop` of `src` into `dst`. Properties sharing a record
// with others (border-image sizes, transforms, corner radii) intern a new one.
@(private)
copy_prop :: proc(ui: ^UI, dst, src: ^Style, prop: Prop) {
	switch prop {
	case .Display:                    dst.display = src.display
	case .Flex_Direction:             dst.direction = src.direction
	case .Width:                      dst.width = src.width
	case .Height:                     dst.height = src.height
	case .Min_Width:                  dst.min_width = src.min_width
	case .Min_Height:                 dst.min_height = src.min_height
	case .Max_Width:                  dst.max_width = src.max_width
	case .Max_Height:                 dst.max_height = src.max_height
	case .Flex_Grow:                  dst.flex_grow = src.flex_grow
	case .Flex_Shrink:                dst.flex_shrink = src.flex_shrink
	case .Flex_Basis:                 dst.flex_basis = src.flex_basis
	case .Padding_Top:                dst.padding[0], dst.padding_pct[0], dst.edge_calc[0] = src.padding[0], src.padding_pct[0], src.edge_calc[0]
	case .Padding_Right:              dst.padding[1], dst.padding_pct[1], dst.edge_calc[1] = src.padding[1], src.padding_pct[1], src.edge_calc[1]
	case .Padding_Bottom:             dst.padding[2], dst.padding_pct[2], dst.edge_calc[2] = src.padding[2], src.padding_pct[2], src.edge_calc[2]
	case .Padding_Left:               dst.padding[3], dst.padding_pct[3], dst.edge_calc[3] = src.padding[3], src.padding_pct[3], src.edge_calc[3]
	case .Margin_Top:                 dst.margin[0], dst.margin_pct[0], dst.margin_auto[0], dst.edge_calc[4] = src.margin[0], src.margin_pct[0], src.margin_auto[0], src.edge_calc[4]
	case .Margin_Right:               dst.margin[1], dst.margin_pct[1], dst.margin_auto[1], dst.edge_calc[5] = src.margin[1], src.margin_pct[1], src.margin_auto[1], src.edge_calc[5]
	case .Margin_Bottom:              dst.margin[2], dst.margin_pct[2], dst.margin_auto[2], dst.edge_calc[6] = src.margin[2], src.margin_pct[2], src.margin_auto[2], src.edge_calc[6]
	case .Margin_Left:                dst.margin[3], dst.margin_pct[3], dst.margin_auto[3], dst.edge_calc[7] = src.margin[3], src.margin_pct[3], src.margin_auto[3], src.edge_calc[7]
	case .Row_Gap:                    dst.gap[0], dst.edge_calc[8] = src.gap[0], src.edge_calc[8]
	case .Column_Gap:                 dst.gap[1], dst.edge_calc[9] = src.gap[1], src.edge_calc[9]
	case .Align_Items:                dst.align_items = src.align_items
	case .Justify_Items:              dst.justify_items = src.justify_items
	case .Justify_Self:               dst.justify_self = src.justify_self
	case .Box_Sizing:                 dst.box_sizing = src.box_sizing
	case .Order:                      dst.order = src.order
	case .Aspect_Ratio:               dst.aspect_ratio, dst.aspect_auto = src.aspect_ratio, src.aspect_auto
	case .Object_Position:            dst.object_position = src.object_position
	case .Pointer_Events:             dst.pointer_events = src.pointer_events
	case .Isolation:                  dst.isolate = src.isolate
	case .Mix_Blend_Mode:             dst.blend = src.blend
	case .Will_Change:                dst.will_change = src.will_change
	case .Filter:                     dst.filter = src.filter
	case .Backdrop_Filter:            dst.backdrop_filter = src.backdrop_filter
	case .Clip_Path:                  dst.clip_path = src.clip_path
	case .Mask_Image:                 dst.mask_image = src.mask_image
	case .Mask_Mode:                  dst.mask_mode = src.mask_mode
	case .Mask_Repeat:                dst.mask_repeat = src.mask_repeat
	case .Mask_Position:              dst.mask_position = src.mask_position
	case .Mask_Size:                  dst.mask_size = src.mask_size
	case .Mask_Origin:                dst.mask_origin = src.mask_origin
	case .Mask_Clip:                  dst.mask_clip = src.mask_clip
	case .Mask_Composite:             dst.mask_composite = src.mask_composite
	case .Resize:                     dst.resize = src.resize
	case .Field_Sizing:               dst.field_sizing = src.field_sizing
	case .Scroll_Behavior:            dst.scroll_behavior = src.scroll_behavior
	case .Border_Image_Source:        dst.border_image = src.border_image
	case .Border_Image_Slice, .Border_Image_Width, .Border_Image_Outset:
		if dst.border_image_sizes == src.border_image_sizes do break
		b, from := style_border_image(ui, dst)^, style_border_image(ui, src)
		#partial switch prop {
		case .Border_Image_Slice: b.slice = from.slice
		case .Border_Image_Width: b.width = from.width
		case:                     b.outset = from.outset
		}
		dst.border_image_sizes = intern_border_image(ui, b)
	case .Border_Image_Repeat:        dst.border_image_repeat = src.border_image_repeat
	case .Grid_Template_Columns:      dst.grid_template[0] = src.grid_template[0]
	case .Grid_Template_Rows:         dst.grid_template[1] = src.grid_template[1]
	case .Grid_Auto_Columns:          dst.grid_auto[0] = src.grid_auto[0]
	case .Grid_Auto_Rows:             dst.grid_auto[1] = src.grid_auto[1]
	case .Grid_Template_Areas:        dst.grid_areas = src.grid_areas
	case .Grid_Auto_Flow:             dst.grid_flow = src.grid_flow
	case .Grid_Column_Start:          dst.grid_lines[0][0] = src.grid_lines[0][0]
	case .Grid_Column_End:            dst.grid_lines[0][1] = src.grid_lines[0][1]
	case .Grid_Row_Start:             dst.grid_lines[1][0] = src.grid_lines[1][0]
	case .Grid_Row_End:               dst.grid_lines[1][1] = src.grid_lines[1][1]
	case .Align_Self:                 dst.align_self = src.align_self
	case .Justify_Content:            dst.justify = src.justify
	case .Background_Color:           dst.background = src.background
	case .Color:                      dst.color = src.color
	case .Border_Top_Color:           dst.border_colors[0] = src.border_colors[0]
	case .Border_Right_Color:         dst.border_colors[1] = src.border_colors[1]
	case .Border_Bottom_Color:        dst.border_colors[2] = src.border_colors[2]
	case .Border_Left_Color:          dst.border_colors[3] = src.border_colors[3]
	case .Border_Top_Style:           dst.border_styles[0] = src.border_styles[0]
	case .Border_Right_Style:         dst.border_styles[1] = src.border_styles[1]
	case .Border_Bottom_Style:        dst.border_styles[2] = src.border_styles[2]
	case .Border_Left_Style:          dst.border_styles[3] = src.border_styles[3]
	case .Border_Top_Width:           dst.border_width[0] = src.border_width[0]
	case .Border_Right_Width:         dst.border_width[1] = src.border_width[1]
	case .Border_Bottom_Width:        dst.border_width[2] = src.border_width[2]
	case .Border_Left_Width:          dst.border_width[3] = src.border_width[3]
	case .Border_Top_Left_Radius:     set_corner(ui, dst, 0, style_radius(ui, src)[0])
	case .Border_Top_Right_Radius:    set_corner(ui, dst, 1, style_radius(ui, src)[1])
	case .Border_Bottom_Right_Radius: set_corner(ui, dst, 2, style_radius(ui, src)[2])
	case .Border_Bottom_Left_Radius:  set_corner(ui, dst, 3, style_radius(ui, src)[3])
	case .Opacity:                    dst.opacity = src.opacity
	case .Font_Family:                dst.font = src.font
	case .Font_Size:                  dst.font_size = src.font_size
	case .Font_Weight:                dst.font_weight = src.font_weight
	case .Line_Height:                dst.line_height = src.line_height
	case .Text_Align:                 dst.text_align = src.text_align
	case .Direction:                  dst.text_dir = src.text_dir
	case .Caret_Color:                dst.caret_color = src.caret_color
	case .Accent_Color:               dst.accent_color = src.accent_color
	case .Outline_Width:              dst.outline_width = src.outline_width
	case .Outline_Style:              dst.outline_style = src.outline_style
	case .Outline_Color:              dst.outline_color = src.outline_color
	case .Outline_Offset:             dst.outline_offset = src.outline_offset
	case .User_Select:                dst.user_select = src.user_select
	case .Color_Scheme:               dst.color_scheme = src.color_scheme
	case .Overflow_X:                 dst.overflow[0] = src.overflow[0]
	case .Overflow_Y:                 dst.overflow[1] = src.overflow[1]
	case .White_Space:                dst.white_space = src.white_space
	case .Overflow_Wrap:              dst.overflow_wrap = src.overflow_wrap
	case .Cursor:                     dst.cursor, dst.cursor_image = src.cursor, src.cursor_image
	case .Scrollbar_Width:            dst.scrollbar_width = src.scrollbar_width
	case .Scrollbar_Thumb:            dst.scrollbar_thumb = src.scrollbar_thumb
	case .Scrollbar_Track:            dst.scrollbar_track = src.scrollbar_track
	case .Position:                   dst.position = src.position
	case .Top:                        dst.inset[0] = src.inset[0]
	case .Right:                      dst.inset[1] = src.inset[1]
	case .Bottom:                     dst.inset[2] = src.inset[2]
	case .Left:                       dst.inset[3] = src.inset[3]
	case .Z_Index:                    dst.z_index, dst.has_z = src.z_index, src.has_z
	case .Object_Fit:                 dst.object_fit = src.object_fit
	case .Transition_Property:        dst.transition_property = src.transition_property
	case .Transition_Duration:        dst.transition_duration = src.transition_duration
	case .Transition_Timing_Function: dst.transition_timing = src.transition_timing
	case .Transition_Delay:           dst.transition_delay = src.transition_delay
	case .Visibility:                 dst.visibility = src.visibility
	case .Box_Shadow:                 dst.shadows = src.shadows
	case .Text_Shadow:                dst.text_shadows = src.text_shadows
	case .Text_Overflow:              dst.text_overflow = src.text_overflow
	case .Flex_Wrap:                  dst.wrap = src.wrap
	case .Align_Content:              dst.align_content = src.align_content
	case .Font_Style:                 dst.font_style, dst.oblique_angle = src.font_style, src.oblique_angle
	case .Font_Variant_Numeric:       dst.font_numeric = src.font_numeric
	case .Font_Stretch:               dst.font_stretch = src.font_stretch
	case .Font_Variant_Ligatures:     dst.font_ligatures = src.font_ligatures
	case .Font_Variant_Caps:          dst.font_caps = src.font_caps
	case .Font_Variant_East_Asian:    dst.font_east_asian = src.font_east_asian
	case .Font_Variant_Position:      dst.font_position = src.font_position
	case .Font_Feature_Settings:      dst.font_features = src.font_features
	case .Font_Variation_Settings:    dst.font_variations = src.font_variations
	case .Font_Optical_Sizing:        dst.font_optical = src.font_optical
	case .Letter_Spacing:             dst.letter_spacing = src.letter_spacing
	case .Word_Spacing:               dst.word_spacing = src.word_spacing
	case .Tab_Size:                   dst.tab_size = src.tab_size
	case .Text_Transform:             dst.text_transform = src.text_transform
	case .Text_Indent:                dst.text_indent = src.text_indent
	case .Word_Break:                 dst.word_break = src.word_break
	case .Hyphens:                    dst.hyphens = src.hyphens
	case .Writing_Mode:               dst.writing_mode = src.writing_mode
	case .Text_Orientation:           dst.text_orientation = src.text_orientation
	case .Content:                    dst.content = src.content
	case .Quotes:                     dst.quotes = src.quotes
	case .Counter_Reset:              dst.counter_reset = src.counter_reset
	case .Counter_Increment:          dst.counter_increment = src.counter_increment
	case .Counter_Set:                dst.counter_set = src.counter_set
	case FIRST_LOGICAL ..= LAST_LOGICAL: // computed as the physical ones (map_logical)
	case .Container_Type:             dst.container_type = src.container_type
	case .Container_Name:             dst.container_name = src.container_name
	case .Line_Clamp:                 dst.line_clamp = src.line_clamp
	case .Text_Align_Last:            dst.text_align_last = src.text_align_last
	case .Text_Decoration_Line:       dst.decoration.lines = src.decoration.lines
	case .Text_Decoration_Style:      dst.decoration.style = src.decoration.style
	case .Text_Decoration_Color:      dst.decoration.color = src.decoration.color
	case .Text_Decoration_Thickness:  dst.decoration.thickness = src.decoration.thickness
	case .Transform, .Transform_Origin, .Translate, .Rotate, .Scale:
		if dst.transform == src.transform do break
		t, from := style_transform(ui, dst)^, style_transform(ui, src)
		#partial switch prop {
		case .Transform:        t.list = from.list
		case .Transform_Origin: t.origin = from.origin
		case .Translate:        t.translate = from.translate
		case .Rotate:           t.rotate = from.rotate
		case:                   t.scale = from.scale
		}
		dst.transform = intern_transform(ui, t)
	case .Animation_Name:             dst.animation_name = src.animation_name
	case .Animation_Duration:         dst.animation_duration = src.animation_duration
	case .Animation_Timing_Function:  dst.animation_timing = src.animation_timing
	case .Animation_Delay:            dst.animation_delay = src.animation_delay
	case .Animation_Iteration_Count:  dst.animation_count = src.animation_count
	case .Animation_Direction:        dst.animation_direction = src.animation_direction
	case .Animation_Fill_Mode:        dst.animation_fill = src.animation_fill
	case .Animation_Play_State:       dst.animation_state = src.animation_state
	case .Leave_Animation:            dst.leave_animation = src.leave_animation
	case .Background_Image:           dst.bg_image = src.bg_image
	case .Background_Size:            dst.bg_size = src.bg_size
	case .Background_Position:        dst.bg_position = src.bg_position
	case .Background_Repeat:          dst.bg_repeat = src.bg_repeat
	case .Background_Origin:          dst.bg_origin = src.bg_origin
	case .Background_Clip:            dst.bg_clip = src.bg_clip
	case .Background_Attachment:      dst.bg_attachment = src.bg_attachment
	}
}

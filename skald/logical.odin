package skald

// Logical properties (CSS Logical Properties 1): `inline-size`,
// `margin-block-start`, `border-inline-end-color`... set the physical
// property the element's writing mode and direction map them to, when its
// style is computed. A logical property and its physical one share that
// value: whichever was declared later in the cascade wins.

// A logical longhand's physical family (top, right, bottom, left; sizes:
// width, height) and which of it it is: a logical side (block-start,
// inline-end, block-end, inline-start, as logical_sides orders them) or,
// for sizes, LOGICAL_INLINE / LOGICAL_BLOCK.
@(private)
Logical_Map :: struct {
	family: [4]Prop,
	side:   u8,
}

@(private)
LOGICAL_BLOCK_START :: 0
@(private)
LOGICAL_INLINE_END :: 1
@(private)
LOGICAL_BLOCK_END :: 2
@(private)
LOGICAL_INLINE_START :: 3
@(private)
LOGICAL_INLINE :: 4
@(private)
LOGICAL_BLOCK :: 5

@(private)
FIRST_LOGICAL :: Prop.Inline_Size
@(private)
LAST_LOGICAL :: Prop.Border_Inline_End_Color

@(private, rodata)
LOGICAL_MAP := [?]Logical_Map {
	{{.Width, .Height, .Width, .Height}, LOGICAL_INLINE},
	{{.Width, .Height, .Width, .Height}, LOGICAL_BLOCK},
	{{.Min_Width, .Min_Height, .Min_Width, .Min_Height}, LOGICAL_INLINE},
	{{.Min_Width, .Min_Height, .Min_Width, .Min_Height}, LOGICAL_BLOCK},
	{{.Max_Width, .Max_Height, .Max_Width, .Max_Height}, LOGICAL_INLINE},
	{{.Max_Width, .Max_Height, .Max_Width, .Max_Height}, LOGICAL_BLOCK},
	{MARGIN_SIDE_PROPS, LOGICAL_BLOCK_START},
	{MARGIN_SIDE_PROPS, LOGICAL_BLOCK_END},
	{MARGIN_SIDE_PROPS, LOGICAL_INLINE_START},
	{MARGIN_SIDE_PROPS, LOGICAL_INLINE_END},
	{PADDING_SIDE_PROPS, LOGICAL_BLOCK_START},
	{PADDING_SIDE_PROPS, LOGICAL_BLOCK_END},
	{PADDING_SIDE_PROPS, LOGICAL_INLINE_START},
	{PADDING_SIDE_PROPS, LOGICAL_INLINE_END},
	{INSET_SIDE_PROPS, LOGICAL_BLOCK_START},
	{INSET_SIDE_PROPS, LOGICAL_BLOCK_END},
	{INSET_SIDE_PROPS, LOGICAL_INLINE_START},
	{INSET_SIDE_PROPS, LOGICAL_INLINE_END},
	{BORDER_WIDTH_PROPS, LOGICAL_BLOCK_START},
	{BORDER_WIDTH_PROPS, LOGICAL_BLOCK_END},
	{BORDER_WIDTH_PROPS, LOGICAL_INLINE_START},
	{BORDER_WIDTH_PROPS, LOGICAL_INLINE_END},
	{BORDER_STYLE_PROPS, LOGICAL_BLOCK_START},
	{BORDER_STYLE_PROPS, LOGICAL_BLOCK_END},
	{BORDER_STYLE_PROPS, LOGICAL_INLINE_START},
	{BORDER_STYLE_PROPS, LOGICAL_INLINE_END},
	{BORDER_COLOR_PROPS, LOGICAL_BLOCK_START},
	{BORDER_COLOR_PROPS, LOGICAL_BLOCK_END},
	{BORDER_COLOR_PROPS, LOGICAL_INLINE_START},
	{BORDER_COLOR_PROPS, LOGICAL_INLINE_END},
}
#assert(len(LOGICAL_MAP) == int(LAST_LOGICAL) - int(FIRST_LOGICAL) + 1)

@(private)
MARGIN_SIDE_PROPS :: [4]Prop{.Margin_Top, .Margin_Right, .Margin_Bottom, .Margin_Left}
@(private)
PADDING_SIDE_PROPS :: [4]Prop{.Padding_Top, .Padding_Right, .Padding_Bottom, .Padding_Left}
@(private)
INSET_SIDE_PROPS :: [4]Prop{.Top, .Right, .Bottom, .Left}
@(private)
BORDER_WIDTH_PROPS :: [4]Prop{.Border_Top_Width, .Border_Right_Width, .Border_Bottom_Width, .Border_Left_Width}
@(private)
BORDER_STYLE_PROPS :: [4]Prop{.Border_Top_Style, .Border_Right_Style, .Border_Bottom_Style, .Border_Left_Style}

// The physical property logical property `p` sets in writing mode `m` and
// direction `dir` (right-to-left swaps the inline sides).
@(private)
logical_physical :: proc(p: Prop, m: Writing_Mode, dir: Text_Direction) -> Prop {
	l := LOGICAL_MAP[int(p) - int(FIRST_LOGICAL)]
	switch l.side {
	case LOGICAL_INLINE: return l.family[1 if is_vertical(m) else 0]
	case LOGICAL_BLOCK:  return l.family[0 if is_vertical(m) else 1]
	}
	side := int(l.side)
	if dir == .Rtl && side & 1 == 1 do side ~= 2 // inline-end and inline-start trade places
	return l.family[logical_sides(m)[side]]
}

// The logical property that sets physical property `p` in writing mode `m`
// and direction `dir`, or `p` when none does.
@(private)
physical_logical :: proc(p: Prop, m: Writing_Mode, dir: Text_Direction) -> Prop {
	for k in int(FIRST_LOGICAL) ..= int(LAST_LOGICAL) {
		if logical_physical(Prop(k), m, dir) == p do return Prop(k)
	}
	return p
}

// Turns the logical properties among `specified` (values for this element,
// `order` when each was declared) into the physical ones its writing mode
// and direction map them to, where they were declared after the physical
// ones. `s` holds the inherited values; its own writing-mode and direction
// are applied first (compute_style applies them again, to the same).
@(private, optimization_mode = "favor_size")
map_logical :: proc(ui: ^UI, s: ^Style, specified: ^[Prop]^Value, order: ^[Prop]u32, parent, initial: ^Style) {
	if v := specified[.Writing_Mode]; v != nil do apply_specified(ui, s, .Writing_Mode, v, parent, initial)
	if v := specified[.Direction]; v != nil do apply_specified(ui, s, .Direction, v, parent, initial)
	m := s.writing_mode
	if parent != nil && is_vertical(parent.writing_mode) && is_vertical(m) do m = parent.writing_mode // a vertical box's descendants share its mode, but for horizontal-tb
	for k in int(FIRST_LOGICAL) ..= int(LAST_LOGICAL) {
		l := Prop(k)
		v := specified[l]
		if v == nil do continue
		p := logical_physical(l, m, s.text_dir)
		if specified[p] == nil || order[l] > order[p] {
			specified[p] = v
			order[p] = order[l]
		}
	}
}

// Whether any logical property has a value among `specified`.
@(private)
has_logical :: #force_inline proc(specified: ^[Prop]^Value) -> bool {
	for k in int(FIRST_LOGICAL) ..= int(LAST_LOGICAL) do if specified[Prop(k)] != nil do return true
	return false
}

// Whether `set` holds a logical property (a transition-property list).
@(private)
lists_logical :: proc(set: Prop_Set) -> bool {
	for k in int(FIRST_LOGICAL) ..= int(LAST_LOGICAL) do if prop_has(set, Prop(k)) do return true
	return false
}

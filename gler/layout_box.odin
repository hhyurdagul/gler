package gler

import "base:intrinsics"

// A node's used paddings and margins, top, right, bottom, left: its
// style's px parts with the percentages layout resolved. Layout writes them
// (measure resets them, its parent's arrange resolves them), never the
// style; a style stored with other paddings or margins starts them over.
// (Indexed by PADDING and MARGIN: a struct held by the node store, and the
// enum Size_From would be, add their type information to the binary, about
// 1 KB for the two.)
@(private)
Box_Edges :: [2][4]f32

@(private)
PADDING :: 0
@(private)
MARGIN :: 1

// Padding plus border, horizontal and vertical, of paddings `p` and
// borders `b`.
@(private)
edges_of :: #force_inline proc(p, b: [4]f32) -> [2]f32 {
	return {p[1] + p[3] + b[1] + b[3], p[0] + p[2] + b[0] + b[2]}
}

// Layout reads a style through a Lay_Box and the accessors below, in the
// axes of the frame it lays the node out in (vertical.odin): axis 0 is the
// inline axis and 1 the block axis, the sides are block-start, inline-end,
// block-end and inline-start, in the order of the physical top, right,
// bottom and left. Outside a vertical box laying out its subtree they are
// the physical ones: x and y, top, right, bottom and left.

// The writing mode node `i`'s style is read in (see above): its frame's
// (vertical.odin), horizontal-tb unless a vertical box is laying out its
// subtree (`ui.vertical_inner`); then that box's, which its descendants
// share (a box laying out its subtree in another mode than its parent's,
// an orthogonal root, is read as its parent's item, in its parent's).
@(private)
lay_mode :: #force_inline proc(ui: ^UI, i: u32) -> Writing_Mode {
	if ui.vertical_inner == 0 do return .Horizontal_Tb
	return ui.nodes[ui.vertical_inner].style.writing_mode
}

// A node's style and used edges, and the sides of its writing mode (lay_mode)
// packed as AXIS_SIDES has them: what the accessors below take, found once
// per node they ask about.
@(private)
Lay_Box :: struct {
	ui:    ^UI,
	s:     ^Style,
	e:     ^Box_Edges,
	sides: Packed_Sides,
}

// AXIS_SIDES[mode] as a word: byte 0 and 1 the physical sides the inline
// axis starts and ends at, byte 2 and 3 the block axis'. (A constant for
// layout outside vertical boxes: its accessors need no table.)
@(private)
Packed_Sides :: distinct u32

@(private)
pack_sides :: #force_inline proc(m: [2][2]u8) -> Packed_Sides {
	return Packed_Sides(u32(m[0][0]) | u32(m[0][1]) << 8 | u32(m[1][0]) << 16 | u32(m[1][1]) << 24)
}

// The sides outside vertical boxes (horizontal-tb), packed as pack_sides
// packs them.
@(private)
HORIZONTAL_SIDES :: Packed_Sides(
	u32(AXIS_SIDES[.Horizontal_Tb][0][0]) | u32(AXIS_SIDES[.Horizontal_Tb][0][1]) << 8 |
	u32(AXIS_SIDES[.Horizontal_Tb][1][0]) << 16 | u32(AXIS_SIDES[.Horizontal_Tb][1][1]) << 24,
)

@(private)
lay_box :: #force_inline proc(ui: ^UI, i: u32) -> Lay_Box {
	sides := HORIZONTAL_SIDES if intrinsics.expect(ui.vertical_inner == 0, true) else turned_sides(ui, i)
	return {ui, ui.nodes[i].style, &ui.nodes[i].edges, sides}
}

// lay_box in a pass whose kind is known at compile time. What reads the
// most boxes in a layout (measure's items and own box, min_contribution,
// line_sizes) is built twice, polymorphic over `H`: with `H` for layout
// outside vertical boxes (`ui.vertical_inner == 0`), where the sides are
// a constant and what the accessors compute from them folds away; without
// it for any pass, finding them per box as lay_box does. Their callers
// pick the instance by `ui.vertical_inner`, once per node or container.
@(private)
lay_box_in :: #force_inline proc(ui: ^UI, i: u32, $H: bool) -> Lay_Box {
	when H {
		when CHECKED do assert(ui.vertical_inner == 0)
		return {ui, ui.nodes[i].style, &ui.nodes[i].edges, HORIZONTAL_SIDES}
	} else {
		return lay_box(ui, i)
	}
}

// lay_box's sides in a vertical box, out of line: layout outside vertical
// boxes pays one compare for them.
@(private)
turned_sides :: #force_no_inline proc(ui: ^UI, i: u32) -> Packed_Sides {
	return pack_sides(axis_sides_of[lay_mode(ui, i)])
}

// The physical sides (0 to 3: top, right, bottom, left) a box's logical
// `axis` starts and ends at.
@(private)
axis_sides :: #force_inline proc(b: Lay_Box, axis: int) -> (before, after: int) {
	shift := u32(axis) << 4
	return int(u32(b.sides) >> shift & 3), int(u32(b.sides) >> (shift + 8) & 3)
}

// The physical axis (0 = x) a box's logical `axis` runs along: the sides it
// starts and ends at are right and left, or top and bottom.
@(private)
phys_axis :: #force_inline proc(b: Lay_Box, axis: int) -> int {
	return int(u32(b.sides) >> (u32(axis) << 4) & 1) ~ 1
}

// Whether the box's axes are the physical ones turned (a vertical mode).
@(private)
is_turned :: #force_inline proc(b: Lay_Box) -> bool {
	return phys_axis(b, 0) != 0
}

// Padding plus border, along both axes.
@(private)
edge_sum :: #force_inline proc(b: Lay_Box) -> [2]f32 {
	sum := edges_of(b.e[PADDING], b.s.border_width)
	return sum.yx if is_turned(b) else sum
}

// Padding plus border along `axis`, the two sides together.
@(private)
edge_along :: #force_inline proc(b: Lay_Box, axis: int) -> f32 {
	j := 1 ~ phys_axis(b, axis) // sides 0 and 2, or 1 and 3
	p, w := &b.e[PADDING], &b.s.border_width
	return p[j] + p[j + 2] + w[j] + w[j + 2]
}

// Node `i`'s padding plus border along x and y, as laid out in window
// coordinates (for what reads a finished layout: no vertical box is laying
// out, so no logical axes).
@(private)
laid_out_edges :: #force_inline proc(ui: ^UI, i: u32) -> [2]f32 {
	return edges_of(ui.nodes[i].edges[PADDING], ui.nodes[i].style.border_width)
}

// Padding plus border before the content along `axis`.
@(private)
edge_before :: #force_inline proc(b: Lay_Box, axis: int) -> f32 {
	before, _ := axis_sides(b, axis)
	return b.e[PADDING][before] + b.s.border_width[before]
}

// Borders before and after along `axis`.
@(private)
borders :: #force_inline proc(b: Lay_Box, axis: int) -> (before, after: f32) {
	i, j := axis_sides(b, axis)
	return b.s.border_width[i], b.s.border_width[j]
}

// Margins before and after along `axis`.
@(private)
margins :: #force_inline proc(b: Lay_Box, axis: int) -> (before, after: f32) {
	i, j := axis_sides(b, axis)
	return b.e[MARGIN][i], b.e[MARGIN][j]
}

// Whether the margins before and after along `axis` are auto.
@(private)
margin_autos :: #force_inline proc(b: Lay_Box, axis: int) -> (before, after: bool) {
	i, j := axis_sides(b, axis)
	return b.s.margin_auto[i], b.s.margin_auto[j]
}

// Insets before and after along `axis`.
@(private)
insets :: #force_inline proc(b: Lay_Box, axis: int) -> (before, after: Length) {
	i, j := axis_sides(b, axis)
	return b.s.inset[i], b.s.inset[j]
}

// Overflow along `axis`.
@(private)
overflow_along :: #force_inline proc(b: Lay_Box, axis: int) -> Overflow {
	return b.s.overflow[phys_axis(b, axis)]
}

// The aspect ratio: inline size over block size (0 = auto).
@(private)
aspect_of :: #force_inline proc(b: Lay_Box) -> f32 {
	r := b.s.aspect_ratio
	return 1 / r if r > 0 && is_turned(b) else r
}

// Size, minimum and maximum size along `axis` (width or height and their
// min- and max-): each pair is two neighbors in the style, picked by the
// physical axis.
#assert(offset_of(Style, height) == offset_of(Style, width) + size_of(Length))
#assert(offset_of(Style, min_height) == offset_of(Style, min_width) + size_of(Length))
#assert(offset_of(Style, max_height) == offset_of(Style, max_width) + size_of(Length))

@(private)
size_prop :: #force_inline proc(b: Lay_Box, axis: int) -> Length {
	return (^[2]Length)(&b.s.width)[phys_axis(b, axis)]
}

@(private)
min_prop :: #force_inline proc(b: Lay_Box, axis: int) -> Length {
	return (^[2]Length)(&b.s.min_width)[phys_axis(b, axis)]
}

@(private)
max_prop :: #force_inline proc(b: Lay_Box, axis: int) -> Length {
	return (^[2]Length)(&b.s.max_width)[phys_axis(b, axis)]
}

// A width/height/min-/max-/flex-basis resolved to a border-box size
// (box-sizing: content-box adds the padding and border).
@(private)
box_size :: proc(b: Lay_Box, l: Length, axis: int, ref: f32) -> (f32, bool) {
	if l.unit == .Auto do return 0, false // most sizes layout reads: no call
	v, ok := resolve(b.ui, l, ref)
	if ok && b.s.box_sizing == .Content_Box do v += edge_along(b, axis)
	return v, ok
}

// The width or height along `axis` as a border box, when definite
// (percentages of `ref`; -1: unknown).
@(private)
definite_size :: #force_inline proc(b: Lay_Box, axis: int, ref: f32) -> (f32, bool) {
	return box_size(b, size_prop(b, axis), axis, ref)
}

// The min-width or min-height along `axis` as a border box: its percentages
// count 0 while `ref` is unknown (-1), so `max(100px, 20%)` is 100px there
// (CSS Sizing 3, 5.2.2). ok = false for `auto`.
@(private)
min_size :: #force_inline proc(b: Lay_Box, axis: int, ref: f32) -> (f32, bool) {
	return box_size(b, min_prop(b, axis), axis, max(ref, 0))
}

// Border-box `size` within the min- and max- size along `axis`
// (percentages of `ref`), and no smaller than the padding and border.
@(private)
clamp_size :: #force_inline proc(b: Lay_Box, axis: int, ref, size: f32) -> f32 {
	size := size
	if v, ok := box_size(b, max_prop(b, axis), axis, ref); ok do size = min(size, v)
	if v, ok := min_size(b, axis, ref); ok do size = max(size, v)
	return max(size, edge_along(b, axis))
}

// Node `i`'s fit-content size along `axis` in `room`: its preferred size,
// but no more than the room, down to its minimum (so wrapping text wraps
// instead of overflowing).
@(private)
fit_content :: #force_inline proc(ui: ^UI, i: u32, axis: int, room: f32) -> f32 {
	fit, least := measured_sizes(ui, i, axis)
	return min(fit, max(least, room))
}

// Node `i`'s preferred size along `axis` (to be clamped) and its content's
// minimum, with its percentage paddings, which measuring widths left out
// (its parent resolved them since).
@(private)
measured_sizes :: #force_inline proc(ui: ^UI, i: u32, axis: int) -> (fit, least: f32) {
	s := ui.nodes[i].style
	if axis == 0 && (s.padding_pct != {} || (^[4]u32)(&s.edge_calc)^ != {}) do return padded_sizes(ui, i, axis)
	return ui.nodes[i].fit[axis], ui.nodes[i].content_fit[axis]
}

@(private, optimization_mode = "favor_size")
padded_sizes :: proc(ui: ^UI, i: u32, axis: int) -> (fit, least: f32) {
	b := lay_box(ui, i)
	fit, least = ui.nodes[i].fit[axis], ui.nodes[i].content_fit[axis]
	if axis != 0 || aspect_of(b) > 0 && ui.nodes[i].kind != .Image do return
	px := Box_Edges{b.s.padding, b.s.margin}
	unpadded := b
	unpadded.e = &px
	more := edge_along(b, axis) - edge_along(unpadded, axis)
	return ui.nodes[i].loose_fit[axis] + more, least + more
}

// Node `i`'s size along `axis` in `room`: its definite size, else the room
// when it `stretch`es, else its fit-content size; within its min- and max-
// size (percentages of `ref`). An intrinsic size keyword never stretches,
// nor does a percentage of an unknown `ref`.
@(private)
used_size :: #force_inline proc(ui: ^UI, i: u32, b: Lay_Box, axis: int, room, ref: f32, stretch: bool) -> f32 {
	if v, ok := definite_size(b, axis, ref); ok do return clamp_size(b, axis, ref, v)
	if k := intrinsic(size_prop(b, axis)); k != 0 do return clamp_size(b, axis, ref, intrinsic_size(ui, i, axis, k, room))
	return clamp_size(b, axis, ref, room if stretch && size_prop(b, axis).unit == .Auto else fit_content(ui, i, axis, room))
}

// The intrinsic size keywords of width, height and flex-basis, held as an
// auto length's value (0: auto). Along the inline axis min-content and
// max-content are the content's minimum and preferred size, fit-content the
// preferred size within the room down to the minimum; along the block axis
// each is the content's size (CSS Sizing 3).
@(private)
INTRINSIC_MIN :: 1
@(private)
INTRINSIC_MAX :: 2 // also flex-basis: content
@(private)
INTRINSIC_FIT :: 3

@(private, rodata)
INTRINSIC_NAMES := [4]string{"auto", "min-content", "max-content", "fit-content"}

// The intrinsic size keyword `l` holds, 0 for none.
@(private)
intrinsic :: #force_inline proc(l: Length) -> int {
	return int(l.value) if l.unit == .Auto else 0
}

// Node `i`'s border-box size along `axis` for intrinsic keyword `k` in
// `room` (measure made its `fit` the min-content size for min-content).
@(private, optimization_mode = "favor_size")
intrinsic_size :: proc(ui: ^UI, i: u32, axis, k: int, room: f32) -> f32 {
	if k == INTRINSIC_FIT && axis == 0 do return fit_content(ui, i, axis, room)
	fit, _ := measured_sizes(ui, i, axis)
	return fit
}

// Where a content size along an axis comes from when a box's own style
// gives it one (own_content_size): none, its width or height, its max-width
// or max-height, its min-width or min-height.
@(private)
Size_From :: distinct u8

@(private)
SIZE_NONE :: Size_From(0)
@(private)
SIZE_OWN :: Size_From(1)
@(private)
SIZE_MAX :: Size_From(2)
@(private)
SIZE_MIN :: Size_From(3)

// The content size along `axis` from the style alone (no percentage
// basis): the definite size, else the maximum, else the minimum.
@(private)
own_content_size :: proc(b: Lay_Box, axis: int) -> (f32, Size_From) {
	from := SIZE_OWN
	v, ok := definite_size(b, axis, -1)
	if !ok {
		v, ok = box_size(b, max_prop(b, axis), axis, -1)
		from = SIZE_MAX
	}
	if !ok {
		v, ok = box_size(b, min_prop(b, axis), axis, -1)
		from = SIZE_MIN
	}
	if !ok do return 0, SIZE_NONE
	if from == SIZE_OWN || from == SIZE_MAX do v = clamp_size(b, axis, -1, v)
	return max(0, v - edge_along(b, axis)), from
}

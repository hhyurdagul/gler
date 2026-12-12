package skald

import "base:runtime"
import raster "raster"

// Flexbox and grid, one axis at a time: widths first (bottom-up preferred
// and minimum content widths, then top-down flex in rows and alignment in
// columns), then text wraps at its final width, then heights the same way.
// Flexbox splits cleanly by axis: a container flexes its main axis and
// aligns its cross axis. Sizes are border-box unless box-sizing:
// content-box; percentages resolve against the parent's content box
// (paddings and margins: its width). The automatic minimum size of an item
// is its minimum content size: the longest word of wrapping text, all of
// text that does not wrap.

@(private)
layout_tree :: proc(ui: ^UI) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	clear(&ui.lines)
	root := &ui.nodes[ui.root]
	measure(ui, ui.root, 0)
	root.rect.x, root.rect.w = 0, ui.size.x
	resolve_pct_edges(&root.style, ui.size.x)
	arrange(ui, ui.root, 0)
	measure(ui, ui.root, 1) // text wraps at the widths just arranged
	root = &ui.nodes[ui.root]
	root.rect.y, root.rect.h = 0, ui.size.y
	arrange(ui, ui.root, 1)
	scroll_pass(ui, ui.root, {})
	ink_pass(ui, ui.root)
}

// Slack around every node's ink: glyphs and anti-aliasing reach a little
// past their boxes.
@(private)
INK_SLACK :: 2

// Bounds of all that node `i` and its descendants may paint, for culling
// (paint, and hit testing: they hold the boxes too): its border box grown
// by its outline, text that overflows its content box, and its children's
// ink. A scroll container clips its children, so its ink is its own; layers
// (positioned boxes) paint on their own and are left out. `ink_pass` sets
// it for `i`'s whole subtree, children first.
@(private)
ink_pass :: proc(ui: ^UI, i: u32) -> Rect {
	if ui.nodes[i].style.display != .None {
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do ink_pass(ui, c)
	}
	return ink_node(ui, i)
}

// The most nodes `ink_update` takes one by one: past it, the whole tree's
// ink is computed.
@(private)
INK_NODES_MAX :: 32

// Node `i`'s style changed how far it paints but not its layout (a shadow,
// an outline, a transform, whether it is a layer): its ink is computed
// again when the update's stages end (`ink_update`), unless layout runs.
@(private)
ink_moved :: proc(ui: ^UI, i: u32) {
	if len(ui.ink_nodes) <= INK_NODES_MAX do append(&ui.ink_nodes, i)
}

// Ink again for the nodes `ink_moved` noted: each one's own, then its
// ancestors' for as long as theirs change with it (its parent's always: a
// box that became a layer, or stopped being one, leaves or joins it).
@(private)
ink_update :: proc(ui: ^UI) {
	if len(ui.ink_nodes) > INK_NODES_MAX {
		ink_pass(ui, ui.root)
		return
	}
	for i in ui.ink_nodes {
		if ui.nodes[i].parent == 0 && i != ui.root do continue // removed since
		for n := i; n != 0; n = ui.nodes[n].parent {
			was := ui.nodes[n].ink
			if ink_node(ui, n) == was && n != i do break
		}
	}
	when CHECKED {
		// A pass over the whole tree changes nothing more (compared as bits:
		// an ink that overflowed to NaN is still the same ink).
		kept := make([]Rect, len(ui.nodes), context.temp_allocator)
		for k in 1 ..< len(ui.nodes) do kept[k] = ui.nodes[k].ink
		ink_pass(ui, ui.root)
		for k in 1 ..< len(ui.nodes) {
			now := ui.nodes[k].ink
			assert(transmute([4]u32)now == transmute([4]u32)kept[k], "skald: ink_update left a node's ink other than a whole pass gives")
		}
	}
}

// Node `i`'s ink from its box and style and its children's ink as it stands.
@(private)
ink_node :: proc(ui: ^UI, i: u32) -> Rect {
	n := &ui.nodes[i]
	s := &n.style
	if s.display == .None {
		n.ink = {}
		return {}
	}
	r := n.rect
	grow := max(s.outline_width + s.outline_offset, 0) + INK_SLACK
	if s.border_image != 0 {
		o := bi_outsets(s)
		grow = max(grow, max(o[0], o[1], o[2], o[3]) + INK_SLACK)
	}
	for k in 0 ..< int(s.shadow_count) {
		// An outer shadow reaches its offset, spread and 3 sigma past the box.
		sh := s.shadows[k]
		if !sh.inset do grow = max(grow, max(abs(sh.offset.x), abs(sh.offset.y)) + max(sh.spread, 0) + 1.5 * sh.blur + INK_SLACK)
	}
	if shows_text(n.kind) do for sh in s.text_shadows[:s.text_shadow_count] {
		// Text shadows reach past the text box (overflowing text widens
		// x0..x1 below).
		grow = max(grow, max(abs(sh.offset.x), abs(sh.offset.y)) + 1.5 * sh.blur + INK_SLACK)
	}
	if shows_text(n.kind) && has_runs(ui, i) && n.pseudo != nil {
		// Inline ::before/::after boxes (runs.odin): their text shadows, and
		// their padding and borders, which paint past the line box on its
		// block sides.
		for ps, k in ([2]^Style{&n.pseudo.style[.Before], &n.pseudo.style[.After]}) {
			if !n.gen_inline[k] do continue
			for sh in ps.text_shadows[:ps.text_shadow_count] do grow = max(grow, max(abs(sh.offset.x), abs(sh.offset.y)) + 1.5 * sh.blur + INK_SLACK)
			for j in 0 ..< 4 do grow = max(grow, ps.padding[j] + ps.border_width[j] + INK_SLACK)
		}
	}
	x0, y0, x1, y1 := r.x - grow, r.y - grow, r.x + r.w + grow, r.y + r.h + grow
	if shows_text(n.kind) {
		// Alignment may push overflowing text either way.
		// A checkbox's label starts after its indicator; a negative
		// text-indent pulls the first line out the start side.
		over := n.text_size + {label_offset(ui, i), 0} - (([2]f32{r.w, r.h}) - edge_sum(s))
		if over.x > 0 do x0, x1 = x0 - over.x, x1 + over.x
		if over.y > 0 do y0, y1 = y0 - over.y, y1 + over.y
		if indent := text_indent_px(s, max(r.w - edge_sum(s).x, 0)); indent < 0 do x0, x1 = x0 + indent, x1 - indent
	}
	if !clips(ui, i) do for c := n.first_child; c != 0; c = ui.nodes[c].next_sibling {
		ci := ui.nodes[c].ink
		if is_layer(ui, c) || ci.w <= 0 do continue
		x0, y0 = min(x0, ci.x), min(y0, ci.y)
		x1, y1 = max(x1, ci.x + ci.w), max(y1, ci.y + ci.h)
	}
	n.ink = {x0, y0, x1 - x0, y1 - y0}
	// A transform moves all of it (in the parent's space).
	if is_transformed(s) do n.ink = xf_bounds(node_matrix(ui, i, 1), n.ink)
	if s.filter.count > 0 {
		// A blur or drop shadow reaches past everything the box draws,
		// transformed (the filter runs on the window's pixels).
		rf := raster.filter_reach(&s.filter)
		n.ink = {n.ink.x - rf[0] - INK_SLACK, n.ink.y - rf[1] - INK_SLACK, n.ink.w + rf[0] + rf[2] + 2 * INK_SLACK, n.ink.h + rf[1] + rf[3] + 2 * INK_SLACK}
	}
	return n.ink
}

@(private)
is_container :: #force_inline proc(k: Kind) -> bool {
	return k == .Root || k == .Col || k == .Row || k == .Radio_Group || k == .Tabs || k == .Tab_List || k == .Tab_Panel || k == .Dialog || k == .List
}

// Padding plus border, horizontal and vertical.
@(private)
edge_sum :: proc(s: ^Style) -> [2]f32 {
	return {
		s.padding[1] + s.padding[3] + s.border_width[1] + s.border_width[3],
		s.padding[0] + s.padding[2] + s.border_width[0] + s.border_width[2],
	}
}

// Padding plus border before the content along `axis` (left or top).
@(private)
edge_before :: proc(s: ^Style, axis: int) -> f32 {
	return s.padding[3] + s.border_width[3] if axis == 0 else s.padding[0] + s.border_width[0]
}

// Margins before and after along `axis` (0 = x, 1 = y).
@(private)
margins :: proc(s: ^Style, axis: int) -> (before, after: f32) {
	if axis == 0 do return s.margin[3], s.margin[1]
	return s.margin[0], s.margin[2]
}

// Whether the margins before and after along `axis` are auto.
@(private)
margin_autos :: proc(s: ^Style, axis: int) -> (before, after: bool) {
	if axis == 0 do return s.margin_auto[3], s.margin_auto[1]
	return s.margin_auto[0], s.margin_auto[2]
}

// A width/height/min-/max-/flex-basis resolved to a border-box size
// (box-sizing: content-box adds the padding and border).
@(private)
box_size :: proc(s: ^Style, l: Length, axis: int, ref: f32) -> (f32, bool) {
	v, ok := resolve(l, ref)
	if ok && s.box_sizing == .Content_Box do v += edge_sum(s)[axis]
	return v, ok
}

// Percentage paddings and margins, of the containing block's width (CSS:
// on every side). Intrinsic sizes leave them out: measure resets them.
@(private)
resolve_pct_edges :: proc(s: ^Style, cb: f32) {
	if s.padding_pct == {} && s.margin_pct == {} do return
	for k in 0 ..< 4 {
		s.padding[k] = clamp_length(s.edge_fixed[0][k] + s.padding_pct[k] * cb / 100)
		s.margin[k] = clamp_length(s.edge_fixed[1][k] + s.margin_pct[k] * cb / 100)
	}
}

// A restyle that lays out the same keeps layout's used paddings and margins
// (percentages resolved): the fresh style holds only their px part.
@(private)
keep_used_edges :: proc(s: ^Style, padding, margin: [4]f32) {
	if s.padding_pct == {} && s.margin_pct == {} do return
	s.padding, s.margin = padding, margin
}

// A container's in-flow order: by `order`, then tree order.
@(private)
ordered_children :: proc(ui: ^UI, i: u32) -> []u32 {
	Keyed :: struct {
		order: i32,
		node:  u32,
	}
	kids := make([dynamic]Keyed, context.temp_allocator)
	reorder := false
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		append(&kids, Keyed{ui.nodes[c].style.order, c})
		reorder ||= ui.nodes[c].style.order != 0
	}
	if reorder do sort_by(kids[:], proc(a, b: Keyed) -> bool {return a.order < b.order})
	out := make([]u32, len(kids), context.temp_allocator)
	for k, j in kids do out[j] = k.node
	return out
}

@(private)
main_gap :: proc(s: ^Style) -> f32 {
	return s.gap[1] if s.direction == .Row else s.gap[0]
}

@(private)
main_axis :: proc(s: ^Style) -> int {
	return 0 if s.direction == .Row else 1
}

@(private)
size_prop :: proc(s: ^Style, axis: int) -> Length {
	return s.width if axis == 0 else s.height
}

@(private)
min_prop :: proc(s: ^Style, axis: int) -> Length {
	return s.min_width if axis == 0 else s.min_height
}

@(private)
max_prop :: proc(s: ^Style, axis: int) -> Length {
	return s.max_width if axis == 0 else s.max_height
}

@(private)
span :: proc(r: Rect, axis: int) -> (pos, size: f32) {
	if axis == 0 do return r.x, r.w
	return r.y, r.h
}

@(private)
set_span :: proc(r: ^Rect, axis: int, pos, size: f32) {
	if axis == 0 {
		r.x, r.w = pos, size
	} else {
		r.y, r.h = pos, size
	}
}

// Resolves a size. `ref` < 0 means the percentage basis is unknown.
@(private)
resolve :: proc(l: Length, ref: f32) -> (f32, bool) {
	switch l.unit {
	case .Px:
		return l.value, true
	case .Percent:
		if ref >= 0 do return clamp_length(l.value * ref / 100), true
	case .Auto, .Em, .Rem, .Vw, .Vh, .Vmin, .Vmax: // relative units are px after styling
	}
	return 0, false
}

// Bottom-up along `axis`: the preferred border-box size (`fit`) and the
// size below which the content would overflow (`content_fit`). They differ
// for wrapping text (its longest word) and around scroll containers (whose
// content scrolls, so they add only their edges to the minimum).
@(private)
measure :: proc(ui: ^UI, i: u32, axis: int) -> f32 {
	if i != ui.vertical_inner && is_ortho_root(ui, i) do return measure_vertical(ui, i, axis)
	if axis == 0 {
		ns := &ui.nodes[i].style
		if ns.padding_pct != {} || ns.margin_pct != {} do ns.padding, ns.margin = ns.edge_fixed[0], ns.edge_fixed[1]
	}
	s := &ui.nodes[i].style
	content, min_content: f32
	if is_grid(ui, i) {
		content, min_content = measure_grid(ui, i, axis)
	} else if is_container(ui.nodes[i].kind) {
		main := main_axis(s)
		count := 0
		widest: f32 = 0 // the largest item's minimum along the main axis
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			cs := &ui.nodes[c].style
			if cs.display == .None do continue
			size := measure(ui, c, axis)
			if out_of_flow(cs) do continue // placed on its own: adds nothing here
			min_size := min_contribution(ui, c, axis)
			b, a := margins(cs, axis)
			if axis == main {
				content += size + b + a
				min_content += min_size + b + a
				widest = max(widest, min_size + b + a)
			} else {
				content = max(content, size + b + a)
				min_content = max(min_content, min_size + b + a)
			}
			count += 1
		}
		if axis == main && count > 1 {
			g := main_gap(s) * f32(count - 1)
			content += g
			min_content += g
		}
		if wraps(s) && ui.nodes[i].kind != .List {
			if axis == main {
				min_content = widest // each item may take a line of its own
				if axis == 1 do content = column_length(ui, i)
			} else if axis == 1 {
				content, min_content = measure_lines_cross(ui, i, 1) // a row's lines, broken in the width pass
			} else {
				content, min_content = column_lines(ui, i)
			}
		}
		// A virtual list is as tall as all its rows, built or not.
		if ui.nodes[i].kind == .List && axis == 1 {
			st := ui.lists[i]
			content = f32(st.count) * st.row_height
			min_content = content
		}
	} else {
		content, min_content = measure_leaf(ui, i, axis)
		// A leaf's children are out of the flow (a dropdown's popup).
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			if ui.nodes[c].style.display != .None do measure(ui, c, axis)
		}
	}
	edges := edge_sum(s)[axis]
	size := content + edges
	ui.nodes[i].content_fit[axis] = min_content + edges
	if v, ok := box_size(s, size_prop(s, axis), axis, -1); ok {
		size = max(v, edges)
	} else if s.aspect_ratio > 0 && ui.nodes[i].kind != .Image {
		// The size the ratio gives from the other axis; visible content can
		// make the box bigger, and it is the box's automatic minimum.
		if other, has := ratio_basis(ui, i, axis); has {
			size = ratio_size(s, axis, other)
			if s.overflow[axis] == .Visible {
				size = max(size, ui.nodes[i].content_fit[axis] if axis == 0 else content + edges)
				ui.nodes[i].content_fit[axis] = size
			}
		}
	}
	// A flex item's flex-basis stands in for its size along the container's
	// main axis (percentages need the container: they resolve in arrange).
	if p := ui.nodes[i].parent; p != 0 && is_container(ui.nodes[p].kind) && ui.nodes[p].kind != .List && !is_grid(ui, p) && main_axis(&ui.nodes[p].style) == axis && !out_of_flow(s) {
		if v, ok := box_size(s, s.flex_basis, axis, -1); ok do size = max(v, edges)
	}
	if v, ok := box_size(s, max_prop(s, axis), axis, -1); ok {
		size = min(size, v)
		// A definite maximum caps the automatic minimum too (CSS).
		ui.nodes[i].content_fit[axis] = min(ui.nodes[i].content_fit[axis], v)
	}
	if v, ok := box_size(s, min_prop(s, axis), axis, -1); ok do size = max(size, v)
	ui.nodes[i].fit[axis] = size
	return size
}

// The other axis' border-box size an aspect ratio works from: a definite
// height (its own, or a row's definite height it stretches to) for the
// width; the width layout gave it for the height.
@(private)
ratio_basis :: proc(ui: ^UI, i: u32, axis: int) -> (f32, bool) {
	if axis == 1 do return ui.nodes[i].rect.w, true
	s := &ui.nodes[i].style
	if h, ok := box_size(s, s.height, 1, -1); ok do return h, true
	p := ui.nodes[i].parent
	if p == 0 || !is_container(ui.nodes[p].kind) || is_grid(ui, p) do return 0, false
	ps := &ui.nodes[p].style
	if main_axis(ps) != 0 || wraps(ps) || out_of_flow(s) do return 0, false
	align := s.align_self if s.align_self != .Auto else ps.align_items
	top, bottom := margin_autos(s, 1)
	if align != .Stretch || top || bottom do return 0, false
	ph, ok := box_size(ps, ps.height, 1, -1)
	if !ok do return 0, false
	b, a := margins(s, 1)
	return max(0, ph - edge_sum(ps)[1] - b - a), true
}

// What child `c` adds to its container's minimum along `axis` (without
// margins): its own size when that is definite (a width or height, or the
// size its aspect ratio gives), as in CSS; else its content's minimum.
// A box whose content scrolls (overflow auto or scroll) adds only its edges:
// Skald goes further than CSS here, so a scrolling list does not hold every
// box around it open. Clipping alone (overflow hidden) keeps the content's
// minimum. A min-width/min-height replaces all of that.
@(private)
min_contribution :: proc(ui: ^UI, c: u32, axis: int) -> f32 {
	cs := &ui.nodes[c].style
	size := ui.nodes[c].fit[axis]
	out := min(ui.nodes[c].content_fit[axis], size)
	_, definite := box_size(cs, size_prop(cs, axis), axis, -1)
	if !definite && cs.aspect_ratio > 0 && ui.nodes[c].kind != .Image {
		_, definite = ratio_basis(ui, c, axis)
	}
	if definite {
		out = size
	} else if cs.overflow[axis] == .Auto || cs.overflow[axis] == .Scroll {
		out = edge_sum(cs)[axis]
	}
	// An explicit minimum replaces the automatic one (CSS: it applies only
	// while min-width/min-height is auto), so `min-width: 0` lets a clipped
	// item shrink below its content.
	if lo, ok := box_size(cs, min_prop(cs, axis), axis, -1); ok do out = max(lo, edge_sum(cs)[axis])
	return out
}

// Size along `axis` an aspect ratio gives from the other axis' border-box
// size: between border boxes, or content boxes with box-sizing: content-box.
@(private)
ratio_size :: proc(s: ^Style, axis: int, other: f32) -> f32 {
	e := edge_sum(s)
	r := s.aspect_ratio if axis == 0 else 1 / s.aspect_ratio
	if s.box_sizing == .Content_Box do return max(other - e[1 - axis], 0) * r + e[axis]
	return other * r
}

// Content size of a text, button, field, checkbox or toggle along `axis`
// (preferred, minimum). Heights come after widths: the text wraps at the
// node's content width (a checkbox's label, beside its indicator).
@(private)
measure_leaf :: proc(ui: ^UI, i: u32, axis: int) -> (content, min_content: f32) {
	s := &ui.nodes[i].style
	kind := ui.nodes[i].kind
	offset := label_offset(ui, i)
	if axis == 0 {
		if is_field(kind) || kind == .Slider do return 0, 0 // the value scrolls inside (a slider's track spans the box): no widening
		if kind == .Image {
			w := measure_image(ui, i, 0)
			return w, w
		}
		if kind == .Dropdown {
			// As wide as its widest option, so choosing one does not move things.
			w: f32
			for o in ui.nodes[i].options {
				ow, _ := text_widths(ui, o, s)
				w = max(w, ow)
			}
			return w, w
		}
		w, min_w: f32
		if ui.nodes[i].text != "" || !has_indicator(kind) || has_runs(ui, i) do w, min_w = text_widths(ui, field_text(ui, i), s, node_runs(ui, i))
		return w + offset, min_w + offset
	}
	if kind == .Image {
		h := measure_image(ui, i, 1)
		return h, h
	}
	if kind == .Slider {
		d := thumb_size(ui, i)
		return d, d
	}
	h := wrap_node(ui, i, ui.nodes[i].rect.w - edge_sum(s).x - offset)
	if is_field(kind) {
		// One line tall at least; a textarea's text scrolls inside it.
		line_h := node_line_height(ui, i)
		return line_h, line_h
	}
	if has_indicator(kind) do h = max(h if ui.nodes[i].text != "" else 0, indicator_size(ui, i).y)
	return h, h
}

@(private)
Flex_Item :: struct {
	node:       u32,
	base:       f32,
	hyp:        f32,
	size:       f32,
	lo, hi:     f32,
	grow:       f32,
	shrink:     f32,
	before:     f32,
	after:      f32,
	auto_before, auto_after: bool,
	frozen:     bool,
}

// Top-down along `axis`: places the children of `i` inside its (already set)
// span, then theirs.
@(private)
arrange :: proc(ui: ^UI, i: u32, axis: int) {
	if i != ui.vertical_inner && is_ortho_root(ui, i) {
		// Its box is set; it lays out its subtree once its height is.
		if axis == 1 do layout_vertical(ui, i, true)
		return
	}
	s := &ui.nodes[i].style
	pos, size := span(ui.nodes[i].rect, axis)
	origin := pos + edge_before(s, axis)
	avail := max(0, size - edge_sum(s)[axis])
	if axis == 0 {
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			// An absolute or fixed box's percentages are of its containing
			// block's padding box, not of its parent.
			cb := avail
			if out_of_flow(&ui.nodes[c].style) do cb = containing_block_width(ui, c)
			resolve_pct_edges(&ui.nodes[c].style, cb)
		}
	}
	if ui.nodes[i].kind == .List {
		// Rows at their index along y, stretched (or aligned) across.
		if axis == 1 {
			arrange_list(ui, i, origin)
		} else {
			arrange_cross(ui, i, axis, origin, avail)
		}
	} else if is_grid(ui, i) {
		arrange_grid(ui, i, axis, origin, avail)
		if axis == 0 && s.text_dir == .Rtl do mirror_children(ui, i, origin, avail)
	} else if is_container(ui.nodes[i].kind) {
		if axis == main_axis(s) {
			arrange_main(ui, i, axis, origin, avail)
		} else {
			arrange_cross(ui, i, axis, origin, avail)
		}
		// direction: rtl: a row runs from the right, a column's items start there.
		if axis == 0 && s.text_dir == .Rtl do mirror_children(ui, i, origin, avail)
	}
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		cs := &ui.nodes[c].style
		if cs.display == .None do continue
		if .Popup in ui.nodes[c].flags {
			place_popup(ui, c, axis)
			continue
		}
		if .Open in ui.nodes[c].flags && out_of_flow(cs) {
			place_dialog(ui, c, axis)
			continue
		}
		if ui.nodes[c].kind == .Tooltip && out_of_flow(cs) do continue // placed below, once its owner is arranged
		#partial switch cs.position {
		case .Absolute, .Fixed: place_positioned(ui, c, axis, origin)
		case .Relative:         offset_relative(ui, c, axis, avail)
		}
	}
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if ui.nodes[c].style.display == .None do continue
		// The tooltip is the window's last child: its owner's box is set by
		// now, and a tooltip goes where the owner is.
		if ui.nodes[c].kind == .Tooltip && out_of_flow(&ui.nodes[c].style) do place_tooltip(ui, c, axis)
		arrange(ui, c, axis)
	}
}

// Mirrors node `i`'s in-flow children horizontally within its content box
// (`origin`, `avail` px wide): right-to-left placement.
@(private)
mirror_children :: proc(ui: ^UI, i: u32, origin, avail: f32) {
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		n := &ui.nodes[c]
		if n.style.display == .None || out_of_flow(&n.style) do continue
		n.rect.x = origin + avail - (n.rect.x - origin) - n.rect.w
		// The margins stay on their physical sides: mirroring moved the gap
		// laid out for the left one to the right.
		if !n.style.margin_auto[3] && !n.style.margin_auto[1] do n.rect.x += n.style.margin[3] - n.style.margin[1]
	}
}

// The main axis: flexible lengths, then justify-content.
@(private)
arrange_main :: proc(ui: ^UI, i: u32, axis: int, origin, avail: f32) {
	s := &ui.nodes[i].style
	items := make([dynamic]Flex_Item, context.temp_allocator)
	for c in ordered_children(ui, i) {
		cs := &ui.nodes[c].style
		if cs.display == .None {
			hide_subtree(ui, c, axis, origin)
			continue
		}
		if out_of_flow(cs) do continue
		fit := ui.nodes[c].fit[axis]
		content_fit := ui.nodes[c].content_fit[axis]
		edges := edge_sum(cs)[axis]
		it := Flex_Item{node = c, grow = cs.flex_grow, shrink = cs.flex_shrink}
		it.before, it.after = margins(cs, axis)
		it.auto_before, it.auto_after = margin_autos(cs, axis)

		explicit, has_explicit := box_size(cs, size_prop(cs, axis), axis, avail)
		if b, ok := box_size(cs, cs.flex_basis, axis, avail); ok {
			it.base = b
		} else if has_explicit {
			it.base = explicit
		} else {
			it.base = fit
		}
		it.base = max(it.base, edges)
		max_v, has_max := box_size(cs, max_prop(cs, axis), axis, avail)
		if v, ok := box_size(cs, min_prop(cs, axis), axis, avail); ok {
			it.lo = v
		} else if cs.overflow[axis] != .Visible {
			it.lo = 0 // a scroll container's automatic minimum (CSS)
		} else {
			it.lo = min(content_fit, explicit) if has_explicit else content_fit
			// A maximum caps the automatic minimum (percentages resolve here,
			// not at measure time).
			if has_max do it.lo = min(it.lo, max_v)
		}
		it.lo = max(it.lo, edges)
		it.hi = max(f32)
		if has_max do it.hi = max(max_v, it.lo)
		it.hyp = clamp(it.base, it.lo, it.hi)
		append(&items, it)
	}

	if !wraps(s) {
		place_main(ui, s, items[:], axis, origin, avail)
	} else if axis == 0 {
		// A row breaks into lines here, by its items' hypothetical widths.
		for r in break_flex_lines(ui, items[:], main_gap(s), avail) do place_main(ui, s, items[r[0]:r[1]], axis, origin, avail)
	} else {
		// A column's lines were broken at measure time (column_lines).
		start := 0
		for k in 1 ..= len(items) {
			if k == len(items) || ui.nodes[items[k].node].flex_line != ui.nodes[items[start].node].flex_line {
				place_main(ui, s, items[start:k], axis, origin, avail)
				start = k
			}
		}
	}
}

// One line of flex items along the main axis: flexible lengths, then
// justify-content.
@(private)
place_main :: proc(ui: ^UI, s: ^Style, items: []Flex_Item, axis: int, origin, avail: f32) {
	n := len(items)
	gap := main_gap(s)
	fixed := gap * f32(max(n - 1, 0))
	for it in items do fixed += it.before + it.after
	resolve_flexible(items, avail - fixed)

	used := fixed
	for it in items do used += it.size
	left := avail - used
	// Auto margins take positive free space first (CSS), leaving none to
	// justify.
	autos := 0
	for it in items do autos += int(it.auto_before) + int(it.auto_after)
	if autos > 0 && left > 0 {
		share := left / f32(autos)
		for &it in items {
			if it.auto_before do it.before += share
			if it.auto_after do it.after += share
		}
		left = 0
	}
	start, between: f32 = 0, gap
	switch s.justify {
	case .Normal, .Start, .Stretch:
	case .End:
		start = left
	case .Center:
		start = left / 2
	case .Space_Between:
		if n > 1 && left > 0 do between += left / f32(n - 1)
	case .Space_Around:
		if left > 0 && n > 0 {
			start = left / f32(n) / 2
			between += left / f32(n)
		}
	case .Space_Evenly:
		if left > 0 {
			start = left / f32(n + 1)
			between += left / f32(n + 1)
		}
	}

	pos := origin + start
	for it in items {
		pos += it.before
		set_span(&ui.nodes[it.node].rect, axis, pos, it.size)
		pos += it.size + it.after + between
	}
}

// The cross axis: align-items / align-self (a wrapping container's lines:
// flexwrap.odin).
@(private)
arrange_cross :: proc(ui: ^UI, i: u32, axis: int, origin, avail: f32) {
	s := &ui.nodes[i].style
	if wraps(s) && ui.nodes[i].kind != .List {
		arrange_lines_cross(ui, i, axis, origin, avail)
		return
	}
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		cs := &ui.nodes[c].style
		if cs.display == .None {
			hide_subtree(ui, c, axis, origin)
			continue
		}
		if !out_of_flow(cs) do place_cross(ui, c, s, axis, origin, avail, avail)
	}
}

// Item `c` across its line (`origin`, `avail`) of a container styled `s`.
@(private)
place_cross :: proc(ui: ^UI, c: u32, s: ^Style, axis: int, origin, avail, ref: f32) {
	cs := &ui.nodes[c].style
	place_aligned(ui, c, axis, origin, avail, cs.align_self if cs.align_self != .Auto else s.align_items, ref)
}

// Item `c` in the span `origin`, `avail` along `axis`, aligned by `align`;
// percentage sizes are of `ref`.
// Items that are not stretched get their fit-content size: the preferred
// size, but no more than the space (down to their minimum), so wrapping
// text wraps instead of overflowing.
@(private)
place_aligned :: proc(ui: ^UI, c: u32, axis: int, origin, avail: f32, self_align: Align, ref: f32) {
	cs := &ui.nodes[c].style
	b, a := margins(cs, axis)
	room := avail - b - a
	// Auto margins take the free space (CSS): they override the alignment
	// and keep the item from stretching.
	align := self_align
	auto_b, auto_a := margin_autos(cs, axis)
	if auto_b || auto_a do align = .Center if auto_b && auto_a else .End if auto_b else .Start

	size: f32
	if v, ok := box_size(cs, size_prop(cs, axis), axis, ref); ok {
		size = v
	} else if align == .Stretch {
		size = room
	} else {
		size = min(ui.nodes[c].fit[axis], max(ui.nodes[c].content_fit[axis], room))
	}
	if v, ok := box_size(cs, max_prop(cs, axis), axis, ref); ok do size = min(size, v)
	if v, ok := box_size(cs, min_prop(cs, axis), axis, ref); ok do size = max(size, v)
	size = max(size, edge_sum(cs)[axis])

	pos: f32
	switch align {
	case .Auto, .Start, .Stretch: pos = origin + b
	case .Center:                 pos = origin + b + (room - size) / 2
	case .End:                    pos = origin + avail - a - size
	}
	if (auto_b || auto_a) && size > room do pos = origin + b // no negative free space for auto margins
	set_span(&ui.nodes[c].rect, axis, pos, size)
}

// CSS flexible length resolution (flex-grow / flex-shrink with min/max freezing).
@(private)
resolve_flexible :: proc(items: []Flex_Item, space: f32) {
	hyp_sum: f32
	for it in items do hyp_sum += it.hyp
	growing := hyp_sum < space

	for &it in items {
		it.size = it.hyp
		factor := it.grow if growing else it.shrink
		it.frozen = factor == 0 || (growing && it.base > it.hyp) || (!growing && it.base < it.hyp)
	}
	if hyp_sum == space do return

	initial_free: f32
	for pass in 0 ..= len(items) {
		used: f32
		active := false
		factor_sum: f32
		for it in items {
			used += it.size if it.frozen else it.base
			if !it.frozen {
				active = true
				factor_sum += it.grow if growing else it.shrink
			}
		}
		if !active do break
		free := space - used
		if pass == 0 do initial_free = free
		// Flexbox 9.7 step 4b: factors that sum to less than 1 hand out only
		// that fraction of the initial free space.
		if factor_sum < 1 && abs(initial_free * factor_sum) < abs(free) do free = initial_free * factor_sum

		weight_sum: f32
		for it in items do if !it.frozen do weight_sum += it.grow if growing else it.shrink * it.base
		for &it in items {
			if it.frozen do continue
			w := it.grow if growing else it.shrink * it.base
			it.size = it.base + (free * w / weight_sum if weight_sum > 0 else 0)
		}

		violation: f32
		for it in items {
			if it.frozen do continue
			violation += clamp(it.size, it.lo, it.hi) - it.size
		}
		for &it in items {
			if it.frozen do continue
			clamped := clamp(it.size, it.lo, it.hi)
			if violation == 0 || (violation > 0 && clamped > it.size) || (violation < 0 && clamped < it.size) {
				it.size = clamped
				it.frozen = true
			}
		}
	}
}

// display: none: the subtree collapses to a point (along `axis`).
@(private)
hide_subtree :: proc(ui: ^UI, i: u32, axis: int, at: f32) {
	set_span(&ui.nodes[i].rect, axis, at, 0)
	if axis == 1 do ui.nodes[i].line_count = 0 // not laid out: no lines
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do hide_subtree(ui, c, axis, at)
}

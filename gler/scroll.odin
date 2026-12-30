package gler

import "core:math"
import raster "raster"

// Scroll containers: nodes whose `overflow` is not `visible` clip their
// content to their padding box and offset it by `scroll`. Layout places the
// content as if unscrolled; `scroll_pass` then clamps every offset and shifts
// the content, so node rects stay in window coordinates.

// Logical px of a line: an arrow key scrolls it, and a touchpad's step on Linux.
@(private)
WHEEL_STEP :: 40
// ...and one notch of a mouse's wheel, as browsers have it.
@(private)
WHEEL_NOTCH :: 100

@(private)
clips :: #force_inline proc(ui: ^UI, i: u32) -> bool {
	o := ui.nodes[i].style.overflow
	return o[0] != .Visible || o[1] != .Visible
}

// The wheel and keyboard scroll this axis (auto/scroll; hidden only scrolls
// programmatically).
@(private)
user_scrollable :: proc(ui: ^UI, i: u32, axis: int) -> bool {
	o := ui.nodes[i].style.overflow[axis]
	return (o == .Auto || o == .Scroll) && ui.nodes[i].scroll_max[axis] > 0
}

// Border box minus borders: what a scroll container clips its content to.
@(private)
padding_box :: proc(ui: ^UI, i: u32) -> Rect {
	return padding_of(ui, i, ui.nodes[i].rect)
}

// Node `i`'s padding box where its border box is `r`.
@(private)
padding_of :: proc(ui: ^UI, i: u32, r: Rect) -> Rect {
	b := ui.nodes[i].style.border_width
	return Rect{r.x + b[3], r.y + b[0], max(0, r.w - b[1] - b[3]), max(0, r.h - b[0] - b[2])}
}

// The inner radii of node `i`'s padding box (its border radius less its
// borders, as CSS clips), at `scale`.
@(private)
padding_radii :: proc(ui: ^UI, i: u32, scale: f32 = 1) -> raster.Radii {
	s := ui.nodes[i].style
	if s.radius == 0 do return {}
	lr := ui.nodes[i].rect
	r := scaled(lr, scale)
	return raster.box_geometry(raster.Box{rect = raster.Rect(r), radii = box_radii(ui, s, lr.w, lr.h) * scale, border = s.border_width * scale}).inner_radii
}

// Whether `p` is inside the rounded rect `r`.
@(private)
inside_rounded :: proc(r: Rect, radii: raster.Radii, p: [2]f32) -> bool {
	if p.x < r.x || p.y < r.y || p.x >= r.x + r.w || p.y >= r.y + r.h do return false
	corners := [4][2]f32{{r.x + radii[0].x, r.y + radii[0].y}, {r.x + r.w - radii[1].x, r.y + radii[1].y}, {r.x + r.w - radii[2].x, r.y + r.h - radii[2].y}, {r.x + radii[3].x, r.y + r.h - radii[3].y}}
	for c, k in corners {
		dx := p.x - c.x if (k == 1 || k == 2) else c.x - p.x
		dy := p.y - c.y if (k == 2 || k == 3) else c.y - p.y
		if dx > 0 && dy > 0 && radii[k].x > 0 && radii[k].y > 0 {
			u, v := dx / radii[k].x, dy / radii[k].y
			if u * u + v * v > 1 do return false
		}
	}
	return true
}

@(private)
intersect :: proc(a, b: Rect) -> Rect {
	x0, y0 := max(a.x, b.x), max(a.y, b.y)
	x1, y1 := min(a.x + a.w, b.x + b.w), min(a.y + a.h, b.y + b.h)
	return Rect{x0, y0, max(0, x1 - x0), max(0, y1 - y0)}
}

// The smallest rect holding both.
@(private)
union_rect :: proc(a, b: Rect) -> Rect {
	x0, y0 := min(a.x, b.x), min(a.y, b.y)
	x1, y1 := max(a.x + a.w, b.x + b.w), max(a.y + a.h, b.y + b.h)
	return Rect{x0, y0, x1 - x0, y1 - y0}
}

// How far scrolling moved node `i`: rect + this = where it would be without
// scrolling.
@(private)
ancestor_scroll :: proc(ui: ^UI, i: u32, memo: ^Tree_Memo = nil) -> [2]f32 {
	s := ui.nodes[i].scrolled
	if above := memo_above(ui, memo, i); len(above) > 0 {
		return s + (row_scroll(ui, i) if .List_Row in ui.nodes[i].flags else above[len(above) - 1].row)
	}
	for a := i; a != 0; a = ui.nodes[a].parent do if .List_Row in ui.nodes[a].flags do return s + row_scroll(ui, a)
	return s
}

// What list row `row`'s placement left out of its scrolling (list_row_shift).
@(private)
row_scroll :: proc(ui: ^UI, row: u32) -> (s: [2]f32) {
	l := ui.nodes[row].parent
	axis := list_axis(ui, l)
	s[axis] = scroll_sign(ui, l)[axis] * f32(list_offset(&ui.lists[l], ui.lists[l].first))
	return
}

// Per physical axis, which way node `i`'s scroll offset moves its content
// in the window: -1 where its content starts at the far side (vertical-rl and
// sideways-rl blocks stack leftward, sideways-lr lines run upward, rtl lines
// run backward), so the offset counts from the start of its content and its
// content extents past the near side. A reversed flex container
// (row-reverse, column-reverse) starts its content at its main end, a
// wrap-reverse one its lines at the cross end.
@(private)
scroll_sign :: proc(ui: ^UI, i: u32) -> [2]f32 {
	s := ui.nodes[i].style
	sign := [2]f32{-1 if s.text_dir == .Rtl else 1, 1} // inline, block
	if (is_reversed(s) || s.wrap == .Wrap_Reverse) && is_container(ui.nodes[i].kind) && ui.nodes[i].kind != .List && !is_grid(ui, i) {
		if is_reversed(s) do sign[main_axis(s)] *= -1
		if s.wrap == .Wrap_Reverse do sign[1 - main_axis(s)] *= -1
	}
	switch s.writing_mode {
	case .Horizontal_Tb:
	case .Vertical_Rl, .Sideways_Rl: return {-sign[1], sign[0]}
	case .Vertical_Lr:               return {sign[1], sign[0]}
	case .Sideways_Lr:               return {sign[1], -sign[0]}
	}
	return sign
}

// A scroll container's scrollable overflow in unshifted window coordinates:
// the padding box grown to hold the content (`near`: the smallest x and y,
// `far`: the largest).
@(private)
Scroll_Extent :: struct {
	near, far: [2]f32,
}

// The scrollable overflow of a clipping box, as CSS defines it: the border
// boxes of every descendant whose nearest clipping box (along clip_parent: the
// parent for boxes in the flow, the containing block for absolute ones) is
// that box, so what a clipping child holds stays inside it, and an absolute
// box counts for its containing block's scroller. Boxes without an area add
// nothing (as in Chromium). The margins of the boxes in its flow, and its
// padding past them, are not in it: flow_extent. Read off the boxes as layout
// left them (`box`), for every clipping box at once.
@(private)
scroll_extents :: proc(ui: ^UI) -> []Scroll_Extent {
	out := make([]Scroll_Extent, len(ui.nodes), context.temp_allocator)
	scope := make([]u32, len(ui.nodes), context.temp_allocator) // the nearest clipping box, a box itself included
	walk :: proc(ui: ^UI, i: u32, out: []Scroll_Extent, scope: []u32) {
		cp := clip_parent(ui, i)
		owner := scope[cp] if cp != 0 else 0
		if owner != 0 && i != owner do extent_add(ui, i, &out[owner])
		if clips(ui, i) {
			out[i] = extent_start(ui, i)
			scope[i] = i
		} else {
			scope[i] = owner
		}
		if s := scope[i]; s != 0 do extent_text(ui, i, s, &out[s])
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			if ui.nodes[c].style.display != .None do walk(ui, c, out, scope)
		}
	}
	walk(ui, ui.root, out, scope)
	return out
}

// scroll_extents for the one clipping box `s`.
@(private)
scroll_extent :: proc(ui: ^UI, s: u32) -> Scroll_Extent {
	walk :: proc(ui: ^UI, p, s: u32, in_scope: bool, o: ^Scroll_Extent) {
		for c := ui.nodes[p].first_child; c != 0; c = ui.nodes[c].next_sibling {
			st := ui.nodes[c].style
			if st.display == .None do continue
			mine := in_scope
			if out_of_flow(st) do mine = scroll_owner(ui, c) == s
			if mine do extent_add(ui, c, o)
			if clips(ui, c) do mine = false
			if mine do extent_text(ui, c, s, o)
			// (Past another clipping box, only what is placed against a box
			// above it can be of `s`.)
			if mine || .Out_Below in ui.nodes[c].bits do walk(ui, c, s, mine, o)
		}
	}
	e := extent_start(ui, s)
	extent_text(ui, s, s, &e)
	walk(ui, s, s, true, &e)
	return e
}

// The clipping box whose scrollable overflow node `i`'s box is part of, 0
// for none.
@(private)
scroll_owner :: proc(ui: ^UI, i: u32) -> u32 {
	a := clip_parent(ui, i)
	for a != 0 && !clips(ui, a) do a = clip_parent(ui, a)
	return a
}

// The extent of clipping box `i` with nothing in it.
@(private = "file")
extent_start :: proc(ui: ^UI, i: u32) -> Scroll_Extent {
	pb := padding_of(ui, i, ui.nodes[i].box)
	return {near = {pb.x + pb.w, pb.y + pb.h}, far = {pb.x, pb.y}}
}

@(private = "file")
extent_add :: proc(ui: ^UI, i: u32, o: ^Scroll_Extent) {
	r := ui.nodes[i].box
	if r.w <= 0 || r.h <= 0 || is_span(ui.nodes[i].kind) do return // (a span is part of its paragraph's text)
	o.near = {min(o.near.x, r.x), min(o.near.y, r.y)}
	o.far = {max(o.far.x, r.x + r.w), max(o.far.y, r.y + r.h)}
}

// Text that runs past its box (nowrap, a box sized smaller) is scrollable
// overflow of clipping box `s` too; fields scroll their text inside.
@(private = "file")
extent_text :: proc(ui: ^UI, i, s: u32, o: ^Scroll_Extent) {
	n := &ui.nodes[i]
	if !paints_text(n.kind) || is_field(n.kind) || is_span(n.kind) || n.style.display == .None do return
	r := n.box
	b, p := &n.style.border_width, &n.edges[PADDING]
	start := r.x + b[3] + p[3] + label_shift(ui, i)
	bottom := r.y + b[0] + p[0] + n.text_size.y + (p[2] if s == i else 0)
	content_w := r.w - b[1] - b[3] - p[1] - p[3] - label_offset(ui, i)
	near, far := r.x, r.x + r.w
	if s == i do near, far = r.x + b[3], r.x + r.w - b[1] // its own: its padding box
	if n.text_size.x > content_w + 0.01 && !vertical_text(ui, i) && n.line_count > 0 {
		// Wider than its box: its lines go where they are placed
		// (right-to-left ones to the left, centered ones both ways), as
		// they paint.
		rect := n.rect
		n.rect = r
		lines := text_lines(ui, i)
		n.rect = rect
		for l in lines do near, far = min(near, l.x), max(far, l.x + l.width)
	} else {
		far = max(far, start + n.text_size.x)
	}
	o.near.x, o.far = min(o.near.x, near), {max(o.far.x, far), max(o.far.y, bottom)}
	set_bit(ui, i, .Text_Over, s == i || bottom > r.y + r.h || far > r.x + r.w || near < r.x)
}

// `e`, the scrollable overflow of clipping box `i`, grown
// to hold the margin boxes of the children in its flow, all together, and its
// padding around them (unless box and children have no area).
@(private)
flow_extent :: proc(ui: ^UI, i: u32, e: Scroll_Extent) -> Scroll_Extent {
	pb := padding_of(ui, i, ui.nodes[i].box)
	near, far := [2]f32{max(f32), max(f32)}, [2]f32{min(f32), min(f32)}
	pad := ui.nodes[i].edges[PADDING]
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if ui.nodes[c].style.display == .None || out_of_flow(ui.nodes[c].style) || is_span(ui.nodes[c].kind) do continue
		r, m := ui.nodes[c].box, ui.nodes[c].edges[MARGIN]
		if ui.nodes[c].style.position == .Relative { // its place in the flow
			r.x -= relative_shift(ui, c, 0, max(0, pb.w - pad[1] - pad[3]))
			r.y -= relative_shift(ui, c, 1, max(0, pb.h - pad[0] - pad[2]))
		}
		near = {min(near.x, r.x - m[3]), min(near.y, r.y - m[0])}
		far = {max(far.x, r.x + r.w + m[1]), max(far.y, r.y + r.h + m[2])}
	}
	if near.x == max(f32) || max(far.x, pb.x + pb.w) <= min(near.x, pb.x) || max(far.y, pb.y + pb.h) <= min(near.y, pb.y) do return e
	return {{min(e.near.x, near.x - pad[3]), min(e.near.y, near.y - pad[0])}, {max(e.far.x, far.x + pad[1]), max(e.far.y, far.y + pad[2])}}
}

// After arrange: clamps each container's scroll to its content and moves every
// node by the scroll of its clip chain: its parent's for boxes in the flow,
// its containing block's for absolute ones, none for fixed ones.
@(private)
scroll_pass :: proc(ui: ^UI) {
	clear(&ui.extents)
	scroll_walk(ui, ui.root, {}, scroll_extents(ui), true)
}

@(private)
scroll_walk :: proc(ui: ^UI, i: u32, shift: [2]f32, extents: []Scroll_Extent, above_shown: bool) {
	shift, shown := shift, above_shown && ui.nodes[i].style.display != .None
	if shown && is_sticky(ui, i) do shift = sticky_shift(ui, i, shift)
	r := ui.nodes[i].box
	r.x -= shift.x
	r.y -= shift.y
	ui.nodes[i].rect = r
	ui.nodes[i].scrolled = shift
	if shown && clips(ui, i) do ui.extents[i] = flow_extent(ui, i, extents[i])
	scroll_limit(ui, i, shown)
	if c := ui.nodes[i].first_child; c != 0 {
		flow := content_shift(ui, i)
		for ; c != 0; c = ui.nodes[c].next_sibling do scroll_walk(ui, c, child_shift(ui, i, c, flow) if shown else shift, extents, shown)
	}
}

// How far node `i` scrolls, by what its content reaches (`extents`): clamps
// its offset to it. Nothing scrolls that does not clip or show, but a hidden
// list keeps its place in its rows.
@(private)
scroll_limit :: proc(ui: ^UI, i: u32, shown: bool) {
	if !clips(ui, i) || (!shown && ui.nodes[i].kind != .List) {
		ui.nodes[i].scroll = {}
		ui.nodes[i].scroll_max = {}
		return
	}
	pb := padding_of(ui, i, ui.nodes[i].box)
	pad := ui.nodes[i].edges[PADDING]
	sign := scroll_sign(ui, i)
	extent := ui.extents[i] if shown else {near = {pb.x + pb.w, pb.y + pb.h}, far = {pb.x, pb.y}}
	near, far := extent.near, extent.far
	follows := false
	if ui.nodes[i].kind == .List {
		follows = list_follows(ui, i, &ui.lists[i])
		list_seek(ui, i)
		// Exactly its rows' length along its block axis: rows past a
		// lowered count still exist until realized away and must not
		// stretch it.
		rows := f32(list_offset(&ui.lists[i], ui.lists[i].count))
		switch {
		case list_axis(ui, i) == 1: far.y = pb.y + pad[0] + rows + pad[2]
		case sign.x < 0:            near.x = pb.x + pb.w - pad[1] - rows - pad[3]
		case:                       far.x = pb.x + pad[3] + rows + pad[1]
		}
	}
	// It overflows only when the content's edge, snapped to whole pixels,
	// passes the padding box's snapped edge (browsers compare snapped
	// scroll and client sizes): float error in the edges of deep
	// descendants (6e-5 px on the music example's home page) must not
	// make a box scroll, nor show a bar that moves nothing.
	overflow :: proc(content, edge: f32) -> f32 {
		return content - edge if math.round(content) > math.round(edge) else 0
	}
	limit := [2]f32{overflow(far.x, pb.x + pb.w), overflow(far.y, pb.y + pb.h)}
	if sign.x < 0 do limit.x = overflow(pb.x, near.x)
	if sign.y < 0 do limit.y = overflow(pb.y, near.y)
	if follows do follows = limit != ui.nodes[i].scroll_max // (within a px of an end that stays, the user put it there)
	ui.nodes[i].scroll_max = limit
	if follows do ui.nodes[i].scroll[list_axis(ui, i)] = limit[list_axis(ui, i)]
	for axis in 0 ..< 2 do ui.nodes[i].scroll[axis] = clamp(ui.nodes[i].scroll[axis], 0, limit[axis])
}

// scroll_pass after an incremental layout, for what it noted: the nodes
// marked and the boxes moved. Only a clipping box whose own box, style,
// children or content's edges changed is measured again; what the others
// scroll stays. False when it is the whole pass's to do.
@(private)
scroll_noted :: proc(ui: ^UI) -> bool {
	if len(ui.rescrolled) > RESCROLL_MAX do return false
	// The clipping boxes to measure again: how far they scroll, and, but for
	// one only resized itself, what their content reaches.
	Again :: struct {
		node:    u32,
		content: bool,
	}
	again := make([dynamic]Again, context.temp_allocator)
	add :: proc(again: ^[dynamic]Again, i: u32, content := true) {
		for &a in again do if a.node == i {
			a.content ||= content
			return
		}
		append(again, Again{i, content})
	}
	for m in ui.lay_moved {
		i := m.node
		r := ui.nodes[i].box // (its size is read below, its place set by shift_box)
		r.x -= ui.nodes[i].scrolled.x
		r.y -= ui.nodes[i].scrolled.y
		ui.nodes[i].rect = r
		if clips(ui, i) do add(&again, i, !extent_stands(ui, i, m.was))
		if o := scroll_owner(ui, i); o != 0 && !extent_keeps(ui, o, i, m.was) do add(&again, o)
	}
	for i in ui.lay_marked {
		f := lay_flags(ui, i)
		if .Alive not_in ui.nodes[i].flags || f == {} do continue
		own := f & {.Self, .Style, .Width} != {}
		if clips(ui, i) && (own || ui.nodes[i].kind == .List) do add(&again, i, f & {.Self, .Style} != {} || !is_container(ui.nodes[i].kind) || ui.nodes[i].kind == .List || has_pct_edges(ui.nodes[i].style))
		if !own do continue
		if o := scroll_owner(ui, i); o != 0 {
			restructured := .Style in f || (.Self in f && is_container(ui.nodes[i].kind)) || has_pct_edges(ui.nodes[i].style)
			if restructured || !extent_keeps(ui, o, i, ui.nodes[i].box) do add(&again, o)
		}
	}
	for li, &st in ui.lists do if st.goto_row != 0 do add(&again, li)
	for c in ui.rescrolled do if live(ui, c) != 0 do add(&again, c.index)
	if len(again) > 32 do return false
	for a in again {
		i := a.node
		shown := !undisplayed(ui, i)
		if shown && clips(ui, i) && (a.content || i not_in ui.extents) {
			ui.extents[i] = flow_extent(ui, i, scroll_extent(ui, i))
		}
		scroll_limit(ui, i, shown)
	}
	// Then the shifts: of what these boxes hold, and of what moved.
	for a in again do if !undisplayed(ui, a.node) do shift_children(ui, a.node)
	for m in ui.lay_moved do shift_noted(ui, m.node)
	for i in ui.lay_marked {
		if .Alive not_in ui.nodes[i].flags || lay_flags(ui, i) & {.Self, .Style, .Ink} == {} do continue
		shift_noted(ui, i)
		if !undisplayed(ui, i) do shift_children(ui, i)
	}
	return true
}

// Whether what the content of clipping box `i` reaches stays as noted though
// the box itself left `was`: it passes the corners an empty box's starts from
// (extent_start), and no box in the flow is off its place by a percentage of
// this one.
@(private = "file")
extent_stands :: proc(ui: ^UI, i: u32, was: Rect) -> bool {
	e, known := ui.extents[i]
	if !known || !is_container(ui.nodes[i].kind) do return false
	for r in ([2]Rect{was, ui.nodes[i].box}) {
		pb := padding_of(ui, i, r)
		if pb.w <= 0 || pb.h <= 0 || e.near.x >= pb.x + pb.w || e.near.y >= pb.y + pb.h || e.far.x <= pb.x || e.far.y <= pb.y do return false
	}
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if .Layer in ui.nodes[c].flags && ui.nodes[c].style.position == .Relative do return false
	}
	return true
}

// Whether clipping box `o`'s scrollable overflow stays though node `i`'s box
// left `was`, or its text changed: it moves none of the overflow's edges.
@(private = "file")
extent_keeps :: proc(ui: ^UI, o, i: u32, was: Rect) -> bool {
	if is_span(ui.nodes[i].kind) do return true // part of its paragraph's text
	e, known := ui.extents[o]
	if !known || .Text_Over in ui.nodes[i].bits || ui.nodes[i].style.position == .Relative do return false
	pad: [4]f32 // past it: its margins and the padding of the box it is in the flow of
	if ui.nodes[i].parent == o && !out_of_flow(ui.nodes[i].style) {
		for &v, k in pad do v = max(ui.nodes[i].edges[MARGIN][k], 0) + ui.nodes[o].edges[PADDING][k]
	}
	if !clips(ui, i) {
		t := e
		extent_text(ui, i, o, &t)
		if t != e || .Text_Over in ui.nodes[i].bits do return false
	}
	// On each side: it was short of the edge, or it still reaches it; and it
	// does not pass it.
	b := ui.nodes[i].box
	near, near_was := [2]f32{b.x - pad[3], b.y - pad[0]}, [2]f32{was.x - pad[3], was.y - pad[0]}
	far, far_was := [2]f32{b.x + b.w + pad[1], b.y + b.h + pad[2]}, [2]f32{was.x + was.w + pad[1], was.y + was.h + pad[2]}
	for axis in 0 ..< 2 {
		if near[axis] < e.near[axis] || far[axis] > e.far[axis] do return false
		if near_was[axis] <= e.near[axis] && near[axis] != e.near[axis] || far_was[axis] >= e.far[axis] && far[axis] != e.far[axis] do return false
	}
	// (A box without an area reaches nothing.)
	return b.w > 0 && b.h > 0
}

// position: sticky (CSS Positioned Layout 3). A sticky box is laid out in
// the flow; the scroll pass then moves it (and its subtree) to keep each
// inset it has (`top`, `right`, `bottom`, `left`; percentages of the
// scrollport) from the edges of its scrollport, the content box of its
// nearest scroll container (else the window), as far as its containing
// block lets it: its parent's content box less its margins, which for a
// child of the scroll container itself is the whole scrolled content. The
// offset is part of its shift (`scrolled`), so scrolling moves it without
// layout, as it moves everything else.

// Whether node `i` is sticky. Only a layer can be: most nodes are answered
// from their flags.
@(private)
is_sticky :: #force_inline proc(ui: ^UI, i: u32) -> bool {
	return .Layer in ui.nodes[i].flags && ui.nodes[i].style.position == .Sticky
}

// Sticky node `i`'s scroll container (0: the window).
@(private)
sticky_port :: proc(ui: ^UI, i: u32) -> u32 {
	for a := clip_parent(ui, i); a != 0; a = clip_parent(ui, a) do if clips(ui, a) do return a
	return 0
}

// `shift` (its clip chain's scroll) less sticky node `i`'s offset, its
// scroll container and parent being where the scroll pass has put them.
@(private)
sticky_shift :: proc(ui: ^UI, i: u32, shift: [2]f32) -> [2]f32 {
	at := ui.nodes[i].box
	at.x -= shift.x
	at.y -= shift.y
	port := sticky_port(ui, i)
	return shift - sticky_offset(ui, i, at, port, port_content(ui, port, ui.nodes[port].rect), ui.nodes[ui.nodes[i].parent].rect)
}

// The content box scroll container `port` (0: the window) keeps sticky
// boxes in, its border box being at `at`.
@(private)
port_content :: proc(ui: ^UI, port: u32, at: Rect) -> Rect {
	if port == 0 do return {0, 0, ui.size.x, ui.size.y}
	r := padding_of(ui, port, at)
	p := ui.nodes[port].edges[PADDING]
	return {r.x + p[3], r.y + p[0], max(0, r.w - p[1] - p[3]), max(0, r.h - p[0] - p[2])}
}

// How far sticky node `i` moves from `at` (its border box, scrolled as
// the flow), its scrollport `content` the content box of `port`, its
// parent's border box `parent` (both where scrolling put them).
@(private, optimization_mode = "favor_size")
sticky_offset :: proc(ui: ^UI, i: u32, at: Rect, port: u32, content, parent: Rect) -> (d: [2]f32) {
	if ui.nodes[i].parent == 0 do return
	s := ui.nodes[i].style
	p := ui.nodes[i].parent
	pad, border := ui.nodes[p].edges[PADDING], ui.nodes[p].style.border_width
	cb := Rect{parent.x + border[3] + pad[3], parent.y + border[0] + pad[0], parent.w - border[1] - border[3] - pad[1] - pad[3], parent.h - border[0] - border[2] - pad[0] - pad[2]}
	if p == port {
		// The scroll container's whole content, as scrolled.
		sign := scroll_sign(ui, p)
		for axis in 0 ..< 2 {
			pos, size := axis_span(cb, axis)
			n := &ui.nodes[p]
			back := n.scroll[axis] if sign[axis] > 0 else n.scroll_max[axis] - n.scroll[axis]
			set_span(&cb, axis, pos - back, size + n.scroll_max[axis])
		}
	}
	m := ui.nodes[i].edges[MARGIN]
	cb = {cb.x + m[3], cb.y + m[0], cb.w - m[1] - m[3], cb.h - m[0] - m[2]}
	for axis in 0 ..< 2 {
		ps, pz := axis_span(content, axis)
		bs, bz := axis_span(at, axis)
		cs, cz := axis_span(cb, axis)
		before, after := s.inset[3 - 3 * axis], s.inset[1 + axis] // left/right, top/bottom
		b, has_b := resolve(ui, before, pz)
		a, has_a := resolve(ui, after, pz)
		if has_b && has_a {
			// Too little room between them: the end one gives way (CSS Position 3).
			if axis == 0 && ui.nodes[p].style.text_dir == .Rtl do b = min(b, pz - a - bz)
			else do a = min(a, pz - b - bz)
		}
		if has_a {
			e := min(0, ps + pz - a - (bs + bz))
			d[axis] += max(e, min(0, cs - bs))
		}
		if has_b {
			e := max(0, ps + b - bs)
			d[axis] += min(e, max(0, cs + cz - (bs + bz)))
		}
	}
	return
}

// Scroll offset `offset`, with the sign of its writing mode (scroll_sign), as it moves content: to a whole px of the window, so
// that all of it moves alike. By a fraction, each edge would round by itself,
// and heights and gaps change by a px from frame to frame.
@(private)
scroll_px :: #force_inline proc(ui: ^UI, offset: [$N]$T) -> (out: [N]T) {
	scale := T(window_scale(ui))
	for v, k in offset {
		px := math.round(v * scale)
		// At 1.25 or 1.5 many edges lie halfway between two px, and the px of a
		// long scroll are no exact logical ones: held a hair past halfway, all
		// of them round as they do unscrolled.
		if px != 0 && scale != math.floor(scale) do px -= 1.0 / 128
		out[k] = px / scale
	}
	return
}

// How far node `i`'s scroll moves the children in its flow: its own shift
// (`scrolled`, set) and its offset.
@(private)
content_shift :: #force_inline proc(ui: ^UI, i: u32) -> [2]f32 {
	if ui.nodes[i].scroll == {} do return ui.nodes[i].scrolled // (its style need not be read)
	return ui.nodes[i].scrolled + scroll_px(ui, ui.nodes[i].scroll * scroll_sign(ui, i))
}

// The shift of node `i`'s child `c`: `flow` (content_shift) for one in the
// flow; positioned ones move with their clip chain's (an ancestor of `c`,
// shifted before it); a paragraph's spans with its text (its own shift:
// a text node's scroll offset does not move its text).
@(private)
child_shift :: #force_inline proc(ui: ^UI, i, c: u32, flow: [2]f32) -> [2]f32 {
	child := flow
	flags := ui.nodes[c].flags
	// Only a layer can be positioned: most boxes are answered from their
	// flags, without reading their style. (One not displayed goes with its
	// parent, and all in it with it: shift_hidden.)
	if .Layer in flags && out_of_flow(ui.nodes[c].style) {
		cp := clip_parent(ui, c)
		child = content_shift(ui, cp) if cp != 0 else {}
	} else if .List_Row in flags && ui.nodes[i].kind == .List {
		// Rows sit relative to the first one built (arrange_list), so the
		// scroll they move by is relative to it too: small numbers, exact
		// however far the list has scrolled.
		axis := list_axis(ui, i)
		child[axis] = ui.nodes[i].scrolled[axis] + list_row_shift(ui, i)
	} else if ui.nodes[i].kind == .Text && is_span(ui.nodes[c].kind) {
		child = ui.nodes[i].scrolled
	}
	return child
}

// The most scroll containers whose offsets moved that `rescroll` shifts the
// content of one by one; past it, the whole tree is shifted again.
@(private)
RESCROLL_MAX :: 8

// Node `i`'s scroll offset moved: the next update shifts its content.
@(private)
scroll_moved :: proc(ui: ^UI, i: u32) {
	ui.dirty += {.Scroll, .Paint}
	bar_poke(ui, i)
	if len(ui.rescrolled) > RESCROLL_MAX do return // the whole tree goes again
	for n in ui.rescrolled do if live(ui, n) == i do return
	if ui.rescrolled.allocator.procedure == nil do ui.rescrolled = make([dynamic]Node, ui.allocator)
	append(&ui.rescrolled, handle(ui, i))
}

// Only scroll offsets moved (`.Scroll`): measure and arrange never read
// them, so only the boxes inside each container that scrolled move, to
// where arrange left them (`box`) less their new shift (`shift_children`;
// ink is kept in the boxes' space). That is what the whole pass makes of
// them (`scroll_pass`, which runs when too many containers moved; under
// CHECKED, after each incremental pass, to compare bit for bit).
@(private)
rescroll :: proc(ui: ^UI) {
	whole := len(ui.rescrolled) == 0 || len(ui.rescrolled) > RESCROLL_MAX
	for c in ui.rescrolled do whole ||= live(ui, c) == 0 || !clips(ui, c.index) // removed since: the whole pass
	if whole {
		scroll_pass(ui)
	} else {
		for c in ui.rescrolled {
			// As the whole pass, within the limits it found (layout did not move).
			if ui.nodes[c.index].kind == .List do list_seek(ui, c.index)
			for axis in 0 ..< 2 do ui.nodes[c.index].scroll[axis] = clamp(ui.nodes[c.index].scroll[axis], 0, ui.nodes[c.index].scroll_max[axis])
			if !undisplayed(ui, c.index) do shift_children(ui, c.index)
		}
		when CHECKED do rescroll_check(ui)
	}
	clear(&ui.rescrolled)
	if len(ui.ink_nodes) > 0 do ink_update(ui) // ink a style moved without layout
	ui.rows.gen += 1 // inks moved
	// A popup or tooltip placed from its anchor reads the scroll offsets.
	if overlays_stale(ui) do relayout(ui)
}

// Moves what is in node `i`, displayed, to where its scroll offset puts it.
@(private)
shift_children :: proc(ui: ^UI, i: u32) {
	flow := content_shift(ui, i)
	n := &ui.nodes // (each field an array of its own: a wheel step goes over thousands)
	plain := n[i].kind != .Text && n[i].kind != .List
	for c := n[i].first_child; c != 0; c = n.next_sibling[c] {
		if !plain || n.flags[c] & {.Layer, .Undisplayed} != {} {
			shift_box(ui, c, child_shift(ui, i, c, flow))
			continue
		}
		// As shift_box, for a box in the flow.
		r := n.box[c]
		n.rect[c] = {r.x - flow.x, r.y - flow.y, r.w, r.h}
		if n.scrolled[c] == flow && .Out_Below not_in n.bits[c] do continue
		n.scrolled[c] = flow
		if n.first_child[c] != 0 do shift_children(ui, c)
	}
}

// Moves node `i`, whose box layout moved or which changed, to where the
// scrolling around it puts it.
@(private = "file")
shift_noted :: proc(ui: ^UI, i: u32) {
	p := ui.nodes[i].parent
	switch {
	case i == ui.root:
		if .Out_Below in ui.nodes[i].bits && !undisplayed(ui, i) do shift_children(ui, i) // (sticky in a window resized)
	case p == 0: // not in the window
	case undisplayed(ui, p):
		shift_hidden(ui, i, ui.nodes[p].scrolled)
	case:
		shift_box(ui, i, child_shift(ui, p, i, content_shift(ui, p)))
	}
}

// Moves box `i` to `shift` and its subtree with it. Where its shift stays so
// do its subtree's, but for boxes in it that follow one outside: placed
// against a box above it, or sticky (.Out_Below). They can move though it does
// not: what moves them may cancel out for it, or be lost in its rounding.
// Another container that scrolled inside is shifted on its own as well.
@(private = "file")
shift_box :: proc(ui: ^UI, i: u32, shift: [2]f32) {
	if .Undisplayed in ui.nodes[i].flags {
		shift_hidden(ui, i, shift)
		return
	}
	shift := sticky_shift(ui, i, shift) if is_sticky(ui, i) else shift
	r := ui.nodes[i].box
	r.x -= shift.x
	r.y -= shift.y
	ui.nodes[i].rect = r
	if ui.nodes[i].scrolled == shift && .Out_Below not_in ui.nodes[i].bits do return
	ui.nodes[i].scrolled = shift
	if ui.nodes[i].first_child != 0 do shift_children(ui, i)
}

// Moves node `i`, not displayed (or in one that is not), with all in it.
@(private = "file")
shift_hidden :: proc(ui: ^UI, i: u32, shift: [2]f32) {
	r := ui.nodes[i].box
	r.x -= shift.x
	r.y -= shift.y
	ui.nodes[i].rect = r
	if ui.nodes[i].scrolled == shift do return
	ui.nodes[i].scrolled = shift
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do shift_hidden(ui, c, shift)
}

// Under CHECKED, after an incremental rescroll: the whole pass from the same
// offsets puts every box where it is, bit for bit (an overflowed NaN or
// infinity included), then what the incremental pass left is put back, so
// checked builds go on as others do.
@(private = "file")
rescroll_check :: proc(ui: ^UI) {
	Kept :: struct {
		rect:                         Rect,
		scroll, scroll_max, scrolled: [2]f32,
	}
	n := len(ui.nodes)
	kept := make([]Kept, n, context.temp_allocator)
	for k in 1 ..< n {
		kept[k] = {ui.nodes[k].rect, ui.nodes[k].scroll, ui.nodes[k].scroll_max, ui.nodes[k].scrolled}
	}
	scroll_pass(ui)
	for k in 1 ..< n {
		if .Alive not_in ui.nodes[k].flags do continue
		w := kept[k]
		got := [?]f32{w.rect.x, w.rect.y, w.rect.w, w.rect.h, w.scroll.x, w.scroll.y, w.scroll_max.x, w.scroll_max.y, w.scrolled.x, w.scrolled.y}
		r := ui.nodes[k].rect
		s, m, d := ui.nodes[k].scroll, ui.nodes[k].scroll_max, ui.nodes[k].scrolled
		want := [?]f32{r.x, r.y, r.w, r.h, s.x, s.y, m.x, m.y, d.x, d.y}
		assert(transmute([10]u32)got == transmute([10]u32)want, "gler: an incremental rescroll left a box other than the whole pass")
	}
	for k in 1 ..< n {
		w := kept[k]
		ui.nodes[k].rect = w.rect
		ui.nodes[k].scroll, ui.nodes[k].scroll_max, ui.nodes[k].scrolled = w.scroll, w.scroll_max, w.scrolled
	}
}

// Layout (of what changed, layout_update), again whole once when a popup or
// tooltip was placed from scroll offsets that the scroll pass then clamped.
@(private)
relayout :: proc(ui: ^UI) {
	layout_update(ui)
	if overlays_stale(ui) do layout_tree(ui)
	clear(&ui.rescrolled) // the layout's scroll pass moved what they hold
	stacking_changed(ui) // the tree may have changed
}

// How far scrolling moves node `i`, as `scroll_pass` computes it from the
// offsets now: its rect + this = where layout put it. Arrange (which runs
// before the pass) uses it to place overlays from their anchors' real spots.
@(private)
scroll_shift :: proc(ui: ^UI, i: u32) -> [2]f32 {
	in_flow := !out_of_flow(ui.nodes[i].style)
	p := ui.nodes[i].parent if in_flow else clip_parent(ui, i)
	if p == 0 do return {}
	above := scroll_shift(ui, p)
	shift := above
	if clips(ui, p) && !is_span(ui.nodes[i].kind) do shift += scroll_px(ui, ui.nodes[p].scroll * scroll_sign(ui, p)) // (not a paragraph's text: child_shift)
	if in_flow && .List_Row in ui.nodes[i].flags && ui.nodes[p].kind == .List {
		// Rows move relative to the first one built, as in the pass.
		axis := list_axis(ui, p)
		shift[axis] = above[axis] + list_row_shift(ui, p)
	}
	if is_sticky(ui, i) {
		// As the pass moves it, from where layout put it and its scroll
		// container and parent.
		at := ui.nodes[i].box
		at.x -= shift.x
		at.y -= shift.y
		port := sticky_port(ui, i)
		port_at := ui.nodes[port].box
		sh := scroll_shift(ui, port) if port != 0 else [2]f32{}
		port_at.x -= sh.x
		port_at.y -= sh.y
		parent := ui.nodes[p].box
		ps := above
		parent.x -= ps.x
		parent.y -= ps.y
		shift -= sticky_offset(ui, i, at, port, port_content(ui, port, port_at), parent)
	}
	return shift
}

// Whether the open dropdown's popup, the shown tooltip or an open popover
// sits more than `slack` px from where its anchor, as scrolled now, puts it
// (a scroll offset cut to its range can move the anchor by a rounding).
@(private, optimization_mode = "favor_size")
overlays_stale :: proc(ui: ^UI, slack: f32 = 0.01) -> bool {
	off :: proc(ui: ^UI, n: u32, axis: int, pos, size, slack: f32) -> bool {
		p, s := axis_span(ui.nodes[n].rect, axis)
		return abs(p - pos) > slack || abs(s - size) > slack
	}
	if d := live(ui, ui.open_dropdown); d != 0 {
		p := ui.nodes[d].first_child
		for p != 0 && (.Popup not_in ui.nodes[p].flags) do p = ui.nodes[p].next_sibling // generated boxes may come first
		if p != 0 && ui.nodes[p].style.display != .None {
			for axis in 0 ..< 2 {
				pos, size := popup_span(ui, p, axis, ui.nodes[d].rect)
				if off(ui, p, axis, pos, size, slack) do return true
			}
		}
	}
	if t, o := live(ui, ui.tooltip), live(ui, ui.tip_owner); t != 0 && o != 0 && ui.nodes[t].style.display != .None && out_of_flow(ui.nodes[t].style) {
		for axis in 0 ..< 2 {
			pos, size := tooltip_span(ui, t, axis, ui.nodes[o].rect)
			if off(ui, t, axis, pos, size, slack) do return true
		}
	}
	return len(ui.popovers) > 0 && popovers_stale(ui, slack)
}

// Content may have moved under a still pointer (a scroll that is not the
// wheel's: keys, scrollbars, smooth scrolls, the app, focus): the hover goes
// to what is there now, as browsers do after a scroll. Returns true when it
// changed something to restyle. `still`: a layout moved it, no scroll: a
// tooltip does not start or go for that as it does for the pointer (tooltip_hover).
@(private)
refresh_hover :: proc(ui: ^UI, still := false) {
	if .Hover not_in ui.nodes[ui.root].flags do return // the pointer is not over the window
	if still && ui.scroll_input.finger do return // (one that tapped is not there any more)
	set_state_chain(ui, .Hover, hit_test(ui, ui.pointer), still)
}

// Scrolls node `i` by `delta` (window px) on the axes the user may scroll.
// Returns true when it moved.
@(private)
scroll_by :: proc(ui: ^UI, i: u32, delta: [2]f32) -> bool {
	return scroll_taking(ui, i, delta) != {}
}

// Scrolls container `i` by as much of `delta` as it can take; returns that
// part (px of `delta`, per axis).
@(private)
scroll_taking :: proc(ui: ^UI, i: u32, delta: [2]f32) -> (taken: [2]f32) {
	cancel_smooth(ui, i) // the user takes over
	sign := scroll_sign(ui, i)
	// What an offset far out (a long list's, past 16.7M px) cannot hold of a
	// small turn is kept for the next one (`scroll_rest`), so a touchpad's
	// fractions still add up there.
	rest := ui.scroll_rest[i] if ui.scroll_rest != nil else [2]f32{}
	moved := false
	for axis in 0 ..< 2 {
		if delta[axis] == 0 || !user_scrollable(ui, i, axis) do continue
		old := ui.nodes[i].scroll[axis]
		limit := f64(ui.nodes[i].scroll_max[axis])
		want := f64(old) + f64(rest[axis]) + f64(delta[axis] * sign[axis])
		next := clamp(want, 0, limit)
		stored := f32(next)
		consumed := next - f64(old) - f64(rest[axis])
		rest[axis] = f32(next - f64(stored)) if next > 0 && next < limit else 0
		taken[axis] = f32(consumed) * sign[axis]
		if stored != old {
			ui.nodes[i].scroll[axis] = stored
			moved = true
		}
	}
	if rest != {} {
		if ui.scroll_rest == nil do ui.scroll_rest = make(map[u32][2]f32, ui.allocator)
		ui.scroll_rest[i] = rest
	} else if ui.scroll_rest != nil {
		delete_key(&ui.scroll_rest, i)
	}
	if moved do scroll_moved(ui, i)
	return
}

// Mouse wheel (or touchpad) at window point `pos`, `delta` in logical px:
// positive y scrolls down, positive x right. The innermost scroll container
// under the pointer that can move takes it; what it cannot take (it reached
// its end) goes on to the next one around it, as CSS scroll chaining does.
// So turns in one direction add up: two turns scroll as their sum does,
// which lets a window, a browser and a recording merge them. Returns true
// when something scrolled (or, for a container with `scroll-behavior:
// smooth`, started to: the wheel's notches ease over WHEEL_SMOOTH_MS and
// each one moves the target on).
//
// `precise` says the turn is a touchpad's or a finger's (steps of a few px,
// many a second, already smooth): it moves the content at once whatever
// `scroll-behavior` says. A touchpad scroll that ends while it was still
// fast goes on as a flick (`touchpad_momentum`).
pointer_wheel :: proc(ui: ^UI, pos: [2]f32, delta: [2]f32, precise := false) -> bool {
	return wheel_input(ui, pos, delta, precise, precise)
}

// pointer_wheel; `pad`: it is a touchpad's (not a finger's), so its end may
// flick.
@(private)
wheel_input :: proc(ui: ^UI, pos: [2]f32, delta: [2]f32, precise, pad: bool) -> bool {
	record_wheel(ui, pos, delta)
	update(ui)
	dismiss_tooltip(ui)
	stop_fling(ui) // the user takes over
	if pad {
		pad_note(ui, pos, delta)
	} else {
		ui.scroll_input.pad.on = false // a notch or a finger: no touchpad scroll is going on
	}
	moved := wheel_chain(ui, pos, delta, precise)
	if moved {
		update(ui) // moves the hover along with the content
		highlight_hovered(ui, hit_test(ui, ui.pointer))
	}
	return moved
}

// The scroll containers under `pos` take `delta` in turn (pointer_wheel).
@(private)
wheel_chain :: proc(ui: ^UI, pos: [2]f32, delta: [2]f32, precise: bool) -> bool {
	rest := delta
	moved := false
	for n := hit_test(ui, pos); n != 0 && reachable(ui, n) && rest != {}; n = scroll_parent(ui, n) { // not past an open dialog
		taken: [2]f32
		if ui.nodes[n].kind == .Textarea {
			taken = scroll_textarea_taking(ui, n, rest)
		} else if clips(ui, n) {
			if !precise && ui.nodes[n].style.scroll_behavior == .Smooth {
				taken = scroll_wheel_smooth(ui, n, rest)
			} else {
				taken = scroll_taking(ui, n, rest)
			}
		}
		for axis in 0 ..< 2 do rest[axis] = 0 if abs(rest[axis] - taken[axis]) < 0.001 else rest[axis] - taken[axis]
		if taken != {} do moved = true
	}
	return moved
}

// A turn of the wheel on a container with `scroll-behavior: smooth`: its
// glide's target moves by `delta` (from where it is, when none runs), within
// the content. Returns the part of `delta` it took.
@(private)
scroll_wheel_smooth :: proc(ui: ^UI, i: u32, delta: [2]f32) -> (taken: [2]f32) {
	sign := scroll_sign(ui, i)
	k := smooth_index(ui, i)
	base := ui.nodes[i].scroll
	if k >= 0 {
		if ui.smooth[k].wheel {
			base = ui.smooth[k].to // more turns pile on the glide's target
		} else {
			cancel_smooth(ui, i) // a glide of scroll_to: the user takes over
			k = -1
		}
	}
	to := base
	for axis in 0 ..< 2 {
		if delta[axis] == 0 || !user_scrollable(ui, i, axis) do continue
		to[axis] = clamp(base[axis] + delta[axis] * sign[axis], 0, ui.nodes[i].scroll_max[axis])
		taken[axis] = (to[axis] - base[axis]) * sign[axis]
	}
	if taken == {} do return
	k = smooth_index(ui, i)
	m := Smooth_Scroll{node = handle(ui, i), from = ui.nodes[i].scroll, to = to, start = clock_ms(ui), wheel = true}
	if k >= 0 {
		ui.smooth[k] = m
	} else {
		if ui.smooth == nil do ui.smooth = make([dynamic]Smooth_Scroll, ui.allocator)
		append(&ui.smooth, m)
	}
	bar_poke(ui, i)
	return
}

// Whether wheel turns `a` then `b` scroll as their sum does: neither axis
// turns back (a turn back at an end would not undo what the clamp kept).
@(private)
wheel_turns_add :: proc(a, b: [2]f32) -> bool {
	return a.x * b.x >= 0 && a.y * b.y >= 0
}

// Scrolls a textarea's text by the wheel's `delta` (window px), within its
// lines; returns the part of `delta` it took (none at the end).
@(private)
scroll_textarea_taking :: proc(ui: ^UI, i: u32, delta: [2]f32) -> (taken: [2]f32) {
	sign := scroll_sign(ui, i)
	for axis in 0 ..< 2 {
		k := text_axis(ui, i, axis)
		old := node_ext(ui, i).text_scroll[k]
		set_text_scroll(ui, i, k, clamp(old + delta[axis] * sign[axis], 0, text_scroll_limit(ui, i, k)))
		if node_ext(ui, i).text_scroll[k] == old do continue
		ui.dirty += {.Paint}
		taken[axis] = (node_ext(ui, i).text_scroll[k] - old) * sign[axis]
	}
	return
}

// The axis of textarea `i`'s text that physical axis `axis` is (the index in
// its text_scroll): 0 along its lines, 1 across them.
@(private)
text_axis :: proc(ui: ^UI, i: u32, axis: int) -> int {
	return 1 - axis if vertical_text(ui, i) else axis
}

// Scrolls the clipping ancestors of `node` (innermost first) the least
// amount that brings it into view, as scrollIntoView does, without
// focusing it: at once or as each container's `scroll-behavior` says.
// Returns true when anything scrolled (or started to). The app's own
// scroll: no event.
scroll_into_view :: proc(ui: ^UI, node: Node, loc := #caller_location) -> bool {
	return bring_into_view(ui, index_of(ui, node, loc), programmatic = true)
}

// The window got shorter under the focused field (a phone's keyboard opened):
// its caret stays in sight.
@(private)
reveal_editor :: proc(ui: ^UI) {
	if f := live(ui, ui.focused); f != 0 && is_editor(ui, f) do bring_into_view(ui, f, caret = true)
}

// The next update brings the caret of field `i`, which was typed in, into view (or
// all of `i`, when it is no field):
// the field may have been scrolled away. (Not at once: the app has yet to answer
// what was typed, and one layout does for both.)
@(private)
reveal_caret :: proc(ui: ^UI, i: u32) {
	ui.reveal = handle(ui, i)
	ui.dirty += {.Paint}
}

// Scrolls every clipping ancestor of `i` (innermost first) the least amount
// that brings `i` into view, as browsers do for focus and scrollIntoView
// (`caret`: its caret, an editable paragraph's, as typing does).
// `programmatic` (scrollIntoView, not focus) follows each container's
// scroll-behavior. Returns true when anything scrolled (or started to).
@(private)
bring_into_view :: proc(ui: ^UI, i: u32, programmatic := false, caret := false) -> bool {
	changed := false
	pending: [2]f32 // how far smooth scrolls of inner containers will still move `i`
	target_node := handle(ui, i) // an update can remove `i` (a refreshed list's row)
	for a := clip_parent(ui, i); a != 0; a = clip_parent(ui, a) {
		if !clips(ui, a) do continue
		update(ui)
		if !is_valid(ui, target_node) do return changed
		r := caret_rect(ui, i) if caret else ui.nodes[i].rect
		pb := padding_box(ui, a)
		node := [2][2]f32{{r.x - pending.x, r.x + r.w - pending.x}, {r.y - pending.y, r.y + r.h - pending.y}}
		box := [2][2]f32{{pb.x, pb.x + pb.w}, {pb.y, pb.y + pb.h}}
		target := ui.nodes[a].scroll
		sign := scroll_sign(ui, a)
		for axis in 0 ..< 2 {
			// How far the content must move back (window px), the start
			// of the node (its far side where the content starts there)
			// kept in view.
			lo, hi := node[axis][0] - box[axis][0], node[axis][1] - box[axis][1]
			delta: f32
			if sign[axis] > 0 {
				if lo < 0 {
					delta = lo
				} else if hi > 0 {
					delta = min(hi, lo)
				}
			} else {
				if hi > 0 {
					delta = hi
				} else if lo < 0 {
					delta = max(lo, hi)
				}
			}
			target[axis] = clamp(target[axis] + delta * sign[axis], 0, ui.nodes[a].scroll_max[axis])
		}
		if programmatic {
			if scroll_programmatic(ui, a, target) do changed = true
			pending += (target - ui.nodes[a].scroll) * sign // nonzero while it is still on its way
		} else if target != ui.nodes[a].scroll {
			cancel_smooth(ui, a)
			ui.nodes[a].scroll = target
			scroll_moved(ui, a)
			changed = true
		}
	}
	update(ui)
	return changed
}

// A key that scrolls, which nothing else used: PageUp and PageDown by most of
// the container's height; with nothing focused also Up and Down by a wheel's
// notch, Home and End to the ends (a focused control's are the app's: arrows
// that move through its rows). It scrolls the container around the focused
// node, or around where the focus was or the last press (focus_place), that can still go that way; when
// neither is in one, the largest that shows: the page. Returns true when it
// scrolled; else the key is the app's.
@(private)
key_scroll :: proc(ui: ^UI, focused: u32, key: Key) -> bool {
	page, step: f32 // in views, in px
	#partial switch key {
	case .Page_Up:   page = -0.9
	case .Page_Down: page = 0.9
	case .Up:        step = -WHEEL_STEP
	case .Down:      step = WHEEL_STEP
	case .Home:      step = min(f32)
	case .End:       step = max(f32)
	}
	if page == 0 && (step == 0 || focused != 0) do return false
	scroll :: proc(ui: ^UI, n: u32, page, step: f32) -> bool {
		if page != 0 {
			view := padding_box(ui, n).h * abs(page)
			return scroll_by(ui, n, {0, math.copy_sign(max(view, WHEEL_STEP), page)})
		}
		// To an end: just past it (a sum with the offset stays exact).
		return scroll_by(ui, n, {0, clamp(step, -ui.nodes[n].scroll_max.y, ui.nodes[n].scroll_max.y)})
	}
	in_one, moved := false, false
	start := focused if focused != 0 else live(ui, ui.focus_place.node)
	for n := start; n != 0 && reachable(ui, n) && !moved; n = scroll_parent(ui, n) { // not past an open dialog
		if !clips(ui, n) || !user_scrollable(ui, n, 1) || hidden(ui, n) do continue
		in_one = true
		moved = scroll(ui, n, page, step)
	}
	if !in_one {
		largest: u32
		area: f32
		for i in 1 ..< u32(len(ui.nodes)) {
			if .Alive not_in ui.nodes[i].flags || !clips(ui, i) || !user_scrollable(ui, i, 1) || !reachable(ui, i) || hidden(ui, i) do continue
			b := padding_box(ui, i)
			if b.w * b.h > area do largest, area = i, b.w * b.h
		}
		if largest != 0 do moved = scroll(ui, largest, page, step)
	}
	if moved do update(ui)
	return moved
}

// A programmatic scroll on its way (scroll-behavior: smooth).
@(private)
Smooth_Scroll :: struct {
	node:     Node,
	from, to: [2]f32,
	start:    i64, // clock ms
	wheel:    bool, // a turn of the wheel (WHEEL_SMOOTH_MS, eased out), not scroll_to's (SMOOTH_SCROLL_MS, eased in and out)
	row:      int,      // scroll_to_row on a variable list: 1 + the row, whose edge `to` follows as rows are measured; 0 = none
	edge:     Row_Edge, // ...which of its edges
}

// Scrolls the scroll container `node` to `offset`: px from the start of its
// content on each axis (0, 0 = the top; `max` past its end clamps to it), at
// once or as its `scroll-behavior` says (`smooth`: over 300 ms of clock
// time). Returns true when it moves (or starts to). The app's own scroll:
// no event. A textarea's text scrolls so too, always at once; it stays
// there until its caret moves or its text changes.
scroll_to :: proc(ui: ^UI, node: Node, offset: [2]f32, loc := #caller_location) -> bool {
	i := index_of(ui, node, loc)
	update(ui) // the content's extent
	if !is_valid(ui, node) do return false // the update removed it
	if ui.nodes[i].kind == .Textarea {
		before := node_ext(ui, i).text_scroll
		for axis in 0 ..< 2 do set_scroll_offset(ui, i, axis, offset[axis])
		return node_ext(ui, i).text_scroll != before
	}
	return scroll_programmatic(ui, i, offset)
}

// Makes `node`, a scroll container or a textarea, report a Scroll event when an
// update left it at another offset (`scroll_offset`), whoever scrolled it: one
// event however far it went, until the app handled it.
set_track_scroll :: proc(ui: ^UI, node: Node, on: bool, loc := #caller_location) {
	i := index_of(ui, node, loc)
	for &w, k in ui.scroll_watch do if w.node == node {
		if !on do unordered_remove(&ui.scroll_watch, k)
		return
	}
	if !on do return
	if ui.scroll_watch == nil do ui.scroll_watch = make([dynamic]Scroll_Watch, ui.allocator)
	append(&ui.scroll_watch, Scroll_Watch{node, scrolled_by(ui, i)})
}

@(private)
Scroll_Watch :: struct {
	node: Node,
	at:   [2]f32, // as last reported
}

// The Scroll events of an update.
@(private)
scroll_watch_sync :: proc(ui: ^UI) {
	for k := len(ui.scroll_watch) - 1; k >= 0; k -= 1 {
		w := &ui.scroll_watch[k]
		if !is_valid(ui, w.node) {
			unordered_remove(&ui.scroll_watch, k)
			continue
		}
		at := scrolled_by(ui, w.node.index)
		if at == w.at do continue
		w.at = at
		waiting := false
		for ev in ui.events do waiting ||= ev.kind == .Scroll && ev.node == w.node
		if !waiting do append(&ui.events, Event{kind = .Scroll, node = w.node})
	}
}

// How far the scroll container `node`, or a textarea's text, is scrolled:
// px from the start of its content on each axis.
scroll_offset :: proc(ui: ^UI, node: Node, loc := #caller_location) -> (offset: [2]f32) {
	return scrolled_by(ui, index_of(ui, node, loc))
}

@(private)
scrolled_by :: proc(ui: ^UI, i: u32) -> (offset: [2]f32) {
	if ui.nodes[i].kind != .Textarea do return ui.nodes[i].scroll
	for axis in 0 ..< 2 do offset[axis] = node_ext(ui, i).text_scroll[text_axis(ui, i, axis)]
	return
}

// How far the scroll container `node`, or a textarea's text, can scroll on
// each axis: `scroll_offset` at its end.
scroll_range :: proc(ui: ^UI, node: Node, loc := #caller_location) -> (limit: [2]f32) {
	i := index_of(ui, node, loc)
	update(ui) // the content's extent
	if !is_valid(ui, node) do return {} // the update removed it
	if ui.nodes[i].kind != .Textarea do return ui.nodes[i].scroll_max
	for axis in 0 ..< 2 do _, limit[axis], _, _, _ = scroll_state(ui, i, axis)
	return
}

// Where in the text of a field, text or paragraph the window point `pos`
// is: the byte offset of the nearest character edge, as a press there would
// put the caret. The top left corner of `rect` gives the first line shown.
text_offset_at :: proc(ui: ^UI, node: Node, pos: [2]f32, loc := #caller_location) -> int {
	i := index_of(ui, node, loc)
	update(ui)
	if !is_valid(ui, node) || !(is_field(ui.nodes[i].kind) || ui.nodes[i].kind == .Text) do return 0
	return offset_at(ui, i, pos)
}

// The other way: where the caret would stand at byte `offset` of the text of a textarea or a
// paragraph, 1 px wide and as high as its line, window px. For what an app puts beside selected
// text. It may lie outside what is shown.
text_offset_rect :: proc(ui: ^UI, node: Node, offset: int, loc := #caller_location) -> Rect {
	i := index_of(ui, node, loc)
	update(ui)
	if !is_valid(ui, node) do return {}
	if ui.nodes[i].kind != .Textarea && ui.nodes[i].kind != .Text do return ui.nodes[i].rect
	at := clamp(offset, 0, len(edit_value(ui, i))) + gen_shift(ui, i)
	r := offset_rect(ui, i, at, line_of(text_lines(ui, i), at))
	if m := full_xf(ui, i, 1); m != raster.IDENTITY do r = xf_bounds(m, r)
	return r
}

// How long a smooth scroll takes, eased in and out.
@(private)
SMOOTH_SCROLL_MS :: 300

// Scrolls node `i` to `to` (clamped) as its scroll-behavior says: at once,
// or smoothly over SMOOTH_SCROLL_MS from where it is now. Returns true when
// it moves (or starts to).
@(private)
scroll_programmatic :: proc(ui: ^UI, i: u32, to: [2]f32) -> bool {
	n := &ui.nodes[i]
	target := [2]f32{clamp(to.x, 0, n.scroll_max.x), clamp(to.y, 0, n.scroll_max.y)}
	k := smooth_index(ui, i)
	if n.style.scroll_behavior == .Smooth {
		if target == (ui.smooth[k].to if k >= 0 else n.scroll) do return false
		m := Smooth_Scroll{node = handle(ui, i), from = n.scroll, to = target, start = clock_ms(ui)}
		if k >= 0 {
			ui.smooth[k] = m
		} else {
			if ui.smooth == nil do ui.smooth = make([dynamic]Smooth_Scroll, ui.allocator)
			append(&ui.smooth, m)
		}
		return true
	}
	if k >= 0 do unordered_remove(&ui.smooth, k)
	if target == n.scroll do return false
	n.scroll = target
	scroll_moved(ui, i)
	return true
}

@(private)
smooth_index :: proc(ui: ^UI, i: u32) -> int {
	for &m, k in ui.smooth do if m.node.index == i && is_valid(ui, m.node) do return k
	return -1
}

// Stops node `i`'s smooth scroll where it is (the user scrolled it).
@(private)
cancel_smooth :: proc(ui: ^UI, i: u32) {
	if k := smooth_index(ui, i); k >= 0 do unordered_remove(&ui.smooth, k)
}

// Called by `update`: moves smooth scrolls along the clock.
@(private)
smooth_scroll_tick :: proc(ui: ^UI) {
	if len(ui.smooth) == 0 do return
	now := clock_ms(ui)
	for k := len(ui.smooth) - 1; k >= 0; k -= 1 {
		m := ui.smooth[k]
		if !is_valid(ui, m.node) {
			unordered_remove(&ui.smooth, k)
			continue
		}
		n := &ui.nodes[m.node.index]
		if !clips(ui, m.node.index) {
			// It does not scroll any more (overflow: visible): nothing to move.
			unordered_remove(&ui.smooth, k)
			continue
		}
		// A row asked for in a variable list: its edge as the rows measured now put it.
		st, is_list := &ui.lists[m.node.index]
		if m.row > 0 && is_list do m.to[list_axis(ui, m.node.index)] = list_edge_scroll(ui, m.node.index, st, m.row - 1, m.edge)
		// The content may have shrunk since it started: stay within it.
		for axis in 0 ..< 2 {
			ui.smooth[k].to[axis] = clamp(m.to[axis], 0, n.scroll_max[axis])
			ui.smooth[k].from[axis] = clamp(m.from[axis], 0, n.scroll_max[axis])
		}
		m = ui.smooth[k]
		t := clamp(f32(now - m.start) / (WHEEL_SMOOTH_MS if m.wheel else SMOOTH_SCROLL_MS), 0, 1)
		e := t * t * (3 - 2 * t)
		if m.wheel do e = 1 - (1 - t) * (1 - t) * (1 - t) // a turn starts fast: it answers the wheel at once
		if next := m.from + (m.to - m.from) * e; next != n.scroll {
			n.scroll = next
			scroll_moved(ui, m.node.index)
		}
		if t >= 1 {
			if m.row > 0 && is_list && .Variable in st.options { // (its options may have changed on the way)
				st.goto_row, st.goto_edge, st.goto_into, st.goto_at = m.row, m.edge, 0, f64(n.scroll[list_axis(ui, m.node.index)])
				mark_layout(ui, m.node.index) // the rows around it settle it
			}
			unordered_remove(&ui.smooth, k)
		}
	}
}

// Clock ms until every smooth scroll has arrived.
@(private)
smooth_left_ms :: proc(ui: ^UI) -> i64 {
	now := clock_ms(ui)
	left: i64
	for &m in ui.smooth do left = max(left, m.start + (WHEEL_SMOOTH_MS if m.wheel else SMOOTH_SCROLL_MS) - now)
	return max(left, fling_left_ms(ui))
}

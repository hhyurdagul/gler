package gler

@(private)
Flex_Item :: struct {
	node:       u32,
	base:       f32,
	inner:      f32, // its content box's part of `base`: what flex-shrink weighs by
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
// span, then theirs. In an incremental layout it goes down only into the
// children that need it; `force` says a box above moved or changed, so boxes
// placed against a containing block are placed again; `stands`, that `i` is
// here for its marks alone: its box and all above it stay.
@(private)
arrange :: proc(ui: ^UI, i: u32, axis: int, force := true, stands := false) {
	// Its spans are placed once its lines and box are (layout_passes).
	if ui.nodes[i].kind == .Text && has_spans(ui, i) do append(&ui.lay_paras, i)
	if starts_frame(ui, i) {
		ui.lay_ortho = true
		if !is_ortho_root(ui, i) {
			arrange_parallel(ui, i, axis, force)
		} else if axis == 1 {
			// Its box is set; it lays out its subtree once its height is.
			layout_ortho(ui, i, true)
		}
		return
	}
	if ui.nodes[i].first_child == 0 && !is_grid(ui, i) {
		if axis == 1 do set_bit(ui, i, .Height_Definite, laid_out_definite(ui, i))
		return
	}
	s := ui.nodes[i].style
	pos, size := axis_span(ui.nodes[i].box, axis)
	b := lay_box(ui, i)
	origin := pos + edge_before(b, axis)
	avail := max(0, size - edge_along(b, axis))
	// Whether its height turned definite or not: what reads its children's
	// (a grid's repeated rows) is laid out again below.
	turned := false
	if axis == 1 {
		d := laid_out_definite(ui, i)
		turned = d != (.Height_Definite in ui.nodes[i].bits)
		set_bit(ui, i, .Height_Definite, d)
	}
	if stands && !turned && !ui.lay_all && #force_no_inline arrange_marked(ui, i, axis, origin, avail) do return
	// The children's spans as the last layout left them, to tell which
	// this one moves.
	base := len(ui.lay_spans)
	if !ui.lay_all {
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			p, z := axis_span(ui.nodes[c].box, axis)
			append(&ui.lay_spans, [2]f32{p, z})
		}
	}
	if axis == 0 {
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			cs := ui.nodes[c].style
			if !has_pct_edges(cs) || cs.display == .None do continue
			// An absolute or fixed box's percentages are of its containing
			// block's padding box, not of its parent; a grid item's of its
			// area (arrange_grid).
			cb := avail
			if out_of_flow(cs) do cb = containing_block_width(ui, c)
			else if is_grid(ui, i) do continue
			resolve_pct_edges(ui, c, cb)
		}
	}
	if ui.nodes[i].kind == .List {
		// Rows at their index along y, stretched (or aligned) across.
		if axis == 1 {
			arrange_list(ui, i, origin)
		} else {
			#force_no_inline arrange_cross(ui, i, axis, origin, avail)
		}
	} else if is_grid(ui, i) {
		#force_no_inline arrange_grid(ui, i, axis, origin, avail)
		if mirrors(ui, i, axis) do mirror_children(ui, i, origin, avail)
	} else if is_container(ui.nodes[i].kind) {
		if axis == main_axis(s) {
			#force_no_inline arrange_main(ui, i, axis, origin, avail)
		} else {
			#force_no_inline arrange_cross(ui, i, axis, origin, avail)
		}
		// direction: rtl: a row runs from the right, a column's items start there.
		if mirrors(ui, i, axis) do mirror_children(ui, i, origin, avail)
	} else {
		// A leaf's out-of-flow children (a menu item's closed submenu) that
		// are not displayed collapse as a container's do: no box, no lines
		// left from when they showed. One an app sheet shows that nothing
		// else places (not a popup, nor absolute or fixed: a closed
		// submenu with `display` set) sits at the leaf's content start at
		// its own size, as an absolute box without insets does, so its box
		// does not depend on the layouts before it (a relative offset
		// is added to it below). (A paragraph's spans are its text.)
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			cs := ui.nodes[c].style
			if is_span(ui.nodes[c].kind) do continue
			if cs.display == .None {
				hide_subtree(ui, c, axis, origin)
			} else if .Popup not_in ui.nodes[c].flags && !out_of_flow(cs) {
				mb, _ := margins(lay_box(ui, c), axis)
				fit, _ := measured_sizes(ui, c, axis)
				set_span(&ui.nodes[c].box, axis, origin + mb, fit)
			}
		}
	}
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		cs := ui.nodes[c].style
		if cs.display == .None do continue
		if .Popup in ui.nodes[c].flags {
			place_popup(ui, c, axis)
			continue
		}
		if placed_last(ui, c) do continue
		if ui.nodes[c].kind == .Tooltip && out_of_flow(cs) do continue // under a vertical root: placed below, in its frame
		if .Open in ui.nodes[c].flags && out_of_flow(cs) {
			place_dialog(ui, c, axis)
			continue
		}
		#partial switch cs.position {
		case .Absolute, .Fixed: place_positioned(ui, c, axis, origin, avail)
		case .Relative:         if !is_grid(ui, i) do offset_relative(ui, c, axis, avail) // (a grid item's: of its area, arrange_grid)
		}
	}
	if ui.lay_all {
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			if ui.nodes[c].style.display == .None || placed_last(ui, c) do continue
			if ui.nodes[c].kind == .Tooltip && out_of_flow(ui.nodes[c].style) do place_tooltip(ui, c, axis)
			arrange(ui, c, axis)
		}
		return
	}
	restyled := .Style in lay_flags(ui, i)
	k := base
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		arrange_child(ui, c, axis, ui.lay_spans[k], force, restyled || turned)
		k += 1
	}
	resize(&ui.lay_spans, base)
}

// Goes down into child `c`, placed, in an incremental layout, when it needs
// it. `was`: its span before; `reread`: what it reads of its parent changed.
@(private)
arrange_child :: proc(ui: ^UI, c: u32, axis: int, was: [2]f32, force, reread: bool) {
	p, z := axis_span(ui.nodes[c].box, axis)
	moved := p != was[0] || z != was[1]
	if moved {
		// (Its other axis is as the last layout left it, or noted.)
		old := ui.nodes[c].box
		set_span(&old, axis, was[0], was[1])
		lay_note(ui, c, old)
	}
	cs := ui.nodes[c].style
	if cs.display == .None || placed_last(ui, c) do return
	if ui.nodes[c].kind == .Tooltip && out_of_flow(cs) do place_tooltip(ui, c, axis)
	pct := has_pct_edges(cs)
	// A new width rewraps its text: its height is measured again (also
	// when percentage paddings, resolved again, may change its content
	// box).
	if axis == 0 && (z != was[1] || pct) do lay_add(ui, c, {.Width})
	f := lay_flags(ui, c)
	cforce := force || moved || f & {.Self, .Style} != {}
	again := moved || reread || pct
	if again || f != {} || (cforce && .Out_Below in ui.nodes[c].bits) do arrange(ui, c, axis, cforce, !cforce && !again)
}

// Arranges only the marked children of container `i` (origin and `avail`:
// its content box, which stays) when nothing else of it is marked and the
// others keep their places: false when they may not. Across a line of its
// own each child is placed alone; along it, and among lines or tracks, all
// stay while what the marked ones ask for does (measure_marked).
@(private)
arrange_marked :: proc(ui: ^UI, i: u32, axis: int, origin, avail: f32) -> bool {
	if !lay_only_below(ui, i) do return false
	s := ui.nodes[i].style
	alone := !is_grid(ui, i) && !wraps(s) && main_axis(s) != axis
	loud := lay_flags(ui, i) & {.Loud_X, .Loud_Y}
	if alone ? mirrors(ui, i, axis) : (is_grid(ui, i) || wraps(s)) ? loud != {} : (.Loud_X if axis == 0 else .Loud_Y) in loud do return false
	it := marked_children(ui, i)
	for c in next_marked(ui, &it) {
		cs := ui.nodes[c].style
		if cs.display == .None || out_of_flow(cs) || .Popup in ui.nodes[c].flags || .Style in lay_flags(ui, c) || has_pct_edges(cs) || (alone && aligns_baseline(cs, s)) do return false
	}
	ref := percent_basis(ui, i, axis, avail)
	it = marked_children(ui, i)
	for c in next_marked(ui, &it) {
		p, z := axis_span(ui.nodes[c].box, axis)
		if alone {
			place_cross(ui, c, s, axis, origin, avail, ref)
			if ui.nodes[c].style.position == .Relative do offset_relative(ui, c, axis, avail)
		}
		arrange_child(ui, c, axis, {p, z}, false, false)
	}
	return true
}

// Whether a style has percentage paddings or margins (resolved when its
// parent arranges it: its content box follows its parent's width).
@(private)
has_pct_edges :: #force_inline proc(s: ^Style) -> bool {
	return s.padding_pct != {} || s.margin_pct != {} || (^[8]u32)(&s.edge_calc)^ != {} // (a gap's expression is not an edge)
}

// Whether container `i`'s in-flow children along `axis` are placed left to
// right first, then mirrored (`direction: rtl`; a list's rows are not).
@(private)
mirrors :: #force_inline proc(ui: ^UI, i: u32, axis: int) -> bool {
	return axis == 0 && ui.nodes[i].style.text_dir == .Rtl && ui.nodes[i].kind != .List
}

// Mirrors node `i`'s in-flow children horizontally within its content box
// (`origin`, `avail` px wide): right-to-left placement. They were placed
// with their left and right margins swapped (mirrors).
@(private, optimization_mode = "favor_size")
mirror_children :: proc(ui: ^UI, i: u32, origin, avail: f32) {
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		n := &ui.nodes[c]
		if n.style.display == .None || out_of_flow(n.style) do continue
		n.box.x = origin + avail - (n.box.x - origin) - n.box.w
	}
}

// The main axis: flexible lengths, then justify-content.
@(private)
arrange_main :: proc(ui: ^UI, i: u32, axis: int, origin, avail: f32) {
	s := ui.nodes[i].style
	rev := is_reversed(s)
	ref := percent_basis(ui, i, axis, avail)
	items := make([dynamic]Flex_Item, context.temp_allocator)
	for c in ordered_children(ui, i) {
		cs := ui.nodes[c].style
		if cs.display == .None {
			hide_subtree(ui, c, axis, origin)
			continue
		}
		if out_of_flow(cs) do continue
		append(&items, flex_item(ui, c, axis, avail, ref, rev != mirrors(ui, i, axis)))
	}

	if !wraps(s) {
		place_main(ui, s, items[:], axis, origin, avail, ref)
	} else if axis == 0 {
		// A row breaks into lines here, by its items' hypothetical widths.
		for r in break_flex_lines(ui, items[:], main_gap(ui, s, avail), avail) do place_main(ui, s, items[r[0]:r[1]], axis, origin, avail, ref)
	} else {
		// A column's lines were broken at measure time (column_lines).
		start := 0
		for k in 1 ..= len(items) {
			if k == len(items) || ui.nodes[items[k].node].flex_line != ui.nodes[items[start].node].flex_line {
				place_main(ui, s, items[start:k], axis, origin, avail, ref)
				start = k
			}
		}
	}
}

// Item `c` of a flex container along its main `axis`, as measured: its flex
// base size, minimum and maximum, hypothetical size and margins. `avail`:
// the container's content size; percentages are of `ref` (-1: unknown).
// `rev`: the container runs from its physical main end: its items' margins
// before and after change places.
@(private)
flex_item :: proc(ui: ^UI, c: u32, axis: int, avail, ref: f32, rev: bool) -> Flex_Item {
	cs := ui.nodes[c].style
	b := lay_box(ui, c)
	edges := edge_along(b, axis)
	it := Flex_Item{node = c, grow = cs.flex_grow, shrink = cs.flex_shrink}
	it.before, it.after = margins(b, axis)
	it.auto_before, it.auto_after = margin_autos(b, axis)
	if rev {
		it.before, it.after = it.after, it.before
		it.auto_before, it.auto_after = it.auto_after, it.auto_before
	}

	loose, least := ui.nodes[c].loose_fit[axis], ui.nodes[c].content_fit[axis]
	if axis == 0 && has_pct_edges(cs) do loose, least = padded_sizes(ui, c, axis)
	explicit, has_explicit := definite_size(b, axis, ref)
	basis_k := intrinsic(cs.flex_basis)
	if basis, ok := box_size(b, cs.flex_basis, axis, ref); ok {
		it.base = basis
	} else if has_explicit && basis_k == 0 && cs.flex_basis.unit == .Auto {
		it.base = explicit
	} else if axis == 0 && (basis_k == INTRINSIC_FIT || (basis_k == 0 && intrinsic(size_prop(b, axis)) == INTRINSIC_FIT)) {
		it.base = min(loose, max(least, avail - it.before - it.after))
	} else {
		it.base = loose // auto, the other keywords, a % of an indefinite height: measured
	}
	it.base = max(it.base, edges)
	it.inner = it.base - edges
	max_v, has_max := box_size(b, max_prop(b, axis), axis, ref)
	if v, ok := min_size(b, axis, ref); ok {
		it.lo = v
	} else if overflow_along(b, axis) != .Visible {
		it.lo = 0 // a scroll container's automatic minimum (CSS)
	} else {
		it.lo = flex_minimum(ui, c, axis, least)
		if has_explicit do it.lo = min(it.lo, explicit)
		// A maximum caps the automatic minimum (percentages resolve here,
		// not at measure time).
		if has_max do it.lo = min(it.lo, max_v)
	}
	it.lo = max(it.lo, edges)
	it.hi = max(f32)
	if has_max do it.hi = max(max_v, it.lo)
	it.hyp = clamp(it.base, it.lo, it.hi)
	return it
}

// What percentage sizes of container `i`'s children along `axis` are of:
// `avail`, its content box, or -1 (they count as auto) for a height that is
// not definite, as CSS has it.
@(private)
percent_basis :: #force_inline proc(ui: ^UI, i: u32, axis: int, avail: f32) -> f32 {
	return avail if axis == 0 || .Height_Definite in ui.nodes[i].bits else -1
}

// One line of flex items along the main axis: flexible lengths, then
// justify-content, from the main start (a reversed container's is the
// writing mode's end: the line is laid out forward, then mirrored). A
// percentage gap is of `ref` (percent_basis).
@(private)
place_main :: proc(ui: ^UI, s: ^Style, items: []Flex_Item, axis: int, origin, avail, ref: f32) {
	n := len(items)
	gap := main_gap(ui, s, ref)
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
	rev := is_reversed(s)
	start, between := distribute(justify_distribution(s, axis), left, n, gap, rev)

	pos := origin + start
	for it in items {
		pos += it.before
		at := origin + avail - (pos - origin) - it.size if rev else pos
		set_span(&ui.nodes[it.node].box, axis, at, it.size)
		pos += it.size + it.after + between
	}
}

// The cross axis: align-items / align-self (a wrapping container's lines:
// flexwrap.odin).
@(private)
arrange_cross :: proc(ui: ^UI, i: u32, axis: int, origin, avail: f32) {
	s := ui.nodes[i].style
	if wraps(s) && ui.nodes[i].kind != .List {
		arrange_lines_cross(ui, i, axis, origin, avail)
		return
	}
	ref := percent_basis(ui, i, axis, avail)
	line, shared := [1]f32{avail}, [1]f32{}
	line_baselines(ui, i, axis, line[:], shared[:], ref)
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		cs := ui.nodes[c].style
		if cs.display == .None {
			hide_subtree(ui, c, axis, origin)
			continue
		}
		if !out_of_flow(cs) do place_cross(ui, c, s, axis, origin, avail, ref, shared[0])
	}
}

// The baselines flex container `i`'s baseline-aligned items share across
// its lines, `sizes` tall, into `shared`: from each line's start, -1 for a
// line none takes part in (baseline.odin). One line holds all its items;
// several, each item its flex_line's. One walk over the items, whatever
// the number of lines. (% heights are of `ref`: percent_basis.)
@(private)
line_baselines :: proc(ui: ^UI, i: u32, axis: int, sizes, shared: []f32, ref: f32) {
	for &v in shared do v = -1
	if !baseline_axis(ui, i, axis) do return
	s := ui.nodes[i].style
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		cs := ui.nodes[c].style
		if cs.display == .None || out_of_flow(cs) || !aligns_baseline(cs, s) do continue
		k := int(ui.nodes[c].flex_line) if len(sizes) > 1 else 0
		above, below := item_baseline(ui, c, cross_size(ui, c, sizes[k], ref))
		if s.wrap == .Wrap_Reverse {
			// They keep to the line's end, its cross start.
			shared[k] = min(shared[k], sizes[k] - below) if shared[k] >= 0 else sizes[k] - below
		} else {
			shared[k] = max(shared[k], above)
		}
	}
}

// Item `c` across its line (`origin`, `avail`) of a container styled `s`;
// `shared`: the line's shared baseline (line_baselines).
@(private)
place_cross :: proc(ui: ^UI, c: u32, s: ^Style, axis: int, origin, avail, ref: f32, shared: f32 = -1) {
	cs := ui.nodes[c].style
	place_aligned(ui, c, axis, origin, avail, cross_align(cs, s), ref, shared, s.wrap == .Wrap_Reverse)
}

// How a flex item styled `cs` aligns across its line in a container styled
// `s`: Start, Center, End, Stretch or Baseline. In wrap-reverse the cross
// start is the writing mode's end (a stretched item that has a size keeps
// to it: place_aligned).
@(private)
cross_align :: proc(cs, s: ^Style) -> Align {
	a := cs.align_self if cs.align_self != .Auto else s.align_items
	rev := s.wrap == .Wrap_Reverse
	#partial switch a {
	case .Flex_Start: return .End if rev else .Start
	case .Flex_End:   return .Start if rev else .End
	}
	return align_in(cs, s, 1 - main_axis(s), a)
}

// Item `c` in the span `origin`, `avail` along `axis`, aligned by `align`;
// percentage sizes are of `ref`. Items that are not stretched get their
// fit-content size (used_size). A baseline-aligned one puts its baseline
// `shared` px from the span's start (-1: none; start alignment). `rev`:
// what is stretched starts at the span's end (wrap-reverse).
@(private)
place_aligned :: proc(ui: ^UI, c: u32, axis: int, origin, avail: f32, self_align: Align, ref: f32, shared: f32 = -1, rev := false) {
	cb := lay_box(ui, c)
	b, a := margins(cb, axis)
	swap := mirrors(ui, ui.nodes[c].parent, axis)
	if swap do b, a = a, b
	room := avail - b - a
	// Auto margins take the free space (CSS): they override the alignment
	// and keep the item from stretching.
	align := self_align
	auto_b, auto_a := margin_autos(cb, axis)
	if swap do auto_b, auto_a = auto_a, auto_b
	if auto_b || auto_a do align = .Center if auto_b && auto_a else .End if auto_b else .Start

	size := used_size(ui, c, cb, axis, room, ref, align == .Stretch)

	pos: f32
	switch align {
	case .Auto, .Start, .Flex_Start, .Self_Start, .Left: pos = origin + b
	case .Stretch:                pos = origin + avail - a - size if rev else origin + b
	case .Center:                 pos = origin + b + (room - size) / 2
	case .End, .Flex_End, .Self_End, .Right: pos = origin + avail - a - size
	case .Baseline:
		pos = origin + b
		if shared >= 0 {
			above, _ := item_baseline(ui, c, size)
			pos += shared - above
		} else if rev {
			pos = origin + avail - a - size
		}
	}
	if (auto_b || auto_a) && size > room do pos = origin + b // no negative free space for auto margins
	set_span(&ui.nodes[c].box, axis, pos, size)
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
		for it in items do if !it.frozen do weight_sum += it.grow if growing else it.shrink * it.inner
		for &it in items {
			if it.frozen do continue
			w := it.grow if growing else it.shrink * it.inner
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
	was := ui.nodes[i].box
	set_span(&ui.nodes[i].box, axis, at, 0)
	if !ui.lay_all && !same_rect(was, ui.nodes[i].box) do lay_note(ui, i, was)
	if axis == 1 do ui.nodes[i].line_count = 0 // not laid out: no lines
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do hide_subtree(ui, c, axis, at)
}

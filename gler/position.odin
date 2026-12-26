package gler

import raster "raster"

// CSS positioning. `relative` shifts a box (and its subtree) by its insets
// after layout. `absolute` takes it out of the flex flow and places it in its
// containing block, the padding box of the nearest positioned or transformed
// ancestor (the window when there is none); `fixed` places it in the window,
// or in its nearest transformed ancestor (CSS). An absolute box is clipped
// and scrolled only by its containing block and the containing block's
// ancestors; a fixed box by nothing but a transformed containing block's (so
// a dropdown can leave a scroll container).
//
// Stacking (CSS 2.1 Appendix E): stacking contexts nest. A context is the
// root; a box with a z-index (all boxes here are flex or grid items, so
// position does not matter), a fixed or sticky one, and boxes with opacity below 1, a
// transform, a filter or backdrop-filter, `isolation: isolate`, a blend mode
// or `will-change` naming one of those. Positioned boxes and contexts are
// layers: each context paints its own box and flow, its negative z-index
// layers over its background,
// then its other layers by (z-index, tree order). Layers are those of its
// descendants up to the next contexts; a positioned box without a z-index
// orders its subtree's layers with its context's.

@(private)
out_of_flow :: #force_inline proc(s: ^Style) -> bool {
	return s.position == .Absolute || s.position == .Fixed
}

// The node whose padding box positions node `i` (absolute or fixed), 0 for
// the window.
@(private)
containing_block :: proc(ui: ^UI, i: u32) -> u32 {
	fixed := ui.nodes[i].style.position == .Fixed
	for a := ui.nodes[i].parent; a != 0; a = ui.nodes[a].parent {
		s := ui.nodes[a].style
		// A box laying out its subtree in a frame of its own contains it.
		if is_frame_root(ui, a) do return a
		if is_transformed(ui, s) || s.filter != 0 || s.backdrop_filter != 0 || s.will_change & WILL_CHANGE_BLOCK != 0 || (!fixed && (s.position != .Static || a == ui.root)) do return a
	}
	return 0
}

// The width of node `i`'s containing block's padding box (the window's for a
// block that has none).
@(private)
containing_block_width :: proc(ui: ^UI, i: u32) -> f32 {
	cb := containing_block(ui, i)
	if cb == 0 do return ui.size.x
	before, after := borders(lay_box(ui, cb), 0)
	return max(0, ui.nodes[cb].box.w - after - before)
}

// The next ancestor whose clipping and scrolling apply to node `i`: the
// parent for boxes in the flow, the containing block for absolute ones,
// none for fixed ones.
@(private)
clip_parent :: proc(ui: ^UI, i: u32) -> u32 {
	switch ui.nodes[i].style.position {
	case .Fixed:    return containing_block(ui, i)
	case .Absolute: return containing_block(ui, i)
	case .Static, .Relative, .Sticky:
	}
	return ui.nodes[i].parent
}

// The next box a wheel, key or bar press passes to when node `i` cannot take
// it: its clip parent; a fixed box (clipped by no scroller) hands over to
// the root, as a browser's viewport takes what the page's fixed boxes cannot.
@(private)
scroll_parent :: proc(ui: ^UI, i: u32) -> u32 {
	p := clip_parent(ui, i)
	if p == 0 && i != ui.root && ui.nodes[i].style.position == .Fixed do return ui.root
	return p
}

// Node `i` starts a stacking context. Whether it does, whether it is a layer
// and whether it is displayed at all are asked of every node by every paint
// and hit test, so they are kept as flags beside its style (`stacking_sync`)
// rather than read from a dozen of its fields each time.
@(private)
creates_context :: #force_inline proc(ui: ^UI, i: u32) -> bool {
	return .Context in ui.nodes[i].flags
}

// Node `i` paints (and hits) as a layer of its stacking context.
@(private)
is_layer :: #force_inline proc(ui: ^UI, i: u32) -> bool {
	return .Layer in ui.nodes[i].flags
}

// What node `i`'s style makes it: a stacking context, a layer, not
// displayed. A span paints in its paragraph's lines: never a context or a
// layer (its opacity applies to its own text and box).
@(private = "file")
stacking_of :: proc(ui: ^UI, i: u32) -> (flags: Node_Flags) {
	s := ui.nodes[i].style
	if is_span(ui.nodes[i].kind) {
		if s.display == .None do flags += {.Undisplayed}
		return
	}
	ctx := i == ui.root || s.has_z || s.position == .Fixed || s.position == .Sticky || s.opacity < 1 || is_transformed(ui, s) || s.filter != 0 || s.backdrop_filter != 0 || s.isolate || s.blend != .Normal || s.will_change & WILL_CHANGE_CONTEXT != 0 || s.clip_path != 0 || has_mask(ui, s)
	if ctx do flags += {.Context}
	if s.display == .None {
		flags += {.Undisplayed}
	} else if i != ui.root && (s.position != .Static || ctx) {
		flags += {.Layer}
	}
	return
}

// Sets node `i`'s stacking flags from its style: called wherever a node's
// style is stored (a new node's, `finish_style`, generated content).
@(private)
stacking_sync :: proc(ui: ^UI, i: u32) {
	flags := ui.nodes[i].flags - STACKING_FLAGS + stacking_of(ui, i)
	if flags == ui.nodes[i].flags do return
	ui.nodes[i].flags = flags
	// What some context stacks, and which children paint in a flow, may
	// have changed with it.
	stacking_changed(ui)
}

@(private = "file")
STACKING_FLAGS :: Node_Flags{.Context, .Layer, .Undisplayed}

// The layers each stacking context stacks, kept from one paint or hit test
// to the next (`scope_layers`): what a context stacks changes only with the
// tree (every change of it lays out again), a node's stacking flags
// (`stacking_sync`) or a layer's z-index, which each use compares.
@(private)
Layer_Cache :: struct {
	gen:     u64, // bumped when what any context stacks may have changed
	pruned:  u64, // the gen entries of contexts that went were last dropped at
	entries: map[u32]Layer_Entry,
}

@(private)
Layer_Entry :: struct {
	gen:    u64,
	layers: [dynamic]u32, // in paint order
	z:      [dynamic]i32, // each one's z-index when they were sorted
}

// The tree, or some node's stacking flags, changed: the layers of every
// context and the flows indexed for culling are found again.
@(private)
stacking_changed :: proc(ui: ^UI) {
	ui.layer_cache.gen += 1
	ui.rows.gen += 1
}

// Frees what paint, hit testing and the scroll and pointer state keep
// between updates.
@(private)
walk_caches_destroy :: proc(ui: ^UI) {
	delete(ui.positions.at)
	delete(ui.scroll_rest)
	for _, &e in ui.layer_cache.entries {
		delete(e.layers)
		delete(e.z)
	}
	delete(ui.layer_cache.entries)
	rows_destroy(ui)
	delete(ui.rescrolled)
	for c in ui.state_chains do delete(c)
}

// The layers context `c` stacks, in paint order (bottom first): by z-index,
// then tree order. None when it is not displayed (the root: any other is
// never asked). Valid until the next update.
@(private)
scope_layers :: proc(ui: ^UI, c: u32) -> []u32 {
	if .Undisplayed in ui.nodes[c].flags do return nil
	// A tree changed since the last layout may hold removed nodes.
	if ui.dirty & {.Layout, .Layout_Nodes} != {} do return collect_layers(ui, c, context.temp_allocator)
	lc := &ui.layer_cache
	if lc.pruned != lc.gen {
		// Contexts that went keep nothing.
		lc.pruned = lc.gen
		gone := make([dynamic]u32, context.temp_allocator)
		for k in lc.entries do if !creates_context(ui, k) || .Alive not_in ui.nodes[k].flags do append(&gone, k)
		for k in gone {
			delete(lc.entries[k].layers)
			delete(lc.entries[k].z)
			delete_key(&lc.entries, k)
		}
	}
	if lc.entries.allocator.procedure == nil do lc.entries = make(map[u32]Layer_Entry, ui.allocator)
	_, e, _, _ := map_entry(&lc.entries, c)
	fresh := e.gen == lc.gen && e.layers.allocator.procedure != nil
	if fresh {
		for l, k in e.layers {
			if ui.nodes[l].style.z_index == e.z[k] do continue
			fresh = false
			break
		}
	}
	if !fresh {
		if e.layers.allocator.procedure == nil {
			e.layers = make([dynamic]u32, ui.allocator)
			e.z = make([dynamic]i32, ui.allocator)
		}
		found := collect_layers(ui, c, context.temp_allocator)
		resize(&e.layers, len(found))
		resize(&e.z, len(found))
		copy(e.layers[:], found)
		for l, k in found do e.z[k] = ui.nodes[l].style.z_index
		e.gen = lc.gen
	}
	when CHECKED {
		want := collect_layers(ui, c, context.temp_allocator)
		ok := len(want) == len(e.layers)
		for l, k in want do ok &&= e.layers[k] == l
		assert(ok, "gler: a context's kept layers differ from what its tree stacks")
	}
	return e.layers[:]
}

// The layers context `c` stacks, found by walking its tree, sorted.
@(private = "file")
collect_layers :: proc(ui: ^UI, c: u32, allocator := context.allocator) -> []u32 {
	out := make([dynamic]u32, allocator)
	collect :: proc(ui: ^UI, i: u32, out: ^[dynamic]u32) {
		for k := ui.nodes[i].first_child; k != 0; k = ui.nodes[k].next_sibling {
			flags := ui.nodes[k].flags
			when CHECKED do assert(flags & STACKING_FLAGS == stacking_of(ui, k), "gler: a node's stacking flags do not match its style")
			if .Undisplayed in flags do continue
			if .Layer in flags do append(out, k)
			if .Context not_in flags && ui.nodes[k].first_child != 0 do collect(ui, k, out)
		}
	}
	collect(ui, c, &out)
	sort_by_ctx(out[:], ui, proc(ui: ^UI, a, b: u32) -> bool {
		za, zb := ui.nodes[a].style.z_index, ui.nodes[b].style.z_index
		if za != zb do return za < zb
		return modal_rank(ui, a) < modal_rank(ui, b)
	})
	return out[:]
}

// Where layer `l` stands among the open dialogs: 0 when it is none, else
// its place in the modal stack from 1 (the first opened). Open dialogs of
// one z-index stack in the order they opened, above the other layers of
// that z-index, so the dialog on top is the one that has focus and takes
// the pointer, whatever their order in the tree.
@(private = "file")
modal_rank :: proc(ui: ^UI, l: u32) -> int {
	if .Open not_in ui.nodes[l].flags || ui.nodes[l].kind != .Dialog do return 0
	for m, k in ui.modals do if live(ui, m.dialog) == l do return k + 1
	return 0
}

// How many of `layers` (sorted) have a negative z-index: they paint under
// their context's flow.
@(private)
negative_layers :: proc(ui: ^UI, layers: []u32) -> int {
	n := 0
	for l in layers do if ui.nodes[l].style.z_index < 0 do n += 1
	return n
}

// The clip a layer is drawn and hit within, in window coordinates: its clip
// chain's padding boxes (the bounds of transformed ones) and the window.
@(private)
layer_clip :: proc(ui: ^UI, i: u32) -> Rect {
	r := Rect{0, 0, ui.size.x, ui.size.y}
	for a := clip_parent(ui, i); a != 0; a = clip_parent(ui, a) {
		if clips(ui, a) do r = intersect(r, xf_bounds(full_xf(ui, a, 1), padding_box(ui, a)))
	}
	return r
}

// The innermost clipping ancestor in layer `i`'s clip chain that cuts a
// shape, not just a box: rounded corners (less its borders), or a transform
// that turns its padding box. 0 when every clip is an axis-aligned rect, so
// `layer_clip` is exact. The next one out is `layer_clip_shape(ui, a)` for
// the ancestor `a` this gives: as in the flow, each of them cuts by its
// shape.
@(private)
layer_clip_shape :: proc(ui: ^UI, i: u32) -> u32 {
	for a := clip_parent(ui, i); a != 0; a = clip_parent(ui, a) {
		if !clips(ui, a) do continue
		if padding_radii(ui, a) != {} || !raster.affine_axis_aligned(full_xf(ui, a, 1)) do return a
	}
	return 0
}

// Places an absolute or fixed box along `axis` in its containing block.
// Without a start or end inset it sits where its parent would align it
// (static_position). Between both insets, auto
// margins share the space its size leaves (CSS 2.1 10.3.7, 10.6.4): both
// center it, except that along the inline axis an overflowing box keeps
// to its containing block's start side.
@(private)
place_positioned :: proc(ui: ^UI, i: u32, axis: int, parent_origin, parent_avail: f32) {
	cb := containing_block(ui, i)
	cb_pos, cb_size := f32(0), ui.size[axis]
	if cb != 0 {
		// The containing block's padding box along `axis`.
		before, after := borders(lay_box(ui, cb), axis)
		pos, size := axis_span(ui.nodes[cb].box, axis)
		cb_pos, cb_size = pos + before, max(0, size - before - after)
	}
	b := lay_box(ui, i)
	inset_b, inset_a := insets(b, axis)
	start, has_start := resolve(ui, inset_b, cb_size)
	end, has_end := resolve(ui, inset_a, cb_size)
	mb, ma := margins(b, axis)

	cs := ui.nodes[cb if cb != 0 else ui.root].style
	if has_start && has_end && start + end > cb_size {
		// No room between them: the end one gives way (CSS Position 3).
		if axis == 0 && cs.text_dir == .Rtl do start = cb_size - end
		else do end = cb_size - start
	}
	// Between both insets it stretches, or keeps its own size where
	// align-self or justify-self aligns it; else it takes its fit-content size.
	between := has_start && has_end
	auto_b, auto_a := margin_autos(b, axis)
	s := ui.nodes[i].style
	align := s.justify_self if axis == 0 else s.align_self
	stretch := between && (align == .Auto || align == .Stretch)
	aligned := between && !stretch && !auto_b && !auto_a // (auto margins come first)
	room := cb_size - start - end - mb - ma if between else cb_size - mb - ma - (start if has_start else 0) - (end if has_end else 0)
	size := used_size(ui, i, b, axis, room, cb_size, stretch && stretches_between(ui, i, b, axis))

	pos: f32
	switch {
	case has_start: pos = cb_pos + start + mb
	case has_end:   pos = cb_pos + cb_size - end - ma - size
	case:           pos = static_position(ui, i, axis, parent_origin, parent_avail, size + mb + ma) + mb
	}
	if aligned {
		// (One too large keeps to the start side: CSS Position 3.)
		to := align_in(s, cs, axis, align) if size < room else .Start
		rtl := axis == 0 && cs.text_dir == .Rtl
		#partial switch to {
		case .Center:         pos += (room - size) / 2
		case .End, .Flex_End: if !rtl do pos += room - size
		case:                 if rtl do pos += room - size
		}
	} else if between {
		// Both insets and a size: the inset at the containing block's end
		// side gives way (CSS 2.1 10.3.7).
		if !auto_b && !auto_a && axis == 0 && cs.text_dir == .Rtl do pos += room - size
		if auto_b || auto_a do pos += auto_margin_shift(ui, cb, axis, room - size, auto_b, auto_a)
	}
	set_span(&ui.nodes[i].box, axis, pos, size)
}

// Where positioned box `i`, `size` px with its margins, starts along `axis`
// without an inset there: aligned in its parent's content box as if it were
// the parent's only item (CSS Flexbox 4.1; in a grid, Grid 9.2).
@(private)
static_position :: proc(ui: ^UI, i: u32, axis: int, origin, avail, size: f32) -> f32 {
	p := ui.nodes[i].parent
	if p == 0 || !is_container(ui.nodes[p].kind) do return origin
	s, ps := ui.nodes[i].style, ui.nodes[p].style
	free := avail - size
	at: f32
	if !is_grid(ui, p) && main_axis(ps) == axis {
		at, _ = distribute(justify_distribution(ps, axis), free, 1, 0, is_reversed(ps))
		if is_reversed(ps) do at = free - at
	} else {
		align := cross_align(s, ps)
		if is_grid(ui, p) {
			align = s.justify_self if axis == 0 else s.align_self
			if align == .Auto do align = ps.justify_items if axis == 0 else ps.align_items
			align = align_in(s, ps, axis, align)
		}
		#partial switch align {
		case .Center:         at = free / 2
		case .End, .Flex_End: at = free
		case .Stretch:        if ps.wrap == .Wrap_Reverse do at = free
		}
	}
	return origin + (free - at if mirrors(ui, p, axis) else at)
}

// Whether positioned box `i` stretches between both insets along `axis`
// where it has no size: an image keeps its natural size there, and a box with
// an aspect ratio takes from it the height its width gives, or the width its
// own height does.
@(private)
stretches_between :: proc(ui: ^UI, i: u32, b: Lay_Box, axis: int) -> bool {
	if ui.nodes[i].kind == .Image do return false
	if aspect_of(b) <= 0 do return true
	if axis == 0 do return size_prop(b, 1) == {}
	left, right := insets(b, 0)
	return size_prop(b, 0) == {} && (left.unit == .Auto || right.unit == .Auto)
}

// How far auto margins move a box between both insets from its start, with
// `free` px left along `axis` (place_positioned). The inline axis' start
// side is the containing block's `direction`'s (`cb` 0: the window's root).
@(private, optimization_mode = "favor_size")
auto_margin_shift :: proc(ui: ^UI, cb: u32, axis: int, free: f32, auto_b, auto_a: bool) -> f32 {
	if !auto_b do return 0 // the margin after takes it all
	if !auto_a do return free
	if free >= 0 || axis == 1 do return free / 2
	rtl := ui.nodes[cb if cb != 0 else ui.root].style.text_dir == .Rtl
	return free if rtl else 0
}

// How far `relative` shifts a box: by its start inset, or back by its end one
// (which wins in a right-to-left parent); percentages of the parent's content
// size.
@(private)
relative_shift :: proc(ui: ^UI, i: u32, axis: int, ref: f32) -> f32 {
	inset_b, inset_a := insets(lay_box(ui, i), axis)
	start, has_start := resolve(ui, inset_b, ref)
	end, has_end := resolve(ui, inset_a, ref)
	if has_end && (!has_start || mirrors(ui, ui.nodes[i].parent, axis)) do return -end
	return start if has_start else 0
}

@(private)
offset_relative :: proc(ui: ^UI, i: u32, axis: int, ref: f32) {
	d := relative_shift(ui, i, axis, ref)
	if d == 0 do return
	pos, size := axis_span(ui.nodes[i].box, axis)
	set_span(&ui.nodes[i].box, axis, pos + d, size)
}

// Anchored boxes (a dropdown's popup, a tooltip, popovers and menus) are
// placed one axis at a time against their anchor's span on it, in window px.

// Along the axis an anchored box sits on a side of its anchor (spanning
// `lo` to `hi`): after it (`after`; else before it), `gap` px away, on the
// other side instead when it does not fit and that side has more room. A
// box that `shrink`s takes at most its side's room (it scrolls its
// content); any other is moved back into the window (`win` px long).
@(private)
anchor_side :: proc(lo, hi, size, gap, win: f32, after, shrink: bool) -> (pos, length: f32) {
	room_after := win - hi - gap
	room_before := lo - gap
	prefer, other := room_after, room_before
	if !after do prefer, other = other, prefer
	a := after
	if size > prefer && other > prefer do a = !after
	room := room_after if a else room_before
	if shrink {
		s := min(size, room)
		return hi + gap if a else lo - gap - s, max(s, 0)
	}
	p := hi + gap if a else lo - gap - size
	return clamp(p, 0, max(0, win - size)), size
}

// Along the other axis: at `at` (aligned with the anchor as the box wants),
// moved to keep `margin` px from the window's sides where it fits.
@(private)
anchor_align :: proc(at, size, win, margin: f32) -> f32 {
	return clamp(at, margin, max(margin, win - size - margin))
}

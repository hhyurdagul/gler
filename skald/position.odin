package skald

import "core:slice"

// CSS positioning. `relative` shifts a box (and its subtree) by its insets
// after layout. `absolute` takes it out of the flex flow and places it in its
// containing block, the padding box of the nearest positioned or transformed
// ancestor (the window when there is none); `fixed` places it in the window,
// or in its nearest transformed ancestor (CSS). An absolute box is clipped
// and scrolled only by its containing block and the containing block's
// ancestors; a fixed box by nothing but a transformed containing block's (so
// a dropdown can leave a scroll container).
//
// Stacking (simplified from CSS): absolute and fixed boxes, and relative ones
// with a z-index, are layers. Layers paint after the normal flow in
// (z-index, tree order) order; negative z-index paints under the flow, above
// the window's background. Layers are flat: a layer inside a layer is its own
// layer, not a nested stacking context.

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
		s := &ui.nodes[a].style
		if is_transformed(s) || (!fixed && (s.position != .Static || a == ui.root)) do return a
	}
	return 0
}

// The next ancestor whose clipping and scrolling apply to node `i`: the
// parent for boxes in the flow, the containing block for absolute ones,
// none for fixed ones.
@(private)
clip_parent :: proc(ui: ^UI, i: u32) -> u32 {
	switch ui.nodes[i].style.position {
	case .Fixed:    return containing_block(ui, i)
	case .Absolute: return containing_block(ui, i)
	case .Static, .Relative:
	}
	return ui.nodes[i].parent
}

// Node `i` paints (and hits) as its own layer.
@(private)
is_layer :: proc(ui: ^UI, i: u32) -> bool {
	s := &ui.nodes[i].style
	return i != ui.root && s.display != .None && (out_of_flow(s) || (s.position == .Relative && s.has_z))
}

// Every layer, in paint order (bottom first): by z-index, then tree order.
@(private)
layer_order :: proc(ui: ^UI) -> []u32 {
	out := make([dynamic]u32, context.temp_allocator)
	collect :: proc(ui: ^UI, i: u32, out: ^[dynamic]u32) {
		if ui.nodes[i].style.display == .None do return
		if is_layer(ui, i) do append(out, i)
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do collect(ui, c, out)
	}
	collect(ui, ui.root, &out)
	z :: proc(ui: ^UI, i: u32) -> i32 {
		return ui.nodes[i].style.z_index if ui.nodes[i].style.has_z else 0
	}
	context.user_ptr = ui
	slice.stable_sort_by(out[:], proc(a, b: u32) -> bool {
		ui := (^UI)(context.user_ptr)
		return z(ui, a) < z(ui, b)
	})
	return out[:]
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

// Product of the opacity of node `i`'s ancestors (opacity applies to a whole
// subtree, layers included).
@(private)
ancestor_opacity :: proc(ui: ^UI, i: u32) -> f32 {
	o: f32 = 1
	for a := ui.nodes[i].parent; a != 0; a = ui.nodes[a].parent do o *= ui.nodes[a].style.opacity
	return o
}

// Places an absolute or fixed box along `axis` in its containing block.
// Without a start or end inset it stays at its parent's content start (an
// approximation of CSS's static position).
@(private)
place_positioned :: proc(ui: ^UI, i: u32, axis: int, parent_origin: f32) {
	s := &ui.nodes[i].style
	cb := containing_block(ui, i)
	cb_pos, cb_size := f32(0), ui.size[axis]
	if cb != 0 {
		// The containing block's padding box along `axis`.
		b := ui.nodes[cb].style.border_width
		pos, size := span(ui.nodes[cb].rect, axis)
		before := b[3] if axis == 0 else b[0]
		after := b[1] if axis == 0 else b[2]
		cb_pos, cb_size = pos + before, max(0, size - before - after)
	}
	start, has_start := resolve(s.inset[3] if axis == 0 else s.inset[0], cb_size)
	end, has_end := resolve(s.inset[1] if axis == 0 else s.inset[2], cb_size)
	mb, ma := margins(s, axis)

	size: f32
	if v, ok := box_size(s, size_prop(s, axis), axis, cb_size); ok {
		size = v
	} else if has_start && has_end {
		size = cb_size - start - end - mb - ma
	} else {
		room := cb_size - mb - ma - (start if has_start else 0) - (end if has_end else 0)
		size = min(ui.nodes[i].fit[axis], max(ui.nodes[i].content_fit[axis], room))
	}
	if v, ok := box_size(s, max_prop(s, axis), axis, cb_size); ok do size = min(size, v)
	if v, ok := box_size(s, min_prop(s, axis), axis, cb_size); ok do size = max(size, v)
	size = max(size, edge_sum(s)[axis])

	pos: f32
	switch {
	case has_start: pos = cb_pos + start + mb
	case has_end:   pos = cb_pos + cb_size - end - ma - size
	case:           pos = parent_origin + mb
	}
	set_span(&ui.nodes[i].rect, axis, pos, size)
}

// `relative`: shifts the box by its start inset (or back by its end one),
// percentages of the parent's content size.
@(private)
offset_relative :: proc(ui: ^UI, i: u32, axis: int, ref: f32) {
	s := &ui.nodes[i].style
	start, has_start := resolve(s.inset[3] if axis == 0 else s.inset[0], ref)
	end, has_end := resolve(s.inset[1] if axis == 0 else s.inset[2], ref)
	d := start if has_start else (-end if has_end else 0)
	if d == 0 do return
	pos, size := span(ui.nodes[i].rect, axis)
	set_span(&ui.nodes[i].rect, axis, pos + d, size)
}

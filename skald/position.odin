package skald

import "core:slice"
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
// position does not matter), a fixed one, and boxes with opacity below 1, a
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
		s := &ui.nodes[a].style
		// A vertical box lays out its subtree alone: it contains it.
		if is_ortho_root(ui, a) do return a
		if is_transformed(s) || s.filter.count > 0 || s.backdrop_filter.count > 0 || s.will_change & WILL_CHANGE_BLOCK != 0 || (!fixed && (s.position != .Static || a == ui.root)) do return a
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

// Node `i` starts a stacking context.
@(private)
creates_context :: proc(ui: ^UI, i: u32) -> bool {
	s := &ui.nodes[i].style
	return i == ui.root || s.has_z || s.position == .Fixed || s.opacity < 1 || is_transformed(s) || s.filter.count > 0 || s.backdrop_filter.count > 0 || s.isolate || s.blend != .Normal || s.will_change & WILL_CHANGE_CONTEXT != 0 || s.clip_path != 0 || has_mask(ui, s)
}

// Node `i` paints (and hits) as a layer of its stacking context.
@(private)
is_layer :: proc(ui: ^UI, i: u32) -> bool {
	s := &ui.nodes[i].style
	return i != ui.root && s.display != .None && (s.position != .Static || creates_context(ui, i))
}

// The layers context `c` stacks, in paint order (bottom first): by z-index,
// then tree order.
@(private)
scope_layers :: proc(ui: ^UI, c: u32) -> []u32 {
	out := make([dynamic]u32, context.temp_allocator)
	collect :: proc(ui: ^UI, i: u32, out: ^[dynamic]u32) {
		for k := ui.nodes[i].first_child; k != 0; k = ui.nodes[k].next_sibling {
			if ui.nodes[k].style.display == .None do continue
			if is_layer(ui, k) do append(out, k)
			if !creates_context(ui, k) do collect(ui, k, out)
		}
	}
	collect(ui, c, &out)
	context.user_ptr = ui
	slice.stable_sort_by(out[:], proc(a, b: u32) -> bool {
		ui := (^UI)(context.user_ptr)
		return ui.nodes[a].style.z_index < ui.nodes[b].style.z_index
	})
	return out[:]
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
// `layer_clip` is exact. As in the flow, an outer shaped clip cuts by its
// bounds only.
@(private)
layer_clip_shape :: proc(ui: ^UI, i: u32) -> u32 {
	for a := clip_parent(ui, i); a != 0; a = clip_parent(ui, a) {
		if !clips(ui, a) do continue
		if padding_radii(ui, a) != {} || !raster.affine_axis_aligned(full_xf(ui, a, 1)) do return a
	}
	return 0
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

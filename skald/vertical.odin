package skald

import "base:intrinsics"
import "core:math"

// Vertical writing modes (writing-mode, text-orientation).
//
// Layout: a box whose writing mode is vertical while its parent's is not,
// or horizontal while its parent's is vertical (an orthogonal root; the
// window root may be one), lays out its subtree on its own, in a frame of
// logical coordinates (x the inline axis, y the block axis): the usual
// passes run with it as their root (`ui.lay_frame`; `ui.vertical_inner` when
// the frame is vertical), reading its subtree's styles in its writing mode's
// axes and sides (layout_box.odin: lay_mode and the accessors after it; no
// style is changed), and the rects are then mapped into the frame it sits
// in (map_subtree), the window's or another orthogonal root's, which maps
// them on in turn. Its parent sees sizes in its own frame's axes: a pre-pass
// at the width pass lays it out at an inline size of its definite size
// along its parent's block axis, else fitting the containing block's
// definite block size, else its max-content size in a flex column, else
// fitting the window's size along its inline axis (CSS: orthogonal flows;
// Chromium's fallback), and the final pass runs at the height pass, at the
// box's final size. A vertical box's descendants share its writing mode,
// except the ones declaring `horizontal-tb`.
//
// Text: a text-bearing node in a vertical mode keeps its text geometry in
// a logical frame (input_content swaps its content box), so lines, carets,
// selections and hit testing work unchanged there; a V_Frame maps that
// frame to the window, line by line (paint remaps the rects its content
// emits; glyphs turn or stay upright in paint_line).

Writing_Mode :: enum u8 {
	Horizontal_Tb,
	Vertical_Rl, // lines top to bottom, stacked right to left
	Vertical_Lr, // lines top to bottom, stacked left to right
	Sideways_Rl, // as vertical-rl, every glyph turned clockwise
	Sideways_Lr, // lines bottom to top, stacked left to right, glyphs turned counterclockwise
}

Text_Orientation :: enum u8 {
	Mixed,    // upright for CJK and other vertical scripts, turned for the rest
	Upright,  // every glyph upright
	Sideways, // every glyph turned clockwise
}

@(private)
is_vertical :: #force_inline proc(m: Writing_Mode) -> bool {
	return m != .Horizontal_Tb
}

// Whether node `i` lays out its subtree in another writing mode's axes than
// its parent's (see above; the window's root: a vertical one).
@(private)
is_ortho_root :: proc(ui: ^UI, i: u32) -> bool {
	v := is_vertical(ui.nodes[i].style.writing_mode)
	p := ui.nodes[i].parent
	if i == ui.root || p == 0 do return v
	return v != is_vertical(ui.nodes[p].style.writing_mode)
}

// The sides a frame of mode `m` lays out by: sideways-rl lays out as
// vertical-rl (only its glyphs turn).
@(private)
frame_key :: #force_inline proc(m: Writing_Mode) -> Writing_Mode {
	return .Vertical_Rl if m == .Sideways_Rl else m
}

// Whether node `i` lays out its subtree in a frame of its own: an
// orthogonal root, or a vertical box whose sides are not its vertical
// parent's (a parallel root: vertical-lr in vertical-rl, sideways-lr...).
@(private)
is_frame_root :: proc(ui: ^UI, i: u32) -> bool {
	m := ui.nodes[i].style.writing_mode
	p := ui.nodes[i].parent
	if i == ui.root || p == 0 do return is_vertical(m)
	return frame_key(m) != frame_key(ui.nodes[p].style.writing_mode)
}

// Whether node `i`, which the layout of the frame running reaches, lays
// out its subtree in a frame of its own: a frame root whose sides are not
// the frame's (in horizontal layout, one compare for a horizontal node).
// (A popover or tooltip placed after the passes, from the window's frame,
// is no frame of its own unless it is a frame root.)
@(private)
starts_frame :: #force_inline proc(ui: ^UI, i: u32) -> bool {
	m := ui.nodes[i].style.writing_mode
	if intrinsics.expect(ui.vertical_inner == 0, true) do return m != .Horizontal_Tb && is_frame_root(ui, i)
	return frame_key(m) != frame_key(ui.nodes[ui.vertical_inner].style.writing_mode) && is_frame_root(ui, i)
}

// The frame root whose frame frame root `f` sits in, 0 for the window's.
@(private)
outer_frame :: proc(ui: ^UI, f: u32) -> u32 {
	for a := ui.nodes[f].parent; a != 0; a = ui.nodes[a].parent do if is_frame_root(ui, a) do return a
	return 0
}

// Makes layout read styles in the frame of frame root `f` (0: the
// window's); returns the frame it read them in, for restore_frame.
@(private)
set_frame :: proc(ui: ^UI, f: u32) -> (was: [2]u32) {
	was = {ui.lay_frame, ui.vertical_inner}
	ui.lay_frame = f
	ui.vertical_inner = f if f != 0 && is_vertical(ui.nodes[f].style.writing_mode) else 0
	return
}

@(private)
restore_frame :: #force_inline proc(ui: ^UI, was: [2]u32) {
	ui.lay_frame, ui.vertical_inner = was[0], was[1]
}

// For each logical side (top = block-start, right = inline-end, bottom =
// block-end, left = inline-start), the physical side it is.
@(private)
logical_sides :: proc(m: Writing_Mode) -> [4]int {
	a := &axis_sides_of[m]
	return {int(a[1][0]), int(a[0][1]), int(a[1][1]), int(a[0][0])}
}

// For each writing mode and logical axis (0 inline, 1 block), the physical
// sides it starts and ends at: the logical block-start, inline-end,
// block-end and inline-start sides are [1][0], [0][1], [1][1] and [0][0].
@(private)
AXIS_SIDES :: [Writing_Mode][2][2]u8 {
	.Horizontal_Tb = {{3, 1}, {0, 2}},
	.Vertical_Rl   = {{0, 2}, {1, 3}},
	.Sideways_Rl   = {{0, 2}, {1, 3}},
	.Vertical_Lr   = {{0, 2}, {3, 1}},
	.Sideways_Lr   = {{2, 0}, {3, 1}},
}

// AXIS_SIDES to index by a mode that is known at run time.
@(private, rodata)
axis_sides_of := AXIS_SIDES

// Permutes physical sides `a` to the logical ones `sides` gives, or back.
@(private)
permute_sides :: proc(a: ^[4]$T, sides: [4]int, to_logical: bool) {
	src := a^
	for j in 0 ..< 4 {
		if to_logical {
			a[j] = src[sides[j]]
		} else {
			a[sides[j]] = src[j]
		}
	}
}

// A logical rect of mode `m` (relative to the orthogonal root's logical
// origin) in physical coordinates, the root's border box being `p`.
@(private)
to_physical :: proc(r: Rect, p: Rect, m: Writing_Mode) -> Rect {
	switch m {
	case .Horizontal_Tb:             return {p.x + r.x, p.y + r.y, r.w, r.h}
	case .Vertical_Rl, .Sideways_Rl: return {p.x + p.w - (r.y + r.h), p.y + r.x, r.h, r.w}
	case .Vertical_Lr:               return {p.x + r.y, p.y + r.x, r.h, r.w}
	case .Sideways_Lr:               return {p.x + r.y, p.y + p.h - (r.x + r.w), r.h, r.w}
	}
	return r
}

// The logical rect of mode `m` that to_physical maps to physical rect `q`,
// both from the corner of a box `size` (physical px) large.
@(private)
to_logical :: proc(q: Rect, size: [2]f32, m: Writing_Mode) -> Rect {
	switch m {
	case .Horizontal_Tb:             return q
	case .Vertical_Rl, .Sideways_Rl: return {q.y, size.x - (q.x + q.w), q.h, q.w}
	case .Vertical_Lr:               return {q.y, q.x, q.h, q.w}
	case .Sideways_Lr:               return {size.y - (q.y + q.h), q.x, q.h, q.w}
	}
	return q
}

// A rect orthogonal root laid out in its frame (mode `m`) in the frame
// it sits in (mode `outer`; the window's is horizontal), where the root's
// border box is `p`: physical, then that frame's logical axes.
@(private)
to_outer :: proc(r, p: Rect, m, outer: Writing_Mode) -> Rect {
	if outer == .Horizontal_Tb do return to_physical(r, p, m)
	// Orthogonal: the box is p.h px wide and p.w px tall.
	size := [2]f32{p.h, p.w}
	l := to_logical(to_physical(r, {0, 0, size.x, size.y}, m), size, outer)
	return {p.x + l.x, p.y + l.y, l.w, l.h}
}

// Maps frame root `r`'s subtree, laid out in its frame (mode `m`), into
// the frame it sits in (to_outer); text sizes turn with the axes when the
// frames are orthogonal (those of nodes not displayed, not laid out, stay).
@(private)
map_subtree :: proc(ui: ^UI, i: u32, p: Rect, m, outer: Writing_Mode, root: bool, shown := true) {
	n := &ui.nodes[i]
	if !root do n.rect = to_outer(n.rect, p, m, outer)
	laid := shown && n.style.display != .None && is_vertical(m) != is_vertical(outer)
	if laid do n.text_size = {n.text_size.y, n.text_size.x}
	for c := n.first_child; c != 0; c = ui.nodes[c].next_sibling do map_subtree(ui, c, p, m, outer, false, shown && n.style.display != .None)
}

// The width pass's (axis 0) and the height pass's (axis 1) bottom-up size
// of orthogonal root `r` (see layout.odin: measure): along its parent's
// inline axis, its contribution to its parent's size (layout_ortho).
@(private)
measure_ortho :: proc(ui: ^UI, r: u32, axis: int) -> f32 {
	if axis == 1 do return ui.nodes[r].fit[1] // from the width pass
	return layout_ortho(ui, r, false)
}

// Along `axis`, measures parallel root `r` (a vertical box whose sides are
// not its parent's: see is_frame_root) in its own frame: its axes are its
// parent's, so its sizes are too.
@(private)
measure_parallel :: proc(ui: ^UI, r: u32, axis: int) -> f32 {
	was := set_frame(ui, r)
	size := measure(ui, r, axis)
	restore_frame(ui, was)
	return size
}

// Along `axis`, places parallel root `r`'s subtree in its own frame, from
// its border box's corner; once its box is whole (the height pass), maps
// the subtree into the frame it sits in.
@(private)
arrange_parallel :: proc(ui: ^UI, r: u32, axis: int, force: bool) {
	p := ui.nodes[r].rect
	outer := lay_mode(ui, r)
	was := set_frame(ui, r)
	ui.nodes[r].rect = {0, 0, p.w, p.h}
	arrange(ui, r, axis, force)
	restore_frame(ui, was)
	ui.nodes[r].rect = p
	if axis == 1 do map_subtree(ui, r, p, ui.nodes[r].style.writing_mode, outer, true)
}

// What the runs of a whole layout (layout_tree) learn of an orthogonal
// root for the next: the inline size it fitted and its own block size was
// laid out at, the block size its pre-pass took as definite, and its box
// as the run left it.
@(private)
Ortho_Record :: struct {
	fit, used, block_used: f32,
	inline, block:         f32,
	inline_min:            f32,  // its min-content inline size (its automatic minimum in a flex column: flex_minimum)
	known:                 bool, // inline and block are a run's
	main_block:            bool, // its block axis is its parent's flex main axis (flexed, it is definite)
}

@(private)
ORTHO_RUNS :: 3

// The automatic minimum of item `c` along its container's main `axis`, from
// its content (`content_fit`): an orthogonal root's along its inline axis
// is its min-content inline size.
@(private)
flex_minimum :: #force_inline proc(ui: ^UI, c: u32, axis: int, content_fit: f32) -> f32 {
	if axis == 0 || ui.lay_records == nil || len(ui.lay_records^) == 0 || !starts_frame(ui, c) || !is_ortho_root(ui, c) do return content_fit
	rec := ui.lay_records^[c]
	return rec.inline_min
}

@(private)
same_size :: #force_inline proc(a, b: f32) -> bool {
	return abs(a - b) < 0.01
}

// The window's size in the axes layout works in: swapped while the window's
// root lays its subtree out in logical coordinates (`:root { writing-mode:
// vertical-rl }`), where an overlay centers or clamps against it.
@(private)
layout_window :: proc(ui: ^UI) -> [2]f32 {
	return ui.size.yx if ui.vertical_inner == ui.root else ui.size
}

// The size of node `i`'s containing block (its parent's content box; an
// absolute or fixed box's containing block's padding box, the window's
// for none) along `axis` of the frame layout reads it in, when known
// before layout (see definite_along).
@(private, optimization_mode = "favor_size")
cb_along :: proc(ui: ^UI, i: u32, axis: int) -> (f32, bool) {
	if out_of_flow(&ui.nodes[i].style) {
		cb := containing_block(ui, i)
		if cb == 0 do return ui.size[axis], true
		size, ok := definite_along(ui, cb, axis)
		before, after := borders(lay_box(ui, cb), axis)
		return max(0, size - before - after), ok
	}
	p := ui.nodes[i].parent
	if p == 0 do return ui.size[axis], true
	size, ok := definite_along(ui, p, axis)
	return max(0, size - edge_along(lay_box(ui, p), axis)), ok
}

// Node `i`'s border-box size along `axis` of the frame layout reads it in,
// when known before layout (CSS: definite): the window's for the root; the
// box it is laid out at for the root of a frame in its final pass, before
// it what the frame it sits in knows of it along the other axis; its size
// in px, or in % of a definite containing block; stretched across a flex
// line of definite size (a row's along the block axis, a column's along
// the inline axis), or between both insets; within its min- and max-size.
@(private, optimization_mode = "favor_size")
definite_along :: proc(ui: ^UI, i: u32, axis: int) -> (size: f32, ok: bool) {
	if i == ui.lay_frame {
		// A parallel root's axes are the frame's it sits in.
		other := axis
		if is_ortho_root(ui, i) {
			if .Frame_Final in ui.nodes[i].bits {
				_, size = axis_span(ui.nodes[i].rect, axis)
				return size, true
			}
			// Flexed along its parent's main axis by the run before.
			if axis == 1 && ui.lay_records != nil {
				if rec, has := ui.lay_records^[i]; has && rec.known && rec.main_block do return rec.block, true
			}
			other = 1 - axis
		}
		was := set_frame(ui, outer_frame(ui, i))
		size, ok = definite_along(ui, i, other)
		restore_frame(ui, was)
		return
	}
	if i == ui.root do return ui.size[axis], true
	s := &ui.nodes[i].style
	cb, has_cb := cb_along(ui, i, axis)
	ref: f32 = cb if has_cb else -1
	b := lay_box(ui, i)
	size, ok = definite_size(b, axis, ref)
	if !ok && has_cb {
		mb, ma := margins(b, axis)
		if out_of_flow(s) {
			inset_b, inset_a := insets(b, axis)
			before, has_before := resolve(ui, inset_b, cb)
			after, has_after := resolve(ui, inset_a, cb)
			if has_before && has_after do size, ok = cb - before - after - mb - ma, true
		} else if p := ui.nodes[i].parent; p != 0 && is_container(ui.nodes[p].kind) && !is_grid(ui, p) && ui.nodes[p].kind != .List {
			ps := &ui.nodes[p].style
			if main_axis(ps) == 1 - axis && !wraps(ps) && stretches(ui, i, b, axis) do size, ok = cb - mb - ma, true
		}
	}
	if !ok do return
	return clamp_size(b, axis, ref, size), true
}

// The inline space orthogonal root `r` is laid out in to size it, before
// its parent sets its box (CSS orthogonal flows), read in the frame it sits
// in (where its inline axis is the block axis): its definite size there;
// else (`avail`) its containing block's definite size, less its margins
// and insets there (it takes its fit-content size in that room, within its
// min- and max-size: the percentages of `ref`); else the fallback (CSS
// Writing Modes 4 §7.3.1, as Chromium): the window's size along its inline
// axis, capped by its parent's px max-size there (floored by its px
// min-size). `room` is `avail` but for a flex column's item: its
// max-content size (its flex base size; the line shrinks it). Its margins are their px parts here: measure left their
// percentages out, as of every box it sizes (its parent resolves them
// later), so the size does not hang on the layout before.
@(private)
inline_space :: proc(ui: ^UI, r: u32) -> (room, avail, size, ref: f32, definite: bool) {
	s := &ui.nodes[r].style
	size, definite = definite_along(ui, r, 1)
	cb, has_cb := cb_along(ui, r, 1)
	ref = cb if has_cb else -1
	p := ui.nodes[r].parent
	column := flexes_along(ui, r, 1)
	if !has_cb {
		cb = ui.size.y if is_vertical(s.writing_mode) else ui.size.x
		if p != 0 {
			pb := lay_box(ui, p)
			cap := max(f32)
			if v, ok := box_size(pb, max_prop(pb, 1), 1, -1); ok do cap = v
			if v, ok := box_size(pb, min_prop(pb, 1), 1, -1); ok && cap < max(f32) do cap = max(cap, v)
			if cap < max(f32) do cb = min(cb, max(0, cap - edge_along(pb, 1)))
		}
	}
	b := lay_box(ui, r)
	mb, ma := margins(b, 1)
	avail = cb - mb - ma
	if out_of_flow(s) {
		inset_b, inset_a := insets(b, 1)
		if before, ok := resolve(ui, inset_b, cb); ok do avail -= before
		if after, ok := resolve(ui, inset_a, cb); ok do avail -= after
	}
	room = max(f32) if column else avail
	return
}

// Lays out orthogonal root `r`'s subtree in its frame: with `final`, at its
// border box (set by its parent) and mapped into the frame it sits in;
// otherwise, for its sizes only, at the inline size it fits in the room
// inline_space gives (or that its parent gave it in the run before, when
// that was another: layout_tree), for its own block size, and, when that
// is another, at the one it fits in the available space, for the block
// size it contributes to its parent's size along its parent's inline axis
// (CSS: an intrinsic contribution lays it out in the available space), which
// it returns.
@(private)
layout_ortho :: proc(ui: ^UI, r: u32, final: bool) -> (contribution: f32) {
	p := ui.nodes[r].rect
	m := ui.nodes[r].style.writing_mode
	outer := lay_mode(ui, r)
	rec: Ortho_Record
	if ui.lay_records != nil do rec = ui.lay_records^[r]
	room, avail, size, ref: f32
	definite: bool
	least: f32 // its content's block size where the contribution was taken
	natural: f32 // the inline size its content asks its parent for
	if !final {
		room, avail, size, ref, definite = inline_space(ui, r)
		rec.block_used = rec.block if rec.known && rec.main_block else -1
	}
	// Its own paddings and margins as its parent resolved them (percentages
	// of the parent's inline size): measure resets the percentages.
	edges := ui.nodes[r].edges
	frames := ui.lay_frames
	was := set_frame(ui, r)
	ui.lay_frames += 1
	if final {
		// Its block size is definite in its frame (definite_along).
		ui.nodes[r].bits += {.Frame_Final}
		ui.nodes[r].rect = {0, 0, p.h, p.w}
	}
	measure(ui, r, 0)
	n := &ui.nodes[r]
	inline := p.h
	block := p.w
	if final {
		n.edges = edges
	} else {
		b := lay_box(ui, r)
		inline = clamp_size(b, 0, ref, size if definite else fit_content(ui, r, 0, room))
		own := inline
		// Its parent sized it otherwise in the run before.
		if rec.known && !same_size(rec.inline, rec.fit) do own = rec.inline
		rec.fit, rec.used = inline, own
		at := clamp_size(b, 0, ref, size if definite else fit_content(ui, r, 0, avail))
		// Stretched, it takes its parent's size, but adds its content's to it.
		natural = inline
		if definite && size_prop(b, 0).unit == .Auto do natural = clamp_size(b, 0, ref, fit_content(ui, r, 0, avail))
		if !same_size(at, own) {
			ui.nodes[r].rect = {0, 0, at, p.w}
			arrange(ui, r, 0)
			contribution = measure(ui, r, 1)
			least = ui.nodes[r].content_fit[1]
		}
		ui.nodes[r].rect = {0, 0, own, p.w}
		arrange(ui, r, 0)
		block = measure(ui, r, 1)
		if same_size(at, own) do contribution, least = block, ui.nodes[r].content_fit[1]
	}
	if final {
		ui.nodes[r].rect = {0, 0, inline, p.w}
		arrange(ui, r, 0)
		measure(ui, r, 1)
		ui.nodes[r].rect.h = p.w
		arrange(ui, r, 1)
		ui.nodes[r].bits -= {.Frame_Final}
	}
	restore_frame(ui, was)
	n = &ui.nodes[r]
	if final {
		map_subtree(ui, r, p, m, outer, true)
		if ui.lay_records != nil {
			// Laid out at another inline size than its own block size was,
			// or, flexed along its block axis to another size than its
			// pre-pass took, with frames inside: the next run does better.
			pr := ui.nodes[r].parent
			rec.main_block = pr != 0 && !out_of_flow(&ui.nodes[r].style) && is_container(ui.nodes[pr].kind) && !is_grid(ui, pr) && ui.nodes[pr].kind != .List && main_axis(&ui.nodes[pr].style) == 0
			if !same_size(rec.used, p.h) || (rec.main_block && ui.lay_frames > frames + 1 && !same_size(rec.block_used, p.w)) do ui.lay_redo = true
			rec.inline, rec.block, rec.known = p.h, p.w, true
		}
	} else {
		// Its minimum along both axes is its size as its parent's content
		// (CSS: a block size has no other min-content size, nor has its
		// parent's block size); as a flex column's item it shrinks to its
		// min-content inline size (flex_minimum).
		rec.inline_min = n.content_fit[0]
		n.fit = {block, natural}
		n.loose_fit = n.fit
		n.content_fit = {least, natural}
		if n.style.flex_basis.unit != .Auto {
			if flexes_along(ui, r, 0) {
				contribution = ortho_basis(ui, r, 0, contribution, least)
			} else if flexes_along(ui, r, 1) {
				ortho_basis(ui, r, 1, natural, rec.inline_min)
			}
		}
	}
	if ui.lay_records != nil do ui.lay_records^[r] = rec
	ui.nodes[r].rect = p
	return
}

// Whether orthogonal root `r`'s block size, laid out, is definite as CSS has
// it: one of its own, stretched or between insets; flexed, it is.
@(private)
ortho_definite :: proc(ui: ^UI, r: u32) -> (ok: bool) {
	p := ui.nodes[r].parent
	final := .Frame_Final in ui.nodes[r].bits
	ui.nodes[r].bits -= {.Frame_Final}
	was := set_frame(ui, outer_frame(ui, r))
	ok = flexes_along(ui, r, 0) || is_grid(ui, p) || ui.nodes[p].kind == .List
	if !ok do _, ok = definite_along(ui, r, 0)
	restore_frame(ui, was)
	if final do ui.nodes[r].bits += {.Frame_Final}
	return
}

// Orthogonal root `r`'s flex-basis along its container's main `axis`
// stands in for its `size` there, as measure_box has it for the other
// items (`least`: its automatic minimum). Returns the size it gives.
@(private = "file")
ortho_basis :: proc(ui: ^UI, r: u32, axis: int, size, least: f32) -> f32 {
	size := size
	s := &ui.nodes[r].style
	b := lay_box(ui, r)
	v, ok := box_size(b, s.flex_basis, axis, -1)
	if !ok && axis == 0 do return size
	// (A % of a height not known counts as 0 here, as Chromium has it.)
	base := max(v, edge_along(b, axis))
	if axis == 1 {
		size = base
	} else {
		if s.flex_grow == 0 do size = min(size, base)
		if s.flex_shrink == 0 do size = max(size, base)
	}
	if min_prop(b, axis).unit == .Auto && overflow_along(b, axis) == .Visible {
		lo := least
		if own, has := definite_size(b, axis, -1); has do lo = min(lo, own)
		size = max(size, lo)
	}
	ui.nodes[r].loose_fit[axis] = size
	size = clamp_size(b, axis, -1, size)
	ui.nodes[r].fit[axis] = size
	return size
}

// --- Text in a vertical frame ---

// Whether node `i` shows its text vertically (a text-bearing node in a
// vertical writing mode).
@(private)
vertical_text :: proc(ui: ^UI, i: u32) -> bool {
	if !is_vertical(ui.nodes[i].style.writing_mode) do return false
	#partial switch ui.nodes[i].kind {
	case .Text, .Button, .Option, .Tab, .Tooltip, .Checkbox, .Toggle, .Radio, .Input, .Textarea, .Dropdown:
		return true
	}
	return false
}

// The text size of node `i` in its text frame (logical for vertical text;
// Node.text_size is physical).
@(private)
frame_text_size :: proc(ui: ^UI, i: u32) -> [2]f32 {
	t := ui.nodes[i].text_size
	return {t.y, t.x} if vertical_text(ui, i) else t
}

// Maps a vertical text node's logical frame to the window: `c` is its
// physical content box, the logical frame's content box is {c.x, c.y, c.h,
// c.w}; lines start at `band0` (logical y) every `lh`. `shift` moves what
// paint_line places by a window offset (physical px; a text shadow's).
@(private)
V_Frame :: struct {
	mode:   Writing_Mode,
	orient: Text_Orientation,
	c:      Rect,
	band0:  f32,
	lh:     f32,
	scale:  f32, // physical px per logical px (paint)
	shift:  [2]f32,
}

@(private)
frame_of :: proc(ui: ^UI, i: u32, scale: f32) -> (f: V_Frame, ok: bool) {
	if !vertical_text(ui, i) do return
	s := &ui.nodes[i].style
	r := ui.nodes[i].rect
	f.mode, f.orient, f.scale = s.writing_mode, s.text_orientation, scale
	b, p := &s.border_width, &ui.nodes[i].edges[PADDING]
	f.c = {
		r.x + b[3] + p[3],
		r.y + b[0] + p[0],
		r.w - b[1] - b[3] - p[1] - p[3],
		r.h - b[0] - b[2] - p[0] - p[2],
	}
	lines, lh := text_lines(ui, i)
	f.band0, f.lh = lines[0].y, max(lh, 1)
	// An input's line is centered in its content box (paint_input).
	if ui.nodes[i].kind == .Input do f.band0 = f.c.y + (f.c.w - lh) / 2
	return f, true
}

// A logical frame point (logical px) in the window.
@(private)
vmap :: proc(f: ^V_Frame, lx, ly: f32) -> [2]f32 {
	c := f.c
	u, b := lx - c.x, ly - c.y
	switch f.mode {
	case .Horizontal_Tb:             return {lx, ly}
	case .Vertical_Rl, .Sideways_Rl: return {c.x + c.w - b, c.y + u}
	case .Vertical_Lr:
		// Lines stack from the left, each with its over side on the right.
		k := math.floor((ly - f.band0) / f.lh)
		t := ly - (f.band0 + k * f.lh)
		return {c.x + (f.band0 - c.y) + (k + 1) * f.lh - t, c.y + u}
	case .Sideways_Lr:               return {c.x + b, c.y + c.h - u}
	}
	return {lx, ly}
}

// A logical frame rect (within one line) in the window.
@(private)
vmap_rect :: proc(f: ^V_Frame, r: Rect) -> Rect {
	if f.mode == .Vertical_Lr {
		// Its line from its middle, then flipped within that line.
		k := math.floor((r.y + r.h / 2 - f.band0) / f.lh)
		top := f.band0 + k * f.lh
		col := f.c.x + (f.band0 - f.c.y) + k * f.lh
		return {col + f.lh - (r.y - top) - r.h, f.c.y + (r.x - f.c.x), r.h, r.w}
	}
	a, b := vmap(f, r.x, r.y), vmap(f, r.x + r.w, r.y + r.h)
	return {min(a.x, b.x), min(a.y, b.y), abs(b.x - a.x), abs(b.y - a.y)}
}

// The logical frame point at window point `p` (hit testing).
@(private)
vunmap :: proc(f: ^V_Frame, p: [2]f32) -> [2]f32 {
	c := f.c
	switch f.mode {
	case .Horizontal_Tb:             return p
	case .Vertical_Rl, .Sideways_Rl: return {c.x + (p.y - c.y), c.y + (c.x + c.w - p.x)}
	case .Vertical_Lr:
		d := p.x - (c.x + (f.band0 - c.y))
		k := math.floor(d / f.lh)
		return {c.x + (p.y - c.y), f.band0 + k * f.lh + ((k + 1) * f.lh - d)}
	case .Sideways_Lr:               return {c.x + (c.y + c.h - p.y), c.y + (p.x - c.x)}
	}
	return p
}

// The logical frame rect vmap_rect maps to window rect `w`.
@(private)
vunmap_rect :: proc(f: ^V_Frame, w: Rect) -> Rect {
	if f.mode == .Vertical_Lr {
		// Its line from its middle, as vmap_rect.
		col := f.c.x + (f.band0 - f.c.y)
		k := math.floor((w.x + w.w / 2 - col) / f.lh)
		top := f.band0 + k * f.lh
		return {f.c.x + (w.y - f.c.y), top + f.lh - w.w - (w.x - col - k * f.lh), w.h, w.w}
	}
	a, b := vunmap(f, {w.x, w.y}), vunmap(f, {w.x + w.w, w.y + w.h})
	return {min(a.x, b.x), min(a.y, b.y), abs(b.x - a.x), abs(b.y - a.y)}
}

// Moves the draw commands content emitted in frame `f` (physical px, to
// be mapped by remap_cmds) so that they land `d` (physical px) further in
// the window: a text shadow's offset is the window's, and in vertical-lr a
// logical offset would flip lines in the wrong band.
@(private)
vshift_cmds :: proc(f: ^V_Frame, cmds: []Draw_Cmd, d: [2]f32) {
	s := f.scale
	for &cmd in cmds {
		#partial switch &c in cmd {
		case Draw_Rect:
			w := vmap_rect(f, {c.rect.x / s, c.rect.y / s, c.rect.w / s, c.rect.h / s})
			r := vunmap_rect(f, {w.x + d.x / s, w.y + d.y / s, w.w, w.h})
			c.rect = {r.x * s, r.y * s, r.w * s, r.h * s}
		case Draw_Polygon:
			for &e in c.edges {
				a := vunmap(f, vmap(f, e[0] / s, e[1] / s) + d / s) * s
				b := vunmap(f, vmap(f, e[2] / s, e[3] / s) + d / s) * s
				e = {a.x, a.y, b.x, b.y}
			}
		}
	}
}

// The arrow key that moves a caret in mode `m`'s logical frame the way
// `key` points on screen: up and down along a line (by character), left
// and right across lines (vertical-rl: left goes to the next line).
@(private)
logical_arrow :: proc(m: Writing_Mode, key: Key) -> Key {
	lines_rightward := m == .Vertical_Lr || m == .Sideways_Lr
	#partial switch key {
	case .Up:    return .Right if m == .Sideways_Lr else .Left // sideways-lr runs upward
	case .Down:  return .Left if m == .Sideways_Lr else .Right
	case .Left:  return .Up if lines_rightward else .Down
	case .Right: return .Down if lines_rightward else .Up
	}
	return key
}

// A clip rect (physical px) in the logical frame content paints in, in the
// window; unchanged outside vertical text.
@(private)
vclip :: proc(ui: ^UI, r: Rect) -> Rect {
	f := ui.vframe
	if f == nil do return r
	s := f.scale
	m := vmap_rect(f, {r.x / s, r.y / s, r.w / s, r.h / s})
	return {m.x * s, m.y * s, m.w * s, m.h * s}
}

// Window rects of the draw commands a vertical text node's content emitted
// in its logical frame (physical px): rects and polygons (glyphs, images and
// clips are placed in the window already).
@(private)
remap_cmds :: proc(f: ^V_Frame, cmds: []Draw_Cmd) {
	s := f.scale
	for &cmd in cmds {
		#partial switch &d in cmd {
		case Draw_Rect:
			r := vmap_rect(f, {d.rect.x / s, d.rect.y / s, d.rect.w / s, d.rect.h / s})
			d.rect = {r.x * s, r.y * s, r.w * s, r.h * s}
			// Each logical side's border on the window side it maps to (a
			// line's over side is the right one but in sideways-lr).
			sides := logical_sides(.Sideways_Lr if f.mode == .Sideways_Lr else .Vertical_Rl)
			permute_sides(&d.border, sides, false)
			permute_sides(&d.border_colors, sides, false)
			permute_sides(&d.border_styles, sides, false)
			// And each corner on the one it turns to (its radii swap x and y).
			src := d.radii
			turn := 3 if f.mode == .Sideways_Lr else 1
			for k in 0 ..< 4 do d.radii[(k + turn) % 4] = {src[k].y, src[k].x}
		case Draw_Polygon:
			for &e in d.edges {
				a, b := vmap(f, e[0] / s, e[1] / s), vmap(f, e[2] / s, e[3] / s)
				e = {a.x * s, a.y * s, b.x * s, b.y * s}
			}
		}
	}
}

// How a glyph of `cp` shows in frame `f`: 0 upright, 1 turned clockwise,
// 3 turned counterclockwise.
@(private)
glyph_turn :: proc(f: ^V_Frame, cp: rune) -> u8 {
	switch f.mode {
	case .Horizontal_Tb: return 0
	case .Sideways_Rl:   return 1
	case .Sideways_Lr:   return 3
	case .Vertical_Rl, .Vertical_Lr:
	}
	switch f.orient {
	case .Upright:  return 0
	case .Sideways: return 1
	case .Mixed:
	}
	return 0 if upright_rune(cp) else 1
}

// Characters that stand upright in vertical text (text-orientation: mixed):
// those of Unicode Vertical_Orientation U, Tu and Tr (CJK, kana, Hangul,
// Yi, fullwidth forms, CJK symbols and punctuation, emoji and other pictographs),
// approximated by block.
@(private)
upright_rune :: proc(cp: rune) -> bool {
	switch cp {
	case 0x00A7, 0x00A9, 0x00AE, 0x00B1, 0x00BC ..= 0x00BE, 0x00D7, 0x00F7: return true
	case 0x1100 ..= 0x11FF: return true // Hangul Jamo
	case 0x2100 ..= 0x214F: return true // letterlike symbols
	case 0x2160 ..= 0x218F: return true // number forms
	case 0x2460 ..= 0x24FF: return true // enclosed alphanumerics
	case 0x25A0 ..= 0x27BF: return true // shapes, symbols, dingbats
	case 0x2B50 ..= 0x2B59: return true
	case 0x2E80 ..= 0x2FFF: return true // CJK radicals, Kangxi, description characters
	case 0x3000 ..= 0x9FFF: return true // CJK symbols, kana, Bopomofo, Hangul compatibility, CJK ideographs
	case 0xA000 ..= 0xA4CF: return true // Yi
	case 0xA960 ..= 0xA97F, 0xAC00 ..= 0xD7FF: return true // Hangul
	case 0xE000 ..= 0xFAFF: return true // private use, CJK compatibility ideographs
	case 0xFE10 ..= 0xFE1F, 0xFE30 ..= 0xFE6F: return true // vertical, compatibility and small forms
	case 0xFF01 ..= 0xFF60, 0xFFE0 ..= 0xFFE7: return true // fullwidth forms
	case 0xFF61 ..= 0xFFDC: return true // halfwidth kana, Hangul
	case 0x1F000 ..= 0x1FAFF: return true // emoji, game symbols, pictographs
	case 0x20000 ..= 0x3FFFD: return true // CJK extensions
	}
	return false
}

// Glyph `g`'s vertical advance in font units: 'vmtx' when the face has it
// (a variable face's at its instance: moved by its 'VVAR' delta, else, for
// TrueType outlines, by gvar's vertical phantom points), else its ascent
// plus descent (as browsers synthesize: each rounded to whole px at
// `px_per_unit`, when given).
@(private)
vertical_advance :: proc(face: ^Font_Face, g: u16, px_per_unit: f32 = 0) -> f32 {
	start := face.start
	vhea, has_vhea := sfnt_table(face.data, start, "vhea")
	vmtx, has_vmtx := sfnt_table(face.data, start, "vmtx")
	if has_vhea && has_vmtx && len(vhea) >= 36 {
		n, _ := sfnt_u16(vhea, 34)
		if n > 0 {
			k := min(int(g), n - 1)
			if adv, ok := sfnt_u16(vmtx, 4 * k); ok {
				switch {
				case face.coords == nil:     return f32(adv)
				case face.vvar != nil:       return f32(adv) + advance_var_delta(face.vvar, int(g), face.coords)
				case face.kind == .Variable: return f32(adv) + gvar_v_advance_delta(&face.gvar, int(g), face.coords)
				}
				return f32(adv)
			}
		}
	}
	if px_per_unit > 0 do return (math.round(face.ascent * px_per_unit) + math.round(-face.descent * px_per_unit)) / px_per_unit
	return face.ascent - face.descent
}

// Where an upright glyph's baseline sits below the top of its vertical
// advance, as a fraction of it: the OS/2 typographic ascent over ascent
// plus descent (an ideographic em box's 0.88), else the hhea ones'.
@(private)
upright_baseline :: proc(face: ^Font_Face) -> f32 {
	if os2, ok := sfnt_table(face.data, face.start, "OS/2"); ok && len(os2) >= 72 {
		a, _ := sfnt_i16(os2, 68)
		d, _ := sfnt_i16(os2, 70)
		asc, desc := f32(a), f32(d)
		if asc - desc > 0 do return asc / (asc - desc)
	}
	return face.ascent / max(face.ascent - face.descent, 1)
}

// A glyph's horizontal advance in px at font units scale `k` (at a variable
// face's instance).
@(private)
glyph_h_advance :: proc(face: ^Font_Face, g: u16, k: f32) -> f32 {
	return face_h_advance(face, int(g)) * k
}

// Glyph mask `g` turned a quarter turn (`turn` 1: clockwise, 3:
// counterclockwise) about its pen position.
@(private)
turn_glyph :: proc(g: Glyph, turn: u8, allocator := context.allocator) -> Glyph {
	out := Glyph{w = g.h, h = g.w}
	if g.w <= 0 || g.h <= 0 do return out
	out.alpha = make([]u8, len(g.alpha), allocator)
	w, h := int(g.w), int(g.h)
	if turn == 1 {
		out.x0, out.y0 = -(g.y0 + g.h), g.x0
		for j in 0 ..< h do for i in 0 ..< w do out.alpha[i * h + (h - 1 - j)] = g.alpha[j * w + i]
	} else {
		out.x0, out.y0 = g.y0, -(g.x0 + g.w)
		for j in 0 ..< h do for i in 0 ..< w do out.alpha[(w - 1 - i) * h + j] = g.alpha[j * w + i]
	}
	return out
}

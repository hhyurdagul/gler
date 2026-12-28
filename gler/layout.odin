package gler

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:math"

// Flexbox and grid, one axis at a time: widths first (bottom-up preferred
// and minimum content widths, then top-down flex in rows and alignment in
// columns), then text wraps at its final width, then heights the same way.
// Flexbox splits cleanly by axis: a container flexes its main axis and
// aligns its cross axis. Sizes are border-box unless box-sizing:
// content-box; percentages resolve against the parent's content box
// (paddings and margins: its width). The automatic minimum size of an item
// is its minimum content size: the longest word of wrapping text, all of
// text that does not wrap.

// Layout runs for what changed. Changes mark the nodes they touch for the
// next layout (`mark_layout`): a node's text, content or children (`.Self`),
// its style where layout reads it (`.Style`), and up to the root, its
// ancestors (`.Below`). The passes then run from the root as a whole layout
// does, but measure only marked nodes and the children of restyled ones (a
// child reads its parent's direction and height): any other node keeps the
// sizes the last layout gave it. Arrange places every child of a node it
// arranges, and goes down into a child only when it is marked, the child's
// box moved or resized, its percentage edges follow its parent, or a box
// above moved while boxes placed against a containing block are below it.
// A box the width pass resized (`.Width`) is measured again for its height;
// a text whose width, text and style stand keeps its lines. So a change
// that leaves a box's size alone stops at that box: a keystroke in a field
// lays out the field, a new label in a fixed-width card the card. A container
// that is marked only for what is below it goes over its marked children
// alone while they ask for the same sizes (measure_marked). Under
// CHECKED every such layout is compared with a whole one (layout_check).
// Layouts are whole when asked (`.Layout`: stylesheets, fonts, an image),
// for generated content, and while the tree holds boxes laying out their
// subtrees alone in another writing mode's axes (they size against their
// ancestors' sizes).

@(private)
Lay_Flag :: enum u8 {
	Self,  // its text, content or children changed
	Style, // its style changed what layout reads: its children are measured again too
	Below, // a descendant is marked
	Width, // the width pass gave it another width: its height is measured again
	Ink,   // a style moved how far it (or a child) paints (ink_moved)
	// Of a container measured by its marked children alone (measure_marked):
	Loud_X, // the size one asks for along x changed: the others' places may
	Loud_Y, // ...along y
	Measured, // (a child) measured just now: its container's own measuring takes that
}

@(private)
Lay_Flags :: bit_set[Lay_Flag; u8]

// Node `i`'s marks for the layout to come, or running.
@(private)
lay_flags :: #force_inline proc(ui: ^UI, i: u32) -> Lay_Flags {
	return ui.nodes[i].lay if ui.nodes[i].lay_epoch == ui.lay_epoch else {}
}

// The most marked, and moved, nodes a layout notes: past them the passes
// after arrange go over the whole tree.
@(private)
LAY_NOTED_MAX :: 2048

// A box whose width follows from a height through its aspect ratio, and the
// height it was taken from (-1: none known).
@(private)
Ratio_Note :: struct {
	node:   Node,
	height: f32,
}

// A box layout moved or resized, and where it was.
@(private)
Lay_Moved :: struct {
	node: u32,
	was:  Rect,
}

// Notes that node `i`'s box leaves `was`, the first time in this layout.
@(private)
lay_note :: proc(ui: ^UI, i: u32, was: Rect) {
	if .Moved in ui.nodes[i].bits || len(ui.lay_moved) > LAY_NOTED_MAX do return
	ui.nodes[i].bits += {.Moved}
	append(&ui.lay_moved, Lay_Moved{i, was})
}

// Whether two rects are the same to the bit.
@(private)
same_rect :: #force_inline proc(a, b: Rect) -> bool {
	return transmute([4]u32)a == transmute([4]u32)b
}

// Adds `flags` to node `i`'s marks, and `.Below` to its ancestors'.
@(private)
lay_add :: proc(ui: ^UI, i: u32, flags: Lay_Flags) {
	lay_set(ui, i, flags)
	for a := ui.nodes[i].parent; a != 0 && (.Below not_in lay_flags(ui, a)); a = ui.nodes[a].parent do lay_set(ui, a, {.Below})
}

// Adds `flags` to node `i`'s marks alone.
@(private)
lay_set :: #force_inline proc(ui: ^UI, i: u32, flags: Lay_Flags) {
	if ui.nodes[i].lay_epoch != ui.lay_epoch {
		ui.nodes[i].lay_epoch = ui.lay_epoch
		ui.nodes[i].lay = flags
		if len(ui.lay_marked) <= LAY_NOTED_MAX do append(&ui.lay_marked, i)
	} else {
		ui.nodes[i].lay += flags
	}
}

// Node `i` lays out differently (`.Self`: its text, content or children;
// `.Style`: its style): the next update lays out what that can change. A
// span's text and style are its paragraph's content: the paragraph is laid
// out again (the span's own marks have its ink computed again).
@(private)
mark_layout :: proc(ui: ^UI, i: u32, flags := Lay_Flags{.Self}) {
	if p := ui.nodes[i].parent; p != 0 && is_span(ui.nodes[i].kind) {
		lay_set(ui, i, flags)
		lay_add(ui, p, {.Self})
	} else {
		lay_add(ui, i, flags)
	}
	ui.dirty += {.Layout_Nodes}
}

// Marks node `i`'s whole subtree: it is displayed again, and what changed
// in it while it was not displayed was never laid out.
@(private)
mark_layout_subtree :: proc(ui: ^UI, i: u32) {
	mark_layout(ui, i)
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do mark_layout_subtree(ui, c)
}

// Whether node `i` is measured again along `axis` in an incremental layout.
@(private)
lay_measures :: #force_inline proc(ui: ^UI, i: u32, axis: int) -> bool {
	f := lay_flags(ui, i)
	if f & {.Self, .Style, .Below} != {} || (axis == 1 && .Width in f) do return true
	p := ui.nodes[i].parent
	return p != 0 && .Style in lay_flags(ui, p)
}

// The update's layout: whole when asked (`.Layout`), for generated content,
// while vertical boxes are laid out, or when nothing is marked (a popup or
// tooltip placed from scroll offsets, relayout); else what the marks reach.
@(private)
layout_update :: proc(ui: ^UI) {
	whole := .Layout in ui.dirty || ui.style_moved_layout || ui.lay_ortho || lay_flags(ui, ui.root) == {}
	ui.dirty -= {.Layout, .Layout_Nodes}
	ui.style_moved_layout = false
	if whole {
		layout_tree(ui)
		return
	}
	layout_boxes(ui)
	if ui.lay_ortho || !ratio_heights_laid(ui, nil) {
		// It met a vertical box (one just displayed): those lay out whole.
		// So do boxes whose width follows from a flexed height.
		layout_tree(ui)
		return
	}
	layout_scrolls(ui)
	// (A popup or tooltip placed from scroll offsets the scroll pass then
	// clamped is placed again by a whole layout: relayout.)
	when CHECKED do if !overlays_stale(ui, 0) do layout_check(ui)
}

// Lays out every node: again, up to ORTHO_RUNS times, while orthogonal
// roots were laid out at other sizes than their parents gave them (the run
// before tells the next: layout_ortho), or a box with a ratio got another
// height than its width was taken from (ratio_heights_laid). (Lines are cleared once: what reads
// a node's lines before a run wraps it again reads the run before's.)
@(private)
layout_tree :: proc(ui: ^UI) {
	records: map[u32]Ortho_Record
	records.allocator = ui.allocator
	ui.lay_records = &records
	heights: map[u32]f32
	heights.allocator = ui.allocator
	ui.lay_ratio_heights = &heights
	clear(&ui.lines)
	clear(&ui.line_boxes)
	for _ in 0 ..< ORTHO_RUNS {
		ui.lay_all = true
		ui.lay_ortho = false
		ui.lay_redo = false
		layout_boxes(ui)
		if ratio_heights_laid(ui, &heights) && !ui.lay_redo do break
	}
	layout_scrolls(ui)
	ui.lay_records = nil
	ui.lay_ratio_heights = nil
	delete(records)
	delete(heights)
	ui.lay_all = false
	ui.lines_kept = len(ui.lines)
}

// Sizes and places every box (or what the marks reach), as if nothing were
// scrolled.
@(private)
layout_boxes :: proc(ui: ^UI) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	r := ui.root
	if !ui.lay_all && !same_rect(ui.nodes[r].box, {0, 0, ui.size.x, ui.size.y}) do lay_note(ui, r, ui.nodes[r].box)
	if !ui.lay_all {
		for n in ui.lay_regrids do if is_valid(ui, n) do lay_add(ui, n.index, {.Width})
		for r in ui.lay_ratios do if is_valid(ui, r.node) do lay_add(ui, r.node.index, {.Self})
	}
	clear(&ui.lay_regrids)
	clear(&ui.lay_ratios)
	if ui.nodes[r].style.display != .None {
		force := ui.lay_all || lay_flags(ui, r) & {.Self, .Style} != {}
		measure(ui, r, 0)
		ui.nodes[r].box.x, ui.nodes[r].box.w = 0, ui.size.x
		if has_pct_edges(ui.nodes[r].style) do resolve_pct_edges(ui, r, ui.size.x)
		arrange(ui, r, 0, force)
		measure(ui, r, 1) // text wraps at the widths just arranged
		ui.nodes[r].box.y, ui.nodes[r].box.h = 0, ui.size.y
		arrange(ui, r, 1, force)
		place_paras(ui)
		place_overlays(ui) // against anchors arranged by now
	} else {
		// Nothing shows, open popovers and dialogs included.
		for axis in 0 ..< 2 do hide_subtree(ui, r, axis, 0)
		ui.nodes[r].box = {0, 0, ui.size.x, ui.size.y}
	}
}

// Ends a layout, once its boxes stand: clamps the scroll offsets to what there
// is to scroll, moves what they move and computes the ink. (Not after each
// run: a run before the last can have shorter content, and would clamp an
// offset for good.)
@(private)
layout_scrolls :: proc(ui: ^UI) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	r := ui.root
	// A node becoming a layer, or no longer one, leaves or joins its
	// parent's ink.
	if len(ui.ink_nodes) <= INK_NODES_MAX do for i in ui.ink_nodes {
		lay_set(ui, i, {.Ink})
		if p := ui.nodes[i].parent; p != 0 do lay_set(ui, p, {.Ink})
	}
	if ui.lay_all || ui.lay_ortho || ui.scroll_whole || max(len(ui.lay_marked), len(ui.lay_moved)) > min(LAY_NOTED_MAX, len(ui.nodes) / 4 + 64) || len(ui.ink_nodes) > INK_NODES_MAX || !scroll_noted(ui) {
		scroll_pass(ui)
		ink_pass(ui, r)
	} else {
		ink_noted(ui)
	}
	ui.scroll_whole = false
	for m in ui.lay_moved do ui.nodes[m.node].bits -= {.Moved}
	clear(&ui.lay_moved)
	clear(&ui.lay_marked)
	// The store stays within an eighth (and 1024 lines) of what the nodes
	// hold: compacting copies the held lines, at most once per eighth
	// appended.
	if !ui.lay_all && len(ui.lines) > ui.lines_kept + ui.lines_kept / 8 + 1024 do lines_compact(ui)
	ui.lay_epoch += 1
}

// Places the spans of the paragraphs arranged since it last ran: where
// their lines, laid out by now, put them.
@(private)
place_paras :: proc(ui: ^UI) {
	for p in ui.lay_paras do place_spans(ui, p)
	clear(&ui.lay_paras)
}

// Drops the lines no node holds any more (texts wrapped again since, nodes
// removed): incremental layouts append the lines they wrap.
@(private)
lines_compact :: proc(ui: ^UI) {
	live := 0
	for k in 1 ..< len(ui.nodes) do if .Alive in ui.nodes[k].flags do live += int(ui.nodes[k].line_count)
	kept := make([dynamic]Line, 0, live, ui.allocator)
	boxes := make([dynamic]Line_Box, ui.allocator)
	for k in 1 ..< len(ui.nodes) {
		n := int(ui.nodes[k].line_count)
		if n == 0 || .Alive not_in ui.nodes[k].flags do continue
		first, its_boxes := int(ui.nodes[k].line_first), node_line_boxes(ui, u32(k))
		ui.nodes[k].line_first = u32(len(kept))
		// A node no layout reached since a whole one cleared the lines (not
		// displayed) holds none.
		if first + n > len(ui.lines) {
			ui.nodes[k].line_count = 0
			continue
		}
		append(&kept, ..ui.lines[first:first + n])
		ui.nodes[k].box_first = u32(len(boxes)) if its_boxes != nil else NO_BOXES
		append(&boxes, ..its_boxes)
	}
	delete(ui.lines)
	delete(ui.line_boxes)
	ui.lines, ui.line_boxes = kept, boxes
	ui.lines_kept = len(kept)
}

// An incremental layout must leave what a whole one gives: lays out the
// whole tree again and compares every node's layout with what the
// incremental one left, bit for bit (an overflow to NaN is still the same).
@(private)
layout_check :: proc(ui: ^UI) {
	Kept :: struct {
		rect, box, ink:                                     Rect,
		fit, loose_fit, content_fit, text_size, scroll, scroll_max, scrolled: [2]f32,
		padding, margin:                                    [4]f32,
		grid_area:                                          [2][2]i32,
		grid_tracks, grid_repeats:                          [2]i32,
		grid_before:                                        [2]int,
		text_faces:                                         [MAX_FONT_LIST - 1]u16,
		wrap_width:                                         f32,
		line_count:                                         u32,
		flex_line:                                          u32,
		bits:                                               Node_Bits, // Clamped, Out_Below, Height_Definite
		extent:                                             Scroll_Extent,
	}
	snap :: proc(ui: ^UI, k: int) -> Kept {
		n := &ui.nodes[k]
		x := node_ext(ui, u32(k))
		return {
			n.rect, n.box, n.ink, n.fit, n.loose_fit, n.content_fit, n.text_size, n.scroll, n.scroll_max, n.scrolled,
			n.edges[PADDING], n.edges[MARGIN], n.grid_area, x.grid_tracks, x.grid_repeats, x.grid_before, n.text_faces,
			n.wrap_width, n.line_count, n.flex_line, n.bits & {.Clamped, .Out_Below, .Height_Definite}, ui.extents[u32(k)] if clips(ui, u32(k)) && !hidden(ui, u32(k)) else {},
		}
	}
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	count := len(ui.nodes)
	kept := make([]Kept, count, context.temp_allocator)
	first := make([]int, count, context.temp_allocator)
	lines := make([dynamic]Line, context.temp_allocator)
	first_box := make([]int, count, context.temp_allocator) // (-1: none)
	boxes := make([dynamic]Line_Box, context.temp_allocator)
	// A node no layout reached since a whole one cleared the lines (not
	// displayed) holds a stale range: its lines are not compared.
	held :: proc(ui: ^UI, k: int) -> bool {
		return int(ui.nodes[k].line_first) + int(ui.nodes[k].line_count) <= len(ui.lines)
	}
	for k in 1 ..< count {
		if .Alive not_in ui.nodes[k].flags do continue
		kept[k] = snap(ui, k)
		first[k] = len(lines)
		if held(ui, k) do append(&lines, ..node_lines(ui, u32(k)))
		else do first[k] = -1
		its := node_line_boxes(ui, u32(k))
		first_box[k] = len(boxes) if its != nil else -1
		append(&boxes, ..its)
	}
	layout_tree(ui)
	// Sizes first, then boxes, then texts, then ink: the first difference
	// found tends to be the cause rather than what follows from it.
	for round in 0 ..< 4 do for k in 1 ..< count {
		if .Alive not_in ui.nodes[k].flags do continue
		a, b := kept[k], snap(ui, k)
		field, was, now: string
		check :: proc(field, was, now: ^string, name: string, x, y: $T) {
			x, y := x, y
			if field^ == "" && runtime.memory_compare(&x, &y, size_of(T)) != 0 {
				field^, was^, now^ = name, fmt.tprint(x), fmt.tprint(y)
			}
		}
		switch round {
		case 0:
			check(&field, &was, &now, "fit", a.fit, b.fit)
			check(&field, &was, &now, "content_fit", a.content_fit, b.content_fit)
			check(&field, &was, &now, "loose_fit", a.loose_fit, b.loose_fit)
			check(&field, &was, &now, "padding", a.padding, b.padding)
			check(&field, &was, &now, "margin", a.margin, b.margin)
			check(&field, &was, &now, "grid_area", a.grid_area, b.grid_area)
			check(&field, &was, &now, "grid_tracks", a.grid_tracks, b.grid_tracks)
			check(&field, &was, &now, "grid_before", a.grid_before, b.grid_before)
			check(&field, &was, &now, "grid_repeats", a.grid_repeats, b.grid_repeats)
			check(&field, &was, &now, "height_definite", .Height_Definite in a.bits, .Height_Definite in b.bits)
			check(&field, &was, &now, "flex_line", a.flex_line, b.flex_line)
			check(&field, &was, &now, "out_below", .Out_Below in a.bits, .Out_Below in b.bits)
		case 1:
			check(&field, &was, &now, "box", a.box, b.box)
			check(&field, &was, &now, "rect", a.rect, b.rect)
			check(&field, &was, &now, "extent", a.extent, b.extent)
			check(&field, &was, &now, "scroll", a.scroll, b.scroll)
			check(&field, &was, &now, "scroll_max", a.scroll_max, b.scroll_max)
			check(&field, &was, &now, "scrolled", a.scrolled, b.scrolled)
		case 2:
			check(&field, &was, &now, "wrap_width", a.wrap_width, b.wrap_width)
			check(&field, &was, &now, "line_count", a.line_count, b.line_count)
			check(&field, &was, &now, "text_size", a.text_size, b.text_size)
			check(&field, &was, &now, "text_faces", a.text_faces, b.text_faces)
			check(&field, &was, &now, "clamped", .Clamped in a.bits, .Clamped in b.bits)
			if field == "" && first[k] >= 0 && held(ui, k) {
				for l, j in node_lines(ui, u32(k)) {
					if l != lines[first[k] + j] {
						field, was, now = fmt.tprintf("line %d", j), fmt.tprint(lines[first[k] + j]), fmt.tprint(l)
						break
					}
				}
				if has_runs(ui, u32(k)) && first_box[k] >= 0 do for b, j in node_line_boxes(ui, u32(k)) do if field == "" && b != boxes[first_box[k] + j] {
					field, was, now = fmt.tprintf("line box %d", j), fmt.tprint(boxes[first_box[k] + j]), fmt.tprint(b)
				}
			}
		case 3:
			check(&field, &was, &now, "ink", a.ink, b.ink)
		}
		if field != "" do fmt.panicf("gler: an incremental layout left %s's %s other than a whole layout gives: %s, whole: %s", node_key(ui, u32(k)), field, was, now)
	}
}

@(private)
is_container :: #force_inline proc(k: Kind) -> bool {
	return k == .Root || k == .Col || k == .Row || k == .Radio_Group || k == .Tabs || k == .Tab_List || k == .Tab_Panel || k == .Dialog || k == .List || k == .Popover || k == .Menu
}

// Whether item `i` stretches along `axis` across its line or area:
// align-self (else its container's align-items) stretch, no auto margin on
// that axis, and an auto size (no intrinsic size keyword).
@(private)
stretches :: #force_inline proc(ui: ^UI, i: u32, b: Lay_Box, axis: int) -> bool {
	s, ps := b.s, ui.nodes[ui.nodes[i].parent].style
	align := s.align_self if s.align_self != .Auto else ps.align_items
	before, after := margin_autos(b, axis)
	return align == .Stretch && !before && !after && size_prop(b, axis) == {}
}

// Content distribution (justify-content, align-content) of `free` space
// over `n` items, lines or tracks `gap` apart: where the first starts and
// how far each is from the next. Stretch starts at the start (its caller
// grows what it stretches). `rev`: they run from the writing mode's end
// (a reversed flex direction, wrap-reverse): start and end swap there, and
// space-around and space-evenly that lack the space keep to its start.
@(private)
distribute :: proc(d: Align_Content, free: f32, n: int, gap: f32, rev := false) -> (start, between: f32) {
	between = gap
	switch d {
	case .Stretch, .Flex_Start:
	case .Start:
		start = free if rev else 0
	case .Center:
		start = free / 2
	case .End:
		start = 0 if rev else free
	case .Flex_End:
		start = free
	case .Space_Between:
		if n > 1 && free > 0 do between += free / f32(n - 1)
	case .Space_Around:
		if free > 0 && n > 0 {
			start = free / f32(n) / 2
			between += free / f32(n)
		} else if rev {
			start = free
		}
	case .Space_Evenly:
		if free > 0 {
			start = free / f32(n + 1)
			between += free / f32(n + 1)
		} else if rev {
			start = free
		}
	}
	return
}

// justify-content as a content distribution (normal and stretch start, as
// in a flex container; a grid stretches its auto tracks apart:
// stretches_tracks), along `axis` of a container styled `s`.
@(private)
justify_distribution :: proc(s: ^Style, axis: int) -> Align_Content {
	switch s.justify {
	case .Left, .Right:                  return .End if side_is_end(s, axis, s.justify == .Right) else .Start
	case .Normal, .Stretch, .Flex_Start: return .Flex_Start
	case .Flex_End:                      return .Flex_End
	case .Start:                         return .Start
	case .End:                           return .End
	case .Center:                        return .Center
	case .Space_Between:                 return .Space_Between
	case .Space_Around:                  return .Space_Around
	case .Space_Evenly:                  return .Space_Evenly
	}
	return .Start
}

// Whether the right side (else the left) is the end of `axis` in a container
// styled `s`. Along an axis that does not run left and right both are its
// start (CSS Align).
@(private)
side_is_end :: proc(s: ^Style, axis: int, right: bool) -> bool {
	return axis == 0 && !is_vertical(s.writing_mode) && right == (s.text_dir == .Ltr)
}

// Alignment `a` of an item styled `cs` along `axis` of its container, styled
// `s`, with the sides `left`, `right`, `self-start` and `self-end` name as
// Start or End.
@(private)
align_in :: proc(cs, s: ^Style, axis: int, a: Align) -> Align {
	#partial switch a {
	case .Left, .Right: return .End if side_is_end(s, axis, a == .Right) else .Start
	case .Self_Start, .Self_End:
		against := axis == 0 && cs.text_dir != s.text_dir
		return .Start if (a == .Self_Start) != against else .End
	}
	return a
}

// Node `i`'s paddings and margins as measure wants them: percentages left
// out (its parent's arrange resolves them).
@(private)
lay_reset_edges :: #force_inline proc(ui: ^UI, i: u32) {
	s := ui.nodes[i].style
	if has_pct_edges(s) do ui.nodes[i].edges = {s.padding, s.margin}
}

// Node `i`'s percentage paddings and margins (it has some: has_pct_edges),
// of its containing block's width `cb` (CSS: on every side). Intrinsic sizes
// leave them out: measure resets them.
@(private)
resolve_pct_edges :: proc(ui: ^UI, i: u32, cb: f32) {
	s := ui.nodes[i].style
	e := &ui.nodes[i].edges
	for k in 0 ..< 4 {
		e[PADDING][k] = clamp_length(s.padding[k] + s.padding_pct[k] * cb / 100) if s.edge_calc[k] == 0 else calc_px(ui, {f32(s.edge_calc[k]), .Calc}, cb)
		e[MARGIN][k] = clamp_length(s.margin[k] + s.margin_pct[k] * cb / 100) if s.edge_calc[4 + k] == 0 else calc_px(ui, {f32(s.edge_calc[4 + k]), .Calc}, cb)
	}
}

// A container's in-flow order: by `order`, then tree order (one array;
// sorted only when some child has an order).
@(private)
ordered_children :: proc(ui: ^UI, i: u32) -> []u32 {
	n := 0
	reorder := false
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		n += 1
		reorder ||= ui.nodes[c].style.order != 0
	}
	out := make([]u32, n, context.temp_allocator)
	k := 0
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		out[k] = c
		k += 1
	}
	if reorder {
		context.user_ptr = ui
		sort_by(out, proc(a, b: u32) -> bool {
			ui := (^UI)(context.user_ptr)
			return ui.nodes[a].style.order < ui.nodes[b].style.order
		})
	}
	return out
}

// The gap between items or tracks along `axis` (column-gap along x,
// row-gap along y) in px: a percentage of `ref`, the content box's size
// along it; with -1 (an intrinsic size) a percentage is 0, as in CSS.
@(private)
gap_along :: #force_inline proc(ui: ^UI, s: ^Style, axis: int, ref: f32) -> f32 {
	g := s.gap[1 - axis]
	if g >= 0 {
		if c := s.edge_calc[9 - axis]; c != 0 do return calc_px(ui, {f32(c), .Calc}, max(ref, 0)) // a calc() resolves its percentage as 0 when indefinite
		return g
	}
	return clamp_length(-g * ref / 100) if ref >= 0 else 0
}

@(private)
main_gap :: proc(ui: ^UI, s: ^Style, ref: f32) -> f32 {
	return gap_along(ui, s, main_axis(s), ref)
}

@(private)
main_axis :: #force_inline proc(s: ^Style) -> int {
	return int(s.direction) & 1
}

// Whether a flex container's items run from its main end (row-reverse,
// column-reverse).
@(private)
is_reversed :: #force_inline proc(s: ^Style) -> bool {
	return s.direction >= .Row_Reverse
}

@(private)
axis_span :: proc(r: Rect, axis: int) -> (pos, size: f32) {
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
resolve :: proc(ui: ^UI, l: Length, ref: f32) -> (f32, bool) {
	switch l.unit {
	case .Px:
		return l.value, true
	case .Percent:
		if ref >= 0 do return clamp_length(l.value * ref / 100), true
	case .Calc:
		if ref >= 0 do return calc_px(ui, l, ref), true
	case .Auto, .Em, .Rem, .Vw, .Vh, .Vmin, .Vmax, .Cqw, .Cqh, .Cqi, .Cqb, .Cqmin, .Cqmax: // relative units are px after styling
	}
	return 0, false
}

// Bottom-up along `axis`: the preferred border-box size (`fit`) and the
// size below which the content would overflow (`content_fit`). They differ
// for wrapping text (its longest word) and around scroll containers (whose
// content scrolls, so they add only their edges to the minimum). In an
// incremental layout a node nothing reached keeps the last layout's sizes.
// What reads most boxes, a container's items and the node's own box, is
// built for layout outside vertical boxes and for any (lay_box_in).
@(private)
measure :: proc(ui: ^UI, i: u32, axis: int) -> f32 {
	if axis == 0 do lay_reset_edges(ui, i)
	if !ui.lay_all {
		if .Measured in lay_flags(ui, i) {
			ui.nodes[i].lay -= {.Measured}
			return ui.nodes[i].fit[axis]
		}
		if !lay_measures(ui, i, axis) {
			// (Its percentage edges, just reset, are resolved again.)
			if axis == 0 && has_pct_edges(ui.nodes[i].style) do lay_add(ui, i, {.Width})
			return ui.nodes[i].fit[axis]
		}
	}
	if axis == 1 && i != ui.lay_overlay && placed_last(ui, i) && !is_vertical(ui.nodes[i].style.writing_mode) do return ui.nodes[i].fit[1] // once it has its width (place_overlay)
	if starts_frame(ui, i) {
		ui.lay_ortho = true
		return measure_ortho(ui, i, axis) if is_ortho_root(ui, i) else measure_parallel(ui, i, axis)
	}
	if !ui.lay_all && measure_marked(ui, i, axis) do return ui.nodes[i].fit[axis]
	s := ui.nodes[i].style
	content, min_content: f32
	if is_grid(ui, i) {
		content, min_content = measure_grid(ui, i, axis)
	} else if is_container(ui.nodes[i].kind) {
		widest: f32 // the largest item's minimum along the main axis
		if intrinsics.expect(ui.vertical_inner == 0, true) {
			content, min_content, widest = measure_items(ui, i, axis, true)
		} else {
			content, min_content, widest = measure_items(ui, i, axis, false)
		}
		if wraps(s) && ui.nodes[i].kind != .List {
			if axis == main_axis(s) {
				min_content = widest // each item may take a line of its own
				if axis == 1 do content, min_content = column_length(ui, i)
				content = max(content, min_content)
			} else if axis == 1 {
				content, min_content = measure_lines_cross(ui, i, 1) // a row's lines, broken in the width pass
			} else {
				content, min_content = column_lines(ui, i)
			}
		}
		// A virtual list is as tall as all its rows, built or not.
		if ui.nodes[i].kind == .List && axis == 1 {
			content = list_content_length(ui, i)
			min_content = content
		}
	} else {
		// (Out of line: inlined, the text wrapping it reaches shared its
		// registers with measure's, and a long document's relayout ran some
		// percent slower.)
		content, min_content = #force_no_inline measure_leaf(ui, i, axis)
		// A leaf's children are out of the flow (a dropdown's popup); a
		// paragraph's spans are part of its text.
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			if ui.nodes[c].style.display != .None && !is_span(ui.nodes[c].kind) do measure(ui, c, axis)
		}
	}
	size: f32
	if intrinsics.expect(ui.vertical_inner == 0, true) {
		size = measure_box(ui, i, axis, content, min_content, true)
	} else {
		size = measure_box(ui, i, axis, content, min_content, false)
	}
	ui.nodes[i].fit[axis] = size
	if axis == 0 {
		// Whether boxes below are placed against something outside it (an
		// incremental arrange goes down to them when a box above moves).
		out := false
		for c := ui.nodes[i].first_child; c != 0 && !out; c = ui.nodes[c].next_sibling {
			cs := ui.nodes[c].style
			out = cs.display != .None && (out_of_flow(cs) || is_sticky(ui, c) || .Popup in ui.nodes[c].flags || .Out_Below in ui.nodes[c].bits)
		}
		set_bit(ui, i, .Out_Below, out)
	}
	return size
}

// Whether only what is in container `i` is marked, not itself: what it asks
// for and how it places its children then follow from the marked ones.
@(private)
lay_only_below :: proc(ui: ^UI, i: u32) -> bool {
	kind := ui.nodes[i].kind
	if lay_flags(ui, i) & {.Self, .Style, .Width} != {} || !is_container(kind) || kind == .List do return false
	p := ui.nodes[i].parent
	s := ui.nodes[i].style
	// (Wrapping columns and rows repeated to fill a height read heights in
	// the width pass, and widths in the height pass.)
	return p != 0 && .Style not_in lay_flags(ui, p) && !(is_grid(ui, i) ? has_auto_repeat(ui, s, 1) : wraps(s) && main_axis(s) == 1)
}

// Goes over the marked children of a node: off the notes while
// they are few (one entry per mark, at most twice the same), else off its
// children.
@(private)
Marked_Children :: struct {
	of:    u32,
	notes: int, // how many notes to look at, -1: its children
	at:    u32,
}

@(private)
marked_children :: proc(ui: ^UI, i: u32) -> Marked_Children {
	n := len(ui.lay_marked)
	return {of = i, notes = n if n <= 32 else -1}
}

@(private)
next_marked :: proc(ui: ^UI, it: ^Marked_Children) -> (u32, bool) {
	for int(it.at) < it.notes {
		c := ui.lay_marked[it.at]
		it.at += 1
		if ui.nodes[c].parent == it.of && lay_flags(ui, c) != {} do return c, true
	}
	if it.notes >= 0 do return 0, false
	for c := ui.nodes[it.of].first_child if it.at == 0 else ui.nodes[it.at].next_sibling; c != 0; c = ui.nodes[c].next_sibling {
		if lay_flags(ui, c) == {} do continue
		it.at = c
		return c, true
	}
	return 0, false
}

// Measures the marked children of container `i` along `axis`, when nothing
// else of it is marked: true when what they ask for stands, and with it all
// that measuring `i` gives. Else notes it (.Loud_X, .Loud_Y).
@(private)
measure_marked :: proc(ui: ^UI, i: u32, axis: int) -> bool {
	if !lay_only_below(ui, i) do return false
	s := ui.nodes[i].style
	// (Other widths break lines, and size tracks, otherwise.)
	loud := axis == 1 && .Loud_X in lay_flags(ui, i) && (wraps(s) || is_grid(ui, i))
	largest := asks_largest(ui, i, axis)
	it := marked_children(ui, i)
	for c in next_marked(ui, &it) {
		cs := ui.nodes[c].style
		n := &ui.nodes[c]
		if cs.display == .None {
			loud ||= .Style in lay_flags(ui, c) // it may have shown
			continue
		}
		was := [3]f32{n.fit[axis], n.loose_fit[axis], n.content_fit[axis]}
		below := .Out_Below in n.bits
		held := largest && within_largest(ui, i, c, axis, true)
		measure(ui, c, axis)
		lay_set(ui, c, {.Measured})
		now := [3]f32{n.fit[axis], n.loose_fit[axis], n.content_fit[axis]}
		if .Style in lay_flags(ui, c) || out_of_flow(cs) || .Popup in n.flags || below != (.Out_Below in n.bits) || has_pct_edges(cs) || aligns_baseline(cs, s) {
			loud = true
		} else if transmute([3]u32)was != transmute([3]u32)now {
			loud ||= !(held && within_largest(ui, i, c, axis, false)) && (was.xy != now.xy || !minimum_unread(ui, i, c, axis))
		}
	}
	if loud {
		lay_set(ui, i, {.Loud_X if axis == 0 else .Loud_Y})
		return false
	}
	it = marked_children(ui, i)
	for c in next_marked(ui, &it) do ui.nodes[c].lay -= {.Measured}
	return true
}

// Whether container `i` asks for its largest item's size along `axis`, its
// one line's cross axis, and nothing else decides it.
@(private)
asks_largest :: proc(ui: ^UI, i: u32, axis: int) -> bool {
	s := ui.nodes[i].style
	if is_grid(ui, i) || wraps(s) || main_axis(s) == axis || flexes_along(ui, i, axis) do return false
	b := lay_box(ui, i)
	return size_prop(b, axis) == {} && max_prop(b, axis) == {} && aspect_of(b) == 0 && !size_contained(b, axis)
}

// Whether item `c` of such a container is no larger than its largest one, its
// margins and its minimum too (`strictly`: smaller, so that one stays when `c`
// changes). (As measure_box adds the edges: equal sums, equal sizes.)
@(private)
within_largest :: proc(ui: ^UI, i, c: u32, axis: int, strictly: bool) -> bool {
	least, _ := min_contribution(ui, c, axis)
	b, a := margins(lay_box(ui, c), axis)
	e := edge_along(lay_box(ui, i), axis)
	size, minimum := ui.nodes[c].fit[axis] + b + a + e, least + b + a + e
	n := &ui.nodes[i]
	if strictly do return size < n.loose_fit[axis] && minimum < n.content_fit[axis]
	return size <= n.loose_fit[axis] && minimum <= n.content_fit[axis]
}

// Whether nothing reads the minimum content size of `c`, an item of
// container `i`, along `axis`: a wrapping row's item with a width of its own
// that a line holds is never shrunk to it.
@(private)
minimum_unread :: proc(ui: ^UI, i, c: u32, axis: int) -> bool {
	s, cs := ui.nodes[i].style, ui.nodes[c].style
	if is_grid(ui, i) || !wraps(s) || main_axis(s) != axis || cs.flex_basis != {} do return false
	b := lay_box(ui, c)
	if _, ok := definite_size(b, axis, -1); !ok do return false
	before, after := margins(b, axis)
	_, size := axis_span(ui.nodes[i].box, axis)
	return ui.nodes[c].fit[axis] + before + after <= size - edge_along(lay_box(ui, i), axis)
}

// Measures flex container `i`'s items along `axis` and sums them: along
// the main axis end to end with the gaps, across it the largest; the
// largest item's minimum along the main axis is `widest`.
@(private)
measure_items :: #force_inline proc(ui: ^UI, i: u32, axis: int, $H: bool) -> (content, min_content, widest: f32) {
	s := ui.nodes[i].style
	main := main_axis(s)
	count := 0
	group := NO_GROUP // baseline-aligned items: what reaches above and below their baseline
	baselines := baseline_axis(ui, i, axis)
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		cs := ui.nodes[c].style
		if cs.display == .None do continue
		size := measure(ui, c, axis)
		if out_of_flow(cs) do continue // placed on its own: adds nothing here
		min_size, _ := min_contribution_in(ui, c, axis, H)
		b, a := margins(lay_box_in(ui, c, H), axis)
		if baselines && aligns_baseline(cs, s) {
			above, below := item_baseline(ui, c, size)
			group = {max(group[0], above), max(group[1], below)}
			count += 1
			continue
		}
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
		g := main_gap(ui, s, -1) * f32(count - 1) // a percentage counts as 0 here (CSS)
		content += g
		min_content += g
	}
	// (Negative margins can take back more than the items and gaps have.)
	content = max(content, group[0] + group[1], 0)
	min_content = max(min_content, group[0] + group[1], 0)
	return
}

// Node `i`'s border-box size along `axis` from its content's (`content`,
// `min_content`) and its style; sets its content_fit.
@(private)
measure_box :: #force_inline proc(ui: ^UI, i: u32, axis: int, content, min_content: f32, $H: bool) -> f32 {
	content, min_content := content, min_content
	s := ui.nodes[i].style
	b := lay_box_in(ui, i, H)
	// A size container's content adds nothing along the axes it contains
	// (container-type: container.odin).
	if size_contained(b, axis) do content, min_content = 0, 0
	edges := edge_along(b, axis)
	size := content + edges
	ui.nodes[i].content_fit[axis] = min_content + edges
	if v, ok := definite_size(b, axis, -1); ok {
		size = max(v, edges)
		// Its automatic minimum is what the ratio gives, up to this size.
		if aspect_of(b) > 0 && ui.nodes[i].kind != .Image && overflow_along(b, axis) == .Visible {
			if axis == 0 do note_ratio(ui, i)
			if other, has := ratio_basis(ui, i, axis); has do ui.nodes[i].content_fit[axis] = max(ui.nodes[i].content_fit[axis], ratio_size(b, axis, other))
		}
	} else if axis == 0 && intrinsic(size_prop(b, 0)) == INTRINSIC_MIN {
		size = ui.nodes[i].content_fit[0] // min-content: its minimum
	} else if aspect_of(b) > 0 && ui.nodes[i].kind != .Image {
		// The size the ratio gives from the other axis; visible content can
		// make the box bigger, and it is the box's automatic minimum.
		if axis == 0 do note_ratio(ui, i)
		if other, has := ratio_basis(ui, i, axis); has {
			size = max(ratio_size(b, axis, other), edges)
			if overflow_along(b, axis) == .Visible && min_prop(b, axis).unit == .Auto {
				size = max(size, ui.nodes[i].content_fit[axis] if axis == 0 else content + edges)
				ui.nodes[i].content_fit[axis] = size
			}
		} else {
			// Its height will be its min-height and edges at least.
			lo, _ := min_size(b, 1, -1)
			w := ratio_size(b, 0, max(lo, edge_along(b, 1)))
			size = max(size, w)
			ui.nodes[i].content_fit[0] = max(ui.nodes[i].content_fit[0], w)
		}
	}
	// A flex item's flex-basis stands in for its size along the container's
	// main axis (percentages need the container: they resolve in arrange).
	if flexes_along(ui, i, axis) {
		if v, ok := box_size(b, s.flex_basis, axis, -1); ok {
			base := max(v, edges)
			if axis == 1 {
				size = base
			} else {
				// A row is as wide as its items' contents, whatever they flex
				// from: the basis only bounds what cannot grow or cannot
				// shrink (CSS Flexbox 9.9.3).
				if s.flex_grow == 0 do size = min(size, base)
				if s.flex_shrink == 0 do size = max(size, base)
			}
			if min_prop(b, axis).unit == .Auto && overflow_along(b, axis) == .Visible {
				lo := ui.nodes[i].content_fit[axis] // its automatic minimum
				if own, has := definite_size(b, axis, -1); has do lo = min(lo, max(own, edges))
				size = max(size, lo)
			}
		} else if k := intrinsic(s.flex_basis); k != 0 {
			// The content's size (fit-content's room is the line's: arrange_main).
			size = min_content + edges if k == INTRINSIC_MIN && axis == 0 else content + edges
		} else if axis == 1 && s.flex_basis.unit != .Auto {
			// A % of a height not known: the content's (CSS), whatever its own height.
			size = content + edges
			if aspect_of(b) > 0 && ui.nodes[i].kind != .Image do size = max(ratio_size(b, 1, ui.nodes[i].box.w), size if overflow_along(b, 1) == .Visible else edges)
		}
	}
	ui.nodes[i].loose_fit[axis] = size
	if v, ok := box_size(b, max_prop(b, axis), axis, -1); ok {
		v = max(v, edges)
		size = min(size, v)
		// A definite maximum caps the automatic minimum too (CSS).
		ui.nodes[i].content_fit[axis] = min(ui.nodes[i].content_fit[axis], v)
	}
	if v, ok := min_size(b, axis, -1); ok do size = max(size, v)
	return size
}

// Whether node `i` is an item of a flex container whose main axis is `axis`.
// (An orthogonal root is its parent's item in another frame's axes.)
@(private)
flexes_along :: #force_inline proc(ui: ^UI, i: u32, axis: int) -> bool {
	p := ui.nodes[i].parent
	return p != 0 && (i != ui.lay_frame || !is_ortho_root(ui, i)) && is_container(ui.nodes[p].kind) && ui.nodes[p].kind != .List && !is_grid(ui, p) && main_axis(ui.nodes[p].style) == axis && !out_of_flow(ui.nodes[i].style)
}

// The other axis' border-box size an aspect ratio works from: the width
// layout gave it for the height; for the width, a height that is definite
// before layout (its own, one it stretches to: definite_along) or that the
// last run of this layout gave it (ratio_heights_laid). (Not a grid area's:
// its rows are sized later.)
@(private, optimization_mode = "favor_size")
ratio_basis :: proc(ui: ^UI, i: u32, axis: int) -> (h: f32, ok: bool) {
	if axis == 1 do return ui.nodes[i].box.w, true
	b := lay_box(ui, i)
	if h, ok = definite_size(b, 1, -1); ok do return clamp_size(b, 1, -1, h), true
	if ui.lay_ratio_heights != nil {
		if h, ok = ui.lay_ratio_heights^[i]; ok do return
	}
	p := ui.nodes[i].parent
	flows := !out_of_flow(ui.nodes[i].style)
	if p == 0 || (i == ui.lay_frame && is_ortho_root(ui, i)) || (flows && is_grid(ui, p)) do return 0, false
	if !flows && size_prop(b, 1) == {} && !stretches_between(ui, i, b, 1) do return 0, false
	return definite_along(ui, i, 1)
}

// Whether a height from around ratio box `i` can give its width: a percentage,
// one between insets, one it stretches to across a row or flexes to in a
// column that does not stretch it.
@(private, optimization_mode = "favor_size")
ratio_follows :: proc(ui: ^UI, i: u32) -> bool {
	s := ui.nodes[i].style
	b := lay_box(ui, i)
	if h := size_prop(b, 1); out_of_flow(s) || h.unit == .Percent || h.unit == .Calc do return true
	p := ui.nodes[i].parent
	if p == 0 || is_grid(ui, p) || wraps(ui.nodes[p].style) do return false
	if !flexes_along(ui, i, 1) do return stretches(ui, i, b, 1)
	return (s.flex_grow > 0 || s.flex_basis != {} || min_prop(b, 1).unit != .Auto) && !stretches(ui, i, b, 0)
}

// Notes that node `i`'s width follows, through its ratio, from heights around
// it: every layout measures it again, and compares the one it follows with
// the one laid out (ratio_heights_laid).
@(private)
note_ratio :: proc(ui: ^UI, i: u32) {
	b := lay_box(ui, i)
	if _, own := definite_size(b, 1, -1); own do return
	lo, hi := min_prop(b, 1).unit, max_prop(b, 1).unit
	if !ratio_follows(ui, i) && lo != .Percent && lo != .Calc && hi != .Percent && hi != .Calc do return
	h, ok := ratio_basis(ui, i, 0)
	append(&ui.lay_ratios, Ratio_Note{handle(ui, i), h if ok else -1})
}

// Whether each noted box got the height its width was taken from, or more.
// The definite heights of those that did not (one flexed in a column of
// definite height, or stretched to in such a row) go to `heights`, for the
// next run.
@(private)
ratio_heights_laid :: proc(ui: ^UI, heights: ^map[u32]f32) -> bool {
	stand := true
	for r in ui.lay_ratios {
		if !is_valid(ui, r.node) do continue
		i := r.node.index
		p := ui.nodes[i].parent
		if p == 0 || starts_frame(ui, i) || out_of_flow(ui.nodes[i].style) || !ratio_follows(ui, i) do continue
		if .Height_Definite not_in ui.nodes[p].bits || !laid_out_definite(ui, i) do continue
		// (One that grew did so for what the width made of its content: taking
		// it again would grow it further.)
		if r.height >= 0 && ui.nodes[i].box.h > r.height - 0.01 do continue
		stand = false
		if heights != nil do heights^[i] = ui.nodes[i].box.h
	}
	return stand
}

// Whether node `i`'s height, as its parent laid it out, is definite as CSS
// has it (from its parent's, set before): the window's; a height in px, or
// in % of a definite one; stretched across a flex row or a grid area; a
// flex item's in a column whose height is definite (its flexed height), or
// that flexes from px (as Chromium has it); out
// of the flow, a % height or one between top and bottom insets (a
// containing block's is definite). The rows of a grid fill it (grid.odin).
@(private)
laid_out_definite :: proc(ui: ^UI, i: u32) -> bool {
	p := ui.nodes[i].parent
	if p == 0 do return true
	if i == ui.lay_frame && is_ortho_root(ui, i) do return ortho_definite(ui, i)
	s := ui.nodes[i].style
	b := lay_box(ui, i)
	height := size_prop(b, 1)
	if out_of_flow(s) {
		top, bottom := insets(b, 1)
		return height.unit != .Auto || (top.unit != .Auto && bottom.unit != .Auto)
	}
	if flexes_along(ui, i, 1) && (s.flex_basis != {} || height.unit == .Auto) do return .Height_Definite in ui.nodes[p].bits || s.flex_basis.unit == .Px
	switch height.unit {
	case .Auto:
	case .Percent, .Calc:
		return .Height_Definite in ui.nodes[p].bits || is_grid(ui, p) // a grid area is definite
	case .Px, .Em, .Rem, .Vw, .Vh, .Vmin, .Vmax, .Cqw, .Cqh, .Cqi, .Cqb, .Cqmin, .Cqmax:
		return true
	}
	if ui.nodes[p].kind == .List do return .List_Row in ui.nodes[i].flags && .Variable not_in ui.lists[p].options
	if !is_container(ui.nodes[p].kind) do return false
	return stretches(ui, i, b, 1)
}

// What child `c` adds to its container's minimum along `axis` (without
// margins; CSS: its min-content contribution): its own size when that is
// definite (a width or height, or the size its aspect ratio gives), else its
// content's minimum. A box whose content scrolls (overflow auto or scroll)
// adds only its edges: Gler goes further than CSS here, so a scrolling list
// does not hold every box around it open. Clipping alone (overflow hidden)
// keeps the content's minimum. Never less than its min-width/min-height.
// `content`: it is the content's minimum.
@(private)
min_contribution :: proc(ui: ^UI, c: u32, axis: int) -> (out: f32, content: bool) {
	if intrinsics.expect(ui.vertical_inner == 0, true) do return min_contribution_in(ui, c, axis, true)
	return min_contribution_in(ui, c, axis, false)
}

// Whether an image shrinks with what holds it, its width or max-width being a
// percentage: it adds nothing to the minimums around it (CSS Sizing 3, 5.2.2).
@(private)
image_shrinks :: proc(b: Lay_Box) -> bool {
	for l in ([2]Length{size_prop(b, 0), max_prop(b, 0)}) do if l.unit == .Percent || l.unit == .Calc do return true
	return false
}

// min_contribution in a pass known to be outside vertical boxes (`H`) or
// any pass (lay_box_in).
@(private)
min_contribution_in :: proc(ui: ^UI, c: u32, axis: int, $H: bool) -> (out: f32, content: bool) {
	size := ui.nodes[c].fit[axis]
	out = min(ui.nodes[c].content_fit[axis], size)
	b := lay_box_in(ui, c, H)
	_, definite := definite_size(b, axis, -1)
	// min-content and max-content sizes contribute themselves (CSS Sizing 3).
	if k := intrinsic(size_prop(b, axis)); k == INTRINSIC_MIN || k == INTRINSIC_MAX do definite = true
	if !definite && aspect_of(b) > 0 && ui.nodes[c].kind != .Image {
		_, definite = ratio_basis(ui, c, axis)
	}
	o := overflow_along(b, axis)
	if definite {
		out = size
	} else if axis == 0 && ui.nodes[c].kind == .Image && image_shrinks(b) {
		out = edge_along(b, 0)
	} else if o == .Auto || o == .Scroll {
		out = edge_along(b, axis)
	} else if axis == 1 && b.s.flex_basis.unit == .Px && flexes_along(ui, c, axis) {
		out = size // a column is as tall as the heights its items flex from (CSS)
	} else {
		content = true
	}
	// Along a row, a flex-basis that cannot shrink holds it open; where the
	// row wraps no basis counts (CSS Flexbox 9.9.1).
	if axis == 0 && b.s.flex_basis.unit == .Px && flexes_along(ui, c, axis) {
		if wraps(ui.nodes[ui.nodes[c].parent].style) {
			if v, ok := definite_size(b, axis, -1); ok do out = max(v, edge_along(b, axis))
			else if content do out = ui.nodes[c].content_fit[axis]
			if hi, ok := box_size(b, max_prop(b, axis), axis, -1); ok do out = min(out, max(hi, edge_along(b, axis)))
		} else if b.s.flex_shrink == 0 {
			out = max(out, size)
		}
	}
	if lo, ok := min_size(b, axis, -1); ok do out = max(out, lo)
	return
}

// Size along `axis` an aspect ratio gives from the other axis' border-box
// size: between border boxes, or content boxes with box-sizing: content-box
// or an `auto` ratio (CSS Sizing 4).
@(private)
ratio_size :: proc(b: Lay_Box, axis: int, other: f32) -> f32 {
	e := edge_sum(b)
	ratio := aspect_of(b)
	r := ratio if axis == 0 else 1 / ratio
	if b.s.box_sizing == .Content_Box || b.s.aspect_auto do return max(other - e[1 - axis], 0) * r + e[axis]
	return other * r
}

// Content size of a text, button, field, checkbox or toggle along `axis`
// (preferred, minimum). Heights come after widths: the text wraps at the
// node's content width (a checkbox's label, beside its indicator). Its
// scratch memory (segmentation, edges, hyphenation points) goes when it
// returns: a long document's first layout does not hold every paragraph's.
@(private)
measure_leaf :: proc(ui: ^UI, i: u32, axis: int) -> (content, min_content: f32) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	s := ui.nodes[i].style
	kind := ui.nodes[i].kind
	if kind == .Separator do return 0, 0 // a line: its edges and min sizes
	offset := label_offset(ui, i)
	if axis == 0 {
		if is_field(kind) || kind == .Slider {
			if s.field_sizing == .Fixed || kind == .Slider do return 0, 0 // the value scrolls inside (a slider's track spans the box): no widening
			// As wide as its text, or its placeholder, with room for the caret;
			// it scrolls where there is no room.
			text := field_text(ui, i)
			ts := s
			if text == "" {
				text = node_ext(ui, i).placeholder
				if ph, _ := pseudo_style(ui, i, .Placeholder); ph != nil do ts = ph
			}
			w, _ := text_widths(ui, text, ts)
			return math.ceil(w) + 1, 0
		}
		if kind == .Image {
			w := measure_image(ui, i, 0)
			return w, w
		}
		if kind == .Dropdown {
			// As wide as its widest option, so choosing one does not move things.
			w, _ := text_widths(ui, node_ext(ui, i).placeholder, s)
			for o in node_ext(ui, i).options {
				ow, _ := text_widths(ui, o, s)
				w = max(w, ow)
			}
			return w, w
		}
		w, min_w: f32
		if ui.nodes[i].text != "" || !has_indicator(kind) || has_runs(ui, i) do w, min_w = text_widths(ui, field_text(ui, i), s, node_runs(ui, i), hyph_lang(ui, i) if s.hyphens == .Auto else HYPH_EN_US)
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
	if ui.nodes[i].text == "" && is_generated(ui, i) {
		ui.nodes[i].line_count, ui.nodes[i].text_size = 0, {} // `content: ""` has no line, as in CSS: a box to size and paint
		return 0, 0
	}
	width := ui.nodes[i].box.w - edge_along(lay_box(ui, i), 0) - offset
	h: f32
	if !ui.lay_all && lay_flags(ui, i) & {.Self, .Style} == {} && (transmute(u32)width == transmute(u32)ui.nodes[i].wrap_width || wrap_holds(ui, i, width)) {
		ui.nodes[i].wrap_width = width
		h = ui.nodes[i].text_size.y // its lines stand: the same text and style, and no break moves
	} else {
		h = wrap_node(ui, i, width)
	}
	if is_field(kind) {
		// One line tall at least; a textarea's text scrolls inside it.
		line_h := node_line_height(ui, i)
		return max(h, line_h) if s.field_sizing == .Content else line_h, line_h
	}
	if has_indicator(kind) do h = max(h if ui.nodes[i].text != "" else 0, indicator_size(ui, i).y)
	return h, h
}

package skald

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import css "css"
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
// lays out the field, a new label in a fixed-width card the card. Under
// CHECKED every such layout is compared with a whole one (layout_check).
// Layouts are whole when asked (`.Layout`: stylesheets, fonts, an image),
// for generated content, and while the tree holds vertical boxes laying out
// their subtrees alone (they size against their ancestors' heights).

@(private)
Lay_Flag :: enum u8 {
	Self,  // its text, content or children changed
	Style, // its style changed what layout reads: its children are measured again too
	Below, // a descendant is marked
	Width, // the width pass gave it another width: its height is measured again
	Ink,   // a style moved how far it (or a child) paints (ink_moved)
}

@(private)
Lay_Flags :: bit_set[Lay_Flag; u8]

// Node `i`'s marks for the layout to come, or running.
@(private)
lay_flags :: #force_inline proc(ui: ^UI, i: u32) -> Lay_Flags {
	return ui.nodes[i].lay if ui.nodes[i].lay_epoch == ui.lay_epoch else {}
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
	layout_passes(ui)
	if ui.lay_ortho {
		// It met a vertical box (one just displayed): those lay out whole.
		layout_tree(ui)
		return
	}
	// (A popup or tooltip placed from scroll offsets the scroll pass then
	// clamped is placed again by a whole layout: relayout.)
	when CHECKED do if !overlays_stale(ui) do layout_check(ui)
}

// Lays out every node.
@(private)
layout_tree :: proc(ui: ^UI) {
	clear(&ui.lines)
	ui.lay_all = true
	ui.lay_ortho = false
	layout_passes(ui)
	ui.lay_all = false
	ui.lines_kept = len(ui.lines)
}

@(private)
layout_passes :: proc(ui: ^UI) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	r := ui.root
	was: []Rect // incremental: every box before, shifted by scrolling
	if !ui.lay_all {
		// Boxes as arrange left them: what is not laid out again keeps its own.
		was = make([]Rect, len(ui.nodes), context.temp_allocator)
		for k in 1 ..< len(ui.nodes) {
			was[k] = ui.nodes[k].rect
			ui.nodes[k].rect = ui.nodes[k].box
		}
	}
	force := ui.lay_all || lay_flags(ui, r) & {.Self, .Style} != {}
	measure(ui, r, 0)
	ui.nodes[r].rect.x, ui.nodes[r].rect.w = 0, ui.size.x
	if has_pct_edges(&ui.nodes[r].style) do resolve_pct_edges(ui, r, ui.size.x)
	arrange(ui, r, 0, force)
	if len(ui.popovers) > 0 do place_popovers(ui, 0) // against anchors arranged by now
	measure(ui, r, 1) // text wraps at the widths just arranged
	ui.nodes[r].rect.y, ui.nodes[r].rect.h = 0, ui.size.y
	arrange(ui, r, 1, force)
	if len(ui.popovers) > 0 do place_popovers(ui, 1)
	// Spans go where their paragraphs' lines, now laid out, put them.
	for p in ui.lay_paras do place_spans(ui, p)
	clear(&ui.lay_paras)
	for k in 1 ..< len(ui.nodes) do ui.nodes[k].box = ui.nodes[k].rect
	scroll_pass(ui, r, {})
	if ui.lay_all || len(ui.ink_nodes) > INK_NODES_MAX {
		ink_pass(ui, r)
	} else {
		// A node becoming a layer, or no longer one, leaves or joins its
		// parent's ink.
		for i in ui.ink_nodes {
			lay_set(ui, i, {.Ink})
			if p := ui.nodes[i].parent; p != 0 do lay_set(ui, p, {.Ink})
		}
		ink_refresh(ui, r, was)
		// The store stays within an eighth (and 1024 lines) of what the
		// nodes hold: compacting copies the held lines, at most once per
		// eighth appended.
		if len(ui.lines) > ui.lines_kept + ui.lines_kept / 8 + 1024 do lines_compact(ui)
	}
	ui.lay_epoch += 1
}

// Ink again where an incremental layout changed it (as ink_pass computes
// it): for a node whose box moved (`was`: every box before), whose text or
// style changed, whose ink a style moved, or one of whose children's ink
// changed. Returns whether node `i`'s ink changed.
@(private)
ink_refresh :: proc(ui: ^UI, i: u32, was: []Rect) -> bool {
	again := lay_flags(ui, i) & {.Self, .Style, .Width, .Ink} != {} || transmute([4]u32)ui.nodes[i].rect != transmute([4]u32)was[i]
	if ui.nodes[i].style.display != .None {
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			changed := ink_refresh(ui, c, was)
			// A child whose style changed may have become a layer, or stopped
			// being one, with the same ink: it leaves or joins this one.
			again = changed || .Style in lay_flags(ui, c) || again
		}
	}
	if !again do return false
	old := ui.nodes[i].ink
	return transmute([4]u32)ink_node(ui, i) != transmute([4]u32)old
}

// Drops the lines no node holds any more (texts wrapped again since, nodes
// removed): incremental layouts append the lines they wrap.
@(private)
lines_compact :: proc(ui: ^UI) {
	live := 0
	for k in 1 ..< len(ui.nodes) do if .Alive in ui.nodes[k].flags do live += int(ui.nodes[k].line_count)
	kept := make([dynamic]Line, 0, live, ui.allocator)
	for k in 1 ..< len(ui.nodes) {
		n := int(ui.nodes[k].line_count)
		if n == 0 || .Alive not_in ui.nodes[k].flags do continue
		first := int(ui.nodes[k].line_first)
		ui.nodes[k].line_first = u32(len(kept))
		// A node no layout reached since a whole one cleared the lines (not
		// displayed) holds none.
		if first + n > len(ui.lines) {
			ui.nodes[k].line_count = 0
			continue
		}
		append(&kept, ..ui.lines[first:first + n])
	}
	delete(ui.lines)
	ui.lines = kept
	ui.lines_kept = len(kept)
}

// An incremental layout must leave what a whole one gives: lays out the
// whole tree again and compares every node's layout with what the
// incremental one left, bit for bit (an overflow to NaN is still the same).
@(private)
layout_check :: proc(ui: ^UI) {
	Kept :: struct {
		rect, box, ink:                                     Rect,
		fit, content_fit, text_size, scroll, scroll_max, scrolled: [2]f32,
		padding, margin:                                    [4]f32,
		grid_area:                                          [2][2]i32,
		grid_tracks, grid_repeats:                          [2]i32,
		grid_before:                                        [2]int,
		text_faces:                                         [MAX_FONT_LIST - 1]u16,
		wrap_width:                                         f32,
		line_count:                                         u32,
		flex_line:                                          u16,
		bits:                                               Node_Bits, // Clamped, Out_Below, Height_Definite
	}
	snap :: proc(ui: ^UI, k: int) -> Kept {
		n := &ui.nodes[k]
		x := node_ext(ui, u32(k))
		return {
			n.rect, n.box, n.ink, n.fit, n.content_fit, n.text_size, n.scroll, n.scroll_max, n.scrolled,
			n.edges[PADDING], n.edges[MARGIN], n.grid_area, x.grid_tracks, x.grid_repeats, x.grid_before, n.text_faces,
			n.wrap_width, n.line_count, n.flex_line, n.bits & {.Clamped, .Out_Below, .Height_Definite},
		}
	}
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	count := len(ui.nodes)
	kept := make([]Kept, count, context.temp_allocator)
	first := make([]int, count, context.temp_allocator)
	lines := make([dynamic]Line, context.temp_allocator)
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
			}
		case 3:
			check(&field, &was, &now, "ink", a.ink, b.ink)
		}
		if field != "" do fmt.panicf("skald: an incremental layout left %s's %s other than a whole layout gives: %s, whole: %s", node_key(ui, u32(k)), field, was, now)
	}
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
		o := bi_outsets(ui, s)
		grow = max(grow, max(o[0], o[1], o[2], o[3]) + INK_SLACK)
	}
	for sh in style_shadows(ui, s.shadows) {
		// An outer shadow reaches its offset, spread and 3 sigma past the box.
		if !sh.inset do grow = max(grow, max(abs(sh.offset.x), abs(sh.offset.y)) + max(sh.spread, 0) + 1.5 * sh.blur + INK_SLACK)
	}
	if shows_text(n.kind) do for sh in style_shadows(ui, s.text_shadows) {
		// Text shadows reach past the text box (overflowing text widens
		// x0..x1 below).
		grow = max(grow, max(abs(sh.offset.x), abs(sh.offset.y)) + 1.5 * sh.blur + INK_SLACK)
	}
	if shows_text(n.kind) && has_runs(ui, i) && n.pseudo_els != {} {
		// Inline ::before/::after boxes (runs.odin): their text shadows, and
		// their padding and borders, which paint past the line box on its
		// block sides.
		for e, k in ([2]css.Pseudo_Element{.Before, .After}) {
			if !gen_inline(ui, i, k) do continue
			p := pseudo_entry(ui, i, e)
			if p == nil do continue
			ps := &p.style
			for sh in style_shadows(ui, ps.text_shadows) do grow = max(grow, max(abs(sh.offset.x), abs(sh.offset.y)) + 1.5 * sh.blur + INK_SLACK)
			for j in 0 ..< 4 do grow = max(grow, ps.padding[j] + ps.border_width[j] + INK_SLACK)
		}
	}
	x0, y0, x1, y1 := r.x - grow, r.y - grow, r.x + r.w + grow, r.y + r.h + grow
	if shows_text(n.kind) {
		// Alignment may push overflowing text either way.
		// A checkbox's label starts after its indicator; a negative
		// text-indent pulls the first line out the start side.
		edges := laid_out_edges(ui, i)
		over := n.text_size + {label_offset(ui, i), 0} - (([2]f32{r.w, r.h}) - edges)
		if over.x > 0 do x0, x1 = x0 - over.x, x1 + over.x
		if over.y > 0 do y0, y1 = y0 - over.y, y1 + over.y
		if indent := text_indent_px(s, max(r.w - edges.x, 0)); indent < 0 do x0, x1 = x0 + indent, x1 - indent
	}
	if !clips(ui, i) do for c := n.first_child; c != 0; c = ui.nodes[c].next_sibling {
		ci := ui.nodes[c].ink
		if is_layer(ui, c) || ci.w <= 0 do continue
		x0, y0 = min(x0, ci.x), min(y0, ci.y)
		x1, y1 = max(x1, ci.x + ci.w), max(y1, ci.y + ci.h)
	}
	n.ink = {x0, y0, x1 - x0, y1 - y0}
	// A transform moves all of it (in the parent's space).
	if is_transformed(ui, s) do n.ink = xf_bounds(node_matrix(ui, i, 1), n.ink)
	if s.filter != 0 {
		// A blur or drop shadow reaches past everything the box draws,
		// transformed (the filter runs on the window's pixels).
		rf := raster.filter_reach(style_filter(ui, s.filter))
		n.ink = {n.ink.x - rf[0] - INK_SLACK, n.ink.y - rf[1] - INK_SLACK, n.ink.w + rf[0] + rf[2] + 2 * INK_SLACK, n.ink.h + rf[1] + rf[3] + 2 * INK_SLACK}
	}
	return n.ink
}

@(private)
is_container :: #force_inline proc(k: Kind) -> bool {
	return k == .Root || k == .Col || k == .Row || k == .Radio_Group || k == .Tabs || k == .Tab_List || k == .Tab_Panel || k == .Dialog || k == .List || k == .Popover || k == .Menu
}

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

// The writing mode node `i`'s style is read in (see above): horizontal-tb
// unless a vertical box is laying out its subtree (`ui.vertical_inner`);
// then the node's own, or, for a box laying out its subtree in another
// mode than its parent's (an orthogonal root) read as its parent's item,
// its parent's.
@(private)
lay_mode :: proc(ui: ^UI, i: u32) -> Writing_Mode {
	if ui.vertical_inner == 0 do return .Horizontal_Tb
	if i != ui.vertical_inner && is_ortho_root(ui, i) do return ui.nodes[ui.nodes[i].parent].style.writing_mode
	return ui.nodes[i].style.writing_mode
}

// A node's style and used edges, and the sides of its writing mode (lay_mode)
// packed as AXIS_SIDES has them: what the accessors below take, found once
// per node they ask about.
@(private)
Lay_Box :: struct {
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

@(private)
lay_box :: #force_inline proc(ui: ^UI, i: u32) -> Lay_Box {
	sides := pack_sides(AXIS_SIDES[.Horizontal_Tb]) if intrinsics.expect(ui.vertical_inner == 0, true) else turned_sides(ui, i)
	return {&ui.nodes[i].style, &ui.nodes[i].edges, sides}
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
	v, ok := resolve(l, ref)
	if ok && b.s.box_sizing == .Content_Box do v += edge_along(b, axis)
	return v, ok
}

// The width or height along `axis` as a border box, when definite
// (percentages of `ref`; -1: unknown).
@(private)
definite_size :: #force_inline proc(b: Lay_Box, axis: int, ref: f32) -> (f32, bool) {
	return box_size(b, size_prop(b, axis), axis, ref)
}

// Border-box `size` within the min- and max- size along `axis`
// (percentages of `ref`), and no smaller than the padding and border.
@(private)
clamp_size :: #force_inline proc(b: Lay_Box, axis: int, ref, size: f32) -> f32 {
	size := size
	if v, ok := box_size(b, max_prop(b, axis), axis, ref); ok do size = min(size, v)
	if v, ok := box_size(b, min_prop(b, axis), axis, ref); ok do size = max(size, v)
	return max(size, edge_along(b, axis))
}

// Node `i`'s fit-content size along `axis` in `room`: its preferred size,
// but no more than the room, down to its minimum (so wrapping text wraps
// instead of overflowing).
@(private)
fit_content :: #force_inline proc(ui: ^UI, i: u32, axis: int, room: f32) -> f32 {
	return min(ui.nodes[i].fit[axis], max(ui.nodes[i].content_fit[axis], room))
}

// Node `i`'s size along `axis` in `room`: its definite size, else the room
// when it `stretch`es, else its fit-content size; within its min- and max-
// size (percentages of `ref`).
@(private)
used_size :: #force_inline proc(ui: ^UI, i: u32, b: Lay_Box, axis: int, room, ref: f32, stretch: bool) -> f32 {
	if v, ok := definite_size(b, axis, ref); ok do return clamp_size(b, axis, ref, v)
	return clamp_size(b, axis, ref, room if stretch else fit_content(ui, i, axis, room))
}

// Where a content size along an axis comes from when a box's own style
// gives it one (own_content_size): none, its width or height, its max-width
// or max-height, its min-width or min-height.
@(private)
Size_From :: distinct u8

SIZE_NONE :: Size_From(0)
SIZE_OWN :: Size_From(1)
SIZE_MAX :: Size_From(2)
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
	return max(0, v - edge_along(b, axis)), from
}

// Whether item `i` stretches along `axis` across its line or area:
// align-self (else its container's align-items) stretch, and no auto margin
// on that axis.
@(private)
stretches :: #force_inline proc(ui: ^UI, i: u32, b: Lay_Box, axis: int) -> bool {
	s, ps := b.s, &ui.nodes[ui.nodes[i].parent].style
	align := s.align_self if s.align_self != .Auto else ps.align_items
	before, after := margin_autos(b, axis)
	return align == .Stretch && !before && !after
}

// Content distribution (justify-content, align-content) of `free` space
// over `n` items, lines or tracks `gap` apart: where the first starts and
// how far each is from the next. Stretch starts at the start (its caller
// grows what it stretches).
@(private)
distribute :: proc(d: Align_Content, free: f32, n: int, gap: f32) -> (start, between: f32) {
	between = gap
	switch d {
	case .Stretch, .Start:
	case .Center:
		start = free / 2
	case .End:
		start = free
	case .Space_Between:
		if n > 1 && free > 0 do between += free / f32(n - 1)
	case .Space_Around:
		if free > 0 && n > 0 {
			start = free / f32(n) / 2
			between += free / f32(n)
		}
	case .Space_Evenly:
		if free > 0 {
			start = free / f32(n + 1)
			between += free / f32(n + 1)
		}
	}
	return
}

// justify-content as a content distribution (normal and stretch start, as
// in a flex container; a grid stretches its auto tracks apart:
// stretches_tracks).
@(private)
justify_distribution :: proc(j: Justify) -> Align_Content {
	switch j {
	case .Normal, .Start, .Stretch: return .Start
	case .Center:                   return .Center
	case .End:                      return .End
	case .Space_Between:            return .Space_Between
	case .Space_Around:             return .Space_Around
	case .Space_Evenly:             return .Space_Evenly
	}
	return .Start
}

// Node `i`'s paddings and margins as measure wants them: percentages left
// out (its parent's arrange resolves them).
@(private)
lay_reset_edges :: #force_inline proc(ui: ^UI, i: u32) {
	s := &ui.nodes[i].style
	if has_pct_edges(s) do ui.nodes[i].edges = {s.padding, s.margin}
}

// Node `i`'s percentage paddings and margins (it has some: has_pct_edges),
// of its containing block's width `cb` (CSS: on every side). Intrinsic sizes
// leave them out: measure resets them.
@(private)
resolve_pct_edges :: proc(ui: ^UI, i: u32, cb: f32) {
	s := &ui.nodes[i].style
	e := &ui.nodes[i].edges
	for k in 0 ..< 4 {
		e[PADDING][k] = clamp_length(s.padding[k] + s.padding_pct[k] * cb / 100)
		e[MARGIN][k] = clamp_length(s.margin[k] + s.margin_pct[k] * cb / 100)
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

@(private)
main_gap :: proc(s: ^Style) -> f32 {
	return s.gap[1] if s.direction == .Row else s.gap[0]
}

@(private)
main_axis :: proc(s: ^Style) -> int {
	return 0 if s.direction == .Row else 1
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
// content scrolls, so they add only their edges to the minimum). In an
// incremental layout a node nothing reached keeps the last layout's sizes.
@(private)
measure :: proc(ui: ^UI, i: u32, axis: int) -> f32 {
	if axis == 0 do lay_reset_edges(ui, i)
	if !ui.lay_all && !lay_measures(ui, i, axis) do return ui.nodes[i].fit[axis]
	if i != ui.vertical_inner && is_ortho_root(ui, i) {
		ui.lay_ortho = true
		return measure_vertical(ui, i, axis)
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
			min_size, _ := min_contribution(ui, c, axis)
			b, a := margins(lay_box(ui, c), axis)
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
		// A leaf's children are out of the flow (a dropdown's popup); a
		// paragraph's spans are part of its text.
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			if ui.nodes[c].style.display != .None && !is_span(ui.nodes[c].kind) do measure(ui, c, axis)
		}
	}
	b := lay_box(ui, i)
	edges := edge_along(b, axis)
	size := content + edges
	ui.nodes[i].content_fit[axis] = min_content + edges
	if v, ok := definite_size(b, axis, -1); ok {
		size = max(v, edges)
	} else if aspect_of(b) > 0 && ui.nodes[i].kind != .Image {
		// The size the ratio gives from the other axis; visible content can
		// make the box bigger, and it is the box's automatic minimum.
		if other, has := ratio_basis(ui, i, axis); has {
			size = ratio_size(b, axis, other)
			if overflow_along(b, axis) == .Visible {
				size = max(size, ui.nodes[i].content_fit[axis] if axis == 0 else content + edges)
				ui.nodes[i].content_fit[axis] = size
			}
		}
	}
	// A flex item's flex-basis stands in for its size along the container's
	// main axis (percentages need the container: they resolve in arrange).
	if p := ui.nodes[i].parent; p != 0 && is_container(ui.nodes[p].kind) && ui.nodes[p].kind != .List && !is_grid(ui, p) && main_axis(&ui.nodes[p].style) == axis && !out_of_flow(s) {
		if v, ok := box_size(b, s.flex_basis, axis, -1); ok do size = max(v, edges)
	}
	if v, ok := box_size(b, max_prop(b, axis), axis, -1); ok {
		size = min(size, v)
		// A definite maximum caps the automatic minimum too (CSS).
		ui.nodes[i].content_fit[axis] = min(ui.nodes[i].content_fit[axis], v)
	}
	if v, ok := box_size(b, min_prop(b, axis), axis, -1); ok do size = max(size, v)
	ui.nodes[i].fit[axis] = size
	if axis == 0 {
		// Whether boxes below are placed against something outside it (an
		// incremental arrange goes down to them when a box above moves).
		out := false
		for c := ui.nodes[i].first_child; c != 0 && !out; c = ui.nodes[c].next_sibling {
			cs := &ui.nodes[c].style
			out = cs.display != .None && (out_of_flow(cs) || .Popup in ui.nodes[c].flags || .Out_Below in ui.nodes[c].bits)
		}
		set_bit(ui, i, .Out_Below, out)
	}
	return size
}

// The other axis' border-box size an aspect ratio works from: a definite
// height (its own, or a row's definite height it stretches to) for the
// width; the width layout gave it for the height.
@(private, optimization_mode = "favor_size")
ratio_basis :: proc(ui: ^UI, i: u32, axis: int) -> (f32, bool) {
	if axis == 1 do return ui.nodes[i].rect.w, true
	s := &ui.nodes[i].style
	b := lay_box(ui, i)
	if h, ok := definite_size(b, 1, -1); ok do return h, true
	p := ui.nodes[i].parent
	if p == 0 || !is_container(ui.nodes[p].kind) || is_grid(ui, p) do return 0, false
	ps := &ui.nodes[p].style
	if main_axis(ps) != 0 || wraps(ps) || out_of_flow(s) || !stretches(ui, i, b, 1) do return 0, false
	pb := lay_box(ui, p)
	ph, ok := definite_size(pb, 1, -1)
	if !ok do return 0, false
	before, after := margins(b, 1)
	return max(0, ph - edge_along(pb, 1) - before - after), true
}

// Whether node `i`'s height, as its parent laid it out, is definite as CSS
// has it (from its parent's, set before): the window's; a height in px, or
// in % of a definite one; stretched across a flex row or a grid area; a
// flex item's in a column whose height is definite (its flexed height); out
// of the flow, a % height or one between top and bottom insets (a
// containing block's is definite). The rows of a grid fill it (grid.odin).
@(private)
laid_out_definite :: proc(ui: ^UI, i: u32) -> bool {
	p := ui.nodes[i].parent
	if p == 0 || i == ui.vertical_inner do return true
	s := &ui.nodes[i].style
	b := lay_box(ui, i)
	height := size_prop(b, 1)
	if out_of_flow(s) {
		top, bottom := insets(b, 1)
		return height.unit != .Auto || (top.unit != .Auto && bottom.unit != .Auto)
	}
	switch height.unit {
	case .Auto:
	case .Percent:
		return .Height_Definite in ui.nodes[p].bits
	case .Px, .Em, .Rem, .Vw, .Vh, .Vmin, .Vmax:
		return true
	}
	if !is_container(ui.nodes[p].kind) || ui.nodes[p].kind == .List do return false
	if !is_grid(ui, p) && main_axis(&ui.nodes[p].style) == 1 do return .Height_Definite in ui.nodes[p].bits
	return stretches(ui, i, b, 1)
}

// What child `c` adds to its container's minimum along `axis` (without
// margins): its own size when that is definite (a width or height, or the
// size its aspect ratio gives), as in CSS; else its content's minimum.
// A box whose content scrolls (overflow auto or scroll) adds only its edges:
// Skald goes further than CSS here, so a scrolling list does not hold every
// box around it open. Clipping alone (overflow hidden) keeps the content's
// minimum. A min-width/min-height replaces all of that. `content`: it is
// the content's minimum (CSS: the content-based automatic minimum).
@(private)
min_contribution :: proc(ui: ^UI, c: u32, axis: int) -> (out: f32, content: bool) {
	size := ui.nodes[c].fit[axis]
	out = min(ui.nodes[c].content_fit[axis], size)
	b := lay_box(ui, c)
	_, definite := definite_size(b, axis, -1)
	if !definite && aspect_of(b) > 0 && ui.nodes[c].kind != .Image {
		_, definite = ratio_basis(ui, c, axis)
	}
	o := overflow_along(b, axis)
	if definite {
		out = size
	} else if o == .Auto || o == .Scroll {
		out = edge_along(b, axis)
	} else {
		content = true
	}
	// An explicit minimum replaces the automatic one (CSS: it applies only
	// while min-width/min-height is auto), so `min-width: 0` lets a clipped
	// item shrink below its content.
	if lo, ok := box_size(b, min_prop(b, axis), axis, -1); ok {
		out = max(lo, edge_along(b, axis))
		content = false
	}
	return
}

// Size along `axis` an aspect ratio gives from the other axis' border-box
// size: between border boxes, or content boxes with box-sizing: content-box.
@(private)
ratio_size :: proc(b: Lay_Box, axis: int, other: f32) -> f32 {
	e := edge_sum(b)
	ratio := aspect_of(b)
	r := ratio if axis == 0 else 1 / ratio
	if b.s.box_sizing == .Content_Box do return max(other - e[1 - axis], 0) * r + e[axis]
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
	s := &ui.nodes[i].style
	kind := ui.nodes[i].kind
	if kind == .Separator do return 0, 0 // a line: its edges and min sizes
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
			for o in node_ext(ui, i).options {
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
	width := ui.nodes[i].rect.w - edge_along(lay_box(ui, i), 0) - offset
	h: f32
	if !ui.lay_all && lay_flags(ui, i) & {.Self, .Style} == {} && transmute(u32)width == transmute(u32)ui.nodes[i].wrap_width {
		h = ui.nodes[i].text_size.y // its lines stand: the same text and style at the same width
	} else {
		h = wrap_node(ui, i, width)
	}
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
// span, then theirs. In an incremental layout it goes down only into the
// children that need it; `force` says a box above moved or changed, so boxes
// placed against a containing block are placed again.
@(private)
arrange :: proc(ui: ^UI, i: u32, axis: int, force := true) {
	// Its spans are placed once its lines and box are (layout_passes).
	if ui.nodes[i].kind == .Text && has_spans(ui, i) do append(&ui.lay_paras, i)
	if i != ui.vertical_inner && is_ortho_root(ui, i) {
		ui.lay_ortho = true
		// Its box is set; it lays out its subtree once its height is.
		if axis == 1 do layout_vertical(ui, i, true)
		return
	}
	s := &ui.nodes[i].style
	pos, size := axis_span(ui.nodes[i].rect, axis)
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
	// The children's spans as the last layout left them, to tell which
	// this one moves.
	base := len(ui.lay_spans)
	if !ui.lay_all {
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			p, z := axis_span(ui.nodes[c].rect, axis)
			append(&ui.lay_spans, [2]f32{p, z})
		}
	}
	if axis == 0 {
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			cs := &ui.nodes[c].style
			if !has_pct_edges(cs) do continue
			// An absolute or fixed box's percentages are of its containing
			// block's padding box, not of its parent.
			cb := avail
			if out_of_flow(cs) do cb = containing_block_width(ui, c)
			resolve_pct_edges(ui, c, cb)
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
			cs := &ui.nodes[c].style
			if is_span(ui.nodes[c].kind) do continue
			if cs.display == .None {
				hide_subtree(ui, c, axis, origin)
			} else if .Popup not_in ui.nodes[c].flags && !out_of_flow(cs) {
				mb, _ := margins(lay_box(ui, c), axis)
				set_span(&ui.nodes[c].rect, axis, origin + mb, ui.nodes[c].fit[axis])
			}
		}
	}
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		cs := &ui.nodes[c].style
		if cs.display == .None do continue
		if .Popup in ui.nodes[c].flags {
			place_popup(ui, c, axis)
			continue
		}
		if placed_popover(ui, c) do continue // placed last (layout_passes)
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
	if ui.lay_all {
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			if ui.nodes[c].style.display == .None do continue
			// The tooltip is the window's last child: its owner's box is set
			// by now, and a tooltip goes where the owner is.
			if ui.nodes[c].kind == .Tooltip && out_of_flow(&ui.nodes[c].style) do place_tooltip(ui, c, axis)
			if placed_popover(ui, c) do continue
			arrange(ui, c, axis)
		}
		return
	}
	restyled := .Style in lay_flags(ui, i)
	k := base
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		was := ui.lay_spans[k]
		k += 1
		if ui.nodes[c].style.display == .None || placed_popover(ui, c) do continue
		if ui.nodes[c].kind == .Tooltip && out_of_flow(&ui.nodes[c].style) do place_tooltip(ui, c, axis)
		p, z := axis_span(ui.nodes[c].rect, axis)
		moved := p != was[0] || z != was[1]
		// A new width rewraps its text: its height is measured again (also
		// when percentage paddings, resolved again, may change its content
		// box).
		if axis == 0 && (z != was[1] || has_pct_edges(&ui.nodes[c].style)) do lay_add(ui, c, {.Width})
		f := lay_flags(ui, c)
		cforce := force || moved || f & {.Self, .Style} != {}
		if moved || f != {} || restyled || turned || (cforce && .Out_Below in ui.nodes[c].bits) || has_pct_edges(&ui.nodes[c].style) {
			arrange(ui, c, axis, cforce)
		}
	}
	resize(&ui.lay_spans, base)
}

// Whether a style has percentage paddings or margins (resolved when its
// parent arranges it: its content box follows its parent's width).
@(private)
has_pct_edges :: #force_inline proc(s: ^Style) -> bool {
	return s.padding_pct != {} || s.margin_pct != {}
}

// Mirrors node `i`'s in-flow children horizontally within its content box
// (`origin`, `avail` px wide): right-to-left placement.
@(private, optimization_mode = "favor_size")
mirror_children :: proc(ui: ^UI, i: u32, origin, avail: f32) {
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		n := &ui.nodes[c]
		if n.style.display == .None || out_of_flow(&n.style) do continue
		n.rect.x = origin + avail - (n.rect.x - origin) - n.rect.w
		// The margins stay on their physical sides: mirroring moved the gap
		// laid out for the left one to the right.
		cb := lay_box(ui, c)
		auto_b, auto_a := margin_autos(cb, 0)
		b, a := margins(cb, 0)
		if !auto_b && !auto_a do n.rect.x += b - a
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
		b := lay_box(ui, c)
		edges := edge_along(b, axis)
		it := Flex_Item{node = c, grow = cs.flex_grow, shrink = cs.flex_shrink}
		it.before, it.after = margins(b, axis)
		it.auto_before, it.auto_after = margin_autos(b, axis)

		explicit, has_explicit := definite_size(b, axis, avail)
		if basis, ok := box_size(b, cs.flex_basis, axis, avail); ok {
			it.base = basis
		} else if has_explicit {
			it.base = explicit
		} else {
			it.base = fit
		}
		it.base = max(it.base, edges)
		max_v, has_max := box_size(b, max_prop(b, axis), axis, avail)
		if v, ok := box_size(b, min_prop(b, axis), axis, avail); ok {
			it.lo = v
		} else if overflow_along(b, axis) != .Visible {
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
	start, between := distribute(justify_distribution(s.justify), left, n, gap)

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
// percentage sizes are of `ref`. Items that are not stretched get their
// fit-content size (used_size).
@(private)
place_aligned :: proc(ui: ^UI, c: u32, axis: int, origin, avail: f32, self_align: Align, ref: f32) {
	cb := lay_box(ui, c)
	b, a := margins(cb, axis)
	room := avail - b - a
	// Auto margins take the free space (CSS): they override the alignment
	// and keep the item from stretching.
	align := self_align
	auto_b, auto_a := margin_autos(cb, axis)
	if auto_b || auto_a do align = .Center if auto_b && auto_a else .End if auto_b else .Start

	size := used_size(ui, c, cb, axis, room, ref, align == .Stretch)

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

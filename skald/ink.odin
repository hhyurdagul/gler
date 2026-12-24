package skald

import css "css"
import raster "raster"

// Slack around every node's ink: glyphs and anti-aliasing reach a little
// past their boxes.
@(private)
INK_SLACK :: 2

// Bounds of all that node `i` and its descendants may paint, for culling
// (paint, and hit testing: they hold the boxes too): its border box grown
// by its outline, text that overflows its content box, and its children's
// ink. A scroll container clips its children, so its ink is its own; layers
// (positioned boxes) paint on their own and are left out. So scrolling moves
// a node with all its ink holds, and it is kept where layout put them
// (`box`): `shown_ink` is where it shows. `ink_pass` sets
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
	s := n.style
	if s.display == .None {
		n.ink = {}
		return {}
	}
	r := n.box
	grow := max(s.outline_width + max(s.outline_offset, -min(r.w, r.h) / 2), 0) + INK_SLACK // (as paint_outline)
	if s.border_image != 0 {
		o := bi_outsets(ui, s)
		grow = max(grow, max(o[0], o[1], o[2], o[3]) + INK_SLACK)
	}
	if s.shadows != 0 do for sh in style_shadows(ui, s.shadows) {
		// An outer shadow reaches its offset, spread and 3 sigma past the box.
		if !sh.inset do grow = max(grow, max(abs(sh.offset.x), abs(sh.offset.y)) + max(sh.spread, 0) + 1.5 * sh.blur + INK_SLACK)
	}
	texts := shows_text(n.kind)
	if texts && s.text_shadows != 0 do for sh in style_shadows(ui, s.text_shadows) {
		// Text shadows reach past the text box (overflowing text widens
		// x0..x1 below).
		grow = max(grow, max(abs(sh.offset.x), abs(sh.offset.y)) + 1.5 * sh.blur + INK_SLACK)
	}
	if texts && n.pseudo_els != {} && has_runs(ui, i) {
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
	if texts {
		// Alignment may push overflowing text either way.
		// A checkbox's label starts after its indicator; a negative
		// text-indent pulls the first line out the start side.
		edges := laid_out_edges(ui, i)
		over := n.text_size + {label_offset(ui, i), 0} - (([2]f32{r.w, r.h}) - edges)
		if over.x > 0 do x0, x1 = x0 - over.x, x1 + over.x
		if over.y > 0 do y0, y1 = y0 - over.y, y1 + over.y
		if indent := text_indent_px(ui, s, max(r.w - edges.x, 0)); indent < 0 do x0, x1 = x0 + indent, x1 - indent
	}
	if !clips(ui, i) do for c := n.first_child; c != 0; c = ui.nodes[c].next_sibling {
		ci := ui.nodes[c].ink
		if is_layer(ui, c) || ci.w <= 0 do continue
		x0, y0 = min(x0, ci.x), min(y0, ci.y)
		x1, y1 = max(x1, ci.x + ci.w), max(y1, ci.y + ci.h)
	}
	n.ink = {x0, y0, x1 - x0, y1 - y0}
	if s.filter != 0 {
		// A blur or drop shadow reaches past everything the box draws.
		rf := raster.filter_reach(style_filter(ui, s.filter))
		n.ink = {n.ink.x - rf[0], n.ink.y - rf[1], n.ink.w + rf[0] + rf[2], n.ink.h + rf[1] + rf[3]}
	}
	// A transform moves all of it (in the parent's space).
	if is_transformed(ui, s) do n.ink = xf_bounds(box_matrix(ui, i, r, 1), n.ink)
	if s.filter != 0 do n.ink = {n.ink.x - INK_SLACK, n.ink.y - INK_SLACK, n.ink.w + 2 * INK_SLACK, n.ink.h + 2 * INK_SLACK}
	return n.ink
}

// Ink again after an incremental layout, as ink_pass computes it, for what it
// noted (nodes marked, boxes moved) and, as long as theirs changes with it,
// what they are in. Later ones first: a box is noted after its parent, so
// most parents wait until all their children's ink stands.
@(private)
ink_noted :: proc(ui: ^UI) {
	queue := make([dynamic]u32, 0, len(ui.lay_moved) + len(ui.lay_marked), context.temp_allocator)
	add :: proc(ui: ^UI, queue: ^[dynamic]u32, i: u32) {
		if i == 0 || .Ink_Queued in ui.nodes[i].bits do return
		ui.nodes[i].bits += {.Ink_Queued}
		append(queue, i)
	}
	#reverse for i in ui.lay_marked {
		f := lay_flags(ui, i)
		if .Alive not_in ui.nodes[i].flags || f & {.Self, .Style, .Width, .Ink} == {} do continue
		add(ui, &queue, i)
	}
	#reverse for m in ui.lay_moved do add(ui, &queue, m.node)
	// A child whose style changed may have become a layer, or stopped being
	// one, with the same ink: it leaves or joins its parent's.
	#reverse for i in ui.lay_marked do if .Alive in ui.nodes[i].flags && .Style in lay_flags(ui, i) do add(ui, &queue, ui.nodes[i].parent)
	for k := 0; k < len(queue); k += 1 {
		i := queue[k]
		ui.nodes[i].bits -= {.Ink_Queued}
		// (Nothing below a box that is not displayed has ink of its own.)
		shown := true
		for a := ui.nodes[i].parent; a != 0; a = ui.nodes[a].parent do shown &&= .Undisplayed not_in ui.nodes[a].flags
		if !shown do continue
		was := ui.nodes[i].ink
		if !same_rect(ink_node(ui, i), was) do add(ui, &queue, ui.nodes[i].parent)
	}
}

// Node `i`'s ink where scrolling puts it (`ink` is in the space of `box`).
@(private)
shown_ink :: #force_inline proc(ui: ^UI, i: u32) -> Rect {
	r, s := ui.nodes[i].ink, ui.nodes[i].scrolled
	return {r.x - s.x, r.y - s.y, r.w, r.h}
}

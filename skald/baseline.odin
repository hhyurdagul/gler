package skald

// Baseline alignment (`align-items` / `align-self: baseline`, CSS Box
// Alignment: first baseline). Across a flex row, or along a grid's rows,
// items aligned by their baselines share one: each sits so its first
// baseline is as far from the line's (or row's) start as the farthest one's,
// and the line is as tall as what reaches above that baseline plus what
// reaches below it. Along an inline axis (a column's items, vertical
// writing) baseline alignment is start alignment, as in CSS.
//
// A box's first baseline is read from the sizes layout measured, before its
// content is arranged (a line needs it to size itself): a text's first
// line's (its block centered as it paints: buttons, inputs, checkbox labels);
// a flex row's baseline-aligned items' shared baseline, else its first
// item's, placed by its alignment; a column's first item's, after
// justify-content (a reversed one's: the last, nearest the start); a grid's
// first row's, the same way. A box without one (no text, an image, an empty
// box) takes its bottom edge, as CSS synthesizes it.

// Whether in-flow item `c` aligns by its baseline in its container `ps`
// (auto margins across the line place it instead).
@(private)
aligns_baseline :: #force_inline proc(cs, ps: ^Style) -> bool {
	return (cs.align_self if cs.align_self != .Auto else ps.align_items) == .Baseline && !cs.margin_auto[0] && !cs.margin_auto[2]
}

// Whether container `i` aligns baselines along `axis`: its block axis in
// horizontal writing, across a flex row or along a grid's rows.
@(private)
baseline_axis :: #force_inline proc(ui: ^UI, i: u32, axis: int) -> bool {
	if axis != 1 || ui.vertical_inner != 0 do return false
	return is_grid(ui, i) || main_axis(&ui.nodes[i].style) == 0
}

// A baseline group without items yet (what reaches below a baseline may be
// negative: a text overflowing its box).
@(private)
NO_GROUP :: [2]f32{-max(f32) / 4, -max(f32) / 4}

// Item `c`, `size` tall, in a baseline group: how far its baseline is from
// its margin box's start (`above`) and its margin box's end from its
// baseline (`below`).
@(private)
item_baseline :: proc(ui: ^UI, c: u32, size: f32) -> (above, below: f32) {
	bl, ok := first_baseline(ui, c, size)
	if !ok do bl = size // synthesized from the border box: its bottom edge
	mb, ma := margins(lay_box(ui, c), 1)
	return mb + bl, size - bl + ma
}

// The distance from node `i`'s border-box top to its first baseline when it
// is `h` tall, and whether it has one.
@(private, optimization_mode = "favor_size")
first_baseline :: proc(ui: ^UI, i: u32, h: f32) -> (f32, bool) {
	n := &ui.nodes[i]
	s := &n.style
	if s.display == .None do return 0, false
	b := lay_box(ui, i)
	top := edge_before(b, 1)
	content := max(0, h - edge_along(b, 1))
	kind := n.kind
	if is_grid(ui, i) do return grid_baseline(ui, i, top, content)
	if is_container(kind) {
		if kind == .List do return 0, false
		return flex_baseline(ui, i, top, content)
	}
	if !paints_text(kind) || is_span(kind) || (!is_field(kind) && n.line_count == 0) do return 0, false
	lh := node_line_height(ui, i)
	#partial switch kind {
	case .Input:
		top += (content - lh) / 2 // as paint_input centers its line
	case .Button, .Checkbox, .Toggle, .Radio, .Dropdown, .Option, .Tab, .Menu_Item:
		top += (content - frame_text_size(ui, i).y) / 2 // as text_lines centers the block
	}
	if has_runs(ui, i) {
		_, above := run_line_box(ui, i)
		return top + above, true
	}
	_, face, _, _ := text_face(ui, s)
	return top + line_baseline(ui, face, n.text_faces[:], s.font_size, 0, lh), true
}

// A flex container's first baseline (`top`: its padding and border before
// its content, `content`: its content height).
@(private, optimization_mode = "favor_size")
flex_baseline :: proc(ui: ^UI, i: u32, top, content: f32) -> (f32, bool) {
	s := &ui.nodes[i].style
	kids := make([dynamic]u32, context.temp_allocator)
	for c in ordered_children(ui, i) {
		cs := &ui.nodes[c].style
		if cs.display == .None || out_of_flow(cs) do continue
		// A row's first line (lines were broken in the width pass).
		if main_axis(s) == 0 && wraps(s) && ui.nodes[c].flex_line != 0 do continue
		append(&kids, c)
	}
	if len(kids) == 0 do return 0, false
	rev := is_reversed(s)
	first := kids[len(kids) - 1] if rev else kids[0] // the one nearest the writing mode's start
	if main_axis(s) == 0 {
		line := content
		// % heights: the box's own height is all that is known before it is arranged.
		ref: f32 = -1
		if _, ok := definite_size(lay_box(ui, i), 1, -1); ok do ref = content
		// Its baseline-aligned items' shared baseline.
		shared, has := f32(0), false
		if wraps(s) {
			// Its first line's size too, from the same baselines (asked for
			// twice at each level, nested rows would take exponential time).
			line = 0
			group := NO_GROUP
			aboves := make([]f32, len(kids), context.temp_allocator)
			for c, k in kids {
				size := ui.nodes[c].fit[1]
				if aligns_baseline(&ui.nodes[c].style, s) {
					above, below := item_baseline(ui, c, size)
					aboves[k] = above
					group = {max(group[0], above), max(group[1], below)}
				} else {
					mb, ma := margins(lay_box(ui, c), 1)
					line = max(line, size + mb + ma)
				}
			}
			line = max(line, group[0] + group[1])
			for c, k in kids do if aligns_baseline(&ui.nodes[c].style, s) {
				above := aboves[k]
				if size := cross_size(ui, c, line, ref); size != ui.nodes[c].fit[1] do above, _ = item_baseline(ui, c, size)
				shared, has = max(shared, above), true
			}
		} else do for c in kids do if aligns_baseline(&ui.nodes[c].style, s) {
			above, _ := item_baseline(ui, c, cross_size(ui, c, line, ref))
			shared, has = max(shared, above), true
		}
		if has do return top + shared, true
		// Else its first item's, where its alignment puts it.
		c := first
		cb := lay_box(ui, c)
		mb, ma := margins(cb, 1)
		size := cross_size(ui, c, line, ref)
		at := mb
		#partial switch cross_align(&ui.nodes[c].style, s) {
		case .Center: at = mb + (line - mb - ma - size) / 2
		case .End:    at = line - ma - size
		}
		bl, ok := first_baseline(ui, c, size)
		return top + at + (bl if ok else size), true
	}
	// A column: its first item, after justify-content (fit sizes: items
	// that grow or auto margins take the free space, leaving it at the start).
	gap := gap_along(ui, s, 1, content)
	used := gap * f32(len(kids) - 1)
	grows := false
	for c in kids {
		mb, ma := margins(lay_box(ui, c), 1)
		used += ui.nodes[c].fit[1] + mb + ma
		ab, aa := margin_autos(lay_box(ui, c), 1)
		grows ||= ui.nodes[c].style.flex_grow > 0 || ab || aa
	}
	c := first
	mb, _ := margins(lay_box(ui, c), 1)
	size := ui.nodes[c].fit[1]
	at := mb
	if !grows {
		start, between := distribute(justify_distribution(s.justify), content - used, len(kids), gap, rev)
		// Reversed, the items run up from the end and it is the last.
		at = content - start - used - (between - gap) * f32(len(kids) - 1) + mb if rev else start + mb
	}
	bl, ok := first_baseline(ui, c, size)
	return top + at + (bl if ok else size), true
}

// Item `c`'s height across a flex row's line `line` tall (as place_aligned
// sizes it); percentages of `ref`.
@(private)
cross_size :: proc(ui: ^UI, c: u32, line, ref: f32) -> f32 {
	cb := lay_box(ui, c)
	mb, ma := margins(cb, 1)
	return used_size(ui, c, cb, 1, line - mb - ma, ref, stretches(ui, c, cb, 1))
}

// A grid's first baseline: its first row's baseline-aligned items' shared
// one, else its first item's in that row (by column), from the row's start.
@(private, optimization_mode = "favor_size")
grid_baseline :: proc(ui: ^UI, i: u32, top, content: f32) -> (f32, bool) {
	s := &ui.nodes[i].style
	first: u32
	shared, has := f32(0), false
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		cs := &ui.nodes[c].style
		if cs.display == .None || out_of_flow(cs) || ui.nodes[c].grid_area[1][0] != 0 do continue
		if first == 0 || ui.nodes[c].grid_area[0][0] < ui.nodes[first].grid_area[0][0] do first = c
		if aligns_baseline(cs, s) {
			above, _ := item_baseline(ui, c, ui.nodes[c].fit[1])
			shared, has = max(shared, above), true
		}
	}
	if has do return top + shared, true
	if first == 0 do return 0, false
	mb, _ := margins(lay_box(ui, first), 1)
	size := ui.nodes[first].fit[1]
	bl, ok := first_baseline(ui, first, size)
	return top + mb + (bl if ok else size), true
}

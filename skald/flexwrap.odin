package skald

import "base:intrinsics"

// Multi-line flex containers (`flex-wrap: wrap | wrap-reverse`). Items break
// into lines where the next one would overflow the main size; each line
// flexes and justifies on its own; lines stack along the cross axis, sized
// by their tallest item and spread by `align-content`, and items align
// within their line. Layout runs one axis at a time, so a row's lines are
// broken in the width pass (arrange_main) and a column's at measure time,
// from its items' heights at their preferred widths: a column wraps only
// against a definite height (or max-height), as in CSS.

@(private)
wraps :: #force_inline proc(s: ^Style) -> bool {
	return s.wrap != .No_Wrap
}

@(private)
cross_gap :: proc(ui: ^UI, s: ^Style, ref: f32) -> f32 {
	return gap_along(ui, s, 1 - main_axis(s), ref)
}

// Splits flex items (in order) into lines that fit `avail` along the main
// axis, by hypothetical size plus margins and gaps; each line takes one
// item at least. Records each item's line.
@(private)
break_flex_lines :: proc(ui: ^UI, items: []Flex_Item, gap, avail: f32) -> [][2]int {
	out := make([dynamic][2]int, context.temp_allocator)
	start := 0
	used: f32 = 0
	for it, k in items {
		need := it.hyp + it.before + it.after
		if k > start && used + gap + need > avail + 0.01 {
			append(&out, [2]int{start, k})
			start, used = k, 0
		}
		used += need if k == start else gap + need
	}
	if len(items) > 0 do append(&out, [2]int{start, len(items)})
	for r, line in out do for k in r[0] ..< r[1] do ui.nodes[items[k].node].flex_line = u16(line)
	return out[:]
}

// A column that wraps: breaks its items into lines against its definite
// height, from their heights at their preferred widths (measured here, at
// measure time, so the width pass knows the lines). Returns the lines'
// total width and the widest item (the minimum).
@(private, optimization_mode = "favor_size")
column_lines :: proc(ui: ^UI, i: u32) -> (content, min_content: f32) {
	s := &ui.nodes[i].style
	avail, from := own_content_size(lay_box(ui, i), 1)
	definite := from == SIZE_OWN || from == SIZE_MAX
	widths := make([dynamic]f32, context.temp_allocator)
	gap := gap_along(ui, s, 1, avail if definite else -1)
	line: u16 = 0
	used: f32 = 0
	first := true
	for c in ordered_children(ui, i) {
		cs := &ui.nodes[c].style
		if cs.display == .None || out_of_flow(cs) do continue
		// (A width other than the last layout's: its height is measured again.)
		if !ui.lay_all && ui.nodes[c].rect.w != ui.nodes[c].fit[0] do lay_add(ui, c, {.Width})
		ui.nodes[c].rect.w = ui.nodes[c].fit[0]
		// Its descendants' widths follow from that width (text wraps at
		// them), as the width pass will lay them out.
		arrange(ui, c, 0)
		h := measure(ui, c, 1)
		// A flex-basis or a percentage height resolves against the
		// container's definite height.
		ref := avail if definite else -1
		cb := lay_box(ui, c)
		basis, has_basis := box_size(cb, cs.flex_basis, 1, ref)
		height := size_prop(cb, 1)
		if !has_basis && (height.unit == .Percent || height.unit == .Calc) do basis, has_basis = box_size(cb, height, 1, ref)
		if has_basis do h = max(basis, edge_along(cb, 1))
		if lo, ok := box_size(cb, min_prop(cb, 1), 1, ref); ok do h = max(h, lo)
		if hi, ok := box_size(cb, max_prop(cb, 1), 1, ref); ok do h = min(h, max(hi, edge_along(cb, 1)))
		b, a := margins(cb, 1)
		need := h + b + a
		if !first && definite && used + gap + need > avail + 0.01 {
			line += 1
			used = 0
			first = true
		}
		used += need if first else gap + need
		first = false
		ui.nodes[c].flex_line = line
		bx, ax := margins(cb, 0)
		w := ui.nodes[c].fit[0] + bx + ax
		for len(widths) <= int(line) do append(&widths, 0)
		widths[line] = max(widths[line], w)
		min_content = max(min_content, ui.nodes[c].content_fit[0] + bx + ax)
	}
	for w in widths do content += w
	if len(widths) > 1 do content += gap_along(ui, s, 0, -1) * f32(len(widths) - 1)
	return
}

// A wrapping column's main length: its longest line (the lines were broken
// at measure time, column_lines), not all its items end to end.
@(private)
column_length :: proc(ui: ^UI, i: u32) -> f32 {
	s := &ui.nodes[i].style
	sums := make([dynamic]f32, context.temp_allocator)
	counts := make([dynamic]int, context.temp_allocator)
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		cs := &ui.nodes[c].style
		if cs.display == .None || out_of_flow(cs) do continue
		line := int(ui.nodes[c].flex_line)
		for len(sums) <= line {
			append(&sums, 0)
			append(&counts, 0)
		}
		b, a := margins(lay_box(ui, c), 1)
		sums[line] += ui.nodes[c].fit[1] + b + a
		counts[line] += 1
	}
	longest: f32
	for sum, line in sums do longest = max(longest, sum + gap_along(ui, s, 1, -1) * f32(max(counts[line] - 1, 0)))
	return longest
}

// A wrapping container's lines along its cross axis: each as large as its
// largest item (preferred size plus margins), together with the gaps.
@(private)
measure_lines_cross :: proc(ui: ^UI, i: u32, axis: int) -> (content, min_content: f32) {
	sizes, mins := line_sizes(ui, i, axis)
	for k in 0 ..< len(sizes) {
		content += sizes[k]
		min_content += mins[k]
	}
	if len(sizes) > 1 {
		g := cross_gap(ui, &ui.nodes[i].style, -1) * f32(len(sizes) - 1)
		content += g
		min_content += g
	}
	return
}

// Each line's size along `axis`, as large as its largest item (preferred
// size plus margins, or what its baseline group reaches), and its minimum.
@(private)
line_sizes :: proc(ui: ^UI, i: u32, axis: int) -> (sizes, mins: []f32) {
	if intrinsics.expect(ui.vertical_inner == 0, true) do return line_sizes_in(ui, i, axis, true)
	return line_sizes_in(ui, i, axis, false)
}

// line_sizes in a pass known to be outside vertical boxes (`H`) or any
// pass (lay_box_in).
@(private)
line_sizes_in :: proc(ui: ^UI, i: u32, axis: int, $H: bool) -> (sizes, mins: []f32) {
	count := 0
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		cs := &ui.nodes[c].style
		if cs.display == .None || out_of_flow(cs) do continue
		count = max(count, int(ui.nodes[c].flex_line) + 1)
	}
	sizes = make([]f32, count, context.temp_allocator)
	mins = make([]f32, count, context.temp_allocator)
	// A line's baseline group: what reaches above and below its baseline.
	groups: [][2]f32
	s := &ui.nodes[i].style
	if baseline_axis(ui, i, axis) do groups = make([][2]f32, count, context.temp_allocator)
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		cs := &ui.nodes[c].style
		if cs.display == .None || out_of_flow(cs) do continue
		b, a := margins(lay_box_in(ui, c, H), axis)
		k := ui.nodes[c].flex_line
		if groups != nil && aligns_baseline(cs, s) {
			above, below := item_baseline(ui, c, ui.nodes[c].fit[axis])
			groups[k] = {max(groups[k][0], above), max(groups[k][1], below)}
			continue
		}
		sizes[k] = max(sizes[k], ui.nodes[c].fit[axis] + b + a)
		mins[k] = max(mins[k], ui.nodes[c].content_fit[axis] + b + a)
	}
	for g, k in groups {
		sizes[k] = max(sizes[k], g[0] + g[1])
		mins[k] = max(mins[k], g[0] + g[1])
	}
	return
}

// The cross axis of a wrapping container: line sizes, align-content, then
// each item aligned within its line (wrap-reverse stacks lines from the end).
@(private)
arrange_lines_cross :: proc(ui: ^UI, i: u32, axis: int, origin, avail: f32) {
	s := &ui.nodes[i].style
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if ui.nodes[c].style.display == .None do hide_subtree(ui, c, axis, origin)
	}
	sizes, _ := line_sizes(ui, i, axis)
	n := len(sizes)
	if n == 0 do return
	gap := cross_gap(ui, s, avail)
	total := gap * f32(n - 1)
	for sz in sizes do total += sz
	free := avail - total
	if s.align_content == .Stretch && free > 0 do for &sz in sizes do sz += free / f32(n)
	start, between := distribute(s.align_content, free, n, gap)
	pos := make([]f32, n, context.temp_allocator)
	p := origin + start
	for k in 0 ..< n {
		pos[k] = p
		p += sizes[k] + between
	}
	if s.wrap == .Wrap_Reverse do for k in 0 ..< n do pos[k] = origin + avail - (pos[k] - origin) - sizes[k]
	shared := make([]f32, n, context.temp_allocator)
	line_baselines(ui, i, axis, sizes, shared)
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		cs := &ui.nodes[c].style
		if cs.display == .None || out_of_flow(cs) do continue
		k := ui.nodes[c].flex_line
		place_cross(ui, c, s, axis, pos[k], sizes[k], avail, shared[k]) // % sizes are of the container, not the line
	}
}

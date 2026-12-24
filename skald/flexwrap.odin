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
	for r, line in out do for k in r[0] ..< r[1] do ui.nodes[items[k].node].flex_line = u32(line)
	return out[:]
}

// A column that wraps: breaks its items into lines against its definite
// height, from their heights at their preferred widths, within its own width
// when it has one (measured here, at measure time, so the width pass knows
// the lines). Returns the lines'
// total width and the widest item (the minimum).
@(private, optimization_mode = "favor_size")
column_lines :: proc(ui: ^UI, i: u32) -> (content, min_content: f32) {
	s := ui.nodes[i].style
	avail, from := own_content_size(lay_box(ui, i), 1)
	definite := from == SIZE_OWN || from == SIZE_MAX
	room, width_from := own_content_size(lay_box(ui, i), 0)
	has_width := width_from == SIZE_OWN || width_from == SIZE_MAX
	widths := make([dynamic]f32, context.temp_allocator)
	gap := gap_along(ui, s, 1, avail if definite else -1)
	line: u32 = 0
	used: f32 = 0
	first := true
	for c in ordered_children(ui, i) {
		cs := ui.nodes[c].style
		if cs.display == .None || out_of_flow(cs) do continue
		bx, ax := margins(lay_box(ui, c), 0)
		w := ui.nodes[c].fit[0]
		if has_width do w = clamp_size(lay_box(ui, c), 0, -1, fit_content(ui, c, 0, room - bx - ax))
		// (A width other than the last layout's: its height is measured again.)
		if !ui.lay_all && ui.nodes[c].box.w != w {
			lay_add(ui, c, {.Width})
			lay_note(ui, c, ui.nodes[c].box)
		}
		ui.nodes[c].box.w = w
		// Its descendants' widths follow from that width (text wraps at
		// them), as the width pass will lay them out.
		arrange(ui, c, 0)
		measure(ui, c, 1)
		// A flex-basis or a percentage height resolves against the
		// container's definite height.
		it := flex_item(ui, c, 1, avail, avail if definite else -1, false)
		need := it.hyp + it.before + it.after
		if !first && definite && used + gap + need > avail + 0.01 {
			line += 1
			used = 0
			first = true
		}
		used += need if first else gap + need
		first = false
		ui.nodes[c].flex_line = line
		w = ui.nodes[c].fit[0] + bx + ax
		for len(widths) <= int(line) do append(&widths, 0)
		widths[line] = max(widths[line], w)
		least, _ := min_contribution(ui, c, 0)
		min_content = max(min_content, least + bx + ax)
	}
	for w in widths do content += w
	if len(widths) > 1 do content += gap_along(ui, s, 0, -1) * f32(len(widths) - 1)
	return
}

// A wrapping column's main length: its longest line (the lines were broken
// at measure time, column_lines), not all its items end to end; and the
// longest line's minimum.
@(private)
column_length :: proc(ui: ^UI, i: u32) -> (longest, longest_min: f32) {
	s := ui.nodes[i].style
	sums := make([dynamic][2]f32, context.temp_allocator)
	counts := make([dynamic]int, context.temp_allocator)
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		cs := ui.nodes[c].style
		if cs.display == .None || out_of_flow(cs) do continue
		line := int(ui.nodes[c].flex_line)
		for len(sums) <= line {
			append(&sums, [2]f32{})
			append(&counts, 0)
		}
		b, a := margins(lay_box(ui, c), 1)
		least, _ := min_contribution(ui, c, 1)
		sums[line] += {ui.nodes[c].fit[1], least} + b + a
		counts[line] += 1
	}
	for sum, line in sums {
		gaps := gap_along(ui, s, 1, -1) * f32(max(counts[line] - 1, 0))
		longest, longest_min = max(longest, sum[0] + gaps), max(longest_min, sum[1] + gaps)
	}
	return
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
		g := cross_gap(ui, ui.nodes[i].style, -1) * f32(len(sizes) - 1)
		content += g
		min_content += g
	}
	return
}

// Each line's size along `axis`, as large as its largest item (preferred
// size plus margins, or what its baseline group reaches), and its minimum.
// Arranging, the container is `avail` px across: along the inline axis items
// are no wider than fits it, and percentages are of `ref` (-1: unknown).
@(private)
line_sizes :: proc(ui: ^UI, i: u32, axis: int, avail: f32 = -1, ref: f32 = -1) -> (sizes, mins: []f32) {
	if intrinsics.expect(ui.vertical_inner == 0, true) do return line_sizes_in(ui, i, axis, avail, ref, true)
	return line_sizes_in(ui, i, axis, avail, ref, false)
}

// line_sizes in a pass known to be outside vertical boxes (`H`) or any
// pass (lay_box_in).
@(private)
line_sizes_in :: proc(ui: ^UI, i: u32, axis: int, avail, ref: f32, $H: bool) -> (sizes, mins: []f32) {
	count := 0
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		cs := ui.nodes[c].style
		if cs.display == .None || out_of_flow(cs) do continue
		count = max(count, int(ui.nodes[c].flex_line) + 1)
	}
	sizes = make([]f32, count, context.temp_allocator)
	mins = make([]f32, count, context.temp_allocator)
	// A line's baseline group: what reaches above and below its baseline.
	groups: [][2]f32
	s := ui.nodes[i].style
	if baseline_axis(ui, i, axis) {
		groups = make([][2]f32, count, context.temp_allocator)
		for &g in groups do g = NO_GROUP
	}
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		cs := ui.nodes[c].style
		if cs.display == .None || out_of_flow(cs) do continue
		cb := lay_box_in(ui, c, H)
		b, a := margins(cb, axis)
		k := ui.nodes[c].flex_line
		size := ui.nodes[c].fit[axis]
		if avail >= 0 {
			if v, ok := definite_size(cb, axis, ref); ok {
				size = v
			} else if axis == 0 && (intrinsic(size_prop(cb, axis)) == 0 || intrinsic(size_prop(cb, axis)) == INTRINSIC_FIT) {
				size = fit_content(ui, c, axis, avail - b - a)
			}
			size = clamp_size(cb, axis, ref, size)
		}
		if groups != nil && aligns_baseline(cs, s) {
			above, below := item_baseline(ui, c, size)
			groups[k] = {max(groups[k][0], above), max(groups[k][1], below)}
			continue
		}
		sizes[k] = max(sizes[k], size + b + a)
		least, _ := min_contribution_in(ui, c, axis, H)
		mins[k] = max(mins[k], least + b + a)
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
	s := ui.nodes[i].style
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if ui.nodes[c].style.display == .None do hide_subtree(ui, c, axis, origin)
	}
	ref := percent_basis(ui, i, axis, avail)
	sizes, _ := line_sizes(ui, i, axis, avail, ref)
	n := len(sizes)
	if n == 0 do return
	gap := cross_gap(ui, s, ref)
	total := gap * f32(n - 1)
	for sz in sizes do total += sz
	free := avail - total
	if s.align_content == .Stretch && free > 0 do for &sz in sizes do sz += free / f32(n)
	start, between := distribute(s.align_content, free, n, gap, s.wrap == .Wrap_Reverse)
	pos := make([]f32, n, context.temp_allocator)
	p := origin + start
	for k in 0 ..< n {
		pos[k] = p
		p += sizes[k] + between
	}
	if s.wrap == .Wrap_Reverse do for k in 0 ..< n do pos[k] = origin + avail - (pos[k] - origin) - sizes[k]
	shared := make([]f32, n, context.temp_allocator)
	line_baselines(ui, i, axis, sizes, shared, ref)
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		cs := ui.nodes[c].style
		if cs.display == .None || out_of_flow(cs) do continue
		k := ui.nodes[c].flex_line
		place_cross(ui, c, s, axis, pos[k], sizes[k], ref, shared[k]) // % sizes are of the container, not the line
	}
}

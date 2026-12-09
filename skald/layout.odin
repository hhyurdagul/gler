package skald

import "base:runtime"

// Single-line flexbox. Sizes are border-box. Percentages resolve against the
// parent's content box. The automatic minimum size of an item is its content
// size, so text never shrinks below its width.

@(private)
layout_tree :: proc(ui: ^UI) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	measure(ui, ui.root)
	ui.nodes[ui.root].rect = {0, 0, ui.size.x, ui.size.y}
	arrange(ui, ui.root)
	scroll_pass(ui, ui.root, {})
}

@(private)
is_container :: #force_inline proc(k: Kind) -> bool {
	return k == .Root || k == .Col || k == .Row
}

// Padding plus border, horizontal and vertical.
@(private)
edge_sum :: proc(s: ^Style) -> [2]f32 {
	return {
		s.padding[1] + s.padding[3] + s.border_width[1] + s.border_width[3],
		s.padding[0] + s.padding[2] + s.border_width[0] + s.border_width[2],
	}
}

// Margins before and after along `axis` (0 = x, 1 = y).
@(private)
margins :: proc(s: ^Style, axis: int) -> (before, after: f32) {
	if axis == 0 do return s.margin[3], s.margin[1]
	return s.margin[0], s.margin[2]
}

@(private)
main_gap :: proc(s: ^Style) -> f32 {
	return s.gap[1] if s.direction == .Row else s.gap[0]
}

@(private)
size_prop :: proc(s: ^Style, axis: int) -> Length {
	return s.width if axis == 0 else s.height
}

@(private)
min_prop :: proc(s: ^Style, axis: int) -> Length {
	return s.min_width if axis == 0 else s.min_height
}

@(private)
max_prop :: proc(s: ^Style, axis: int) -> Length {
	return s.max_width if axis == 0 else s.max_height
}

// Resolves a size. `ref` < 0 means the percentage basis is unknown.
@(private)
resolve :: proc(l: Length, ref: f32) -> (f32, bool) {
	switch l.unit {
	case .Px:
		return l.value, true
	case .Percent:
		if ref >= 0 do return l.value * ref / 100, true
	case .Auto, .Em:
	}
	return 0, false
}

// Bottom-up: content-based and preferred border-box sizes.
@(private)
measure :: proc(ui: ^UI, i: u32) -> [2]f32 {
	s := ui.nodes[i].style
	// `content` is the preferred size of the content; `min_content` the size
	// below which it would overflow (the automatic minimum, `content_fit`).
	// They differ when a scroll container is inside: its content scrolls, so
	// it adds only its edges to the minimum.
	content, min_content: [2]f32
	if is_container(ui.nodes[i].kind) {
		main := 0 if s.direction == .Row else 1
		cross := 1 - main
		count := 0
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			cs := ui.nodes[c].style
			if cs.display == .None do continue
			size := measure(ui, c)
			min_size := [2]f32{min(ui.nodes[c].content_fit.x, size.x), min(ui.nodes[c].content_fit.y, size.y)}
			for axis in 0 ..< 2 {
				if _, ok := resolve(size_prop(&cs, axis), -1); ok do min_size[axis] = size[axis]
				lo, has_lo := resolve(min_prop(&cs, axis), -1)
				if cs.overflow[axis] != .Visible do min_size[axis] = max(edge_sum(&cs)[axis], lo)
				if has_lo do min_size[axis] = max(min_size[axis], lo)
			}
			mb, ma := margins(&cs, main)
			cb, ca := margins(&cs, cross)
			content[main] += size[main] + mb + ma
			content[cross] = max(content[cross], size[cross] + cb + ca)
			min_content[main] += min_size[main] + mb + ma
			min_content[cross] = max(min_content[cross], min_size[cross] + cb + ca)
			count += 1
		}
		if count > 1 {
			content[main] += main_gap(&s) * f32(count - 1)
			min_content[main] += main_gap(&s) * f32(count - 1)
		}
	} else if ui.nodes[i].kind == .Input {
		// One line tall; the value scrolls inside, so it never widens the box.
		content = {0, measure_text(ui, "", &s).y}
		ui.nodes[i].text_size = content
		min_content = content
	} else {
		content = measure_text(ui, ui.nodes[i].text, &s)
		ui.nodes[i].text_size = content
		min_content = content
	}
	edges := edge_sum(&s)
	size := content + edges
	ui.nodes[i].content_fit = min_content + edges
	for axis in 0 ..< 2 {
		if v, ok := resolve(size_prop(&s, axis), -1); ok do size[axis] = max(v, edges[axis])
		if v, ok := resolve(max_prop(&s, axis), -1); ok do size[axis] = min(size[axis], v)
		if v, ok := resolve(min_prop(&s, axis), -1); ok do size[axis] = max(size[axis], v)
	}
	ui.nodes[i].fit = size
	return size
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
	frozen:     bool,
}

// Top-down: places the children of `i` inside its (already set) rect.
@(private)
arrange :: proc(ui: ^UI, i: u32) {
	if !is_container(ui.nodes[i].kind) do return
	s := ui.nodes[i].style
	r := ui.nodes[i].rect
	bw, pd := s.border_width, s.padding
	content := Rect {
		r.x + bw[3] + pd[3],
		r.y + bw[0] + pd[0],
		max(0, r.w - bw[1] - bw[3] - pd[1] - pd[3]),
		max(0, r.h - bw[0] - bw[2] - pd[0] - pd[2]),
	}
	main := 0 if s.direction == .Row else 1
	cross := 1 - main
	origin := [2]f32{content.x, content.y}
	avail := [2]f32{content.w, content.h}

	items := make([dynamic]Flex_Item, context.temp_allocator)
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		cs := ui.nodes[c].style
		if cs.display == .None {
			hide_subtree(ui, c, origin)
			continue
		}
		fit := ui.nodes[c].fit
		content_fit := ui.nodes[c].content_fit
		edges := edge_sum(&cs)[main]
		it := Flex_Item{node = c, grow = cs.flex_grow, shrink = cs.flex_shrink}
		it.before, it.after = margins(&cs, main)

		explicit, has_explicit := resolve(size_prop(&cs, main), avail[main])
		if b, ok := resolve(cs.flex_basis, avail[main]); ok {
			it.base = b
		} else if has_explicit {
			it.base = explicit
		} else {
			it.base = fit[main]
		}
		it.base = max(it.base, edges)
		if v, ok := resolve(min_prop(&cs, main), avail[main]); ok {
			it.lo = v
		} else if cs.overflow[main] != .Visible {
			it.lo = 0 // a scroll container's automatic minimum (CSS)
		} else {
			it.lo = min(content_fit[main], explicit) if has_explicit else content_fit[main]
		}
		it.lo = max(it.lo, edges)
		it.hi = max(f32)
		if v, ok := resolve(max_prop(&cs, main), avail[main]); ok do it.hi = max(v, it.lo)
		it.hyp = clamp(it.base, it.lo, it.hi)
		append(&items, it)
	}

	n := len(items)
	gap := main_gap(&s)
	fixed := gap * f32(max(n - 1, 0))
	for it in items do fixed += it.before + it.after
	resolve_flexible(items[:], avail[main] - fixed)

	used := fixed
	for it in items do used += it.size
	left := avail[main] - used
	start, between: f32 = 0, gap
	switch s.justify {
	case .Start:
	case .End:
		start = left
	case .Center:
		start = left / 2
	case .Space_Between:
		if n > 1 && left > 0 do between += left / f32(n - 1)
	case .Space_Around:
		if left > 0 {
			start = left / f32(n) / 2
			between += left / f32(n)
		}
	case .Space_Evenly:
		if left > 0 {
			start = left / f32(n + 1)
			between += left / f32(n + 1)
		}
	}

	pos := origin[main] + start
	for it in items {
		c := it.node
		cs := ui.nodes[c].style
		cb, ca := margins(&cs, cross)
		edges := edge_sum(&cs)[cross]
		align := cs.align_self if cs.align_self != .Auto else s.align_items

		csize: f32
		if v, ok := resolve(size_prop(&cs, cross), avail[cross]); ok {
			csize = v
		} else if align == .Stretch {
			csize = avail[cross] - cb - ca
		} else {
			csize = ui.nodes[c].fit[cross]
		}
		if v, ok := resolve(max_prop(&cs, cross), avail[cross]); ok do csize = min(csize, v)
		if v, ok := resolve(min_prop(&cs, cross), avail[cross]); ok do csize = max(csize, v)
		csize = max(csize, edges)

		cpos: f32
		switch align {
		case .Auto, .Start, .Stretch:
			cpos = origin[cross] + cb
		case .Center:
			cpos = origin[cross] + cb + (avail[cross] - cb - ca - csize) / 2
		case .End:
			cpos = origin[cross] + avail[cross] - ca - csize
		}

		pos += it.before
		box: [4]f32
		box[main] = pos
		box[cross] = cpos
		box[2 + main] = it.size
		box[2 + cross] = csize
		ui.nodes[c].rect = Rect{box[0], box[1], box[2], box[3]}
		pos += it.size + it.after + between
		arrange(ui, c)
	}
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

	for _ in 0 ..= len(items) {
		used: f32
		active := false
		for it in items {
			used += it.size if it.frozen else it.base
			if !it.frozen do active = true
		}
		if !active do break
		free := space - used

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

@(private)
hide_subtree :: proc(ui: ^UI, i: u32, at: [2]f32) {
	ui.nodes[i].rect = Rect{at.x, at.y, 0, 0}
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do hide_subtree(ui, c, at)
}

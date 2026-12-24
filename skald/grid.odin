package skald

// CSS Grid: `display: grid` on a container kind. Tracks come from
// grid-template-* (lengths, %, fr, auto, min-content, max-content,
// minmax(), fit-content(), repeat() with a count or auto-fill/auto-fit,
// [line names]) and grid-template-areas; items are placed by grid-row /
// grid-column lines, spans, names and areas, the rest auto-placed
// (grid-auto-flow, dense) into implicit tracks sized by grid-auto-*.

// --- track sizing -----------------------------------------------------------

// Track length `l` (a size, a minmax() bound, a fit-content() limit) of
// grid container style `s` in px, percentages of `ref` (-1: indefinite,
// then not resolved). Track lists are shared parsed values, not computed
// per element, so their em resolve here against the container's font size,
// rem against the root's, viewport units against the window, and a calc()
// with all of them.
@(private)
track_px :: proc(ui: ^UI, s: ^Style, l: Length, ref: f32) -> (f32, bool) {
	vw, vh := ui.units.viewport.x, ui.units.viewport.y
	#partial switch l.unit {
	case .Em:   return em_px(l.value, s.font_size), true
	case .Rem:  return em_px(l.value, ui.units.root_font), true
	case .Vw:   return clamp_length(l.value * vw / 100), true
	case .Vh:   return clamp_length(l.value * vh / 100), true
	case .Vmin: return clamp_length(l.value * min(vw, vh) / 100), true
	case .Vmax: return clamp_length(l.value * max(vw, vh) / 100), true
	case .Calc:
		if ref < 0 && calc_has_pct(ui, l) do return 0, false
		return calc_value(ui, l, {ref = max(ref, 0), fs = s.font_size, root = ui.units.root_font, viewport = ui.units.viewport}), true
	}
	return resolve(ui, l, ref)
}

@(private)
Track_State :: struct {
	tr:        Grid_Track,
	base:      f32,
	limit:     f32, // growth limit, -1: infinite
	fit:       f32, // fit-content(L)'s L, -1: none
	collapsed: bool,
	growable:  bool, // infinitely growable (CSS Grid 11.5), for one step
	planned:   f32,  // a step's planned increase, -1: no item reached it
	incr:      f32,  // an item's increase within a step
}

// An in-flow item's contributions along a grid axis (margins included):
// its minimum, min-content and max-content contributions (CSS Grid 11.5).
@(private)
Contrib :: struct {
	lo, hi:      int, // its tracks
	min, mc, mx: f32,
	flex:        bool, // it spans a flexible track
}

// The steps of CSS Grid 11.5 that size tracks for a group of items: base
// sizes for minimum, min-content and max-content contributions, then growth
// limits for min-content and max-content contributions.
@(private)
Size_Step :: enum u8 {
	Intrinsic_Min,
	Content_Min,
	Max_Content_Min,
	Intrinsic_Max,
	Max_Content_Max,
}

// A track taking a share of space, up to `room` (INF: no limit).
@(private)
Share :: struct {
	k:         int,
	room, got: f32,
}

@(private)
INF :: max(f32)

// Shares `space` out equally among `takers` (sorted by room, smallest
// first), none past its room: water-filling, as CSS Grid distributes space
// to tracks freezing each at its limit. Returns what is left.
@(private)
share_equally :: proc(takers: []Share, space: f32) -> f32 {
	space := space
	left := 0
	for s in takers do if s.room > 0 do left += 1
	for &s in takers {
		if s.room <= 0 do continue
		d := min(space / f32(left), s.room)
		s.got += d
		space -= d
		left -= 1
	}
	return space
}

@(private)
share_less :: proc(a, b: Share) -> bool {return a.room < b.room}

// The tracks a step grows: intrinsic minimums; min-content and
// max-content minimums; max-content minimums; intrinsic maximums;
// max-content (and auto, fit-content) maximums.
@(private)
step_grows :: proc(t: ^Track_State, step: Size_Step) -> bool {
	switch step {
	case .Intrinsic_Min:   return t.tr.min.kind != .Length
	case .Content_Min:     return t.tr.min.kind == .Min_Content || t.tr.min.kind == .Max_Content
	case .Max_Content_Min: return t.tr.min.kind == .Max_Content
	case .Intrinsic_Max:   return intrinsic_max(t)
	case .Max_Content_Max: return t.tr.fit || t.tr.max.kind == .Auto || t.tr.max.kind == .Max_Content
	}
	return false
}

@(private)
intrinsic_max :: proc(t: ^Track_State) -> bool {
	return t.tr.fit || (t.tr.max.kind != .Length && t.tr.max.kind != .Fr)
}

// The tracks among those a base-size step grows that grow past their
// limits once all are at them (CSS Grid 11.5.1; none: all of them).
@(private)
step_grows_beyond :: proc(t: ^Track_State, step: Size_Step) -> bool {
	#partial switch step {
	case .Intrinsic_Min, .Content_Min: return intrinsic_max(t)
	case .Max_Content_Min:             return t.tr.fit || t.tr.max.kind == .Auto || t.tr.max.kind == .Max_Content
	}
	return false
}

// The growth limit, its base size while infinite.
@(private)
definite_limit :: #force_inline proc(t: ^Track_State) -> f32 {
	return t.limit if t.limit >= 0 else t.base
}

// How much more a step may give track `t` before it reaches its limit: a
// base size its growth limit; a growth limit nothing unless infinite or
// infinitely growable (`enforce` false: in any case), then its
// fit-content() argument if any.
@(private)
growth_potential :: proc(t: ^Track_State, step: Size_Step, enforce: bool) -> f32 {
	if step < .Intrinsic_Max {
		if t.limit < 0 do return INF
		return max(t.limit - t.base - t.incr, 0)
	}
	if enforce && t.limit >= 0 && !t.growable do return 0
	if t.fit >= 0 do return max(t.fit - definite_limit(t) - t.incr, 0)
	return INF
}

// One step of CSS Grid 11.5 for a group of items (`flex`: those spanning
// flexible tracks, which grow only those, by their flex factors): each item
// spreads what its contribution needs beyond the tracks it spans over the
// tracks the step grows (11.5.1), and each track grows by the most any item
// asked of it.
@(private)
accommodate :: proc(tracks: []Track_State, items: []Contrib, step: Size_Step, flex: bool, gap: f32, grow, beyond: ^[dynamic]int, takers: ^[dynamic]Share) {
	for &t in tracks do t.planned = -1
	for ct in items {
		clear(grow)
		clear(beyond)
		spanned := gap * f32(ct.hi - ct.lo - 1)
		fr_sum: f32
		for k in ct.lo ..< ct.hi {
			t := &tracks[k]
			spanned += t.base if step < .Intrinsic_Max else definite_limit(t)
			if (flex && t.tr.max.kind != .Fr) || !step_grows(t, step) do continue
			if t.planned < 0 do t.planned = 0
			if flex do fr_sum += t.tr.max.fr
			append(grow, k)
			if step_grows_beyond(t, step) do append(beyond, k)
		}
		if len(grow) == 0 do continue
		want: f32
		switch step {
		case .Intrinsic_Min:                    want = ct.min
		case .Content_Min, .Intrinsic_Max:      want = ct.mc
		case .Max_Content_Min, .Max_Content_Max: want = ct.mx
		}
		extra := want - spanned
		if extra <= 0 do continue
		if flex && fr_sum > 0 {
			// Flexible tracks have no limit: shares by flex factor.
			for k in grow[:] do tracks[k].incr = extra * tracks[k].tr.max.fr / fr_sum
		} else {
			clear(takers)
			for k in grow[:] {
				tracks[k].incr = 0
				append(takers, Share{k = k, room = growth_potential(&tracks[k], step, true)})
			}
			sort_by(takers[:], share_less)
			extra = share_equally(takers[:], extra)
			for sh in takers do tracks[sh.k].incr = sh.got
			if extra > 0 {
				// Past the limits: base sizes without limit, growth limits up
				// to their fit-content() arguments.
				clear(takers)
				for k in (beyond[:] if len(beyond) > 0 else grow[:]) {
					append(takers, Share{k = k, room = INF if step < .Intrinsic_Max else growth_potential(&tracks[k], step, false)})
				}
				sort_by(takers[:], share_less)
				share_equally(takers[:], extra)
				for sh in takers do tracks[sh.k].incr += sh.got
			}
		}
		for k in grow[:] do tracks[k].planned = max(tracks[k].planned, tracks[k].incr)
	}
	for &t in tracks {
		t.growable = false
		if t.planned < 0 do continue
		switch step {
		case .Intrinsic_Min, .Content_Min, .Max_Content_Min:
			t.base += t.planned
			if t.limit >= 0 && t.limit < t.base do t.limit = t.base
		case .Intrinsic_Max:
			// A limit that was infinite may still grow in the next step.
			t.growable = t.limit < 0
			t.limit = definite_limit(&t) + t.planned
		case .Max_Content_Max:
			t.limit = definite_limit(&t) + t.planned
		}
	}
}

// Sizes the tracks of `axis` for content space `avail` (-1: indefinite);
// `min_content`: size for the container's minimum (its min-content width:
// no free space to grow into; a minimum height is a height like any other,
// from what the items add to it at least). Returns the sizes, and the auto-fit tracks that collapsed (no
// size, no gaps).
@(private)
size_tracks :: proc(ui: ^UI, i: u32, a: ^Grid_Axis, axis: int, avail: f32, min_content: bool) -> (out: []f32, collapsed: []bool) {
	s := &ui.nodes[i].style
	n := a.count
	narrowest := min_content && axis == 0
	tracks := make([]Track_State, n, context.temp_allocator)
	gap := gap_along(ui, s, axis, avail)
	ref := avail // % of the content box; indefinite: as auto
	for k in 0 ..< n {
		t := &tracks[k]
		t.tr = axis_track(a, k)
		t.fit = -1
		t.limit = -1
		if t.tr.min.kind == .Length {
			if v, ok := track_px(ui, s, t.tr.min.len, ref); ok {
				t.base = v
			} else {
				t.tr.min.kind = .Auto
			}
		}
		if t.tr.max.kind == .Length {
			v, ok := track_px(ui, s, t.tr.max.len, ref)
			switch {
			case ok && t.tr.fit: t.fit = v
			case ok:             t.limit = max(v, t.base)
			case:
				// An indefinite % is auto; fit-content(%) is minmax(auto, max-content).
				t.tr.max.kind = .Max_Content if t.tr.fit else .Auto
				t.tr.fit = false
			}
		}
	}
	// auto-fit: empty repeated tracks collapse.
	if a.list != nil && a.list.auto_fit && a.repeats > 0 {
		first := a.before + a.list.auto_at
		last := first + len(a.list.auto_tracks) * a.repeats
		used := make([]bool, n, context.temp_allocator)
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			cs := &ui.nodes[c].style
			if cs.display == .None || out_of_flow(cs) do continue
			ga := ui.nodes[c].grid_area[axis]
			for k in int(ga[0]) ..< int(ga[1]) do if k < n do used[k] = true
		}
		for k in first ..< last do if !used[k] {
			tracks[k].collapsed = true
			tracks[k].base, tracks[k].limit = 0, 0
		}
	}

	// Baseline-aligned items (rows only) share a baseline with those
	// starting in the same row: each adds the shim that aligns it to its
	// contributions (CSS Grid 11.5).
	shared: []f32
	if baseline_axis(ui, i, axis) {
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			cs := &ui.nodes[c].style
			k := int(ui.nodes[c].grid_area[axis][0])
			if cs.display == .None || out_of_flow(cs) || !aligns_baseline(cs, s) || k < 0 || k >= n do continue
			if shared == nil do shared = make([]f32, n, context.temp_allocator)
			above, _ := item_baseline(ui, c, ui.nodes[c].fit[axis])
			shared[k] = max(shared[k], above)
		}
	}

	// Item contributions (CSS Grid 11.5, with Skald's scrolling rule:
	// layout.odin, min_contribution), by span, those spanning flexible
	// tracks last.
	contribs := make([dynamic]Contrib, context.temp_allocator)
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		cs := &ui.nodes[c].style
		if cs.display == .None || out_of_flow(cs) do continue
		ga := ui.nodes[c].grid_area[axis]
		lo, hi := int(ga[0]), min(int(ga[1]), n)
		if hi <= lo do continue
		b, af := margins(lay_box(ui, c), axis)
		mc, content_min := min_contribution(ui, c, axis)
		mn := mc
		flex, auto_min, fixed_max := false, false, true
		span_max := gap * f32(hi - lo - 1)
		for k in lo ..< hi {
			t := &tracks[k]
			flex ||= t.tr.max.kind == .Fr
			auto_min ||= t.tr.min.kind == .Auto
			if t.tr.max.kind == .Length && !t.tr.fit {
				span_max += t.limit
			} else {
				fixed_max = false
			}
		}
		if content_min {
			// The automatic minimum (CSS Grid 6.6): none for an item that
			// spans no auto minimum, or flexible tracks and others, or that
			// clips; within
			// what tracks of fixed maximums leave it.
			cb := lay_box(ui, c)
			edges := edge_along(cb, axis)
			if min_prop(cb, axis).unit != .Auto {
				// min-width: 0 lets an item shrink below its content (a
				// percentage of the track counts as 0 here).
				least, _ := box_size(cb, min_prop(cb, axis), axis, -1)
				mn = max(least, edges)
			} else if !auto_min || (flex && hi - lo > 1) || overflow_along(cb, axis) != .Visible {
				mn = edges
			} else if fixed_max {
				mn = min(mn, max(span_max - b - af, edges))
			}
		}
		mx := max(ui.nodes[c].fit[axis], mc) if !min_content || narrowest else mc
		if shared != nil && aligns_baseline(cs, s) {
			above, _ := item_baseline(ui, c, ui.nodes[c].fit[axis])
			shim := shared[lo] - above
			mn, mc, mx = mn + shim, mc + shim, mx + shim
		}
		append(&contribs, Contrib{lo, hi, mn + b + af, mc + b + af, mx + b + af, flex})
	}
	sort_by(contribs[:], proc(x, y: Contrib) -> bool {
		if x.flex || y.flex do return !x.flex
		return x.hi - x.lo < y.hi - y.lo
	})
	grow := make([dynamic]int, context.temp_allocator)
	beyond := make([dynamic]int, context.temp_allocator)
	takers := make([dynamic]Share, context.temp_allocator)
	// Items not spanning flexible tracks, by span, step by step; then all
	// those spanning flexible tracks together, into those tracks' base sizes.
	g0 := 0
	for g0 < len(contribs) && !contribs[g0].flex {
		g1 := g0 + 1
		span := contribs[g0].hi - contribs[g0].lo
		for g1 < len(contribs) && !contribs[g1].flex && contribs[g1].hi - contribs[g1].lo == span do g1 += 1
		for step in Size_Step do accommodate(tracks, contribs[g0:g1], step, false, gap, &grow, &beyond, &takers)
		g0 = g1
	}
	if g0 < len(contribs) {
		for step in Size_Step.Intrinsic_Min ..= Size_Step.Max_Content_Min do accommodate(tracks, contribs[g0:], step, true, gap, &grow, &beyond, &takers)
	}
	for &t in tracks do if t.limit < 0 do t.limit = t.base

	gaps := gap * f32(max(visible_tracks(tracks) - 1, 0))
	// Maximize: free space grows the tracks toward their limits, equally
	// (indefinite: all the way; for the min-content: none).
	if !narrowest {
		if avail < 0 {
			for &t in tracks do t.base = t.limit
		} else {
			free := avail - gaps
			for t in tracks do free -= t.base
			if free > 0 {
				clear(&takers)
				for t, k in tracks do if t.limit > t.base do append(&takers, Share{k = k, room = t.limit - t.base})
				sort_by(takers[:], share_less)
				share_equally(takers[:], free)
				for sh in takers do tracks[sh.k].base += sh.got
			}
		}
	}

	// Flexible tracks.
	flex_sum: f32
	for t in tracks do if t.tr.max.kind == .Fr && !t.collapsed do flex_sum += t.tr.max.fr
	if flex_sum > 0 && !narrowest {
		fr: f32
		if avail >= 0 {
			// Find the fr size: tracks whose base exceeds their share drop out.
			inflexible := make([]bool, n, context.temp_allocator)
			for _ in 0 ..< n + 1 {
				leftover := avail - gaps
				sum: f32
				for t, k in tracks {
					if t.tr.max.kind == .Fr && !inflexible[k] && !t.collapsed {
						sum += t.tr.max.fr
					} else {
						leftover -= t.base
					}
				}
				fr = max(leftover, 0) / max(sum, 1)
				changed := false
				for t, k in tracks do if t.tr.max.kind == .Fr && !inflexible[k] && !t.collapsed && t.base > fr * t.tr.max.fr {
					inflexible[k] = true
					changed = true
				}
				if !changed do break
			}
		} else {
			// Indefinite: the largest fr that fits each flexible track's
			// own needs, and each item's that crosses flexible tracks.
			for t in tracks do if t.tr.max.kind == .Fr && !t.collapsed && t.tr.max.fr > 0 {
				fr = max(fr, t.base / max(t.tr.max.fr, 1))
			}
			for ct in contribs do if ct.flex {
				sum: f32
				fixed := gap * f32(ct.hi - ct.lo - 1)
				for k in ct.lo ..< ct.hi {
					if tracks[k].tr.max.kind == .Fr {
						sum += tracks[k].tr.max.fr
					} else {
						fixed += tracks[k].base
					}
				}
				if sum > 0 do fr = max(fr, (ct.mx - fixed) / max(sum, 1))
			}
		}
		for &t in tracks do if t.tr.max.kind == .Fr && !t.collapsed do t.base = max(t.base, fr * t.tr.max.fr)
	}

	out = make([]f32, n, context.temp_allocator)
	collapsed = make([]bool, n, context.temp_allocator)
	for t, k in tracks do out[k], collapsed[k] = t.base, t.collapsed
	// Stretch auto tracks (content-distribution normal/stretch).
	if avail >= 0 && !min_content && stretches_tracks(s, axis) {
		free := avail - gaps
		for v in out do free -= v
		autos := 0
		for t in tracks do if t.tr.max.kind == .Auto && !t.collapsed do autos += 1
		if free > 0 && autos > 0 {
			for t, k in tracks do if t.tr.max.kind == .Auto && !t.collapsed do out[k] += free / f32(autos)
		}
	}
	return
}

@(private)
visible_tracks :: proc(tracks: []Track_State) -> int {
	n := 0
	for t in tracks do if !t.collapsed do n += 1
	return n
}

// justify-content (columns) / align-content (rows) normal or stretch.
@(private)
stretches_tracks :: proc(s: ^Style, axis: int) -> bool {
	if axis == 0 do return s.justify == .Normal || s.justify == .Stretch
	return s.align_content == .Stretch
}

// --- measure and arrange ----------------------------------------------------

// A grid container's intrinsic content size along `axis` (preferred, min):
// with as many repeated tracks as its own size gives (its rows do not
// follow a height its parent gives it here: arrange_grid).
@(private)
measure_grid :: proc(ui: ^UI, i: u32, axis: int) -> (content, min_content: f32) {
	if axis == 0 {
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			if ui.nodes[c].style.display != .None do measure(ui, c, 0)
		}
		axes := grid_place(ui, i, {auto_repeats(ui, i, 0, -1), auto_repeats(ui, i, 1, -1)})
		return track_total(ui, i, 0, &axes[0], -1, false), track_total(ui, i, 0, &axes[0], -1, true)
	}
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if ui.nodes[c].style.display != .None do measure(ui, c, 1)
	}
	// The last layout may have left the items where a definite height put
	// them: here they go where the width pass puts them.
	if rows := auto_repeats(ui, i, 1, -1); i32(rows) != node_ext(ui, i).grid_repeats[1] {
		grid_replace(ui, i, {int(node_ext(ui, i).grid_repeats[0]), rows})
	}
	axes := grid_axes(ui, i)
	return track_total(ui, i, 1, &axes[1], -1, false), track_total(ui, i, 1, &axes[1], -1, true)
}

// Places grid `i`'s items again, for `repeats` (its rows' count changed
// once its height was known). Where that moves items to other columns
// (column flow, lines counted from the end), its columns are laid out again
// in its box, then its items' heights.
@(private)
grid_replace :: proc(ui: ^UI, i: u32, repeats: [2]int) -> (axes: [2]Grid_Axis) {
	cols := make([dynamic][2]i32, context.temp_allocator)
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do append(&cols, ui.nodes[c].grid_area[0])
	was := [2]int{int(node_ext(ui, i).grid_tracks[0]), node_ext(ui, i).grid_before[0]}
	axes = grid_place(ui, i, repeats)
	moved := was != {axes[0].count, axes[0].before}
	k := 0
	for c := ui.nodes[i].first_child; c != 0 && !moved; c = ui.nodes[c].next_sibling {
		cs := &ui.nodes[c].style
		moved = cs.display != .None && !out_of_flow(cs) && cols[k] != ui.nodes[c].grid_area[0]
		k += 1
	}
	if moved {
		arrange(ui, i, 0, true)
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			if ui.nodes[c].style.display != .None do measure(ui, c, 1)
		}
	}
	return
}

// The axes of an already placed grid (the counts grid_place left).
@(private)
grid_axes :: proc(ui: ^UI, i: u32) -> (axes: [2]Grid_Axis) {
	s := &ui.nodes[i].style
	areas := grid_list(ui, s.grid_areas)
	for axis in 0 ..< 2 {
		axes[axis] = init_axis(ui, s, areas, axis, int(node_ext(ui, i).grid_repeats[axis]))
		axes[axis].count = int(node_ext(ui, i).grid_tracks[axis])
		// Implicit tracks before: whatever placement found (count - explicit - after).
		axes[axis].before = node_ext(ui, i).grid_before[axis]
	}
	return
}

// The tracks' total size along `axis` with their gaps, sized for `avail`.
@(private)
track_total :: proc(ui: ^UI, i: u32, axis: int, a: ^Grid_Axis, avail: f32, min_content: bool) -> f32 {
	sizes, collapsed := size_tracks(ui, i, a, axis, avail, min_content)
	return sum_tracks(ui, &ui.nodes[i].style, axis, sizes, collapsed, avail)
}

@(private)
sum_tracks :: proc(ui: ^UI, s: ^Style, axis: int, sizes: []f32, collapsed: []bool, ref: f32) -> f32 {
	gap := gap_along(ui, s, axis, ref)
	total: f32
	visible := 0
	for v, k in sizes {
		total += v
		if !collapsed[k] do visible += 1
	}
	return total + gap * f32(max(visible - 1, 0))
}

// Places the grid's tracks along `axis` in the content box and each item in
// its area (justify-self / align-self).
@(private)
arrange_grid :: proc(ui: ^UI, i: u32, axis: int, origin, avail: f32) {
	s := &ui.nodes[i].style
	// Percentage paddings and margins are of the items' areas, which the
	// tracks make without them.
	if axis == 0 do for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if !out_of_flow(&ui.nodes[c].style) do lay_reset_edges(ui, c)
	}
	axes: [2]Grid_Axis
	repeats := [2]int{int(node_ext(ui, i).grid_repeats[0]), int(node_ext(ui, i).grid_repeats[1])}
	rows := repeats[1]
	// Rows repeat to fill a height that is definite once laid out too (a
	// flex item's, a stretched one's, a percentage's).
	if axis == 1 && has_auto_repeat(ui, s, 1) do rows = auto_repeats(ui, i, 1, avail if .Height_Definite in ui.nodes[i].bits else -1)
	if axis == 0 && has_auto_repeat(ui, s, 0) {
		// Columns repeat to fill the width: placed again at it.
		axes = grid_place(ui, i, {auto_repeats(ui, i, 0, avail), repeats[1]})
	} else if rows != repeats[1] {
		axes = grid_replace(ui, i, {repeats[0], rows})
	} else {
		// Placement does not read this size: the last placement stands.
		axes = grid_axes(ui, i)
	}
	a := &axes[axis]
	// Rows of a height of its content are what the content asks for, though
	// a maximum cuts the grid short of them (fr and percentage rows are of
	// what it leaves).
	cut := axis == 1 && .Height_Definite not_in ui.nodes[i].bits && ui.nodes[i].loose_fit[1] > ui.nodes[i].rect.h + 0.01
	for k := 0; cut && k < a.count; k += 1 {
		tr := axis_track(a, k)
		for b in ([2]Breadth{tr.min, tr.max}) {
			fixed := true
			if b.kind == .Length do _, fixed = track_px(ui, s, b.len, -1)
			cut &&= fixed && b.kind != .Fr
		}
	}
	sizes, collapsed := size_tracks(ui, i, a, axis, -1 if cut else avail, false)
	gap := gap_along(ui, s, axis, avail)
	n := len(sizes)
	used := sum_tracks(ui, s, axis, sizes, collapsed, avail)
	left := avail - used
	vn := 0 // tracks that take space: auto-fit's collapsed ones do not
	for c in collapsed do if !c do vn += 1
	// Content distribution (auto tracks were stretched by size_tracks).
	start, between := distribute(justify_distribution(s.justify) if axis == 0 else s.align_content, left, vn, gap)
	// Track starts; a collapsed track takes no gap.
	pos := make([]f32, n, context.temp_allocator)
	p := origin + start
	for k in 0 ..< n {
		pos[k] = p
		p += sizes[k]
		if !collapsed[k] && k < n - 1 do p += between
	}
	// Items in a row's baseline group share the farthest baseline from its start.
	shared: []f32
	if baseline_axis(ui, i, axis) {
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			cs := &ui.nodes[c].style
			if cs.display == .None || out_of_flow(cs) || !aligns_baseline(cs, s) do continue
			k0, k1, room := grid_area_span(ui, c, axis, pos, sizes)
			if k1 <= k0 do continue
			if shared == nil {
				shared = make([]f32, n, context.temp_allocator)
				for &v in shared do v = -1
			}
			cb := lay_box(ui, c)
			b, a := margins(cb, axis)
			above, _ := item_baseline(ui, c, used_size(ui, c, cb, axis, room - b - a, room, false))
			shared[k0] = max(shared[k0], above)
		}
	}
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		cs := &ui.nodes[c].style
		if cs.display == .None {
			hide_subtree(ui, c, axis, origin)
			continue
		}
		if out_of_flow(cs) do continue
		k0, k1, room := grid_area_span(ui, c, axis, pos, sizes)
		area_start := pos[k0] if k1 > k0 else origin
		if axis == 0 && has_pct_edges(cs) do resolve_pct_edges(ui, c, room)
		align: Align
		if axis == 0 {
			align = cs.justify_self if cs.justify_self != .Auto else s.justify_items
		} else {
			align = cs.align_self if cs.align_self != .Auto else s.align_items
		}
		place_aligned(ui, c, axis, area_start, room, align, room, shared[k0] if shared != nil && k1 > k0 else -1)
	}
}

// Grid item `c`'s tracks along `axis`, clamped to the `n` there are, and
// its area's size (0 when it spans none).
@(private)
grid_area_span :: proc(ui: ^UI, c: u32, axis: int, pos, sizes: []f32) -> (k0, k1: int, room: f32) {
	n := len(sizes)
	ga := ui.nodes[c].grid_area[axis]
	k0, k1 = clamp(int(ga[0]), 0, n), clamp(int(ga[1]), 0, n)
	if k1 > k0 do room = max(0, pos[k1 - 1] + sizes[k1 - 1] - pos[k0])
	return
}

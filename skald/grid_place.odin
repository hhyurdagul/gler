package skald

import "core:math"
import "core:strings"

// --- placement --------------------------------------------------------------

@(private)
is_grid :: #force_inline proc(ui: ^UI, i: u32) -> bool {
	return ui.nodes[i].style.display == .Grid && is_container(ui.nodes[i].kind) && ui.nodes[i].kind != .List
}

// A grid container's tracks along an axis: the explicit ones (auto-repeat
// expanded), with implicit ones before (`before`) and after.
@(private)
Grid_Axis :: struct {
	list:      ^Grid_List, // template, may be nil
	auto_list: ^Grid_List, // grid-auto-*, may be nil
	repeats:   int,        // auto-fill/auto-fit repetitions
	explicit:  int,        // explicit tracks
	before:    int,        // implicit tracks before line 1
	count:     int,        // all tracks
	areas:     int,        // tracks the areas map spans (they count as explicit)
	template:  int,        // tracks the template defines (auto-repeat expanded)
}

// The explicit track at index k (0-based from line 1).
@(private)
explicit_track :: proc(a: ^Grid_Axis, k: int) -> (Grid_Track, bool) {
	if a.list == nil do return {}, false
	l := a.list
	n_auto := len(l.auto_tracks) * a.repeats
	switch {
	case l.auto_at < 0 || k < l.auto_at:
		if k < len(l.tracks) do return l.tracks[k], true
	case k < l.auto_at + n_auto:
		return l.auto_tracks[(k - l.auto_at) % len(l.auto_tracks)], true
	case:
		if k - n_auto < len(l.tracks) do return l.tracks[k - n_auto], true
	}
	return {}, false
}

// Track k of all (0-based from the first implicit track). Implicit tracks
// take grid-auto-* in turn: forwards from the end of the template (also
// the tracks only the areas map makes explicit), backwards from the last
// one before line 1.
@(private)
axis_track :: proc(a: ^Grid_Axis, k: int) -> Grid_Track {
	e := k - a.before
	if e >= 0 {
		if tr, ok := explicit_track(a, e); ok do return tr
	}
	auto_track := Grid_Track{min = {kind = .Auto}, max = {kind = .Auto}}
	if a.auto_list == nil || len(a.auto_list.tracks) == 0 do return auto_track
	n := len(a.auto_list.tracks)
	if e >= 0 {
		return a.auto_list.tracks[(e - a.template) % n] // e >= template: the template's own tracks returned above
	}
	return a.auto_list.tracks[((e % n) + n) % n]
}

// The names of explicit line L (0-based). With a repeat(auto-…), `names`
// holds one entry per other track plus the lines where the repeat starts
// and ends; inside it each line takes the repeated tracks' names (last and
// first together between repetitions).
@(private)
line_names :: proc(l: ^Grid_List, L, repeats: int) -> []string {
	if l.auto_at < 0 || L <= l.auto_at {
		if L < len(l.names) do return l.names[L]
		return nil
	}
	n := len(l.auto_tracks)
	n_auto := n * repeats
	switch {
	case L < l.auto_at + n_auto:
		m := (L - l.auto_at) % n
		if m == 0 do return merge_names(l.auto_names[n], l.auto_names[0])
		return l.auto_names[m]
	case:
		k := L - n_auto + 1
		if k < len(l.names) do return l.names[k]
	}
	return nil
}

// The explicit lines named `name` (1-based line numbers), in order.
@(private)
named_lines :: proc(ui: ^UI, a: ^Grid_Axis, name: string, area_axis: int, areas: ^Grid_List) -> [dynamic]int {
	out := make([dynamic]int, context.temp_allocator)
	for line in 1 ..= a.explicit + 1 {
		found := false
		if a.list != nil {
			for s in line_names(a.list, line - 1, a.repeats) do if s == name do found = true
		}
		// Areas name their edges: name-start, name-end.
		if !found && areas != nil {
			for ar in areas.areas {
				start := ar.c0 if area_axis == 0 else ar.r0
				end := ar.c1 if area_axis == 0 else ar.r1
				if line == start + 1 && name == strings.concatenate({ar.name, "-start"}, context.temp_allocator) do found = true
				if line == end + 1 && name == strings.concatenate({ar.name, "-end"}, context.temp_allocator) do found = true
			}
		}
		if found do append(&out, line)
	}
	return out
}

// A definite line (1-based, may be < 1 or past the explicit grid) or ok =
// false for auto / span.
@(private)
resolve_line :: proc(ui: ^UI, a: ^Grid_Axis, line: Grid_Line, is_end: bool, area_axis: int, areas: ^Grid_List) -> (int, bool) {
	if line.kind != .Line do return 0, false
	if line.name == 0 {
		if line.n > 0 do return int(line.n), true
		return a.explicit + 2 + int(line.n), true // -1 is the last line
	}
	name := ui.grid_names[line.name - 1]
	if line.n == 0 {
		// A name alone: an area's edge, then a line of that name.
		suffix := "-end" if is_end else "-start"
		if l := named_lines(ui, a, strings.concatenate({name, suffix}, context.temp_allocator), area_axis, areas); len(l) > 0 do return l[0], true
		if l := named_lines(ui, a, name, area_axis, areas); len(l) > 0 do return l[0], true
		return a.explicit + 2, true // an implicit line after the grid
	}
	l := named_lines(ui, a, name, area_axis, areas)
	n := int(line.n)
	if n > 0 {
		if n <= len(l) do return l[n - 1], true
		return a.explicit + 1 + (n - len(l)), true // implicit lines all carry the name
	}
	if -n <= len(l) do return l[len(l) + n], true
	return 1 - (-n - len(l)), true
}

// Where an item goes along an axis: definite start and end lines, or a span.
@(private)
Item_Span :: struct {
	start, end: int, // 1-based lines when definite
	definite:   bool,
	span:       int,
}

// A definite span with its lines clamped to the grid limit.
@(private)
definite_span :: proc(start, end: int) -> Item_Span {
	return {
		start = clamp(start, -GRID_MAX_TRACKS, GRID_MAX_TRACKS),
		end = clamp(end, 1 - GRID_MAX_TRACKS, GRID_MAX_TRACKS + 1),
		definite = true,
	}
}

// The far edge of `span n name` from definite line `from`: the nth line
// named `name` counting forwards (or backwards). Implicit lines carry the
// name when the explicit grid has too few.
@(private)
named_span_edge :: proc(ui: ^UI, a: ^Grid_Axis, sp: Grid_Line, from: int, forwards: bool, area_axis: int, areas: ^Grid_List) -> int {
	l := named_lines(ui, a, ui.grid_names[sp.name - 1], area_axis, areas)
	k := max(int(sp.n), 1)
	if forwards {
		for line in l do if line > from {
			k -= 1
			if k == 0 do return line
		}
		return max(from, a.explicit + 1) + k
	}
	for j := len(l) - 1; j >= 0; j -= 1 do if l[j] < from {
		k -= 1
		if k == 0 do return l[j]
	}
	return min(from, 1) - k
}

@(private)
item_span :: proc(ui: ^UI, a: ^Grid_Axis, s, e: Grid_Line, area_axis: int, areas: ^Grid_List) -> Item_Span {
	start, has_start := resolve_line(ui, a, s, false, area_axis, areas)
	end, has_end := resolve_line(ui, a, e, true, area_axis, areas)
	span_of :: proc(l: Grid_Line) -> int {return int(l.n) if l.kind == .Span else 1}
	switch {
	case has_start && has_end:
		if end == start do end = start + 1
		if end < start do start, end = end, start
		return definite_span(start, end)
	case has_start:
		if e.kind == .Span && e.name != 0 do return definite_span(start, named_span_edge(ui, a, e, start, true, area_axis, areas))
		return definite_span(start, start + span_of(e))
	case has_end:
		if s.kind == .Span && s.name != 0 do return definite_span(named_span_edge(ui, a, s, end, false, area_axis, areas), end)
		return definite_span(end - span_of(s), end)
	}
	return {span = max(span_of(s) if s.kind == .Span else span_of(e), 1)}
}

// Places the children of grid container `i` with `repeats` repetitions of
// each axis' repeat(auto-fill/auto-fit): Node_Data.grid_area gets each
// in-flow child's tracks (0-based, end exclusive), and the container the
// counts it placed them for (grid_tracks, grid_before, grid_repeats).
@(private)
grid_place :: proc(ui: ^UI, i: u32, repeats: [2]int) -> (axes: [2]Grid_Axis) {
	s := &ui.nodes[i].style
	areas := grid_list(ui, s.grid_areas)
	for axis in 0 ..< 2 do axes[axis] = init_axis(ui, s, areas, axis, repeats[axis])

	Item :: struct {
		node:  u32,
		order: i32,
		sp:    [2]Item_Span,
	}
	items := make([dynamic]Item, context.temp_allocator)
	lo, hi := [2]int{1, 1}, [2]int{axes[0].explicit + 1, axes[1].explicit + 1}
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		cs := &ui.nodes[c].style
		if cs.display == .None || out_of_flow(cs) do continue
		it := Item{node = c, order = cs.order}
		for axis in 0 ..< 2 {
			it.sp[axis] = item_span(ui, &axes[axis], cs.grid_lines[axis][0], cs.grid_lines[axis][1], axis, areas)
			if it.sp[axis].definite {
				lo[axis] = min(lo[axis], it.sp[axis].start)
				hi[axis] = max(hi[axis], it.sp[axis].end)
			}
		}
		append(&items, it)
	}
	// Auto-placement follows order-modified document order.
	sort_by(items[:], proc(x, y: Item) -> bool {return x.order < y.order})
	// Implicit tracks before line 1 shift everything.
	for axis in 0 ..< 2 do axes[axis].before = 1 - lo[axis]

	// Auto-placement fills `cross` (columns in row flow) and moves along
	// `along` (rows); `cross` is as wide as the explicit grid, definite
	// positions and the widest auto span.
	cross := 1 if .Column in s.grid_flow else 0
	along := 1 - cross
	width := hi[cross] - lo[cross]
	for it in items do if !it.sp[cross].definite do width = max(width, it.sp[cross].span)

	// Occupancy: per line of `along`, the runs of occupied cross cells. It
	// grows with the cells' lines and runs, not along x cross, so a few huge
	// spans in a sparse grid stay cheap.
	Grid_Cells :: struct {
		width: int,
		rows:  [dynamic][dynamic][2]i32,
		taken: [dynamic]int, // per line, its occupied cells (at least: an item over others does not count)
		open:  int,          // the first line that may have a free cell
	}
	cells := Grid_Cells{width = width, rows = make([dynamic][dynamic][2]i32, context.temp_allocator), taken = make([dynamic]int, context.temp_allocator)}
	// The cross cells [c0, c1) of lines [a0, a1) are free, or hit: the end of
	// the furthest run they overlap (no start before it fits) and the last
	// line it is on (no start line up to there fits).
	blocked :: proc(g: ^Grid_Cells, a0, a1, c0, c1: int) -> (end, row: int, hit: bool) {
		for a in a0 ..< min(a1, len(g.rows)) {
			for run in g.rows[a] {
				if int(run[0]) < c1 && int(run[1]) > c0 {
					end = max(end, int(run[1]))
					row, hit = a, true
				}
			}
		}
		return
	}
	mark :: proc(g: ^Grid_Cells, a0, a1, c0, c1: int) {
		_, _, over := blocked(g, a0, a1, c0, c1)
		for len(g.rows) < a1 {
			append(&g.rows, make([dynamic][2]i32, context.temp_allocator))
			append(&g.taken, 0)
		}
		for a in a0 ..< a1 {
			append(&g.rows[a], [2]i32{i32(c0), i32(c1)})
			if !over do g.taken[a] += c1 - c0
		}
	}
	// Past the lines without a free cell (once no item widens them).
	skip_full :: proc(g: ^Grid_Cells) {
		for g.open < len(g.rows) && g.taken[g.open] >= g.width do g.open += 1
	}
	// 0-based track index on each axis.
	idx :: proc(axes: ^[2]Grid_Axis, axis, line: int) -> int {return line - 1 + axes[axis].before}

	placed := make([]bool, len(items), context.temp_allocator)
	area := make([][2][2]int, len(items), context.temp_allocator)
	set_area :: proc(area: ^[2][2]int, along, cross: int, a0, a1, c0, c1: int) {
		area[along] = {a0, a1}
		area[cross] = {c0, c1}
	}
	// 1. Definite on both axes.
	for &it, k in items do if it.sp[0].definite && it.sp[1].definite {
		a0, a1 := idx(&axes, along, it.sp[along].start), idx(&axes, along, it.sp[along].end)
		c0, c1 := idx(&axes, cross, it.sp[cross].start), idx(&axes, cross, it.sp[cross].end)
		mark(&cells, a0, a1, c0, c1)
		set_area(&area[k], along, cross, a0, a1, c0, c1)
		placed[k] = true
	}
	dense := .Dense in s.grid_flow
	// 2. Definite along the advancing axis only (locked to a row in row flow).
	row_cursor := make(map[int]int, context.temp_allocator)
	for &it, k in items do if !placed[k] && it.sp[along].definite {
		a0, a1 := idx(&axes, along, it.sp[along].start), idx(&axes, along, it.sp[along].end)
		span := it.sp[cross].span
		c := 0 if dense else row_cursor[a0]
		for {
			end, _, hit := blocked(&cells, a0, a1, c, c + span)
			if !hit do break
			c = end
		}
		cells.width = max(cells.width, c + span) // an implicit track after
		mark(&cells, a0, a1, c, c + span)
		set_area(&area[k], along, cross, a0, a1, c, c + span)
		row_cursor[a0] = c + span
		placed[k] = true
	}
	// 3. The rest, with a cursor (reset to the start for each item when dense).
	cur_a, cur_c := 0, 0
	for &it, k in items do if !placed[k] {
		a_span := it.sp[along].span
		if dense do skip_full(&cells)
		if it.sp[cross].definite {
			c0, c1 := idx(&axes, cross, it.sp[cross].start), idx(&axes, cross, it.sp[cross].end)
			if dense {
				cur_a = cells.open
			} else if c0 < cur_c {
				cur_a += 1
			}
			for {
				_, row, hit := blocked(&cells, cur_a, cur_a + a_span, c0, c1)
				if !hit do break
				cur_a = row + 1
			}
			mark(&cells, cur_a, cur_a + a_span, c0, c1)
			set_area(&area[k], along, cross, cur_a, cur_a + a_span, c0, c1)
			cur_c = c0 // the cursor stays at the item's start column
		} else {
			c_span := it.sp[cross].span
			if dense do cur_a, cur_c = cells.open, 0
			for {
				if cur_c + c_span > cells.width {
					cur_a += 1
					cur_c = 0
					continue
				}
				end, _, hit := blocked(&cells, cur_a, cur_a + a_span, cur_c, cur_c + c_span)
				if !hit do break
				cur_c = end
			}
			mark(&cells, cur_a, cur_a + a_span, cur_c, cur_c + c_span)
			set_area(&area[k], along, cross, cur_a, cur_a + a_span, cur_c, cur_c + c_span)
		}
		placed[k] = true
	}
	// Track counts: the explicit grid, implicit tracks before, what items reach.
	for axis in 0 ..< 2 do axes[axis].count = axes[axis].before + axes[axis].explicit
	axes[cross].count = max(axes[cross].count, cells.width)
	for ar, k in area {
		_ = k
		for axis in 0 ..< 2 do axes[axis].count = max(axes[axis].count, ar[axis][1])
	}
	for it, k in items {
		ui.nodes[it.node].grid_area = {{i32(area[k][0][0]), i32(area[k][0][1])}, {i32(area[k][1][0]), i32(area[k][1][1])}}
	}
	x := make_ext(ui, i)
	x.grid_tracks = {i32(axes[0].count), i32(axes[1].count)}
	x.grid_before = {axes[0].before, axes[1].before}
	x.grid_repeats = {i32(axes[0].repeats), i32(axes[1].repeats)}
	return axes
}

// A grid axis's tracks with `repeats` repetitions of its
// repeat(auto-fill/auto-fit): the template with auto-repeat expanded,
// grown by the areas map.
@(private)
init_axis :: proc(ui: ^UI, s: ^Style, areas: ^Grid_List, axis: int, repeats: int) -> (a: Grid_Axis) {
	a.list = grid_list(ui, s.grid_template[axis])
	a.auto_list = grid_list(ui, s.grid_auto[axis])
	if a.list != nil {
		a.template = len(a.list.tracks)
		if a.list.auto_at >= 0 do a.repeats = repeats
		a.template += len(a.list.auto_tracks) * a.repeats
	}
	a.explicit = a.template
	if areas != nil do a.explicit = max(a.explicit, areas.area_cols if axis == 0 else areas.area_rows)
	a.explicit = min(a.explicit, GRID_MAX_TRACKS)
	return
}

// Whether grid container `s` repeats tracks with auto-fill/auto-fit along
// `axis`.
@(private)
has_auto_repeat :: proc(ui: ^UI, s: ^Style, axis: int) -> bool {
	l := grid_list(ui, s.grid_template[axis])
	return l != nil && l.auto_at >= 0
}

// How many times repeat(auto-fill/auto-fit) repeats along `axis` in grid
// container `i`, whose content size there is `avail` (-1: indefinite; 0 when it
// has none): as many as fit that size, else its definite size or max size;
// else as few as fill its min size; at least 1.
@(private)
auto_repeats :: proc(ui: ^UI, i: u32, axis: int, avail: f32) -> int {
	s := &ui.nodes[i].style
	l := grid_list(ui, s.grid_template[axis])
	if l == nil || l.auto_at < 0 do return 0
	room := avail
	fill := false
	if room < 0 {
		from: Size_From
		room, from = own_content_size(lay_box(ui, i), axis)
		// (Columns repeat to fill the width when it is arranged; what the
		// content needs at least does not follow from it.)
		if from == SIZE_NONE || (from == SIZE_OWN && axis == 0) do return 1
		fill = from == SIZE_MIN
	}
	gap := gap_along(ui, s, axis, room)
	fixed_size :: proc(ui: ^UI, s: ^Style, tr: Grid_Track, ref: f32) -> f32 {
		if tr.max.kind == .Length {
			if v, ok := track_px(ui, s, tr.max.len, ref); ok {
				if tr.min.kind == .Length {
					if m, ok2 := track_px(ui, s, tr.min.len, ref); ok2 do return max(v, m)
				}
				return v
			}
		}
		if v, ok := track_px(ui, s, tr.min.len, ref); ok do return v
		return 0
	}
	others: f32
	n_others := 0
	for tr in l.tracks {
		others += fixed_size(ui, s, tr, room)
		n_others += 1
	}
	rep: f32
	for tr in l.auto_tracks do rep += fixed_size(ui, s, tr, room)
	rep_gaps := gap * f32(len(l.auto_tracks))
	if rep + rep_gaps <= 0 do return 1
	free := room - others - gap * f32(max(n_others, 0))
	// As many as fit (or as few as fill a min size), at most what the track
	// limit leaves (also guards a huge or non-finite quotient).
	most := max((GRID_MAX_TRACKS - len(l.tracks)) / len(l.auto_tracks), 1)
	n := (free + gap) / (rep + rep_gaps)
	n = math.ceil(n) if fill else math.floor(n)
	if !(n < f32(most)) do return most
	return max(int(n), 1)
}

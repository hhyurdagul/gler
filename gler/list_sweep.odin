package gler

import "base:runtime"
import "core:mem"

// Freeing interned lists nothing refers to. Parsing interns the lists a
// declaration holds (backgrounds and masks, transitions and animations, grid
// templates, clip-path shapes, cursor images, content, counters, quotes,
// container names, font features and variations) in the UI, where equal
// lists share one slot, and a style holds a slot's ref. A sheet that is
// replaced leaves its lists behind (and `var()` values that change make new
// ones), so after the update that follows a change of the sheets, or when
// the lists have grown to twice what was in use at the last sweep (and past
// SWEEP_MIN), `lists_collect` marks the slots a node's style, a pseudo-element's
// or a stored cascaded style (`anim_base`), a sheet's compiled values and
// keyframes, a parsed `var()` value or a variable font's instance refer to,
// and frees the others: the slot is reused by the next list of its kind.
//
// Shapes cached with a font-feature list's ref in their key go with a freed
// feature list (`shape_cache_trim` drops them before the next cascade can
// reuse the slot).

@(private)
List_Marks :: struct {
	bg, anim, grid, clip, cursor, contents, counters, quotes, features, variations, names, grid_names: []bool,
}

// Marks the list `ref` names, in a store whose list `k` is ref `k + off`.
@(private)
list_mark :: #force_inline proc(m: []bool, ref: u32, off: int) {
	k := int(ref) - off
	if k >= 0 && k < len(m) do m[k] = true
}

@(private)
lists_mark_style :: proc(m: ^List_Marks, s: ^Style) {
	for r in ([]Bg_Ref{s.bg_image, s.bg_size, s.bg_position, s.bg_repeat, s.bg_origin, s.bg_clip, s.bg_attachment, s.mask_image, s.mask_mode, s.mask_repeat, s.mask_position, s.mask_size, s.mask_origin, s.mask_clip, s.mask_composite, s.border_image}) do list_mark(m.bg, u32(r), 1)
	for r in ([]Anim_Ref{s.transition_property, s.transition_duration, s.transition_timing, s.transition_delay, s.animation_name, s.animation_duration, s.animation_timing, s.animation_delay, s.animation_count, s.animation_direction, s.animation_fill, s.animation_state, s.leave_animation}) do list_mark(m.anim, u32(r), 1)
	for r in ([]Grid_Ref{s.grid_template[0], s.grid_template[1], s.grid_auto[0], s.grid_auto[1], s.grid_areas}) do list_mark(m.grid, u32(r), 1)
	for l in ([]Grid_Line{s.grid_lines[0][0], s.grid_lines[0][1], s.grid_lines[1][0], s.grid_lines[1][1]}) do list_mark(m.grid_names, u32(l.name), 1)
	list_mark(m.clip, u32(s.clip_path), 1)
	list_mark(m.cursor, u32(s.cursor_image), 1)
	list_mark(m.features, u32(s.font_features), 0)
	list_mark(m.variations, u32(s.font_variations), 0)
	list_mark(m.contents, u32(s.content), 0)
	list_mark(m.quotes, u32(s.quotes), 0)
	for r in ([]Counter_Ref{s.counter_reset, s.counter_increment, s.counter_set}) do list_mark(m.counters, u32(r), 0)
	list_mark(m.names, u32(s.container_name), 0)
}

@(private)
lists_mark_value :: proc(m: ^List_Marks, v: Value) {
	#partial switch x in v {
	case Anim_Ref:           list_mark(m.anim, u32(x), 1)
	case Bg_Ref:             list_mark(m.bg, u32(x), 1)
	case Cursor_Value:       list_mark(m.cursor, u32(x.images), 1)
	case Grid_Ref:           list_mark(m.grid, u32(x), 1)
	case Grid_Line:          list_mark(m.grid_names, u32(x.name), 1)
	case Clip_Ref:           list_mark(m.clip, u32(x), 1)
	case Feature_Ref:        list_mark(m.features, u32(x), 0)
	case Variation_Ref:      list_mark(m.variations, u32(x), 0)
	case Content_Ref:        list_mark(m.contents, u32(x), 0)
	case Counter_Ref:        list_mark(m.counters, u32(x), 0)
	case Quotes_Ref:         list_mark(m.quotes, u32(x), 0)
	case Container_Name_Ref: list_mark(m.names, u32(x), 0)
	}
}

// The lists in use, of every kind (the initial values included).
@(private)
lists_live :: proc(ui: ^UI) -> int {
	p := &ui.pools.lists
	return len(ui.bg_lists) - len(p.bg.free) + len(ui.anim_lists) - len(p.anim.free) + len(ui.grid_lists) - len(p.grid.free) +
		len(ui.clip_shapes) - len(p.clip.free) + len(ui.cursor_lists) - len(p.cursor.free) +
		len(ui.generated.contents) - len(p.contents.free) + len(ui.generated.counters) - len(p.counters.free) +
		len(ui.generated.quotes) - len(p.quotes.free) + len(ui.fonts.feature_lists) - len(p.features.free) +
		len(ui.fonts.variation_lists) - len(p.variations.free) + len(ui.container_queries.names) - len(ui.container_queries.name_index.free) +
		grid_names_live(ui)
}

// Sweeps the lists after a change of the sheets, or when they have grown
// enough since the last sweep. Called by `update` once the stages ran: every
// style that refers to lists is stored by then.
@(private)
lists_collect :: proc(ui: ^UI) {
	p := &ui.pools.lists
	live := lists_live(ui)
	bt, ct := &ui.pools.bg_transient, &ui.pools.clip_transient
	if !p.stale && live < p.sweep_at && bt.live < max(bt.sweep_at, TRANSIENT_SWEEP_MIN) && ct.live < max(ct.sweep_at, TRANSIENT_SWEEP_MIN) do return
	p.stale = false
	if live > 0 do lists_sweep(ui)
	p.sweep_at = max(SWEEP_MIN, 2 * lists_live(ui))
}

@(private)
lists_sweep :: proc(ui: ^UI) {
	p := &ui.pools.lists
	q := &ui.container_queries
	// Running animations of removed nodes would name a freed string.
	for k := len(ui.animations) - 1; k >= 0; k -= 1 {
		if !is_valid(ui, ui.animations[k].node) do drop_animation(ui, k)
	}
	m := List_Marks {
		bg          = make([]bool, len(ui.bg_lists), context.temp_allocator),
		anim        = make([]bool, len(ui.anim_lists), context.temp_allocator),
		grid        = make([]bool, len(ui.grid_lists), context.temp_allocator),
		clip        = make([]bool, len(ui.clip_shapes), context.temp_allocator),
		cursor      = make([]bool, len(ui.cursor_lists), context.temp_allocator),
		contents    = make([]bool, len(ui.generated.contents), context.temp_allocator),
		counters    = make([]bool, len(ui.generated.counters), context.temp_allocator),
		quotes      = make([]bool, len(ui.generated.quotes), context.temp_allocator),
		features    = make([]bool, len(ui.fonts.feature_lists), context.temp_allocator),
		variations  = make([]bool, len(ui.fonts.variation_lists), context.temp_allocator),
		names       = make([]bool, len(q.names), context.temp_allocator),
		grid_names  = make([]bool, len(ui.grid_names), context.temp_allocator),
	}
	for i in 1 ..< len(ui.nodes) {
		if .Alive not_in ui.nodes[i].flags do continue
		lists_mark_style(&m, ui.nodes[i].style)
		for &e in pseudo_entries(ui, u32(i)) do lists_mark_style(&m, &e.style)
	}
	for _, &s in ui.anim_base do lists_mark_style(&m, &s)
	for &s in ui.sheets {
		for &r in s.rules do for &d in r.decls {
			for pv in d.values do lists_mark_value(&m, pv.value)
			for pv in d.dark do lists_mark_value(&m, pv.value)
		}
		for &k in s.keyframes do for &t in k.tracks do for pt in t.points do if pt.value != nil do lists_mark_value(&m, pt.value^)
	}
	x := &ui.style_index
	for _, e in x.var_parses do for pv in e.values do lists_mark_value(&m, pv.value)
	for e in x.var_retired do for pv in e.values do lists_mark_value(&m, pv.value)
	// An instance of a variable face keeps the settings it was made with
	// (its key in ui.fonts.instances).
	for face in ui.fonts.faces do list_mark(m.variations, u32(face.vars), 0)
	for k in ui.fonts.instances do list_mark(m.variations, u32(k.vars), 0)

	grid_names_sweep(ui, m.grid_names)
	list_sweep(ui, &p.bg, &ui.bg_lists, 0, m.bg, bg_list_free)
	list_sweep(ui, &p.clip, &ui.clip_shapes, 0, m.clip, clip_shape_free)
	// Those a transition made count towards the next sweep.
	t := &ui.pools.bg_transient
	t.live = 0
	for &l, k in ui.bg_lists do if l.transient && m.bg[k] do t.live += 1
	t.sweep_at = 2 * t.live
	t = &ui.pools.clip_transient
	t.live = 0
	for &sh, k in ui.clip_shapes do if sh.transient && m.clip[k] do t.live += 1
	t.sweep_at = 2 * t.live
	list_sweep(ui, &p.anim, &ui.anim_lists, 0, m.anim, anim_list_free)
	list_sweep(ui, &p.grid, &ui.grid_lists, 0, m.grid, grid_list_free)
	list_sweep(ui, &p.cursor, &ui.cursor_lists, 0, m.cursor, cursor_list_free)
	list_sweep(ui, &p.contents, &ui.generated.contents, 1, m.contents, content_free)
	list_sweep(ui, &p.counters, &ui.generated.counters, 1, m.counters, counters_free)
	list_sweep(ui, &p.quotes, &ui.generated.quotes, 1, m.quotes, strings_free)
	list_sweep(ui, &q.name_index, &q.names, 1, m.names, strings_free)
	list_sweep(ui, &p.variations, &ui.fonts.variation_lists, 1, m.variations, no_free)
	if list_sweep(ui, &p.features, &ui.fonts.feature_lists, 1, m.features, no_free) do ui.fonts.shapes_stale = true
}

@(private)
no_free :: proc(ui: ^UI, e: ^$T) {}

// Frees the lists of `lists` (from `first` on) that `marks` leaves unmarked
// with `free_entry`, and the unused ones at its end are dropped; the others
// that are free are reused (`list_put`). The hash index is made again from
// the lists that stay. Returns whether a list was freed.
@(private)
list_sweep :: proc(ui: ^UI, x: ^List_Index, lists: ^[dynamic]$T, first: int, marks: []bool, free_entry: proc(ui: ^UI, e: ^T)) -> bool {
	return list_sweep_raw(ui, x, (^runtime.Raw_Dynamic_Array)(lists), type_info_of(T), first, marks, transmute(proc(ui: ^UI, e: rawptr))free_entry)
}

// `list_sweep` of the lists as bytes: one copy of the code for every kind.
@(private)
list_sweep_raw :: proc(ui: ^UI, x: ^List_Index, lists: ^runtime.Raw_Dynamic_Array, ti: ^runtime.Type_Info, first: int, marks: []bool, free_entry: proc(ui: ^UI, e: rawptr)) -> bool {
	n := lists.len
	if n <= first do return false
	at :: #force_inline proc(lists: ^runtime.Raw_Dynamic_Array, ti: ^runtime.Type_Info, k: int) -> rawptr {
		return rawptr(uintptr(lists.data) + uintptr(k * ti.size))
	}
	was := n - first - len(x.free)
	for k in first ..< n do if !marks[k] {
		e := at(lists, ti, k)
		free_entry(ui, e)
		mem.zero(e, ti.size)
	}
	for n > first && !marks[n - 1] do n -= 1
	lists.len = n
	clear(&x.free)
	clear(&x.hashes)
	live := 0
	for k in first ..< n {
		if !marks[k] {
			append(&x.free, u32(k))
			continue
		}
		live += 1
		h: u64 = 0xcbf29ce484222325
		hash_value(&h, at(lists, ti, k), ti)
		if h not_in x.hashes do x.hashes[h] = u32(k)
	}
	return live < was
}

// Lists in use in the UI's lists (garbage not swept yet included, the
// initial values too), for tests of their bounds.
// Internal: may change in any release.
list_records :: proc(ui: ^UI) -> int {
	return lists_live(ui)
}

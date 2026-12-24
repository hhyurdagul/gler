package skald

import "base:intrinsics"
import "base:runtime"
import "core:mem"
import raster "raster"

// Style values that most nodes leave at their initial value and that take
// many bytes (filters, transforms, shadows, border-image sizes, text
// decorations, corner radii, object-position) live outside `Style`, in pools
// of records (`UI.pools`); a style holds a record's index, and 0 is the
// initial value, so the zero `Style` still means "initial". Records are
// interned: equal bytes give the same index, so comparing two styles'
// indices compares their values (`same_layout`, `same_ink` and the byte
// comparisons of whole styles stay as cheap as before).
//
// Animations and transitions intern a new record for each frame they move.
// After `update`, a pool that has grown to twice what was in use when it
// was last swept (and past SWEEP_MIN) is swept (`pools_collect`): what no
// node's style, stored cascaded style (`anim_base`) or pseudo-element style
// refers to goes on the pool's free list and is reused. A `Style` copy kept
// past the next `update` (from `computed_style`) may therefore refer to a
// record that was reused: read its records (`style_records`) before that.

Filter_Ref :: distinct u32 // filter, backdrop-filter (UI.pools.filters)
Transform_Ref :: distinct u32 // transform, translate, rotate, scale, transform-origin (UI.pools.transforms)
Shadow_Ref :: distinct u32 // box-shadow, text-shadow (UI.pools.shadows)
Border_Image_Ref :: distinct u32 // border-image-slice, -width, -outset (UI.pools.border_images)
Decoration_Ref :: distinct u32 // the text decorations in effect (UI.pools.decorations)
Radius_Ref :: distinct u32 // border-*-radius (UI.pools.radii)
Position_Ref :: distinct u32 // object-position (UI.pools.positions)

// A box's transforms: the individual ones, then the list, about the origin
// (transform.odin).
Transform :: struct {
	list:      Transform_List,
	translate: [2]Length, // Px or Percent of the border box; 0 0 = none
	rotate:    f32,       // degrees
	scale:     [2]f32,    // 1 1 = none
	origin:    [2]Length, // transform-origin: Px or Percent from the border box's top-left
}

// A box-shadow or text-shadow list, resolved to px; first = topmost.
Shadow_List :: struct {
	items: [MAX_SHADOWS]Shadow,
	count: u8,
}

// border-image-slice, -width (em resolved to px) and -outset.
Border_Image_Sizes :: struct {
	slice, width, outset: Border_Image_Sides,
}

// The text decorations in effect on a box's text: an in-flow box's
// parent's, then its own (CSS propagates them; each draws in its own color).
Decoration_List :: struct {
	items: [MAX_DECORATIONS]Decoration,
	count: u8,
}

// The values a computed style keeps in the UI's records, read with
// `style_records`.
Style_Records :: struct {
	filter, backdrop_filter: raster.Filters,
	transform:               Transform,
	shadows, text_shadows:   Shadow_List,
	border_image:            Border_Image_Sizes,
	decorations:             Decoration_List,
	radius:                  [4]Length_Pair, // (x, y) per corner: top-left, top-right, bottom-right, bottom-left
	object_position:         [2]Bg_Offset,
}

// The records style `s` (of `ui`, as of the last `update`) refers to.
// Internal: may change in any release.
style_records :: proc(ui: ^UI, s: Style) -> Style_Records {
	p := &ui.pools
	return {
		filter          = p.filters.items[s.filter],
		backdrop_filter = p.filters.items[s.backdrop_filter],
		transform       = p.transforms.items[s.transform],
		shadows         = p.shadows.items[s.shadows],
		text_shadows    = p.shadows.items[s.text_shadows],
		border_image    = p.border_images.items[s.border_image_sizes],
		decorations     = p.decorations.items[s.decorations],
		radius          = p.radii.items[s.radius],
		object_position = p.positions.items[s.object_position],
	}
}

// The records of `node`'s computed style, as of the last `update`.
// Internal: may change in any release.
computed_records :: proc(ui: ^UI, node: Node, loc := #caller_location) -> Style_Records {
	return style_records(ui, ui.nodes[index_of(ui, node, loc)].style^)
}

// Pools swept at fewer records than this are left alone: a sweep walks
// every node, so it waits until the garbage pays for it.
@(private)
SWEEP_MIN :: 256

// Interned records of one type: `items[0]` is the initial value; equal
// values share one index.
@(private)
Pool :: struct($T: typeid) {
	items:    [dynamic]T,
	table:    []u32,         // open addressing by `record_hash`: item index + 1, 0 = empty
	free:     [dynamic]u32,  // swept slots, reused before `items` grows
	sweep_at: int,           // records in use (len(items) - len(free)) that start a sweep
}

@(private)
Style_Pools :: struct {
	filters:       Pool(raster.Filters),
	transforms:    Pool(Transform),
	shadows:       Pool(Shadow_List),
	border_images: Pool(Border_Image_Sizes),
	decorations:   Pool(Decoration_List),
	radii:         Pool([4]Length_Pair),
	positions:     Pool([2]Bg_Offset),
	calcs:         Calc_Store, // calc() expressions (calc.odin)
	bg_transient:   Transient_Lists, // the background and mask position and size lists a transition made (transition_lists.odin)
	clip_transient: Transient_Lists, // the clip-path shapes a transition made
	lists:         List_Indexes,
}

// Where the value lists parsing interns are (backgrounds and masks,
// transitions and animations, grid templates, clip-path shapes, cursor
// images, generated content, font features and variations): `List_Index`.
// `lists_collect` (list_sweep.odin) frees the ones nothing refers to.
@(private)
List_Indexes :: struct {
	bg, anim, grid, clip, cursor, contents, counters, quotes, features, variations: List_Index,
	stale:    bool, // a stylesheet was added, replaced or removed: its lists may be garbage now
	sweep_at: int,  // lists in use (all kinds) that start a sweep
}

// The interned lists of one kind by a hash of their contents
// (`content_hash`), so a list is compared only with those that hash alike:
// a hash maps to the first list that had it. Another one with a hash
// already taken (a collision) is found by comparing every list. The slots
// a sweep freed are reused (`list_put`).
@(private)
List_Index :: struct {
	hashes: map[u64]u32,
	free:   [dynamic]u32, // swept slots of the kind's lists, reused before it grows
}

@(private)
TRANSFORM_INITIAL :: Transform {
	scale  = {1, 1},
	origin = {{50, .Percent}, {50, .Percent}},
}

@(private)
pools_init :: proc(ui: ^UI) {
	p := &ui.pools
	pool_init(&p.filters, raster.Filters{}, ui.allocator)
	pool_init(&p.transforms, TRANSFORM_INITIAL, ui.allocator)
	pool_init(&p.shadows, Shadow_List{}, ui.allocator)
	pool_init(&p.border_images, Border_Image_Sizes{BI_SLICE_INITIAL, BI_WIDTH_INITIAL, BI_OUTSET_INITIAL}, ui.allocator)
	pool_init(&p.decorations, Decoration_List{}, ui.allocator)
	pool_init(&p.radii, [4]Length_Pair{}, ui.allocator)
	pool_init(&p.positions, [2]Bg_Offset{{50, {}}, {50, {}}}, ui.allocator)
	calc_init(ui)
	// What grows by `append` later names its allocator now: an app may call
	// `update` with another one in its context.
	for x in ([]^List_Index{&p.lists.bg, &p.lists.anim, &p.lists.grid, &p.lists.clip, &p.lists.cursor, &p.lists.contents, &p.lists.counters, &p.lists.quotes, &p.lists.features, &p.lists.variations, &ui.container_queries.name_index}) {
		x.free = make([dynamic]u32, ui.allocator)
	}
	ui.grid_name_free = make([dynamic]u16, ui.allocator)
	ui.styles = make(map[u64]^Shared_Block, ui.allocator)
	ui.style_index.hits = make([dynamic]^Indexed_Selector, ui.allocator)
	ui.style_index.matches = make([dynamic]Match, ui.allocator)
	ui.generated.contents = make([dynamic][]Content_Item, ui.allocator)
	ui.generated.counters = make([dynamic][]Counter_Entry, ui.allocator)
	ui.generated.quotes = make([dynamic][]string, ui.allocator)
	ui.container_queries.names = make([dynamic][]string, ui.allocator)
}

@(private)
pools_destroy :: proc(ui: ^UI) {
	p := &ui.pools
	pool_destroy(&p.filters, ui.allocator)
	pool_destroy(&p.transforms, ui.allocator)
	pool_destroy(&p.shadows, ui.allocator)
	pool_destroy(&p.border_images, ui.allocator)
	pool_destroy(&p.decorations, ui.allocator)
	pool_destroy(&p.radii, ui.allocator)
	pool_destroy(&p.positions, ui.allocator)
	calc_destroy(ui)
	for x in ([]^List_Index{&p.lists.bg, &p.lists.anim, &p.lists.grid, &p.lists.clip, &p.lists.cursor, &p.lists.contents, &p.lists.counters, &p.lists.quotes, &p.lists.features, &p.lists.variations}) do list_index_destroy(x)
	p.lists = {}
}

// The index in `lists` (from `first`: the ones before are initial values)
// of one `same` as `v`, whose `content_hash` is `h`.
@(private)
list_find :: proc(x: ^List_Index, h: u64, lists: []$T, v: T, same: proc(a, b: T) -> bool, first := 0) -> (int, bool) {
	k, hit := x.hashes[h]
	if !hit do return 0, false // equal lists hash alike
	if same(lists[k], v) do return int(k), true
	next: for l, j in lists[first:] {
		for f in x.free do if int(f) == j + first do continue next // swept: holds nothing
		if same(l, v) do return j + first, true
	}
	return 0, false
}

// Stores `v`, whose `content_hash` is `h`, in a swept slot of `lists` or
// at its end; returns its index.
@(private)
list_put :: proc(x: ^List_Index, h: u64, lists: ^[dynamic]$T, v: T, allocator: mem.Allocator) -> int {
	k: int
	if n := len(x.free); n > 0 {
		k = int(pop(&x.free))
		lists[k] = v
	} else {
		k = len(lists)
		append(lists, v)
	}
	if x.hashes == nil do x.hashes = make(map[u64]u32, allocator)
	if h not_in x.hashes do x.hashes[h] = u32(k)
	return k
}

@(private)
list_index_destroy :: proc(x: ^List_Index) {
	delete(x.hashes)
	delete(x.free)
	x^ = {}
}

// A hash of `v`'s contents: what its slices and strings hold, not where;
// the fields of a struct, not the padding between them. Equal values (as
// the lists compare them) hash alike, +0 and -0 too.
@(private)
content_hash :: proc(v: ^$T) -> u64 {
	h: u64 = 0xcbf29ce484222325
	hash_value(&h, v, type_info_of(T))
	return h
}

@(private)
hash_value :: proc(h: ^u64, p: rawptr, ti: ^runtime.Type_Info) {
	mix :: #force_inline proc(h: ^u64, b: []byte) {
		for c in b do h^ = (h^ ~ u64(c)) * 0x100000001b3
	}
	#partial switch v in ti.variant {
	case ^runtime.Type_Info_Named:
		hash_value(h, p, v.base)
	case ^runtime.Type_Info_Float:
		zero := ti.size == 4 && (^f32)(p)^ == 0 || ti.size == 8 && (^f64)(p)^ == 0
		if !zero do mix(h, ([^]byte)(p)[:ti.size])
		mix(h, {0xff})
	case ^runtime.Type_Info_Integer, ^runtime.Type_Info_Boolean, ^runtime.Type_Info_Enum, ^runtime.Type_Info_Rune, ^runtime.Type_Info_Bit_Set:
		mix(h, ([^]byte)(p)[:ti.size])
	case ^runtime.Type_Info_String:
		s := (^string)(p)^
		mix(h, transmute([]byte)s)
		mix(h, {0xff})
	case ^runtime.Type_Info_Array:
		for k in 0 ..< v.count do hash_value(h, rawptr(uintptr(p) + uintptr(k * v.elem_size)), v.elem)
	case ^runtime.Type_Info_Slice:
		s := (^runtime.Raw_Slice)(p)^
		n := s.len
		mix(h, ([^]byte)(&n)[:size_of(n)])
		for k in 0 ..< s.len do hash_value(h, rawptr(uintptr(s.data) + uintptr(k * v.elem_size)), v.elem)
	case ^runtime.Type_Info_Struct:
		for k in 0 ..< v.field_count do hash_value(h, rawptr(uintptr(p) + v.offsets[k]), v.types[k])
	case:
		panic("content_hash: a type lists do not hold")
	}
}

@(private)
pool_init :: proc(p: ^Pool($T), initial: T, allocator: mem.Allocator) {
	p.items = make([dynamic]T, allocator)
	p.free = make([dynamic]u32, allocator)
	p.table = make([]u32, 16, allocator)
	p.sweep_at = SWEEP_MIN
	v := initial
	_ = pool_intern(p, &v, allocator)
}

@(private)
pool_destroy :: proc(p: ^Pool($T), allocator: mem.Allocator) {
	delete(p.items)
	delete(p.free)
	delete(p.table, allocator)
	p^ = {}
}

// Records in use (and garbage not swept yet).
@(private)
pool_live :: #force_inline proc(p: ^Pool($T)) -> int {
	return len(p.items) - len(p.free)
}

// A hash of `n` bytes at `data` (`n` a multiple of 4: every record is).
@(private)
record_hash :: proc(data: rawptr, n: int) -> u64 {
	b := ([^]byte)(data)
	h: u64 = 0x9e3779b97f4a7c15 ~ u64(n)
	k := 0
	for ; k + 8 <= n; k += 8 {
		h = (h ~ intrinsics.unaligned_load((^u64)(&b[k]))) * 0xff51afd7ed558ccd
		h ~= h >> 29
	}
	if k < n do h = (h ~ u64(intrinsics.unaligned_load((^u32)(&b[k])))) * 0xc4ceb9fe1a85ec53
	return h ~ (h >> 32)
}

// The index of the record equal to `v^` (byte for byte), added when new.
@(private)
pool_intern :: proc(p: ^Pool($T), v: ^T, allocator: mem.Allocator) -> u32 {
	mask := u64(len(p.table) - 1)
	slot := record_hash(v, size_of(T)) & mask
	for {
		e := p.table[slot]
		if e == 0 do break
		if mem.compare_ptrs(&p.items[e - 1], v, size_of(T)) == 0 do return e - 1
		slot = (slot + 1) & mask
	}
	idx: u32
	if n := len(p.free); n > 0 {
		idx = p.free[n - 1]
		pop(&p.free)
		p.items[idx] = v^
	} else {
		idx = u32(len(p.items))
		append(&p.items, v^)
	}
	p.table[slot] = idx + 1
	if 2 * pool_live(p) > len(p.table) do pool_rehash(p, 2 * len(p.table), allocator)
	return idx
}

// Rebuilds the table at `size` slots from the records it holds.
@(private)
pool_rehash :: proc(p: ^Pool($T), size: int, allocator: mem.Allocator) {
	old := p.table
	p.table = make([]u32, size, allocator)
	for e in old do if e != 0 do pool_place(p, e - 1)
	delete(old, allocator)
}

@(private)
pool_place :: proc(p: ^Pool($T), idx: u32) {
	mask := u64(len(p.table) - 1)
	slot := record_hash(&p.items[idx], size_of(T)) & mask
	for p.table[slot] != 0 do slot = (slot + 1) & mask
	p.table[slot] = idx + 1
}

// Frees the records `marks` leaves unmarked (the initial one stays).
@(private)
pool_sweep :: proc(p: ^Pool($T), marks: []bool, allocator: mem.Allocator) {
	marks[0] = true
	// Unused records at the end are dropped; the others are reused.
	n := len(p.items)
	for n > 1 && !marks[n - 1] do n -= 1
	resize(&p.items, n)
	clear(&p.free)
	for k in 1 ..< n do if !marks[k] do append(&p.free, u32(k))
	live := pool_live(p)
	size := 16
	for size < 2 * live do size *= 2
	if size != len(p.table) {
		delete(p.table, allocator)
		p.table = make([]u32, size, allocator)
	} else {
		mem.zero_slice(p.table)
	}
	for k in 0 ..< n do if marks[k] do pool_place(p, u32(k))
	p.sweep_at = max(SWEEP_MIN, 2 * live)
}

// Sweeps the pools when one has grown enough since its last sweep (see
// above). Called by `update` once the stages ran: every style that refers
// to records is stored by then.
@(private)
pools_collect :: proc(ui: ^UI) {
	lists_collect(ui)
	p := &ui.pools
	if pool_live(&p.filters) < p.filters.sweep_at && pool_live(&p.transforms) < p.transforms.sweep_at &&
	   pool_live(&p.shadows) < p.shadows.sweep_at && pool_live(&p.border_images) < p.border_images.sweep_at &&
	   pool_live(&p.decorations) < p.decorations.sweep_at && pool_live(&p.radii) < p.radii.sweep_at &&
	   pool_live(&p.positions) < p.positions.sweep_at && calc_live(&p.calcs) < p.calcs.sweep_at {
		return
	}
	pools_sweep(ui)
}

// Marks every record a stored style refers to and frees the others.
@(private)
pools_sweep :: proc(ui: ^UI) {
	p := &ui.pools
	Marks :: struct {
		filters, transforms, shadows, border_images, decorations, radii, positions: []bool,
	}
	m := Marks {
		filters       = make([]bool, len(p.filters.items), context.temp_allocator),
		transforms    = make([]bool, len(p.transforms.items), context.temp_allocator),
		shadows       = make([]bool, len(p.shadows.items), context.temp_allocator),
		border_images = make([]bool, len(p.border_images.items), context.temp_allocator),
		decorations   = make([]bool, len(p.decorations.items), context.temp_allocator),
		radii         = make([]bool, len(p.radii.items), context.temp_allocator),
		positions     = make([]bool, len(p.positions.items), context.temp_allocator),
	}
	calcs := make([]bool, len(p.calcs.exprs), context.temp_allocator)
	mark :: #force_inline proc(m: ^Marks, s: ^Style, calcs: []bool) {
		for l in ([]Length{s.width, s.height, s.min_width, s.min_height, s.max_width, s.max_height, s.flex_basis, s.text_indent, s.inset[0], s.inset[1], s.inset[2], s.inset[3]}) do calc_mark(calcs, l)
		for e in s.edge_calc do calcs[e] = true
		m.filters[s.filter] = true
		m.filters[s.backdrop_filter] = true
		m.transforms[s.transform] = true
		m.shadows[s.shadows] = true
		m.shadows[s.text_shadows] = true
		m.border_images[s.border_image_sizes] = true
		m.decorations[s.decorations] = true
		m.radii[s.radius] = true
		m.positions[s.object_position] = true
	}
	for i in 1 ..< len(ui.nodes) {
		if .Alive not_in ui.nodes[i].flags do continue
		mark(&m, ui.nodes[i].style, calcs)
		for &e in pseudo_entries(ui, u32(i)) do mark(&m, &e.style, calcs)
	}
	for _, &s in ui.anim_base do mark(&m, &s, calcs)
	// The expressions inside the records that stay.
	for r, k in p.radii.items do if m.radii[k] do for pair in r do for l in pair do calc_mark(calcs, l)
	for &t, k in p.transforms.items do if m.transforms[k] {
		calc_mark_transform(calcs, &t.list)
		for l in t.translate do calc_mark(calcs, l)
		for l in t.origin do calc_mark(calcs, l)
	}
	for b, k in p.border_images.items do if m.border_images[k] {
		for l in b.slice.lengths do calc_mark(calcs, l)
		for l in b.width.lengths do calc_mark(calcs, l)
		for l in b.outset.lengths do calc_mark(calcs, l)
	}
	for o, k in p.positions.items do if m.positions[k] do for off in o do calc_mark(calcs, off.len)
	calc_mark_parsed(ui, calcs)
	calcs_mark_lists(ui, calcs)
	calc_sweep(ui, calcs)
	pool_sweep(&p.filters, m.filters, ui.allocator)
	pool_sweep(&p.transforms, m.transforms, ui.allocator)
	pool_sweep(&p.shadows, m.shadows, ui.allocator)
	pool_sweep(&p.border_images, m.border_images, ui.allocator)
	pool_sweep(&p.decorations, m.decorations, ui.allocator)
	pool_sweep(&p.radii, m.radii, ui.allocator)
	pool_sweep(&p.positions, m.positions, ui.allocator)
}

// Marks the computed expressions in the UI's lists: those with container
// units (cq_bg_list and the like) hold what they came to. Every list's, in
// use or not: one not swept yet is found again by its contents.
@(private)
calcs_mark_lists :: proc(ui: ^UI, calcs: []bool) {
	if !ui.container_queries.units do return
	for l in ui.bg_lists {
		for sz in l.sizes {
			calc_mark(calcs, sz.w)
			calc_mark(calcs, sz.h)
		}
		for pos in l.positions do for o in pos do calc_mark(calcs, o.len)
		for im in l.images {
			for r in im.radii do calc_mark(calcs, r)
			for o in im.at do calc_mark(calcs, o.len)
			for st in im.stops do calc_mark(calcs, st.pos)
		}
	}
	for sh in ui.clip_shapes {
		for l in sh.v do calc_mark(calcs, l)
		for c in sh.radius do for l in c do calc_mark(calcs, l)
		for o in sh.at do calc_mark(calcs, o.len)
		for pt in sh.points do for l in pt do calc_mark(calcs, l)
	}
	for l in ui.grid_lists do for tracks in ([][]Grid_Track{l.tracks, l.auto_tracks}) do for tr in tracks {
		calc_mark(calcs, tr.min.len)
		calc_mark(calcs, tr.max.len)
	}
}

// Records in use in the UI's pools (garbage not swept yet included), for
// tests of their bounds.
// Internal: may change in any release.
pool_records :: proc(ui: ^UI) -> int {
	p := &ui.pools
	return pool_live(&p.filters) + pool_live(&p.transforms) + pool_live(&p.shadows) + pool_live(&p.border_images) +
		pool_live(&p.decorations) + pool_live(&p.radii) + pool_live(&p.positions) + calc_live(&p.calcs)
}

// --- Reading and writing a style's records ---
// The pointers stay valid until the next record is interned.

@(private)
style_filter :: #force_inline proc(ui: ^UI, ref: Filter_Ref) -> ^raster.Filters {
	return &ui.pools.filters.items[ref]
}

@(private)
style_transform :: #force_inline proc(ui: ^UI, s: ^Style) -> ^Transform {
	return &ui.pools.transforms.items[s.transform]
}

@(private)
style_shadows :: #force_inline proc(ui: ^UI, ref: Shadow_Ref) -> []Shadow {
	l := &ui.pools.shadows.items[ref]
	return l.items[:l.count]
}

@(private)
style_border_image :: #force_inline proc(ui: ^UI, s: ^Style) -> ^Border_Image_Sizes {
	return &ui.pools.border_images.items[s.border_image_sizes]
}

@(private)
style_radius :: #force_inline proc(ui: ^UI, s: ^Style) -> ^[4]Length_Pair {
	return &ui.pools.radii.items[s.radius]
}

@(private)
intern_filters :: proc(ui: ^UI, f: raster.Filters) -> Filter_Ref {
	f := f
	v: raster.Filters
	v.count = f.count
	copy(v.ops[:f.count], f.ops[:f.count]) // what lies past the count does not count
	return Filter_Ref(pool_intern(&ui.pools.filters, &v, ui.allocator))
}

@(private)
intern_transform :: proc(ui: ^UI, t: Transform) -> Transform_Ref {
	t := t
	v := t
	v.list = {}
	v.list.count = t.list.count
	copy(v.list.ops[:t.list.count], t.list.ops[:t.list.count])
	return Transform_Ref(pool_intern(&ui.pools.transforms, &v, ui.allocator))
}

@(private)
intern_shadows :: proc(ui: ^UI, l: Shadow_List) -> Shadow_Ref {
	l := l
	v: Shadow_List
	v.count = l.count
	copy(v.items[:l.count], l.items[:l.count])
	return Shadow_Ref(pool_intern(&ui.pools.shadows, &v, ui.allocator))
}

@(private)
intern_border_image :: proc(ui: ^UI, b: Border_Image_Sizes) -> Border_Image_Ref {
	v := b
	return Border_Image_Ref(pool_intern(&ui.pools.border_images, &v, ui.allocator))
}

@(private)
intern_decorations :: proc(ui: ^UI, l: Decoration_List) -> Decoration_Ref {
	l := l
	v: Decoration_List
	v.count = l.count
	copy(v.items[:l.count], l.items[:l.count])
	return Decoration_Ref(pool_intern(&ui.pools.decorations, &v, ui.allocator))
}

@(private)
intern_radius :: proc(ui: ^UI, r: [4]Length_Pair) -> Radius_Ref {
	v := r
	return Radius_Ref(pool_intern(&ui.pools.radii, &v, ui.allocator))
}

@(private)
intern_position :: proc(ui: ^UI, o: [2]Bg_Offset) -> Position_Ref {
	v := o
	return Position_Ref(pool_intern(&ui.pools.positions, &v, ui.allocator))
}

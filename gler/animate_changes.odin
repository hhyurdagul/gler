package gler

import raster "raster"

// `animate_changes`: the next change inside a node moves. Where its nodes are
// is kept; after the layout that follows, each node that is somewhere else in
// its parent starts back where it was (a transition of `translate` that Gler
// runs by itself), new ones fade in and removed ones leave a picture that
// fades (leave.odin).

@(private)
Changes :: struct {
	was:  [dynamic]Changes_Was, // parents before their children
	mark: []u32, // by node: its gen + 1 when it is in `was`
	ms:   i64,
}

@(private)
Changes_Was :: struct {
	node:   Node,
	parent: Node,
	at:     [2]f32, // its place in its parent (changes_at)
	scroll: [2]f32, // how far its parent was scrolled
	rect:   Rect, // where its box was
	off:    [2]f32, // and how far from it a transform showed it
}

// The most nodes it looks at: a change inside more is not animated.
@(private = "file")
CHANGES_MAX :: 20_000

@(private = "file")
CHANGES_EASE :: Timing{kind = .Bezier, p = {0.2, 0, 0, 1}}

// What is new waits for what makes room for it.
@(private = "file")
CHANGES_SHOW_EASE :: Timing{kind = .Bezier, p = {0.6, 0, 0.7, 1}}

@(private = "file")
CHANGES_GONE_MS :: 90

// Animates what the app changes inside `node` from now to the next `update`,
// over `ms`: nodes that end up elsewhere slide there from where they were,
// ones that are new fade in, and ones that were removed fade out. Call it
// right before the change (sorting rows, moving a card, inserting a block):
// a change without it, as while the user types or the window is resized,
// shows at once.
//
// Where a node was is where it showed: a dragged card that follows the pointer
// by a `transform`, or rows that step aside with a `translate`, settle from there
// when that goes with the change.
//
// Nodes are the same when their handles are: move them (`move_node`), rather
// than build them again. Scrolling is no move, but where the change left less
// to scroll and took an offset back: there things stay where they showed and
// slide. The tree itself is as after the change at once; so are sizes. Of
// more than 100 new nodes none fades in, and of more than 100 removed ones
// none out. Nothing moves when the user asked the system for less motion.
animate_changes :: proc(ui: ^UI, node: Node, ms: i64 = 200, loc := #caller_location) {
	i := index_of(ui, node, loc)
	if ms <= 0 || media_prefs(ui).reduced_motion || ui.nodes[i].style == nil do return
	for a := i; a != 0; a = ui.nodes[a].parent do if ui.nodes[a].style.display == .None do return
	c := &ui.changes
	if len(c.mark) < len(ui.nodes) {
		mark := make([]u32, len(ui.nodes) * 2, ui.allocator)
		copy(mark, c.mark)
		delete(c.mark, ui.allocator)
		c.mark = mark
	}
	if c.was == nil do c.was = make([dynamic]Changes_Was, ui.allocator)
	c.ms = ms
	changes_note(ui, i)
	if len(c.was) > CHANGES_MAX do changes_clear(ui)
}

@(private = "file")
changes_note :: proc(ui: ^UI, i: u32) {
	c, n := &ui.changes, &ui.nodes[i]
	if len(c.was) > CHANGES_MAX || .Styled not_in n.marks || n.style.display == .None || is_span(n.kind) do return
	if !changes_noted(ui, i) {
		append(&c.was, Changes_Was{node = handle(ui, i), parent = handle(ui, n.parent), at = changes_at(ui, i), scroll = ui.nodes[n.parent].scroll, rect = n.rect, off = changes_off(ui, i)})
		c.mark[i] = n.gen + 1
	}
	if n.kind == .Text do return // (its spans are its text)
	for k := n.first_child; k != 0; k = ui.nodes[k].next_sibling do changes_note(ui, k)
}

// Where node `i` is in its parent, whatever scrolls. A list's row is where it
// shows in the list: its box counts from the first row built, which is another
// one when rows above went, and the list scrolls by itself to hold its view.
@(private = "file")
changes_at :: proc(ui: ^UI, i: u32) -> [2]f32 {
	n := &ui.nodes[i]
	if n.parent == 0 do return {}
	p := &ui.nodes[n.parent]
	if p.kind == .List do return {n.rect.x, n.rect.y} - {p.rect.x, p.rect.y}
	return {n.box.x, n.box.y} - {p.box.x, p.box.y}
}

// How far from its box node `i`'s own transform shows its middle.
@(private = "file")
changes_off :: proc(ui: ^UI, i: u32) -> [2]f32 {
	n := &ui.nodes[i]
	if n.style.transform == 0 do return {}
	mid := [2]f32{n.rect.x + n.rect.w / 2, n.rect.y + n.rect.h / 2}
	return raster.affine_apply(style_matrix(ui, n.style, n.rect, 1), mid.x, mid.y) - mid
}

@(private)
changes_noted :: proc(ui: ^UI, i: u32) -> bool {
	return len(ui.changes.was) > 0 && int(i) < len(ui.changes.mark) && ui.changes.mark[i] == ui.nodes[i].gen + 1
}

@(private)
changes_clear :: proc(ui: ^UI) {
	c := &ui.changes
	for w in c.was do c.mark[w.node.index] = 0
	clear(&c.was)
}

@(private)
changes_destroy :: proc(ui: ^UI) {
	delete(ui.changes.was)
	delete(ui.changes.mark, ui.allocator)
}

// Node `i` is about to be removed: in an animated change it fades.
@(private)
changes_fade_ms :: proc(ui: ^UI, i: u32) -> i64 {
	return CHANGES_GONE_MS if changes_noted(ui, i) else 0
}

// Called by `update` after the stages: what moved starts where it was.
@(private)
changes_start :: proc(ui: ^UI) {
	c := &ui.changes
	if len(c.was) == 0 do return
	defer changes_clear(ui)
	window := Rect{0, 0, ui.size.x, ui.size.y}
	// How far each node is taken back with its ancestors: one that has another
	// parent now is placed from where it showed.
	shifts := make(map[u32][2]f32, context.temp_allocator)
	above :: proc(ui: ^UI, shifts: ^map[u32][2]f32, i: u32) -> (by: [2]f32) {
		for a := ui.nodes[i].parent; a != 0; a = ui.nodes[a].parent do by += shifts[a] or_else {}
		return
	}
	for moved in ([2]bool{false, true}) do for w in c.was {
		if !is_valid(ui, w.node) do continue
		i := w.node.index
		n := &ui.nodes[i]
		if n.parent == 0 || (n.parent != w.parent.index) != moved || n.style.display == .None do continue
		if n.style.position == .Fixed || n.style.position == .Sticky || .Popup in n.flags do continue
		by: [2]f32
		if moved {
			by = {w.rect.x, w.rect.y} - {n.rect.x, n.rect.y} - above(ui, &shifts, i)
		} else {
			by = w.at - changes_at(ui, i)
			// Its parent has less to scroll now and was scrolled further: the
			// layout took that back, which moved it on the screen (but for a box
			// placed in one further out, which does not scroll with its parent).
			p := &ui.nodes[n.parent]
			if clip_parent(ui, i) == n.parent do for axis in 0 ..< 2 do if w.scroll[axis] > p.scroll_max[axis] && p.scroll[axis] == p.scroll_max[axis] && p.kind != .List {
				by[axis] -= (w.scroll[axis] - p.scroll[axis]) * scroll_sign(ui, n.parent)[axis]
			}
		}
		by += w.off - changes_off(ui, i)
		if abs(by.x) < 0.5 && abs(by.y) < 0.5 do continue
		if !overlaps(w.rect, window) && !overlaps(n.rect, window) do continue
		// (From far outside it comes from just outside.)
		by = {clamp(by.x, -ui.size.x, ui.size.x), clamp(by.y, -ui.size.y, ui.size.y)}
		if changes_run(ui, i, .Translate, by, c.ms) do shifts[i] = by
	}
	// The new ones fade in, all or none (FADES_MAX: each is a layer of its own).
	new := make([dynamic]u32, context.temp_allocator)
	#reverse for w in c.was {
		if !is_valid(ui, w.node) do continue
		if ui.nodes[w.node.index].kind == .Text do continue
		for k := ui.nodes[w.node.index].first_child; k != 0; k = ui.nodes[k].next_sibling {
			n := &ui.nodes[k]
			// A list's row that came into view after one that slides, or before the
			// first that was there: with it.
			if .List_Row in n.flags && !changes_noted(ui, k) && n.style.display != .None {
				by := shifts[n.prev_sibling] or_else {}
				if n.prev_sibling == 0 do for q := n.next_sibling; q != 0; q = ui.nodes[q].next_sibling do if changes_noted(ui, q) {
					by = shifts[q] or_else {}
					break
				}
				if by != {} && changes_run(ui, k, .Translate, by, c.ms) {
					shifts[k] = by
					continue
				}
			}
			if changes_noted(ui, k) || n.style.display == .None || n.style.animation_name != 0 || .Popup in n.flags || !overlaps(n.rect, window) do continue
			append(&new, k)
		}
	}
	if len(new) <= FADES_MAX do for k in new do changes_run(ui, k, .Opacity, {}, c.ms)
}

// Runs `prop` of node `i` from `by` px away (`.Translate`, from where it is
// now when it still moves), or from nothing (`.Opacity`), to what its style
// says. False when the app's own animation has it.
@(private = "file")
changes_run :: proc(ui: ^UI, i: u32, prop: Prop, by: [2]f32, ms: i64) -> bool {
	n := &ui.nodes[i]
	if prop_has(node_ext(ui, i).animated, prop) do return false
	k := find_transition(ui, i, prop) // (the app's: this goes on from where it shows)
	base := ui.anim_base[i] or_else n.style^
	from, kind, ok := anim_get(ui, n.style, prop)
	to, to_kind, to_ok := anim_get(ui, &base, prop)
	if !ok || !to_ok || kind != to_kind do return false
	if prop == .Opacity do from[0] = 0
	else do from[0], from[1] = from[0] + by.x, from[1] + by.y
	if k >= 0 do drop_transition(ui, k)
	add_transition(ui, Running_Transition{
		node = handle(ui, i), prop = prop, kind = kind, vals = transition_vals(ui, prop, &from, &to, &from),
		start = clock_ms(ui), duration = ms, timing = CHANGES_SHOW_EASE if prop == .Opacity else CHANGES_EASE, rsf = 1, own = true,
	})
	if ui.anim_base == nil do ui.anim_base = make(map[u32]Style, ui.allocator)
	ui.anim_base[i] = base
	tick_node(ui, i)
	return true
}

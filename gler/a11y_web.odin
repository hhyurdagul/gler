#+build js
package gler

import "base:runtime"
import "core:mem"
import "core:time"

// The browser's accessibility backend (a11y.odin): web/gler.js keeps a
// mirror DOM over the canvas, one invisible element per Accessible with its
// ARIA role, name and states, which the browser hands to screen readers.
// After each update that recomputed the UI, the tree is diffed against the
// one last published and the changed nodes go to the page as one batch
// (`gler_a11y`, format below); what screen readers do on the mirror comes
// back as `a11y_do`, `a11y_set_value` and `a11y_set_text` through the
// exports at the end.
//
// A batch is a run of records, little-endian:
//
//	op u8 = 1, a node, new or changed:
//		index u32, gen u32, role u8 (Role, .Window = 0), states u16 (A11y_States),
//		level u8, live u8 (Live), flags u8 (bit 0: its name is its own text),
//		bounds 4 × f32, range 3 × f64, step f64, caret i32, anchor i32,
//		active u32 (the index of its active row, 0: none), place 2 × i32, name, description, value (each u32 length + UTF-8),
//		children i32 (-1: unchanged), then index u32 + gen u32 each
//	op u8 = 2, a node gone: index u32, gen u32
//	op u8 = 3, an announcement (`announce`): live u8 (Live), text (u32 length + UTF-8)
//
// Removals come first, then nodes in tree order, then announcements. An
// empty batch takes the mirror down (the UI is destroyed).

@(private)
A11y_Backend :: struct {
	tree:   []Accessible, // the tree last published (in arenas[side])
	frame:  u64,          // the ui.frame it was built at
	taken:  time.Tick,    // ...and when
	arenas: [2]mem.Dynamic_Arena, // one holds `tree`, the other takes the next
	side:   int,
	batch:  [dynamic]byte,
}

// Publishes what changed since the last batch. The tree is only rebuilt when
// an update recomputed the UI (every change, focus included, dirties it).
@(private)
a11y_backend_sync :: proc(ui: ^UI) {
	b := &ui.a11y_backend
	if b.tree != nil && (b.frame == ui.frame || a11y_waits(ui, b.taken)) do return
	b.frame = ui.frame
	b.taken = time.tick_now()
	ui.a11y_due = false
	tree := a11y_tree(ui)
	changes := a11y_diff(b.tree, tree)
	announcements := a11y_take_announcements(ui)
	if len(changes) == 0 && len(announcements) == 0 do return

	if b.batch == nil {
		for &a in b.arenas do mem.dynamic_arena_init(&a, ui.allocator, ui.allocator)
		b.batch = make([dynamic]byte, ui.allocator)
	}
	clear(&b.batch)
	// A node gone from the tree shows as a Children change of its parent;
	// its descendants go with it, so look for every node gone.
	for c in changes do if .Children in c.kinds {
		now := make(map[Node]struct{}, len(tree), context.temp_allocator)
		for a in tree do now[a.node] = {}
		for a in b.tree do if a.node not_in now {
			a11y_put(&b.batch, u8(2))
			a11y_put(&b.batch, a.node.index)
			a11y_put(&b.batch, a.node.gen)
		}
		break
	}
	for c in changes {
		a := &tree[c.index]
		a11y_put(&b.batch, u8(1))
		a11y_put(&b.batch, a.node.index)
		a11y_put(&b.batch, a.node.gen)
		a11y_put(&b.batch, u8(a.role) - 1)
		a11y_put(&b.batch, transmute(u16)a.states)
		a11y_put(&b.batch, a.level)
		a11y_put(&b.batch, u8(a.live))
		a11y_put(&b.batch, u8(a.text_name))
		a11y_put(&b.batch, a.bounds)
		a11y_put(&b.batch, a.range)
		a11y_put(&b.batch, a.step)
		a11y_put(&b.batch, a.caret)
		a11y_put(&b.batch, a.anchor)
		a11y_put(&b.batch, a.active.index)
		a11y_put(&b.batch, a.place)
		a11y_put_string(&b.batch, a.name)
		a11y_put_string(&b.batch, a.description)
		a11y_put_string(&b.batch, a.value)
		if c.kinds & {.Added, .Children} == {} {
			a11y_put(&b.batch, i32(-1))
			continue
		}
		a11y_put(&b.batch, i32(len(a.children)))
		for k in a.children {
			a11y_put(&b.batch, tree[k].node.index)
			a11y_put(&b.batch, tree[k].node.gen)
		}
	}
	for a in announcements {
		a11y_put(&b.batch, u8(3))
		a11y_put(&b.batch, u8(a.live))
		a11y_put_string(&b.batch, a.text)
	}
	gler_a11y(b.batch[:])
	if len(changes) == 0 do return // (the tree published is still the tree)

	// Keep the tree for the next diff: its strings point into node data
	// and temp memory.
	b.side = 1 - b.side
	arena := &b.arenas[b.side]
	mem.dynamic_arena_free_all(arena)
	allocator := mem.dynamic_arena_allocator(arena)
	kept := make([]Accessible, len(tree), allocator)
	kids := make([]i32, max(len(tree) - 1, 0), allocator) // every node but the window is a child once
	for a, k in tree {
		kept[k] = a
		kept[k].children = kids[:len(a.children)]
		copy(kept[k].children, a.children)
		kids = kids[len(a.children):]
		kept[k].name = clone(a.name, allocator)
		kept[k].description = clone(a.description, allocator)
		kept[k].value = clone(a.value, allocator)
	}
	b.tree = kept
}

@(private)
a11y_put :: proc(batch: ^[dynamic]byte, v: $T) {
	v := v
	append(batch, ..mem.ptr_to_bytes(&v)) // wasm is little-endian
}

@(private)
a11y_put_string :: proc(batch: ^[dynamic]byte, s: string) {
	a11y_put(batch, u32(len(s)))
	append(batch, s)
}

// The page's requests arrive as calls to the exports below, not here.
@(private)
a11y_backend_poll :: proc(ui: ^UI) -> bool {
	return false
}

@(private)
a11y_backend_destroy :: proc(ui: ^UI) {
	b := &ui.a11y_backend
	if b.batch == nil do return
	gler_a11y(nil)
	for &a in b.arenas do mem.dynamic_arena_destroy(&a)
	delete(b.batch)
	b^ = {}
}

// --- Requests from the mirror DOM (web/gler.js) ---

// The node the page names, if it still is in the UI (the mirror may lag).
@(private)
a11y_web_node :: proc(index, gen: u32) -> (^UI, Node, bool) {
	ui := web_ui
	node := Node{index, gen}
	if ui == nil || !is_valid(ui, node) do return nil, {}, false
	return ui, node, true
}

// A screen reader's click (Activate), or its focus moving into an element
// (Focus); `action` is an A11y_Action.
@(export)
gler_a11y_do :: proc "c" (index, gen: u32, action: i32) -> bool {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui, node, ok := a11y_web_node(index, gen)
	if !ok || action < 0 || action > i32(max(A11y_Action)) do return false
	done := a11y_do(ui, node, A11y_Action(action))
	web_handle_events(ui)
	return done
}

// A slider's value, set through its <input type=range>.
@(export)
gler_a11y_set_value :: proc "c" (index, gen: u32, value: f64) -> bool {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui, node, ok := a11y_web_node(index, gen)
	if !ok do return false
	done := a11y_set_value(ui, node, value)
	web_handle_events(ui)
	return done
}

// A field's whole text (the input buffer's `n` bytes) with the caret at
// byte `caret` of it, set through the IME textarea other than by typing: a
// replacement, a deletion from a soft keyboard, assistive technology
// setting its value.
@(export)
gler_a11y_set_text :: proc "c" (index, gen: u32, n, caret: i32) -> bool {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui, node, ok := a11y_web_node(index, gen)
	text, has_text := bridge_text(n)
	if !ok || !has_text do return false
	done := textarea_changed(ui, node, text, int(caret))
	web_handle_events(ui)
	return done
}

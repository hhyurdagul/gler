package skald

import "base:runtime"
import "core:fmt"

// Cascade layers (`@layer`, CSS Cascade 5). Layer names are shared by all
// sheets, as by a document's style sheets: `@layer base` in two sheets is
// one layer. Layers are ordered by where they are first named (an `@layer
// a, b;` statement or an `@layer a { ... }` block) in a block that applies
// now (its @media and @supports conditions hold), sheets in order; a layer
// named inside another (`a.b`, or `@layer b` in `@layer a { ... }`) is a
// sublayer, ordered among its parent's sublayers, which all come before the
// parent's own rules. Rules in no layer come after every layer. Normal
// declarations take that order (the last wins); `!important` ones the
// reverse, so an important declaration in the first layer beats one in no
// layer. Layers weigh more than specificity: `Match.key` holds a layer's
// rank above it (`layer_key`).
//
// The UA sheet's rules (but the title bar's) are in an anonymous layer of
// their own, the first one, so any app rule, in a layer or not, overrides
// them, as author styles override a browser's.

// The rank of rules in no layer, above every layer's.
@(private)
LAYER_UNLAYERED :: 127

// The bits of `Match.key` a declaration's layer rank sits in, above its
// specificity.
@(private)
LAYER_SHIFT :: 56

// What a declaration of rule `rule` in sheet `s` puts in `Match.key` for
// its layer: its rank, or for an `!important` one the reverse.
@(private)
layer_key :: #force_inline proc(s: ^Sheet, rule: ^Compiled_Rule, important: bool) -> u64 {
	rank := u64(LAYER_UNLAYERED) if rule.layer < 0 else u64(s.layer_rank[rule.layer])
	if important do rank = LAYER_UNLAYERED - rank
	return rank << LAYER_SHIFT
}

// Ranks every sheet's layers (`Sheet.layer_rank`) by the order above: after
// a sheet is added, replaced or removed, and when an @media condition
// around a layer's mention flips. Ranks 0 to 126: past 127 layers the
// later ones share the last rank, which `style_errors` reports.
@(private)
layer_order :: proc(ui: ^UI) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	Global :: struct {
		children: [dynamic]i32,
		rank:     u8,
	}
	State :: struct {
		ui:      ^UI,
		layers:  [dynamic]Global,
		ids:     map[string]i32,     // named layers by parent and name ("3/b")
		local:   [][]i32,            // each sheet's layers' global ones (-1: not named where it applies)
		next:    int,                // the next rank
		over:    Style_Error,        // the first layer past the last rank
	}
	st := State{ui = ui}
	st.layers = make([dynamic]Global, context.temp_allocator)
	st.ids = make(map[string]i32, context.temp_allocator)
	st.local = make([][]i32, len(ui.sheets), context.temp_allocator)
	append(&st.layers, Global{children = make([dynamic]i32, context.temp_allocator)}) // 0: no layer, the root
	register :: proc(st: ^State, si: int, l: i32) -> i32 {
		if g := st.local[si][l]; g >= 0 do return g
		layer := &st.ui.sheets[si].parsed.layers[l]
		parent: i32 = 0
		if layer.parent >= 0 do parent = register(st, si, layer.parent)
		key := ""
		if layer.name != "" {
			key = fmt.tprintf("%d/%s", parent, layer.name)
			if g, ok := st.ids[key]; ok {
				st.local[si][l] = g
				return g
			}
		}
		append(&st.layers, Global{children = make([dynamic]i32, context.temp_allocator)})
		g := i32(len(st.layers) - 1)
		append(&st.layers[parent].children, g)
		if key != "" do st.ids[key] = g
		st.local[si][l] = g
		return g
	}
	for &s, si in ui.sheets {
		st.local[si] = make([]i32, len(s.parsed.layers), context.temp_allocator)
		for &g in st.local[si] do g = -1
		use_loop: for u in s.parsed.layer_uses {
			for c in u.conditions do if c.kind != .Container && !c.holds do continue use_loop
			register(&st, si, u.layer)
		}
	}
	// Sublayers first, then the layer's own rules.
	rank :: proc(st: ^State, g: i32) {
		for c in st.layers[g].children do rank(st, c)
		if g == 0 do return
		if st.next >= LAYER_UNLAYERED && st.over.message == "" {
			// Which layer: the first one past the last rank.
			for local, si in st.local do for x, l in local do if x == g && st.over.message == "" {
				s := &st.ui.sheets[si]
				st.over = Style_Error{sheet = s.name, message = fmt.tprintf("more than %d cascade layers: '%s' and the layers after it share the precedence of the last one before them", LAYER_UNLAYERED, s.parsed.layers[l].path)}
				for u in s.parsed.layer_uses do if u.layer == i32(l) {
					st.over.line, st.over.col = u.line, u.col
					break
				}
			}
		}
		st.layers[g].rank = u8(min(st.next, LAYER_UNLAYERED - 1))
		st.next += 1
	}
	rank(&st, 0)
	changed := false
	for &s, si in ui.sheets do for g, l in st.local[si] {
		r: u8 = 0 // not named where it applies: its rules do not apply either
		if g >= 0 do r = st.layers[g].rank
		if s.layer_rank[l] != r do changed = true
		s.layer_rank[l] = r
	}
	if changed do ui.dirty += {.Style}
	// The overflow error, kept until the next order.
	x := &ui.style_index
	if !ui.config.quiet && st.over.message != "" && st.over.message != x.layer_error.message {
		fmt.eprintfln("skald: %s:%d:%d: %s", st.over.sheet, st.over.line, st.over.col, st.over.message)
	}
	layer_error_clear(ui)
	if st.over.message != "" {
		x.layer_error = st.over
		x.layer_error.sheet = clone(st.over.sheet, ui.allocator)
		x.layer_error.message = clone(st.over.message, ui.allocator)
	}
}

@(private)
layer_error_clear :: proc(ui: ^UI) {
	x := &ui.style_index
	delete(x.layer_error.sheet, ui.allocator)
	delete(x.layer_error.message, ui.allocator)
	x.layer_error = {}
}

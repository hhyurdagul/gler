package gler

import "core:mem"
import "core:slice"
import css "css"

// What the sheets' selectors are indexed by, rebuilt whenever a sheet is
// added, replaced or removed (`index_sheets`):
// - each selector under what its rightmost compound requires (an id, else a
//   class, else an element kind, else nothing), per pseudo-element, so a
//   node is matched only against the rules that can apply to it
//   (`collect_matches`). Rules inside @media stay indexed; matching reads
//   their `active` flag, so a flip needs no rebuild;
// - per class and state, which nodes a change of it can restyle
//   (`restyle_class`, `restyle_state` in node.odin);
// - the parsed values of `var()` declarations by their substituted tokens
//   (`var_parse_get`), so a restyle parses each distinct value once.

@(private)
Indexed_Selector :: struct {
	rule:  ^Compiled_Rule,
	sel:   ^css.Selector,
	sheet: u32, // its sheet's index in ui.sheets
	seq:   u32, // document order over all sheets (a rule's selectors are consecutive)
}

@(private)
Rule_Index :: struct {
	ids, classes: map[string][dynamic]Indexed_Selector,
	kinds:        [Kind][dynamic]Indexed_Selector,
	any:          [dynamic]Indexed_Selector,
}

// Which nodes a change of one class or state on a node can restyle.
@(private)
Invalidation :: struct {
	self:         bool, // a rightmost compound tests it: the node itself (and its pseudo-elements)
	siblings:     bool, // a compound before `+` or `~`, or inside :nth-*(of S), tests it: its later siblings and their subtrees
	deep_any:     bool, // a compound before ` ` or `>` tests it, in a selector whose rightmost compound any node can match: its subtree
	deep_kinds:   bit_set[Kind; u32],       // ...in selectors whose rightmost compound needs one of these kinds,
	deep_ids:     [dynamic]string,          // ids
	deep_classes: [dynamic]string,          // or classes: those of its descendants
	has:          bool, // a :has() argument tests it, on nodes inside the ones it is asked of: what `Style_Index.has` says of its ancestors
	has_any:      bool, // ...on nodes elsewhere (has_inside): what any :has() matches can change (restyle_by restyles the whole tree)
}

// The states a selector reads from the node's flags and focus: what
// `restyle_state` invalidates (the structural pseudo-classes change only
// with the tree, `restyle_children`).
@(private)
STATE_PSEUDOS :: css.Pseudo_Set{.Hover, .Active, .Focus, .Focus_Visible, .Focus_Within, .Disabled, .Enabled, .Placeholder_Shown, .Checked, .Indeterminate, .Empty, .Open, .Read_Only, .Read_Write, .Invalid}

// The most `var()` declaration parses kept (`var_parse_get`); past it the
// store starts over.
@(private)
VAR_PARSE_MAX :: 1024

@(private)
Var_Parse :: struct {
	decl:   ^Compiled_Decl,
	toks:   []css.Token, // the substituted value, texts copied (clone_tokens): they can come from a node's set_var
	values: []Prop_Value,
}

@(private)
Style_Index :: struct {
	arena:      ^mem.Dynamic_Arena, // the rule index and the invalidations
	rules:      [css.Pseudo_Element]Rule_Index,
	classes:    map[string]Invalidation,
	states:     [css.Pseudo]Invalidation,
	has:        Invalidation, // what the compounds with a :has() style when its answer changes (restyle_has)
	has_any:    bool,         // some :has() reads nodes outside the one it is asked of (`Invalidation.has_any`)
	var_parses: map[u64]Var_Parse, // by var_parse_hash, on ui.allocator
	var_retired: [dynamic]Var_Parse, // replaced while a cascade may still point into them: freed when it ends
	var_fonts:  int,                // font families when they were parsed (font-family values resolve against them)
	node_vars:  map[u32]Node_Vars,  // by node index, on ui.allocator (`node_vars_store`)
	highlight:  string,             // the ::highlight() name being matched (highlight_looks)
	hits:       [dynamic]^Indexed_Selector, // collect_matches' own, kept between calls
	matches:    [dynamic]Match,             // matches_buffer
	layer_error: Style_Error,       // more layers than ranks (layer_order), on ui.allocator; message "" for none
}

// The custom properties node `i` declares, as its cascade resolved them
// (one entry per name, their names and tokens copied: a value set with
// `set_var` goes when it is set again), kept by the first restyle that
// walks past it to a node below, so the next ones take them as they are
// instead of matching its rules again (`restyle_walk`). They hold while
// the node is the same (`gen`) and its cascade resolves them alike
// (`hash`, its `vars_hash`), and the sheets stay: `index_sheets` forgets
// them.
@(private)
Node_Vars :: struct {
	gen:  u32,
	hash: u64,
	vars: []Var_Entry,
}

// A requirement of the rightmost compound a selector is indexed by.
@(private)
Selector_Key :: struct {
	by:   enum u8 {Any, Id, Class, Kind},
	name: string,
	kind: Kind,
}

// The keys a selector whose rightmost compound is `c` is indexed by (into
// `out`; none: any node can match it): what `c` requires, an id, else a
// class, else an element kind (`:root` is the root's); failing those, the
// keys of each selector of an :is() or :where() in it (`&`, the parent's
// selectors, is one), when each has some: a node it matches matches one of
// them, and so has one of their keys.
@(private)
selector_keys :: proc(c: ^css.Compound, out: ^[dynamic]Selector_Key) {
	if c.id != "" {
		append(out, Selector_Key{by = .Id, name = c.id})
		return
	}
	if len(c.classes) > 0 {
		append(out, Selector_Key{by = .Class, name = c.classes[0]})
		return
	}
	if c.type_name != "" {
		for name, k in KIND_NAMES do if name == c.type_name {
			append(out, Selector_Key{by = .Kind, kind = k})
			return
		}
		if heading_type(c.type_name) != 0 {
			append(out, Selector_Key{by = .Kind, kind = .Text})
			return
		}
	}
	if .Root in c.pseudos {
		append(out, Selector_Key{by = .Kind, kind = .Root})
		return
	}
	start := len(out)
	fn_loop: for &fn in c.fns do if fn.kind == .Is || fn.kind == .Where {
		for &a in fn.args {
			at := len(out)
			selector_keys(&a.compounds[len(a.compounds) - 1], out)
			if len(out) == at {
				resize(out, start) // this argument can match any node
				continue fn_loop
			}
			// The same key twice would test the node twice.
			for k := at; k < len(out); {
				if slice.contains(out[start:at], out[k]) {
					unordered_remove(out, k)
				} else {
					k += 1
				}
			}
		}
		return
	}
}

// Rebuilds the index, the pseudo-elements the sheets style and what their
// selectors reach after a sheet changed; forgets the parsed var() values.
@(private)
index_sheets :: proc(ui: ^UI) {
	ui.pseudo_elements = {}
	ui.selector_reach = {}
	ui.container_queries.rules = false
	for s in ui.sheets do for r in s.rules {
		if len(r.decls) == 0 do continue // nothing left after compiling: it styles nothing
		ui.pseudo_elements += r.elements
		for sel in r.selectors do ui.selector_reach += sel.reach
		if len(r.containers) > 0 do ui.container_queries.rules = true
	}
	ui.pseudo_elements -= {.None}
	layer_order(ui)
	// The whole tree is styled again: containers are measured anew.
	clear(&ui.container_queries.sizes)
	ui.pools.lists.stale = true // the old sheets' lists may be garbage (lists_collect)

	x := &ui.style_index
	var_parse_clear(ui)
	node_vars_clear(ui)
	if x.arena == nil {
		x.arena = new(mem.Dynamic_Arena, ui.allocator)
		mem.dynamic_arena_init(x.arena, ui.allocator, ui.allocator)
	} else {
		mem.dynamic_arena_free_all(x.arena)
	}
	x.rules = {}
	x.states = {}
	x.has, x.has_any = {}, false
	context.allocator = mem.dynamic_arena_allocator(x.arena)
	x.classes = make(map[string]Invalidation)
	for &ri in x.rules {
		ri.ids = make(map[string][dynamic]Indexed_Selector)
		ri.classes = make(map[string][dynamic]Indexed_Selector)
	}
	seq: u32
	keys := make([dynamic]Selector_Key, context.temp_allocator)
	for &s, si in ui.sheets do for &r in s.rules do if len(r.decls) > 0 do for &sel in r.selectors {
		ri := &x.rules[sel.pseudo_element]
		clear(&keys)
		selector_keys(&sel.compounds[len(sel.compounds) - 1], &keys)
		if len(keys) == 0 do append(&keys, Selector_Key{})
		e := Indexed_Selector{rule = &r, sel = &sel, sheet = u32(si), seq = seq}
		seq += 1
		// In several buckets, a node with more than one of the keys tests
		// it more than once: collect_matches counts a rule once.
		for key in keys {
			switch key.by {
			case .Id:
				_, bucket, _, _ := map_entry(&ri.ids, key.name)
				append(bucket, e)
			case .Class:
				_, bucket, _, _ := map_entry(&ri.classes, key.name)
				append(bucket, e)
			case .Kind:
				append(&ri.kinds[key.kind], e)
			case .Any:
				append(&ri.any, e)
			}
			index_features(x, sel.compounds, key, {.Self}, .No)
		}
	}
}

@(private)
Feature_Place :: enum u8 {
	Self,     // in a rightmost compound (of the selector, or of an argument applying to the same node)
	Deep,     // before a descendant or child combinator: the node is an ancestor
	Siblings, // before `+` or `~`, or in :nth-*(of S): the node is an earlier sibling
}

// Whether the compounds are (in) a :has() argument, and which nodes they
// then test: `Invalidation.has`, `has_any`.
@(private)
Has_Place :: enum u8 {
	No,
	Inside,
	Anywhere,
}

// Whether :has(`args`) reads only nodes inside the one it is asked of: no
// `+` or `~` at the start, and in its functions one compound (`:not(.p .q)`
// could look above).
@(private)
has_inside :: proc(args: []css.Selector) -> bool {
	for a in args {
		#partial switch a.compounds[0].combinator {
		case .Next_Sibling, .Subsequent_Sibling: return false
		}
		for c in a.compounds do for fn in c.fns do for inner in fn.args {
			if fn.kind == .Has || len(inner.compounds) > 1 || len(inner.compounds[0].fns) > 0 do return false
		}
	}
	return true
}

// Notes where each class and state the compounds test sits; `key` is the
// rightmost compound of the whole selector (the nodes a Deep change reaches);
// `in_has`: whether the compounds are in a :has() argument.
@(private)
index_features :: proc(x: ^Style_Index, compounds: []css.Compound, key: Selector_Key, rightmost: bit_set[Feature_Place], in_has: Has_Place) {
	last := len(compounds) - 1
	for &c, k in compounds {
		place := rightmost
		if k < last {
			#partial switch compounds[k + 1].combinator {
			case .Next_Sibling, .Subsequent_Sibling: place = {.Siblings}
			case:                                    place = {.Deep}
			}
		}
		for class in c.classes {
			_, inv, _, _ := map_entry(&x.classes, class)
			invalidation_add(inv, place, key)
			inv.has ||= in_has == .Inside
			inv.has_any ||= in_has == .Anywhere
		}
		for p in c.pseudos & STATE_PSEUDOS {
			invalidation_add(&x.states[p], place, key)
			x.states[p].has ||= in_has == .Inside
			x.states[p].has_any ||= in_has == .Anywhere
		}
		for &fn in c.fns {
			args_place := place
			#partial switch fn.kind {
			case .Nth_Child, .Nth_Last_Child, .Nth_Of_Type, .Nth_Last_Of_Type: args_place += {.Siblings}
			}
			args_has := in_has
			if fn.kind == .Has {
				args_has = .Inside if in_has == .No && has_inside(fn.args) else .Anywhere
				invalidation_add(&x.has, place, key)
				x.has_any ||= args_has == .Anywhere
			}
			for &a in fn.args do index_features(x, a.compounds, key, args_place, args_has)
		}
	}
}

@(private)
invalidation_add :: proc(inv: ^Invalidation, place: bit_set[Feature_Place], key: Selector_Key) {
	if .Self in place do inv.self = true
	if .Siblings in place do inv.siblings = true
	if .Deep not_in place || inv.deep_any do return
	switch key.by {
	case .Any:   inv.deep_any = true
	case .Kind:  inv.deep_kinds += {key.kind}
	case .Id:    if !slice.contains(inv.deep_ids[:], key.name) do append(&inv.deep_ids, key.name)
	case .Class: if !slice.contains(inv.deep_classes[:], key.name) do append(&inv.deep_classes, key.name)
	}
}

// Whether node `i` is one a Deep invalidation reaches by its keys.
@(private)
invalidation_reaches :: proc(ui: ^UI, i: u32, inv: ^Invalidation) -> bool {
	if ui.nodes[i].kind in inv.deep_kinds do return true
	if id := ui.nodes[i].id; id != "" && slice.contains(inv.deep_ids[:], id) do return true
	if len(inv.deep_classes) > 0 do for c in ui.nodes[i].classes do if slice.contains(inv.deep_classes[:], c) do return true
	return false
}

@(private)
style_index_destroy :: proc(ui: ^UI) {
	x := &ui.style_index
	var_parse_clear(ui)
	node_vars_clear(ui)
	delete(x.node_vars)
	delete(x.var_parses)
	delete(x.var_retired)
	delete(x.hits)
	delete(x.matches)
	layer_error_clear(ui)
	if x.arena != nil {
		mem.dynamic_arena_destroy(x.arena)
		free(x.arena, ui.allocator)
	}
	x^ = {}
}

// --- var() declaration values -------------------------------------------------

@(private)
var_parse_hash :: proc(decl: ^Compiled_Decl, toks: []css.Token) -> u64 {
	h: u64 = 0xcbf29ce484222325
	mix :: #force_inline proc(h: ^u64, v: u64) {
		h^ = (h^ ~ v) * 0x100000001b3
	}
	mix(&h, u64(uintptr(decl)))
	for t in toks {
		mix(&h, u64(t.kind))
		mix(&h, transmute(u64)t.num)
		for b in transmute([]byte)t.text do mix(&h, u64(b))
		mix(&h, 0xff)
		for b in transmute([]byte)t.unit do mix(&h, u64(b))
	}
	return h
}

@(private)
same_tokens :: proc(a, b: []css.Token) -> bool {
	if len(a) != len(b) do return false
	for t, k in a {
		u := b[k]
		if t.kind != u.kind || t.num != u.num || t.text != u.text || t.unit != u.unit do return false
	}
	return true
}

// The values declaration `decl` parsed to when its var() references last
// substituted to `toks`; `hash` keys `var_parse_put`.
@(private)
var_parse_get :: proc(ui: ^UI, decl: ^Compiled_Decl, toks: []css.Token) -> (values: []Prop_Value, hash: u64, ok: bool) {
	x := &ui.style_index
	if x.var_fonts != len(ui.fonts.families) {
		var_parse_retire_all(ui) // the cascade running may point into them: freed when it ends
		x.var_fonts = len(ui.fonts.families)
	}
	hash = var_parse_hash(decl, toks)
	if e, found := &x.var_parses[hash]; found && e.decl == decl && same_tokens(e.toks, toks) do return e.values, hash, true
	return nil, hash, false
}

// Keeps what `decl` parsed to from `toks` (with the large values they
// point to); returns the kept values.
@(private)
var_parse_put :: proc(ui: ^UI, hash: u64, decl: ^Compiled_Decl, toks: []css.Token, values: []Prop_Value) -> []Prop_Value {
	x := &ui.style_index
	if x.var_parses == nil do x.var_parses = make(map[u64]Var_Parse, ui.allocator)
	if x.var_retired == nil do x.var_retired = make([dynamic]Var_Parse, ui.allocator)
	if len(x.var_parses) >= VAR_PARSE_MAX do var_parse_retire_all(ui)
	if old, found := x.var_parses[hash]; found do append(&x.var_retired, old)
	e := Var_Parse{decl = decl, toks = clone_tokens(toks, ui.allocator), values = clone_values(values, ui.allocator)}
	x.var_parses[hash] = e
	return e.values
}

// Frees the parses replaced during the cascade that just ended.
@(private)
var_parse_free_retired :: proc(ui: ^UI) {
	x := &ui.style_index
	for e in x.var_retired {
		free_tokens(e.toks, ui.allocator)
		free_values(e.values, ui.allocator)
	}
	clear(&x.var_retired)
}

@(private)
var_parse_retire_all :: proc(ui: ^UI) {
	x := &ui.style_index
	if len(x.var_parses) == 0 do return
	for _, e in x.var_parses do append(&x.var_retired, e)
	clear(&x.var_parses)
}

@(private)
var_parse_clear :: proc(ui: ^UI) {
	var_parse_retire_all(ui)
	var_parse_free_retired(ui)
}

// --- Custom properties of declaring nodes ------------------------------------

// Keeps `env`, node `i`'s custom properties as its cascade resolves them.
@(private)
node_vars_store :: proc(ui: ^UI, i: u32, env: ^Var_Env) {
	x := &ui.style_index
	n := &ui.nodes[i]
	if x.node_vars == nil do x.node_vars = make(map[u32]Node_Vars, ui.allocator)
	if e, found := x.node_vars[i]; found do node_vars_free(ui, e)
	vars := make([]Var_Entry, len(env.vars), ui.allocator)
	for v, k in env.vars do vars[k] = Var_Entry{name = clone(v.name, ui.allocator), value = clone_tokens(v.value, ui.allocator), state = v.state}
	x.node_vars[i] = Node_Vars{gen = n.gen, hash = n.vars_hash, vars = vars}
}

// The custom properties node `i` passes down, chained to `parent`, as its
// last cascade resolved them; false when they are not kept.
@(private)
node_vars_env :: proc(ui: ^UI, i: u32, parent: ^Var_Env, env: ^Var_Env) -> bool {
	e, found := ui.style_index.node_vars[i]
	if !found || e.gen != ui.nodes[i].gen || e.hash != ui.nodes[i].vars_hash do return false
	env.node = i
	env.parent = parent
	env.vars = make([dynamic]Var_Entry, len(e.vars), context.temp_allocator)
	copy(env.vars[:], e.vars)
	env.stack = nil
	return true
}

@(private)
node_vars_free :: proc(ui: ^UI, e: Node_Vars) {
	for v in e.vars {
		delete(v.name, ui.allocator)
		free_tokens(v.value, ui.allocator)
	}
	delete(e.vars, ui.allocator)
}

@(private)
node_vars_clear :: proc(ui: ^UI) {
	x := &ui.style_index
	for _, e in x.node_vars do node_vars_free(ui, e)
	clear(&x.node_vars)
}

// `toks` with their texts and units copied after them, in one block of
// `allocator`, so they hold whatever the texts pointed into (a sheet, a
// node's `set_var` value, temp memory); `free_tokens` frees the block.
@(private)
clone_tokens :: proc(toks: []css.Token, allocator: mem.Allocator) -> []css.Token {
	if len(toks) == 0 do return nil
	head := len(toks) * size_of(css.Token)
	size := head
	for t in toks do size += len(t.text) + len(t.unit)
	block, _ := mem.alloc(size, align_of(css.Token), allocator)
	out := ([^]css.Token)(block)[:len(toks)]
	bytes := ([^]u8)(block)[head:size]
	at := 0
	place :: proc(s: string, bytes: []u8, at: ^int) -> string {
		if s == "" do return ""
		copy(bytes[at^:], s)
		at^ += len(s)
		return string(bytes[at^ - len(s):at^])
	}
	for t, k in toks {
		out[k] = t
		out[k].text = place(t.text, bytes, &at)
		out[k].unit = place(t.unit, bytes, &at)
	}
	return out
}

@(private)
free_tokens :: proc(toks: []css.Token, allocator: mem.Allocator) {
	if toks != nil do free(rawptr(raw_data(toks)), allocator)
}

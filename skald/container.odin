package skald

import "core:fmt"
import "core:math"
import "core:strings"
import css "css"

// Container queries (`@container`, CSS Conditional 5). A box with
// `container-type: size` or `inline-size` is a query container: rules in an
// `@container [name] (query)` block apply to an element when the nearest
// container above it (with that `container-name`, and contained along the
// axes the query reads) satisfies the query, measured on its content box.
// The container is size-contained along those axes (measure, layout.odin):
// its size there does not depend on what it holds, so the styles a query
// picks cannot change the size it measured.
//
// Queries depend on layout, which depends on styles: the cascade measures
// each container as the last layout left it and notes it (`Container_Queries.
// sizes`); after a layout, a container whose content box changed restyles
// its subtree when some @container condition reads differently at the new
// size (`container_sync`), and it is laid out again, at most
// CONTAINER_ROUNDS times in an update. Layouts that keep moving a queried
// size past that (a container sized by something its own queries change,
// through an aspect ratio or a sibling) keep the styles of the last round.

Container_Type :: enum u8 {
	Normal,      // not a container for size queries
	Size,        // both axes
	Inline_Size, // the inline axis
}

// `container-name`: an index into the UI's name lists; 0 = none.
Container_Name_Ref :: distinct u16

// Rounds of restyling and laying out again in one update (see above).
@(private)
CONTAINER_ROUNDS :: 8

@(private)
Container_Queries :: struct {
	names:      [dynamic][]string, // container-name lists (Container_Name_Ref); [0] none
	name_index: List_Index,
	sizes:      map[u32]Container_Size, // containers the cascade measured, by node (container_measure)
	rules:      bool,                   // some sheet has @container rules (index_sheets)
}

// What the cascade measured a container at: its content box, and what
// lengths in queries resolve against (its font size for em, the root's for
// rem, the window for vw and vh).
@(private)
Container_Env :: struct {
	size:     [2]f32,
	em, rem:  f32,
	viewport: [2]f32,
}

@(private)
Container_Size :: struct {
	gen: u32,
	env: Container_Env,
}

@(private)
container_destroy :: proc(ui: ^UI) {
	q := &ui.container_queries
	for l in q.names {
		for s in l do delete(s, ui.allocator)
		delete(l, ui.allocator)
	}
	delete(q.names)
	delete(q.name_index)
	delete(q.sizes)
	q^ = {}
}

// `container-name: none | <ident>+`.
@(private)
parse_container_name :: proc(ui: ^UI, comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	if len(comps) == 1 && comps[0].tok.kind == .Ident && comps[0].tok.text == "none" {
		append(out, Prop_Value{.Container_Name, Container_Name_Ref(0)})
		return ""
	}
	items := make([]string, len(comps), context.temp_allocator)
	for c, k in comps {
		if c.tok.kind != .Ident do return fmt.tprintf("'container-name' takes none or names, got %s", css.token_string(c.tok))
		switch c.tok.text {
		case "none", "and", "or", "not", "initial", "inherit", "unset", "revert", "revert-layer", "default":
			return fmt.tprintf("'%s' cannot be a container name", c.tok.text)
		}
		items[k] = c.tok.text
	}
	q := &ui.container_queries
	if len(q.names) == 0 do append(&q.names, nil)
	h := content_hash(&items)
	ref, found := list_find(&q.name_index, h, q.names[1:], items, same_slice) // [0]: none
	ref += 1
	if !found {
		if len(q.names) >= 65536 do return "too many 'container-name' values"
		owned := make([]string, len(items), ui.allocator)
		for &s, k in owned do s = strings.clone(items[k], ui.allocator)
		append(&q.names, owned)
		ref = len(q.names) - 1
		list_note(&q.name_index, h, ref - 1, ui.allocator)
	}
	append(out, Prop_Value{.Container_Name, Container_Name_Ref(ref)})
	return ""
}

// `container: <name> [/ <type>]`, `none [/ <type>]`.
@(private)
parse_container_shorthand :: proc(ui: ^UI, comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	slash := len(comps)
	for c, k in comps do if c.tok.kind == .Delim && c.tok.text == "/" {
		slash = k
		break
	}
	if slash == 0 do return "'container' takes a name (or none), then '/' and a type"
	if err := parse_container_name(ui, comps[:slash], out); err != "" do return err
	type: Value = Keyword(Container_Type.Normal)
	if slash < len(comps) {
		if slash != len(comps) - 2 do return "'container' takes one type after '/'"
		err: string
		type, err = parse_keyword(comps[slash + 1], "container", PROP_INFO[.Container_Type].options)
		if err != "" do return err
	}
	append(out, Prop_Value{.Container_Type, type})
	return ""
}

// The names of a style's container-name.
@(private)
container_names :: proc(ui: ^UI, s: ^Style) -> []string {
	if s.container_name == 0 || int(s.container_name) >= len(ui.container_queries.names) do return nil
	return ui.container_queries.names[s.container_name]
}

// The physical axes (bit 0: x, bit 1: y) a container type contains in
// writing mode `wm`.
@(private)
contained_axes :: proc(t: Container_Type, wm: Writing_Mode) -> u8 {
	switch t {
	case .Normal:      return 0
	case .Size:        return 3
	case .Inline_Size: return 2 if is_vertical(wm) else 1
	}
	return 0
}

// Whether node `i`'s size along layout `axis` (in box `b`'s frame) is
// contained: its content adds nothing to it.
@(private)
size_contained :: #force_inline proc(b: Lay_Box, axis: int) -> bool {
	if b.s.container_type == .Normal do return false
	return contained_axes(b.s.container_type, b.s.writing_mode) & (1 << u8(phys_axis(b, axis))) != 0
}

// --- features -----------------------------------------------------------------

@(private)
Container_Feature :: enum u8 {
	Width,
	Height,
	Inline_Size,
	Block_Size,
	Aspect_Ratio,
	Orientation,
}

@(private)
CONTAINER_FEATURES := [Container_Feature]string {
	.Width        = "width",
	.Height       = "height",
	.Inline_Size  = "inline-size",
	.Block_Size   = "block-size",
	.Aspect_Ratio = "aspect-ratio",
	.Orientation  = "orientation",
}

@(private)
container_feature :: proc(name: string) -> (Container_Feature, bool) {
	for n, f in CONTAINER_FEATURES do if n == name do return f, true
	return {}, false
}

// Checks a container query's features and values and returns the first
// error; a feature Skald does not know or a value it cannot read becomes
// Unknown (neither true nor false), as in @media.
@(private)
container_validate :: proc(c: ^css.Cond) -> string {
	if c == nil do return ""
	first := ""
	#partial switch c.kind {
	case .Or, .And, .Not:
		for q in c.children do if err := container_validate(q); err != "" && first == "" do first = err
	case .Never:
		// A function: style() and scroll-state() queries are not supported.
		c.kind = .Unknown
		return fmt.tprintf("'%s()' container queries are not supported (only size features)", c.name)
	case .Feature:
		err := ""
		f, known := container_feature(c.name)
		if !known {
			err = fmt.tprintf("unknown container feature '%s' (width, height, inline-size, block-size, aspect-ratio, orientation)", c.name)
		} else if f == .Orientation {
			if c.prefixed || c.range {
				err = "'orientation' takes no min-/max- prefix or range"
			} else if c.n == 1 {
				_, ident, e := feature_value(.Discrete, c.values[0])
				if e != "" || (ident != "portrait" && ident != "landscape") do err = "invalid value for 'orientation' (portrait, landscape)"
			}
		} else {
			for k in 0 ..< int(c.n) {
				ok := false
				if f == .Aspect_Ratio {
					_, _, e := feature_value(.Ratio, c.values[k])
					ok = e == ""
				} else {
					_, ok = container_length(c.values[k], &Container_Env{})
				}
				if !ok {
					err = fmt.tprintf("'%s': expected a %s", c.name, "ratio like 16/9" if f == .Aspect_Ratio else "length (px, em, rem, vw, vh, vmin, vmax, pt, cm, mm, in)")
					break
				}
			}
		}
		if err != "" {
			c.kind = .Unknown
			return err
		}
	}
	return first
}

// A length in a container query, in px: em from the container's font size,
// rem the root's, viewport units the window's.
@(private)
container_length :: proc(toks: []css.Token, env: ^Container_Env) -> (f64, bool) {
	em, rem, viewport := env.em, env.rem, env.viewport
	if len(toks) != 1 do return 0, false
	t := toks[0]
	#partial switch t.kind {
	case .Number:
		return 0, t.num == 0
	case .Dimension:
		switch strings.to_lower(t.unit, context.temp_allocator) {
		case "px":   return t.num, true
		case "em":   return t.num * f64(em), true
		case "rem":  return t.num * f64(rem), true
		case "vw":   return t.num * f64(viewport.x) / 100, true
		case "vh":   return t.num * f64(viewport.y) / 100, true
		case "vmin": return t.num * f64(min(viewport.x, viewport.y)) / 100, true
		case "vmax": return t.num * f64(max(viewport.x, viewport.y)) / 100, true
		case "pt":   return t.num * 4 / 3, true
		case "cm":   return t.num * 96 / 2.54, true
		case "mm":   return t.num * 96 / 25.4, true
		case "in":   return t.num * 96, true
		}
	}
	return 0, false
}

// The physical axes (bit 0: x, bit 1: y) condition `c` reads of a
// container in writing mode `wm`.
@(private)
container_reads :: proc(c: ^css.Cond, wm: Writing_Mode) -> u8 {
	if c == nil do return 0
	#partial switch c.kind {
	case .Or, .And, .Not:
		out: u8
		for q in c.children do out |= container_reads(q, wm)
		return out
	case .Feature:
		f, _ := container_feature(c.name)
		vertical := is_vertical(wm)
		switch f {
		case .Width:        return 1
		case .Height:       return 2
		case .Inline_Size:  return 2 if vertical else 1
		case .Block_Size:   return 1 if vertical else 2
		case .Aspect_Ratio, .Orientation: return 3
		}
	}
	return 0
}

// Three-valued truth of container query `c` on container `n` measured as
// `env` has it.
@(private)
container_truth :: proc(ui: ^UI, c: ^css.Cond, n: u32, env: ^Container_Env) -> Truth {
	size := env.size
	switch c.kind {
	case .Never, .Supports_Decl, .Supports_Selector, .Media_Type:
		return .False
	case .Unknown:
		return .Unknown
	case .And:
		out := Truth.True
		for q in c.children {
			switch container_truth(ui, q, n, env) {
			case .False:   return .False
			case .Unknown: out = .Unknown
			case .True:
			}
		}
		return out
	case .Or:
		out := Truth.False
		for q in c.children {
			switch container_truth(ui, q, n, env) {
			case .True:    return .True
			case .Unknown: out = .Unknown
			case .False:
			}
		}
		return out
	case .Not:
		switch container_truth(ui, c.children[0], n, env) {
		case .False:   return .True
		case .True:    return .False
		case .Unknown: return .Unknown
		}
	case .Feature:
		s := &ui.nodes[n].style
		f, _ := container_feature(c.name)
		vertical := is_vertical(s.writing_mode)
		now: f64
		switch f {
		case .Width:        now = f64(size.x)
		case .Height:       now = f64(size.y)
		case .Inline_Size:  now = f64(size.y if vertical else size.x)
		case .Block_Size:   now = f64(size.x if vertical else size.y)
		case .Aspect_Ratio: now = f64(size.x) / f64(size.y) if size.y > 0 else math.inf_f64(1)
		case .Orientation:
			portrait := size.y >= size.x
			if c.n == 0 do return .True // boolean context: some orientation
			_, ident, _ := feature_value(.Discrete, c.values[0])
			return .True if (ident == "portrait") == portrait else .False
		}
		if c.n == 0 do return .True if now != 0 else .False
		for k in 0 ..< int(c.n) {
			v: f64
			if f == .Aspect_Ratio {
				v, _, _ = feature_value(.Ratio, c.values[k])
			} else {
				v, _ = container_length(c.values[k], env)
			}
			// Sizes are f32: values within its rounding of each other are equal.
			eps := 1e-6 * min(max(1, abs(v)), 1e30)
			ok: bool
			switch c.cmps[k] {
			case .Lt: ok = now < v - eps
			case .Le: ok = now <= v + eps
			case .Eq: ok = abs(now - v) <= eps
			case .Ge: ok = now >= v - eps
			case .Gt: ok = now > v + eps
			}
			if !ok do return .False
		}
		return .True
	}
	return .False
}

// Whether node `n` can answer `cond`: a size container (any container for
// a query that only names one) with its name, contained along what the
// query reads.
@(private)
container_answers :: proc(ui: ^UI, n: u32, cond: ^css.Condition) -> bool {
	s := &ui.nodes[n].style
	if cond.name != "" {
		found := false
		for name in container_names(ui, s) do if name == cond.name {
			found = true
			break
		}
		if !found do return false
	}
	if cond.root == nil do return s.container_type != .Normal || cond.name != ""
	if s.container_type == .Normal do return false
	reads := container_reads(cond.root, s.writing_mode)
	return reads & contained_axes(s.container_type, s.writing_mode) == reads
}

// Container `n` now: its content box as the last layout left it, its
// font size, the root's, the window.
@(private)
container_env :: proc(ui: ^UI, n: u32) -> Container_Env {
	r := ui.nodes[n].rect
	e := laid_out_edges(ui, n)
	rem := ui.nodes[ui.root].style.font_size if ui.root != 0 else 16
	return {{max(r.w - e.x, 0), max(r.h - e.y, 0)}, ui.nodes[n].style.font_size, rem, ui.size}
}

// What the cascade measures container `n` at: what was noted (its
// descendants' styles all read that), else what it is now, noted.
@(private)
container_measure :: proc(ui: ^UI, n: u32) -> ^Container_Env {
	q := &ui.container_queries
	if q.sizes == nil do q.sizes = make(map[u32]Container_Size, ui.allocator)
	gen := ui.nodes[n].gen
	_, e, new, _ := map_entry(&q.sizes, n)
	if new || e.gen != gen do e^ = {gen, container_env(ui, n)}
	return &e.env
}

// Whether every @container condition around `rule` holds for node `i` (for
// one of its pseudo-elements when `pseudo`: its originating node can be the
// container then).
@(private)
container_rule_holds :: proc(ui: ^UI, i: u32, rule: ^Compiled_Rule, pseudo: bool) -> bool {
	for cond in rule.containers {
		n := i if pseudo else ui.nodes[i].parent
		for n != 0 && !container_answers(ui, n, cond) do n = ui.nodes[n].parent
		if n == 0 do return false // no container: neither true nor false
		if cond.root == nil do continue
		if container_truth(ui, cond.root, n, container_measure(ui, n)) != .True do return false
	}
	return true
}

// After a layout: restyles the subtree of each measured container whose
// content box changed so that some @container condition reads otherwise
// (and notes its new size). Returns whether it restyled any.
@(private)
container_sync :: proc(ui: ^UI) -> bool {
	q := &ui.container_queries
	if len(q.sizes) == 0 do return false
	gone := make([dynamic]u32, context.temp_allocator)
	restyled := false
	for n, &e in q.sizes {
		if int(n) >= len(ui.nodes) || ui.nodes[n].gen != e.gen || .Alive not_in ui.nodes[n].flags {
			append(&gone, n)
			continue
		}
		now := container_env(ui, n)
		if now == e.env do continue
		if container_conditions_differ(ui, n, &e.env, &now) {
			mark_restyle(ui, n)
			restyled = true
		}
		e.env = now
	}
	for n in gone do delete_key(&q.sizes, n)
	return restyled
}

// Whether some @container condition container `n` could answer reads
// otherwise measured as `a` than as `b`.
@(private)
container_conditions_differ :: proc(ui: ^UI, n: u32, a, b: ^Container_Env) -> bool {
	for &s in ui.sheets do for c in s.parsed.conditions {
		if c.kind != .Container || c.root == nil || !container_answers(ui, n, c) do continue
		if container_truth(ui, c.root, n, a) != container_truth(ui, c.root, n, b) do return true
	}
	return false
}

// A node's container-type or container-name changed from style `a` to
// `b`: what its descendants' @container rules find can change.
@(private)
container_changed :: #force_inline proc(ui: ^UI, a, b: ^Style) -> bool {
	return ui.container_queries.rules && (a.container_type != b.container_type || a.container_name != b.container_name || (a.container_type != .Normal && a.writing_mode != b.writing_mode))
}

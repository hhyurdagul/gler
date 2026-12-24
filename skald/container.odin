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
//
// Style queries (`style(--x: 1)`) read a container's custom properties.
// Every element is a container for them (the nearest one, or the nearest
// with the name), so `container-type: normal` names one; a query that
// also reads sizes needs a size container. The cascade passes the
// custom properties of a node's ancestors down (`Var_Env`, each knowing its
// node), and a change of an element's custom properties restyles its whole
// subtree, so what a style query reads is never stale.
//
// Container units (cqw, cqh, cqi, cqb, cqmin, cqmax) are 1% of the nearest
// size container's content box along an axis (cqi and cqb: the element's
// inline and block axes; cqmin and cqmax: the smaller and the larger),
// else of the window. They resolve to px when a style is computed, as the
// cascade measured the container (`cq_px`). A container whose units some element read
// restyles its subtree when its content box changes along the axes it
// contains, in the same rounds as queries.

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
	units:      bool,                   // some value or query parsed has container units
}

// What the cascade measured a container at: its content box, and what
// lengths in queries resolve against (its font size for em, the root's for
// rem, the window for vw and vh, the size containers around it for cqw
// and cqh, along its own inline axis for cqi when `vertical`).
@(private)
Container_Env :: struct {
	size:     [2]f32,
	em, rem:  f32,
	viewport: [2]f32,
	cq:       [2]f32,
	vertical: bool,
}

@(private)
Container_Size :: struct {
	gen:   u32,
	env:   Container_Env,
	units: bool, // some element's container units read its size
}

@(private)
container_destroy :: proc(ui: ^UI) {
	q := &ui.container_queries
	for &l in q.names do strings_free(ui, &l)
	delete(q.names)
	list_index_destroy(&q.name_index)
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
	ref, found := list_find(&q.name_index, h, q.names[:], items, same_slice, 1) // [0]: none
	if !found {
		if len(q.names) >= 65536 do return "too many 'container-name' values"
		owned := make([]string, len(items), ui.allocator)
		for &s, k in owned do s = strings.clone(items[k], ui.allocator)
		ref = list_put(&q.name_index, h, &q.names, owned, ui.allocator)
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

// Checks the query of @container condition `c` (container_validate) and
// notes whether it needs a size container.
@(private)
container_check :: proc(ui: ^UI, c: ^css.Condition) -> string {
	err := container_validate(ui, c.root)
	_, c.sized = container_reads(c.root, {})
	return err
}

// Checks a container query's features and values and returns the first
// error; a feature Skald does not know or a value it cannot read becomes
// Unknown (neither true nor false), as in @media. Notes container units
// in its values (`Container_Queries.units`).
@(private)
container_validate :: proc(ui: ^UI, c: ^css.Cond) -> string {
	if c == nil do return ""
	first := ""
	#partial switch c.kind {
	case .Or, .And, .Not:
		for q in c.children do if err := container_validate(ui, q); err != "" && first == "" do first = err
	case .Never:
		// A function: scroll-state() queries are not supported.
		c.kind = .Unknown
		return fmt.tprintf("'%s()' container queries are not supported (size features and style() queries are)", c.name)
	case .Style_Feature:
		if !strings.has_prefix(c.name, "--") {
			c.kind = .Unknown
			return fmt.tprintf("style(%s): only custom properties (--name) can be queried", c.name)
		}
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
					if ok && c.values[k][0].kind == .Dimension {
						if _, cq := cq_unit(c.values[k][0].unit); cq do ui.container_queries.units = true
					}
				}
				if !ok {
					err = fmt.tprintf("'%s': expected a %s", c.name, "ratio like 16/9" if f == .Aspect_Ratio else "length (px, em, rem, vw, vh, vmin, vmax, cqw, cqh, cqi, cqb, cqmin, cqmax, pt, cm, mm, in)")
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
// rem the root's, viewport units the window's, container units the size
// containers' around it (the window's when there is none).
@(private)
container_length :: proc(toks: []css.Token, env: ^Container_Env) -> (f64, bool) {
	em, rem, viewport, cq := env.em, env.rem, env.viewport, env.cq
	if len(toks) != 1 do return 0, false
	t := toks[0]
	#partial switch t.kind {
	case .Number:
		return 0, t.num == 0
	case .Dimension:
		switch strings.to_lower(t.unit, context.temp_allocator) {
		case "cqw":   return t.num * f64(cq.x) / 100, true
		case "cqh":   return t.num * f64(cq.y) / 100, true
		case "cqi":   return t.num * f64(cq.y if env.vertical else cq.x) / 100, true
		case "cqb":   return t.num * f64(cq.x if env.vertical else cq.y) / 100, true
		case "cqmin": return t.num * f64(min(cq.x, cq.y)) / 100, true
		case "cqmax": return t.num * f64(max(cq.x, cq.y)) / 100, true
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
// container in writing mode `wm`, and whether it needs a size container:
// it reads some size (or a feature Skald does not know), not only custom
// properties.
@(private)
container_reads :: proc(c: ^css.Cond, wm: Writing_Mode) -> (axes: u8, sized: bool) {
	if c == nil do return 0, false
	#partial switch c.kind {
	case .Or, .And, .Not:
		for q in c.children {
			a, s := container_reads(q, wm)
			axes |= a
			sized ||= s
		}
		return
	case .Style_Feature:
		return 0, false
	case .Feature:
		f, _ := container_feature(c.name)
		vertical := is_vertical(wm)
		switch f {
		case .Width:        return 1, true
		case .Height:       return 2, true
		case .Inline_Size:  return 2 if vertical else 1, true
		case .Block_Size:   return 1 if vertical else 2, true
		case .Aspect_Ratio, .Orientation: return 3, true
		}
	}
	return 0, true
}

// What a container query is evaluated against: container `n`, its size
// (measured on first need, or given), and the custom properties of the
// node asking (`Var_Env`, chained up through `n`'s; nil: style features
// are unknown).
@(private)
Container_Ctx :: struct {
	n:    u32,
	env:  ^Container_Env,
	vars: ^Var_Env,
}

// Three-valued truth of container query `c` in `ctx`.
@(private)
container_truth :: proc(ui: ^UI, c: ^css.Cond, ctx: ^Container_Ctx) -> Truth {
	switch c.kind {
	case .Never, .Supports_Decl, .Supports_Selector, .Media_Type:
		return .False
	case .Unknown:
		return .Unknown
	case .And:
		out := Truth.True
		for q in c.children {
			switch container_truth(ui, q, ctx) {
			case .False:   return .False
			case .Unknown: out = .Unknown
			case .True:
			}
		}
		return out
	case .Or:
		out := Truth.False
		for q in c.children {
			switch container_truth(ui, q, ctx) {
			case .True:    return .True
			case .Unknown: out = .Unknown
			case .False:
			}
		}
		return out
	case .Not:
		switch container_truth(ui, c.children[0], ctx) {
		case .False:   return .True
		case .True:    return .False
		case .Unknown: return .Unknown
		}
	case .Style_Feature:
		if ctx.vars == nil do return .Unknown
		return .True if style_feature_holds(ui, c, ctx.n, ctx.vars) else .False
	case .Feature:
		if ctx.env == nil do ctx.env = &container_measure(ui, ctx.n).env
		env := ctx.env
		size := env.size
		s := &ui.nodes[ctx.n].style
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

// The custom properties of node `n` (an ancestor of the node `vars`
// belongs to, or that node): the first environment of the chain that is
// `n`'s or an ancestor's (a node that declares none passes its parent's
// down unchanged).
@(private)
container_vars :: proc(ui: ^UI, vars: ^Var_Env, n: u32) -> ^Var_Env {
	for e := vars; e != nil; e = e.parent {
		if e.node == 0 do return e
		for a := n; a != 0; a = ui.nodes[a].parent do if a == e.node do return e
	}
	return nil
}

// `style(--name: value)` on container `n`: whether its custom property is
// what the value computes to on it (var() substituted against it,
// `initial` not set, `inherit` and `unset` its parent's); both not set
// (or invalid) is a match too. Values compare as tokens, whitespace
// around them left out. `style(--name)`: whether it is set.
@(private)
style_feature_holds :: proc(ui: ^UI, c: ^css.Cond, n: u32, vars: ^Var_Env) -> bool {
	env := container_vars(ui, vars, n)
	have, status := var_lookup(ui, env, c.name)
	set := status == .Found
	if c.n == 0 do return set
	want: []css.Token
	want_set := true
	if keyword, wide := css_wide_keyword(c.values[0]); wide {
		switch keyword {
		case "initial":
			want_set = false
		case "inherit", "unset":
			p := ui.nodes[n].parent
			from, s := var_lookup(ui, container_vars(ui, vars, p) if p != 0 else nil, c.name)
			want, want_set = from, s == .Found
		}
	} else if contains_var(c.values[0]) {
		buf := make([dynamic]css.Token, context.temp_allocator)
		if substitute_vars(ui, env, c.values[0], 0, &buf) == "" {
			want = buf[:]
		} else {
			want_set = false // guaranteed-invalid: as not set
		}
	} else {
		want = c.values[0]
	}
	if !set || !want_set do return set == want_set
	trim :: proc(t: []css.Token) -> []css.Token {
		t := t
		for len(t) > 0 && t[0].kind == .Whitespace do t = t[1:]
		for len(t) > 0 && t[len(t) - 1].kind == .Whitespace do t = t[:len(t) - 1]
		return t
	}
	return same_tokens(trim(have), trim(want))
}

// Whether node `n` can answer `cond`: a container with its name, and a
// size container contained along what the query reads unless it reads
// only custom properties (every element answers those); with only a name,
// any container with it.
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
	if !cond.sized do return true
	if s.container_type == .Normal do return false
	reads, _ := container_reads(cond.root, s.writing_mode)
	return reads & contained_axes(s.container_type, s.writing_mode) == reads
}

// Container `n` now: its content box as the last layout left it, its
// font size, the root's, the window, and when some query has container
// units, the size containers' around it.
@(private)
container_env :: proc(ui: ^UI, n: u32) -> Container_Env {
	r := ui.nodes[n].rect
	e := laid_out_edges(ui, n)
	rem := ui.nodes[ui.root].style.font_size if ui.root != 0 else 16
	env := Container_Env{{max(r.w - e.x, 0), max(r.h - e.y, 0)}, ui.nodes[n].style.font_size, rem, ui.size, {}, false}
	if ui.container_queries.units {
		env.vertical = is_vertical(ui.nodes[n].style.writing_mode)
		for axis in 0 ..< 2 {
			env.cq[axis] = ui.size[axis]
			for a := ui.nodes[n].parent; a != 0; a = ui.nodes[a].parent {
				s := &ui.nodes[a].style
				if contained_axes(s.container_type, s.writing_mode) & (1 << u8(axis)) == 0 do continue
				ra, ea := ui.nodes[a].rect, laid_out_edges(ui, a)
				env.cq[axis] = max((ra.w - ea.x) if axis == 0 else (ra.h - ea.y), 0)
				break
			}
		}
	}
	return env
}

// What the cascade measures container `n` at: what was noted (its
// descendants' styles all read that), else what it is now, noted.
@(private)
container_measure :: proc(ui: ^UI, n: u32) -> ^Container_Size {
	q := &ui.container_queries
	if q.sizes == nil do q.sizes = make(map[u32]Container_Size, ui.allocator)
	gen := ui.nodes[n].gen
	_, e, new, _ := map_entry(&q.sizes, n)
	if new || e.gen != gen do e^ = {gen = gen, env = container_env(ui, n)}
	return e
}

// Whether every @container condition around `rule` holds for node `i` (for
// one of its pseudo-elements when `pseudo`: its originating node can be the
// container then); `vars` holds the custom properties `i`'s ancestors (and
// `i`, for a pseudo-element) pass down.
@(private)
container_rule_holds :: proc(ui: ^UI, i: u32, rule: ^Compiled_Rule, pseudo: bool, vars: ^Var_Env) -> bool {
	for cond in rule.containers {
		n := i if pseudo else ui.nodes[i].parent
		for n != 0 && !container_answers(ui, n, cond) do n = ui.nodes[n].parent
		if n == 0 do return false // no container: neither true nor false
		if cond.root == nil do continue
		ctx := Container_Ctx{n = n, vars = vars}
		if container_truth(ui, cond.root, &ctx) != .True do return false
	}
	return true
}

// After a layout: restyles the subtree of each measured container whose
// content box changed so that some @container condition reads otherwise,
// or along an axis it contains when some element's container units read
// it (and notes its new size). Returns whether it restyled any.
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
		units_moved := false
		if e.units {
			s := &ui.nodes[n].style
			axes := contained_axes(s.container_type, s.writing_mode)
			for axis in 0 ..< 2 do if axes & (1 << u8(axis)) != 0 && now.size[axis] != e.env.size[axis] do units_moved = true
		}
		if units_moved || container_conditions_differ(ui, n, &e.env, &now) {
			mark_restyle(ui, n)
			restyled = true
		}
		e.env = now
	}
	for n in gone do delete_key(&q.sizes, n)
	return restyled
}

// Whether some @container condition container `n` could answer reads
// otherwise measured as `a` than as `b`. One with style features (whose
// custom properties are not known here) does when one of its size
// features does.
@(private)
container_conditions_differ :: proc(ui: ^UI, n: u32, a, b: ^Container_Env) -> bool {
	differ :: proc(ui: ^UI, c: ^css.Cond, x, y: ^Container_Ctx, leaves: bool) -> bool {
		if !leaves do return container_truth(ui, c, x) != container_truth(ui, c, y)
		#partial switch c.kind {
		case .Or, .And, .Not:
			for q in c.children do if differ(ui, q, x, y, true) do return true
		case .Feature:
			return container_truth(ui, c, x) != container_truth(ui, c, y)
		}
		return false
	}
	has_style :: proc(c: ^css.Cond) -> bool {
		if c.kind == .Style_Feature do return true
		for q in c.children do if has_style(q) do return true
		return false
	}
	x, y := Container_Ctx{n = n, env = a}, Container_Ctx{n = n, env = b}
	for &s in ui.sheets do for c in s.parsed.conditions {
		if c.kind != .Container || c.root == nil || !container_answers(ui, n, c) do continue
		if differ(ui, c.root, &x, &y, has_style(c.root)) do return true
	}
	return false
}

// A node's container-type or container-name changed from style `a` to
// `b`: what its descendants' @container rules find can change.
@(private)
container_changed :: #force_inline proc(ui: ^UI, a, b: ^Style) -> bool {
	return (ui.container_queries.rules || ui.container_queries.units) && (a.container_type != b.container_type || a.container_name != b.container_name || (a.container_type != .Normal && a.writing_mode != b.writing_mode))
}

// --- container units ------------------------------------------------------------

@(private)
CQ_UNIT_NAMES := #partial [Length_Unit]string {
	.Cqw   = "cqw",
	.Cqh   = "cqh",
	.Cqi   = "cqi",
	.Cqb   = "cqb",
	.Cqmin = "cqmin",
	.Cqmax = "cqmax",
}

// The container unit named `name` (lowercase).
@(private)
cq_unit :: proc(name: string) -> (Length_Unit, bool) {
	if len(name) < 3 || name[:2] != "cq" do return {}, false
	for u in Length_Unit.Cqw ..= Length_Unit.Cqmax do if CQ_UNIT_NAMES[u] == name do return u, true
	return {}, false
}

// Starts computing the style of an element whose container units find
// their containers from node `from` up (its parent; its own node for one
// of its pseudo-elements).
@(private)
cq_begin :: #force_inline proc(ui: ^UI, from: u32) {
	u := &ui.units
	u.cq_from, u.cq_found = from, {}
}

// `v` container units `unit` in px, for the element being computed
// (`ui.units`).
@(private)
cq_px :: proc(ui: ^UI, v: f32, unit: Length_Unit) -> f32 {
	vertical := ui.units.cq_vertical
	base: f32
	#partial switch unit {
	case .Cqw:   base = cq_size(ui, 0)
	case .Cqh:   base = cq_size(ui, 1)
	case .Cqi:   base = cq_size(ui, 1 if vertical else 0)
	case .Cqb:   base = cq_size(ui, 0 if vertical else 1)
	case .Cqmin: base = min(cq_size(ui, 0), cq_size(ui, 1))
	case .Cqmax: base = max(cq_size(ui, 0), cq_size(ui, 1))
	}
	return clamp_length(v * base / 100)
}

// The content size along physical `axis` of the nearest container from
// `ui.units.cq_from` up that contains that axis, as the cascade measures
// it (noting that units read it), else the window's.
@(private)
cq_size :: proc(ui: ^UI, axis: int) -> f32 {
	u := &ui.units
	if u.cq_found[axis] do return u.cq_size[axis]
	u.cq_found[axis] = true
	u.cq_size[axis] = u.viewport[axis]
	for n := u.cq_from; n != 0; n = ui.nodes[n].parent {
		s := &ui.nodes[n].style
		if contained_axes(s.container_type, s.writing_mode) & (1 << u8(axis)) == 0 do continue
		e := container_measure(ui, n)
		e.units = true
		u.cq_size[axis] = e.env.size[axis]
		return u.cq_size[axis]
	}
	u.used_viewport = true
	return u.cq_size[axis]
}

// --- lists' lengths -------------------------------------------------------------
//
// Backgrounds, masks, clip-path shapes and grid tracks are parsed into lists
// styles share. One whose lengths are relative to the element (em, rem, the
// viewport and container units) computes to a copy with them in px, so a
// change of what they resolve against is a change of the style.

// Whether `l` has a unit relative to something but a percentage's basis (a
// calc() holding some included).
@(private)
is_relative :: proc(ui: ^UI, l: Length) -> bool {
	#partial switch l.unit {
	case .Auto, .Px, .Percent: return false
	case .Calc:
		for n in ui.pools.calcs.exprs[int(l.value)].nodes do if n.op == .Lin {
			for k in Calc_Class.Em ..= Calc_Class.Cqmax do if n.c[k] != 0 do return true
		}
		return false
	}
	return true
}

// `l` with its relative units resolved, `fs` its em.
@(private)
computed_length :: proc(ui: ^UI, l: Length, fs: f32) -> Length {
	if !is_relative(ui, l) do return l
	if l.unit == .Em do return {em_px(l.value, fs), .Px}
	return resolve_units(ui, l, fs)
}

@(private)
computed_position :: proc(ui: ^UI, o: [2]Bg_Offset, fs: f32) -> [2]Bg_Offset {
	o := o
	for &x in o do x = computed_offset(ui, x, fs)
	return o
}

// Whether `computed_offset` changes `o`.
@(private)
offset_differs :: #force_inline proc(o: Bg_Offset) -> bool {
	return o.len.unit != .Px && o.len.unit != .Auto
}

// A position along one axis: `px + %` in its own two parts, so it
// interpolates with any other.
@(private)
computed_offset :: proc(ui: ^UI, o: Bg_Offset, fs: f32) -> Bg_Offset {
	l := computed_length(ui, o.len, fs)
	#partial switch l.unit {
	case .Percent: return {o.pct + l.value, {}}
	case .Calc:    if px, pct, ok := calc_linear(ui, l); ok do return {o.pct + pct, {px, .Px}}
	}
	return {o.pct, l}
}

// The background or mask list `ref` computed for an element of font size
// `fs`: itself when none of its lengths changes, else a copy.
@(private)
computed_bg_list :: proc(ui: ^UI, ref: Bg_Ref, fs: f32) -> Bg_Ref {
	if ref == 0 do return ref
	l := ui.bg_lists[ref - 1]
	found := false
	scan: {
		for sz in l.sizes do if is_relative(ui, sz.w) || is_relative(ui, sz.h) {
			found = true
			break scan
		}
		for p in l.positions do if offset_differs(p[0]) || offset_differs(p[1]) {
			found = true
			break scan
		}
		for im in l.images {
			if is_relative(ui, im.radii[0]) || is_relative(ui, im.radii[1]) || offset_differs(im.at[0]) || offset_differs(im.at[1]) {
				found = true
				break scan
			}
			for st in im.stops do if is_relative(ui, st.pos) {
				found = true
				break scan
			}
		}
	}
	if !found do return ref
	c := l
	c.sizes = clone_slice(l.sizes, context.temp_allocator)
	c.positions = clone_slice(l.positions, context.temp_allocator)
	c.images = clone_slice(l.images, context.temp_allocator)
	for &sz in c.sizes do sz.w, sz.h = computed_length(ui, sz.w, fs), computed_length(ui, sz.h, fs)
	for &p in c.positions do for &o in p do o = computed_offset(ui, o, fs)
	for &im in c.images {
		for &r in im.radii do r = computed_length(ui, r, fs)
		for &o in im.at do o = computed_offset(ui, o, fs)
		im.stops = clone_slice(im.stops, context.temp_allocator)
		for &st in im.stops do st.pos = computed_length(ui, st.pos, fs)
	}
	c.transient = true
	return new_bg_list(ui, c)
}

// The same for the grid track list `ref`.
@(private)
computed_grid_list :: proc(ui: ^UI, ref: Grid_Ref, fs: f32) -> Grid_Ref {
	if ref == 0 do return ref
	l := grid_list(ui, ref)^
	found := false
	for t in l.tracks do if is_relative(ui, t.min.len) || is_relative(ui, t.max.len) do found = true
	for t in l.auto_tracks do if is_relative(ui, t.min.len) || is_relative(ui, t.max.len) do found = true
	if !found do return ref
	l.tracks = clone_slice(l.tracks, context.temp_allocator)
	l.auto_tracks = clone_slice(l.auto_tracks, context.temp_allocator)
	for &t in l.tracks do t.min.len, t.max.len = computed_length(ui, t.min.len, fs), computed_length(ui, t.max.len, fs)
	for &t in l.auto_tracks do t.min.len, t.max.len = computed_length(ui, t.min.len, fs), computed_length(ui, t.max.len, fs)
	return new_grid_list(ui, l)
}

// The same for the clip-path shape `ref`.
@(private)
computed_clip_shape :: proc(ui: ^UI, ref: Clip_Ref, fs: f32) -> Clip_Ref {
	if ref == 0 do return ref
	sh := ui.clip_shapes[ref - 1]
	found := false
	for l in sh.v do if is_relative(ui, l) do found = true
	for c in sh.radius do for l in c do if is_relative(ui, l) do found = true
	for o in sh.at do if offset_differs(o) do found = true
	for p in sh.points do for l in p do if is_relative(ui, l) do found = true
	if !found do return ref
	for &l in sh.v do l = computed_length(ui, l, fs)
	for &c in sh.radius do for &l in c do l = computed_length(ui, l, fs)
	for &o in sh.at do o = computed_offset(ui, o, fs)
	sh.points = clone_slice(sh.points, context.temp_allocator)
	for &p in sh.points do for &l in p do l = computed_length(ui, l, fs)
	sh.transient = true
	return intern_clip_shape(ui, sh)
}

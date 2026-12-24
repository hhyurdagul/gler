package skald

import "core:fmt"
import "core:strings"

// What commands take as SEL beyond a CSS selector and a node key: a selector
// that ends in filters on what a node shows or is, `button:text(Save)`,
// `#files :role(tree-item):contains(.md)`. They are the commands' own (a
// stylesheet has none): text is no part of CSS matching.

@(private)
Target_Filter :: enum u8 {
	Text,     // :text(T): its name or the text it shows is T, case ignored
	Contains, // :contains(T): holds T, case ignored
	Role,     // :role(R): its accessible role (ROLE_NAMES, with - for spaces)
}

@(private)
TARGET_FILTERS := [Target_Filter]string {
	.Text     = ":text(",
	.Contains = ":contains(",
	.Role     = ":role(",
}

@(private)
Target_Query :: struct {
	base:    string, // the CSS selector before the filters
	texts:   [dynamic]string,
	parts:   [dynamic]string,
	role:    Role,
	by_role: bool,
}

// Splits `sel` into its selector and filters; `has` is false for a selector
// without any.
@(private)
parse_target :: proc(sel: string) -> (q: Target_Query, has: bool, err: string) {
	at := len(sel)
	for f in TARGET_FILTERS do if i := strings.index(sel, f); i >= 0 do at = min(at, i)
	if at == len(sel) do return {}, false, ""
	q.base = sel[:at]
	q.texts.allocator, q.parts.allocator = context.temp_allocator, context.temp_allocator
	// `:text(x)` alone, or after a space or a combinator, filters any node.
	if b := strings.trim_space(q.base); b == "" || len(b) < len(q.base) && q.base[len(q.base) - 1] == ' ' || strings.index_byte(">+~,", b[len(b) - 1]) >= 0 {
		q.base = strings.concatenate({q.base, "*"}, context.temp_allocator)
	}
	rest := strings.trim_right_space(sel[at:])
	for rest != "" {
		filter: Target_Filter
		arg := ""
		known := false
		for f, k in TARGET_FILTERS do if strings.has_prefix(rest, f) {
			filter, arg, known = k, rest[len(f):], true
		}
		if !known do return q, true, fmt.tprintf("bad selector '%s': :text(), :contains() and :role() come last", sel)
		// To its closing parenthesis; pairs inside are the text's.
		depth, end := 1, -1
		for c, i in transmute([]u8)arg {
			if c == '(' do depth += 1
			if c == ')' do depth -= 1
			if depth == 0 {
				end = i
				break
			}
		}
		if end < 0 do return q, true, fmt.tprintf("bad selector '%s': no closing ')'", sel)
		value := strings.trim_space(arg[:end])
		rest = arg[end + 1:]
		if value == "" do return q, true, fmt.tprintf("bad selector '%s': %s) needs a value", sel, TARGET_FILTERS[filter])
		switch filter {
		case .Text:     append(&q.texts, value)
		case .Contains: append(&q.parts, value)
		case .Role:
			near := Nearest{to = value}
			for name, r in ROLE_NAMES {
				if role_named(name, value) do q.role, q.by_role = r, true
				nearest_try(&near, name)
			}
			if !q.by_role do return q, true, fmt.tprintf("bad selector '%s': unknown role '%s'%s", sel, value, nearest_hint(near, ""))
		}
	}
	return q, true, ""
}

// `value` is the role name `name`, written with spaces or dashes.
@(private)
role_named :: proc(name, value: string) -> bool {
	if len(name) != len(value) do return false
	for c, i in transmute([]u8)name {
		v := value[i]
		if v == '-' do v = ' '
		if c != v do return false
	}
	return true
}

// Whether node `i` passes the filters. A node that does not show passes none:
// they are how a person finds it.
@(private)
target_passes :: proc(ui: ^UI, i: u32, q: ^Target_Query) -> bool {
	if hidden(ui, i) do return false
	if q.by_role && a11y_role(ui, i) != q.role do return false
	if len(q.texts) == 0 && len(q.parts) == 0 do return true
	name, shown := strings.trim_space(a11y_name(ui, i)), target_text(ui, i)
	for t in q.texts do if !strings.equal_fold(name, t) && !strings.equal_fold(shown, t) do return false
	for p in q.parts do if !contains_fold(name, p) && !contains_fold(shown, p) do return false
	return true
}

// The text node `i` itself shows, as `tree` and `expect` have it.
@(private)
target_text :: proc(ui: ^UI, i: u32) -> string {
	if !shows_text(ui.nodes[i].kind) || field_opts(ui, i).password do return ""
	return strings.trim_space(content_text(ui, i) if is_rich(ui, i) else ui.nodes[i].text)
}

@(private)
contains_fold :: proc(s, part: string) -> bool {
	return strings.contains(strings.to_lower(s, context.temp_allocator), strings.to_lower(part, context.temp_allocator))
}

// SEL's matches in document order, `limit` > 0 at most that many. A key names
// one node. (`tree`, `dump` and `explain` take the rest of the line as it is:
// quotes around it, which the other commands need, come off here.)
@(private)
target_nodes :: proc(ui: ^UI, selector: string, limit := 0) -> (nodes: []Node, err: string) {
	selector := selector
	if strings.has_prefix(selector, `"`) && first_word_end(selector) == len(selector) {
		if words, werr := split_words(selector); werr == "" && len(words) == 1 do selector = words[0]
	}
	if selector == "" do return nil, "missing selector"
	q, has, bad := parse_target(selector)
	if bad != "" do return nil, bad
	if !has {
		if !is_key_path(selector) do return find_all(ui, selector, limit, context.temp_allocator)
		i, kerr := resolve_key(ui, selector)
		if i == 0 do return nil, kerr
		out := make([]Node, 1, context.temp_allocator)
		out[0] = handle(ui, i)
		return out, ""
	}
	all, serr := find_all(ui, q.base, 0, context.temp_allocator)
	if serr != "" do return nil, serr
	n := 0
	for node in all {
		if !target_passes(ui, node.index, &q) do continue
		all[n] = node
		n += 1
		if n == limit do break
	}
	return all[:n], ""
}

// `no node matches SEL`, with the id, class or name SEL may have meant.
@(private)
no_match :: proc(ui: ^UI, selector: string) -> string {
	return fmt.tprintf("no node matches '%s'%s", selector, target_hint(ui, selector))
}

@(private)
target_hint :: proc(ui: ^UI, selector: string) -> string {
	q, has, _ := parse_target(selector)
	css_part := q.base if has else selector
	// The first id or class no node has.
	for i := 0; i < len(css_part); i += 1 {
		mark := css_part[i]
		if mark != '#' && mark != '.' do continue
		end := i + 1
		for end < len(css_part) && (valid_id(css_part[end:end + 1])) do end += 1
		near := Nearest{to = css_part[i + 1:end]}
		if near.to == "" do continue
		known := false
		if mark == '#' {
			known = near.to in ui.ids
			for id in ui.ids do nearest_try(&near, id)
		} else {
			for k in 1 ..< len(ui.nodes) do for c in ui.nodes[k].classes {
				if c == near.to do known = true
				nearest_try(&near, c)
			}
		}
		if !known do return nearest_hint(near, css_part[i:i + 1])
		i = end - 1
	}
	if !has || len(q.texts) == 0 do return ""
	near := Nearest{to = q.texts[0]}
	clear(&q.texts)
	all, _ := find_all(ui, q.base, 0, context.temp_allocator)
	for node in all do if target_passes(ui, node.index, &q) {
		nearest_try(&near, strings.trim_space(a11y_name(ui, node.index)))
		nearest_try(&near, target_text(ui, node.index))
	}
	return nearest_hint(near, "")
}

// `tree --controls`: what can be operated now, one line each: kind, key,
// name, value, states and action. Without boxes, classes and structure it is
// a small part of `tree`.
@(private)
controls_text :: proc(ui: ^UI, roots: []Node) -> string {
	b := strings.builder_make(context.temp_allocator)
	walk :: proc(ui: ^UI, i: u32, b: ^strings.Builder) {
		if ui.nodes[i].style.display == .None do return
		if is_operable(ui, i) && ui.nodes[i].style.visibility != .Hidden && reachable(ui, i) {
			n := ui.nodes[i]
			fmt.sbprintf(b, "%s %s", KIND_NAMES[n.kind], node_key(ui, i))
			if name := strings.trim_space(a11y_name(ui, i)); name != "" do fmt.sbprintf(b, " %q", name)
			if is_field(n.kind) || n.kind == .Dropdown || n.kind == .Slider || is_rich(ui, i) {
				value := content_text(ui, i) if is_rich(ui, i) else masked(ui, n.text) if field_opts(ui, i).password else n.text
				fmt.sbprintf(b, " value=%q", value)
			}
			for s in node_states(ui, i, false) do fmt.sbprintf(b, " %s", SNAP_STATE_NAMES[s])
			if n.action.name != "" do fmt.sbprintf(b, " action=%s", n.action.name)
			strings.write_byte(b, '\n')
		}
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do if !is_generated(ui, c) do walk(ui, c, b)
	}
	if roots == nil {
		walk(ui, ui.root, &b)
		return strings.to_string(b)
	}
	for r, k in roots {
		inside := false // of a root before it: printed already
		for other in roots[:k] do if is_ancestor_or_self(ui, other.index, r.index) do inside = true
		if !inside do walk(ui, r.index, &b)
	}
	return strings.to_string(b)
}

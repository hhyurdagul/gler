package skald

import "core:fmt"
import "core:math"
import "core:strings"
import css "css"

// Generated content (::before and ::after): `content`, with counters
// (counter-reset, counter-increment, counter-set) and quotes, resolved by a
// walk in document order after styling (generate_content). A pseudo-element
// with content other than none or normal exists:
//
//   - in a box whose children are items (col, row, a tab panel, a dialog)
//     as a node of its own, its first or last child (a flex or grid item,
//     as in CSS), flagged .Generated: selectors, the node API and snapshots
//     skip it, and it hits as its element;
//   - in a node showing text (text, button, tab, tooltip, option, checkbox,
//     toggle, radio) as a run of text before or after the node's own, in
//     its own style: an inline box (runs.odin). One positioned absolute or
//     fixed is a node of its own (out of the flow).
//
// Fields, dropdowns, images, sliders, lists, radio groups and tabs generate
// nothing (as replaced elements in CSS).

@(private)
Content_Kind :: enum u8 {
	String,
	Attr,     // attr(name)
	Counter,  // counter(name, style)
	Counters, // counters(name, separator, style)
	Open_Quote,
	Close_Quote,
	No_Open_Quote,
	No_Close_Quote,
	Url, // url(...): an image (a node of its own)
}

@(private)
Counter_Style :: enum u8 {
	Decimal,
	Decimal_Leading_Zero,
	Lower_Roman,
	Upper_Roman,
	Lower_Alpha,
	Upper_Alpha,
	Lower_Greek,
	Disc,
	Circle,
	Square,
	None,
}

@(private)
COUNTER_STYLES := []struct {
	name:  string,
	style: Counter_Style,
} {
	{"decimal", .Decimal},
	{"decimal-leading-zero", .Decimal_Leading_Zero},
	{"lower-roman", .Lower_Roman},
	{"upper-roman", .Upper_Roman},
	{"lower-alpha", .Lower_Alpha},
	{"lower-latin", .Lower_Alpha},
	{"upper-alpha", .Upper_Alpha},
	{"upper-latin", .Upper_Alpha},
	{"lower-greek", .Lower_Greek},
	{"disc", .Disc},
	{"circle", .Circle},
	{"square", .Square},
	{"none", .None},
}

@(private)
Content_Item :: struct {
	kind:  Content_Kind,
	text:  string, // the string, attribute or counter name, or url
	sep:   string, // counters(): the separator
	style: Counter_Style,
}

@(private)
Counter_Entry :: struct {
	name:  string,
	value: i32,
}

// Indexes into the UI's lists; 0 is the initial value (content: none,
// counters: none, quotes: auto).
Content_Ref :: distinct u16
Counter_Ref :: distinct u16
Quotes_Ref :: distinct u16

// The lists, freed with the UI.
@(private)
Generated_Lists :: struct {
	contents: [dynamic][]Content_Item,
	counters: [dynamic][]Counter_Entry,
	quotes:   [dynamic][]string, // open and close strings, alternating
	ordered:  bool,              // some content reads counters or quotes: it depends on what comes before in the document (generate_content)
	scanned:  bool,              // generate_content last ran without walking the tree
	attrs:    bool,              // some content reads attr()
}

@(private)
content_free :: proc(ui: ^UI, items: ^[]Content_Item) {
	for it in items {
		delete(it.text, ui.allocator)
		delete(it.sep, ui.allocator)
	}
	delete(items^, ui.allocator)
}

@(private)
counters_free :: proc(ui: ^UI, entries: ^[]Counter_Entry) {
	for e in entries do delete(e.name, ui.allocator)
	delete(entries^, ui.allocator)
}

@(private)
strings_free :: proc(ui: ^UI, q: ^[]string) {
	for s in q do delete(s, ui.allocator)
	delete(q^, ui.allocator)
}

@(private)
generated_destroy :: proc(ui: ^UI) {
	g := &ui.generated
	for &items in g.contents do content_free(ui, &items)
	for &entries in g.counters do counters_free(ui, &entries)
	for &q in g.quotes do strings_free(ui, &q)
	delete(g.contents)
	delete(g.counters)
	delete(g.quotes)
}

// `content`: none | normal | strings, attr(), counter(), counters(),
// open-quote, close-quote, no-open-quote, no-close-quote and url() in
// sequence (a `/ alt text` after them is read past).
@(private)
parse_content :: proc(ui: ^UI, comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	name :: "content"
	if len(comps) == 1 && comps[0].tok.kind == .Ident && (comps[0].tok.text == "none" || comps[0].tok.text == "normal") {
		append(out, Prop_Value{.Content, Content_Ref(0)})
		return ""
	}
	items := make([dynamic]Content_Item, context.temp_allocator)
	loop: for c in comps {
		t := c.tok
		if src, is_url, err := url_of(c); err != "" {
			return err
		} else if is_url {
			append(&items, Content_Item{kind = .Url, text = src})
			continue
		}
		#partial switch t.kind {
		case .String:
			append(&items, Content_Item{kind = .String, text = t.text})
		case .Ident:
			switch t.text {
			case "open-quote":     append(&items, Content_Item{kind = .Open_Quote})
			case "close-quote":    append(&items, Content_Item{kind = .Close_Quote})
			case "no-open-quote":  append(&items, Content_Item{kind = .No_Open_Quote})
			case "no-close-quote": append(&items, Content_Item{kind = .No_Close_Quote})
			case: return fmt.tprintf("invalid value '%s' in '%s'", t.text, name)
			}
		case .Delim:
			if t.text == "/" do break loop // alternative text: not shown
			return fmt.tprintf("invalid value %s in '%s'", css.token_string(t), name)
		case .Function:
			args, err := split_components(c.args)
			if err != "" do return err
			parts, perr := comma_items(args, name)
			if perr != "" do return perr
			fname := strings.to_lower(t.text, context.temp_allocator)
			switch fname {
			case "attr":
				if len(parts) != 1 || len(parts[0]) != 1 || parts[0][0].tok.kind != .Ident do return "attr() takes an attribute name"
				append(&items, Content_Item{kind = .Attr, text = parts[0][0].tok.text})
			case "counter", "counters":
				want := 1 if fname == "counter" else 2
				if len(parts) < want || len(parts) > want + 1 do return fmt.tprintf("%s() takes a counter name%s and an optional counter style", fname, ", a separator string" if fname == "counters" else "")
				for p in parts do if len(p) != 1 do return fmt.tprintf("invalid argument in %s()", fname)
				if parts[0][0].tok.kind != .Ident do return fmt.tprintf("%s() needs a counter name first", fname)
				it := Content_Item{kind = .Counter if fname == "counter" else .Counters, text = parts[0][0].tok.text}
				if fname == "counters" {
					if parts[1][0].tok.kind != .String do return "counters() needs a separator string second"
					it.sep = parts[1][0].tok.text
				}
				if len(parts) > want {
					st := parts[want][0].tok
					found := false
					if st.kind == .Ident do for o in COUNTER_STYLES do if o.name == st.text {
						it.style, found = o.style, true
					}
					if !found do return fmt.tprintf("unknown counter style %s in %s() (decimal, decimal-leading-zero, lower-roman, upper-roman, lower-alpha, upper-alpha, lower-greek, disc, circle, square, none)", css.token_string(st), fname)
				}
				append(&items, it)
			case:
				return fmt.tprintf("'%s()' is not supported in '%s' (attr, counter, counters, url)", t.text, name)
			}
		case:
			return fmt.tprintf("invalid value %s in '%s'", css.token_string(t), name)
		}
	}
	if len(items) == 0 do return "'content' needs a value"
	g := &ui.generated
	if len(g.contents) == 0 do append(&g.contents, nil)
	list := items[:]
	h := content_hash(&list)
	ref, found := list_find(&ui.pools.lists.contents, h, g.contents[:], list, same_slice, 1) // [0]: the initial value
	if !found {
		if len(g.contents) >= 65536 do return "too many 'content' values"
		owned := make([]Content_Item, len(items), ui.allocator)
		for it, k in items {
			owned[k] = {it.kind, strings.clone(it.text, ui.allocator), strings.clone(it.sep, ui.allocator), it.style}
			g.ordered ||= it.kind != .String && it.kind != .Url && it.kind != .Attr
			g.attrs ||= it.kind == .Attr
		}
		ref = list_put(&ui.pools.lists.contents, h, &g.contents, owned, ui.allocator)
	}
	append(out, Prop_Value{.Content, Content_Ref(ref)})
	return ""
}

// counter-reset / counter-set (`default` 0) and counter-increment (1):
// none, or counter names each with an optional integer.
@(private)
parse_counters :: proc(ui: ^UI, prop: Prop, name: string, comps: []Component, default: i32, out: ^[dynamic]Prop_Value) -> string {
	if len(comps) == 1 && comps[0].tok.kind == .Ident && comps[0].tok.text == "none" {
		append(out, Prop_Value{prop, Counter_Ref(0)})
		return ""
	}
	entries := make([dynamic]Counter_Entry, context.temp_allocator)
	for k := 0; k < len(comps); k += 1 {
		t := comps[k].tok
		if t.kind != .Ident || t.text == "none" do return fmt.tprintf("'%s' takes counter names, each with an optional integer", name)
		e := Counter_Entry{t.text, default}
		if k + 1 < len(comps) && comps[k + 1].tok.kind == .Number {
			n := comps[k + 1].tok.num
			if n != math.floor(n) do return fmt.tprintf("'%s' takes integers", name) // an infinity is not one's whole
			e.value = i32(clamp(n, f64(min(i32)), f64(max(i32))))
			k += 1
		}
		append(&entries, e)
	}
	g := &ui.generated
	if len(g.counters) == 0 do append(&g.counters, nil)
	list := entries[:]
	h := content_hash(&list)
	ref, found := list_find(&ui.pools.lists.counters, h, g.counters[:], list, same_slice, 1) // [0]: the initial value
	if !found {
		if len(g.counters) >= 65536 do return "too many counter values"
		owned := make([]Counter_Entry, len(entries), ui.allocator)
		for e, k in entries do owned[k] = {strings.clone(e.name, ui.allocator), e.value}
		ref = list_put(&ui.pools.lists.counters, h, &g.counters, owned, ui.allocator)
	}
	append(out, Prop_Value{prop, Counter_Ref(ref)})
	return ""
}

// `quotes`: auto | none | pairs of strings (open, close) by nesting level.
@(private)
parse_quotes :: proc(ui: ^UI, comps: []Component, out: ^[dynamic]Prop_Value) -> string {
	if len(comps) == 1 && comps[0].tok.kind == .Ident && comps[0].tok.text == "auto" {
		append(out, Prop_Value{.Quotes, Quotes_Ref(0)})
		return ""
	}
	none := len(comps) == 1 && comps[0].tok.kind == .Ident && comps[0].tok.text == "none"
	if !none {
		if len(comps) == 0 || len(comps) % 2 != 0 do return "'quotes' takes auto, none or pairs of strings"
		for c in comps do if c.tok.kind != .String do return "'quotes' takes auto, none or pairs of strings"
	}
	items := make([]string, 0 if none else len(comps), context.temp_allocator)
	for &s, k in items do s = comps[k].tok.text
	g := &ui.generated
	if len(g.quotes) == 0 do append(&g.quotes, nil)
	h := content_hash(&items)
	ref, found := list_find(&ui.pools.lists.quotes, h, g.quotes[:], items, same_slice, 1) // [0]: the initial value
	if !found {
		if len(g.quotes) >= 65536 do return "too many 'quotes' values"
		owned := make([]string, len(items), ui.allocator)
		for &s, k in owned do s = strings.clone(items[k], ui.allocator)
		ref = list_put(&ui.pools.lists.quotes, h, &g.quotes, owned, ui.allocator)
	}
	append(out, Prop_Value{.Quotes, Quotes_Ref(ref)})
	return ""
}

// --- Counter styles ---

// `v` written in counter style `st` (temp-allocated).
@(private)
format_counter :: proc(v: i32, st: Counter_Style) -> string {
	switch st {
	case .None:   return ""
	case .Disc:   return "•"
	case .Circle: return "◦"
	case .Square: return "▪"
	case .Decimal:
	case .Decimal_Leading_Zero:
		if v >= 0 && v < 10 do return fmt.tprintf("0%d", v)
	case .Lower_Roman, .Upper_Roman:
		if v >= 1 && v <= 3999 {
			ROMAN := [?]struct {
				value: i32,
				text:  string,
			}{{1000, "m"}, {900, "cm"}, {500, "d"}, {400, "cd"}, {100, "c"}, {90, "xc"}, {50, "l"}, {40, "xl"}, {10, "x"}, {9, "ix"}, {5, "v"}, {4, "iv"}, {1, "i"}}
			b := strings.builder_make(context.temp_allocator)
			n := v
			for r in ROMAN do for n >= r.value {
				strings.write_string(&b, r.text)
				n -= r.value
			}
			s := strings.to_string(b)
			return strings.to_upper(s, context.temp_allocator) if st == .Upper_Roman else s
		}
	case .Lower_Alpha, .Upper_Alpha, .Lower_Greek:
		if v >= 1 {
			// Bijective numbering: a..z, aa, ab... (alpha); α..ω (greek).
			GREEK :: "αβγδεζηθικλμνξοπρστυφχψω"
			digits := make([dynamic]rune, context.temp_allocator)
			base := i32(24 if st == .Lower_Greek else 26)
			n := v
			for n > 0 {
				n -= 1
				d := n % base
				if st == .Lower_Greek {
					k := 0
					for r in GREEK {
						if i32(k) == d {
							append(&digits, r)
							break
						}
						k += 1
					}
				} else {
					append(&digits, rune('A' if st == .Upper_Alpha else 'a') + rune(d))
				}
				n /= base
			}
			b := strings.builder_make(context.temp_allocator)
			for k := len(digits) - 1; k >= 0; k -= 1 do strings.write_rune(&b, digits[k])
			return strings.to_string(b)
		}
	}
	return fmt.tprintf("%d", v)
}

// --- The walk ---

// A counter in scope: `scope` is the node whose subtree (from the creating
// element on) sees it; it goes when that node's walk ends.
@(private)
Counter_Instance :: struct {
	name:  string,
	value: i32,
	scope: u32,
}

@(private)
Gen_State :: struct {
	counters:    [dynamic]Counter_Instance,
	quote_depth: int,
	changed:     bool,
	any:         bool,
	stale:       bool, // the last pass did not walk the tree: `.Gen_Cleared` flags may be out of date
}

// Resolves and places the generated content of every node (see above).
// Runs after styling; a change asks for layout. Without counters and
// quotes a node's content reads only its own style and fields: then only
// the nodes that have generated content or pseudo-element styles for it
// are visited, not the whole tree in document order.
@(private)
generate_content :: proc(ui: ^UI) {
	if ui.pseudo_elements & {.Before, .After} == {} && !ui.has_generated do return
	st := Gen_State{counters = make([dynamic]Counter_Instance, context.temp_allocator), stale = ui.generated.scanned}
	if ui.generated.ordered {
		gen_walk(ui, ui.root, &st)
		ui.generated.scanned = false
	} else {
		for i := u32(1); int(i) < len(ui.nodes); i += 1 { // nodes it generates come at the end, or into free slots: skipped as generated
			if .Alive not_in ui.nodes[i].flags || .Generated in ui.nodes[i].flags do continue
			if ui.nodes[i].pseudo_els & {.Before, .After} == {} && ui.nodes[i].bits & {.Gen_Inline_Before, .Gen_Inline_After} == {} && node_ext(ui, i).gen_node == {} do continue
			// Generated content needs the node and its ancestors displayed.
			shown := true
			top := i
			for p := i; p != 0; p = ui.nodes[p].parent {
				if ui.nodes[p].style.display == .None do shown = false
				top = p
			}
			if top != ui.root do continue // not in the tree
			if shown {
				gen_pseudo(ui, i, .Before, &st)
				gen_pseudo(ui, i, .After, &st)
			} else {
				gen_place(ui, i, .Before, false, "", "", nil, &st)
				gen_place(ui, i, .After, false, "", "", nil, &st)
			}
		}
		ui.generated.scanned = true
	}
	ui.has_generated = st.any
	if st.changed do ui.style_moved_layout = true
}

@(private)
gen_walk :: proc(ui: ^UI, i: u32, st: ^Gen_State) {
	if .Generated in ui.nodes[i].flags do return
	if ui.nodes[i].style.display == .None {
		// No boxes, no counters (CSS): its generated content goes, and so
		// does its subtree's, which this walk does not enter. Content left
		// there would outlive the rule that made it once no sheet styles
		// ::before or ::after any more (generate_content stops running),
		// and show again with the subtree. Once per time it is hidden:
		// nothing is generated under it meanwhile.
		gen_place(ui, i, .Before, false, "", "", nil, st)
		gen_place(ui, i, .After, false, "", "", nil, st)
		if .Gen_Cleared not_in ui.nodes[i].flags || st.stale {
			gen_clear(ui, i, st)
			ui.nodes[i].flags += {.Gen_Cleared}
		}
		return
	}
	ui.nodes[i].flags -= {.Gen_Cleared}
	apply_counters(ui, st, ui.nodes[i].style, ui.nodes[i].parent)
	gen_pseudo(ui, i, .Before, st)
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do gen_walk(ui, c, st)
	gen_pseudo(ui, i, .After, st)
	// Counters its children (and pseudo-elements) created go out of scope.
	k := 0
	for c in st.counters do if c.scope != i {
		st.counters[k] = c
		k += 1
	}
	resize(&st.counters, k)
}

// Removes the generated content of every node under `i`, whose own is gone
// already (so no child met here is a generated box).
@(private)
gen_clear :: proc(ui: ^UI, i: u32, st: ^Gen_State) {
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		gen_place(ui, c, .Before, false, "", "", nil, st)
		gen_place(ui, c, .After, false, "", "", nil, st)
		gen_clear(ui, c, st)
	}
}

// counter-reset, then counter-increment, then counter-set of a box whose
// new counters `scope` sees.
@(private)
apply_counters :: proc(ui: ^UI, st: ^Gen_State, s: ^Style, scope: u32) {
	g := &ui.generated
	if s.counter_reset != 0 && int(s.counter_reset) < len(g.counters) {
		for e in g.counters[s.counter_reset] {
			// A counter its sibling reset is replaced; an outer one nests.
			found := false
			for &c in st.counters do if c.name == e.name && c.scope == scope {
				c.value, found = e.value, true
			}
			if !found do append(&st.counters, Counter_Instance{e.name, e.value, scope})
		}
	}
	if s.counter_increment != 0 && int(s.counter_increment) < len(g.counters) {
		for e in g.counters[s.counter_increment] do counter_ref(st, e.name, scope).value += e.value
	}
	if s.counter_set != 0 && int(s.counter_set) < len(g.counters) {
		for e in g.counters[s.counter_set] do counter_ref(st, e.name, scope).value = e.value
	}
}

// The innermost counter `name` in scope, created at 0 when there is none.
@(private)
counter_ref :: proc(st: ^Gen_State, name: string, scope: u32) -> ^Counter_Instance {
	for k := len(st.counters) - 1; k >= 0; k -= 1 do if st.counters[k].name == name do return &st.counters[k]
	append(&st.counters, Counter_Instance{name, 0, scope})
	return &st.counters[len(st.counters) - 1]
}

// Whether node kind `k` generates boxes of their own (its children are
// items), or inline runs of text.
@(private)
generates_boxes :: proc(k: Kind) -> bool {
	return k == .Col || k == .Row || k == .Tab_Panel || k == .Dialog || k == .Popover || k == .Menu
}

@(private)
generates_runs :: proc(k: Kind) -> bool {
	#partial switch k {
	case .Text, .Button, .Tab, .Tooltip, .Option, .Checkbox, .Toggle, .Radio, .Menu_Item: return true
	}
	return false
}

@(private)
gen_pseudo :: proc(ui: ^UI, i: u32, e: css.Pseudo_Element, st: ^Gen_State) {
	kind := ui.nodes[i].kind
	ps, _ := pseudo_style(ui, i, e)
	if ps == nil || ps.content == 0 || ps.display == .None || !(generates_boxes(kind) || generates_runs(kind)) {
		gen_place(ui, i, e, false, "", "", nil, st)
		return
	}
	apply_counters(ui, st, ps, i)
	text, url := resolve_content(ui, i, ps, st)
	gen_place(ui, i, e, true, text, url, ps, st)
}

// The text (temp-allocated) and image a pseudo-element's content makes.
@(private)
resolve_content :: proc(ui: ^UI, i: u32, ps: ^Style, st: ^Gen_State) -> (text, url: string) {
	b := strings.builder_make(context.temp_allocator)
	n := &ui.nodes[i]
	quotes := []string{"\u201C", "\u201D", "\u2018", "\u2019"} // auto: English
	if ps.quotes != 0 && int(ps.quotes) < len(ui.generated.quotes) do quotes = ui.generated.quotes[ps.quotes]
	quote :: proc(quotes: []string, depth: int, close: bool) -> string {
		if len(quotes) < 2 do return ""
		pair := min(depth, len(quotes) / 2 - 1)
		return quotes[2 * pair + (1 if close else 0)]
	}
	for it in ui.generated.contents[ps.content] {
		switch it.kind {
		case .String: strings.write_string(&b, it.text)
		case .Url:    url = it.text
		case .Attr:
			// Skald's node fields in place of HTML attributes.
			switch it.text {
			case "id":          strings.write_string(&b, n.id)
			case "class":       for c, k in n.classes {
					if k > 0 do strings.write_byte(&b, ' ')
					strings.write_string(&b, c)
				}
			case "placeholder": strings.write_string(&b, node_ext(ui, i).placeholder)
			case "title":       strings.write_string(&b, n.tooltip)
			case "value":       strings.write_string(&b, n.text)
			}
		case .Counter:
			strings.write_string(&b, format_counter(counter_ref(st, it.text, i).value, it.style))
		case .Counters:
			first := true
			for c in st.counters do if c.name == it.text {
				if !first do strings.write_string(&b, it.sep)
				strings.write_string(&b, format_counter(c.value, it.style))
				first = false
			}
			if first do strings.write_string(&b, format_counter(counter_ref(st, it.text, i).value, it.style))
		case .Open_Quote:
			strings.write_string(&b, quote(quotes, st.quote_depth, false))
			st.quote_depth += 1
		case .Close_Quote:
			if st.quote_depth > 0 {
				st.quote_depth -= 1
				strings.write_string(&b, quote(quotes, st.quote_depth, true))
			}
		case .No_Open_Quote:
			st.quote_depth += 1
		case .No_Close_Quote:
			if st.quote_depth > 0 do st.quote_depth -= 1
		}
	}
	return strings.to_string(b), url
}

// Makes node `i`'s pseudo-element `e` exist (`want`) as a node or an inline
// run, or not; `ps` is its style.
@(private)
gen_place :: proc(ui: ^UI, i: u32, e: css.Pseudo_Element, want: bool, text, url: string, ps: ^Style, st: ^Gen_State) {
	slot := 0 if e == .Before else 1
	n := &ui.nodes[i]
	kind := n.kind
	positioned := ps != nil && (ps.position == .Absolute || ps.position == .Fixed)
	box := want && (generates_boxes(kind) || positioned) // an inline url() image is not drawn
	inline := want && !box
	st.any ||= want

	// An inline run (runs.odin); a box keeps none.
	run_text := text if inline else ""
	if gen_inline(ui, i, slot) != inline || node_ext(ui, i).gen_text[slot] != run_text {
		x := make_ext(ui, i)
		delete(x.gen_text[slot], ui.allocator)
		x.gen_text[slot] = strings.clone(run_text, ui.allocator)
		set_bit(ui, i, .Gen_Inline_Before if slot == 0 else .Gen_Inline_After, inline)
		st.changed = true
	}

	// A node of its own.
	g := node_ext(ui, i).gen_node[slot]
	gkind := Kind.Image if url != "" && text == "" else Kind.Text
	if g != 0 && (!box || ui.nodes[g].kind != gkind) {
		drop_subtree(ui, g)
		make_ext(ui, i).gen_node[slot] = 0
		g = 0
		st.changed = true
	}
	if !box do return
	if g == 0 {
		g = alloc_node(ui, gkind)
		ui.nodes[g].flags += {.Generated}
		if e == .Before {
			prepend_child(ui, i, g)
		} else {
			append_child(ui, i, g)
		}
		make_ext(ui, i).gen_node[slot] = g
		st.changed = true
	}
	gn := &ui.nodes[g]
	if gn.text != text {
		delete(gn.text, ui.allocator)
		gn.text = strings.clone(text, ui.allocator)
		st.changed = true
	}
	if gkind == .Image {
		if img := lookup_image(ui, url); img != gn.image {
			gn.image = img
			st.changed = true
		}
	}
	same := same_layout(ui, gn.style, ps)
	if !same do st.changed = true
	if !same_ink(ui, gn.style, ps) do ink_moved(ui, g)
	if !same do gn.edges = {ps.padding, ps.margin} // until layout resolves their percentages
	style_set(ui, g, ps)
	stacking_sync(ui, g)
	gn.marks += {.Styled}
}

// Whether node `i` is generated content (a ::before or ::after box).
@(private)
is_generated :: #force_inline proc(ui: ^UI, i: u32) -> bool {
	return .Generated in ui.nodes[i].flags
}

// The node events and selectors see for node `i`: its element for
// generated content.
@(private)
event_node :: proc(ui: ^UI, i: u32) -> u32 {
	if i != 0 && is_generated(ui, i) do return ui.nodes[i].parent
	return i
}

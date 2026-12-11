package skald

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import css "css"

@(private)
UA_SHEET_NAME :: "skald:ua"

// Built-in defaults, applied before every other sheet.
UA_STYLESHEET :: `
:root {
  background-color: #ffffff;
  color: #1b1d22;
  font-family: Inter;
  font-size: 14px;
}
button {
  padding: 6px 14px;
  border: 1px solid #c9ccd3;
  border-radius: 6px;
  background-color: #f4f5f7;
  text-align: center;
}
button:hover { background-color: #e9ebef; }
button:active { background-color: #dfe2e8; }
button:disabled { opacity: 0.5; }
button:focus-visible { outline: 2px solid #2f6fed; outline-offset: 2px; }
/* Clickable boxes (clickable): only they take focus among cols and rows. */
col:focus-visible, row:focus-visible { outline: 2px solid #2f6fed; outline-offset: 2px; }
input, textarea {
  width: 200px;
  padding: 6px 8px;
  border: 1px solid #c9ccd3;
  border-radius: 6px;
  background-color: #ffffff;
}
textarea { height: 80px; resize: both; }
input:focus, textarea:focus { border-color: #2f6fed; outline: 1px solid #2f6fed; }
input::placeholder, textarea::placeholder { color: #6b7079; }
input:disabled, textarea:disabled { opacity: 0.5; }
checkbox:disabled, toggle:disabled { opacity: 0.5; }
checkbox:focus-visible, toggle:focus-visible { outline: 2px solid #2f6fed; outline-offset: 2px; border-radius: 4px; }
dropdown {
  padding: 6px 28px 6px 10px;
  border: 1px solid #c9ccd3;
  border-radius: 6px;
  background-color: #ffffff;
}
dropdown:hover { border-color: #aeb2bb; }
dropdown:focus-visible { outline: 2px solid #2f6fed; outline-offset: 2px; }
dropdown:disabled { opacity: 0.5; }
/* The open popup (dropdown.odin); Skald places it, keep it fixed. Above
   dialogs, so a dropdown in a dialog opens over it. */
dropdown .options {
  position: fixed;
  z-index: 3000;
  max-height: 280px;
  overflow: auto;
  padding: 4px;
  border: 1px solid #c9ccd3;
  border-radius: 8px;
  background-color: #ffffff;
  box-shadow: 0 6px 16px rgba(0, 0, 0, 0.15);
}
option { padding: 6px 10px; border-radius: 4px; }
option.highlight, option:hover { background-color: #e9ebef; }
option.selected { font-weight: 600; }
/* Dialogs (dialog.odin): hidden until opened; Skald centers an open one in
   the window, over a backdrop. */
dialog { display: none; }
dialog::backdrop { background-color: rgba(0, 0, 0, 0.4); }
dialog:open {
  display: flex;
  position: fixed;
  z-index: 2000;
  max-width: 90%;
  max-height: 90%;
  overflow: auto;
  padding: 20px;
  gap: 12px;
  border: 1px solid #c9ccd3;
  border-radius: 10px;
  background-color: #ffffff;
  box-shadow: 0 12px 32px rgba(0, 0, 0, 0.25);
}
/* Tooltips (tooltip.odin): Skald places them under their node; keep them
   fixed, above everything. */
tooltip {
  position: fixed;
  z-index: 4000;
  max-width: 280px;
  padding: 4px 8px;
  border-radius: 4px;
  background-color: #1b1d22;
  color: #ffffff;
  font-size: 12px;
  font-weight: 400;
  box-shadow: 0 2px 6px rgba(0, 0, 0, 0.2);
}
/* Virtual lists (list.odin): a scroll container whose rows Skald places. */
list { overflow: auto; }
.list-row { align-items: center; }
/* Sliders (slider.odin): 24px tall with the thumb, a comfortable target. */
slider { width: 160px; padding: 4px 0; }
slider:disabled { opacity: 0.5; }
slider:focus-visible { outline: 2px solid #2f6fed; outline-offset: 2px; border-radius: 4px; }
/* Radio groups and tabs (choice.odin). A radio is at least a 24px target. */
radio-group { gap: 6px; }
radio { min-height: 24px; }
radio:disabled { opacity: 0.5; }
radio:focus-visible { outline: 2px solid #2f6fed; outline-offset: 2px; border-radius: 4px; }
tab-list { flex-shrink: 0; gap: 2px; border-bottom-width: 1px; border-style: solid; border-color: #c9ccd3; }
tab {
  padding: 8px 14px;
  border-bottom-width: 2px;
  border-style: solid;
  border-color: transparent;
  border-radius: 6px 6px 0 0;
}
tab:hover { background-color: rgba(128, 128, 128, 0.12); }
tab:checked { border-color: #2f6fed; font-weight: 600; }
tab:focus-visible { outline: 2px solid #2f6fed; outline-offset: 2px; }
tab-panel { display: none; flex-grow: 1; padding-top: 12px; }
tab-panel:checked { display: flex; }
/* The window's title bar (titlebar.odin): on the app's own background, in
   its text color, so it matches any theme without app CSS. */
#titlebar {
  flex-shrink: 0;
  height: 34px;
  align-items: center;
  padding-left: 12px;
  border-bottom-width: 1px;
  border-style: solid;
  border-color: rgba(128, 128, 128, 0.2);
  user-select: none;
}
#window-title { flex: 1; font-size: 13px; font-weight: 600; color: inherit; opacity: 0.85; }
/* Every box property app rules for 'button' might set, reset here (an id
   in the selector outranks them). */
#titlebar button {
  width: 46px;
  height: 33px;
  min-width: 0;
  min-height: 0;
  margin: 0;
  padding: 0;
  border: none;
  border-radius: 0;
  background-color: transparent;
  color: inherit;
  font-size: 16px;
  font-weight: 400;
  opacity: 0.8;
}
#titlebar button:hover { background-color: rgba(128, 128, 128, 0.2); opacity: 1; }
#titlebar button:active { background-color: rgba(128, 128, 128, 0.3); }
#titlebar #window-close:hover { background-color: #e81123; color: #ffffff; }
#titlebar #window-close:active { background-color: #c50f1f; color: #ffffff; }
`

Style_Error :: struct {
	sheet:     string,
	line, col: i32,
	message:   string,
}

Sheet :: struct {
	name:   string,
	parsed: css.Stylesheet,
	rules:  []Compiled_Rule,
	keyframes: []Compiled_Keyframes, // animation.odin
	errors: []Style_Error,
}

@(private)
Compiled_Rule :: struct {
	selectors: []css.Selector,
	decls:     []Compiled_Decl,
	elements:  css.Pseudo_Elements, // its selectors' pseudo-elements (.None: the node itself)
	media:     []^css.Condition,    // the @media blocks around it
	active:    bool,                // they all match now (media_sync)
}

@(private)
Compiled_Decl :: struct {
	decl:    ^css.Declaration,
	values:  []Prop_Value, // empty when custom or has_var
	custom:  bool,         // `--name: ...`
	has_var: bool,         // value contains var(): a property is parsed per node after substitution, a custom property is substituted on its element
}

@(private)
KIND_LIST :: "window, col, row, text, button, input, textarea, checkbox, toggle, dropdown, image, option"

// The first compound whose type selector names no element kind.
@(private)
unknown_kind :: proc(sel: css.Selector) -> (css.Compound, bool) {
	for c in sel.compounds {
		for fn in c.fns do for a in fn.args do if bad, found := unknown_kind(a); found do return bad, true
		if c.type_name == "" do continue
		known := false
		for k in KIND_NAMES do if k == c.type_name do known = true
		if !known do return c, true
	}
	return {}, false
}

// Nodes matching a CSS selector list, in document order (`limit` > 0 stops
// after that many). Returns an error message for an invalid selector. Like
// `children`, the result is a view for immediate use: it is allocated with
// `allocator`, the temp allocator by default.
select :: proc(ui: ^UI, selector: string, limit := 0, allocator := context.temp_allocator) -> ([]Node, string) {
	update(ui)
	parsed := css.parse_selectors(selector, context.temp_allocator)
	defer css.destroy(&parsed)
	if len(parsed.errors) > 0 {
		e := parsed.errors[0]
		return nil, fmt.aprintf("bad selector '%s': %s (col %d)", selector, e.message, e.col, allocator = allocator)
	}
	sels := parsed.rules[0].selectors
	for sel in sels {
		if c, bad := unknown_kind(sel); bad {
			return nil, fmt.aprintf("bad selector '%s': unknown element kind '%s' (kinds: %s)", selector, c.type_name, KIND_LIST, allocator = allocator)
		}
		if sel.pseudo_element != .None do return nil, fmt.aprintf("bad selector '%s': pseudo-elements are not nodes", selector, allocator = allocator)
	}
	out := make([dynamic]Node, allocator)
	walk :: proc(ui: ^UI, i: u32, sels: []css.Selector, limit: int, out: ^[dynamic]Node) {
		if limit > 0 && len(out) >= limit do return
		for &sel in sels {
			if match_selector(ui, i, sel.compounds) {
				append(out, handle(ui, i))
				break
			}
		}
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do if !is_generated(ui, c) do walk(ui, c, sels, limit, out)
	}
	walk(ui, ui.root, sels, limit, &out)
	return out[:], ""
}

// Adds a stylesheet, or replaces the one with the same name in place (keeping
// its cascade position). Returns the sheet's errors; they are also printed to
// stderr unless `Config.quiet` is set. In debug builds, when the file `name`
// sits next to the calling source file, the sheet reloads when it is saved
// (see reload.odin).
add_stylesheet :: proc(ui: ^UI, name, source: string, loc := #caller_location) -> []Style_Error {
	errs := add_stylesheet_source(ui, name, source)
	if path, ok := watch_path(ui, name, loc); ok do watch_sheet(ui, name, path)
	return errs
}

@(private)
add_stylesheet_source :: proc(ui: ^UI, name, source: string) -> []Style_Error {
	parsed := css.parse(source, ui.allocator)
	alloc := mem.dynamic_arena_allocator(parsed.arena)
	sheet := Sheet{parsed = parsed}
	sheet.name = clone(name, alloc)

	errors := make([dynamic]Style_Error, alloc)
	for e in parsed.errors do append(&errors, Style_Error{sheet.name, e.line, e.col, e.message})
	// Fonts first: font-family values name them.
	for &ff in parsed.font_faces do if err := load_font_face(ui, &ff); err != "" {
		append(&errors, Style_Error{sheet.name, ff.line, ff.col, strings.clone(err, alloc)})
	}

	rules := make([dynamic]Compiled_Rule, alloc)
	checked := make(map[^css.Condition]bool, context.temp_allocator) // @media validated / @supports result
	rule_loop: for &r in parsed.rules {
		media := make([dynamic]^css.Condition, alloc)
		for c in r.conditions {
			if c.media {
				if c not_in checked {
					checked[c] = true
					if err := media_validate(c.root); err != "" do append(&errors, Style_Error{sheet.name, c.line, c.col, fmt.aprintf("@media %s: %s", c.text, err, allocator = alloc)})
				}
				append(&media, c)
				continue
			}
			ok, known := checked[c]
			if !known {
				ok = supports_eval(ui, c.root)
				checked[c] = ok
			}
			if !ok do continue rule_loop
		}
		sels := make([dynamic]css.Selector, alloc)
		elements: css.Pseudo_Elements
		for sel in r.selectors {
			if c, bad := unknown_kind(sel); bad {
				msg := fmt.aprintf("unknown element kind '%s' (kinds: %s)", c.type_name, KIND_LIST, allocator = alloc)
				append(&errors, Style_Error{sheet.name, c.line, c.col, msg})
				continue
			}
			append(&sels, sel)
			elements += {sel.pseudo_element}
		}
		if len(sels) == 0 do continue

		decls := make([dynamic]Compiled_Decl, alloc)
		for &d in r.decls {
			cd := Compiled_Decl{decl = &d}
			if strings.has_prefix(d.name, "--") {
				cd.custom = true
				cd.has_var = contains_var(d.value)
			} else if contains_var(d.value) {
				if !is_known_property(d.name) {
					append(&errors, Style_Error{sheet.name, d.line, d.col, strings.clone(unknown_property_message(d.name), alloc)})
					continue
				}
				cd.has_var = true
			} else {
				values := make([dynamic]Prop_Value, alloc)
				if err := parse_declaration(ui, d.name, d.value, &values); err != "" {
					append(&errors, Style_Error{sheet.name, d.line, d.col, strings.clone(err, alloc)})
					continue
				}
				cd.values = values[:]
			}
			append(&decls, cd)
		}
		append(&rules, Compiled_Rule{selectors = sels[:], decls = decls[:], elements = elements, media = media[:], active = len(media) == 0})
	}
	sheet.rules = rules[:]
	sheet.keyframes = compile_keyframes(ui, &sheet, &errors, alloc)
	sheet.errors = errors[:]

	if !ui.config.quiet {
		for e in sheet.errors do fmt.eprintfln("skald: %s:%d:%d: %s", e.sheet, e.line, e.col, e.message)
	}

	replaced := false
	for &s in ui.sheets {
		if s.name == name {
			sheet_destroy(&s)
			s = sheet
			replaced = true
			break
		}
	}
	if !replaced do append(&ui.sheets, sheet)
	update_pseudo_elements(ui)
	media_sync(ui, force = true)
	clear_var_errors(ui)
	ui.dirty = DIRTY_ALL
	return sheet.errors
}

remove_stylesheet :: proc(ui: ^UI, name: string) -> bool {
	unwatch_sheet(ui, name)
	for &s, i in ui.sheets {
		if s.name == name {
			sheet_destroy(&s)
			ordered_remove(&ui.sheets, i)
			update_pseudo_elements(ui)
			clear_var_errors(ui)
			ui.dirty = DIRTY_ALL
			return true
		}
	}
	return false
}

// Every current stylesheet error: parse/compile errors of all sheets plus
// errors found while resolving var() during the last style pass. Allocated
// with `allocator`, the temp allocator by default.
style_errors :: proc(ui: ^UI, allocator := context.temp_allocator) -> []Style_Error {
	out := make([dynamic]Style_Error, allocator)
	for s in ui.sheets do append(&out, ..s.errors)
	append(&out, ..ui.var_errors[:])
	return out[:]
}

@(private)
sheet_destroy :: proc(s: ^Sheet) {
	css.destroy(&s.parsed)
	s^ = {}
}

@(private)
clear_var_errors :: proc(ui: ^UI) {
	for e in ui.var_errors do delete(e.message, ui.allocator)
	clear(&ui.var_errors)
	clear(&ui.var_reported)
}

@(private)
contains_var :: proc(toks: []css.Token) -> bool {
	for t in toks do if t.kind == .Function && t.text == "var" do return true
	return false
}

// --- matching ---------------------------------------------------------------

@(private)
match_compound :: proc(ui: ^UI, i: u32, c: ^css.Compound) -> bool {
	kind := ui.nodes[i].kind
	flags := ui.nodes[i].flags
	if c.type_name != "" && KIND_NAMES[kind] != c.type_name do return false
	if c.id != "" && ui.nodes[i].id != c.id do return false
	classes := ui.nodes[i].classes
	for want in c.classes {
		found := false
		for have in classes {
			if have == want {
				found = true
				break
			}
		}
		if !found do return false
	}
	for p in c.pseudos {
		ok: bool
		switch p {
		case .Hover:             ok = .Hover in flags
		case .Active:            ok = .Active in flags
		case .Focus:             ok = .Focus in flags
		case .Focus_Visible:     ok = .Focus_Visible in flags
		case .Focus_Within:      ok = ui.focused != 0 && is_ancestor_or_self(ui, i, ui.focused)
		case .Disabled:          ok = .Disabled in flags
		case .Enabled:           ok = is_operable(ui, i) && .Disabled not_in flags
		case .Placeholder_Shown: ok = is_field(kind) && ui.nodes[i].text == "" && ui.nodes[i].placeholder != ""
		case .Checked:           ok = .Checked in flags
		case .First_Child:       ok = ui.nodes[i].parent != 0 && sibling(ui, i, false) == 0
		case .Last_Child:        ok = ui.nodes[i].parent != 0 && sibling(ui, i, true) == 0
		case .Only_Child:        ok = ui.nodes[i].parent != 0 && sibling(ui, i, false) == 0 && sibling(ui, i, true) == 0
		case .First_Of_Type:     ok = ui.nodes[i].parent != 0 && type_position(ui, i, false) == 1
		case .Last_Of_Type:      ok = ui.nodes[i].parent != 0 && type_position(ui, i, true) == 1
		case .Only_Of_Type:      ok = ui.nodes[i].parent != 0 && type_position(ui, i, false) == 1 && type_position(ui, i, true) == 1
		case .Empty:             ok = first_element_child(ui, i) == 0 && (ui.nodes[i].text == "" || is_field(kind) || kind == .Image)
		case .Root:              ok = kind == .Root
		case .Open:              ok = .Open in flags || ui.open_dropdown == i
		}
		if !ok do return false
	}
	for &fn in c.fns {
		ok: bool
		switch fn.kind {
		case .Not:       ok = !any_selector(ui, i, fn.args)
		case .Is, .Where: ok = any_selector(ui, i, fn.args)
		case .Has:       ok = has_relative(ui, i, fn.args)
		case .Nth_Child, .Nth_Last_Child, .Nth_Of_Type, .Nth_Last_Of_Type:
			if ui.nodes[i].parent == 0 || (len(fn.args) > 0 && !any_selector(ui, i, fn.args)) do return false
			from_end := fn.kind == .Nth_Last_Child || fn.kind == .Nth_Last_Of_Type
			n: i32 = 1
			for s := sibling(ui, i, from_end); s != 0; s = sibling(ui, s, from_end) {
				if (fn.kind == .Nth_Of_Type || fn.kind == .Nth_Last_Of_Type) && ui.nodes[s].kind != kind do continue
				if len(fn.args) > 0 && !any_selector(ui, s, fn.args) do continue
				n += 1
			}
			// n = a*k + b for some k >= 0.
			ok = n == fn.b if fn.a == 0 else (n - fn.b) % fn.a == 0 && (n - fn.b) / fn.a >= 0
		}
		if !ok do return false
	}
	return true
}

// The previous sibling, or the next one when `next` (generated ::before and
// ::after boxes are not siblings to selectors).
@(private)
sibling :: proc(ui: ^UI, i: u32, next: bool) -> u32 {
	s := ui.nodes[i].next_sibling if next else ui.nodes[i].prev_sibling
	for s != 0 && is_generated(ui, s) do s = ui.nodes[s].next_sibling if next else ui.nodes[s].prev_sibling
	return s
}

// Node `i`'s first child that is not generated content.
@(private)
first_element_child :: proc(ui: ^UI, i: u32) -> u32 {
	c := ui.nodes[i].first_child
	for c != 0 && is_generated(ui, c) do c = ui.nodes[c].next_sibling
	return c
}

// Node `i`'s 1-based position among its siblings of its kind, counted from
// the end when `from_end`.
@(private)
type_position :: proc(ui: ^UI, i: u32, from_end: bool) -> int {
	n := 1
	for s := sibling(ui, i, from_end); s != 0; s = sibling(ui, s, from_end) do if ui.nodes[s].kind == ui.nodes[i].kind do n += 1
	return n
}

@(private)
any_selector :: proc(ui: ^UI, i: u32, sels: []css.Selector) -> bool {
	for &s in sels do if match_selector(ui, i, s.compounds) do return true
	return false
}

// :has(): some node the relative selectors reach from `anchor` matches.
@(private)
has_relative :: proc(ui: ^UI, anchor: u32, sels: []css.Selector) -> bool {
	in_subtree :: proc(ui: ^UI, first: u32, sel: ^css.Selector, anchor: u32) -> bool {
		for c := first; c != 0; c = ui.nodes[c].next_sibling {
			if is_generated(ui, c) do continue
			if match_selector(ui, c, sel.compounds, anchor) || in_subtree(ui, ui.nodes[c].first_child, sel, anchor) do return true
		}
		return false
	}
	for &sel in sels {
		#partial switch sel.compounds[0].combinator {
		case .Child, .Descendant:
			if in_subtree(ui, ui.nodes[anchor].first_child, &sel, anchor) do return true
		case:
			// `+` / `~`: later siblings and what is inside them.
			for s := sibling(ui, anchor, true); s != 0; s = sibling(ui, s, true) {
				if match_selector(ui, s, sel.compounds, anchor) || in_subtree(ui, ui.nodes[s].first_child, &sel, anchor) do return true
			}
		}
	}
	return false
}

// Whether node `i` matches the compounds (right to left). With an
// `anchor` (a :has() relative selector), the first compound must also
// relate to it by its combinator.
@(private)
match_selector :: proc(ui: ^UI, i: u32, compounds: []css.Compound, anchor: u32 = 0) -> bool {
	last := len(compounds) - 1
	if !match_compound(ui, i, &compounds[last]) do return false
	if last == 0 do return anchor == 0 || relates(ui, i, anchor, compounds[0].combinator)
	rest := compounds[:last]
	switch compounds[last].combinator {
	case .Child:
		p := ui.nodes[i].parent
		return p != 0 && match_selector(ui, p, rest, anchor)
	case .Descendant:
		for p := ui.nodes[i].parent; p != 0; p = ui.nodes[p].parent {
			if match_selector(ui, p, rest, anchor) do return true
		}
		return false
	case .Next_Sibling:
		s := sibling(ui, i, false)
		return s != 0 && match_selector(ui, s, rest, anchor)
	case .Subsequent_Sibling:
		for s := sibling(ui, i, false); s != 0; s = sibling(ui, s, false) {
			if match_selector(ui, s, rest, anchor) do return true
		}
		return false
	case .None:
		return true
	}
	return false
}

// Whether `x` stands in relation `comb` to `anchor` (x is its child,
// descendant, next or a later sibling).
@(private)
relates :: proc(ui: ^UI, x, anchor: u32, comb: css.Combinator) -> bool {
	switch comb {
	case .Child:
		return ui.nodes[x].parent == anchor
	case .Descendant, .None:
		for p := ui.nodes[x].parent; p != 0; p = ui.nodes[p].parent do if p == anchor do return true
	case .Next_Sibling:
		return sibling(ui, x, false) == anchor
	case .Subsequent_Sibling:
		for s := sibling(ui, x, false); s != 0; s = sibling(ui, s, false) do if s == anchor do return true
	}
	return false
}

// --- cascade ----------------------------------------------------------------

@(private)
Match :: struct {
	key:      u64, // important | specificity | sheet | order; ascending = increasing priority
	decl:     ^Compiled_Decl,
	sheet:    ^Sheet,
	selector: ^css.Selector,
}

// Where a computed property came from, for `explain`.
@(private)
Winner :: struct {
	sheet:    string,
	selector: string,
	decl:     ^css.Declaration,
}

// The most tokens one var() substitution may produce (a custom property's
// value, or a declaration's value): browsers cap it too (Chromium: 65 536),
// which stops a few lines of CSS from expanding exponentially.
@(private)
VAR_MAX_TOKENS :: 65536

// The longest chain of an element's own custom properties referring to each
// other (`--b: var(--a)`, `--c: var(--b)` ...): each link recurses, so a
// generated stylesheet could otherwise run out of stack.
@(private)
VAR_MAX_CHAIN :: 1024

@(private)
Var_State :: enum u8 {
	Resolved, // `value` holds the final tokens
	Pending,  // `value` still has var() references (this element's own declaration)
	Resolving,
	Invalid,  // guaranteed-invalid: an error, a cycle or too large an expansion
}

@(private)
Var_Entry :: struct {
	name:   string,
	value:  []css.Token,
	state:  Var_State,
	cyclic: bool,   // part of a var() cycle
	match:  ^Match, // the declaration (errors)
}

// The custom properties of one element: its own declarations, resolved
// against the inherited ones (`parent`), which are already final.
@(private)
Var_Env :: struct {
	parent: ^Var_Env,
	vars:   [dynamic]Var_Entry,
	stack:  [dynamic]int, // the entries being resolved (cycle detection)
}

@(private)
Var_Status :: enum u8 {
	Found,
	Missing,
	Invalid,
}

// The value of custom property `name` on `env`'s element or what it inherits.
// This element's own var() references resolve on first use.
@(private)
var_lookup :: proc(ui: ^UI, env: ^Var_Env, name: string) -> ([]css.Token, Var_Status) {
	for e := env; e != nil; e = e.parent {
		#reverse for v, k in e.vars {
			if v.name != name do continue
			switch v.state {
			case .Resolved: return v.value, .Found
			case .Invalid:  return nil, .Invalid
			case .Pending:
				resolve_var(ui, e, k)
				if e.vars[k].state == .Resolved do return e.vars[k].value, .Found
				return nil, .Invalid
			case .Resolving:
				// A cycle: every entry from this one up the stack is part of it.
				at := 0
				for q, p in e.stack do if q == k do at = p
				for q in e.stack[at:] do e.vars[q].cyclic = true
				return nil, .Invalid
			}
		}
	}
	return nil, .Missing
}

// Substitutes the var() references of `env.vars[k]` (an element's own
// custom property) against the environment: inherited properties and the
// element's other ones, whatever their order. Cycles and expansions past
// VAR_MAX_TOKENS make it invalid.
@(private)
resolve_var :: proc(ui: ^UI, env: ^Var_Env, k: int) {
	if len(env.stack) >= VAR_MAX_CHAIN {
		env.vars[k].state = .Invalid
		report_var_error(ui, env.vars[k].match^, fmt.tprintf("'%s': var() references chain more than %d custom properties", env.vars[k].name, VAR_MAX_CHAIN))
		return
	}
	env.vars[k].state = .Resolving
	if env.stack == nil do env.stack = make([dynamic]int, context.temp_allocator)
	append(&env.stack, k)
	buf := make([dynamic]css.Token)
	defer delete(buf)
	err := substitute_vars(ui, env, env.vars[k].value, 0, &buf)
	pop(&env.stack)
	v := &env.vars[k]
	if err == "" && v.cyclic do err = fmt.tprintf("'%s' depends on itself through var()", v.name)
	if err != "" {
		v.state = .Invalid
		report_var_error(ui, v.match^, err)
		return
	}
	v.value = slice.clone(buf[:], context.temp_allocator)
	v.state = .Resolved
}

// The declarations that apply to node `i` (or to its pseudo-element
// `element`), in cascade order.
@(private)
collect_matches :: proc(ui: ^UI, i: u32, out: ^[dynamic]Match, element := css.Pseudo_Element.None) {
	for &sheet, si in ui.sheets {
		order: u64 = 0
		for &rule in sheet.rules {
			best: ^css.Selector
			if rule.active && element in rule.elements {
				for &sel in rule.selectors {
					if sel.pseudo_element == element && (best == nil || sel.specificity > best.specificity) && match_selector(ui, i, sel.compounds) do best = &sel
				}
			}
			if best == nil {
				order += u64(len(rule.decls))
				continue
			}
			for &d in rule.decls {
				key := u64(d.decl.important) << 63 | u64(best.specificity & 0xFFFFFF) << 32 | u64(si & 0xFF) << 24 | (order & 0xFFFFFF)
				append(out, Match{key = key, decl = &d, sheet = &sheet, selector = best})
				order += 1
			}
		}
	}
	slice.sort_by(out[:], proc(a, b: Match) -> bool { return a.key < b.key })
}

// The pseudo-elements some sheet styles, and how far their selectors reach.
@(private)
update_pseudo_elements :: proc(ui: ^UI) {
	ui.pseudo_elements = {}
	ui.selector_reach = {}
	for s in ui.sheets do for r in s.rules {
		ui.pseudo_elements += r.elements
		for sel in r.selectors do ui.selector_reach += sel.reach
	}
	ui.pseudo_elements -= {.None}
}

// Computes the styles of node `i`'s pseudo-elements (those it can show and
// some rule matches), inheriting from its style; `env` holds its variables.
@(private)
pseudo_styles :: proc(ui: ^UI, i: u32, env: ^Var_Env) {
	n := &ui.nodes[i]
	can: css.Pseudo_Elements
	if is_field(n.kind) do can += {.Placeholder}
	if is_field(n.kind) || paints_text(n.kind) do can += {.Selection}
	if n.kind == .Dialog do can += {.Backdrop}
	if generates_boxes(n.kind) || generates_runs(n.kind) do can += {.Before, .After}
	can &= ui.pseudo_elements
	had: css.Pseudo_Elements
	if n.pseudo != nil {
		for s, e in n.pseudo.set do if s != {} do had += {e}
		n.pseudo.set = {}
	}
	inherits := false
	defer n.pseudo_inherits = inherits
	for e in can {
		pe_env: Var_Env
		set: Prop_Set
		st := cascade_node(ui, i, &n.style, env, &pe_env, nil, e, &set, &inherits)
		if set == {} do continue
		if n.pseudo == nil do n.pseudo = new(Pseudo_Styles, ui.allocator)
		// An inline ::before or ::after that stays is laid out and painted
		// with its element (runs.odin): its style changes move them. (A
		// box of its own compares its style in gen_place; one that comes
		// or goes changes its element's runs there.)
		old := &n.pseudo.style[e]
		if (e == .Before || e == .After) && e in had && generates_runs(n.kind) && old.content != 0 && st.content != 0 {
			if !same_layout(old, &st) {
				ui.style_moved_layout = true
			} else if !same_ink(old, &st) {
				ui.style_moved_ink = true
			}
		}
		n.pseudo.style[e] = st
		n.pseudo.set[e] = set
	}
}

// Node `i`'s style for pseudo-element `e` and the properties rules declared
// for it; nil when no rule styles it.
@(private)
pseudo_style :: proc(ui: ^UI, i: u32, e: css.Pseudo_Element) -> (^Style, Prop_Set) {
	p := ui.nodes[i].pseudo
	if p == nil || p.set[e] == {} do return nil, {}
	return &p.style[e], p.set[e]
}

// Runs the cascade for node `i` (or its pseudo-element `element`) and
// computes its style. `env` receives the custom properties (chained to
// `parent_env`). When `track` is not nil it records the winning declaration
// of each property; `set` receives the properties declared; `inherits` is
// set when some non-inherited property is declared `inherit` (its value
// then follows the parent's).
@(private)
cascade_node :: proc(ui: ^UI, i: u32, parent_style: ^Style, parent_env, env: ^Var_Env, track: ^[Prop]Winner, element := css.Pseudo_Element.None, set: ^Prop_Set = nil, inherits: ^bool = nil) -> Style {
	ui.cascades += 1
	matches := make([dynamic]Match, context.temp_allocator)
	collect_matches(ui, i, &matches, element)

	env.parent = parent_env
	env.vars = make([dynamic]Var_Entry, context.temp_allocator)
	env.stack = nil
	pending := false
	for &m in matches {
		if !m.decl.custom do continue
		append(&env.vars, Var_Entry{name = m.decl.decl.name, value = m.decl.decl.value, state = .Pending if m.decl.has_var else .Resolved, match = &m})
		pending ||= m.decl.has_var
	}
	// Custom properties are computed where they are declared; children
	// inherit the substituted tokens.
	if pending do for k in 0 ..< len(env.vars) {
		if env.vars[k].state != .Pending do continue
		overridden := false // a later declaration of the name wins (it resolves, this one never shows)
		for later in env.vars[k + 1:] do overridden ||= later.name == env.vars[k].name
		if !overridden do resolve_var(ui, env, k)
	}

	specified: [Prop]Value
	for m in matches {
		if m.decl.custom do continue
		values := m.decl.values
		if m.decl.has_var {
			buf := make([dynamic]css.Token)
			err := substitute_vars(ui, env, m.decl.decl.value, 0, &buf)
			if err == "" {
				parsed := make([dynamic]Prop_Value, context.temp_allocator)
				err = parse_declaration(ui, m.decl.decl.name, buf[:], &parsed)
				values = parsed[:]
			}
			delete(buf)
			if err != "" {
				report_var_error(ui, m, err)
				continue
			}
		}
		for pv in values {
			specified[pv.prop] = pv.value
			if track != nil do track[pv.prop] = Winner{m.sheet.name, m.selector.text, m.decl.decl}
			if set != nil do prop_incl(set, pv.prop)
			if g, is_global := pv.value.(Global); is_global && g == .Inherit && inherits != nil && !slice.contains(INHERITED[:], pv.prop) do inherits^ = true
		}
	}
	if element != .None do return compute_style(ui.nodes[i].kind, &specified, parent_style, &ui.units)
	if i == ui.root do ui.units.root_font = initial_style(.Root).font_size
	s := compute_style(ui.nodes[i].kind, &specified, parent_style, &ui.units)
	if i == ui.root do ui.units.root_font = s.font_size
	return s
}

@(private)
report_var_error :: proc(ui: ^UI, m: Match, err: string) {
	if m.decl in ui.var_reported do return
	ui.var_reported[m.decl] = {}
	d := m.decl.decl
	e := Style_Error{m.sheet.name, d.line, d.col, fmt.aprintf("%s: %s", d.name, err, allocator = ui.allocator)}
	append(&ui.var_errors, e)
	if !ui.config.quiet do fmt.eprintfln("skald: %s:%d:%d: %s", e.sheet, e.line, e.col, e.message)
}

@(private)
substitute_vars :: proc(ui: ^UI, env: ^Var_Env, toks: []css.Token, depth: int, out: ^[dynamic]css.Token) -> string {
	too_large :: "var() expands to more than 65536 tokens"
	if depth > 16 do return "var() fallbacks nested too deep"
	i := 0
	for i < len(toks) {
		t := toks[i]
		if t.kind != .Function || t.text != "var" {
			if len(out) >= VAR_MAX_TOKENS do return too_large
			append(out, t)
			i += 1
			continue
		}
		// Find the matching ')'.
		j := i + 1
		nest := 1
		for j < len(toks) {
			#partial switch toks[j].kind {
			case .Function, .Open_Paren: nest += 1
			case .Close_Paren:           nest -= 1
			}
			if nest == 0 do break
			j += 1
		}
		if j >= len(toks) do return "unclosed 'var('"
		args := toks[i + 1:j]
		k := 0
		for k < len(args) && args[k].kind == .Whitespace do k += 1
		if k >= len(args) || args[k].kind != .Ident || !strings.has_prefix(args[k].text, "--") {
			return "var() needs a custom property name like --name"
		}
		name := args[k].text
		k += 1
		for k < len(args) && args[k].kind == .Whitespace do k += 1
		fallback: []css.Token
		has_fallback := false
		if k < len(args) {
			if args[k].kind != .Comma do return fmt.tprintf("unexpected %s in var()", css.token_string(args[k]))
			fallback = args[k + 1:]
			has_fallback = true
		}
		value, status := var_lookup(ui, env, name)
		switch {
		case status == .Found:
			// Already substituted where it was declared.
			if len(out) + len(value) > VAR_MAX_TOKENS do return too_large
			append(out, ..value)
		case has_fallback:
			if err := substitute_vars(ui, env, fallback, depth + 1, out); err != "" do return err
		case status == .Invalid:
			return fmt.tprintf("custom property '%s' is invalid", name)
		case:
			return fmt.tprintf("undefined variable '%s'", name)
		}
		i = j + 1
	}
	return ""
}

@(private)
style_tree :: proc(ui: ^UI) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	root_env: Var_Env
	style_subtree(ui, ui.root, nil, &root_env)
}

// Whether `display: none` hides a node's ancestors, in the style the pass
// computes (`now`) and in the one it replaces (`was`). Nothing runs inside a
// hidden subtree: its nodes have no style to start a transition from and
// their animations are cancelled (they start over when it is shown again).
@(private)
Hidden_Above :: struct {
	now, was: bool,
}

@(private)
style_subtree :: proc(ui: ^UI, i: u32, parent_style: ^Style, parent_env: ^Var_Env, above := Hidden_Above{}) {
	ui.nodes_styled += 1
	env: Var_Env
	inherits: bool
	base := cascade_node(ui, i, parent_style, parent_env, &env, nil, inherits = &inherits)
	ui.nodes[i].inherits = inherits
	hidden := Hidden_Above{now = above.now || base.display == .None, was = above.was || ui.nodes[i].style.display == .None}
	style := finish_style(ui, i, &base, parent_style, hidden)
	pseudo_styles(ui, i, &env)
	n := &ui.nodes[i]
	n.restyle, n.restyle_below = false, false
	for c := n.first_child; c != 0; c = ui.nodes[c].next_sibling {
		if is_generated(ui, c) do continue // styled from its element's pseudo-element (generated.odin)
		style_subtree(ui, c, &style, &env, hidden)
	}
}

// Turns node `i`'s cascaded style `base` into the style it shows (running
// transitions and animations at the clock, the size the user resized it
// to), notes whether that moved layout or only ink, and stores it. While
// transitions or animations run on it, it keeps `base` in `ui.anim_base`,
// so a clock tick redoes only this step (`transition_tick`).
@(private)
finish_style :: proc(ui: ^UI, i: u32, base: ^Style, parent_style: ^Style, hidden: Hidden_Above) -> Style {
	style := base^
	transition_apply(ui, i, &style, hidden)
	animation_apply(ui, i, &style, parent_style, hidden.now)
	if ui.nodes[i].transitions > 0 || ui.nodes[i].animations > 0 {
		if ui.anim_base == nil do ui.anim_base = make(map[u32]Style, ui.allocator)
		ui.anim_base[i] = base^
	} else if len(ui.anim_base) > 0 {
		delete_key(&ui.anim_base, i)
	}
	// A box the user resized keeps the size it was dragged to (CSS resize).
	for v, axis in ui.nodes[i].resized do if v > 0 {
		l := Length{v - (edge_sum(&style)[axis] if style.box_sizing == .Content_Box else 0), .Px}
		if axis == 0 do style.width = l
		else do style.height = l
	}
	n := &ui.nodes[i]
	if !same_layout(&n.style, &style) {
		ui.style_moved_layout = true
	} else if !same_ink(&n.style, &style) {
		ui.style_moved_ink = true
	}
	n.style = style
	return style
}

// Restyles the subtrees `restyle` marked. Their ancestors are cascaded again
// only for the custom properties they pass down; their styles stay.
@(private)
restyle_nodes :: proc(ui: ^UI) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	root_env: Var_Env
	restyle_walk(ui, ui.root, nil, &root_env)
}

@(private)
restyle_walk :: proc(ui: ^UI, i: u32, parent_style: ^Style, parent_env: ^Var_Env, above := Hidden_Above{}) {
	n := &ui.nodes[i]
	if n.restyle {
		style_subtree(ui, i, parent_style, parent_env, above)
		return
	}
	if !n.restyle_below do return
	n.restyle_below = false
	env: Var_Env
	_ = cascade_node(ui, i, parent_style, parent_env, &env, nil)
	style := n.style
	hidden := above.now || style.display == .None // its style stays: hidden as before
	for c := n.first_child; c != 0; c = ui.nodes[c].next_sibling {
		if is_generated(ui, c) do continue
		restyle_walk(ui, c, &style, &env, Hidden_Above{now = hidden, was = hidden})
	}
}

// Whether two styles lay out the same: only paint differs (colors, opacity,
// radii, outlines, cursor, stacking, object-fit, transitions...).
@(private)
same_layout :: proc(a, b: ^Style) -> bool {
	return a.display == b.display && a.direction == b.direction &&
		a.width == b.width && a.height == b.height &&
		a.min_width == b.min_width && a.min_height == b.min_height &&
		a.max_width == b.max_width && a.max_height == b.max_height &&
		a.flex_basis == b.flex_basis && a.flex_grow == b.flex_grow && a.flex_shrink == b.flex_shrink &&
		a.padding == b.padding && a.margin == b.margin && a.border_width == b.border_width && a.gap == b.gap &&
		a.align_items == b.align_items && a.align_self == b.align_self && a.justify == b.justify &&
		a.wrap == b.wrap && a.align_content == b.align_content &&
		a.font == b.font && a.font_weight == b.font_weight && a.font_size == b.font_size && a.line_height == b.line_height &&
		a.font_style == b.font_style && a.font_numeric == b.font_numeric && a.letter_spacing == b.letter_spacing &&
		a.font_stretch == b.font_stretch && a.font_ligatures == b.font_ligatures && a.font_caps == b.font_caps &&
		a.font_east_asian == b.font_east_asian && a.font_position == b.font_position && a.font_features == b.font_features &&
		a.word_spacing == b.word_spacing && a.tab_size == b.tab_size && a.text_transform == b.text_transform &&
		a.text_indent == b.text_indent && a.word_break == b.word_break && a.hyphens == b.hyphens && a.writing_mode == b.writing_mode && a.text_orientation == b.text_orientation && a.line_clamp == b.line_clamp && a.text_dir == b.text_dir &&
		a.white_space == b.white_space && a.overflow_wrap == b.overflow_wrap && a.overflow == b.overflow &&
		a.position == b.position && a.inset == b.inset &&
		a.justify_items == b.justify_items && a.justify_self == b.justify_self &&
		a.grid_template == b.grid_template && a.grid_auto == b.grid_auto && a.grid_areas == b.grid_areas &&
		a.grid_flow == b.grid_flow && a.grid_lines == b.grid_lines &&
		a.box_sizing == b.box_sizing && a.order == b.order && a.margin_auto == b.margin_auto &&
		a.padding_pct == b.padding_pct && a.margin_pct == b.margin_pct &&
		a.aspect_ratio == b.aspect_ratio && a.aspect_auto == b.aspect_auto
}

// Whether two styles that lay out the same also reach as far when painted
// (culling reads the ink: shadows, outlines, transforms).
@(private)
same_ink :: proc(a, b: ^Style) -> bool {
	return a.outline_width == b.outline_width && a.outline_offset == b.outline_offset &&
		a.shadow_count == b.shadow_count && a.shadows == b.shadows &&
		a.text_shadow_count == b.text_shadow_count && a.text_shadows == b.text_shadows &&
		a.transform == b.transform && a.translate == b.translate && a.rotate == b.rotate &&
		a.scale == b.scale && a.transform_origin == b.transform_origin &&
		a.border_image == b.border_image && a.border_image_outset == b.border_image_outset &&
		// Whether a box is a stacking context decides whose ink it joins.
		(a.opacity < 1) == (b.opacity < 1) && a.isolate == b.isolate && a.blend == b.blend &&
		a.will_change == b.will_change && a.has_z == b.has_z && a.position == b.position &&
		a.filter == b.filter && a.backdrop_filter == b.backdrop_filter &&
		a.clip_path == b.clip_path && a.mask_image == b.mask_image
}

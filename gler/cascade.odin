package gler

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import css "css"

@(private)
UA_SHEET_NAME :: "gler:ua"

// Built-in defaults, applied before every other sheet. All but the title
// bar's rules are in an anonymous layer, the first of all (cascade_layer.odin):
// any app rule overrides them, whatever its specificity or layer. Dark where
// the app's `color-scheme` allows it (color_scheme.odin).
@(private)
UA_STYLESHEET :: `
@layer {
:root {
  background-color: light-dark(#ffffff, #1b1d22);
  color: light-dark(#1b1d22, #e6e8ec);
  font-family: Inter;
  font-size: 14px;
}
h1, h2, h3, h4, h5, h6 { font-weight: 600; }
h1 { font-size: 1.75em; }
h2 { font-size: 1.4em; }
h3 { font-size: 1.15em; }
/* What brings its own background brings its text color with it. */
button {
  padding: 6px 14px;
  border: 1px solid light-dark(#c9ccd3, #4a4e58);
  border-radius: 6px;
  background-color: light-dark(#f4f5f7, #2c2f36);
  color: light-dark(#1b1d22, #e6e8ec);
  text-align: center;
}
button:hover { background-color: light-dark(#e9ebef, #373b44); }
button:active { background-color: light-dark(#dfe2e8, #414650); }
button:disabled { opacity: 0.5; }
button:focus-visible { outline: 2px solid light-dark(#2f6fed, #6f9fff); outline-offset: 2px; }
/* Clickable boxes (clickable): only they take focus among cols and rows. */
col:focus-visible, row:focus-visible { outline: 2px solid light-dark(#2f6fed, #6f9fff); outline-offset: 2px; }
input, textarea {
  width: 200px;
  padding: 6px 8px;
  border: 1px solid light-dark(#c9ccd3, #4a4e58);
  border-radius: 6px;
  background-color: light-dark(#ffffff, #141519);
  color: light-dark(#1b1d22, #e6e8ec);
}
textarea { height: 80px; resize: both; overflow-wrap: break-word; }
text:read-write { overflow-wrap: break-word; }
input:focus, textarea:focus { border-color: light-dark(#2f6fed, #6f9fff); outline: 1px solid light-dark(#2f6fed, #6f9fff); }
/* After :focus: the ring is around the red border. */
input:invalid, textarea:invalid, dropdown:invalid { border-color: light-dark(#d22f27, #ff7a70); }
input::placeholder, textarea::placeholder, text::placeholder, dropdown:placeholder-shown { color: light-dark(#6b7079, #9298a3); }
input:disabled, textarea:disabled { opacity: 0.5; }
/* At least a 24px target, as a radio. */
checkbox, toggle { min-height: 24px; }
checkbox:disabled, toggle:disabled { opacity: 0.5; }
checkbox:focus-visible, toggle:focus-visible { outline: 2px solid light-dark(#2f6fed, #6f9fff); outline-offset: 2px; border-radius: 4px; }
dropdown {
  padding: 6px 28px 6px 10px;
  border: 1px solid light-dark(#c9ccd3, #4a4e58);
  border-radius: 6px;
  background-color: light-dark(#ffffff, #141519);
  color: light-dark(#1b1d22, #e6e8ec);
}
dropdown:hover { border-color: light-dark(#aeb2bb, #666b77); }
dropdown:focus-visible { outline: 2px solid light-dark(#2f6fed, #6f9fff); outline-offset: 2px; }
dropdown:disabled { opacity: 0.5; }
/* The open popup (dropdown.odin); Gler places it, keep it fixed. Above
   dialogs, so a dropdown in a dialog opens over it. */
dropdown .options {
  position: fixed;
  z-index: 3000;
  max-height: 280px;
  overflow: auto;
  padding: 4px;
  border: 1px solid light-dark(#c9ccd3, #4a4e58);
  border-radius: 8px;
  background-color: light-dark(#ffffff, #26282e);
  color: light-dark(#1b1d22, #e6e8ec);
  box-shadow: 0 6px 16px light-dark(rgba(0, 0, 0, 0.15), rgba(0, 0, 0, 0.5));
}
option { padding: 6px 10px; border-radius: 4px; }
option:disabled { opacity: 0.5; }
option.highlight { background-color: light-dark(#e9ebef, #373b44); }
option.selected { font-weight: 600; }
/* Dialogs (dialog.odin): hidden until opened; Gler centers an open one in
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
  border: 1px solid light-dark(#c9ccd3, #4a4e58);
  border-radius: 10px;
  background-color: light-dark(#ffffff, #26282e);
  color: light-dark(#1b1d22, #e6e8ec);
  box-shadow: 0 12px 32px light-dark(rgba(0, 0, 0, 0.25), rgba(0, 0, 0, 0.6));
}
/* Popovers and menus (popover.odin): hidden until opened; Gler places an
   open one against its anchor or point, keep it fixed. Above dialogs, as a
   dropdown's popup. */
popover, menu { display: none; }
popover:open, menu:open {
  display: flex;
  position: fixed;
  z-index: 3000;
  overflow: auto;
  border: 1px solid light-dark(#c9ccd3, #4a4e58);
  border-radius: 8px;
  background-color: light-dark(#ffffff, #26282e);
  color: light-dark(#1b1d22, #e6e8ec);
  box-shadow: 0 6px 16px light-dark(rgba(0, 0, 0, 0.15), rgba(0, 0, 0, 0.5));
}
popover:open { padding: 12px; gap: 8px; }
menu:open { min-width: 160px; padding: 4px; }
/* The end padding holds a submenu's arrow (the right one, the left in
   right-to-left text). */
menu-item { padding: 6px 24px; border-radius: 4px; }
menu-item:focus, menu-item:open { background-color: light-dark(#e9ebef, #373b44); }
menu-item:disabled { opacity: 0.5; background-color: transparent; }
separator { flex-shrink: 0; min-width: 1px; min-height: 1px; background-color: light-dark(#e2e4e9, #3c4049); }
menu separator { margin: 4px 0; }
/* Tooltips (tooltip.odin): Gler places them under their node; keep them
   fixed, above everything. */
tooltip {
  position: fixed;
  z-index: 4000;
  max-width: 280px;
  padding: 4px 8px;
  border-radius: 4px;
  background-color: light-dark(#1b1d22, #e6e8ec);
  color: light-dark(#ffffff, #1b1d22);
  font-size: 12px;
  font-weight: 400;
  box-shadow: 0 2px 6px rgba(0, 0, 0, 0.2);
}
/* Virtual lists (list.odin): a scroll container whose rows Gler places. */
list { overflow: auto; }
.list-row { align-items: center; }
/* Links (runs.odin): spans that report an action, a tab stop each. */
link { color: light-dark(#2f6fed, #6f9fff); text-decoration: underline; cursor: pointer; }
link:disabled { opacity: 0.5; cursor: default; }
link:focus-visible { outline: 2px solid light-dark(#2f6fed, #6f9fff); outline-offset: 1px; border-radius: 2px; }
/* Sliders (slider.odin): 24px tall with the thumb, a comfortable target. */
slider { width: 160px; padding: 4px 0; }
slider:disabled { opacity: 0.5; }
slider:focus-visible { outline: 2px solid light-dark(#2f6fed, #6f9fff); outline-offset: 2px; border-radius: 4px; }
/* Radio groups and tabs (choice.odin). A radio is at least a 24px target. */
radio-group { gap: 6px; }
radio { min-height: 24px; }
radio:disabled { opacity: 0.5; }
radio:focus-visible { outline: 2px solid light-dark(#2f6fed, #6f9fff); outline-offset: 2px; border-radius: 4px; }
tab-list { flex-shrink: 0; gap: 2px; border-bottom-width: 1px; border-style: solid; border-color: light-dark(#c9ccd3, #4a4e58); }
tab {
  padding: 8px 14px;
  border-bottom-width: 2px;
  border-style: solid;
  border-color: transparent;
  border-radius: 6px 6px 0 0;
}
tab:hover { background-color: rgba(128, 128, 128, 0.12); }
tab:checked { border-color: light-dark(#2f6fed, #6f9fff); font-weight: 600; }
tab:focus-visible { outline: 2px solid light-dark(#2f6fed, #6f9fff); outline-offset: 2px; }
tab-panel { display: none; flex-grow: 1; padding-top: 12px; }
tab-panel:checked { display: flex; }
}
/* The window's title bar (titlebar.odin): on the app's own background, in
   its text color, so it matches any theme without app CSS. Outside the
   layer, so app rules for 'button' and the like (in no layer) compete with
   these by specificity: the ids below outrank them. */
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
@media (display-mode: fullscreen) { #titlebar { display: none; } }
/* What a held finger on text offers (touch_hold.odin): in a row, as large as a
   finger needs. (A right press on a field: a menu as others are.) */
#window-edit.touch { flex-direction: row; min-width: 0; }
#window-edit.touch menu-item { padding: 10px 14px; }
`

Style_Error :: struct {
	sheet:     string,
	line, col: i32,
	message:   string,
}

@(private)
Sheet :: struct {
	name:   string,
	parsed: css.Stylesheet,
	rules:  []Compiled_Rule,
	keyframes: []Compiled_Keyframes, // animation.odin
	errors: []Style_Error,
	layer_rank: []u8, // each of its layers' rank among all sheets' (layer_order, cascade_layer.odin)
}

@(private)
Compiled_Rule :: struct {
	selectors: []css.Selector,
	decls:     []Compiled_Decl,
	elements:  css.Pseudo_Elements, // its selectors' pseudo-elements (.None: the node itself)
	media:     []^css.Condition,    // the @media blocks around it
	active:    bool,                // they all match now (media_sync)
	containers: []^css.Condition,   // the @container blocks around it: each node tests them (container_rule_holds)
	layer:     i32,                 // its cascade layer, an index into its sheet's `parsed.layers`; -1: none
}

@(private)
Compiled_Decl :: struct {
	decl:    ^css.Declaration,
	values:  []Prop_Value, // empty when custom or has_var
	dark:    []Prop_Value, // the same for a dark element, when the value has light-dark() (color_scheme.odin)
	custom:  bool,         // `--name: ...`
	has_var: bool,         // value contains var(): a property is parsed per node after substitution, a custom property is substituted on its element
}

// The element kinds a type selector names, for error messages.
@(private)
kind_list :: proc() -> string {
	return strings.concatenate({strings.join(slice.enumerated_array(&KIND_NAMES), ", ", context.temp_allocator), ", h1 to h6"}, context.temp_allocator)
}

// The level `h1` to `h6` name, type selectors for the texts that are headings
// (gler.heading, set_role); 0: another name.
@(private)
heading_type :: proc(name: string) -> u8 {
	return name[1] - '0' if len(name) == 2 && name[0] == 'h' && name[1] >= '1' && name[1] <= '6' else 0
}

// The heading level of node `i` as `h1` to `h6` count it: 0 when it is no
// heading text, 6 for the deeper ones.
@(private)
heading_level :: proc(ui: ^UI, i: u32) -> u8 {
	props := node_ext(ui, i).a11y
	if ui.nodes[i].kind != .Text || props.role != .Heading do return 0
	return min(props.level, 6) if props.level > 0 else 2
}

// The first compound whose type selector names no element kind.
@(private)
unknown_kind :: proc(sel: css.Selector) -> (css.Compound, bool) {
	for c in sel.compounds {
		for fn in c.fns do for a in fn.args do if bad, found := unknown_kind(a); found do return bad, true
		if c.type_name == "" do continue
		known := heading_type(c.type_name) != 0
		for k in KIND_NAMES do if k == c.type_name do known = true
		if !known do return c, true
	}
	return {}, false
}

// Nodes matching a CSS selector list (states too: `.toast:is(:hover,
// :focus-within)`), in document order (`limit` > 0 stops
// after that many). Returns an error message for an invalid selector. Like
// `children`, the result is a view for immediate use: it is allocated with
// `allocator`, the temp allocator by default.
@(require_results)
find_all :: proc(ui: ^UI, selector: string, limit := 0, allocator := context.temp_allocator) -> ([]Node, string) {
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
			return nil, fmt.aprintf("bad selector '%s': unknown element kind '%s' (kinds: %s)", selector, c.type_name, kind_list(), allocator = allocator)
		}
		if sel.pseudo_element != .None do return nil, fmt.aprintf("bad selector '%s': pseudo-elements are not nodes", selector, allocator = allocator)
	}
	out := make([dynamic]Node, allocator)
	walk :: proc(ui: ^UI, i: u32, sels: []css.Selector, limit: int, out: ^[dynamic]Node) {
		if limit > 0 && len(out) >= limit do return
		for &sel in sels {
			if match_selector(ui, i, sel.compounds, false) {
				append(out, handle(ui, i))
				break
			}
		}
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do if !is_generated(ui, c) do walk(ui, c, sels, limit, out)
	}
	matching_begin(ui)
	defer matching_end(ui)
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
	if path, ok := watch_path(ui, name, loc); ok do watch_sheet(ui, name, path, source)
	return errs
}

@(private)
add_stylesheet_source :: proc(ui: ^UI, name, source: string) -> []Style_Error {
	parsed := css.parse(source, ui.allocator)
	alloc := mem.dynamic_arena_allocator(parsed.arena)
	sheet := Sheet{parsed = parsed}
	sheet.name = clone(name, alloc)

	errors := make([dynamic]Style_Error, alloc)
	// Fonts first: font-family values name them, in rules and in @supports
	// conditions alike (on the first add as on a reload).
	font_errors := make([dynamic]Style_Error, context.temp_allocator)
	for &ff in parsed.font_faces do if err := load_font_face(ui, &ff); err != "" {
		append(&font_errors, Style_Error{sheet.name, ff.line, ff.col, strings.clone(err, alloc)})
	}
	checked := make(map[^css.Condition]bool, context.temp_allocator) // @media / @container validated, @supports result
	for c in parsed.conditions do if c.kind == .Supports do c.holds = supports_eval(ui, c.root)
	// What a false @supports block holds is skipped whole: its syntax errors are not reported.
	error_loop: for e, k in parsed.errors {
		for c in parsed.conditions do if c.kind == .Supports && !c.holds && k >= c.errors[0] && k < c.errors[1] do continue error_loop
		append(&errors, Style_Error{sheet.name, e.line, e.col, e.message})
	}
	sheet.layer_rank = make([]u8, len(parsed.layers), alloc)
	append(&errors, ..font_errors[:])

	// Lists grow on the temp allocator; the sheet keeps them at their length.
	rules := make([dynamic]Compiled_Rule, context.temp_allocator)
	rule_loop: for &r in parsed.rules {
		media := make([dynamic]^css.Condition, context.temp_allocator)
		containers := make([dynamic]^css.Condition, context.temp_allocator)
		for c in r.conditions {
			switch c.kind {
			case .Media:
				if c not_in checked {
					checked[c] = true
					if err := media_validate(c.root); err != "" do append(&errors, Style_Error{sheet.name, c.line, c.col, fmt.aprintf("@media %s: %s", c.text, err, allocator = alloc)})
				}
				append(&media, c)
			case .Container:
				if c not_in checked {
					checked[c] = true
					if err := container_check(ui, c); err != "" do append(&errors, Style_Error{sheet.name, c.line, c.col, fmt.aprintf("@container %s: %s", c.text, err, allocator = alloc)})
				}
				append(&containers, c)
			case .Supports:
				if !c.holds do continue rule_loop
			}
		}
		sels := make([dynamic]css.Selector, context.temp_allocator)
		elements: css.Pseudo_Elements
		for sel in r.selectors {
			if c, bad := unknown_kind(sel); bad {
				msg := fmt.aprintf("unknown element kind '%s' (kinds: %s)", c.type_name, kind_list(), allocator = alloc)
				append(&errors, Style_Error{sheet.name, c.line, c.col, msg})
				continue
			}
			append(&sels, sel)
			elements += {sel.pseudo_element}
		}
		if len(sels) == 0 do continue

		decls := make([dynamic]Compiled_Decl, context.temp_allocator)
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
				schemed := has_light_dark(d.value)
				values: [2][dynamic]Prop_Value // light, dark
				failed := false
				for &v, dark in values[:2 if schemed else 1] {
					v = make([dynamic]Prop_Value, context.temp_allocator)
					value, err := d.value, ""
					if schemed do value, err = choose_light_dark(d.value, dark == 1)
					if err == "" do err = parse_declaration(ui, d.name, value, &v)
					if err != "" {
						append(&errors, Style_Error{sheet.name, d.line, d.col, strings.clone(err, alloc)})
						failed = true
						break
					}
				}
				if failed do continue
				cd.values = clone_values(values[0][:], alloc)
				if schemed do cd.dark = clone_values(values[1][:], alloc)
			}
			append(&decls, cd)
		}
		append(&rules, Compiled_Rule{
			selectors = slice.clone(sels[:], alloc), decls = slice.clone(decls[:], alloc), elements = elements,
			media = slice.clone(media[:], alloc), active = len(media) == 0,
			containers = slice.clone(containers[:], alloc), layer = r.layer,
		})
	}
	// An @media block may hold no rule but name a layer, which it orders
	// while it holds (layer_order).
	layer_loop: for u in parsed.layer_uses {
		for c in u.conditions do if c.kind == .Supports && !c.holds do continue layer_loop
		for c in u.conditions do if c.kind == .Media && c not_in checked {
			checked[c] = true
			if err := media_validate(c.root); err != "" do append(&errors, Style_Error{sheet.name, c.line, c.col, fmt.aprintf("@media %s: %s", c.text, err, allocator = alloc)})
		}
	}
	// Conditions no rule kept are still read after layouts (container_sync):
	// checked too, their errors unreported, as nothing they hold applies.
	for c in parsed.conditions do if c.kind == .Container && c not_in checked do container_check(ui, c)
	sheet.rules = slice.clone(rules[:], alloc)
	sheet.keyframes = compile_keyframes(ui, &sheet, &errors, alloc)
	sheet.errors = errors[:]
	css.release_tokens(&sheet.parsed) // compiled: only custom properties and var() values keep theirs

	if !ui.config.quiet {
		for e in sheet.errors do fmt.eprintfln("gler: %s:%d:%d: %s", e.sheet, e.line, e.col, e.message)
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
	index_sheets(ui)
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
			index_sheets(ui)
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
	if e := ui.style_index.layer_error; e.message != "" do append(&out, e)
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
match_compound :: proc(ui: ^UI, i: u32, c: ^css.Compound, note: bool) -> bool {
	kind := ui.nodes[i].kind
	flags := ui.nodes[i].flags
	if c.type_name != "" && KIND_NAMES[kind] != c.type_name {
		h := heading_type(c.type_name)
		if h == 0 || heading_level(ui, i) != h do return false
	}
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
		case .Focus_Within:
			f := live(ui, ui.focused)
			ok = f != 0 && is_ancestor_or_self(ui, i, f)
		case .Disabled:          ok = shows_disabled(ui, i)
		case .Enabled:           ok = is_operable(ui, i) && .Disabled not_in flags
		case .Placeholder_Shown: ok = node_ext(ui, i).placeholder != "" && is_blank(ui, i) || dropdown_hint(ui, i) != ""
		case .Checked:           ok = .Checked in flags
		case .Indeterminate:     ok = .Indeterminate in flags
		case .First_Child, .Last_Child, .Only_Child, .First_Of_Type, .Last_Of_Type, .Only_Of_Type:
			if note do note_siblings_read(ui, i, positions = true)
			#partial switch p {
			case .First_Child:   ok = sibling(ui, i, false) == 0
			case .Last_Child:    ok = sibling(ui, i, true) == 0
			case .Only_Child:    ok = sibling(ui, i, false) == 0 && sibling(ui, i, true) == 0
			case .First_Of_Type: ok = child_position(ui, i, false, of_type = true) == 1
			case .Last_Of_Type:  ok = child_position(ui, i, true, of_type = true) == 1
			case .Only_Of_Type:  ok = child_position(ui, i, false, of_type = true) == 1 && child_position(ui, i, true, of_type = true) == 1
			}
		case .Empty:             ok = first_element_child(ui, i) == 0 && (ui.nodes[i].text == "" || is_field(kind) || kind == .Image)
		case .Root:              ok = kind == .Root
		case .Open:              ok = .Open in flags || live(ui, ui.open_dropdown) == i || (kind == .Menu_Item && submenu_open(ui, i))
		case .Read_Write:        ok = is_editor(ui, i) && .Disabled not_in flags && is_editable(ui, i)
		case .Invalid:           ok = node_ext(ui, i).a11y.invalid
		case .Read_Only:         ok = !(is_editor(ui, i) && .Disabled not_in flags && is_editable(ui, i))
		}
		if !ok do return false
	}
	for &fn in c.fns {
		ok: bool
		switch fn.kind {
		case .Not:       ok = !any_selector(ui, i, fn.args, note)
		case .Is, .Where: ok = any_selector(ui, i, fn.args, note)
		case .Has:       ok = has_matches(ui, i, fn.args, note)
		case .Nth_Child, .Nth_Last_Child, .Nth_Of_Type, .Nth_Last_Of_Type:
			from_end := fn.kind == .Nth_Last_Child || fn.kind == .Nth_Last_Of_Type
			n: i32
			if len(fn.args) > 0 {
				if n = position_among(ui, i, from_end, fn.args, note); n == 0 do return false
			} else {
				n = child_position(ui, i, from_end, of_type = fn.kind == .Nth_Of_Type || fn.kind == .Nth_Last_Of_Type)
			}
			if note do note_siblings_read(ui, i, positions = true, states = len(fn.args) > 0)
			// n = a*k + b for some k >= 0.
			ok = n == fn.b if fn.a == 0 else (n - fn.b) % fn.a == 0 && (n - fn.b) / fn.a >= 0
		}
		if !ok do return false
	}
	return true
}

// Notes on node `i`'s parent that a selector read where `i` stands among its
// siblings (`positions`) or their classes and states (`states`), so that
// adding or removing a child, or a sibling's change, restyles its children
// (`restyle_children`, `restyle_by` in node.odin). The notes hold until the
// parent's subtree is styled again (`style_subtree`), which notes anew.
@(private)
note_siblings_read :: #force_inline proc(ui: ^UI, i: u32, positions := false, states := false) {
	p := ui.nodes[i].parent
	if p == 0 do return
	if positions do ui.nodes[p].marks += {.Child_Positions}
	if states do ui.nodes[p].marks += {.Child_Siblings}
}

// Where children stand among their siblings (generated boxes left out),
// 1-based from the start and from the end, then the same among those of
// their kind, numbered a parent's children at a time and kept while the
// tree's links stay (`tree_gen`): :nth-child over a long list counts each
// child once, not its earlier siblings again for each.
@(private)
Child_Positions :: struct {
	gen: u64,
	at:  map[u32][4]i32,
}

@(private)
child_position :: proc(ui: ^UI, i: u32, from_end: bool, of_type := false) -> i32 {
	if ui.nodes[i].parent == 0 do return 1 // the root has no siblings
	m := &ui.positions
	if m.at.allocator.procedure == nil do m.at = make(map[u32][4]i32, ui.allocator)
	if m.gen != ui.tree_gen {
		clear(&m.at)
		m.gen = ui.tree_gen
	}
	which := int(from_end) + 2 * int(of_type)
	if p, ok := m.at[i]; ok do return p[which]
	count, k: i32
	kinds, seen: [Kind]i32
	first := ui.nodes[ui.nodes[i].parent].first_child
	for c := first; c != 0; c = ui.nodes[c].next_sibling do if !is_generated(ui, c) {
		count += 1
		kinds[ui.nodes[c].kind] += 1
	}
	for c := first; c != 0; c = ui.nodes[c].next_sibling {
		if is_generated(ui, c) do continue
		k += 1
		kind := ui.nodes[c].kind
		seen[kind] += 1
		m.at[c] = {k, count - k + 1, seen[kind], kinds[kind] - seen[kind] + 1}
	}
	return m.at[i][which]
}

// What matching found, kept while nothing selectors read can change: during
// one style pass or one `find_all` (`matching_begin`, `matching_end`).
@(private)
Match_Memo :: struct {
	on:  bool,
	nth: map[Match_Key][2]i32, // where the siblings matching S stand among them, from the start and from the end
	has: map[Match_Key]bool,   // whether a :has() holds: `.list:has(.x) .row` asks it for every row
	computed: int,             // styles computed
	shared:   []Shared_Style,  // the last kinds of them (shared_style)
	oldest:   int,             // in `shared`: the next to go
	took:     ^Shared_Style,   // the one the last cascade took or made, for `style_set`
}

// A computed style and all it was computed from: the rows of a list match
// the same rules under parents styled the same, and take it as it is.
@(private)
Shared_Style :: struct {
	hash:          u64, // of its declarations and a part of the rest
	kind:          Kind,
	inherits:      bool, // some non-inherited property is `inherit`
	count:         int,
	decls:         [SHARED_DECLS_MAX]^Compiled_Decl, // `count`, in cascade order
	parent, style: Style,
	block:         ^Shared_Block, // what a node that took it holds (style_set), kept by a reference
}

@(private)
SHARED_DECLS_MAX :: 48
@(private)
SHARED_STYLES :: 16
// Styles a pass computes before it keeps any: a hover restyles a few nodes.
@(private)
SHARED_FROM :: 8

// The entry for the style `matches` give a node of `kind` under a parent
// styled `parent`: its style is there when `found`, else for the caller to
// put. Nil when it depends on more (var(), container units) or is not kept.
@(private)
shared_style :: proc(ui: ^UI, matches: []Match, kind: Kind, parent: ^Style) -> (e: ^Shared_Style, found: bool) {
	m := &ui.memo
	m.computed += 1
	if !m.on || m.computed <= SHARED_FROM || parent == nil || ui.container_queries.units do return
	if m.shared == nil do m.shared = make([]Shared_Style, SHARED_STYLES, ui.allocator)
	decls: [SHARED_DECLS_MAX]^Compiled_Decl = ---
	count := 0
	// Rows that alternate do it by these colors.
	h := (u64(transmute(u32)parent.color) << 32 | u64(transmute(u32)parent.background)) ~ u64(kind)
	for &x in matches {
		if x.decl.custom do continue
		if x.decl.has_var || count == len(decls) do return
		decls[count] = x.decl
		count += 1
		h = (h ~ u64(uintptr(x.decl))) * 0x9E3779B97F4A7C15
	}
	size := count * size_of(^Compiled_Decl)
	for &x in m.shared do if x.hash == h && x.kind == kind && x.count == count && mem.compare_ptrs(&x.decls, &decls, size) == 0 && equal_styles(&x.parent, parent) do return &x, true
	e = &m.shared[m.oldest]
	m.oldest = (m.oldest + 1) % SHARED_STYLES
	if e.block != nil do style_unref(ui, e.block)
	e.hash, e.kind, e.count, e.parent, e.block = h, kind, count, parent^, nil
	mem.copy(&e.decls, &decls, size)
	return e, false
}

@(private)
Match_Key :: struct {
	node: u32,
	args: rawptr, // the function's selectors
}

@(private)
matching_begin :: proc(ui: ^UI) {
	ui.memo = {
		on  = true,
		nth = make(map[Match_Key][2]i32, ui.allocator),
		has = make(map[Match_Key]bool, ui.allocator),
	}
}

@(private)
matching_end :: proc(ui: ^UI) {
	delete(ui.memo.nth)
	delete(ui.memo.has)
	for e in ui.memo.shared do if e.block != nil do style_unref(ui, e.block)
	delete(ui.memo.shared, ui.allocator)
	ui.memo = {}
}

// Where node `i` stands among its siblings that match `sels`, 0 when it does
// not match itself (:nth-child(... of S)).
@(private)
position_among :: proc(ui: ^UI, i: u32, from_end: bool, sels: []css.Selector, note: bool) -> i32 {
	m := &ui.memo
	key := Match_Key{i, raw_data(sels)}
	p, known := m.nth[key]
	if !known {
		if !any_selector(ui, i, sels, note) do return 0
		if ui.nodes[i].parent == 0 do return 1
		all := make([dynamic]u32, context.temp_allocator)
		for c := first_element_child(ui, ui.nodes[i].parent); c != 0; c = sibling(ui, c, true) {
			if c != i && !any_selector(ui, c, sels, note) do continue
			append(&all, c)
			if c == i do p[0] = i32(len(all))
		}
		p[1] = i32(len(all)) + 1 - p[0]
		if m.on do for c, k in all do m.nth[{c, key.args}] = {i32(k) + 1, i32(len(all) - k)}
	}
	return p[1] if from_end else p[0]
}

@(private)
has_matches :: proc(ui: ^UI, i: u32, sels: []css.Selector, note: bool) -> bool {
	if !ui.memo.on do return has_relative(ui, i, sels, note)
	key := Match_Key{i, raw_data(sels)}
	if ok, known := ui.memo.has[key]; known do return ok
	ok := has_relative(ui, i, sels, note)
	ui.memo.has[key] = ok
	return ok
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

@(private)
any_selector :: proc(ui: ^UI, i: u32, sels: []css.Selector, note: bool) -> bool {
	for &s in sels do if match_selector(ui, i, s.compounds, note) do return true
	return false
}

// :has(): some node the relative selectors reach from `anchor` matches.
@(private)
has_relative :: proc(ui: ^UI, anchor: u32, sels: []css.Selector, note: bool) -> bool {
	in_subtree :: proc(ui: ^UI, first: u32, sel: ^css.Selector, anchor: u32, note: bool) -> bool {
		for c := first; c != 0; c = ui.nodes[c].next_sibling {
			if is_generated(ui, c) do continue
			if match_selector(ui, c, sel.compounds, note, anchor) || in_subtree(ui, ui.nodes[c].first_child, sel, anchor, note) do return true
		}
		return false
	}
	for &sel in sels {
		comb := sel.compounds[0].combinator
		if len(sel.compounds) == 1 && comb != .Descendant {
			// One compound: the node relates to the anchor itself (`> X`: a
			// child, `+ X`: the next sibling, `~ X`: a later sibling).
			if comb == .Child {
				for c := ui.nodes[anchor].first_child; c != 0; c = ui.nodes[c].next_sibling {
					if !is_generated(ui, c) && match_compound(ui, c, &sel.compounds[0], note) do return true
				}
			} else {
				for s := sibling(ui, anchor, true); s != 0; s = sibling(ui, s, true) {
					if match_compound(ui, s, &sel.compounds[0], note) do return true
					if comb == .Next_Sibling do break
				}
			}
			continue
		}
		#partial switch comb {
		case .Child, .Descendant:
			if in_subtree(ui, ui.nodes[anchor].first_child, &sel, anchor, note) do return true
		case:
			// `+` / `~`: later siblings and what is inside them.
			for s := sibling(ui, anchor, true); s != 0; s = sibling(ui, s, true) {
				if match_selector(ui, s, sel.compounds, note, anchor) || in_subtree(ui, ui.nodes[s].first_child, &sel, anchor, note) do return true
			}
		}
	}
	return false
}

// Whether node `i` matches the compounds (right to left). With an
// `anchor` (a :has() relative selector), the first compound must also
// relate to it by its combinator. `note`: the cascade is matching, and what
// the selector read of siblings is noted on their parent
// (`note_siblings_read`); `find_all` only asks and leaves the tree as it is.
@(private)
match_selector :: proc(ui: ^UI, i: u32, compounds: []css.Compound, note: bool, anchor: u32 = 0) -> bool {
	return match_compounds(ui, i, compounds, note, anchor) == .Matches
}

// How a selector fails on a node, so the loops around it stop trying nodes
// that fail alike: `.z a a a a` would try every choice of ancestors for the
// `a`s when there is no `.z`.
@(private)
Match_Result :: enum u8 {
	Matches,
	Fails_Here,
	Fails_Siblings, // on the node's earlier siblings too
	Fails_Above,    // on those and on its ancestors too
}

@(private)
match_compounds :: proc(ui: ^UI, i: u32, compounds: []css.Compound, note: bool, anchor: u32) -> Match_Result {
	last := len(compounds) - 1
	if !match_compound(ui, i, &compounds[last], note) do return .Fails_Here
	if last == 0 do return .Matches if anchor == 0 || relates(ui, i, anchor, compounds[0].combinator) else .Fails_Here
	rest := compounds[:last]
	switch compounds[last].combinator {
	case .Child:
		p := ui.nodes[i].parent
		if p == 0 do return .Fails_Above
		r := match_compounds(ui, p, rest, note, anchor)
		return .Fails_Siblings if r == .Fails_Here else r // (siblings have the same parent)
	case .Descendant:
		for p := ui.nodes[i].parent; p != 0; p = ui.nodes[p].parent {
			if r := match_compounds(ui, p, rest, note, anchor); r == .Matches || r == .Fails_Above do return r
		}
		return .Fails_Above
	case .Next_Sibling:
		if note do note_siblings_read(ui, i, positions = true, states = true)
		s := sibling(ui, i, false)
		return match_compounds(ui, s, rest, note, anchor) if s != 0 else .Fails_Siblings
	case .Subsequent_Sibling:
		if note do note_siblings_read(ui, i, positions = true, states = true)
		for s := sibling(ui, i, false); s != 0; s = sibling(ui, s, false) {
			if r := match_compounds(ui, s, rest, note, anchor); r != .Fails_Here do return r
		}
		return .Fails_Siblings
	case .None:
		return .Matches
	}
	return .Fails_Here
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
	key:      u64, // important | layer (layer_key) | specificity | order of appearance; ascending = increasing priority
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
	Unset,    // declared `initial` (or `inherit`ing nothing): not set, what a var() fallback is for
}

@(private)
Var_Entry :: struct {
	name:   string,
	value:  []css.Token,
	state:  Var_State,
	cyclic: bool,   // part of a var() cycle
	match:  ^Match, // the declaration (errors)
}

// The custom properties of one element (`node`; 0 for none above the
// root): its own declarations, resolved against the inherited ones
// (`parent`), which are already final.
@(private)
Var_Env :: struct {
	node:   u32,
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
			case .Unset:    return nil, .Missing // and not the inherited one
			case .Pending:
				resolve_var(ui, e, k)
				#partial switch e.vars[k].state {
				case .Resolved: return e.vars[k].value, .Found
				case .Unset:    return nil, .Missing
				}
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
	buf := make([dynamic]css.Token, context.temp_allocator)
	err := substitute_vars(ui, env, env.vars[k].value, 0, &buf)
	pop(&env.stack)
	v := &env.vars[k]
	if err == "" && v.cyclic do err = fmt.tprintf("'%s' depends on itself through var()", v.name)
	if err != "" {
		v.state = .Invalid
		report_var_error(ui, v.match^, err)
		return
	}
	v.value = buf[:]
	v.state = .Resolved
	var_wide_keyword(ui, env.parent, v)
}

// A custom property whose value (substituted) is just a CSS-wide keyword
// takes what the keyword means; `parent_env` holds the inherited ones.
@(private)
var_wide_keyword :: proc(ui: ^UI, parent_env: ^Var_Env, v: ^Var_Entry) {
	keyword, wide := css_wide_keyword(v.value)
	if !wide do return
	v.value, v.state = nil, .Unset // `initial`: not set, so var(--x, fallback) takes the fallback
	if keyword == "initial" do return
	// `inherit`, `unset`: custom properties inherit, the parent's value.
	if inherited, status := var_lookup(ui, parent_env, v.name); status == .Found {
		v.value, v.state = inherited, .Resolved
	} else if status == .Invalid {
		v.state = .Invalid
	}
}

// One cascade's matches: a buffer kept for the next one (nothing refers to
// them once it is done), so a pass over the tree does not pile them up.
@(private)
matches_buffer :: proc(ui: ^UI) -> ^[dynamic]Match {
	m := &ui.style_index.matches
	clear(m)
	return m
}

// The declarations that apply to node `i` (or to its pseudo-element
// `element`), in cascade order. Only the selectors whose rightmost compound
// the node can match are tested (`Style_Index`); a rule several of whose
// selectors match counts once, with the most specific (the first of
// those). `vars` holds the custom properties `i`'s parent passes down
// (`i`'s own for a pseudo-element): @container style() queries read them.
@(private)
collect_matches :: proc(ui: ^UI, i: u32, out: ^[dynamic]Match, vars: ^Var_Env, element := css.Pseudo_Element.None) {
	ri := &ui.style_index.rules[element]
	hits := &ui.style_index.hits
	clear(hits)
	pseudo := element != .None
	test :: proc(ui: ^UI, i: u32, bucket: []Indexed_Selector, hits: ^[dynamic]^Indexed_Selector, pseudo: bool, vars: ^Var_Env) {
		for &e in bucket do if e.rule.active && highlight_named(ui, e.sel) && match_selector(ui, i, e.sel.compounds, true) && (len(e.rule.containers) == 0 || container_rule_holds(ui, i, e.rule, pseudo, vars)) do append(hits, &e)
	}
	if id := ui.nodes[i].id; id != "" {
		if bucket, ok := ri.ids[id]; ok do test(ui, i, bucket[:], hits, pseudo, vars)
	}
	classes := ui.nodes[i].classes
	class_loop: for c, k in classes {
		for d in classes[:k] do if d == c do continue class_loop
		if bucket, ok := ri.classes[c]; ok do test(ui, i, bucket[:], hits, pseudo, vars)
	}
	test(ui, i, ri.kinds[ui.nodes[i].kind][:], hits, pseudo, vars)
	test(ui, i, ri.any[:], hits, pseudo, vars)
	if len(hits) == 0 do return
	sort_by(hits[:], proc(a, b: ^Indexed_Selector) -> bool { return a.seq < b.seq })
	for k := 0; k < len(hits); {
		best := hits[k]
		k += 1
		for k < len(hits) && hits[k].rule == best.rule {
			if hits[k].sel.specificity > best.sel.specificity do best = hits[k]
			k += 1
		}
		sheet := &ui.sheets[best.sheet]
		// The hits come in document order: a declaration's position among
		// them is its order of appearance.
		for &d in best.rule.decls {
			key := u64(d.decl.important) << 63 | layer_key(sheet, best.rule, d.decl.important) | u64(best.sel.specificity & 0xFFFFFF) << 32 | u64(len(out))
			append(out, Match{key = key, decl = &d, sheet = sheet, selector = best.sel})
		}
	}
	sort_by(out[:], proc(a, b: Match) -> bool { return a.key < b.key })
}

// Computes the styles of node `i`'s pseudo-elements (those it can show and
// some rule matches), inheriting from its style; `env` holds its variables.
@(private)
pseudo_styles :: proc(ui: ^UI, i: u32, env: ^Var_Env) {
	n := &ui.nodes[i]
	can: css.Pseudo_Elements
	if is_editor(ui, i) do can += {.Placeholder}
	if is_field(n.kind) || paints_text(n.kind) do can += {.Selection}
	if n.kind == .Dialog do can += {.Backdrop}
	if generates_boxes(n.kind) || generates_runs(n.kind) do can += {.Before, .After}
	can &= ui.pseudo_elements
	had: css.Pseudo_Elements
	for &p, k in pseudo_entries(ui, i) {
		if p.set != {} do had += {pseudo_element_at(n.pseudo_els, k)}
		p.set = {}
	}
	// A field sized by its content is as wide as its placeholder's text.
	hint_sizes := n.style.field_sizing == .Content
	hint: Prop_Set
	defer if hint_sizes && (hint == {}) != (.Placeholder not_in had) do mark_layout(ui, i)
	inherits := false
	defer n.marks = n.marks + {.Pseudo_Inherits} if inherits else n.marks - {.Pseudo_Inherits}
	for e in can {
		matches := matches_buffer(ui)
		collect_matches(ui, i, matches, env, e)
		if len(matches) == 0 do continue // no rule styles it on this node
		pe_env: Var_Env
		set: Prop_Set
		st := cascade_matches(ui, i, matches[:], n.style, env, &pe_env, nil, e, &set, &inherits)
		if set == {} do continue
		p := pseudo_entry(ui, i, e, add = true)
		// An inline ::before or ::after that stays is laid out and painted
		// with its element (runs.odin): its style changes move them. (A
		// box of its own compares its style in gen_place; one that comes
		// or goes changes its element's runs there.)
		old := &p.style
		if (e == .Before || e == .After) && e in had && generates_runs(n.kind) && old.content != 0 && st.content != 0 {
			if !same_layout(ui, old, &st) {
				mark_layout(ui, i, {.Style})
			} else if !same_ink(ui, old, &st) {
				ink_moved(ui, i)
			}
		}
		if e == .Placeholder {
			hint = set
			if hint_sizes && !same_layout(ui, old, &st) do mark_layout(ui, i)
		}
		p.style = st
		p.set = set
	}
	highlight_looks(ui, i, env)
}

// Node `i`'s style for pseudo-element `e` and the properties rules declared
// for it; nil when no rule styles it.
@(private)
pseudo_style :: proc(ui: ^UI, i: u32, e: css.Pseudo_Element) -> (^Style, Prop_Set) {
	p := pseudo_entry(ui, i, e)
	if p == nil || p.set == {} do return nil, {}
	return &p.style, p.set
}

// A pseudo-element's style and the properties rules declared for it ({}:
// none does now; the style stays from when one did).
@(private)
Pseudo_Style :: struct {
	set:   Prop_Set,
	style: Style,
}

// The pseudo-element styles node `i` holds, one per element in
// `Node_Data.pseudo_els`, in element order: only the pseudo-elements some
// rule styled on it.
@(private)
pseudo_entries :: #force_inline proc(ui: ^UI, i: u32) -> []Pseudo_Style {
	return ui.nodes[i].pseudo[:card(ui.nodes[i].pseudo_els)]
}

// The element of entry `k` of `els`.
@(private)
pseudo_element_at :: proc(els: css.Pseudo_Elements, k: int) -> css.Pseudo_Element {
	k := k
	for e in els {
		if k == 0 do return e
		k -= 1
	}
	unreachable()
}

// Node `i`'s entry for pseudo-element `e`: nil when it has none, unless
// `add` (then a new one, its style zero, is made).
@(private)
pseudo_entry :: proc(ui: ^UI, i: u32, e: css.Pseudo_Element, add := false) -> ^Pseudo_Style {
	n := &ui.nodes[i]
	at := 0
	for x in n.pseudo_els do if x < e do at += 1
	if e in n.pseudo_els do return &n.pseudo[at]
	if !add do return nil
	old := pseudo_entries(ui, i)
	entries := make([]Pseudo_Style, len(old) + 1, ui.allocator)
	copy(entries[:at], old[:at])
	copy(entries[at + 1:], old[at:])
	delete(old, ui.allocator)
	n.pseudo, n.pseudo_els = raw_data(entries), n.pseudo_els + {e}
	return &n.pseudo[at]
}

// Runs the cascade for node `i` (or its pseudo-element `element`) and
// computes its style. `env` receives the custom properties (chained to
// `parent_env`). When `track` is not nil it records the winning declaration
// of each property; `set` receives the properties declared; `inherits` is
// set when some non-inherited property is declared `inherit` (its value
// then follows the parent's).
@(private)
cascade_node :: proc(ui: ^UI, i: u32, parent_style: ^Style, parent_env, env: ^Var_Env, track: ^[Prop]Winner, element := css.Pseudo_Element.None, set: ^Prop_Set = nil, inherits: ^bool = nil) -> Style {
	matches := matches_buffer(ui)
	collect_matches(ui, i, matches, parent_env, element)
	return cascade_matches(ui, i, matches[:], parent_style, parent_env, env, track, element, set, inherits)
}

// Fills `env` with the custom properties `matches` declare on node `i`,
// chained to `parent_env`, their var() references substituted: one entry
// per name, the last declared (it wins the cascade; the others never show).
// The node's own (`set_var`; not its pseudo-elements', which inherit them)
// come after the normal declarations and before the important ones, as an
// inline style's.
@(private)
custom_properties :: proc(ui: ^UI, i: u32, matches: []Match, parent_env, env: ^Var_Env, element := css.Pseudo_Element.None) {
	env.node = i
	env.parent = parent_env
	env.vars = make([dynamic]Var_Entry, context.temp_allocator)
	env.stack = nil
	pending := false
	names: map[string]int // past VAR_SCAN_MAX entries: where each name's entry is
	put :: proc(ui: ^UI, env, parent_env: ^Var_Env, names: ^map[string]int, entry: Var_Entry) {
		entry := entry
		if entry.state == .Resolved do var_wide_keyword(ui, parent_env, &entry)
		at := -1
		if names^ != nil {
			at = names^[entry.name] or_else -1
		} else {
			for v, k in env.vars do if v.name == entry.name do at = k
		}
		if at >= 0 {
			env.vars[at] = entry
		} else {
			append(&env.vars, entry)
			if names^ != nil {
				names^[entry.name] = len(env.vars) - 1
			} else if len(env.vars) > VAR_SCAN_MAX {
				names^ = make(map[string]int, 2 * len(env.vars), context.temp_allocator)
				for v, k in env.vars do names^[v.name] = k
			}
		}
	}
	own := node_ext(ui, i).vars if element == .None else nil
	for &m in matches {
		if !m.decl.custom do continue
		if len(own) > 0 && m.decl.decl.important {
			for v in own do put(ui, env, parent_env, &names, Var_Entry{name = v.name, value = v.value, state = .Resolved})
			own = nil
		}
		put(ui, env, parent_env, &names, Var_Entry{name = m.decl.decl.name, value = m.decl.decl.value, state = .Pending if m.decl.has_var else .Resolved, match = &m})
		pending ||= m.decl.has_var
	}
	for v in own do put(ui, env, parent_env, &names, Var_Entry{name = v.name, value = v.value, state = .Resolved})
	// Custom properties are computed where they are declared; children
	// inherit the substituted tokens.
	if pending do for k in 0 ..< len(env.vars) do if env.vars[k].state == .Pending do resolve_var(ui, env, k)
}

// The most custom properties of one element found by scanning them; more
// are found through a map.
@(private)
VAR_SCAN_MAX :: 16

// `initial`, `inherit` or `unset` when `toks` is just that.
@(private)
css_wide_keyword :: proc(toks: []css.Token) -> (string, bool) {
	word := ""
	for t in toks {
		if t.kind == .Whitespace do continue
		if t.kind != .Ident || word != "" do return "", false
		word = t.text
	}
	switch word {
	case "initial", "inherit", "unset": return word, true
	}
	return "", false
}

// A hash of the custom properties node `i` declares itself, as `env` (its
// cascade's) resolved them; 0 when it declares none. Its children see
// different variables only when this changes (or an ancestor's does).
@(private)
custom_properties_hash :: proc(env: ^Var_Env) -> u64 {
	if len(env.vars) == 0 do return 0
	h: u64 = 0xcbf29ce484222325
	mix :: #force_inline proc(h: ^u64, v: u64) {
		h^ = (h^ ~ v) * 0x100000001b3
	}
	for v in env.vars {
		for b in transmute([]byte)v.name do mix(&h, u64(b))
		mix(&h, u64(v.state) | 0x100)
		if v.state == .Invalid do continue
		for t in v.value {
			mix(&h, u64(t.kind))
			mix(&h, transmute(u64)t.num)
			for b in transmute([]byte)t.text do mix(&h, u64(b))
			mix(&h, 0x1ff)
			for b in transmute([]byte)t.unit do mix(&h, u64(b))
		}
	}
	return h | 1
}

// `cascade_node` on the declarations `collect_matches` found.
@(private)
cascade_matches :: proc(ui: ^UI, i: u32, matches: []Match, parent_style: ^Style, parent_env, env: ^Var_Env, track: ^[Prop]Winner, element := css.Pseudo_Element.None, set: ^Prop_Set = nil, inherits: ^bool = nil) -> Style {
	ui.cascades += 1
	custom_properties(ui, i, matches, parent_env, env, element)
	defer var_parse_free_retired(ui)
	shared: ^Shared_Style
	if element == .None && track == nil {
		found: bool
		shared, found = shared_style(ui, matches, ui.nodes[i].kind, parent_style)
		ui.memo.took = shared
		if found {
			if inherits != nil do inherits^ = shared.inherits
			return shared.style
		}
	}
	// Container units find their containers from the parent up (from the
	// node itself for its pseudo-elements).
	cq_begin(ui, i if element != .None else ui.nodes[i].parent)

	// The winning value of each property, in the compiled sheets or the
	// var() parses (none of which change before compute_style returns).
	specified: [Prop]^Value
	props: Prop_Set // the ones that have one
	order: [Prop]u32 = --- // when each was declared: read where specified (logical properties)
	seq: u32
	built_in: [2]bool // the width and the height are the built-in stylesheet's
	dark := matches_dark(ui, matches, parent_style, env)
	for &m in matches {
		if m.decl.custom do continue
		values := m.decl.dark if dark && m.decl.dark != nil else m.decl.values
		if m.decl.has_var {
			buf := make([dynamic]css.Token, context.temp_allocator)
			err := substitute_vars(ui, env, m.decl.decl.value, 0, &buf)
			if err == "" {
				// The same tokens parse to the same values: parse each once.
				toks := buf[:]
				if has_light_dark(toks) do toks, err = choose_light_dark(toks, dark)
				cached, hash, found := var_parse_get(ui, m.decl, toks)
				if found {
					values = cached
				} else if err == "" {
					parsed := make([dynamic]Prop_Value, context.temp_allocator)
					err = parse_declaration(ui, m.decl.decl.name, toks, &parsed)
					if err == "" do values = var_parse_put(ui, hash, m.decl, toks, parsed[:])
				}
			}
			if err != "" {
				report_var_error(ui, m, err)
				continue
			}
		}
		for &pv in values {
			specified[pv.prop] = &pv.value
			prop_incl(&props, pv.prop)
			order[pv.prop] = seq
			seq += 1
			if pv.prop == .Width || pv.prop == .Height do built_in[0 if pv.prop == .Width else 1] = m.sheet.name == UA_SHEET_NAME
			if track != nil do track[pv.prop] = Winner{m.sheet.name, m.selector.text, m.decl.decl}
			if g, is_global := pv.value.(Global); is_global && g == .Inherit && inherits != nil && .Inherited not_in PROP_INFO[pv.prop].flags do inherits^ = true
		}
	}
	// `field-sizing: content` takes the place of a field's built-in size.
	if prop_has(props, .Field_Sizing) do if kw, is_kw := specified[.Field_Sizing].(Keyword); is_kw && Field_Sizing(kw) == .Content {
		for p, k in ([2]Prop{.Width, .Height}) do if built_in[k] {
			specified[p] = nil
			prop_excl(&props, p)
		}
	}
	if set != nil do set^ = props
	if element != .None do return compute_style(ui, ui.nodes[i].kind, &specified, &props, parent_style, &order)
	if i == ui.root do ui.units.root_font = initial_style(.Root).font_size // for its own font-size (compute_style then takes its computed one)
	style := compute_style(ui, ui.nodes[i].kind, &specified, &props, parent_style, &order)
	if shared != nil do shared.style, shared.inherits = style, inherits != nil && inherits^
	return style
}

@(private)
report_var_error :: proc(ui: ^UI, m: Match, err: string) {
	if m.decl in ui.var_reported do return
	ui.var_reported[m.decl] = {}
	d := m.decl.decl
	e := Style_Error{m.sheet.name, d.line, d.col, fmt.aprintf("%s: %s", d.name, err, allocator = ui.allocator)}
	append(&ui.var_errors, e)
	if !ui.config.quiet do fmt.eprintfln("gler: %s:%d:%d: %s", e.sheet, e.line, e.col, e.message)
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
	matching_begin(ui)
	defer matching_end(ui)
	root_env: Var_Env
	style_subtree(ui, ui.root, nil, &root_env)
	ui.has_marked = false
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
	// (Its own style is worked out in another frame: the recursion keeps
	// little stack per level.)
	env: Var_Env
	hidden := #force_no_inline style_one(ui, i, parent_style, parent_env, &env, above)
	n := &ui.nodes[i]
	for c := n.first_child; c != 0; c = ui.nodes[c].next_sibling {
		if is_generated(ui, c) do continue // styled from its element's pseudo-element (generated.odin)
		style_subtree(ui, c, n.style, &env, hidden)
	}
}

// Node `i`'s part of style_subtree: `env` gets the custom properties it
// passes down.
@(private = "file")
style_one :: proc(ui: ^UI, i: u32, parent_style: ^Style, parent_env, env: ^Var_Env, above: Hidden_Above) -> Hidden_Above {
	ui.nodes_styled += 1
	n := &ui.nodes[i]
	// Its children's cascades note Child_Positions and Child_Siblings again.
	n.marks -= {.Restyle, .Restyle_Below, .Restyle_Self, .Child_Positions, .Child_Siblings}
	inherits: bool
	base := cascade_node(ui, i, parent_style, parent_env, env, nil, inherits = &inherits)
	// A box the user resized reads its parent's display and direction too
	// (finish_style: along the main axis the size is its flex basis), so any
	// change of the parent's style reaches it, as an `inherit` does.
	n.marks = n.marks + {.Inherits} if inherits || n.resized != {} else n.marks - {.Inherits}
	n.vars_hash = custom_properties_hash(env)
	hidden := Hidden_Above{now = above.now || base.display == .None, was = above.was || n.style.display == .None}
	finish_style(ui, i, &base, parent_style, hidden)
	pseudo_styles(ui, i, env)
	return hidden
}

// While `color` transitions or animates, the colors that are currentcolor
// (borders, caret, outline, text decoration, current-colored text shadows)
// take the color it shows, not its target, unless they move themselves.
@(private)
current_colors_follow :: proc(ui: ^UI, i: u32, s: ^Style, parent: ^Style) {
	n := &ui.nodes[i]
	if n.transitions == 0 && n.animations == 0 do return
	moving :: proc(ui: ^UI, i: u32, p: Prop) -> bool {
		return prop_has(node_ext(ui, i).animated, p) || find_transition(ui, i, p) >= 0
	}
	if !moving(ui, i, .Color) do return
	for p, k in BORDER_COLOR_PROPS do if Current_Color(k) in s.current_colors && !moving(ui, i, p) do s.border_colors[k] = s.color
	if .Caret in s.current_colors && !moving(ui, i, .Caret_Color) do s.caret_color = s.color
	if .Outline in s.current_colors && !moving(ui, i, .Outline_Color) do s.outline_color = s.color
	if .Decoration in s.current_colors && !moving(ui, i, .Text_Decoration_Color) && s.decoration.color != s.color {
		s.decoration.color = s.color
		decorations_in_effect(ui, s, parent)
	}
	if s.text_shadows != 0 && !moving(ui, i, .Text_Shadow) {
		l := ui.pools.shadows.items[s.text_shadows]
		recolored := false
		for &sh in l.items[:l.count] do if sh.current && sh.color != s.color {
			sh.color = s.color
			recolored = true
		}
		if recolored do s.text_shadows = intern_shadows(ui, l)
	}
}

// Turns node `i`'s cascaded style `base` into the style it shows (running
// transitions and animations at the clock, the size the user resized it
// to), notes whether that moved layout or only ink, and stores it. While
// transitions or animations run on it, it keeps `base` in `ui.anim_base`,
// so a clock tick redoes only this step (`transition_tick`, `tick`).
@(private)
finish_style :: proc(ui: ^UI, i: u32, base: ^Style, parent_style: ^Style, hidden: Hidden_Above, tick := false) -> Style {
	style := base^
	// The style it replaces is one without them: they would transition from
	// their initial values at every restyle.
	if is_span(ui.nodes[i].kind) do span_style(&style)
	active, animated := animations_advance(ui, i, &style, hidden.now)
	transition_apply(ui, i, &style, hidden, animated, tick)
	animation_apply(ui, i, &style, parent_style, active, animated)
	current_colors_follow(ui, i, &style, parent_style)
	if ui.nodes[i].transitions > 0 || ui.nodes[i].animations > 0 {
		if ui.anim_base == nil do ui.anim_base = make(map[u32]Style, ui.allocator)
		if !tick do ui.anim_base[i] = base^
	} else if len(ui.anim_base) > 0 {
		delete_key(&ui.anim_base, i)
	}
	// A box the user resized keeps the size it was dragged to (CSS resize).
	for v, axis in ui.nodes[i].resized do if v > 0 {
		// A percentage padding is only known at layout: size the border box
		// itself then, so the box does not jump when the drag starts.
		if style.box_sizing == .Content_Box && (style.padding_pct != {} || (style.edge_calc[0] | style.edge_calc[1] | style.edge_calc[2] | style.edge_calc[3]) != 0) do style.box_sizing = .Border_Box
		l := Length{v - (edges_of(style.padding, style.border_width)[axis] if style.box_sizing == .Content_Box else 0), .Px}
		if axis == 0 do style.width = l
		else do style.height = l
		// Along a flex container's main axis the size is the item's basis
		// (a flex-basis would override the width) and it no longer grows.
		if parent_style != nil && parent_style.display != .Grid && main_axis(parent_style) == axis {
			style.flex_basis = l
			style.flex_grow = 0
		}
	}
	n := &ui.nodes[i]
	shown := (n.style.display == .None) != (style.display == .None) // or hidden
	if shown && .Styled in n.marks {
		if style.display != .None do leave_forget(ui, handle(ui, i))
		else if n.kind != .Dialog && !is_popover(n.kind) do leave_keep(ui, i, changes_fade_ms(ui, i)) // (those: as they close)
		n.bits -= {.Painted} // (shown again it is where no frame showed it)
	}
	if is_span(n.kind) {
		span_style(&style) // what does not apply to an inline box
		// A span shown or hidden adds its text to its paragraph's or takes
		// it away: a selection's offsets in that text no longer point
		// where they did (as when the text changes, set_text).
		if shown && .Styled in n.marks && n.parent != 0 {
			selection_text_changed(ui, n.parent)
			highlights_free(ui, n.parent)
			if live(ui, ui.selecting) == n.parent && ui.selected == {} && ui.nodes[n.parent].kind == .Text && !is_rich(ui, n.parent) do ui.selecting = {}
		}
	}
	if i == ui.root do ui.units.root_font = style.font_size // rem follows an animated root font-size
	if equal_styles(n.style, &style) do return style
	// Texts a selection runs over may be out of it now, or in it (spread_sync).
	if ui.spread.to != {} && (n.style.display != style.display || n.style.visibility != style.visibility || n.style.user_select != style.user_select) do ui.spread.stale = true
	if !same_layout(ui, n.style, &style) {
		// Displayed again: what changed below while it was not displayed was
		// never laid out.
		if .Styled in n.marks && n.style.display == .None && style.display != .None do mark_layout_subtree(ui, i)
		mark_layout(ui, i, {.Style})
		if n.style.display != style.display || n.style.position != style.position || n.style.overflow != style.overflow || n.style.writing_mode != style.writing_mode || !same_containing_block_role(ui, n.style, &style) do ui.scroll_whole = true
		// Until layout resolves their percentages.
		n.edges = {style.padding, style.margin}
	} else if !same_ink(ui, n.style, &style) {
		ink_moved(ui, i)
	}
	style_set(ui, i, &style, own = n.transitions > 0 || n.animating > 0)
	stacking_sync(ui, i)
	if shown && is_span(n.kind) do spans_changed(ui, n.parent)
	return style
}

// Restyles what `restyle` and its kin marked (node.odin): a `restyle` node
// with its subtree; a `Restyle_Self` node alone, then those of its children
// its new style reaches (`restyle_walk`). Ancestors on the way are cascaded
// again only for the custom properties they declare, which they pass down;
// their styles stay.
@(private)
restyle_nodes :: proc(ui: ^UI) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	matching_begin(ui)
	defer matching_end(ui)
	root_env: Var_Env
	restyle_walk(ui, ui.root, nil, &root_env, {}, {})
	ui.has_marked = false
}

// How a node's style changed, for its children (`restyle_walk`).
@(private)
Style_Change :: struct {
	inherited: bool, // what children inherit (`same_inherited`) changed: they cascade again
	any:       bool, // anything changed: children that take a property with `inherit` cascade again
}

// Whether `restyle_walk` has anything to do in a child with `marks`: most
// siblings of a hovered row have none, and are only looked at.
@(private)
walk_reaches :: #force_inline proc(marks: Style_Marks, above: Hidden_Above, parent: Style_Change) -> bool {
	return marks & {.Restyle, .Restyle_Self, .Restyle_Below} != {} || parent.inherited || (parent.any && .Inherits in marks) || above.now != above.was
}

@(private)
restyle_walk :: proc(ui: ^UI, i: u32, parent_style: ^Style, parent_env: ^Var_Env, above: Hidden_Above, parent: Style_Change) {
	n := &ui.nodes[i]
	if .Restyle in n.marks {
		style_subtree(ui, i, parent_style, parent_env, above)
		return
	}
	// A `display: none` above it came or went: nothing in its subtree runs
	// while hidden, so one with transitions or animations finishes its
	// style again (the others' styles do not depend on it).
	flipped := above.now != above.was
	if .Restyle_Self in n.marks || parent.inherited || (parent.any && .Inherits in n.marks) || (flipped && (n.transitions > 0 || n.animations > 0 || n.style.animation_name != 0)) {
		restyle_node(ui, i, parent_style, parent_env, above)
		return
	}
	if .Restyle_Below not_in n.marks && !flipped do return
	n.marks -= {.Restyle_Below}
	env := parent_env
	own: Var_Env
	if n.vars_hash != 0 {
		// The custom properties it passes down: as its cascade resolved
		// them, kept from the last walk past it while they stay.
		if !node_vars_env(ui, i, parent_env, &own) {
			matches := matches_buffer(ui)
			collect_matches(ui, i, matches, parent_env)
			ui.cascades += 1
			custom_properties(ui, i, matches[:], parent_env, &own)
			node_vars_store(ui, i, &own)
		}
		env = &own
	}
	none := n.style.display == .None // stays: hidden as before
	hidden := Hidden_Above{now = above.now || none, was = above.was || none}
	for c := n.first_child; c != 0; c = ui.nodes[c].next_sibling {
		if walk_reaches(ui.nodes[c].marks, hidden, {}) && !is_generated(ui, c) do restyle_walk(ui, c, n.style, env, hidden, {})
	}
}

// Cascades node `i` again, then walks its children with what changed: a
// child cascades again only when its parent's new style reaches it.
@(private)
restyle_node :: proc(ui: ^UI, i: u32, parent_style: ^Style, parent_env: ^Var_Env, above: Hidden_Above) {
	env: Var_Env
	hidden, change, whole, below := #force_no_inline restyle_one(ui, i, parent_style, parent_env, &env, above) // (in a frame of its own: style_subtree)
	if !whole && !below && !change.any && hidden.now == hidden.was do return
	n := &ui.nodes[i]
	for c := n.first_child; c != 0; c = ui.nodes[c].next_sibling {
		if !whole && !walk_reaches(ui.nodes[c].marks, hidden, change) || is_generated(ui, c) do continue
		if whole {
			style_subtree(ui, c, n.style, &env, hidden)
		} else {
			restyle_walk(ui, c, n.style, &env, hidden, change)
		}
	}
}

// Node `i`'s part of restyle_node, and what of it reaches its children.
@(private = "file")
restyle_one :: proc(ui: ^UI, i: u32, parent_style: ^Style, parent_env, env: ^Var_Env, above: Hidden_Above) -> (hidden: Hidden_Above, change: Style_Change, whole, below: bool) {
	ui.nodes_styled += 1
	n := &ui.nodes[i]
	below = .Restyle_Below in n.marks
	n.marks -= {.Restyle_Self, .Restyle_Below}
	old := n.style^
	old_vars := n.vars_hash
	old_root_font := ui.units.root_font
	inherits: bool
	base := cascade_node(ui, i, parent_style, parent_env, env, nil, inherits = &inherits)
	// A box the user resized reads its parent's display and direction too
	// (finish_style: along the main axis the size is its flex basis), so any
	// change of the parent's style reaches it, as an `inherit` does.
	n.marks = n.marks + {.Inherits} if inherits || n.resized != {} else n.marks - {.Inherits}
	n.vars_hash = custom_properties_hash(env)
	hidden = Hidden_Above{now = above.now || base.display == .None, was = above.was || old.display == .None}
	style := finish_style(ui, i, &base, parent_style, hidden)
	pseudo_styles(ui, i, env)
	// Other variables, or another root font size (rem), reach anywhere below,
	// and so does another container type or name (@container rules).
	whole = n.vars_hash != old_vars || ui.units.root_font != old_root_font || container_changed(ui, &old, &style)
	change = Style_Change{inherited = !same_inherited(&old, &style)}
	change.any = change.inherited || !equal_styles(&old, &style)
	return
}

// Whether two styles give children the same style: what they inherit
// (INHERITED_WORDS, as `compute_style` copies it) and the text decorations they
// continue. (A child that takes another property with `inherit` notes it,
// `Style_Mark.Inherits`.) Pooled values compare by their record index.
@(private)
same_inherited :: proc(a, b: ^Style) -> bool {
	x, y := (^Style_Words)(a), (^Style_Words)(b)
	changed: u32
	for mask, w in INHERITED_WORDS do changed |= (x[w] ~ y[w]) & mask
	return changed == 0 && a.decorations == b.decorations
}

// Whether two styles lay out the same: only paint differs (colors, opacity,
// radii, outlines, cursor, stacking, object-fit, transitions...). It compares
// the fields of every property PROP_INFO gives the .Layout effect
// (tests/style_test.odin: style_prop_table).
@(private)
same_layout :: proc(ui: ^UI, a, b: ^Style) -> bool {
	return 		a.display == b.display && a.direction == b.direction &&
		a.width == b.width && a.height == b.height && a.field_sizing == b.field_sizing &&
		a.min_width == b.min_width && a.min_height == b.min_height &&
		a.max_width == b.max_width && a.max_height == b.max_height &&
		a.flex_basis == b.flex_basis && a.flex_grow == b.flex_grow && a.flex_shrink == b.flex_shrink &&
		a.padding == b.padding && a.margin == b.margin && a.border_width == b.border_width && a.gap == b.gap &&
		a.align_items == b.align_items && a.align_self == b.align_self && a.justify == b.justify &&
		a.wrap == b.wrap && a.align_content == b.align_content &&
		a.font == b.font && a.font_weight == b.font_weight && a.font_size == b.font_size && a.line_height == b.line_height &&
		// The oblique angle picks a variable face's 'slnt' instance, whose advances can differ.
		a.font_style == b.font_style && a.oblique_angle == b.oblique_angle && a.font_numeric == b.font_numeric && a.letter_spacing == b.letter_spacing &&
		a.font_stretch == b.font_stretch && a.font_ligatures == b.font_ligatures && a.font_caps == b.font_caps &&
		a.font_east_asian == b.font_east_asian && a.font_position == b.font_position && a.font_features == b.font_features &&
		a.font_variations == b.font_variations && a.font_optical == b.font_optical &&
		a.word_spacing == b.word_spacing && a.tab_size == b.tab_size && a.text_transform == b.text_transform &&
		a.text_indent == b.text_indent && a.word_break == b.word_break && a.hyphens == b.hyphens && a.writing_mode == b.writing_mode && a.text_orientation == b.text_orientation && a.line_clamp == b.line_clamp && a.text_dir == b.text_dir &&
		a.white_space == b.white_space && a.overflow_wrap == b.overflow_wrap && a.overflow == b.overflow &&
		// Alignment places a paragraph's spans, whose boxes layout stores.
		a.text_align == b.text_align && a.text_align_last == b.text_align_last &&
		a.position == b.position && a.inset == b.inset &&
		a.justify_items == b.justify_items && a.justify_self == b.justify_self &&
		a.grid_template == b.grid_template && a.grid_auto == b.grid_auto && a.grid_areas == b.grid_areas &&
		a.grid_flow == b.grid_flow && a.grid_lines == b.grid_lines &&
		a.box_sizing == b.box_sizing && a.order == b.order && a.margin_auto == b.margin_auto &&
		a.padding_pct == b.padding_pct && a.margin_pct == b.margin_pct && a.edge_calc == b.edge_calc &&
		a.aspect_ratio == b.aspect_ratio && a.aspect_auto == b.aspect_auto &&
		a.container_type == b.container_type && // size containment
		same_containing_block_role(ui, a, b)
}

// Whether two styles either both make their node the containing block of its
// absolute and fixed descendants (a transform, a filter, a backdrop-filter or a
// will-change that does, `containing_block`) or both do not: toggling one moves
// those descendants, so layout runs again.
@(private)
same_containing_block_role :: proc(ui: ^UI, a, b: ^Style) -> bool {
	role :: proc(ui: ^UI, s: ^Style) -> bool {
		return is_transformed(ui, s) || s.filter != 0 || s.backdrop_filter != 0 || s.will_change & WILL_CHANGE_BLOCK != 0
	}
	return role(ui, a) == role(ui, b)
}

// Whether two styles that lay out the same also reach as far when painted
// (culling reads the ink: shadows, outlines, transforms): the properties
// PROP_INFO gives the .Ink effect. Pooled values compare by record index
// (equal indices, equal values).
@(private)
same_ink :: proc(ui: ^UI, a, b: ^Style) -> bool {
	return a.outline_width == b.outline_width && a.outline_offset == b.outline_offset &&
		a.shadows == b.shadows && a.text_shadows == b.text_shadows && a.transform == b.transform &&
		a.border_image == b.border_image &&
		(a.border_image_sizes == b.border_image_sizes || style_border_image(ui, a).outset == style_border_image(ui, b).outset) &&
		// Whether a box is a stacking context decides whose ink it joins.
		(a.opacity < 1) == (b.opacity < 1) && a.isolate == b.isolate && a.blend == b.blend &&
		a.will_change == b.will_change && a.has_z == b.has_z && a.position == b.position &&
		a.filter == b.filter && a.backdrop_filter == b.backdrop_filter &&
		a.clip_path == b.clip_path && a.mask_image == b.mask_image
}

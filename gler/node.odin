package gler

import "base:intrinsics"
import "core:fmt"
import "core:slice"
@(require) import "core:mem" // make_ext checks the zero Node_Ext (CHECKED)
import "core:strings"
import css "css"
import raster "raster"

// Handle to a node. A handle to a removed node is stale; using it asserts.
Node :: struct {
	index: u32,
	gen:   u32,
}

@(private)
Node_Flag :: enum u8 {
	Alive,
	Disabled,      // it, or something it is in (Disabled_Self)
	Hover,
	Active,
	Focus,
	Focus_Visible, // focused from the keyboard (or any focused input), like :focus-visible
	Checked,       // checkboxes and toggles
	Indeterminate, // a checkbox neither checked nor not (set_indeterminate)
	Popup,         // an open dropdown's popup
	Open,          // an open dialog (:open)
	List_Row,      // a row a virtual list built (row_index is its index)
	Generated,     // a ::before or ::after box (generated.odin)
	Gen_Cleared,   // not displayed, and its subtree's generated content was removed for it (generated.odin)
	Context,       // starts a stacking context, by its style (stacking_sync, position.odin)
	Layer,         // paints and hits as a layer of its stacking context, by its style (same)
	Undisplayed,   // display: none, by its style (same)
}
@(private)
Node_Flags :: bit_set[Node_Flag; u16]

// What a button reports when clicked: an enum value plus its type and name,
// and the integer payload given with it (`button`, `clickable`; a virtual
// list row's is its index), read as `ev.action.data`.
Action :: struct {
	type:  typeid,
	value: i64,
	name:  string,
	data:  int,
}

@(private)
Node_Data :: struct {
	parent:       u32,
	first_child:  u32,
	last_child:   u32,
	next_sibling: u32,
	prev_sibling: u32,
	gen:          u32,
	kind:         Kind,
	flags:        Node_Flags,
	id:           string,
	classes:      []string,
	text:         string,
	action:       Action,
	style:        ^Style, // shared with the nodes styled alike, never written (style_share.odin)
	edges:        Box_Edges, // used paddings and margins: the style's with percentages resolved (set by layout)
	rect:         Rect,   // border box in window coordinates
	box:          Rect,   // border box as layout arranged it, what layout works on: rect is box less `scrolled`
	fit:          [2]f32, // preferred border-box size (explicit sizes applied)
	content_fit:  [2]f32, // border-box size from content alone
	loose_fit:    [2]f32, // `fit` before its min and max sizes: what an auto flex-basis flexes from
	text_size:    [2]f32, // laid-out text: widest line, the lines' height together
	line_first:   u32,    // the node's lines in ui.lines (text, buttons, textareas)
	line_count:   u32,
	box_first:    u32,    // ...and their boxes in ui.line_boxes, with runs (NO_BOXES: none)
	wrap_width:   f32,       // the content width its lines were wrapped at (wrap_node)
	wrap_next:    f32,       // ...and the least at which a line would take more (wrap_holds)
	wrap_memo:    string,    // a long text: what they were wrapped from (wrap_node keeps the lines of paragraphs an edit left alone)
	lay_epoch:    u32,       // the layout `lay` is for: marks for an older one are void (layout.odin)
	lay:          Lay_Flags, // what changed for that layout (mark_layout)
	bits:         Node_Bits, // what layout, generated content and paint note on it (Node_Bit)
	text_faces:   [MAX_FONT_LIST - 1]u16, // fallback faces its text uses (face + 1; 0 ends), set by wrap_node
	ext:          u32,    // its data only some kinds of node have, in `UI.exts` (Node_Ext; 0 = none)
	// Fields (inputs, textareas): the value is `text`. Caret and anchor are
	// byte offsets at rune boundaries; the selection runs between them.
	tooltip:      string, // shown after the pointer rests on the node (tooltip.odin)
	label:        string, // its accessible name, when set (a11y.odin)
	labelled_by:  Node,   // the node whose shown text names it, when `label` is empty (a11y.odin)
	caret:        i32,
	anchor:       i32,
	resized:      [2]f32, // border-box size the user dragged it to (CSS resize), 0 = none
	// Scroll containers (overflow other than visible): offset of the content
	// and how far it can go, in logical px.
	scroll:       [2]f32,
	scroll_max:   [2]f32,
	scrolled:     [2]f32, // how far scrolling moved this node (its clip chain's scroll)
	row_index:    i32,      // list rows: the row's index in its list
	flex_line:    u32,      // its line in a wrapping flex container (flexwrap.odin)
	grid_area:    [2][2]i32, // its grid tracks [columns, rows][start, end) (grid_place.odin)
	image:        ^raster.Image, // images: owned by the UI's image table
	transitions:  u16,  // transitions running on it
	animations:   u8,   // CSS animations it has (animation.odin)
	animating:    u8,   // ...of them still moving (not paused or over)
	pseudo:       [^]Pseudo_Style,       // its pseudo-elements' styles, one per element in `pseudo_els` (cascade.odin, pseudo_entries)
	pseudo_els:   css.Pseudo_Elements,   // the pseudo-elements some rule styled on it
	marks:        Style_Marks, // the style pass's notes on it (Style_Mark)
	vars_hash:     u64, // its own custom properties as the cascade resolved them, 0 = none (custom_properties_hash)
	ink:           Rect, // what it and its descendants may paint (ink.odin), for culling, in `box`'s space
}

// What layout, generated content and paint note on a node, and what the app
// turned on for it that few nodes have, one bit each (`Node_Data.bits`).
@(private)
Node_Bit :: enum u8 {
	Out_Below,       // its subtree holds boxes placed out of the flow, or sticky ones (set by measure)
	Height_Definite, // its height as laid out is definite, as CSS has it (set by arrange: laid_out_definite)
	Clamped,         // line-clamp cut its lines: the last one ends in "…"
	// Its ::before, ::after are inline runs of its text (runs.odin; their
	// text is Node_Ext.gen_text).
	Gen_Inline_Before,
	Gen_Inline_After,
	Frame_Final, // an orthogonal root laying out its subtree at its box (vertical.odin: layout_ortho)
	Zoomable,       // a pinch over it is a Zoom event (set_zoomable)
	Draggable,      // dragging it with the left button is a Drag_Start event (set_draggable)
	Tracks_Pointer, // its left presses are Pointer_* events and capture the pointer (set_track_pointer)
	Finger_Scrolls, // and a finger on it scrolls, instead of pressing it at once
	Text_Over,      // its text may run past its box (extent_text)
	Moved,          // the layout running noted its box (lay_note)
	Ink_Queued,     // ink_noted is to compute its ink
	Selected,       // the text selection runs over it and others (text_select.odin)
	No_Tab_Stop,    // Tab and Shift+Tab pass it by; it still takes focus (set_tab_stop)
	Disabled_Self,  // the app disabled it, not only something it is in (set_disabled)
	Painted,        // a frame drew it since it was last shown (paint_node): going, it leaves a picture (leave.odin)
}
@(private)
Node_Bits :: bit_set[Node_Bit; u32]

@(private)
set_bit :: #force_inline proc(ui: ^UI, i: u32, b: Node_Bit, on: bool) {
	if on {
		ui.nodes[i].bits += {b}
	} else {
		ui.nodes[i].bits -= {b}
	}
}

// Whether node `i`'s ::before (slot 0) or ::after (1) is an inline run of
// its text.
@(private)
gen_inline :: #force_inline proc(ui: ^UI, i: u32, slot: int) -> bool {
	return (Node_Bit.Gen_Inline_Before if slot == 0 else .Gen_Inline_After) in ui.nodes[i].bits
}

// What only some kinds of node have, kept apart from Node_Data (whose
// columns every node pays for) in `UI.exts`, at the node's `ext`: made for
// a node when something is first written (`make_ext`), freed with it.
@(private)
Node_Ext :: struct {
	// Sliders (`text` holds the value formatted).
	value:        f64,
	range:        [2]f64,   // min, max
	step:         f64,      // 0 = any value
	// Dropdowns, radio groups, tabs.
	options:      []string,
	options_off:  []bool,   // a dropdown's: which are disabled, nil for none (set_option_disabled)
	selected:     i32,      // index of the current option, -1 for none; a list: its current row (list_keys.odin)
	light_dismiss: bool,    // a dialog that a press outside closes (backdrop_press)
	// What the app says about its accessibility (a11y.odin).
	a11y:         A11y_Props,
	// Fields (inputs, textareas); a dropdown has a placeholder too.
	placeholder:  string,
	text_scroll:  [2]f32,   // logical px the text is scrolled by (inputs: x, textareas: y)
	// Grid containers (grid.odin).
	grid_tracks:  [2]i32,   // track counts
	grid_before:  [2]int,   // ...and implicit tracks before line 1
	grid_repeats: [2]i32,   // ...and repeat(auto-fill/auto-fit) repetitions
	// Generated content (generated.odin): ::before and ::after as inline
	// runs of its text (runs.odin; Gen_Inline_* in its bits), or as nodes of
	// their own.
	gen_text:     [2]string,
	gen_node:     [2]u32,
	animated:     Prop_Set, // properties its animations set in the last style pass
	transitioning: Prop_Set, // properties with a running transition (transition_at)
	lang:         string,   // its language (set_lang), "" for its parent's
	vars:         []Node_Var, // its own custom properties (set_var), over the sheets' (custom_properties)
	widget:       ^Widget,    // its state and handler, when it is one (widget.odin)
	moves_window: bool,       // a press on it moves the window (set_window_handle)
}

// A custom property the app set on a node (`set_var`): the name and the
// value's tokens, both on ui.allocator (the tokens in one block with
// their texts, `clone_tokens`).
@(private)
Node_Var :: struct {
	name:  string,
	value: []css.Token,
}

// Node `i`'s Node_Ext to read: the zero one (`UI.exts[0]`) when it has
// none. Never written through: `make_ext` gives one to write.
@(private)
node_ext :: #force_inline proc(ui: ^UI, i: u32) -> ^Node_Ext {
	return &ui.exts[ui.nodes[i].ext]
}

// Node `i`'s Node_Ext to write, made when it has none. Like a pointer into
// `UI.nodes`, it holds until the table grows: until the next `make_ext`.
@(private)
make_ext :: proc(ui: ^UI, i: u32) -> ^Node_Ext {
	e := ui.nodes[i].ext
	if e == 0 {
		when CHECKED do assert(mem.check_zero_ptr(&ui.exts[0], size_of(Node_Ext)), "gler: the zero Node_Ext was written to (node_ext is for reading)")
		if n := len(ui.ext_free); n > 0 {
			e = pop(&ui.ext_free)
		} else {
			append(&ui.exts, Node_Ext{})
			e = u32(len(ui.exts) - 1)
		}
		ui.nodes[i].ext = e
	}
	return &ui.exts[e]
}

// Frees node `i`'s Node_Ext, if it has one.
@(private)
free_ext :: proc(ui: ^UI, i: u32) {
	e := ui.nodes[i].ext
	if e == 0 do return
	x := &ui.exts[e]
	for o in x.options do delete(o, ui.allocator)
	delete(x.options, ui.allocator)
	delete(x.options_off, ui.allocator)
	delete(x.placeholder, ui.allocator)
	for t in x.gen_text do delete(t, ui.allocator)
	delete(x.lang, ui.allocator)
	for v in x.vars {
		delete(v.name, ui.allocator)
		free_tokens(v.value, ui.allocator)
	}
	delete(x.vars, ui.allocator)
	if x.widget != nil do widget_free(ui, x.widget)
	x^ = {}
	append(&ui.ext_free, e)
	ui.nodes[i].ext = 0
}

// What the style pass notes on a node, one bit each (`Node_Data.marks`).
@(private)
Style_Mark :: enum u8 {
	Styled, // has had a style pass (transitions need a before-change style)
	// A value from its parent's style through `inherit` (of a property that
	// does not inherit by default): in its own rules or keyframes
	// (Inherits), or in its pseudo-elements' rules, from its own style
	// (Pseudo_Inherits). An animation tick then restyles the parent, or the
	// node, with its subtree.
	Inherits,
	Pseudo_Inherits,
	Restyle,       // its subtree's styles must be recomputed
	Restyle_Below, // some descendant has Restyle or Restyle_Self
	Restyle_Self,  // its style must be recomputed; its children's only where the new style reaches them (restyle_node)
	// A selector read where its children stand among each other
	// (Child_Positions) or their classes and states through `+`, `~` or
	// :nth-*(of S) (Child_Siblings), noted by the cascade.
	Child_Positions,
	Child_Siblings,
}
@(private)
Style_Marks :: bit_set[Style_Mark; u8]

root :: proc(ui: ^UI) -> Node {
	return handle(ui, ui.root)
}

is_valid :: proc(ui: ^UI, node: Node) -> bool {
	i := node.index
	return i != 0 && int(i) < len(ui.nodes) && ui.nodes[i].gen == node.gen && .Alive in ui.nodes[i].flags
}

// Returns the node with `id`. Asserts that it exists; use `try_find` when it may not.
find :: proc(ui: ^UI, id: string, loc := #caller_location) -> Node {
	node, ok := try_find(ui, id)
	if !ok do fmt.panicf("gler: no node with id %q", id, loc = loc)
	return node
}

try_find :: proc(ui: ^UI, id: string) -> (Node, bool) {
	i, ok := ui.ids[id]
	if !ok do return {}, false
	return handle(ui, i), true
}

// Builds `desc` as the last child of the window.
mount :: proc(ui: ^UI, desc: Desc, loc := #caller_location) -> Node {
	return handle(ui, build_desc(ui, ui.root, desc, 0, loc))
}

// Builds `desc` as the last child of `parent`. Asserts on a node whose
// children Gler builds (a dropdown, a radio group, tabs, a list).
add :: proc(ui: ^UI, parent: Node, desc: Desc, loc := #caller_location) -> Node {
	p := index_of(ui, parent, loc)
	assert(holds_app_children(ui, p), "gler: add: Gler builds this node's children", loc)
	return handle(ui, build_desc(ui, p, desc, 0, loc))
}

// Builds `desc` as child `index` of `parent`: before the child now at that
// position (0: first), or last when `index` is the child count or more.
insert_at :: proc(ui: ^UI, parent: Node, index: int, desc: Desc, loc := #caller_location) -> Node {
	p := index_of(ui, parent, loc)
	assert(index >= 0, "gler: insert_at needs an index of 0 or more", loc)
	assert(holds_app_children(ui, p), "gler: insert_at: Gler builds this node's children", loc)
	return handle(ui, build_desc(ui, p, desc, nth_child(ui, p, index), loc))
}

// Builds `desc` as the sibling right before `sibling`.
insert_before :: proc(ui: ^UI, sibling: Node, desc: Desc, loc := #caller_location) -> Node {
	s := index_of(ui, sibling, loc)
	p := ui.nodes[s].parent
	assert(p != 0, "gler: insert_before: the root has no siblings", loc)
	assert(holds_app_children(ui, p) && !gler_built(ui, s), "gler: insert_before: Gler builds this node's siblings", loc)
	return handle(ui, build_desc(ui, p, desc, s, loc))
}

// Removes `node` and its whole subtree. Handles to them become stale.
remove :: proc(ui: ^UI, node: Node, loc := #caller_location) {
	i := index_of(ui, node, loc)
	assert(i != ui.root, "gler: cannot remove the root", loc)
	remove_node(ui, i)
}

// Removes every child of `node` with its subtree, as `remove` does each
// (focus inside them goes, events about them are dropped). The window's
// title bar and a shown tooltip stay: Gler owns them. Asserts on a node
// whose children Gler builds (a dropdown, a radio group, tabs, a list).
clear_children :: proc(ui: ^UI, node: Node, loc := #caller_location) {
	i := index_of(ui, node, loc)
	assert(holds_app_children(ui, i), "gler: clear_children: Gler builds this node's children", loc)
	if ui.nodes[i].first_child == 0 do return
	for {
		// From the start each time (past the few that stay): dropping a child
		// can take its tooltip, the window's child too, with it.
		c := ui.nodes[i].first_child
		for c != 0 && gler_built(ui, c) do c = ui.nodes[c].next_sibling
		if c == 0 do break
		drop_subtree(ui, c, events = false)
	}
	drop_stale_events(ui) // of all of them at once
	spans_changed(ui, i)
	restyle_children(ui, i)
	ui.dirty += {.Paint}
}

// Replaces the children of `node` with `children`, built in order: what
// `clear_children` and an `add` of each do. `children` may use the texts and
// ids of those it replaces (`get_text`, `node_id`).
replace_children :: proc(ui: ^UI, node: Node, children: []Desc, loc := #caller_location) {
	index_of(ui, node, loc)
	kept := make([]Desc, len(children), context.temp_allocator)
	for d, k in children do kept[k] = desc_kept(d)
	clear_children(ui, node, loc)
	for d in kept do build_desc(ui, node.index, d, 0, loc)
}

// `d` with its strings copied to temp memory: they may be of nodes about to go.
@(private)
desc_kept :: proc(d: Desc) -> Desc {
	d := d
	for s in ([]^string{&d.id, &d.class, &d.text, &d.placeholder, &d.tooltip, &d.label, &d.labelled_by, &d.described_by, &d.lang}) do if s^ != "" do s^ = clone(s^, context.temp_allocator)
	if len(d.options) > 0 {
		d.options = desc_slice(d.options)
		for &o in d.options do o = clone(o, context.temp_allocator)
	}
	if len(d.children) > 0 {
		d.children = desc_slice(d.children)
		for &c in d.children do c = desc_kept(c)
	}
	return d
}

// Moves `node` with its subtree to be child `index` of `parent` (-1, or the
// child count or more: last), reordering it among its siblings or taking it
// to another parent. Its handle, and its descendants', stay valid, and
// everything it holds stays with it: focus (`:focus-within` follows it to
// its new ancestors), the pointer's `:hover` and `:active`, its text
// selection, scroll offsets and state. It is styled and laid out again where
// it lands. Asserts when `parent` is in `node`'s subtree, and on nodes Gler
// builds and places itself (radios, tabs, a list's rows, popups).
move_node :: proc(ui: ^UI, node: Node, parent: Node, index := -1, loc := #caller_location) {
	i := index_of(ui, node, loc)
	p := index_of(ui, parent, loc)
	assert(i != ui.root, "gler: cannot move the root", loc)
	assert(!is_ancestor_or_self(ui, i, p), "gler: move_node: cannot move a node into its own subtree", loc)
	assert(!gler_built(ui, i) && holds_app_children(ui, p), "gler: move_node: Gler builds and places this node", loc)
	if is_span(ui.nodes[i].kind) do assert(ui.nodes[p].kind == .Text, "gler: a span or link goes in a text node (para)", loc)
	old := ui.nodes[i].parent
	if old == p {
		// It is there already: last, or at `index`.
		at, from_end := int(child_position(ui, i, false)) - 1, int(child_position(ui, i, true)) - 1
		if (index < 0 || index >= at + from_end) ? from_end == 0 : at == index do return
	}
	// A paragraph's text is its spans': a selection in it is in offsets of
	// that text.
	if is_span(ui.nodes[i].kind) {
		selection_text_changed(ui, old)
		selection_text_changed(ui, p)
		highlights_free(ui, old) // (as set_text on a span: their offsets are in it too)
		highlights_free(ui, p)
	}
	f := live(ui, ui.focused)
	focus_inside := f != 0 && is_ancestor_or_self(ui, i, f)
	if focus_inside do for a := old; a != 0; a = ui.nodes[a].parent do restyle_state(ui, a, {.Focus_Within})
	mark_layout(ui, old)
	detach(ui, i)
	link_child(ui, p, i, nth_child(ui, p, index) if index >= 0 else 0)
	mark_layout(ui, p)
	disabled_sync(ui, i)
	unnest(ui, i)
	mark_layout_subtree(ui, i) // what it inherits and is laid out in changed
	spans_changed(ui, old)
	mark_restyle(ui, i)
	restyle_children(ui, old)
	if p != old do restyle_children(ui, p)
	if focus_inside do for a := p; a != 0; a = ui.nodes[a].parent do restyle_state(ui, a, {.Focus_Within})
	// :hover and :active hold the chain from their node up: it is the new
	// ancestors' now.
	for chain, k in ui.state_chains {
		if len(chain) == 0 do continue
		if target := live(ui, chain[0]); target != 0 && is_ancestor_or_self(ui, i, target) do set_state_chain(ui, .Hover if k == 0 else .Active, target)
	}
	ui.dirty += {.Paint}
}

// How many children `node` has (generated ::before and ::after boxes are
// not children).
child_count :: proc(ui: ^UI, node: Node, loc := #caller_location) -> int {
	i := index_of(ui, node, loc)
	n := 0
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do if !is_generated(ui, c) do n += 1
	return n
}

// The first child of `node`; false when it has none.
first_child :: proc(ui: ^UI, node: Node, loc := #caller_location) -> (Node, bool) {
	c := ui.nodes[index_of(ui, node, loc)].first_child
	for c != 0 && is_generated(ui, c) do c = ui.nodes[c].next_sibling
	return handle(ui, c), c != 0
}

// The last child of `node`; false when it has none.
last_child :: proc(ui: ^UI, node: Node, loc := #caller_location) -> (Node, bool) {
	c := last_app_child(ui, index_of(ui, node, loc))
	return handle(ui, c), c != 0
}

// The sibling after `node`; false when it is the last child (or the root).
next_sibling :: proc(ui: ^UI, node: Node, loc := #caller_location) -> (Node, bool) {
	c := ui.nodes[index_of(ui, node, loc)].next_sibling
	for c != 0 && is_generated(ui, c) do c = ui.nodes[c].next_sibling
	return handle(ui, c), c != 0
}

// The sibling before `node`; false when it is the first child (or the root).
prev_sibling :: proc(ui: ^UI, node: Node, loc := #caller_location) -> (Node, bool) {
	c := ui.nodes[index_of(ui, node, loc)].prev_sibling
	for c != 0 && is_generated(ui, c) do c = ui.nodes[c].prev_sibling
	return handle(ui, c), c != 0
}

// Child `index` of node `p` (generated boxes do not count), 0 past the last.
@(private)
nth_child :: proc(ui: ^UI, p: u32, index: int) -> u32 {
	k := 0
	for c := ui.nodes[p].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if is_generated(ui, c) do continue
		if k == index do return c
		k += 1
	}
	return 0
}

// Node `p`'s last child that is not generated, 0 for none.
@(private)
last_app_child :: proc(ui: ^UI, p: u32) -> u32 {
	c := ui.nodes[p].last_child
	for c != 0 && is_generated(ui, c) do c = ui.nodes[c].prev_sibling
	return c
}

// Whether the app places node `i`'s children (Gler builds a dropdown's
// popup, a group's radios or tabs, a list's rows).
@(private)
holds_app_children :: proc(ui: ^UI, i: u32) -> bool {
	#partial switch ui.nodes[i].kind {
	case .Dropdown, .Radio_Group, .Tabs, .Tab_List, .List, .Option, .Tooltip: return false
	}
	return !is_generated(ui, i)
}

// Whether Gler built node `i` and keeps it where it is: a group's items, a
// list's row, a popup, the title bar, the tooltip, generated content.
@(private)
gler_built :: proc(ui: ^UI, i: u32) -> bool {
	#partial switch ui.nodes[i].kind {
	case .Radio, .Tab, .Tab_List, .Tab_Panel, .Option, .Tooltip: return true
	}
	return ui.nodes[i].flags & {.List_Row, .Popup, .Generated} != {} || i == live(ui, ui.titlebar) || i == live(ui, ui.scroll_input.edit_menu)
}

// The app changed the spans of paragraph `p`, or a style showed or hid one:
// its caret and selection, offsets in its spans' text, stay within it (one
// that is static now may be edited again).
@(private)
spans_changed :: proc(ui: ^UI, p: u32) {
	if p == 0 do return
	n := &ui.nodes[p]
	if n.caret == 0 && n.anchor == 0 do return
	text := content_text(ui, p)
	n.caret = i32(rune_start(text, min(int(n.caret), len(text))))
	n.anchor = i32(rune_start(text, min(int(n.anchor), len(text))))
}

// Detaches node `i` and frees its subtree, restyling what its going changes.
@(private)
remove_node :: proc(ui: ^UI, i: u32) {
	parent := ui.nodes[i].parent
	drop_subtree(ui, i)
	spans_changed(ui, parent)
	// Its going may change what its siblings match (:first-child, `+` ...).
	restyle_children(ui, parent)
	ui.dirty += {.Paint}
}

// Detaches node `i` and frees its subtree; its parent is laid out again.
// Keyboard focus inside it goes first, while the tree is whole: blurring
// restyles the focused node's ancestors, and the ones that stay must lose
// :focus-within. So does an open dropdown in it (its popup is one of its
// children; closing it restyles what :open reaches).
@(private)
drop_subtree :: proc(ui: ^UI, i: u32, events := true, leaves := true) {
	if leaves do leave_keep(ui, i, changes_fade_ms(ui, i))
	if f := live(ui, ui.focused); f != 0 && is_ancestor_or_self(ui, i, f) do focus_lost(ui, i)
	if p := live(ui, ui.focus_place.node); p != 0 && is_ancestor_or_self(ui, i, p) {
		if prev := ui.nodes[i].prev_sibling; prev != 0 {
			ui.focus_place = {handle(ui, prev), true}
		} else {
			ui.focus_place = {handle(ui, ui.nodes[i].parent), false}
		}
	}
	if t := live(ui, ui.tracking); t != 0 && is_ancestor_or_self(ui, i, t) do track_cancel(ui) // its Pointer_Cancel stays (drop_stale_events)
	if d := live(ui, ui.open_dropdown); d != 0 && is_ancestor_or_self(ui, i, d) do close_dropdown(ui)
	if p := ui.nodes[i].parent; p != 0 {
		mark_layout(ui, p)
		if is_span(ui.nodes[i].kind) { // the offsets of both are in the paragraph's text
			selection_text_changed(ui, p)
			highlights_free(ui, p)
		}
	}
	detach(ui, i)
	remove_subtree(ui, i)
	if events do drop_stale_events(ui)
}

// Marks node `i`'s subtree for restyling: something its selectors read
// changed that no narrower restyle below describes. The next `update`
// recomputes those styles only, and layout only if they changed what
// layout reads. When a :has() can read `i` from outside its ancestors, the
// whole tree is restyled; when a selector read `i`'s state from a sibling
// (`+`, `~`), its parent's subtree.
// (A class or state change restyles less, `restyle_by`.)
@(private)
restyle :: proc(ui: ^UI, i: u32) {
	if i == 0 do return
	r := i
	p := ui.nodes[i].parent
	if ui.style_index.has_any {
		r = ui.root
	} else {
		if .Has in ui.selector_reach do restyle_has(ui, p)
		if p != 0 && .Child_Siblings in ui.nodes[p].marks do r = p
	}
	mark_restyle(ui, r)
}

// Restyles what class `class` coming or going on node `i` can change: by
// where the sheets' selectors test it (`Invalidation`).
@(private)
restyle_class :: proc(ui: ^UI, i: u32, class: string) {
	inv, _ := &ui.style_index.classes[class]
	restyle_by(ui, i, inv)
}

// Restyles what node `i` gaining or losing the states (pseudo-classes)
// `states` can change.
@(private)
restyle_state :: proc(ui: ^UI, i: u32, states: css.Pseudo_Set) {
	for p in states do restyle_by(ui, i, &ui.style_index.states[p])
}

// Restyles what node flag `flag` coming or going on node `i` can change.
@(private)
restyle_flag :: proc(ui: ^UI, i: u32, flag: Node_Flag) {
	#partial switch flag {
	case .Hover:         restyle_state(ui, i, {.Hover})
	case .Active:        restyle_state(ui, i, {.Active})
	case .Focus:         restyle_state(ui, i, {.Focus})
	case .Focus_Visible: restyle_state(ui, i, {.Focus_Visible})
	case .Checked:       restyle_state(ui, i, {.Checked})
	case .Indeterminate: restyle_state(ui, i, {.Indeterminate})
	case .Open:          restyle_state(ui, i, {.Open})
	case .Disabled:      restyle_state(ui, i, {.Disabled, .Enabled, .Read_Only, .Read_Write})
	case:                restyle(ui, i)
	}
}

// A change on node `i` that selectors test as `inv` says: the node itself
// when a rightmost compound tests it, the descendants a selector reaches
// from it (all, or those of the rightmost compounds' kinds, ids and
// classes), its later siblings' subtrees when a sibling selector read it;
// with a :has() argument that tests it, the same for its ancestors by where
// the :has() stands, or the whole tree when it can be asked of other nodes
// too (an earlier sibling, `:has(~ .x)`). Nothing when no selector tests
// it (nil): what marks a node makes the update (`mark_above`).
@(private)
restyle_by :: proc(ui: ^UI, i: u32, inv: ^Invalidation) {
	if i == 0 || inv == nil do return
	if inv.has_any {
		mark_restyle(ui, ui.root)
		return
	}
	if inv.has do restyle_has(ui, ui.nodes[i].parent)
	if p := ui.nodes[i].parent; inv.siblings && p != 0 && .Child_Siblings in ui.nodes[p].marks {
		mark_restyle(ui, p)
		return
	}
	if inv.deep_any {
		mark_restyle(ui, i)
		return
	}
	if inv.deep_kinds != {} || len(inv.deep_ids) > 0 || len(inv.deep_classes) > 0 {
		mark_reached :: proc(ui: ^UI, i: u32, inv: ^Invalidation) {
			for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
				if is_generated(ui, c) || .Restyle in ui.nodes[c].marks do continue
				if invalidation_reaches(ui, c, inv) do mark_self(ui, c)
				mark_reached(ui, c, inv)
			}
		}
		mark_reached(ui, i, inv)
	}
	if inv.self do mark_self(ui, i)
}

// Restyles what the :has()s asked of node `i` and its ancestors can change,
// something inside `i` having changed that they read there.
@(private)
restyle_has :: proc(ui: ^UI, i: u32) {
	has := ui.style_index.has
	here := Invalidation{self = has.self, siblings = has.siblings}
	for a := i; a != 0; a = ui.nodes[a].parent do restyle_by(ui, a, &here)
	// The descendants of any of them: once an update, a node that changes
	// after it is marked itself.
	if ui.has_marked do return
	ui.has_marked = true
	has.self, has.siblings = false, false
	restyle_by(ui, ui.root, &has)
}

// Node `i`'s children were added, removed or reordered: restyles them all
// when a selector read their positions or siblings (Child_Positions,
// Child_Siblings), `i` when sheets have :empty, and what a :has() asked of
// `i` or above it styles (the whole tree as in `restyle`). (An added node is
// styled anyway.)
@(private)
restyle_children :: proc(ui: ^UI, i: u32) {
	if i == 0 do return
	if .Has in ui.selector_reach {
		if ui.style_index.has_any {
			mark_restyle(ui, ui.root)
			return
		}
		restyle_has(ui, i)
	}
	if ui.nodes[i].marks & {.Child_Positions, .Child_Siblings} != {} && .Restyle not_in ui.nodes[i].marks {
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do if !is_generated(ui, c) do mark_restyle(ui, c)
	}
	if .Children in ui.selector_reach do restyle_state(ui, i, {.Empty})
}

// Marks subtree `i` for restyling without widening it to what selectors read:
// for a change no selector can see (the clock moving an animation).
@(private)
mark_restyle :: proc(ui: ^UI, i: u32) {
	ui.nodes[i].marks += {.Restyle}
	mark_above(ui, i)
}

// Marks node `i` alone for restyling (`restyle_node`): its children follow
// only where its new style reaches them.
@(private)
mark_self :: proc(ui: ^UI, i: u32) {
	ui.nodes[i].marks += {.Restyle_Self}
	mark_above(ui, i)
}

@(private)
mark_above :: proc(ui: ^UI, i: u32) {
	for a := ui.nodes[i].parent; a != 0 && (.Restyle_Below not_in ui.nodes[a].marks); a = ui.nodes[a].parent {
		ui.nodes[a].marks += {.Restyle_Below}
	}
	ui.dirty += {.Nodes, .Paint}
}

// Sets the node's text: a text's, button's, field's (its value), link's,
// checkbox's ... content, an image's source. Asserts on a node whose text
// Gler keeps from its options or value: a dropdown, a radio group, tabs,
// their options, radios and tabs (`set_options`, `set_selected_index`), a slider
// (`set_slider_value`). A paragraph's spans go: the text takes their place. A
// field's undo history starts over, also when `text` is what it holds (it may
// be another record's): set it when the app's value is a new one;
// `replace_text` edits a part of it as a step the user can undo.
set_text :: proc(ui: ^UI, node: Node, text: string, loc := #caller_location) {
	i := index_of(ui, node, loc)
	#partial switch ui.nodes[i].kind {
	case .Dropdown, .Radio_Group, .Tabs, .Option, .Radio, .Tab, .Slider:
		fmt.panicf("gler: set_text: a %s's text comes from its options or value (set_options, set_selected_index, set_slider_value)", KIND_NAMES[ui.nodes[i].kind], loc = loc)
	case .Root, .Col, .Row, .List, .Tab_List, .Tab_Panel, .Dialog, .Popover, .Menu, .Separator:
		fmt.panicf("gler: set_text: a %s shows no text of its own: put a gler.text in it", KIND_NAMES[ui.nodes[i].kind], loc = loc)
	}
	if ui.nodes[i].kind == .Text && ui.nodes[i].first_child != 0 && !is_rich(ui, i) do clear_children(ui, node, loc)
	set_node_text(ui, i, text)
	if is_field(ui.nodes[i].kind) do history_clear(ui, i)
}

@(private)
set_node_text :: proc(ui: ^UI, i: u32, text: string) {
	if is_rich(ui, i) {
		rich_set_plain(ui, i, text) // an editable paragraph's text is its spans'
		return
	}
	if ui.nodes[i].text == text {
		// An image whose file was not there, or was removed, is looked for again.
		if ui.nodes[i].kind == .Image && text != "" && ui.nodes[i].image != nil && ui.nodes[i].image.w == 0 {
			if lookup_image(ui, text, retry = true).w > 0 do ui.dirty += {.Layout, .Paint}
		}
		return
	}
	// The selection's offsets are in its paragraph's text (a span's too).
	whole := ui.nodes[i].parent if is_span(ui.nodes[i].kind) else i
	selection_text_changed(ui, whole)
	highlights_free(ui, whole)
	was_empty := ui.nodes[i].text == ""
	next := clone(text, ui.allocator) // before the old one goes: `text` may be a slice of it
	delete(ui.nodes[i].text, ui.allocator)
	ui.nodes[i].text = next
	mark_layout(ui, i)
	if is_span(ui.nodes[i].kind) do spans_changed(ui, ui.nodes[i].parent)
	ui.dirty += {.Paint}
	if was_empty != (next == "") && .Children in ui.selector_reach do restyle_state(ui, i, {.Empty})
	if ui.nodes[i].kind == .Image do ui.nodes[i].image = lookup_image(ui, next, retry = true) // the text is its source
	if ui.nodes[i].kind == .Text do history_free(ui, i) // of a paragraph that was editable before
	if is_field(ui.nodes[i].kind) {
		// The app replaced the value: the caret goes to the end, undo starts
		// over (it would bring back what was there before, another record's
		// text, say), and a composition in it ends.
		ui.nodes[i].caret = i32(len(next))
		ui.nodes[i].anchor = ui.nodes[i].caret
		history_clear(ui, i)
		if i == live(ui, ui.focused) do end_preedit(ui)
		restyle_state(ui, i, {.Placeholder_Shown})
	}
}

// The node's text: an input's value, a button's or text's content, the shown
// option of a dropdown or radio group, a slider's formatted value. The string
// is borrowed from the node: it stays valid until the node's text next
// changes (`set_text`, typing, undo, a choice, `remove`), so `strings.clone`
// it to keep it past the event being handled. (A paragraph's is its spans',
// put together in temp memory.)
get_text :: proc(ui: ^UI, node: Node, loc := #caller_location) -> string {
	i := index_of(ui, node, loc)
	return content_text(ui, i) if ui.nodes[i].kind == .Text else ui.nodes[i].text
}

// Whether a checkbox or toggle is checked.
is_checked :: proc(ui: ^UI, node: Node, loc := #caller_location) -> bool {
	return .Checked in ui.nodes[index_of(ui, node, loc)].flags
}

// Checks or unchecks a checkbox or toggle (no Change event: the app did it).
// Asserts on other kinds (a radio or tab is chosen with `set_selected_index` on
// its group).
set_checked :: proc(ui: ^UI, node: Node, on: bool, loc := #caller_location) {
	i := index_of(ui, node, loc)
	assert(is_checkable(ui.nodes[i].kind), "gler: set_checked takes a checkbox or a toggle", loc)
	set_flag(ui, i, .Indeterminate, false)
	set_flag(ui, i, .Checked, on)
}

// Whether a checkbox is neither checked nor not (set_indeterminate).
is_indeterminate :: proc(ui: ^UI, node: Node, loc := #caller_location) -> bool {
	return .Indeterminate in ui.nodes[index_of(ui, node, loc)].flags
}

// Shows a checkbox as neither checked nor not: some of what it stands for is
// (a "select all" over a part). It is not checked then; the user's click or
// Space checks it, as does `set_checked`. Off, it is not checked either.
set_indeterminate :: proc(ui: ^UI, node: Node, on: bool, loc := #caller_location) {
	i := index_of(ui, node, loc)
	assert(ui.nodes[i].kind == .Checkbox, "gler: set_indeterminate takes a checkbox", loc)
	if on do set_flag(ui, i, .Checked, false)
	set_flag(ui, i, .Indeterminate, on)
}

// Disables or enables a node with all that is in it: a form while it is
// saved, a section a checkbox turns off. What the app disabled itself in
// there stays so when the node is enabled again.
set_disabled :: proc(ui: ^UI, node: Node, disabled: bool, loc := #caller_location) {
	i := index_of(ui, node, loc)
	shown := shows_disabled(ui, i)
	set_bit(ui, i, .Disabled_Self, disabled)
	disabled_sync(ui, i)
	if shown != shows_disabled(ui, i) do restyle_state(ui, i, {.Disabled}) // (a box in a disabled one)
}

// Disables or enables node `i`, and what is in it, as its own state and the
// box it is in say. (The window's title bar works in a disabled window.)
@(private)
disabled_sync :: proc(ui: ^UI, i: u32) {
	inside := ui.nodes[i].parent != 0 && .Disabled in ui.nodes[ui.nodes[i].parent].flags && i != live(ui, ui.titlebar)
	disabled := inside || .Disabled_Self in ui.nodes[i].bits
	if (.Disabled in ui.nodes[i].flags) == disabled do return
	disable_node(ui, i, disabled)
	for c := ui.nodes[i].first_child; c != 0; {
		next := ui.nodes[c].next_sibling // (its popup can go)
		disabled_sync(ui, c)
		c = next
	}
}

// Whether node `i` is disabled for all to see (:disabled, the tree,
// assistive technology): a control that is, or a box the app disabled, not a
// text or box in it.
@(private)
shows_disabled :: proc(ui: ^UI, i: u32) -> bool {
	if .Disabled not_in ui.nodes[i].flags do return false
	k := ui.nodes[i].kind
	return .Disabled_Self in ui.nodes[i].bits || k == .Option || is_choice_group(k) || is_operable(ui, i)
}

@(private = "file")
disable_node :: proc(ui: ^UI, i: u32, disabled: bool) {
	if disabled {
		ui.nodes[i].flags += {.Disabled}
		ui.nodes[i].flags -= {.Active}
		if i == live(ui, ui.focused) && !list_row_yields(ui, i) do focus_lost(ui)
		// What it was doing with the pointer or its popup ends with it.
		if i == live(ui, ui.selecting) do ui.selecting = {}
		if i == live(ui, ui.sliding) do ui.sliding = {}
		if i == live(ui, ui.tracking) do track_cancel(ui)
		if i == live(ui, ui.open_dropdown) do close_dropdown(ui)
	} else {
		ui.nodes[i].flags -= {.Disabled}
	}
	if ui.spread.document && field_opts(ui, i).document != {} { // it can be selected no more, or again (spread_sync)
		ui.spread.stale = true
		ui.dirty += {.Paint}
	}
	restyle_state(ui, i, {.Disabled, .Enabled, .Active, .Read_Only, .Read_Write})
}

// Makes `node` track the pointer (on) or click as before (off): a left
// press on it, or on what it holds outside any control or clickable box,
// becomes a Pointer_Down event, and the node holds the pointer until the
// release: Pointer_Move events while it moves, Pointer_Up at the release,
// Pointer_Cancel if it loses the pointer first (pointer_down; one finger
// on a touch screen presses it at once instead of scrolling). For what
// follows the pointer: a color pad, a slider with two thumbs, a knob, a
// split pane's divider, dragging rows. Turning it off while it holds the
// pointer cancels that. With `finger_scrolls` a finger scrolls as anywhere, and only
// its tap comes, as a Pointer_Down and a Pointer_Up: for the rows of a list that
// a mouse drags.
set_track_pointer :: proc(ui: ^UI, node: Node, on: bool, finger_scrolls := false, loc := #caller_location) {
	i := index_of(ui, node, loc)
	if !on && i == live(ui, ui.tracking) do track_cancel(ui)
	set_bit(ui, i, .Tracks_Pointer, on)
	set_bit(ui, i, .Finger_Scrolls, on && finger_scrolls)
}

// Whether `node` is disabled, by itself or with something it is in.
is_disabled :: proc(ui: ^UI, node: Node, loc := #caller_location) -> bool {
	return .Disabled in ui.nodes[index_of(ui, node, loc)].flags
}

has_class :: proc(ui: ^UI, node: Node, class: string, loc := #caller_location) -> bool {
	assert(class != "" && strings.index_any(class, " \t\n") < 0, "gler: takes one class (set_classes takes several)", loc)
	for c in ui.nodes[index_of(ui, node, loc)].classes do if c == class do return true
	return false
}

// Adds or removes one class.
set_class :: proc(ui: ^UI, node: Node, class: string, on: bool, loc := #caller_location) {
	i := index_of(ui, node, loc)
	if has_class(ui, node, class, loc) == on do return
	old := ui.nodes[i].classes
	if on {
		next := make([]string, len(old) + 1, ui.allocator)
		copy(next, old)
		next[len(old)] = clone(class, ui.allocator)
		ui.nodes[i].classes = next
	} else {
		kept := 0
		for c in old do if c != class do kept += 1
		next := make([]string, kept, ui.allocator)
		j := 0
		for c in old {
			if c == class {
				delete(c, ui.allocator)
			} else {
				next[j] = c
				j += 1
			}
		}
		ui.nodes[i].classes = next
	}
	delete(old, ui.allocator)
	restyle_class(ui, i, class)
	if ui.generated.attrs && ui.has_generated do ui.dirty += {.Nodes, .Paint} // content: attr(class) reads it
}

// Adds `class` when the node lacks it, else removes it; returns whether
// the node has it now.
toggle_class :: proc(ui: ^UI, node: Node, class: string, loc := #caller_location) -> bool {
	on := !has_class(ui, node, class, loc)
	set_class(ui, node, class, on, loc)
	return on
}

// Replaces the node's classes with `classes` (space-separated, as a
// constructor's `class`). Only what the classes that came or went can
// change is restyled.
set_classes :: proc(ui: ^UI, node: Node, classes: string, loc := #caller_location) {
	i := index_of(ui, node, loc)
	fields := strings.fields(classes, context.temp_allocator)
	old := ui.nodes[i].classes
	if len(fields) == len(old) {
		same := true
		for f, k in fields do same &&= f == old[k]
		if same do return
	}
	contains :: proc(list: []string, s: string) -> bool {
		for c in list do if c == s do return true
		return false
	}
	for c in old do if !contains(fields, c) do restyle_class(ui, i, c)
	for f in fields do if !contains(old, f) do restyle_class(ui, i, f)
	next := make([]string, len(fields), ui.allocator) // before the old ones go: `classes` may be a slice of one
	for f, k in fields do next[k] = clone(f, ui.allocator)
	for c in old do delete(c, ui.allocator)
	delete(old, ui.allocator)
	ui.nodes[i].classes = next
	if ui.generated.attrs && ui.has_generated do ui.dirty += {.Nodes, .Paint} // content: attr(class) reads it
}

// Sets custom property `name` ("--" and name characters: "--value") on
// `node` to `value`, as an inline `style="--value: 40%"` would: it wins
// over what the sheets declare for it on the node (unless they declare it
// `!important`) and its descendants inherit it, so `var(--value)` in their
// rules reads it. "" (or only whitespace) removes it: the sheets' value
// shows again. The next `update` styles the node and its subtree again,
// nothing else, and lays out only when a property that moves boxes
// changed. A value that cannot be a custom property's (unbalanced
// brackets, a top-level ';' or '!', braces, an unclosed string, a var():
// set the value it would stand for) is refused and the node keeps the one
// it had: the reason is returned (in temp memory) and printed unless
// `Config.quiet`; "" when set. A value that is one but does not fit where
// `var()` puts it is reported as a sheet's is (`style_errors`). Asserts on
// a name that is not a custom property's: names are written in the
// program, values may come from its users.
set_var :: proc(ui: ^UI, node: Node, name, value: string, loc := #caller_location) -> string {
	i := index_of(ui, node, loc)
	assert(len(name) > 2 && strings.has_prefix(name, "--") && valid_id(name[2:]), "gler: set_var takes a custom property name: '--' and name characters", loc)
	toks, err := node_var_tokens(value)
	if err != "" {
		if !ui.config.quiet do fmt.eprintfln("gler: set_var %s: %s", name, err)
		return err
	}
	vars := node_ext(ui, i).vars
	at := -1
	for v, k in vars do if v.name == name do at = k
	switch {
	case len(toks) == 0:
		if at < 0 do return ""
		next: []Node_Var
		if len(vars) > 1 {
			next = make([]Node_Var, len(vars) - 1, ui.allocator)
			copy(next, vars[:at])
			copy(next[at:], vars[at + 1:])
		}
		delete(vars[at].name, ui.allocator)
		free_tokens(vars[at].value, ui.allocator)
		delete(vars, ui.allocator)
		make_ext(ui, i).vars = next
	case at >= 0:
		if same_tokens(vars[at].value, toks) do return ""
		free_tokens(vars[at].value, ui.allocator)
		vars[at].value = clone_tokens(toks, ui.allocator) // the node's own Node_Ext: it has one
	case:
		next := make([]Node_Var, len(vars) + 1, ui.allocator)
		copy(next, vars)
		next[len(vars)] = Node_Var{name = clone(name, ui.allocator), value = clone_tokens(toks, ui.allocator)}
		delete(vars, ui.allocator)
		make_ext(ui, i).vars = next
	}
	// Its custom properties change its `vars_hash`: restyle_node styles its
	// subtree again.
	mark_self(ui, i)
	return ""
}

// The tokens of a `set_var` value, whitespace around them left out, or
// why it cannot be a custom property's value.
@(private)
node_var_tokens :: proc(value: string) -> ([]css.Token, string) {
	errs := make([dynamic]css.Error, context.temp_allocator)
	all := css.tokenize(value, &errs, context.temp_allocator)
	if len(errs) > 0 do return nil, errs[0].message
	toks := all[:len(all) - 1] // the EOF
	for len(toks) > 0 && toks[0].kind == .Whitespace do toks = toks[1:]
	for len(toks) > 0 && toks[len(toks) - 1].kind == .Whitespace do toks = toks[:len(toks) - 1]
	closers := make([dynamic]css.Token_Kind, context.temp_allocator)
	for t in toks {
		#partial switch t.kind {
		case .Function:
			if t.text == "var" do return nil, "var() is not allowed in a node's custom property: set the value it stands for"
			append(&closers, css.Token_Kind.Close_Paren)
		case .Open_Paren:
			append(&closers, css.Token_Kind.Close_Paren)
		case .Open_Bracket:
			append(&closers, css.Token_Kind.Close_Bracket)
		case .Close_Paren, .Close_Bracket:
			if len(closers) == 0 || pop(&closers) != t.kind do return nil, fmt.tprintf("unexpected %s", css.token_string(t))
		case .Open_Brace, .Close_Brace:
			return nil, fmt.tprintf("unexpected %s", css.token_string(t))
		case .Semicolon:
			if len(closers) == 0 do return nil, "unexpected ';' (one value, not declarations)"
		case .Delim:
			if t.text == "!" && len(closers) == 0 do return nil, "unexpected '!' (a node's custom property is not !important)"
		}
	}
	if len(closers) > 0 do return nil, "unclosed '(' or '['"
	return toks, ""
}

// Sets the placeholder of an input, a textarea, an editable paragraph or a
// dropdown ("" for none): the hint shown while it is empty, or none of its
// options is chosen; its accessible name when it has no label.
set_placeholder :: proc(ui: ^UI, node: Node, text: string, loc := #caller_location) {
	i := index_of(ui, node, loc)
	assert(is_editor(ui, i) || ui.nodes[i].kind == .Dropdown, "gler: set_placeholder takes an input, a textarea, an editable para or a dropdown", loc)
	if node_ext(ui, i).placeholder == text do return
	had := node_ext(ui, i).placeholder != ""
	next := clone(text, ui.allocator) // before the old one goes: `text` may be a slice of it
	x := make_ext(ui, i)
	delete(x.placeholder, ui.allocator)
	x.placeholder = next
	if had != (next != "") do restyle_state(ui, i, {.Placeholder_Shown})
	mark_layout(ui, i) // a dropdown is laid out as its text, a field may be (field-sizing: content)
	ui.dirty += {.Paint}
	if ui.has_generated do ui.dirty += {.Nodes} // content: attr(placeholder) reads it
}

// Makes a button, link or clickable col or row (or a clickable list's rows)
// report `on_click` with `data`, as if built with them. A col or row
// without an action becomes clickable.
set_action :: proc(ui: ^UI, node: Node, on_click: $T, data := 0, loc := #caller_location) where intrinsics.type_is_enum(T) {
	i := index_of(ui, node, loc)
	kind := ui.nodes[i].kind
	assert(kind == .Button || kind == .Link || kind == .Col || kind == .Row || kind == .List, "gler: set_action takes a button, a link, a col, a row or a list", loc)
	action := make_action(on_click, data)
	if kind == .List {
		if st, ok := &ui.lists[i]; ok do st.action = action
		// The rows built already report it, each with its index.
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
			if .List_Row not_in ui.nodes[c].flags do continue
			was_clickable := ui.nodes[c].action.type != nil
			ui.nodes[c].action = action
			ui.nodes[c].action.data = int(ui.nodes[c].row_index)
			if !was_clickable do restyle_state(ui, c, {.Enabled, .Disabled})
		}
		ui.dirty += {.Paint}
		return
	}
	was_clickable := ui.nodes[i].action.type != nil
	ui.nodes[i].action = action
	// A col or row that becomes clickable is a control now (:enabled, a
	// button to assistive technology, the pointer cursor).
	if !was_clickable do restyle_state(ui, i, {.Enabled, .Disabled})
	ui.dirty += {.Paint}
}

// Replaces the options of a dropdown, a radio group or tabs and makes
// option `selected` current (clamped to the options; -1 leaves a dropdown or a
// radio group with none chosen). No Change event: the app did it. An open
// dropdown closes, and all its options are enabled. A group keeps the radios or tabs it has as far as the
// new options go (focus on one stays) and builds or removes the rest; tabs
// with panels keep them, so they take as many labels as they have panels.
set_options :: proc(ui: ^UI, node: Node, options: []string, selected: int, loc := #caller_location) {
	i := index_of(ui, node, loc)
	kind := ui.nodes[i].kind
	assert(kind == .Dropdown || is_choice_group(kind), "gler: set_options takes a dropdown, a radio group or tabs", loc)
	if kind == .Tabs {
		panels := 0
		for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do if ui.nodes[c].kind == .Tab_Panel do panels += 1
		fmt.assertf(panels == 0 || panels == len(options), "gler: tabs need one label per panel (%d labels, %d panels)", len(options), panels, loc = loc)
	}
	if i == live(ui, ui.open_dropdown) do close_dropdown(ui)
	next := make([]string, len(options), ui.allocator) // before the old ones go: `options` may hold them
	for o, k in options do next[k] = clone(o, ui.allocator)
	x := make_ext(ui, i)
	for o in x.options do delete(o, ui.allocator)
	delete(x.options, ui.allocator)
	x.options = next
	delete(x.options_off, ui.allocator)
	x.options_off = nil
	lowest := lowest_choice(kind)
	if is_choice_group(kind) {
		items := items_parent(ui, i)
		item_kind := Kind.Radio if kind == .Radio_Group else .Tab
		k := 0
		for c := ui.nodes[items].first_child; c != 0; {
			after := ui.nodes[c].next_sibling
			if ui.nodes[c].kind == item_kind {
				if k < len(next) {
					set_node_text(ui, c, next[k])
					set_disabled(ui, handle(ui, c), false)
				} else {
					drop_subtree(ui, c)
				}
				k += 1
			}
			c = after
		}
		for ; k < len(next); k += 1 do build(ui, items, Desc{kind = item_kind, text = next[k]})
		restyle_children(ui, items)
	}
	if len(next) == 0 {
		// Nothing to choose: as built without options.
		hinted := dropdown_hint(ui, i) != ""
		make_ext(ui, i).selected = i32(lowest)
		if hinted != (dropdown_hint(ui, i) != "") do restyle_state(ui, i, {.Placeholder_Shown})
		if ui.nodes[i].text != "" do set_node_text(ui, i, "")
		mark_layout(ui, i) // a dropdown is as wide as its widest option
	} else if is_choice_group(kind) {
		set_choice(ui, i, clamp(selected, lowest, len(next) - 1)) // the chosen item's flag, the group's text
	} else {
		set_option(ui, i, clamp(selected, lowest, len(next) - 1))
	}
	ui.dirty += {.Paint}
}

// Border box of `node` in window coordinates, as of the last `update`.
rect :: proc(ui: ^UI, node: Node, loc := #caller_location) -> Rect {
	return ui.nodes[index_of(ui, node, loc)].rect
}

// Computed style of `node`, as of the last `update`; its paddings and
// margins are the used ones (percentages resolved by layout).
// Internal: may change in any release.
computed_style :: proc(ui: ^UI, node: Node, loc := #caller_location) -> Style {
	i := index_of(ui, node, loc)
	s := ui.nodes[i].style^
	s.padding, s.margin = ui.nodes[i].edges[PADDING], ui.nodes[i].edges[MARGIN]
	return s
}

// The node's id, "" for none. The string is borrowed from the node: it stays
// valid until the node is removed; clone it to keep it longer.
node_id :: proc(ui: ^UI, node: Node, loc := #caller_location) -> string {
	return ui.nodes[index_of(ui, node, loc)].id
}

node_kind :: proc(ui: ^UI, node: Node, loc := #caller_location) -> Kind {
	return ui.nodes[index_of(ui, node, loc)].kind
}

parent :: proc(ui: ^UI, node: Node, loc := #caller_location) -> (Node, bool) {
	p := ui.nodes[index_of(ui, node, loc)].parent
	if p == 0 do return {}, false
	return handle(ui, p), true
}

// Children of `node` in order, as a slice allocated with `allocator`: the temp
// allocator by default (a view for the handler at hand, not to keep).
children :: proc(ui: ^UI, node: Node, allocator := context.temp_allocator, loc := #caller_location) -> []Node {
	i := index_of(ui, node, loc)
	out := make([dynamic]Node, allocator)
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do if !is_generated(ui, c) do append(&out, handle(ui, c))
	return out[:]
}

@(private)
handle :: #force_inline proc(ui: ^UI, i: u32) -> Node {
	return Node{i, ui.nodes[i].gen}
}

// The index of the node `n` holds, 0 when it holds none ({}) or its node
// was removed since (`remove_subtree` bumps the slot's `gen`): what the UI
// keeps of a node across changes (focus, the press, the open dropdown ...)
// is a handle, so a removed node's slot, reused, is never taken for it.
@(private)
live :: #force_inline proc(ui: ^UI, n: Node) -> u32 {
	return n.index if n.index != 0 && ui.nodes[n.index].gen == n.gen else 0
}

@(private)
index_of :: proc(ui: ^UI, node: Node, loc := #caller_location) -> u32 {
	if !is_valid(ui, node) do fmt.panicf("gler: stale or invalid node handle %v", node, loc = loc)
	return node.index
}

@(private)
alloc_node :: proc(ui: ^UI, kind: Kind) -> u32 {
	i: u32
	if n := len(ui.free_list); n > 0 {
		i = ui.free_list[n - 1]
		pop(&ui.free_list)
	} else {
		append_soa(&ui.nodes, Node_Data{gen = ui.gen_base, style = &NO_STYLE.style})
		i = u32(len(ui.nodes) - 1)
	}
	gen := ui.nodes[i].gen
	ui.nodes[i] = Node_Data{gen = gen, kind = kind, flags = {.Alive}, style = &NO_STYLE.style}
	stacking_sync(ui, i)
	if is_field(kind) do append(&ui.field_nodes, handle(ui, i))
	return i
}

// Whether `id` can be a node's id: CSS name characters only (ASCII letters,
// digits, '-', '_', and any non-ASCII character), so `#id` selects it and a
// node key (`#id/kind[n]`) never reads as another node's (an id holding a
// '/' would).
@(private)
valid_id :: proc(id: string) -> bool {
	for c in transmute([]u8)id {
		switch c {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '-', '_', 0x80 ..= 0xff:
		case: return false
		}
	}
	return true
}

// Ids Gler gives the window's title bar and its parts (titlebar.odin) and the
// menu of a held finger (touch_hold.odin):
// an app's node with one would be styled as the bar and clicked as its
// buttons (`click #window-close`).
@(private)
reserved_id :: proc(id: string) -> bool {
	return id == "titlebar" || strings.has_prefix(id, "window-")
}

// Gives node `i`, which has none, the id `id`.
@(private)
set_node_id :: proc(ui: ^UI, i: u32, id: string, loc := #caller_location) {
	if _, exists := ui.ids[id]; exists do fmt.panicf("gler: duplicate node id %q", id, loc = loc)
	if !valid_id(id) do fmt.panicf("gler: node id %q: use letters, digits, '-' and '_' (an id is matched as #id by CSS selectors and starts node keys such as #id/button[0])", id, loc = loc)
	ui.nodes[i].id = clone(id, ui.allocator)
	ui.ids[ui.nodes[i].id] = i
}

// Builds `desc` for the app (mount, add, insert_*): the node goes before
// `before` (0: last), and `labelled_by` ids are resolved once the whole
// subtree is built, so a control can name a label built after it.
@(private)
build_desc :: proc(ui: ^UI, parent: u32, desc: Desc, before: u32, loc := #caller_location) -> u32 {
	mounting := len(ui.mounting) // more than 0 in a widget's on_mount
	i := build(ui, parent, desc, before, loc)
	for k := 0; k < len(ui.unbuilt); k += 1 {
		u := ui.unbuilt[k]
		for child in u.children do build(ui, u.parent, child, loc = loc)
	}
	clear(&ui.unbuilt)
	for r in ui.label_refs {
		l, ok := ui.ids[r.id]
		if !ok do fmt.panicf("gler: %s %q: no node has that id", "described_by" if r.describes else "labelled_by", r.id, loc = loc)
		if r.describes do make_ext(ui, r.node).a11y.described_by = handle(ui, l)
		else do ui.nodes[r.node].labelled_by = handle(ui, l)
	}
	clear(&ui.label_refs)
	if len(ui.mounting) > mounting do widgets_mounted(ui, mounting, loc)
	return i
}

// A node built with `labelled_by`, named by the node with id `id`: resolved
// once its subtree is built (build_desc).
@(private)
Label_Ref :: struct {
	node:      u32,
	id:        string, // the Desc's: valid while it is being built
	describes: bool,   // `described_by`
}

// How deep the tree nests at most (the window is at 0; what Gler builds in
// a control may go a few deeper). Every walk over the tree recurses, on as
// little stack as a thread gets (1 MB on Windows). What an app nests deeper
// goes beside its parent, last, instead of into it, as browsers do parsing
// HTML; check_usability says so (.Too_Deep).
@(private)
MAX_DEPTH :: 200

@(private)
depth_of :: proc(ui: ^UI, i: u32) -> (depth: int) {
	for a := ui.nodes[i].parent; a != 0; a = ui.nodes[a].parent do depth += 1
	return
}

// Where a child for `parent` goes: there, or, too deep, in the nearest box
// above that is not.
@(private)
nest_in :: proc(ui: ^UI, parent: u32) -> (p: u32, moved: bool) {
	depth := depth_of(ui, parent)
	if depth < MAX_DEPTH || !holds_app_children(ui, parent) do return parent, false
	p = parent
	for (.List_Row not_in ui.nodes[p].flags) && (depth >= MAX_DEPTH || !holds_app_children(ui, p)) {
		p = ui.nodes[p].parent
		depth -= 1
	}
	return p, p != parent
}

// Takes what is nested too deep in node `i`, just moved, out of its parents.
@(private)
unnest :: proc(ui: ^UI, i: u32) {
	Entry :: struct {
		node:  u32,
		depth: int,
	}
	todo := make([dynamic]Entry, context.temp_allocator)
	append(&todo, Entry{i, depth_of(ui, i)})
	for len(todo) > 0 {
		e := pop(&todo)
		n := e.node
		if p, deep := nest_in(ui, ui.nodes[n].parent); e.depth > MAX_DEPTH && deep && !gler_built(ui, n) && !is_span(ui.nodes[n].kind) {
			ui.too_deep = handle(ui, n)
			mark_layout(ui, ui.nodes[n].parent)
			detach(ui, n)
			append_child(ui, p, n)
			disabled_sync(ui, n)
			mark_layout(ui, p)
			mark_layout_subtree(ui, n) // (it may be beside `i`, not in it)
			mark_restyle(ui, n)
			e.depth = depth_of(ui, n)
		}
		for c := ui.nodes[n].last_child; c != 0; c = ui.nodes[c].prev_sibling do append(&todo, Entry{c, e.depth + 1})
	}
}

// Children a build that already recursed MAX_DEPTH deep leaves to
// build_desc, for `parent`.
@(private)
Unbuilt :: struct {
	parent:   u32,
	children: []Desc,
}

@(private)
build :: proc(ui: ^UI, parent: u32, desc: Desc, before: u32 = 0, loc := #caller_location) -> u32 {
	parent, before, too_deep := parent, before, false
	if !is_span(desc.kind) && desc.kind != .Option {
		if parent, too_deep = nest_in(ui, parent); too_deep do before = 0
	}
	if is_span(desc.kind) {
		if ui.nodes[parent].kind != .Text do fmt.panicf("gler: the %s %q goes in a paragraph, not in %s: gler.para(children = {...})", KIND_NAMES[desc.kind], desc.text, node_key(ui, parent), loc = loc)
		selection_text_changed(ui, parent) // the offsets of both are in the paragraph's text
		highlights_free(ui, parent)
	}
	i := alloc_node(ui, desc.kind)
	if too_deep do ui.too_deep = handle(ui, i)
	if desc.id != "" {
		if reserved_id(desc.id) do fmt.panicf("gler: node id %q is the window's (its title bar is #titlebar and its parts #window-*): pick another", desc.id, loc = loc)
		set_node_id(ui, i, desc.id, loc)
	}
	if desc.class != "" {
		fields := strings.fields(desc.class, context.temp_allocator)
		classes := make([]string, len(fields), ui.allocator)
		for f, k in fields do classes[k] = clone(f, ui.allocator)
		ui.nodes[i].classes = classes
	}
	ui.nodes[i].text = clone(desc.text, ui.allocator)
	if desc.placeholder != "" do make_ext(ui, i).placeholder = clone(desc.placeholder, ui.allocator)
	if desc.lang != "" do make_ext(ui, i).lang = clone(desc.lang, ui.allocator)
	ui.nodes[i].tooltip = clone(desc.tooltip, ui.allocator)
	ui.nodes[i].label = clone(desc.label, ui.allocator)
	if desc.labelled_by != "" || desc.described_by != "" {
		if ui.label_refs == nil do ui.label_refs = make([dynamic]Label_Ref, ui.allocator)
		if desc.labelled_by != "" do append(&ui.label_refs, Label_Ref{node = i, id = desc.labelled_by})
		if desc.described_by != "" do append(&ui.label_refs, Label_Ref{node = i, id = desc.described_by, describes = true})
	}
	ui.nodes[i].caret = i32(len(desc.text))
	ui.nodes[i].anchor = ui.nodes[i].caret
	if desc.kind != .List do ui.nodes[i].action = desc.action // a list's belongs to its rows
	set_bit(ui, i, .Disabled_Self, desc.disabled)
	if desc.disabled || .Disabled in ui.nodes[parent].flags do ui.nodes[i].flags += {.Disabled}
	field_opts_init(ui, i, desc)
	a11y_init(ui, i, desc)
	if desc.checked && (has_indicator(desc.kind) || desc.kind == .Tab || desc.kind == .Tab_Panel) do ui.nodes[i].flags += {.Checked}
	if desc.kind == .Image do ui.nodes[i].image = lookup_image(ui, desc.text, retry = true)
	if (desc.kind == .Dropdown || is_choice_group(desc.kind)) && len(desc.options) > 0 {
		options := make([]string, len(desc.options), ui.allocator)
		for o, k in desc.options do options[k] = clone(o, ui.allocator)
		sel := clamp(desc.selected, lowest_choice(desc.kind), len(options) - 1)
		x := make_ext(ui, i)
		x.options = options
		x.selected = i32(sel)
		delete(ui.nodes[i].text, ui.allocator)
		ui.nodes[i].text = clone(options[sel], ui.allocator) if sel >= 0 else ""
	} else if desc.kind == .Radio_Group || desc.kind == .Dropdown {
		make_ext(ui, i).selected = -1 // no options: none chosen
	}
	if desc.light_dismiss {
		assert(desc.kind == .Dialog, "gler: light_dismiss is for dialogs (popovers have it)")
		make_ext(ui, i).light_dismiss = true
	}
	if desc.kind == .Slider {
		x := make_ext(ui, i)
		x.range = {desc.min, max(desc.min, desc.max)}
		x.step = max(desc.step, 0)
		x.value = snap_value(ui, i, desc.value)
		delete(ui.nodes[i].text, ui.allocator)
		ui.nodes[i].text = format_value(ui, i, ui.allocator)
	}
	if desc.kind == .List {
		ui.lists[i] = List_State{count = max(desc.count, 0), row_height = max(desc.row_height, 1), action = desc.action, options = desc.list_options}
		list_sync(ui, &ui.lists[i])
	}
	link_child(ui, parent, i, before)
	#partial switch desc.kind {
	case .Radio_Group: build_radios(ui, i, desc)
	case .Tabs:        build_tabs(ui, i, desc)
	case:
		if ui.building >= MAX_DEPTH && len(desc.children) > 0 {
			append(&ui.unbuilt, Unbuilt{i, slice.clone(desc.children, context.temp_allocator)}) // (they may be on a caller's stack)
			break
		}
		ui.building += 1
		for child in desc.children do build(ui, i, child, loc = loc)
		ui.building -= 1
	}
	if desc.editable {
		assert(desc.kind == .Text, "gler: only a para (text node) is editable")
		set_editable(ui, handle(ui, i), true)
	}
	mark_restyle(ui, i) // a new subtree: styled whole
	// It may change what its siblings match (:last-child, `+` ...), and its
	// parent is no longer :empty.
	restyle_children(ui, parent)
	mark_layout(ui, i)
	if desc.ref != nil do desc.ref^ = handle(ui, i)
	if desc.widget != nil do widget_attach(ui, i, desc.widget) // its state's `ref`s are filled in now
	return i
}

// Links `child` into `parent` right before `before`, or last (append_child)
// when `before` is 0.
@(private)
link_child :: proc(ui: ^UI, parent, child, before: u32) {
	if before == 0 {
		append_child(ui, parent, child)
		return
	}
	lay_set(ui, child, {.Ink})
	ui.tree_gen += 1
	prev := ui.nodes[before].prev_sibling
	ui.nodes[child].parent = parent
	ui.nodes[child].prev_sibling = prev
	ui.nodes[child].next_sibling = before
	ui.nodes[before].prev_sibling = child
	if prev != 0 {
		ui.nodes[prev].next_sibling = child
	} else {
		ui.nodes[parent].first_child = child
	}
}

// Links `child` as the last child of `parent`, before a generated ::after
// box (which stays last).
@(private)
append_child :: proc(ui: ^UI, parent, child: u32) {
	lay_set(ui, child, {.Ink}) // scrolled and inked with its new parent
	ui.tree_gen += 1
	if after := node_ext(ui, parent).gen_node[1]; after != 0 && after != child {
		prev := ui.nodes[after].prev_sibling
		ui.nodes[child].parent = parent
		ui.nodes[child].prev_sibling = prev
		ui.nodes[child].next_sibling = after
		ui.nodes[after].prev_sibling = child
		if prev != 0 {
			ui.nodes[prev].next_sibling = child
		} else {
			ui.nodes[parent].first_child = child
		}
		return
	}
	ui.nodes[child].parent = parent
	last := ui.nodes[parent].last_child
	ui.nodes[child].prev_sibling = last
	ui.nodes[child].next_sibling = 0
	if last != 0 {
		ui.nodes[last].next_sibling = child
	} else {
		ui.nodes[parent].first_child = child
	}
	ui.nodes[parent].last_child = child
}

// Links `child` as the first child of `parent`.
@(private)
prepend_child :: proc(ui: ^UI, parent, child: u32) {
	lay_set(ui, child, {.Ink})
	ui.tree_gen += 1
	first := ui.nodes[parent].first_child
	ui.nodes[child].parent = parent
	ui.nodes[child].prev_sibling = 0
	ui.nodes[child].next_sibling = first
	if first != 0 {
		ui.nodes[first].prev_sibling = child
	} else {
		ui.nodes[parent].last_child = child
	}
	ui.nodes[parent].first_child = child
}

@(private)
detach :: proc(ui: ^UI, i: u32) {
	// What scrolls no longer reaches to it, nor to boxes in it that are
	// placed against one above it.
	// (Nor does one whose parent is no container: a mark on that says text.)
	p := ui.nodes[i].parent
	if .Out_Below in ui.nodes[i].bits || out_of_flow(ui.nodes[i].style) || (!is_container(ui.nodes[p].kind) && !is_span(ui.nodes[i].kind)) do ui.scroll_whole = true
	ui.tree_gen += 1
	prev := ui.nodes[i].prev_sibling
	next := ui.nodes[i].next_sibling
	if prev != 0 {
		ui.nodes[prev].next_sibling = next
	} else {
		ui.nodes[p].first_child = next
	}
	if next != 0 {
		ui.nodes[next].prev_sibling = prev
	} else {
		ui.nodes[p].last_child = prev
	}
	ui.nodes[i].parent = 0
	ui.nodes[i].prev_sibling = 0
	ui.nodes[i].next_sibling = 0
}

// Frees node `i` and its subtree (detached by `drop_subtree`). What the UI
// holds of a node by handle (focus, the selection, a press or drag, the
// title bar, the tooltip ...) lets go by itself when its `gen` moves on
// (`live`); only what its going does is done here: dropping its dialog,
// popover and events, hiding the tooltip it owns, and freeing what it holds
// (`free_node_data`, side tables).
@(private)
remove_subtree :: proc(ui: ^UI, i: u32) {
	c := ui.nodes[i].first_child
	for c != 0 {
		next := ui.nodes[c].next_sibling
		remove_subtree(ui, c)
		c = next
	}
	if i == live(ui, ui.focused) do blur(ui)
	if .Open in ui.nodes[i].flags do forget_modal(ui, i)
	if len(ui.popovers) > 0 do forget_popover(ui, i)
	if i == live(ui, ui.tip_owner) do hide_tooltip(ui)
	free_node_data(ui, i)
	ui.nodes[i].flags = {}
	ui.nodes[i].gen += 1
	append(&ui.free_list, i)
}

// Events the app has not been handed yet that report on a node (its action,
// change, submit, close or a list row's fill) go with it: they would carry a
// stale handle. One look at the queue for all the nodes of a removal. Key events stay: they are keys pressed, not reports on a
// node; so does a Pointer_Cancel: the app ends the drag it began with the
// handle it got (`is_valid` tells it the node went); so does a Select, which tells
// that the selection ended with the node; and so does what a widget
// raised before it removed itself. With `row`, those about it and what is in
// it go too: it is to be another row.
@(private)
drop_stale_events :: proc(ui: ^UI, row: u32 = 0) {
	kept := 0
	for ev, k in ui.events {
		gone := ev.node != {} && (!is_valid(ui, ev.node) || (row != 0 && is_ancestor_or_self(ui, row, ev.node.index)))
		if gone && event_goes_with_node(ev) {
			free_event(ui, ev)
			continue
		}
		if kept < k do ui.events[kept] = ev
		kept += 1
	}
	resize(&ui.events, kept)
}

// Whether `ev` reports on its node, and goes when that does
// (drop_stale_events).
@(private)
event_goes_with_node :: proc(ev: Event) -> bool {
	return ev.kind != .Key && ev.kind != .Pointer_Cancel && ev.kind != .Select && ev.source != .Widget
}

@(private)
free_node_data :: proc(ui: ^UI, i: u32) {
	// Side tables keyed by the node's index.
	if ui.scroll_rest != nil do delete_key(&ui.scroll_rest, i)
	if len(ui.fields) > 0 do delete_key(&ui.fields, i)
	highlights_free(ui, i)
	history_free(ui, i)
	if ui.nodes[i].kind == .List do list_forget(ui, i)
	if len(ui.anim_base) > 0 do delete_key(&ui.anim_base, i)
	if ui.nodes[i].id != "" do delete_key(&ui.ids, ui.nodes[i].id)
	delete(ui.nodes[i].id, ui.allocator)
	delete(ui.nodes[i].text, ui.allocator)
	free_ext(ui, i)
	delete(ui.nodes[i].tooltip, ui.allocator)
	delete(ui.nodes[i].label, ui.allocator)
	for c in ui.nodes[i].classes do delete(c, ui.allocator)
	delete(ui.nodes[i].classes, ui.allocator)
	ui.nodes[i].id = ""
	ui.nodes[i].text = ""
	ui.nodes[i].tooltip = ""
	ui.nodes[i].label = ""
	delete(ui.nodes[i].wrap_memo, ui.allocator)
	ui.nodes[i].wrap_memo = ""
	ui.nodes[i].classes = nil
	delete(pseudo_entries(ui, i), ui.allocator)
	style_drop(ui, i)
	ui.nodes[i].pseudo, ui.nodes[i].pseudo_els = nil, {}
	ui.nodes[i].bits -= {.Gen_Inline_Before, .Gen_Inline_After}
}

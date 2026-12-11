package skald

import "core:fmt"
import "core:strings"
import css "css"
import raster "raster"

// Handle to a node. A handle to a removed node is stale; using it asserts.
Node :: struct {
	index: u32,
	gen:   u32,
}

Node_Flag :: enum u8 {
	Alive,
	Disabled,
	Hover,
	Active,
	Focus,
	Focus_Visible, // focused from the keyboard (or any focused input), like :focus-visible
	Checked,       // checkboxes and toggles
	Popup,         // an open dropdown's popup
	Open,          // an open dialog (:open)
	List_Row,      // a row a virtual list built (row_index is its index)
	Generated,     // a ::before or ::after box (generated.odin)
}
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
	style:        Style,
	rect:         Rect,   // border box in window coordinates
	fit:          [2]f32, // preferred border-box size (explicit sizes applied)
	content_fit:  [2]f32, // border-box size from content alone
	text_size:    [2]f32, // laid-out text: widest line, lines × line height
	line_first:   u32,    // the node's lines in ui.lines (text, buttons, textareas)
	line_count:   u32,
	text_faces:   [MAX_FONT_LIST - 1]u16, // fallback faces its text uses (face + 1; 0 ends), set by wrap_node
	clamped:      bool, // line-clamp cut its lines: the last one ends in "…"
	// Generated content (generated.odin): ::before and ::after as inline
	// runs of its text (runs.odin), or as nodes of their own.
	gen_text:     [2]string,
	gen_inline:   [2]bool,
	gen_node:     [2]u32,
	// Fields (inputs, textareas): the value is `text`. Caret and anchor are
	// byte offsets at rune boundaries; the selection runs between them.
	placeholder:  string,
	tooltip:      string, // shown after the pointer rests on the node (tooltip.odin)
	label:        string, // its accessible name, when set (a11y.odin)
	labelled_by:  Node,   // the node whose shown text names it, when `label` is empty (a11y.odin)
	caret:        i32,
	anchor:       i32,
	text_scroll:  [2]f32, // logical px the text is scrolled by (inputs: x, textareas: y)
	resized:      [2]f32, // border-box size the user dragged it to (CSS resize), 0 = none
	// Scroll containers (overflow other than visible): offset of the content
	// and how far it can go, in logical px.
	scroll:       [2]f32,
	scroll_max:   [2]f32,
	scrolled:     [2]f32, // how far scrolling moved this node (its clip chain's scroll)
	options:      []string, // dropdowns
	selected:     i32,      // dropdowns: index of the current option
	row_index:    i32,      // list rows: the row's index in its list
	flex_line:    u16,      // its line in a wrapping flex container (flexwrap.odin)
	grid_area:    [2][2]i32, // its grid tracks [columns, rows][start, end) (grid.odin)
	grid_tracks:  [2]i32,    // a grid container's track counts
	grid_before:  [2]int,    // ...and implicit tracks before line 1
	value:        f64,      // sliders (`text` holds it formatted)
	range:        [2]f64,   // sliders: min, max
	step:         f64,      // sliders: 0 = any value
	image:        ^raster.Image, // images: owned by the UI's image table
	styled:       bool, // has had a style pass (transitions need a before-change style)
	transitions:  u16,  // transitions running on it
	animations:   u8,   // CSS animations it has (animation.odin)
	animating:    u8,   // ...of them still moving (not paused or over)
	animated:     Prop_Set, // properties its animations set in the last style pass
	pseudo:       ^Pseudo_Styles, // its pseudo-elements' styles (cascade.odin), nil when none
	// A value from its parent's style through `inherit` (of a property that
	// does not inherit by default): in its own rules or keyframes, or in
	// its pseudo-elements' rules (from its own style). An animation tick
	// then restyles the parent, or the node, with its subtree.
	inherits:        bool,
	pseudo_inherits: bool,
	restyle:       bool, // its subtree's styles must be recomputed
	restyle_below: bool, // some descendant has `restyle`
	ink:           Rect, // what it and its descendants may paint (layout.odin), for culling
}

root :: proc(ui: ^UI) -> Node {
	return handle(ui, ui.root)
}

valid :: proc(ui: ^UI, node: Node) -> bool {
	i := node.index
	return i != 0 && int(i) < len(ui.nodes) && ui.nodes[i].gen == node.gen && .Alive in ui.nodes[i].flags
}

// Returns the node with `id`. Asserts that it exists; use `try_find` when it may not.
find :: proc(ui: ^UI, id: string, loc := #caller_location) -> Node {
	node, ok := try_find(ui, id)
	if !ok do fmt.panicf("skald: no node with id %q", id, loc = loc)
	return node
}

try_find :: proc(ui: ^UI, id: string) -> (Node, bool) {
	i, ok := ui.ids[id]
	if !ok do return {}, false
	return handle(ui, i), true
}

// Builds `desc` as the last child of the window.
mount :: proc(ui: ^UI, desc: Desc) -> Node {
	return handle(ui, build(ui, ui.root, desc))
}

// Builds `desc` as the last child of `parent`.
add :: proc(ui: ^UI, parent: Node, desc: Desc, loc := #caller_location) -> Node {
	p := index_of(ui, parent, loc)
	return handle(ui, build(ui, p, desc))
}

// Removes `node` and its whole subtree. Handles to them become stale.
remove :: proc(ui: ^UI, node: Node, loc := #caller_location) {
	i := index_of(ui, node, loc)
	assert(i != ui.root, "skald: cannot remove the root", loc)
	remove_node(ui, i)
}

// Detaches node `i` and frees its subtree, restyling what its going changes.
@(private)
remove_node :: proc(ui: ^UI, i: u32) {
	prev, next, parent := ui.nodes[i].prev_sibling, ui.nodes[i].next_sibling, ui.nodes[i].parent
	detach(ui, i)
	remove_subtree(ui, i)
	// The siblings may become :first-child or :last-child (the parent :empty).
	restyle(ui, prev, structural = true)
	restyle(ui, next, structural = true)
	if .Children in ui.selector_reach do restyle(ui, parent, structural = true)
	ui.dirty += {.Layout, .Paint}
}

// Marks node `i`'s subtree for restyling: something its selectors read
// changed (a class, a state, its children). The next `update` recomputes
// those styles only, and layout only if they changed what layout reads.
// When sheets have selectors that read siblings (`+`, `~`, :nth-*) or
// children (:empty), the parent's subtree is restyled instead; with
// :has(), the whole tree.
@(private)
restyle :: proc(ui: ^UI, i: u32, structural := false) {
	if i == 0 do return
	// A state or class change reaches siblings only through `+`, `~` and
	// :nth-child(of S); adding or removing nodes (`structural`) also moves
	// :nth-* positions and :empty.
	widen := css.Selector_Reaches{.Siblings, .Positions, .Children} if structural else {.Siblings}
	r := i
	if .Has in ui.selector_reach {
		r = ui.root
	} else if ui.selector_reach & widen != {} && ui.nodes[i].parent != 0 {
		r = ui.nodes[i].parent
	}
	mark_restyle(ui, r)
}

// Marks subtree `i` for restyling without widening it to what selectors read:
// for a change no selector can see (the clock moving an animation).
@(private)
mark_restyle :: proc(ui: ^UI, i: u32) {
	ui.nodes[i].restyle = true
	for a := ui.nodes[i].parent; a != 0 && !ui.nodes[a].restyle_below; a = ui.nodes[a].parent {
		ui.nodes[a].restyle_below = true
	}
	ui.dirty += {.Nodes, .Paint}
}

set_text :: proc(ui: ^UI, node: Node, text: string, loc := #caller_location) {
	i := index_of(ui, node, loc)
	if ui.nodes[i].text == text do return
	if i == ui.selected do clear_text_selection(ui)
	was_empty := ui.nodes[i].text == ""
	delete(ui.nodes[i].text, ui.allocator)
	ui.nodes[i].text = clone(text, ui.allocator)
	ui.dirty += {.Layout, .Paint}
	if was_empty != (text == "") && .Children in ui.selector_reach do restyle(ui, i) // :empty
	if ui.nodes[i].kind == .Image do ui.nodes[i].image = lookup_image(ui, text) // the text is its source
	if is_field(ui.nodes[i].kind) {
		// The app replaced the value: the caret goes to the end, undo starts over.
		ui.nodes[i].caret = i32(len(ui.nodes[i].text))
		ui.nodes[i].anchor = ui.nodes[i].caret
		if i == ui.focused do clear_undo(ui)
		restyle(ui, i) // :placeholder-shown
	}
}

// The node's text: an input's value, a button's or text's content, the shown
// option of a dropdown or radio group, a slider's formatted value. The string
// is borrowed from the node: it stays valid until the node's text next
// changes (`set_text`, typing, undo, a choice, `remove`), so `strings.clone`
// it to keep it past the event being handled.
get_text :: proc(ui: ^UI, node: Node, loc := #caller_location) -> string {
	return ui.nodes[index_of(ui, node, loc)].text
}

// Whether a checkbox or toggle is checked.
checked :: proc(ui: ^UI, node: Node, loc := #caller_location) -> bool {
	return .Checked in ui.nodes[index_of(ui, node, loc)].flags
}

// Checks or unchecks a checkbox or toggle (no Change event: the app did it).
set_checked :: proc(ui: ^UI, node: Node, on: bool, loc := #caller_location) {
	i := index_of(ui, node, loc)
	if (.Checked in ui.nodes[i].flags) == on do return
	if on {
		ui.nodes[i].flags += {.Checked}
	} else {
		ui.nodes[i].flags -= {.Checked}
	}
	restyle(ui, i)
}

set_disabled :: proc(ui: ^UI, node: Node, disabled: bool, loc := #caller_location) {
	i := index_of(ui, node, loc)
	if (.Disabled in ui.nodes[i].flags) == disabled do return
	if disabled {
		ui.nodes[i].flags += {.Disabled}
		ui.nodes[i].flags -= {.Active}
		if i == ui.focused do blur(ui)
	} else {
		ui.nodes[i].flags -= {.Disabled}
	}
	restyle(ui, i)
}

is_disabled :: proc(ui: ^UI, node: Node, loc := #caller_location) -> bool {
	return .Disabled in ui.nodes[index_of(ui, node, loc)].flags
}

has_class :: proc(ui: ^UI, node: Node, class: string, loc := #caller_location) -> bool {
	for c in ui.nodes[index_of(ui, node, loc)].classes do if c == class do return true
	return false
}

// Adds or removes one class.
set_class :: proc(ui: ^UI, node: Node, class: string, on: bool, loc := #caller_location) {
	i := index_of(ui, node, loc)
	if has_class(ui, node, class) == on do return
	old := ui.nodes[i].classes
	if on {
		next := make([]string, len(old) + 1, ui.allocator)
		copy(next, old)
		next[len(old)] = clone(class, ui.allocator)
		ui.nodes[i].classes = next
	} else {
		next := make([]string, len(old) - 1, ui.allocator)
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
	restyle(ui, i)
}

// Border box of `node` in window coordinates, as of the last `update`.
rect :: proc(ui: ^UI, node: Node, loc := #caller_location) -> Rect {
	return ui.nodes[index_of(ui, node, loc)].rect
}

// Computed style of `node`, as of the last `update`.
computed_style :: proc(ui: ^UI, node: Node, loc := #caller_location) -> Style {
	return ui.nodes[index_of(ui, node, loc)].style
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

@(private)
index_of :: proc(ui: ^UI, node: Node, loc := #caller_location) -> u32 {
	if !valid(ui, node) do fmt.panicf("skald: stale or invalid node handle %v", node, loc = loc)
	return node.index
}

@(private)
alloc_node :: proc(ui: ^UI, kind: Kind) -> u32 {
	i: u32
	if n := len(ui.free_list); n > 0 {
		i = ui.free_list[n - 1]
		pop(&ui.free_list)
	} else {
		append_soa(&ui.nodes, Node_Data{})
		i = u32(len(ui.nodes) - 1)
	}
	gen := ui.nodes[i].gen
	ui.nodes[i] = Node_Data{gen = gen, kind = kind, flags = {.Alive}}
	return i
}

@(private)
build :: proc(ui: ^UI, parent: u32, desc: Desc) -> u32 {
	i := alloc_node(ui, desc.kind)
	if desc.id != "" {
		if _, exists := ui.ids[desc.id]; exists do fmt.panicf("skald: duplicate node id %q", desc.id)
		ui.nodes[i].id = clone(desc.id, ui.allocator)
		ui.ids[ui.nodes[i].id] = i
	}
	if desc.class != "" {
		fields := strings.fields(desc.class, context.temp_allocator)
		classes := make([]string, len(fields), ui.allocator)
		for f, k in fields do classes[k] = clone(f, ui.allocator)
		ui.nodes[i].classes = classes
	}
	ui.nodes[i].text = clone(desc.text, ui.allocator)
	ui.nodes[i].placeholder = clone(desc.placeholder, ui.allocator)
	ui.nodes[i].tooltip = clone(desc.tooltip, ui.allocator)
	ui.nodes[i].label = clone(desc.label, ui.allocator)
	ui.nodes[i].caret = i32(len(desc.text))
	ui.nodes[i].anchor = ui.nodes[i].caret
	if desc.kind != .List do ui.nodes[i].action = desc.action // a list's belongs to its rows
	if desc.disabled do ui.nodes[i].flags += {.Disabled}
	if desc.checked && (has_indicator(desc.kind) || desc.kind == .Tab || desc.kind == .Tab_Panel) do ui.nodes[i].flags += {.Checked}
	if desc.kind == .Image do ui.nodes[i].image = lookup_image(ui, desc.text)
	if (desc.kind == .Dropdown || is_choice_group(desc.kind)) && len(desc.options) > 0 {
		options := make([]string, len(desc.options), ui.allocator)
		for o, k in desc.options do options[k] = clone(o, ui.allocator)
		ui.nodes[i].options = options
		sel := clamp(desc.selected, -1 if desc.kind == .Radio_Group else 0, len(options) - 1)
		ui.nodes[i].selected = i32(sel)
		delete(ui.nodes[i].text, ui.allocator)
		ui.nodes[i].text = clone(options[sel], ui.allocator) if sel >= 0 else ""
	}
	if desc.kind == .Slider {
		ui.nodes[i].range = {desc.min, max(desc.min, desc.max)}
		ui.nodes[i].step = max(desc.step, 0)
		ui.nodes[i].value = snap_value(ui, i, desc.value)
		delete(ui.nodes[i].text, ui.allocator)
		ui.nodes[i].text = format_value(ui, i, ui.allocator)
	}
	if desc.kind == .List do ui.lists[i] = List_State{count = max(desc.count, 0), row_height = max(desc.row_height, 1), action = desc.action}
	append_child(ui, parent, i)
	#partial switch desc.kind {
	case .Radio_Group: build_radios(ui, i, desc)
	case .Tabs:        build_tabs(ui, i, desc)
	case:              for child in desc.children do build(ui, i, child)
	}
	restyle(ui, i, structural = true)
	restyle(ui, ui.nodes[i].prev_sibling, structural = true) // no longer :last-child
	// The parent is no longer :empty: that reaches its siblings (`+`, `~`).
	if .Children in ui.selector_reach do restyle(ui, parent, structural = true)
	ui.dirty += {.Layout}
	return i
}

// Links `child` as the last child of `parent`, before a generated ::after
// box (which stays last).
@(private)
append_child :: proc(ui: ^UI, parent, child: u32) {
	if after := ui.nodes[parent].gen_node[1]; after != 0 && after != child {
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
	p := ui.nodes[i].parent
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

@(private)
remove_subtree :: proc(ui: ^UI, i: u32) {
	// An open dropdown's popup is one of its children: close it first, while
	// the tree is whole, rather than when the focus leaves below.
	if i == ui.open_dropdown do close_dropdown(ui)
	c := ui.nodes[i].first_child
	for c != 0 {
		next := ui.nodes[c].next_sibling
		remove_subtree(ui, c)
		c = next
	}
	if i == ui.focused do blur(ui)
	if i == ui.selected do ui.selected = 0
	if i == ui.selecting do ui.selecting = 0
	if i == ui.sliding do ui.sliding = 0
	// A press, drag or resize in progress ends with its node: the index goes
	// to the next node built, which the gesture must not act on.
	if i == ui.pressed do ui.pressed = 0
	if i == ui.scroll_drag.node do ui.scroll_drag = {}
	if i == ui.resizing.node do ui.resizing = {}
	if i == ui.titlebar do ui.titlebar = 0
	if i == ui.caret_key.node do ui.caret_key = {}
	if i == ui.caret_followed.node do ui.caret_followed = {}
	if .Open in ui.nodes[i].flags do forget_modal(ui, i)
	if .List_Row in ui.nodes[i].flags do drop_fill_events(ui, i)
	if ui.nodes[i].kind == .List do delete_key(&ui.lists, i)
	if i == ui.tooltip do ui.tooltip = 0
	if i == ui.tip_owner {
		ui.tip_owner = 0
		hide_tooltip(ui)
	}
	free_node_data(ui, i)
	if len(ui.anim_base) > 0 do delete_key(&ui.anim_base, i)
	ui.nodes[i].flags = {}
	ui.nodes[i].gen += 1
	append(&ui.free_list, i)
}

@(private)
free_node_data :: proc(ui: ^UI, i: u32) {
	if ui.nodes[i].id != "" do delete_key(&ui.ids, ui.nodes[i].id)
	delete(ui.nodes[i].id, ui.allocator)
	delete(ui.nodes[i].text, ui.allocator)
	delete(ui.nodes[i].placeholder, ui.allocator)
	delete(ui.nodes[i].tooltip, ui.allocator)
	delete(ui.nodes[i].label, ui.allocator)
	for c in ui.nodes[i].classes do delete(c, ui.allocator)
	delete(ui.nodes[i].classes, ui.allocator)
	for o in ui.nodes[i].options do delete(o, ui.allocator)
	delete(ui.nodes[i].options, ui.allocator)
	ui.nodes[i].options = nil
	ui.nodes[i].id = ""
	ui.nodes[i].text = ""
	ui.nodes[i].placeholder = ""
	ui.nodes[i].tooltip = ""
	ui.nodes[i].label = ""
	ui.nodes[i].classes = nil
	free(ui.nodes[i].pseudo, ui.allocator)
	ui.nodes[i].pseudo = nil
	for &t in ui.nodes[i].gen_text {
		delete(t, ui.allocator)
		t = ""
	}
	ui.nodes[i].gen_inline, ui.nodes[i].gen_node = {}, {}
}

// The styles of a node's pseudo-elements, and the properties rules declared
// for each ({}: no rule styles it).
Pseudo_Styles :: struct {
	style: [css.Pseudo_Element]Style,
	set:   [css.Pseudo_Element]Prop_Set,
}

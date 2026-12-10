package skald

import "core:math"
import "core:strings"

// Accessibility: the tree assistive technology sees, built from the node
// tree on demand (`accessibility_tree`), the actions it can take
// (`a11y_do` and friends, which act as user input would, so the app gets
// its usual events), and the changes between two trees (`a11y_diff`), from
// which the platform backends (AT-SPI on Linux: a11y_atspi.odin; the
// browser's mirror DOM: a11y_web.odin) raise their events.
//
// Boxes that do not show (display: none, visibility: hidden) are left out;
// their visible descendants hang from the nearest box that shows. Generated
// content boxes appear as labels.

Role :: enum u8 {
	Window,
	Group, // col, row, a tab list's other containers
	Label, // text
	Button,
	Text_Field,
	Text_Area,
	Check_Box,
	Switch,
	Radio_Group,
	Radio_Button,
	Combo_Box, // a dropdown
	Option,    // an option of an open dropdown
	Tab_List,
	Tab,
	Tab_Panel,
	Dialog,
	List,
	List_Item, // a virtual list's row
	Image,
	Slider,
	Tooltip,
}

ROLE_NAMES := [Role]string {
	.Window       = "window",
	.Group        = "group",
	.Label        = "label",
	.Button       = "button",
	.Text_Field   = "text field",
	.Text_Area    = "text area",
	.Check_Box    = "check box",
	.Switch       = "switch",
	.Radio_Group  = "radio group",
	.Radio_Button = "radio button",
	.Combo_Box    = "combo box",
	.Option       = "option",
	.Tab_List     = "tab list",
	.Tab          = "tab",
	.Tab_Panel    = "tab panel",
	.Dialog       = "dialog",
	.List         = "list",
	.List_Item    = "list item",
	.Image        = "image",
	.Slider       = "slider",
	.Tooltip      = "tooltip",
}

A11y_State :: enum u8 {
	Focusable,
	Focused,
	Disabled,
	Checked,    // check boxes, switches, radio buttons
	Selected,   // the chosen tab, the highlighted option
	Expandable, // combo boxes
	Expanded,   // an open combo box
	Modal,      // an open dialog
	Editable,   // text fields
	Multiline,  // text areas
}
A11y_States :: bit_set[A11y_State; u16]

// One node of the accessibility tree.
Accessible :: struct {
	node:        Node,
	parent:      i32,   // index in the tree; -1 for the window
	children:    []i32, // indices, in order
	role:        Role,
	name:        string,
	description: string,
	value:       string, // a text field's text, a combo box's choice, a slider's value as shown
	range:       [3]f64, // sliders: value, minimum, maximum
	step:        f64,    // sliders: 0 = any value
	states:      A11y_States,
	bounds:      Rect, // its visible part: window coordinates, logical px
	caret:       i32,  // text fields: byte offsets in `value`
	anchor:      i32,
}

// Sets `node`'s accessible name, which replaces the one its text gives ("":
// back to that). Inputs, sliders, dropdowns and images need one.
set_label :: proc(ui: ^UI, node: Node, label: string, loc := #caller_location) {
	i := index_of(ui, node, loc)
	if ui.nodes[i].label == label do return
	delete(ui.nodes[i].label, ui.allocator)
	ui.nodes[i].label = clone(label, ui.allocator)
	ui.dirty += {.Paint} // the backends sync after the next update
}

// The accessibility tree of the UI as of its last update: the window at
// index 0, every node in document order after its parent.
accessibility_tree :: proc(ui: ^UI, allocator := context.temp_allocator) -> []Accessible {
	out := make([dynamic]Accessible, allocator)
	kids := make([dynamic][dynamic]i32, context.temp_allocator)
	a11y_walk(ui, ui.root, -1, &out, &kids)
	for &a, k in out {
		a.children = make([]i32, len(kids[k]), allocator)
		copy(a.children, kids[k][:])
	}
	return out[:]
}

@(private)
a11y_walk :: proc(ui: ^UI, i: u32, parent: i32, out: ^[dynamic]Accessible, kids: ^[dynamic][dynamic]i32) {
	n := &ui.nodes[i]
	if n.style.display == .None do return
	at := parent
	if n.style.visibility == .Visible || i == ui.root {
		at = i32(len(out))
		append(out, a11y_node(ui, i, parent))
		append(kids, make([dynamic]i32, context.temp_allocator))
		if parent >= 0 do append(&kids[parent], at)
	}
	// Generated runs are part of the node's name; generated boxes are
	// labels (an empty one is left out).
	for c := n.first_child; c != 0; c = ui.nodes[c].next_sibling {
		if is_generated(ui, c) && ui.nodes[c].text == "" do continue
		a11y_walk(ui, c, at, out, kids)
	}
}

@(private)
a11y_role :: proc(ui: ^UI, i: u32) -> Role {
	n := &ui.nodes[i]
	if .List_Row in n.flags do return .List_Item
	switch n.kind {
	case .Root:        return .Window
	case .Col, .Row:   return .Group
	case .Text:        return .Label
	case .Button:      return .Button
	case .Input:       return .Text_Field
	case .Textarea:    return .Text_Area
	case .Checkbox:    return .Check_Box
	case .Toggle:      return .Switch
	case .Dropdown:    return .Combo_Box
	case .Image:       return .Image
	case .Option:      return .Option
	case .Slider:      return .Slider
	case .Radio_Group: return .Radio_Group
	case .Radio:       return .Radio_Button
	case .Tabs:        return .Group
	case .Tab_List:    return .Tab_List
	case .Tab:         return .Tab
	case .Tab_Panel:   return .Tab_Panel
	case .Dialog:      return .Dialog
	case .Tooltip:     return .Tooltip
	case .List:        return .List
	}
	return .Group
}

@(private)
a11y_node :: proc(ui: ^UI, i: u32, parent: i32) -> Accessible {
	n := &ui.nodes[i]
	a := Accessible{node = handle(ui, i), parent = parent, role = a11y_role(ui, i), description = n.tooltip}
	switch {
	case n.label != "":            a.name = n.label
	case i == ui.root:             a.name = ui.config.title
	case is_field(n.kind):         a.name = n.placeholder // the hint, without a label
	case n.kind == .Dropdown, n.kind == .Slider, n.kind == .Image, n.kind == .List, is_container(n.kind):
	case:                          a.name = strings.trim_space(field_text(ui, i))
	}
	#partial switch n.kind {
	case .Input, .Textarea:
		a.value = n.text
		a.caret, a.anchor = n.caret, n.anchor
		a.states += {.Editable}
		if n.kind == .Textarea do a.states += {.Multiline}
	case .Dropdown:
		a.value = n.text
		a.states += {.Expandable}
		if ui.open_dropdown == i do a.states += {.Expanded}
	case .Slider:
		a.value = n.text
		a.range = {n.value, n.range[0], n.range[1]}
		a.step = n.step
	case .Option:
		if n.action.type == Dropdown_Choice {
			dd := ui.nodes[n.parent].parent
			if int(n.action.value) == int(ui.nodes[dd].selected) do a.states += {.Selected}
		}
	case .Dialog:
		for m in ui.modals do if m.dialog == i do a.states += {.Modal}
	}
	if .Checked in n.flags {
		a.states += {.Selected} if n.kind == .Tab else {.Checked}
	}
	if .Disabled in n.flags do a.states += {.Disabled}
	if focusable(ui, i) do a.states += {.Focusable}
	if ui.focused == i do a.states += {.Focused}
	a.bounds = visible_rect(ui, i) if i != ui.root else Rect{0, 0, ui.size.x, ui.size.y}
	return a
}

// What assistive technology asks of a node.
A11y_Action :: enum u8 {
	Activate,  // press a button, toggle a check box or switch, choose a radio button, tab or option, open a combo box
	Focus,
	Increment, // sliders: one step up (a hundredth of the range without a step)
	Decrement,
	Expand,    // combo boxes: open
	Collapse,  //             close
}

// The actions node `i` takes.
@(private)
a11y_actions :: proc(ui: ^UI, i: u32) -> bit_set[A11y_Action] {
	out: bit_set[A11y_Action]
	n := &ui.nodes[i]
	if .Disabled in n.flags do return {}
	if focusable(ui, i) do out += {.Focus}
	#partial switch n.kind {
	case .Button, .Checkbox, .Toggle, .Radio, .Tab, .Option: out += {.Activate}
	case .Dropdown:                                          out += {.Activate, .Expand, .Collapse}
	case .Slider:                                            out += {.Increment, .Decrement}
	}
	return out
}

// The actions `node` takes, for assistive technology.
a11y_actions_of :: proc(ui: ^UI, node: Node, loc := #caller_location) -> bit_set[A11y_Action] {
	return a11y_actions(ui, index_of(ui, node, loc))
}

// Does `action` on `node` as its user would (a click, keys), so the app
// gets the same events. False when the node does not take it.
a11y_do :: proc(ui: ^UI, node: Node, action: A11y_Action, loc := #caller_location) -> bool {
	i := index_of(ui, node, loc)
	if action not_in a11y_actions(ui, i) do return false
	switch action {
	case .Focus:
		return focus(ui, node)
	case .Activate:
		if ui.nodes[i].kind == .Option {
			emit_action(ui, i) // chooses it and closes the popup
			return true
		}
		if click(ui, node) == .Clicked do return true
		// Covered or scrolled away: the keyboard does it.
		if !focus(ui, node) do return false
		key_down(ui, .Space)
		return true
	case .Expand, .Collapse:
		open := ui.open_dropdown == i
		if (action == .Expand) == open do return true
		if open {
			close_dropdown(ui)
		} else {
			open_dropdown(ui, i)
		}
		ui.dirty += {.Nodes, .Layout, .Paint}
		return true
	case .Increment, .Decrement:
		n := &ui.nodes[i]
		step := n.step if n.step > 0 else (n.range[1] - n.range[0]) / 100
		slide_to(ui, i, n.value + (step if action == .Increment else -step))
		return true
	}
	return false
}

// Sets a slider's value as its user would (the app gets its change event).
a11y_set_value :: proc(ui: ^UI, node: Node, value: f64, loc := #caller_location) -> bool {
	i := index_of(ui, node, loc)
	if ui.nodes[i].kind != .Slider || .Disabled in ui.nodes[i].flags || math.is_nan(value) do return false
	slide_to(ui, i, value)
	return true
}

// Replaces a text field's text as its user would (an undo step; the app
// gets its change event).
a11y_set_text :: proc(ui: ^UI, node: Node, text: string, loc := #caller_location) -> bool {
	i := index_of(ui, node, loc)
	if !is_field(ui.nodes[i].kind) || .Disabled in ui.nodes[i].flags do return false
	replace_range(ui, i, 0, len(ui.nodes[i].text), text, .Other)
	return true
}

// What changed about a node between two trees.
A11y_Change_Kind :: enum u8 {
	Added,     // new in the tree
	Children,  // children added, removed or moved
	Name,
	Description,
	Value,     // value, range, caret or selection
	States,
	Bounds,
}

A11y_Change :: struct {
	node:  Node,
	index: i32, // in the new tree
	kinds: bit_set[A11y_Change_Kind],
}

// The nodes of `cur` that are new or differ from `prev` (matched by node);
// a node gone from the tree shows as a Children change of its parent.
a11y_diff :: proc(prev, cur: []Accessible, allocator := context.temp_allocator) -> []A11y_Change {
	before := make(map[Node]i32, len(prev), context.temp_allocator)
	for a, k in prev do before[a.node] = i32(k)
	out := make([dynamic]A11y_Change, allocator)
	for a, k in cur {
		kinds: bit_set[A11y_Change_Kind]
		if p, ok := before[a.node]; !ok {
			kinds += {.Added}
		} else {
			b := &prev[p]
			if len(a.children) != len(b.children) {
				kinds += {.Children}
			} else {
				for c, j in a.children do if cur[c].node != prev[b.children[j]].node {
					kinds += {.Children}
					break
				}
			}
			if a.name != b.name do kinds += {.Name}
			if a.description != b.description do kinds += {.Description}
			if a.value != b.value || a.range != b.range || a.caret != b.caret || a.anchor != b.anchor do kinds += {.Value}
			if a.states != b.states do kinds += {.States}
			if a.bounds != b.bounds do kinds += {.Bounds}
		}
		if kinds != {} do append(&out, A11y_Change{a.node, i32(k), kinds})
	}
	return out[:]
}

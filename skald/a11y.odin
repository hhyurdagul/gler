package skald

import "base:runtime"
import "core:math"
import "core:strings"
import "core:unicode/utf8"
import raster "raster"

// Accessibility: the tree assistive technology sees, built from the node
// tree on demand (`accessibility_tree`), the actions it can take
// (`a11y_do` and friends, which act as user input would, so the app gets
// its usual events), and, inside the package, the changes between two trees
// (`a11y_diff`), from which the platform backends (AT-SPI on Linux: a11y_atspi.odin; the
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
	Link,      // a link span in a paragraph (whose name holds its text too)
	List_Box,  // an open dropdown's popup, holding its options
	Menu,
	Menu_Item, // expandable when it opens a submenu
	Separator,
	Password_Text, // a password input (its value is its mask)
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
	.Link         = "link",
	.List_Box     = "list box",
	.Menu         = "menu",
	.Menu_Item    = "menu item",
	.Separator    = "separator",
	.Password_Text = "password text",
}

A11y_State :: enum u8 {
	Focusable,
	Focused,
	Disabled,
	Checked,    // check boxes, switches, radio buttons
	Selected,   // the chosen tab, the highlighted option
	Expandable, // combo boxes, menu items with a submenu
	Expanded,   // an open combo box, a menu item whose submenu is open
	Modal,      // an open dialog
	Editable,   // text fields (read-only ones too: their text is text a user could edit elsewhere)
	Multiline,  // text areas
	Inert,      // behind an open modal dialog: out of reach until it closes
	Read_Only,  // a read-only text field (set_read_only)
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
	bounds:      Rect, // its visible part: window coordinates, logical px, through CSS transforms
	caret:       i32,  // text fields: byte offsets in `value`
	anchor:      i32,
	labelled_by: Node, // the node that names it (set_labelled_by), {} for none
}

// Sets `node`'s accessible name, which replaces the one its text gives ("":
// back to that). Inputs, sliders, dropdowns and images need one. `label` may
// be a part of the node's own label (get_label's result): it is copied before
// the old one is freed.
set_label :: proc(ui: ^UI, node: Node, label: string, loc := #caller_location) {
	i := index_of(ui, node, loc)
	if ui.nodes[i].label == label do return
	old := ui.nodes[i].label
	ui.nodes[i].label = clone(label, ui.allocator)
	delete(old, ui.allocator)
	ui.dirty += {.Paint} // the backends sync after the next update
}

// `node`'s own accessible name (set_label or a constructor's `label`), ""
// for none. Borrowed from the node: valid until the label next changes or
// the node is removed; clone it to keep it longer.
get_label :: proc(ui: ^UI, node: Node, loc := #caller_location) -> string {
	return ui.nodes[index_of(ui, node, loc)].label
}

// Names `node` by what `label` shows (its text and its descendants'), as
// HTML's <label for> and aria-labelledby do, when `node` has no label of its
// own (set_label). For a control whose label is a separate text node. `{}`:
// no longer.
set_labelled_by :: proc(ui: ^UI, node: Node, label: Node, loc := #caller_location) {
	i := index_of(ui, node, loc)
	if label != {} do _ = index_of(ui, label, loc) // must be alive
	if ui.nodes[i].labelled_by == label do return
	ui.nodes[i].labelled_by = label
	ui.dirty += {.Paint} // the backends sync after the next update
}

// The accessibility tree of the UI as of its last update: the window at
// index 0, every node in document order after its parent. The nodes and one
// slice that all their `children` are parts of are allocated with
// `allocator`, the temp allocator by default; the strings are the nodes'.
accessibility_tree :: proc(ui: ^UI, allocator := context.temp_allocator) -> []Accessible {
	out := make([dynamic]Accessible, allocator)
	// Each node's transform to the window, as full_xf has it, kept for its
	// descendants' bounds (by node index).
	xfs := make([]Affine, len(ui.nodes), context.temp_allocator)
	a11y_walk(ui, ui.root, -1, raster.IDENTITY, &out, xfs)
	if len(out) == 0 do return out[:] // a root that is not displayed
	// The children in tree order: counted per parent, then placed.
	start := make([]i32, len(out) + 1, context.temp_allocator)
	for a in out[1:] do start[a.parent + 1] += 1
	for k in 1 ..< len(start) do start[k] += start[k - 1]
	all := make([]i32, len(out) - 1, allocator)
	for k in 1 ..< len(out) {
		p := out[k].parent
		all[start[p]] = i32(k)
		start[p] += 1
	}
	// start[p] is now where p's children end, start[p - 1] where they began.
	for &a, k in out do a.children = all[start[k - 1] if k > 0 else 0:start[k]]
	return out[:]
}

// Adds node `i` (whose ancestors' transforms are `above`) and its subtree.
@(private)
a11y_walk :: proc(ui: ^UI, i: u32, parent: i32, above: Affine, out: ^[dynamic]Accessible, xfs: []Affine) {
	n := &ui.nodes[i]
	if n.style.display == .None do return
	xf := raster.affine_mul(above, node_matrix(ui, i, 1))
	xfs[i] = xf
	at := parent
	if n.style.visibility == .Visible || i == ui.root {
		at = i32(len(out))
		append(out, a11y_node(ui, i, parent, xf, xfs))
	}
	// What ancestor_xf gives the children: only transformed boxes count.
	below := xf if is_transformed(ui, &n.style) else above
	// Generated runs are part of the node's name; generated boxes are
	// labels (an empty one is left out). A paragraph's spans are part of
	// its name too; its links are children of their own.
	for c := n.first_child; c != 0; c = ui.nodes[c].next_sibling {
		if is_generated(ui, c) && ui.nodes[c].text == "" do continue
		if ui.nodes[c].kind == .Span do continue
		a11y_walk(ui, c, at, below, out, xfs)
	}
}

@(private)
a11y_role :: proc(ui: ^UI, i: u32) -> Role {
	n := &ui.nodes[i]
	if .List_Row in n.flags do return .List_Item
	switch n.kind {
	case .Root:        return .Window
	case .Col, .Row:
		if .Popup in n.flags && n.parent != 0 && ui.nodes[n.parent].kind == .Dropdown do return .List_Box
		return .Button if n.action.type != nil else .Group // clickable boxes act as buttons
	case .Text:        return .Text_Area if is_rich(ui, i) else .Label // an editable paragraph: multi-line text
	case .Button:      return .Button
	case .Input:       return .Password_Text if field_opts(ui, i).password else .Text_Field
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
	case .Popover:     return .Dialog // not modal
	case .Menu:        return .Menu
	case .Menu_Item:   return .Menu_Item
	case .Separator:   return .Separator
	case .Tooltip:     return .Tooltip
	case .List:        return .List
	case .Link:        return .Link
	case .Span:        return .Label
	}
	return .Group
}

// Node `i` as assistive technology sees it; `xf` is its transform to the
// window, `xfs` its ancestors' (by node index).
@(private)
a11y_node :: proc(ui: ^UI, i: u32, parent: i32, xf: Affine, xfs: []Affine) -> Accessible {
	n := &ui.nodes[i]
	a := Accessible{node = handle(ui, i), parent = parent, role = a11y_role(ui, i), description = n.tooltip}
	switch {
	case n.label != "":            a.name = n.label
	case valid(ui, n.labelled_by): a.name = a11y_shown_text(ui, n.labelled_by.index)
	case i == ui.root:             a.name = ui.config.title if ui.config.title != "" || !window_is_open(ui) else "Skald" // as the window shows it
	case is_field(n.kind):         a.name = node_ext(ui, i).placeholder // the hint, without a label
	case is_clickable_box(ui, i):  a.name = a11y_shown_text(ui, i) // as a button's: its content's text
	// The tab list is what assistive technology moves through: the tabs'
	// label (`tabs(label = ...)`, set_label on the tabs) names it.
	case n.kind == .Tab_List && n.parent != 0 && ui.nodes[n.parent].kind == .Tabs: a.name = ui.nodes[n.parent].label
	case n.kind == .Dropdown, n.kind == .Slider, n.kind == .Image, n.kind == .List, is_container(n.kind):
	case:                          a.name = strings.trim_space(field_text(ui, i))
	}
	#partial switch n.kind {
	case .Input, .Textarea:
		a.value = n.text
		a.caret, a.anchor = n.caret, n.anchor
		a.states += {.Editable}
		if n.kind == .Textarea do a.states += {.Multiline}
		if o := field_opts(ui, i); o.password {
			a.value = masked(ui, n.text) // never the real text
			a.caret, a.anchor = i32(mask_offset(ui, n.text, int(n.caret))), i32(mask_offset(ui, n.text, int(n.anchor)))
		} else if o.read_only {
			a.states += {.Read_Only}
		}
	case .Text:
		if is_rich(ui, i) {
			a.value = content_text(ui, i)
			a.caret, a.anchor = n.caret, n.anchor
			a.states += {.Editable, .Multiline}
		}
	case .Dropdown:
		a.value = n.text
		a.states += {.Expandable}
		if live(ui, ui.open_dropdown) == i do a.states += {.Expanded}
	case .Slider:
		x := node_ext(ui, i)
		a.value = n.text
		a.range = {x.value, x.range[0], x.range[1]}
		a.step = x.step
	case .Option:
		if n.action.type == Dropdown_Choice {
			dd := ui.nodes[n.parent].parent
			// What an open popup's user is on is its keyboard highlight (Up and
			// Down move it; the combo box has the choice until Enter makes it).
			at := int(node_ext(ui, dd).selected)
			if live(ui, ui.open_dropdown) == dd do at = ui.dropdown_highlight
			if int(n.action.value) == at do a.states += {.Selected}
		}
	case .Dialog:
		for m in ui.modals do if live(ui, m.dialog) == i do a.states += {.Modal}
	case .Menu_Item:
		if sub := submenu_of(ui, i); sub != 0 {
			a.states += {.Expandable}
			if .Open in ui.nodes[sub].flags do a.states += {.Expanded}
		}
	}
	// The flag that shows a tab's panel is no state of the panel: only
	// checkable controls are checked, and a chosen tab is selected.
	if .Checked in n.flags {
		#partial switch n.kind {
		case .Tab:                         a.states += {.Selected}
		case .Checkbox, .Toggle, .Radio:   a.states += {.Checked}
		}
	}
	if a11y_disabled(ui, i) do a.states += {.Disabled}
	if focusable(ui, i) do a.states += {.Focusable}
	if live(ui, ui.focused) == i do a.states += {.Focused}
	// Behind an open dialog: everything but the dialog's ancestors (and
	// window chrome).
	if m := top_modal(ui); m != 0 && !reachable(ui, i) && !is_ancestor_or_self(ui, i, m) do a.states += {.Inert}
	if valid(ui, n.labelled_by) do a.labelled_by = n.labelled_by
	if i == ui.root {
		a.bounds = Rect{0, 0, ui.size.x, ui.size.y}
	} else {
		// Where it paints and hits: through its and its ancestors'
		// transforms, within its clip chain (layer_clip, with the
		// transforms of the walk: the clip parents are ancestors).
		r := Rect{0, 0, ui.size.x, ui.size.y}
		for c := clip_parent(ui, i); c != 0; c = clip_parent(ui, c) {
			if clips(ui, c) do r = intersect(r, xf_bounds(xfs[c], padding_box(ui, c)))
		}
		a.bounds = intersect(xf_bounds(xf, n.rect), r)
	}
	return a
}

// A node is disabled, or is an item of a disabled radio group or tabs
// (which cannot be chosen: choose_choice).
@(private)
a11y_disabled :: proc(ui: ^UI, i: u32) -> bool {
	if .Disabled in ui.nodes[i].flags do return true
	g := choice_group(ui, i)
	return g != 0 && .Disabled in ui.nodes[g].flags
}

// What node `i` shows, for naming another node (set_labelled_by): its own
// label, else its text and its shown descendants' text, space-separated. A
// descendant with a label of its own gives that instead of its content, as
// aria-label does, except a control the user types or slides in, which
// gives its value (as the accessible name computation has it for embedded
// controls). As with aria-labelledby, `i` itself counts even when it does not
// show.
@(private)
a11y_shown_text :: proc(ui: ^UI, i: u32) -> string {
	if ui.nodes[i].label != "" do return ui.nodes[i].label
	add :: proc(b: ^strings.Builder, text: string) {
		if t := strings.trim_space(text); t != "" {
			if strings.builder_len(b^) > 0 do strings.write_byte(b, ' ')
			strings.write_string(b, t)
		}
	}
	collect :: proc(ui: ^UI, i: u32, top: bool, b: ^strings.Builder) {
		n := &ui.nodes[i]
		if !top && n.style.display == .None do return
		shows := top || n.style.visibility == .Visible
		embedded := is_field(n.kind) || n.kind == .Slider || n.kind == .Dropdown
		if shows && n.label != "" && !embedded {
			add(b, n.label)
			return
		}
		if shows && !is_container(n.kind) && n.kind != .Image do add(b, field_text(ui, i))
		for c := n.first_child; c != 0; c = ui.nodes[c].next_sibling do if !is_span(ui.nodes[c].kind) do collect(ui, c, false, b) // spans: in its text
	}
	b := strings.builder_make(context.temp_allocator)
	collect(ui, i, true, &b)
	return strings.to_string(b)
}

// What assistive technology asks of a node.
A11y_Action :: enum u8 {
	Activate,  // press a button, toggle a check box or switch, choose a radio button, tab, option or menu item (opening its submenu), open a combo box
	Focus,
	Increment, // sliders: one step up (a hundredth of the range without a step)
	Decrement,
	Expand,    // combo boxes: open
	Collapse,  //             close
}

// Node `i` can be acted on: it shows, and no open dialog puts it out of
// reach (as for a click or a key).
@(private)
a11y_operable :: proc(ui: ^UI, i: u32) -> bool {
	return !hidden(ui, i) && reachable(ui, i)
}

// The actions node `i` takes: none while it is out of reach or hidden.
@(private)
a11y_actions :: proc(ui: ^UI, i: u32) -> bit_set[A11y_Action] {
	out: bit_set[A11y_Action]
	n := &ui.nodes[i]
	if !a11y_operable(ui, i) do return out
	if focusable(ui, i) do out += {.Focus}
	if a11y_disabled(ui, i) do return out // focus still reaches a disabled group's items
	#partial switch n.kind {
	case .Button, .Checkbox, .Toggle, .Radio, .Tab, .Option, .Link, .Menu_Item: out += {.Activate}
	case .Dropdown:                                          out += {.Activate, .Expand, .Collapse}
	case .Slider:                                            out += {.Increment, .Decrement}
	case .Col, .Row:                                         if is_clickable_box(ui, i) do out += {.Activate}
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
		if is_clickable_box(ui, i) {
			// The box itself, not whatever a click at its centre would
			// hit (a control inside it keeps its own action).
			update(ui)
			if !valid(ui, node) || hidden(ui, i) || !reachable(ui, i) do return false
			emit_action(ui, i)
			return true
		}
		if click(ui, node) == .Clicked do return true
		// Covered or scrolled away: the keyboard does it (not when the
		// update removed the node: its slot may hold another).
		if !valid(ui, node) || !focus(ui, node) do return false
		key_down(ui, .Enter if ui.nodes[i].kind == .Link else .Space)
		return true
	case .Expand, .Collapse:
		open := live(ui, ui.open_dropdown) == i
		if (action == .Expand) == open do return true
		if open {
			close_dropdown(ui)
		} else {
			open_dropdown(ui, i)
		}
		ui.dirty += {.Nodes, .Layout, .Paint}
		return true
	case .Increment, .Decrement:
		x := node_ext(ui, i)
		step := x.step if x.step > 0 else (x.range[1] - x.range[0]) / 100
		slide_to(ui, i, x.value + (step if action == .Increment else -step))
		return true
	}
	return false
}

// Sets a slider's value as its user would (the app gets its change event).
a11y_set_value :: proc(ui: ^UI, node: Node, value: f64, loc := #caller_location) -> bool {
	i := index_of(ui, node, loc)
	if ui.nodes[i].kind != .Slider || .Disabled in ui.nodes[i].flags || math.is_nan(value) || !a11y_operable(ui, i) do return false
	slide_to(ui, i, value)
	return true
}

// Sets a text field's text as its user would (an undo step; the app gets
// its change event). The text is cleaned as typed text is (control
// characters dropped, line breaks too outside a textarea), and only the
// part that differs from the field's text is replaced, so the caret lands
// after that part, or at `caret` (a byte offset in `text`; -1: none) when
// given: where the editor that made the change has it, since a change can
// be ambiguous ("hello" to "helo" removes either l). A password field's
// text is its mask (as the tree has it) with the change made: what differs
// from the mask replaces the graphemes it covers. A read-only field takes
// none.
a11y_set_text :: proc(ui: ^UI, node: Node, text: string, caret := -1, loc := #caller_location) -> bool {
	i := index_of(ui, node, loc)
	if !is_editor(ui, i) || .Disabled in ui.nodes[i].flags || !is_editable(ui, i) || !a11y_operable(ui, i) do return false
	next := field_value(ui, i, text)
	value := edit_value(ui, i)
	password := field_opts(ui, i).password
	old := masked(ui, value) if password else value
	pre, suf := common_ends(old, next)
	at := -1 // the caret in `next`
	if caret >= 0 {
		c := min(caret, len(text))
		for c > 0 && c < len(text) && !utf8.rune_start(text[c]) do c -= 1
		at = min(len(field_value(ui, i, text[:c])), len(next))
		// The replaced part runs up to the caret; then what the two share
		// at their end is counted again from there ("abbb" to "ab|b": the
		// b before the caret went, not the last one).
		if at < pre {
			pre = at
			suf = 0
			for suf < len(old) - pre && suf < len(next) - pre && old[len(old) - 1 - suf] == next[len(next) - 1 - suf] do suf += 1
			for suf > 0 && !utf8.rune_start(old[len(old) - suf]) do suf -= 1
		}
		suf = min(suf, len(next) - at)
	}
	if pre + suf == len(old) && pre + suf == len(next) do return true // the same text
	if password {
		// The caret goes after what was put in.
		replace_range(ui, i, unmask_offset(ui, value, pre), unmask_offset(ui, value, len(old) - suf), next[pre:len(next) - suf], .Other)
		return true
	}
	replace_range(ui, i, pre, len(old) - suf, next[pre:len(next) - suf], .Other)
	if at >= 0 && len(edit_value(ui, i)) == len(next) { // (a max length cut nothing)
		ui.nodes[i].caret = i32(at)
		ui.nodes[i].anchor = ui.nodes[i].caret
	}
	return true
}

// How many bytes `a` and `b` share at their start and their end, cut to
// character boundaries; the two do not overlap in either string.
@(private)
common_ends :: proc(a, b: string) -> (pre, suf: int) {
	for pre < len(a) && pre < len(b) && a[pre] == b[pre] do pre += 1
	for pre > 0 && ((pre < len(a) && !utf8.rune_start(a[pre])) || (pre < len(b) && !utf8.rune_start(b[pre]))) do pre -= 1
	for suf < len(a) - pre && suf < len(b) - pre && a[len(a) - 1 - suf] == b[len(b) - 1 - suf] do suf += 1
	for suf > 0 && !utf8.rune_start(a[len(a) - suf]) do suf -= 1
	return
}

// What changed about a node between two trees.
@(private)
A11y_Change_Kind :: enum u8 {
	Added,     // new in the tree
	Children,  // children added, removed or moved
	Role,
	Name,
	Description,
	Value,     // value, range, step, caret or selection
	States,
	Bounds,
	Relations, // the node that names it
}

@(private)
A11y_Change :: struct {
	node:  Node,
	index: i32, // in the new tree
	kinds: bit_set[A11y_Change_Kind],
}

// The nodes of `cur` that are new or differ from `prev` (matched by node);
// a node gone from the tree shows as a Children change of its parent.
// `prev_at`: prev's a11y_indices, when kept.
@(private)
a11y_diff :: proc(prev, cur: []Accessible, prev_at: []i32 = nil, allocator := context.temp_allocator) -> []A11y_Change {
	before := prev_at if prev_at != nil || len(prev) == 0 else a11y_indices(prev, context.temp_allocator)
	out := make([dynamic]A11y_Change, allocator)
	for a, k in cur {
		kinds: bit_set[A11y_Change_Kind]
		if p, ok := a11y_index_of(prev, before, a.node); !ok {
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
			if a.role != b.role do kinds += {.Role}
			if a.name != b.name do kinds += {.Name}
			if a.description != b.description do kinds += {.Description}
			if a.value != b.value || a.range != b.range || a.step != b.step || a.caret != b.caret || a.anchor != b.anchor do kinds += {.Value}
			if a.states != b.states do kinds += {.States}
			if a.bounds != b.bounds do kinds += {.Bounds}
			if a.labelled_by != b.labelled_by do kinds += {.Relations}
		}
		if kinds != {} do append(&out, A11y_Change{a.node, i32(k), kinds})
	}
	return out[:]
}

// Where each node of `tree` is in it, by node index (-1: not there).
@(private)
a11y_indices :: proc(tree: []Accessible, allocator: runtime.Allocator) -> []i32 {
	top := -1
	for a in tree do top = max(top, int(a.node.index))
	at := make([]i32, top + 1, allocator)
	for &k in at do k = -1
	for a, k in tree do at[a.node.index] = i32(k)
	return at
}

// The index of `node` in `tree`, given its a11y_indices.
@(private)
a11y_index_of :: proc(tree: []Accessible, at: []i32, node: Node) -> (i32, bool) {
	if int(node.index) >= len(at) do return -1, false
	k := at[node.index]
	return k, k >= 0 && tree[k].node == node
}

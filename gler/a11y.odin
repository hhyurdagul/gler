package gler

import "base:runtime"
import "core:math"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import raster "raster"

// Accessibility: the tree assistive technology sees, built from the node
// tree on demand (`a11y_tree`), the actions it can take
// (`a11y_do` and friends, which act as user input would, so the app gets
// its usual events), and, inside the package, the changes between two trees
// (`a11y_diff`), from which the platform backends (AT-SPI on Linux:
// a11y_atspi.odin; UI Automation on Windows: a11y_uia.odin; NSAccessibility
// on macOS: a11y_ns.odin; the browser's mirror DOM: a11y_web.odin) raise
// their events.
//
// Boxes that do not show (display: none, visibility: hidden) are left out;
// their visible descendants hang from the nearest box that shows. Generated
// content boxes appear as labels.

Role :: enum u8 {
	None, // of a `role` parameter and set_role: the node's own, by its kind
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
	// Structure an app gives a col, row, text or paragraph (set_role).
	Heading,       // a heading (its level: set_role's `level`)
	Navigation,    // landmarks: the regions of a page a user jumps between
	Main,
	Banner,
	Content_Info,
	Complementary,
	Region,        // a landmark that needs a name (label)
	Search,
	Form,
	Alert,         // a live region that interrupts: assertive
	Status,        // a live region that waits for a pause: polite
	// Widgets a UI kit makes of cols and rows (set_role).
	Progress_Bar,  // its value: set_range_value (indeterminate until then)
	Tree,
	Tree_Item,     // set_expanded, set_row_selected; its level: set_role's `level`
	Table,
	Table_Row,     // set_row_selected
	Cell,
	Column_Header,
	Toolbar,
	Spin_Button,   // a number with a range (its value: set_range_value): an input, or a box around one and its buttons
	Block_Quote,   // a quotation of a document
	Splitter,      // a divider the user moves (its value: set_range_value), such as a clickable box that takes arrow keys
}

// What an app may give a node with `set_role` (and a `role` parameter).
SEMANTIC_ROLES :: bit_set[Role]{.Heading, .Navigation, .Main, .Banner, .Content_Info, .Complementary, .Region, .Search, .Form, .Alert, .Status, .Progress_Bar, .Tree, .Tree_Item, .Table, .Table_Row, .Cell, .Column_Header, .Toolbar, .Spin_Button, .List, .List_Item, .Block_Quote, .Splitter}

// The roles a clickable box takes (it is a button with any other): the
// items a user picks with a click.
@(private)
CLICKABLE_ROLES :: bit_set[Role]{.Tree_Item, .Table_Row, .Cell, .Column_Header, .Splitter}

// The roles whose value is what set_range_value gave.
@(private)
VALUE_ROLES :: bit_set[Role]{.Progress_Bar, .Spin_Button, .Splitter}

// The roles a col or row is named by what it shows, as ARIA names them
// from their content.
@(private)
CONTENT_NAMED_ROLES :: bit_set[Role]{.Heading, .Tree_Item, .Table_Row, .Cell, .Column_Header}

// How a change of a live region is announced to the user.
Live :: enum u8 {
	Off,       // not a live region
	Polite,    // after what the user is doing
	Assertive, // at once
}

@(private)
ROLE_NAMES := [Role]string {
	.None         = "none",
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
	.Heading       = "heading",
	.Navigation    = "navigation",
	.Main          = "main",
	.Banner        = "banner",
	.Content_Info  = "content info",
	.Complementary = "complementary",
	.Region        = "region",
	.Search        = "search",
	.Form          = "form",
	.Alert         = "alert",
	.Status        = "status",
	.Progress_Bar  = "progress bar",
	.Tree          = "tree",
	.Tree_Item     = "tree item",
	.Table         = "table",
	.Table_Row     = "table row",
	.Cell          = "cell",
	.Column_Header = "column header",
	.Toolbar       = "toolbar",
	.Spin_Button   = "spin button",
	.Block_Quote   = "block quote",
	.Splitter      = "splitter",
}

A11y_State :: enum u8 {
	Focusable,
	Focused,
	Disabled,
	Checked,    // check boxes, switches, radio buttons
	Selected,   // the chosen tab, the highlighted option, a selected tree item or row (set_row_selected)
	Expandable, // combo boxes, menu items with a submenu, what set_expanded made expandable
	Expanded,   // an open combo box, a menu item whose submenu is open, an expanded node (set_expanded)
	Modal,      // an open dialog
	Editable,   // text fields (read-only ones too: their text is text a user could edit elsewhere)
	Multiline,  // text areas
	Inert,      // behind an open modal dialog: out of reach until it closes
	Read_Only,  // a read-only text field (set_read_only)
	Invalid,    // its value is not acceptable (set_invalid)
	Required,   // it must be filled in or chosen (set_required)
	Busy,       // its content is being updated (set_busy)
	Indeterminate, // a check box neither checked nor not (set_indeterminate), a progress bar, spin button or splitter without a value (set_range_value)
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
	range:       [3]f64, // sliders and VALUE_ROLES: value, minimum, maximum
	step:        f64,    // sliders: 0 = any value
	states:      A11y_States,
	bounds:      Rect, // its visible part: window coordinates, logical px, through CSS transforms
	caret:       i32,  // text fields: byte offsets in `value`
	anchor:      i32,
	labelled_by: Node, // the node that names it (set_labelled_by), {} for none
	active:      Node, // the row the user is on while the focus stays here (set_active_row, an open dropdown's option), {} for none
	place:       [2]i32, // a virtual list and its rows, of which the tree holds a few: which row it is (from 1, 0: the list) and of how many; {} for any other node
	described:   bool, // `description` is another node's text (set_described_by), not a tooltip
	level:       u8,   // headings: 1 and up; tree items: 1 and up, 0 = not given
	live:        Live, // a live region (set_live; an alert or a status is one by its role)
	text_name:   bool, // its name is its own text: what the Text interface of a label or heading reads
}

// What an app says about a node's accessibility beyond what its kind gives
// (`Node_Ext.a11y`).
@(private)
A11y_Props :: struct {
	role:        Role, // .None: by kind
	level:       u8,
	live:        Live,
	invalid:     bool,
	required:    bool,
	busy:        bool,
	expandable:  bool, // set_expanded: a value, which `expanded` is
	expanded:    bool,
	selected:    bool, // set_row_selected
	determinate: bool, // set_range_value gave a value (Node_Ext.value, in Node_Ext.range)
	described_by: Node, // set_described_by, {} for none
	active:       Node, // set_active_row, {} for none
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
// own (set_label). For a control whose label is a separate text node: a click on
// that focuses a field (an input, a textarea, an editable paragraph, a dropdown).
// `{}`: no longer.
set_labelled_by :: proc(ui: ^UI, node: Node, label: Node, loc := #caller_location) {
	i := index_of(ui, node, loc)
	if label != {} do _ = index_of(ui, label, loc) // must be alive
	if ui.nodes[i].labelled_by == label do return
	ui.nodes[i].labelled_by = label
	ui.dirty += {.Paint} // the backends sync after the next update
}

// Describes `node` by what `other` shows (its help text, the error under a
// field), as aria-describedby does: read after its name, instead of its
// tooltip. A constructor's Desc takes an id (`desc.described_by = "help"`; an
// `input` and a `textarea` as an argument). `{}`: no longer.
set_described_by :: proc(ui: ^UI, node: Node, other: Node, loc := #caller_location) {
	i := index_of(ui, node, loc)
	if other != {} do _ = index_of(ui, other, loc) // must be alive
	next := node_ext(ui, i).a11y
	next.described_by = other
	a11y_props_set(ui, i, next)
}

// Says that the user is on `row` while the keyboard focus stays on `node`, as
// aria-activedescendant does: the chosen line of a list under a search field
// (a command palette, a combo box), which Up and Down move. Screen readers
// read the row as if the focus were on it. `{}`: on none.
set_active_row :: proc(ui: ^UI, node: Node, row: Node, loc := #caller_location) {
	i := index_of(ui, node, loc)
	if row != {} do _ = index_of(ui, row, loc) // must be alive
	next := node_ext(ui, i).a11y
	next.active = row
	a11y_props_set(ui, i, next)
}

// Gives `node` a structural role for assistive technology: a heading (of
// `level` 1 and up; 2 when 0, as ARIA has it), a landmark (navigation, main,
// banner, content info, complementary, region, search, form), an alert or
// status (live regions: `set_live`), or the role of a widget a UI kit makes
// of boxes: a progress bar (`set_range_value`), a tree and its items (`level`
// 1 and up, 0 for none given; `set_expanded`, `set_row_selected`), a
// table, its rows, cells and column headers, a toolbar, a splitter, a spin
// button (`set_range_value` gives their value; an input takes the last). It applies to a
// col, row, text or paragraph, a virtual list and its rows; a clickable box
// takes only a tree item's, row's, cell's, column header's or splitter's (it stays a
// button otherwise), and any other node keeps the role its kind gives it.
// A text's own text names it as a heading; a col or row heading, tree item,
// row, cell or column header is named by what it shows. `.None` takes the
// kind's role back. A landmark is named by its
// `label`.
set_role :: proc(ui: ^UI, node: Node, role: Role, level := 0, loc := #caller_location) {
	assert(role == .None || role in SEMANTIC_ROLES, "gler: set_role takes a role of SEMANTIC_ROLES (or .None)", loc)
	i := index_of(ui, node, loc)
	props := node_ext(ui, i).a11y
	next := props
	next.role = role
	next.level = u8(clamp(level, 0, int(max(u8)))) if role == .Heading || role == .Tree_Item else 0
	a11y_props_set(ui, i, next)
}

// Gives a progress bar (set_role `.Progress_Bar`), a spin button
// (`.Spin_Button`: a number field) or a splitter its `value` between `min`
// and `max` (clamped to them), as assistive technology reads a slider's; nil:
// indeterminate (how far it is is not known), as it is until set. A `min` or
// `max` not given stays as it was, at first 0 and 100.
set_range_value :: proc(ui: ^UI, node: Node, value: Maybe(f64), min: Maybe(f64) = nil, max: Maybe(f64) = nil, loc := #caller_location) {
	i := index_of(ui, node, loc)
	assert(ui.nodes[i].kind != .Slider, "gler: set_range_value takes a progress bar, not a slider (set_slider_value)", loc)
	x := node_ext(ui, i)
	range := x.range if x.range != {} else {0, 100}
	min, max := min.? or_else range[0], max.? or_else range[1]
	assert(min <= max && !math.is_nan(min) && !math.is_nan(max), "gler: set_range_value takes min <= max", loc)
	v, known := value.?
	assert(!known || !math.is_nan(v), "gler: set_range_value takes a number or nil", loc)
	v = clamp(v, min, max) if known else 0
	if x.a11y.determinate == known && x.value == v && x.range == {min, max} do return
	x = make_ext(ui, i)
	x.a11y.determinate = known
	x.value = v
	x.range = {min, max}
	ui.dirty += {.Paint} // the backends sync after the next update
}

// Makes `node` expandable for assistive technology, expanded (true) or
// collapsed (false), or not expandable (nil): a disclosure button, an
// accordion's header, a tree item with children. A dropdown and a menu item
// with a submenu keep their own.
set_expanded :: proc(ui: ^UI, node: Node, expanded: Maybe(bool), loc := #caller_location) {
	i := index_of(ui, node, loc)
	next := node_ext(ui, i).a11y
	next.expanded, next.expandable = expanded.?
	a11y_props_set(ui, i, next)
}

// Says that the tree item or row `node` is selected, or is not (the
// app keeps which are: aria-selected). A clickable list whose rows do not have
// the focus is entered with Tab at the row selected last.
set_row_selected :: proc(ui: ^UI, node: Node, on: bool, loc := #caller_location) {
	i := index_of(ui, node, loc)
	next := node_ext(ui, i).a11y
	next.selected = on
	a11y_props_set(ui, i, next)
	if on do list_row_current(ui, i, selected = true)
}

// Makes `node` a live region, or not (`.Off`): when its text, or that of a
// node inside it, changes, assistive technology announces the change, at
// once (`.Assertive`) or after what the user is doing (`.Polite`).
// An alert is assertive and a status polite without it.
set_live :: proc(ui: ^UI, node: Node, live: Live, loc := #caller_location) {
	i := index_of(ui, node, loc)
	next := node_ext(ui, i).a11y
	next.live = live
	a11y_props_set(ui, i, next)
}

// Says that the value of `node` is not acceptable (a field that failed its
// validation), or that it is again (aria-invalid): CSS selects it with
// `:invalid`.
set_invalid :: proc(ui: ^UI, node: Node, on: bool, loc := #caller_location) {
	i := index_of(ui, node, loc)
	next := node_ext(ui, i).a11y
	next.invalid = on
	a11y_props_set(ui, i, next)
}

// Says that `node` must be filled in or chosen before its form is done
// (aria-required), or no longer.
set_required :: proc(ui: ^UI, node: Node, on: bool, loc := #caller_location) {
	i := index_of(ui, node, loc)
	next := node_ext(ui, i).a11y
	next.required = on
	a11y_props_set(ui, i, next)
}

// Says that the content of `node` is being updated and will change again
// (aria-busy: a screen reader waits for it to end before reading it).
set_busy :: proc(ui: ^UI, node: Node, on: bool, loc := #caller_location) {
	i := index_of(ui, node, loc)
	next := node_ext(ui, i).a11y
	next.busy = on
	a11y_props_set(ui, i, next)
}

@(private)
a11y_props_set :: proc(ui: ^UI, i: u32, props: A11y_Props) {
	old, level := node_ext(ui, i).a11y, heading_level(ui, i)
	if old == props do return
	make_ext(ui, i).a11y = props
	if old.invalid != props.invalid do restyle_state(ui, i, {.Invalid})
	if heading_level(ui, i) != level do restyle(ui, i)
	ui.dirty += {.Paint} // the backends sync after the next update
}

// A new node's, from its Desc.
@(private)
a11y_init :: proc(ui: ^UI, i: u32, desc: Desc) {
	assert(desc.role == .None || desc.role in SEMANTIC_ROLES, "gler: a node's role is one of SEMANTIC_ROLES")
	props := A11y_Props{role = desc.role, live = desc.live, invalid = desc.invalid, required = desc.required}
	if desc.role == .Heading || desc.role == .Tree_Item do props.level = u8(clamp(desc.level, 0, int(max(u8))))
	if props != {} do make_ext(ui, i).a11y = props
}

// What an announcement says and how urgently.
@(private)
A11y_Announcement :: struct {
	text: string, // ui.allocator
	live: Live,
}

// The most announcements kept for a backend that has not taken them.
@(private)
MAX_ANNOUNCEMENTS :: 16

// Tells the user `message`, as a screen reader's own speech and not as a
// change to the UI: a toast that shows for a second, a search's result
// count, a finished upload. `.Polite` waits for what the user is doing,
// `.Assertive` interrupts it (not `.Off`). Without assistive technology
// listening it goes nowhere.
announce :: proc(ui: ^UI, message: string, live := Live.Polite) {
	assert(live != .Off, "gler: an announcement is polite or assertive")
	if message == "" do return
	if ui.a11y_announcements == nil do ui.a11y_announcements = make([dynamic]A11y_Announcement, ui.allocator)
	// Past the limit the oldest go: nobody is taking them.
	for len(ui.a11y_announcements) >= MAX_ANNOUNCEMENTS {
		delete(ui.a11y_announcements[0].text, ui.allocator)
		ordered_remove(&ui.a11y_announcements, 0)
	}
	append(&ui.a11y_announcements, A11y_Announcement{clone(message, ui.allocator), live})
	ui.dirty += {.Paint} // the backends sync after the next update
}

// The announcements made since the last call, oldest first, in temp memory;
// the queue is emptied.
@(private)
a11y_take_announcements :: proc(ui: ^UI) -> []A11y_Announcement {
	if len(ui.a11y_announcements) == 0 do return nil
	out := make([]A11y_Announcement, len(ui.a11y_announcements), context.temp_allocator)
	for a, k in ui.a11y_announcements do out[k] = A11y_Announcement{clone(a.text, context.temp_allocator), a.live}
	for a in ui.a11y_announcements do delete(a.text, ui.allocator)
	clear(&ui.a11y_announcements)
	return out
}

// How long assistive technology may see an animation where it was.
@(private)
A11Y_ANIMATION_WAIT :: 500 * time.Millisecond

// Whether a backend that took the tree at `taken` can leave it: only
// animations ran since (a spinner: 10,000 nodes take 1.5 ms a frame), and
// not for long. What asks for the tree gets it as it is.
@(private)
a11y_waits :: proc(ui: ^UI, taken: time.Tick) -> bool {
	return !ui.a11y_due && time.tick_since(taken) < A11Y_ANIMATION_WAIT
}

// The accessibility tree of the UI as of its last update: the window at
// index 0, every node in document order after its parent. The nodes and one
// slice that all their `children` are parts of are allocated with
// `allocator`, the temp allocator by default; the strings are the nodes'.
a11y_tree :: proc(ui: ^UI, allocator := context.temp_allocator) -> []Accessible {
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
	added := false
	if n.style.visibility == .Visible || i == ui.root {
		at = i32(len(out))
		append(out, a11y_node(ui, i, parent, xf, xfs))
		added = true
	}
	// What ancestor_xf gives the children: only transformed boxes count.
	below := xf if is_transformed(ui, n.style) else above
	// Generated runs are part of the node's name; generated boxes are
	// labels (an empty one is left out). A paragraph's spans are part of
	// its name too; its links are children of their own.
	for c := n.first_child; c != 0; c = ui.nodes[c].next_sibling {
		if is_generated(ui, c) && ui.nodes[c].text == "" do continue
		if ui.nodes[c].kind == .Span do continue
		a11y_walk(ui, c, at, below, out, xfs)
	}
	// A group with nothing in it, no name and nothing to say is nothing to
	// assistive technology (a spacer, a bar of a chart that animates): left
	// out, so that its bounds' changes are none of its business.
	if added && i != ui.root && int(at) == len(out) - 1 && a11y_empty_group(&out[at]) do pop(out)
}

// A group that has no content (the tree's last node, with no children) to
// speak of.
@(private)
a11y_empty_group :: proc(a: ^Accessible) -> bool {
	return a.role == .Group && a.name == "" && a.description == "" && a.value == "" && a.states - {.Inert, .Disabled} == {} && a.live == .Off && a.labelled_by == {}
}

// Node `i`'s role: its kind's, or the one the app gave a node that is only
// a container, a text, a virtual list or its row, or an item's to a
// clickable box (set_role).
@(private)
a11y_role :: proc(ui: ^UI, i: u32) -> Role {
	role := a11y_kind_role(ui, i)
	given := node_ext(ui, i).a11y.role
	switch {
	case given == .None:
	case given == .Spin_Button && role == .Text_Field: return given
	case role == .Group, role == .Label, role == .List, role == .List_Item: return given
	case given in CLICKABLE_ROLES && is_clickable_box(ui, i): return given
	}
	return role
}

@(private)
a11y_kind_role :: proc(ui: ^UI, i: u32) -> Role {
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

// Node `i`'s accessible name: the app's label, else what names its kind; ""
// for none. In temp memory or the node's.
@(private)
a11y_name :: proc(ui: ^UI, i: u32) -> string {
	n := &ui.nodes[i]
	switch {
	case n.label != "":            return n.label
	case is_valid(ui, n.labelled_by): return a11y_shown_text(ui, n.labelled_by.index)
	case i == ui.root:             return ui.config.title if ui.config.title != "" || !is_window_open(ui) else "Gler" // as the window shows it
	case is_editor(ui, i), n.kind == .Dropdown: return node_ext(ui, i).placeholder // the hint, without a label
	case is_clickable_box(ui, i):  return a11y_shown_text(ui, i) // as a button's: its content's text
	// The tab list is what assistive technology moves through: the tabs'
	// label (`tabs(label = ...)`, set_label on the tabs) names it.
	case n.kind == .Tab_List && n.parent != 0 && ui.nodes[n.parent].kind == .Tabs: return ui.nodes[n.parent].label
	// A heading, tree item, row or cell that holds other nodes is named by
	// what they show.
	case (n.kind == .Col || n.kind == .Row) && a11y_role(ui, i) in CONTENT_NAMED_ROLES: return a11y_shown_text(ui, i)
	case n.kind == .Slider, n.kind == .Image, n.kind == .List, is_container(n.kind): return ""
	}
	return strings.trim_space(field_text(ui, i))
}

// Node `i` as assistive technology sees it; `xf` is its transform to the
// window, `xfs` its ancestors' (by node index).
@(private)
a11y_node :: proc(ui: ^UI, i: u32, parent: i32, xf: Affine, xfs: []Affine) -> Accessible {
	n := &ui.nodes[i]
	a := Accessible{node = handle(ui, i), parent = parent, role = a11y_role(ui, i), name = a11y_name(ui, i), description = n.tooltip, text_name = n.kind == .Text}
	props := node_ext(ui, i).a11y
	if is_valid(ui, props.described_by) do a.description, a.described = a11y_shown_text(ui, props.described_by.index), true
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
		if live(ui, ui.open_dropdown) == i {
			a.states += {.Expanded}
			// The option the keys are on, which Enter would choose.
			for p := n.first_child; p != 0; p = ui.nodes[p].next_sibling do if .Popup in ui.nodes[p].flags {
				for c := ui.nodes[p].first_child; c != 0; c = ui.nodes[c].next_sibling {
					if ui.nodes[c].kind == .Option && int(ui.nodes[c].action.value) == ui.dropdown_highlight do a.active = handle(ui, c)
				}
			}
		}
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
	if .Indeterminate in n.flags do a.states += {.Indeterminate}
	if shows_disabled(ui, i) do a.states += {.Disabled}
	if focusable(ui, i) do a.states += {.Focusable}
	if live(ui, ui.focused) == i do a.states += {.Focused}
	// Behind an open dialog: everything but the dialog's ancestors (and
	// window chrome).
	if m := top_modal(ui); m != 0 && !reachable(ui, i) && !is_ancestor_or_self(ui, i, m) do a.states += {.Inert}
	if is_valid(ui, n.labelled_by) do a.labelled_by = n.labelled_by
	if is_valid(ui, props.active) && !hidden(ui, props.active.index) do a.active = props.active
	// What the app says (a dropdown and a menu item with a submenu say it
	// themselves).
	if props.expandable && .Expandable not_in a.states {
		a.states += {.Expandable}
		if props.expanded do a.states += {.Expanded}
	}
	if props.selected do a.states += {.Selected}
	if a.role in VALUE_ROLES {
		x := node_ext(ui, i)
		a.range = {x.value, x.range[0], x.range[1]}
		if !props.determinate do a.states += {.Indeterminate}
	}
	if props.invalid do a.states += {.Invalid}
	if props.required do a.states += {.Required}
	if props.busy do a.states += {.Busy}
	a.live = props.live
	if a.live == .Off {
		#partial switch a.role {
		case .Alert:  a.live = .Assertive
		case .Status: a.live = .Polite
		}
	}
	if a.role == .Heading do a.level = props.level if props.level > 0 else 2
	if a.role == .Tree_Item do a.level = props.level
	if a.role == .List && n.kind == .List do a.place = {0, i32(ui.lists[i].count)}
	if a.role == .List_Item && .List_Row in n.flags do a.place = {n.row_index + 1, i32(ui.lists[n.parent].count)}
	// A paragraph's selection (the one the mouse made, or assistive
	// technology): offsets in its name, which is its text trimmed.
	if n.kind == .Text && n.label == "" && !is_valid(ui, n.labelled_by) && in_text_selection(ui, i) && !is_rich(ui, i) {
		full := field_text(ui, i)
		shift := gen_shift(ui, i) - (len(full) - len(strings.trim_left_space(full)))
		a.caret, a.anchor = i32(clamp(int(n.caret) + shift, 0, len(a.name))), i32(clamp(int(n.anchor) + shift, 0, len(a.name)))
	}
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

// What the app said about node `i` for assistive technology, as `tree`
// shows it: the role it gave (`role=progress-bar`, when the node took it),
// a progress bar's `value=V min=A max=B` (`indeterminate` without one),
// `level=N`, `expanded` or `collapsed`, `selected`, `active=KEY`; "" for
// none of these.
// In temp memory.
@(private)
a11y_info :: proc(ui: ^UI, i: u32) -> string {
	props := node_ext(ui, i).a11y
	if props == {} do return ""
	b := strings.builder_make(context.temp_allocator)
	word :: proc(b: ^strings.Builder, s: string) {
		if strings.builder_len(b^) > 0 do strings.write_byte(b, ' ')
		strings.write_string(b, s)
	}
	role := a11y_role(ui, i)
	if props.role != .None && role == props.role {
		word(&b, "role=")
		for c in transmute([]byte)ROLE_NAMES[role] do strings.write_byte(&b, '-' if c == ' ' else c)
	}
	if role in VALUE_ROLES {
		if props.determinate {
			x := node_ext(ui, i)
			buf: [64]byte
			word(&b, "value=")
			strings.write_string(&b, float_text(buf[:], x.value))
			strings.write_string(&b, " min=")
			strings.write_string(&b, float_text(buf[:], x.range[0]))
			strings.write_string(&b, " max=")
			strings.write_string(&b, float_text(buf[:], x.range[1]))
		} else {
			word(&b, "indeterminate")
		}
	}
	if props.level > 0 && (role == .Heading || role == .Tree_Item) {
		word(&b, "level=")
		strings.write_int(&b, int(props.level))
	}
	kind := ui.nodes[i].kind
	if props.expandable && kind != .Dropdown && !(kind == .Menu_Item && submenu_of(ui, i) != 0) do word(&b, "expanded" if props.expanded else "collapsed")
	if props.selected do word(&b, "selected")
	if is_valid(ui, props.active) {
		word(&b, "active=")
		strings.write_string(&b, node_key(ui, props.active.index))
	}
	return strings.to_string(b)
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
	if .Disabled in n.flags do return out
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
	defer ui.by_pointer = false // (Activate may click)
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
			if !is_valid(ui, node) || hidden(ui, i) || !reachable(ui, i) do return false
			emit_action(ui, i)
			return true
		}
		if click(ui, node) == .Clicked do return true
		// Covered or scrolled away: the keyboard does it (not when the
		// update removed the node: its slot may hold another).
		if !is_valid(ui, node) || !focus(ui, node) do return false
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

// Byte offset of the `n`th rune of `s` (-1 and out of range: the end).
@(private)
rune_offset :: proc(s: string, n: int) -> int {
	if n < 0 do return len(s)
	k := 0
	for _, off in s {
		if k == n do return off
		k += 1
	}
	return len(s)
}

// Characters in `s` before byte offset `at`.
@(private)
a11y_chars :: proc(s: string, at: int) -> i32 {
	return i32(utf8.rune_count_in_string(s[:clamp(at, 0, len(s))]))
}

// Where text offsets of a node of the tree (`a11y_text_of`: bytes of a
// field's value, as published; of a label's name) are in the node's own
// text, for selecting in it and asking where a point is. A password
// field's text is its mask. A paragraph's name is its displayed text
// trimmed, which its content (what the selection counts in) sits in
// after the generated run before it.
@(private)
a11y_content_offset :: proc(ui: ^UI, i: u32, at: int) -> int {
	n := &ui.nodes[i]
	switch {
	case is_field(n.kind):
		if field_opts(ui, i).password do return unmask_offset(ui, n.text, at)
		return at
	case n.kind == .Text && !is_rich(ui, i): // (an editable paragraph's text is its content as it is)
		full := field_text(ui, i)
		return at + (len(full) - len(strings.trim_left_space(full))) - gen_shift(ui, i)
	}
	return at
}

// The inverse: where byte `at` of node `i`'s own text (`offset_at`'s
// answer) is in the text the tree publishes.
@(private)
a11y_published_offset :: proc(ui: ^UI, i: u32, at: int) -> int {
	n := &ui.nodes[i]
	switch {
	case is_field(n.kind):
		if field_opts(ui, i).password do return mask_offset(ui, n.text, at)
		return at
	case n.kind == .Text && !is_rich(ui, i): // (an editable paragraph's text is its content as it is)
		full := field_text(ui, i)
		return at - (len(full) - len(strings.trim_left_space(full))) + gen_shift(ui, i)
	}
	return at
}

// Selects from character `anchor` to character `caret` of `text` (the text
// the tree publishes for `node`; a caret alone when they are equal) in a
// field or in a text the user could select (`user-select`), as the user
// would with the mouse and keys: the app gets no event, the selection is
// where a copy and the next keys take it from. A text has one selection in
// the window, which this one replaces. False for what takes none.
@(private)
a11y_select :: proc(ui: ^UI, node: Node, text: string, anchor, caret: int, loc := #caller_location) -> bool {
	i := index_of(ui, node, loc)
	n := &ui.nodes[i]
	if !a11y_operable(ui, i) || .Disabled in n.flags || anchor < 0 || caret < 0 do return false
	count := utf8.rune_count_in_string(text)
	a, c := rune_offset(text, min(anchor, count)), rune_offset(text, min(caret, count))
	switch {
	case is_field(n.kind):
		set_selection(ui, node, a11y_content_offset(ui, i, a), a11y_content_offset(ui, i, c))
	case selectable(ui, i):
		content := content_text(ui, i)
		from, to := rune_start(content, clamp(a11y_content_offset(ui, i, a), 0, len(content))), rune_start(content, clamp(a11y_content_offset(ui, i, c), 0, len(content)))
		select_texts(ui, i, from, i, to)
		ui.last_edit = .None
	case:
		return false
	}
	return true
}

// Where in node `i`'s text the window point `p` is, in characters of the
// text the tree publishes (`text`); -1 for a point outside it, or a node
// that shows no text it can place a point in.
@(private)
a11y_offset_at :: proc(ui: ^UI, node: Node, text: string, p: [2]f32) -> int {
	i := index_of(ui, node)
	n := &ui.nodes[i]
	if !(is_field(n.kind) || n.kind == .Text) || !a11y_operable(ui, i) do return -1
	r := n.rect
	if p.x < r.x || p.y < r.y || p.x >= r.x + r.w || p.y >= r.y + r.h do return -1
	at := a11y_published_offset(ui, i, offset_at(ui, i, p))
	return int(a11y_chars(text, at))
}

// How `ScrollTo` of AT-SPI wants a node placed in what scrolls it
// (AtspiScrollType, in its order).
@(private)
A11y_Scroll :: enum u8 {
	Top_Left,
	Bottom_Right,
	Top_Edge,
	Bottom_Edge,
	Left_Edge,
	Right_Edge,
	Anywhere, // the least scrolling that shows it
}

// Scrolls the containers around `node`, innermost first, to bring it into
// view as `how` says (aligning its edge with the container's, or the least
// that shows it), or with `to` given to where its top left lands, as far as
// their ranges let it (window px). It moves at once, not as `scroll-behavior`
// says: whoever asks reads the node's bounds next. True when anything
// scrolled.
@(private)
a11y_scroll :: proc(ui: ^UI, node: Node, how: A11y_Scroll, to: Maybe([2]f32) = nil, loc := #caller_location) -> bool {
	i := index_of(ui, node, loc)
	if !a11y_operable(ui, i) do return false
	if how == .Anywhere && to == nil do return bring_into_view(ui, i)
	changed := false
	for a := clip_parent(ui, i); a != 0; a = clip_parent(ui, a) {
		if !clips(ui, a) do continue
		update(ui)
		if !is_valid(ui, node) do return changed
		r := ui.nodes[i].rect
		pb := padding_box(ui, a)
		node_at := [2][2]f32{{r.x, r.x + r.w}, {r.y, r.y + r.h}} // [axis][start, end]
		box := [2][2]f32{{pb.x, pb.x + pb.w}, {pb.y, pb.y + pb.h}}
		sign := scroll_sign(ui, a)
		target := ui.nodes[a].scroll
		for axis in 0 ..< 2 {
			// How far the node must move on screen along this axis.
			move: f32
			switch point, point_given := to.?; {
			case point_given:
				move = point[axis] - node_at[axis][0]
			case how == .Top_Left || (how == .Top_Edge && axis == 1) || (how == .Left_Edge && axis == 0):
				move = box[axis][0] - node_at[axis][0]
			case how == .Bottom_Right || (how == .Bottom_Edge && axis == 1) || (how == .Right_Edge && axis == 0):
				move = box[axis][1] - node_at[axis][1]
			}
			target[axis] = clamp(target[axis] - move * sign[axis], 0, ui.nodes[a].scroll_max[axis])
		}
		if target != ui.nodes[a].scroll {
			cancel_smooth(ui, a)
			ui.nodes[a].scroll = target
			scroll_moved(ui, a)
			changed = true
		}
	}
	update(ui)
	return changed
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
	Relations, // the node that names it, the active row
	Attributes, // heading level, live region, place in a virtual list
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
			if a.labelled_by != b.labelled_by || a.active != b.active do kinds += {.Relations}
			if a.level != b.level || a.live != b.live || a.place != b.place do kinds += {.Attributes}
		}
		if kinds != {} do append(&out, A11y_Change{a.node, i32(k), kinds})
	}
	return out[:]
}

// What change `ch` of `cur` (against `prev`) says in a live region, for the
// systems that want it as an announcement: a text that changed or came in a
// region that was there before (an alert that comes is said too, as in
// browsers). `.Off` when it says nothing.
@(private)
a11y_live_change :: proc(prev: []Accessible, prev_at: []i32, cur: []Accessible, ch: A11y_Change) -> Live {
	a := &cur[ch.index]
	if !a.text_name || a.name == "" || ch.kinds & {.Added, .Name} == {} do return .Off
	for r := ch.index; r >= 0; r = cur[r].parent do if cur[r].live != .Off {
		_, there := a11y_index_of(prev, prev_at, cur[r].node)
		return cur[r].live if there || cur[r].live == .Assertive else .Off
	}
	return .Off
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

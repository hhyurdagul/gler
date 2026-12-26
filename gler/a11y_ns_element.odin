#+build darwin:default
package gler

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import NS "core:sys/darwin/Foundation"

// What an element answers and does (a11y_ns.odin): the methods AppKit calls
// on it, each from the published tree brought up to date. An element whose
// node or UI is gone has no attributes and no actions. Text ranges are in
// UTF-16 units, as NSString counts.

// The UI and the tree index of `element`; false when it is gone.
@(private)
ns_resolve :: proc(element: Ns_Id) -> (ui: ^UI, k: i32, ok: bool) {
	ref := ns_ref(element)^
	if ref.ui == nil || !is_valid(ref.ui, ref.node) do return
	ns_refresh(ref.ui)
	b := &ref.ui.a11y_backend
	k, ok = a11y_index_of(b.tree, b.at, ref.node)
	return ref.ui, k, ok
}

// --- What it is ---

@(private)
ns_yes :: proc "c" (self: Ns_Id, cmd: NS.SEL) -> bool {
	return true
}

@(private)
ns_element_there :: proc "c" (self: Ns_Id, cmd: NS.SEL) -> bool {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	if ns_ref(self).leaving do return true
	ui, k := ns_resolve(self) or_return
	return ns_fate(ui.a11y_backend.tree, k) == .Shown
}

@(private)
ns_element_ignored :: proc "c" (self: Ns_Id, cmd: NS.SEL) -> bool {
	return !ns_element_there(self, cmd)
}

@(private)
ns_element_role :: proc "c" (self: Ns_Id, cmd: NS.SEL) -> Ns_Id {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui, k, ok := ns_resolve(self)
	return ns_value(ui, k, .Role) if ok else nil
}

@(private)
ns_element_parent :: proc "c" (self: Ns_Id, cmd: NS.SEL) -> Ns_Id {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui, k, ok := ns_resolve(self)
	return ns_value(ui, k, .Parent) if ok else nil
}

@(private)
ns_element_children :: proc "c" (self: Ns_Id, cmd: NS.SEL) -> Ns_Id {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui, k, ok := ns_resolve(self)
	return ns_children(ui, k) if ok else ns_array(nil)
}

@(private)
ns_element_frame :: proc "c" (self: Ns_Id, cmd: NS.SEL) -> NS.Rect {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui, k, ok := ns_resolve(self)
	return ns_to_screen(ui, ui.a11y_backend.tree[k].bounds) if ok else {}
}

@(private)
ns_element_hit_test :: proc "c" (self: Ns_Id, cmd: NS.SEL, point: NS.Point) -> Ns_Id {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui, _, ok := ns_resolve(self)
	return ns_hit(ui, ns_from_screen(ui, point)) if ok else nil
}

@(private)
ns_element_focused :: proc "c" (self: Ns_Id, cmd: NS.SEL) -> Ns_Id {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui, _, ok := ns_resolve(self)
	return ns_focused(ui) if ok else nil
}

// How `a` shows: a number field is a field.
@(private)
ns_role :: proc(a: ^Accessible) -> Ns_Role {
	if a.role == .Spin_Button && .Editable in a.states do return NS_ROLES[.Text_Field]
	return NS_ROLES[a.role]
}

// --- Attributes ---

// It has text a client reads by range: a field, a text.
@(private)
ns_has_text :: proc(a: ^Accessible) -> bool {
	return .Editable in a.states || (a.role == .Label && a.text_name)
}

// Its value is a number with a range.
@(private)
ns_has_range :: proc(a: ^Accessible) -> bool {
	return a.role == .Slider || a.role in VALUE_ROLES
}

// The attributes `tree[k]` has.
@(private)
ns_attributes :: proc(ui: ^UI, k: i32) -> bit_set[Ns_Attr] {
	b := &ui.a11y_backend
	a := &b.tree[k]
	r := ns_role(a)
	out: bit_set[Ns_Attr] = {.Role, .Role_Description, .Enabled, .Focused, .Parent, .Window, .Top_Level, .Position, .Size, .Children}
	if r.subrole != "" do out += {.Subrole}
	if a.role != .Label {
		switch {
		case ns_title_element(ui, k) >= 0: out += {.Title_Element}
		case r.titled:                     out += {.Title}
		case:                              out += {.Description}
		}
	}
	if a.description != "" do out += {.Help}
	if ui.nodes[a.node.index].id != "" do out += {.Identifier}
	if .Expandable in a.states do out += {.Expanded}
	if .Busy in a.states do out += {.Busy}
	if a.live != .Off do out += {.Live}
	if ns_has_text(a) do out += {.Value, .Character_Count, .Selected_Text, .Selected_Range, .Visible_Range}
	if .Editable in a.states do out += {.Caret_Line, .Placeholder}
	if ns_has_range(a) {
		out += {.Value, .Min_Value, .Max_Value}
		if a.value != "" && .Editable not_in a.states do out += {.Value_Description}
	}
	#partial switch a.role {
	case .Text_Field, .Text_Area, .Password_Text, .Combo_Box, .Check_Box, .Switch, .Radio_Group, .Slider, .Spin_Button:
		out += {.Required, .Invalid}
	}
	#partial switch a.role {
	case .Label, .Check_Box, .Switch, .Radio_Button, .Combo_Box, .Heading: out += {.Value}
	case .Slider, .Separator, .Splitter: out += {.Orientation}
	case .Tab:           out += {.Value, .Selected}
	case .Tab_List:      out += {.Value, .Tabs, .Selected_Children}
	case .Option:        out += {.Selected}
	case .List_Box, .Menu: out += {.Selected_Children}
	case .Dialog:        out += {.Modal}
	case .Tree:          out += {.Rows, .Visible_Rows, .Selected_Rows, .Row_Count}
	case .Table:         out += {.Rows, .Visible_Rows, .Selected_Rows, .Row_Count, .Column_Count, .Column_Headers}
	case .Table_Row:     out += {.Selected, .Index}
	case .Cell, .Column_Header: out += {.Row_Range, .Column_Range}
	case .Tree_Item:
		out += {.Selected, .Index, .Disclosing}
		if a.level > 0 do out += {.Disclosure_Level, .Disclosed_Rows, .Disclosed_By_Row}
	}
	return out
}

// The value of `attr` of `tree[k]`, autoreleased; nil for none.
@(private)
ns_value :: proc(ui: ^UI, k: i32, attr: Ns_Attr) -> Ns_Id {
	b := &ui.a11y_backend
	tree := b.tree
	a := &tree[k]
	r := ns_role(a)
	switch attr {
	case .Role:    return ns_string(r.role)
	case .Subrole: return ns_string(r.subrole) if r.subrole != "" else nil
	case .Role_Description:
		if r.description != "" do return ns_string(r.description)
		return NSAccessibilityRoleDescription(ns_string(r.role), ns_string(r.subrole) if r.subrole != "" else nil)
	case .Title:       return ns_string(a.name if r.titled else "")
	case .Description: return ns_string(a.name if !r.titled else "")
	case .Title_Element:
		by := ns_title_element(ui, k)
		return ns_element(ui, by) if by >= 0 else nil
	case .Help: return ns_string(a.description)
	case .Placeholder:
		// (Without a label it is the field's name already.)
		hint := node_ext(ui, a.node.index).placeholder
		return ns_string(hint if hint != a.name else "")
	case .Value:
		switch {
		case ns_has_text(a): return ns_string(a11y_text_of(a))
		case ns_has_range(a): return ns_float(a.range[0]) if .Indeterminate not_in a.states else nil
		}
		#partial switch a.role {
		case .Label:                             return ns_string(a.name)
		case .Combo_Box:                         return ns_string(a.value)
		case .Check_Box, .Switch, .Radio_Button: return ns_int(2 if .Indeterminate in a.states else int(.Checked in a.states))
		case .Tab:                               return ns_int(int(.Selected in a.states))
		case .Heading:                           return ns_int(int(a.level))
		case .Tab_List:
			for c in a.children do if .Selected in tree[c].states do return ns_element(ui, c)
		}
		return nil
	case .Value_Description: return ns_string(a.value)
	case .Min_Value:         return ns_float(a.range[1])
	case .Max_Value:         return ns_float(a.range[2])
	case .Orientation:
		return ns_string("AXVerticalOrientation" if a.bounds.h > a.bounds.w else "AXHorizontalOrientation")
	case .Enabled:    return ns_bool(a.states & {.Disabled, .Inert} == {})
	case .Focused:    return ns_bool(a.node == ns_place(ui, tree, b.at))
	case .Selected:   return ns_bool(.Selected in a.states)
	case .Expanded, .Disclosing: return ns_bool(.Expanded in a.states)
	case .Disclosure_Level: return ns_int(max(int(a.level) - 1, 0))
	case .Disclosed_Rows, .Disclosed_By_Row:
		// Rows of a tree in a flat list: by their levels.
		rows, _ := ns_rows(tree, ns_row_owner(tree, k))
		at := ns_index_in(rows, k)
		if at < 0 do return nil
		if attr == .Disclosed_By_Row {
			#reverse for up in rows[:at] do if tree[up].level < a.level do return ns_element(ui, up)
			return nil
		}
		list := make([dynamic]i32, context.temp_allocator)
		for down in rows[at + 1:] {
			if tree[down].level <= a.level do break
			if tree[down].level == a.level + 1 do append(&list, down)
		}
		return ns_elements(ui, list[:])
	case .Required: return ns_bool(.Required in a.states)
	case .Invalid:  return ns_string("true" if .Invalid in a.states else "false")
	case .Busy:     return ns_bool(.Busy in a.states)
	case .Modal:    return ns_bool(.Modal in a.states)
	case .Live:     return ns_string("assertive" if a.live == .Assertive else "polite")
	case .Identifier: return ns_string(ui.nodes[a.node.index].id)
	case .Parent:
		p := ns_parent(tree, k)
		return ns_element(ui, p) if p > 0 else objc_send(Ns_Id, b.view, "window") // (the view itself is no element)
	case .Window, .Top_Level: return objc_send(Ns_Id, b.view, "window")
	case .Position: return objc_send(Ns_Id, NS.Value, "valueWithPoint:", ns_to_screen(ui, a.bounds).origin)
	case .Size:     return objc_send(Ns_Id, NS.Value, "valueWithSize:", ns_to_screen(ui, a.bounds).size)
	case .Children: return ns_children(ui, k)
	case .Selected_Children, .Tabs:
		all := make([dynamic]i32, context.temp_allocator)
		ns_add_children(tree, k, &all)
		list := make([dynamic]i32, context.temp_allocator)
		for c in all do if tree[c].role == .Tab if attr == .Tabs else .Selected in tree[c].states do append(&list, c)
		return ns_elements(ui, list[:])
	case .Rows, .Visible_Rows, .Selected_Rows, .Row_Count, .Column_Count, .Column_Headers:
		rows, columns := ns_rows(tree, k)
		list := make([dynamic]i32, context.temp_allocator)
		#partial switch attr {
		case .Row_Count:    return ns_int(len(rows))
		case .Column_Count: return ns_int(columns)
		case .Rows:         return ns_elements(ui, rows)
		case .Visible_Rows: for row in rows do if tree[row].bounds.w > 0 && tree[row].bounds.h > 0 do append(&list, row)
		case .Selected_Rows: for row in rows do if .Selected in tree[row].states do append(&list, row)
		case .Column_Headers: for j := k + 1; int(j) < len(tree) && tree[j].parent >= k; j += 1 do if tree[j].role == .Column_Header do append(&list, j)
		}
		return ns_elements(ui, list[:])
	case .Index:
		rows, _ := ns_rows(tree, ns_row_owner(tree, k))
		return ns_int(max(ns_index_in(rows, k), 0))
	case .Row_Range, .Column_Range:
		row, column := ns_cell_place(tree, k)
		at := row if attr == .Row_Range else column
		return ns_range(at, at + 1) if at >= 0 else nil
	case .Character_Count: return ns_int(ns_units(a11y_text_of(a)))
	case .Selected_Text:
		return ns_string(a11y_text_of(a)[min(a.caret, a.anchor):max(a.caret, a.anchor)])
	case .Selected_Range:
		text := a11y_text_of(a)
		return ns_range(ns_units(text[:min(a.caret, a.anchor)]), ns_units(text[:max(a.caret, a.anchor)]))
	case .Visible_Range: return ns_range(0, ns_units(a11y_text_of(a)))
	case .Caret_Line:    return ns_int(ns_line_at(ns_line_starts(ui, a), int(a.caret)))
	}
	return nil
}

// Where the element that names a control is in the tree: a text beside it
// (set_labelled_by), -1 for none or one that does not show.
@(private)
ns_title_element :: proc(ui: ^UI, k: i32) -> i32 {
	b := &ui.a11y_backend
	a := &b.tree[k]
	if a.labelled_by == {} do return -1
	#partial switch a.role {
	case .Text_Field, .Text_Area, .Password_Text, .Combo_Box, .Check_Box, .Switch, .Radio_Group, .Slider, .Spin_Button, .Progress_Bar, .List:
	case: return -1 // (a dialog's or landmark's name is its own: AppKit's clients look for title elements on controls)
	}
	by, ok := a11y_index_of(b.tree, b.at, a.labelled_by)
	return by if ok && ns_fate(b.tree, by) == .Shown else -1
}

// The attribute called `name`.
@(private)
ns_attr_of :: proc(object: Ns_Id) -> (Ns_Attr, bool) {
	name := ns_text(object) or_else ""
	for s, attr in NS_ATTRS do if s == name do return attr, true
	return .Role, false
}

@(private)
ns_attribute_names :: proc "c" (self: Ns_Id, cmd: NS.SEL) -> Ns_Id {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	list := make([dynamic]string, context.temp_allocator)
	if ui, k, ok := ns_resolve(self); ok do for attr in ns_attributes(ui, k) do append(&list, NS_ATTRS[attr])
	return ns_strings(list[:])
}

@(private)
ns_attribute_value :: proc "c" (self: Ns_Id, cmd: NS.SEL, name: Ns_Id) -> Ns_Id {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui, k, ok := ns_resolve(self)
	if !ok do return nil
	attr, known := ns_attr_of(name)
	return ns_value(ui, k, attr) if known && attr in ns_attributes(ui, k) else nil
}

// Whether a client may set `attr` of `tree[k]`.
@(private)
ns_settable :: proc(ui: ^UI, k: i32, attr: Ns_Attr) -> bool {
	a := &ui.a11y_backend.tree[k]
	i := a.node.index
	can := a11y_actions(ui, i)
	edits := .Editable in a.states && a.states & {.Read_Only, .Disabled} == {} && a11y_operable(ui, i)
	#partial switch attr {
	case .Focused:       return .Focus in can
	case .Value:         return edits || (a.role == .Slider && .Increment in can)
	case .Selected_Text: return edits
	case .Selected_Range: return ns_has_text(a) && .Disabled not_in a.states && a11y_operable(ui, i) && (.Editable in a.states || selectable(ui, i))
	case .Selected:      return .Activate in can && attr in ns_attributes(ui, k)
	case .Expanded:      return .Expandable in a.states && (.Expand in can || (.Activate in can && a.role != .Tree_Item)) // (pressing a tree's item is for selecting it)
	}
	return false
}

@(private)
ns_attribute_settable :: proc "c" (self: Ns_Id, cmd: NS.SEL, name: Ns_Id) -> bool {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui, k := ns_resolve(self) or_return
	attr := ns_attr_of(name) or_return
	return ns_settable(ui, k, attr)
}

@(private)
ns_attribute_set :: proc "c" (self: Ns_Id, cmd: NS.SEL, value, name: Ns_Id) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui, k, ok := ns_resolve(self)
	if !ok do return
	context.allocator = ui.allocator
	attr, known := ns_attr_of(name)
	if !known || !ns_settable(ui, k, attr) do return
	a := &ui.a11y_backend.tree[k]
	node := a.node
	number, is_number := ns_number(value)
	on := is_number && number != 0
	done := false
	#partial switch attr {
	case .Focused:
		switch {
		case on: done = a11y_do(ui, node, .Focus)
		case live(ui, ui.focused) == node.index:
			blur(ui)
			done = true
		}
	case .Value:
		if a.role == .Slider {
			done = is_number && a11y_set_value(ui, node, number)
		} else if text, is_text := ns_text(value); is_text {
			done = a11y_set_text(ui, node, text)
		}
	case .Selected_Text:
		text := ns_text(value) or_break
		old := a11y_text_of(a)
		from, to := int(min(a.caret, a.anchor)), int(max(a.caret, a.anchor))
		done = a11y_set_text(ui, node, strings.concatenate({old[:from], text, old[to:]}, context.temp_allocator), from + len(text))
	case .Selected_Range:
		r := ns_range_of(value) or_break
		text := a11y_text_of(a)
		from, to := ns_bytes(text, r)
		done = a11y_select(ui, node, text, int(a11y_chars(text, from)), int(a11y_chars(text, to)))
	case .Selected:
		if on != (.Selected in a.states) do done = a11y_do(ui, node, .Activate)
	case .Expanded:
		if on == (.Expanded in a.states) do break
		done = a11y_do(ui, node, .Expand if on else .Collapse) || a11y_do(ui, node, .Activate)
	}
	if done do ns_done(ui)
}

// --- Rows and cells ---

// The rows of table or tree `k`, and the most cells one has.
@(private)
ns_rows :: proc(tree: []Accessible, k: i32) -> (rows: []i32, columns: int) {
	if k < 0 do return
	out := make([dynamic]i32, context.temp_allocator)
	cells := 0
	for j := k + 1; int(j) < len(tree) && tree[j].parent >= k; j += 1 {
		#partial switch tree[j].role {
		case .Table_Row, .Tree_Item:
			append(&out, j)
			cells = 0
		case .Cell, .Column_Header:
			cells += 1
			columns = max(columns, cells)
		}
	}
	return out[:], columns
}

// The table or tree that row (or cell) `k` is in; -1 for none.
@(private)
ns_row_owner :: proc(tree: []Accessible, k: i32) -> i32 {
	for p := tree[k].parent; p > 0; p = tree[p].parent do if tree[p].role == .Table || tree[p].role == .Tree do return p
	return -1
}

@(private)
ns_index_in :: proc(list: []i32, k: i32) -> int {
	for row, j in list do if row == k do return j
	return -1
}

// The row and the column of cell `k`; -1 outside a row.
@(private)
ns_cell_place :: proc(tree: []Accessible, k: i32) -> (row, column: int) {
	r := tree[k].parent
	for r > 0 && tree[r].role != .Table_Row && tree[r].role != .Tree_Item do r = tree[r].parent
	if r <= 0 do return -1, -1
	for j in r + 1 ..< k do if tree[j].role == .Cell || tree[j].role == .Column_Header do column += 1
	rows, _ := ns_rows(tree, ns_row_owner(tree, r))
	return ns_index_in(rows, r), column
}

// --- Text ---

// The UTF-16 units of `s`.
@(private)
ns_units :: proc(s: string) -> (n: int) {
	for r in s do n += 2 if r > 0xffff else 1
	return
}

// The byte offset in `s` of UTF-16 unit `at`: a character's start (that of
// the character `at` is inside of), the end past it.
@(private)
ns_byte :: proc(s: string, at: int) -> int {
	n := 0
	for r, off in s {
		n += 2 if r > 0xffff else 1
		if n > at do return off
	}
	return len(s)
}

// The bytes of `s` that `r` covers.
@(private)
ns_bytes :: proc(s: string, r: NS.Range) -> (from, to: int) {
	units := NS.UInteger(ns_units(s))
	start := min(r.location, units)
	return ns_byte(s, int(start)), ns_byte(s, int(start + min(r.length, units - start)))
}

// Where the lines of `a`'s text start, in bytes: as laid out in a field, at
// line breaks elsewhere.
@(private)
ns_line_starts :: proc(ui: ^UI, a: ^Accessible) -> []int {
	i := a.node.index
	text := a11y_text_of(a)
	out := make([dynamic]int, context.temp_allocator)
	append(&out, 0)
	if .Multiline in a.states && edit_value(ui, i) == text {
		for l in value_lines(ui, i) do if l.start > out[len(out) - 1] do append(&out, l.start)
	} else {
		for ch, off in text do if ch == '\n' do append(&out, off + 1)
	}
	return out[:]
}

@(private)
ns_line_at :: proc(starts: []int, at: int) -> int {
	k := 0
	for s, j in starts do if s <= at do k = j
	return k
}

@(private)
ns_param_names :: proc "c" (self: Ns_Id, cmd: NS.SEL) -> Ns_Id {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	list := make([dynamic]string, context.temp_allocator)
	if ui, k, ok := ns_resolve(self); ok {
		a := &ui.a11y_backend.tree[k]
		if ns_has_text(a) do for p in Ns_Param do if p != .Cell do append(&list, NS_PARAMS[p])
		if a.role == .Table do append(&list, NS_PARAMS[.Cell])
	}
	return ns_strings(list[:])
}

@(private)
ns_param_value :: proc "c" (self: Ns_Id, cmd: NS.SEL, name, param: Ns_Id) -> Ns_Id {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui, k, ok := ns_resolve(self)
	if !ok do return nil
	a := &ui.a11y_backend.tree[k]
	asked := ns_text(name) or_else ""
	which: Ns_Param
	found := false
	for s, p in NS_PARAMS do if s == asked do which, found = p, true
	if !found || (a.role != .Table if which == .Cell else !ns_has_text(a)) do return nil
	text := a11y_text_of(a)
	switch which {
	case .String, .Attributed_String, .Bounds:
		r, is_range := ns_range_of(param)
		if !is_range do return nil
		from, to := ns_bytes(text, r)
		#partial switch which {
		case .String: return ns_string(text[from:to])
		case .Attributed_String:
			out := objc_send(Ns_Id, objc_send(Ns_Id, NS.AttributedString, "alloc"), "initWithString:", ns_string(text[from:to]))
			return objc_send(Ns_Id, out, "autorelease")
		}
		return objc_send(Ns_Id, NS.Value, "valueWithRect:", ns_to_screen(ui, ns_text_bounds(ui, a, from, to)))
	case .Style_Range: return ns_range(0, ns_units(text))
	case .Character_Range, .Line:
		n, is_number := ns_number(param)
		if !is_number || !(n >= 0) || n > f64(max(i32)) do return nil
		at := ns_byte(text, int(n))
		if which == .Line do return ns_int(ns_line_at(ns_line_starts(ui, a), at))
		return ns_grapheme(ui, text, at)
	case .Range_At:
		if !ns_holds(param, "CGPoint") do return nil
		at := a11y_offset_at(ui, a.node, text, ns_from_screen(ui, objc_send(NS.Point, param, "pointValue")))
		return ns_grapheme(ui, text, rune_offset(text, at)) if at >= 0 else nil
	case .Line_Range:
		n, is_number := ns_number(param)
		starts := ns_line_starts(ui, a)
		if !is_number || !(n >= 0) || n >= f64(len(starts)) do return nil
		line := int(n)
		return ns_range(ns_units(text[:starts[line]]), ns_units(text[:starts[line + 1] if line + 1 < len(starts) else len(text)]))
	case .Cell:
		if param == nil || !objc_send(bool, param, "isKindOfClass:", intrinsics.objc_find_class("NSArray")) || objc_send(NS.UInteger, param, "count") != 2 do return nil
		column, column_ok := ns_number(objc_send(Ns_Id, param, "objectAtIndex:", NS.UInteger(0)))
		row, row_ok := ns_number(objc_send(Ns_Id, param, "objectAtIndex:", NS.UInteger(1)))
		tree := ui.a11y_backend.tree
		rows, _ := ns_rows(tree, k)
		if !column_ok || !row_ok || !(row >= 0) || row >= f64(len(rows)) do return nil
		r := rows[int(row)]
		at := 0
		for j := r + 1; int(j) < len(tree) && tree[j].parent >= r; j += 1 do if tree[j].role == .Cell || tree[j].role == .Column_Header {
			if f64(at) == column do return ns_element(ui, j)
			at += 1
		}
	}
	return nil
}

// The range of the character (grapheme) that byte `at` of `text` is in.
@(private)
ns_grapheme :: proc(ui: ^UI, text: string, at: int) -> Ns_Id {
	if at >= len(text) do return ns_range(ns_units(text), ns_units(text))
	from := prev_grapheme(ui, text, at + 1)
	return ns_range(ns_units(text[:from]), ns_units(text[:next_grapheme(ui, text, from)]))
}

// The box around bytes `from` to `to` of `a`'s text, window coordinates;
// for an empty range the edge the caret is at, `a`'s box when none of it
// shows.
@(private)
ns_text_bounds :: proc(ui: ^UI, a: ^Accessible, from, to: int) -> Rect {
	text := a11y_text_of(a)
	from, to := from, to
	caret := from == to
	after := caret && from >= len(text) // the caret is at the end of what comes before it
	if caret {
		if after {
			from = prev_grapheme(ui, text, from)
		} else {
			to = next_grapheme(ui, text, from)
		}
	}
	rects := a11y_text_rects(ui, a, from, to)
	if len(rects) == 0 do return a.bounds
	r := rects[0]
	for o in rects[1:] {
		x, y := min(r.x, o.x), min(r.y, o.y)
		r = {x, y, max(r.x + r.w, o.x + o.w) - x, max(r.y + r.h, o.y + o.h) - y}
	}
	if caret {
		if after do r.x += r.w
		r.w = 0
	}
	return r
}

// --- Actions ---

@(private)
ns_actions :: proc(ui: ^UI, k: i32) -> bit_set[Ns_Action] {
	a := &ui.a11y_backend.tree[k]
	i := a.node.index
	if !a11y_operable(ui, i) do return {}
	can := a11y_actions(ui, i)
	out: bit_set[Ns_Action] = {.Scroll}
	if .Activate in can do out += {.Press}
	if .Increment in can do out += {.Increment, .Decrement}
	if .Focus in can do out += {.Show_Menu}
	if .Editable in a.states && .Multiline not_in a.states && .Focus in can do out += {.Confirm}
	#partial switch a.role {
	case .Dialog, .Menu, .List_Box: out += {.Cancel}
	case .Combo_Box:                if .Expanded in a.states do out += {.Cancel}
	}
	return out
}

@(private)
ns_action_names :: proc "c" (self: Ns_Id, cmd: NS.SEL) -> Ns_Id {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	list := make([dynamic]string, context.temp_allocator)
	if ui, k, ok := ns_resolve(self); ok do for action in ns_actions(ui, k) do append(&list, NS_ACTIONS[action])
	return ns_strings(list[:])
}

@(private)
ns_action_description :: proc "c" (self: Ns_Id, cmd: NS.SEL, name: Ns_Id) -> Ns_Id {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	if (ns_text(name) or_else "") == NS_ACTIONS[.Scroll] do return ns_string("scroll into view")
	return NSAccessibilityActionDescription(name)
}

@(private)
ns_action_perform :: proc "c" (self: Ns_Id, cmd: NS.SEL, name: Ns_Id) {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ui, k, ok := ns_resolve(self)
	if !ok do return
	context.allocator = ui.allocator
	asked := ns_text(name) or_else ""
	can := ns_actions(ui, k)
	node := ui.a11y_backend.tree[k].node
	for s, action in NS_ACTIONS do if s == asked && action in can {
		done := false
		switch action {
		case .Press:     done = a11y_do(ui, node, .Activate)
		case .Increment: done = a11y_do(ui, node, .Increment)
		case .Decrement: done = a11y_do(ui, node, .Decrement)
		case .Confirm:
			done = a11y_do(ui, node, .Focus)
			if done do key_down(ui, .Enter)
		case .Cancel:
			// A popup closes whatever has the focus; Escape is for the top one
			// of the others.
			#partial switch ui.nodes[node.index].kind {
			case .Dropdown: done = a11y_do(ui, node, .Collapse)
			case .Col:      done = live(ui, ui.open_dropdown) != 0 && a11y_do(ui, ui.open_dropdown, .Collapse)
			case:
				key_down(ui, .Escape)
				done = true
			}
		case .Show_Menu:
			done = a11y_do(ui, node, .Expand)
			if !done && a11y_do(ui, node, .Focus) {
				key_down(ui, .Menu)
				done = true
			}
		case .Scroll: done = a11y_scroll(ui, node, .Anywhere)
		}
		if done do ns_done(ui)
		return
	}
}

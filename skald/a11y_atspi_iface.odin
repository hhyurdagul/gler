#+build linux
package skald

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"

// Requests

// Answers a method call on one of our objects (tree index; -1: the root).
@(private)
a11y_call :: proc(ui: ^UI, m: ^Dbus_Message) {
	b := &ui.a11y_backend
	// Clients ask for a cache of the whole tree first.
	if m.path == ATSPI_CACHE {
		if m.member != "GetItems" {
			a11y_error(b, m, "org.freedesktop.DBus.Error.UnknownMethod", fmt.tprintf("no method %s.%s(%s) on %s", m.interface, m.member, m.signature, m.path))
			return
		}
		a11y_refresh(ui)
		w := a11y_ret(b, m, "a((so)(so)(so)iiassusau)")
		mark := dbus_w_array_begin(&w, 8)
		a11y_w_item(ui, &w, b.tree, -1, -1)
		// Each node's place among its parent's children: counted as the
		// tree goes, which lists them in order.
		seen := make([]i32, len(b.tree), context.temp_allocator)
		for a, k in b.tree {
			at := i32(0)
			if a.parent >= 0 {
				at = seen[a.parent]
				seen[a.parent] += 1
			}
			a11y_w_item(ui, &w, b.tree, i32(k), at)
		}
		dbus_w_array_end(&w, mark)
		a11y_ret_end(&w, m)
		return
	}
	k, found := a11y_object(ui, m.path)
	if !found {
		a11y_error(b, m, "org.freedesktop.DBus.Error.UnknownObject", fmt.tprintf("no object %s", m.path))
		return
	}
	switch a11y_dispatch(ui, k, m) {
	case .Done:
	case .Unknown_Method:
		a11y_error(b, m, "org.freedesktop.DBus.Error.UnknownMethod", fmt.tprintf("no method %s.%s(%s) on %s", m.interface, m.member, m.signature, m.path))
	case .Invalid_Args:
		a11y_error(b, m, "org.freedesktop.DBus.Error.InvalidArgs", fmt.tprintf("invalid arguments to %s.%s", m.interface, m.member))
	}
}

// The tree index of the object at `path` in a fresh tree (-1: the root).
@(private)
a11y_object :: proc(ui: ^UI, path: string) -> (i32, bool) {
	b := &ui.a11y_backend
	if path == ATSPI_ROOT {
		a11y_refresh(ui)
		return -1, true
	}
	if !strings.has_prefix(path, ATSPI_PATH) do return 0, false
	tail := path[len(ATSPI_PATH):]
	sep := strings.index_byte(tail, '_')
	if sep < 0 do return 0, false
	index, ok1 := strconv.parse_u64_of_base(tail[:sep], 10)
	gen, ok2 := strconv.parse_u64_of_base(tail[sep + 1:], 10)
	if !ok1 || !ok2 || index > u64(max(u32)) || gen > u64(max(u32)) do return 0, false
	node := Node{u32(index), u32(gen)}
	if !valid(ui, node) do return 0, false
	a11y_refresh(ui)
	return a11y_index_of(b.tree, b.at, node)
}

@(private)
a11y_path :: proc(node: Node) -> string {
	return fmt.tprintf("%s%d_%d", ATSPI_PATH, node.index, node.gen)
}

// What node `a` of the tree takes besides the root's own (k < 0).
@(private)
a11y_ifaces :: proc(ui: ^UI, a: ^Accessible) -> bit_set[A11y_Iface] {
	out: bit_set[A11y_Iface] = {.Accessible, .Component}
	if a11y_actions(ui, a.node.index) != {} do out += {.Action}
	if a.role == .Slider || a.role in VALUE_ROLES do out += {.Value}
	if a.text_name || a.role == .Combo_Box || .Editable in a.states do out += {.Text}
	if .Editable in a.states && .Read_Only not_in a.states do out += {.Editable_Text}
	return out
}

// An object of the tree as the cache lists it (`tree[k]`, -1: the
// application root): (its reference, the application's, its parent's, its
// index in its parent, its child count, interfaces, name, role,
// description, states).
@(private)
a11y_w_item :: proc(ui: ^UI, w: ^Dbus_Writer, tree: []Accessible, k: i32, index: i32) {
	b := &ui.a11y_backend
	dbus_w_struct(w)
	a11y_w_obj_in(b, tree, w, k)
	a11y_w_obj_in(b, tree, w, -1)
	name, description := "", ""
	role: u32 = ATSPI_APPLICATION_ROLE
	ifaces: bit_set[A11y_Iface] = {.Accessible, .Application}
	children := i32(min(len(tree), 1))
	states: u64
	if k >= 0 {
		a := &tree[k]
		a11y_w_obj_in(b, tree, w, a.parent)
		name, description, role = a.name, a.description, ATSPI_ROLES[a.role]
		ifaces, children, states = a11y_ifaces(ui, a), i32(len(a.children)), transmute(u64)a11y_state_set(ui, a)
	} else {
		if b.desktop[0] != "" {
			a11y_w_ref(w, b.desktop[0], b.desktop[1])
		} else {
			a11y_w_ref(w, "", ATSPI_NULL)
		}
		name = ui.config.title if ui.config.title != "" else program_name()
	}
	dbus_w_i32(w, index)
	dbus_w_i32(w, children)
	mark := dbus_w_array_begin(w, 4)
	for f in ifaces do dbus_w_str(w, ATSPI_IFACES[f])
	dbus_w_array_end(w, mark)
	dbus_w_str(w, name)
	dbus_w_u32(w, role)
	dbus_w_str(w, description)
	mark = dbus_w_array_begin(w, 4)
	dbus_w_u32(w, u32(states))
	dbus_w_u32(w, u32(states >> 32))
	dbus_w_array_end(w, mark)
}

@(private)
a11y_dispatch :: proc(ui: ^UI, k: i32, m: ^Dbus_Message) -> A11y_Result {
	b := &ui.a11y_backend
	ifaces: bit_set[A11y_Iface] = {.Accessible, .Application} if k < 0 else a11y_ifaces(ui, &b.tree[k])
	switch m.interface {
	case "org.freedesktop.DBus.Properties":
		return a11y_properties(ui, k, m, ifaces)
	case "org.freedesktop.DBus.Introspectable":
		if m.member != "Introspect" do return .Unknown_Method
		a11y_ret_str(b, m, a11y_introspect(ifaces))
		return .Done
	case "org.freedesktop.DBus.Peer":
		if m.member != "Ping" do return .Unknown_Method
		w := a11y_ret(b, m, "")
		a11y_ret_end(&w, m)
		return .Done
	case "":
		// The member alone names the method.
		for f in ifaces {
			if r := a11y_method(ui, k, f, m); r != .Unknown_Method do return r
		}
		return .Unknown_Method
	}
	for f in ifaces do if ATSPI_IFACES[f] == m.interface do return a11y_method(ui, k, f, m)
	return .Unknown_Method
}

@(private, optimization_mode = "favor_size")
a11y_method :: proc(ui: ^UI, k: i32, f: A11y_Iface, m: ^Dbus_Message) -> A11y_Result {
	switch f {
	case .Accessible:    return a11y_accessible(ui, k, m)
	case .Application:   return a11y_application(ui, m)
	case .Component:     return a11y_component(ui, k, m)
	case .Action:        return a11y_action(ui, k, m)
	case .Value:         return .Unknown_Method // properties only
	case .Text:          return a11y_text(ui, k, m)
	case .Editable_Text: return a11y_editable_text(ui, k, m)
	}
	return .Unknown_Method
}

@(private)
a11y_accessible :: proc(ui: ^UI, k: i32, m: ^Dbus_Message) -> A11y_Result {
	b := &ui.a11y_backend
	kids := ATSPI_ROOT_CHILDREN[:min(len(b.tree), 1)] if k < 0 else b.tree[k].children // (no window: a root that is `display: none`)
	switch m.member {
	case "GetChildAtIndex":
		if m.signature != "i" do return .Invalid_Args
		n := dbus_r_i32(&m.body)
		if !m.body.ok do return .Invalid_Args
		w := a11y_ret(b, m, "(so)")
		if n >= 0 && int(n) < len(kids) {
			a11y_w_obj(b, &w, kids[n])
		} else {
			a11y_w_ref(&w, "", ATSPI_NULL)
		}
		a11y_ret_end(&w, m)
	case "GetChildren":
		w := a11y_ret(b, m, "a(so)")
		mark := dbus_w_array_begin(&w, 8)
		for kid in kids do a11y_w_obj(b, &w, kid)
		dbus_w_array_end(&w, mark)
		a11y_ret_end(&w, m)
	case "GetIndexInParent":
		index := -1
		if k == 0 do index = 0
		if k > 0 {
			for kid, j in b.tree[b.tree[k].parent].children do if kid == k do index = j
		}
		a11y_ret_i32(b, m, i32(index))
	case "GetRelationSet":
		// The node that names it (set_labelled_by), and those it names.
		w := a11y_ret(b, m, "a(ua(so))")
		mark := dbus_w_array_begin(&w, 8)
		if k >= 0 {
			a := &b.tree[k]
			if l, ok := a11y_index_of(b.tree, b.at, a.labelled_by); ok {
				dbus_w_struct(&w)
				dbus_w_u32(&w, ATSPI_RELATION_LABELLED_BY)
				one := dbus_w_array_begin(&w, 8)
				a11y_w_obj(b, &w, l)
				dbus_w_array_end(&w, one)
			}
			targets: Maybe([2]int)
			for o, j in b.tree do if o.labelled_by == a.node {
				if targets == nil {
					dbus_w_struct(&w)
					dbus_w_u32(&w, ATSPI_RELATION_LABEL_FOR)
					targets = dbus_w_array_begin(&w, 8)
				}
				a11y_w_obj(b, &w, i32(j))
			}
			if t, ok := targets.?; ok do dbus_w_array_end(&w, t)
		}
		dbus_w_array_end(&w, mark)
		a11y_ret_end(&w, m)
	case "GetRole":
		a11y_ret_u32(b, m, ATSPI_APPLICATION_ROLE if k < 0 else ATSPI_ROLES[b.tree[k].role])
	case "GetRoleName", "GetLocalizedRoleName":
		a11y_ret_str(b, m, "application" if k < 0 else ATSPI_ROLE_NAMES[b.tree[k].role])
	case "GetState":
		states := a11y_states(ui, k)
		w := a11y_ret(b, m, "au")
		mark := dbus_w_array_begin(&w, 4)
		dbus_w_u32(&w, u32(states))
		dbus_w_u32(&w, u32(states >> 32))
		dbus_w_array_end(&w, mark)
		a11y_ret_end(&w, m)
	case "GetAttributes":
		w := a11y_ret(b, m, "a{ss}")
		mark := dbus_w_array_begin(&w, 8)
		attribute :: proc(w: ^Dbus_Writer, key, value: string) {
			dbus_w_struct(w)
			dbus_w_str(w, key)
			dbus_w_str(w, value)
		}
		attribute(&w, "toolkit", "Skald")
		if id := a11y_id(ui, k); id != "" do attribute(&w, "id", id)
		if k >= 0 {
			a := &b.tree[k]
			if a.role == .Heading || (a.role == .Tree_Item && a.level > 0) do attribute(&w, "level", fmt.tprintf("%d", a.level))
			// A landmark is a landmark with its ARIA role in this attribute,
			// as browsers give it.
			if xml := ATSPI_XML_ROLES[a.role]; xml != "" && a.role != .Heading do attribute(&w, "xml-roles", xml)
			if .Invalid in a.states do attribute(&w, "invalid", "true")
			// Live regions: `live` on the region, `container-live` on it and
			// what is in it (what a screen reader looks for in a changed
			// object).
			if a.live != .Off do attribute(&w, "live", ATSPI_LIVE_NAMES[a.live])
			for p := k; p >= 0; p = b.tree[p].parent do if live := b.tree[p].live; live != .Off {
				attribute(&w, "container-live", ATSPI_LIVE_NAMES[live])
				attribute(&w, "container-atomic", "false")
				attribute(&w, "container-relevant", "additions text")
				break
			}
		}
		dbus_w_array_end(&w, mark)
		a11y_ret_end(&w, m)
	case "GetApplication":
		w := a11y_ret(b, m, "(so)")
		a11y_w_obj(b, &w, -1)
		a11y_ret_end(&w, m)
	case "GetInterfaces":
		w := a11y_ret(b, m, "as")
		mark := dbus_w_array_begin(&w, 4)
		for f in ({.Accessible, .Application} if k < 0 else a11y_ifaces(ui, &b.tree[k])) do dbus_w_str(&w, ATSPI_IFACES[f])
		dbus_w_array_end(&w, mark)
		a11y_ret_end(&w, m)
	case:
		return .Unknown_Method
	}
	return .Done
}

@(private)
a11y_application :: proc(ui: ^UI, m: ^Dbus_Message) -> A11y_Result {
	if m.member != "GetLocale" do return .Unknown_Method
	if m.signature != "u" do return .Invalid_Args
	a11y_ret_str(&ui.a11y_backend, m, ui.a11y_backend.locale)
	return .Done
}

@(private)
a11y_component :: proc(ui: ^UI, k: i32, m: ^Dbus_Message) -> A11y_Result {
	b := &ui.a11y_backend
	a := &b.tree[k]
	r := &m.body
	switch m.member {
	case "Contains", "GetAccessibleAtPoint":
		if m.signature != "iiu" do return .Invalid_Args
		x, y := f32(dbus_r_i32(r)), f32(dbus_r_i32(r))
		shift := a11y_shift(ui, k, dbus_r_u32(r))
		if !r.ok do return .Invalid_Args
		p := [2]f32{x - shift.x, y - shift.y} // window coordinates
		if m.member == "Contains" {
			a11y_ret_bool(b, m, a11y_inside(a.bounds, p))
			return .Done
		}
		// The topmost child there.
		hit := i32(-1)
		#reverse for kid in a.children {
			if a11y_inside(b.tree[kid].bounds, p) {
				hit = kid
				break
			}
		}
		w := a11y_ret(b, m, "(so)")
		if hit >= 0 {
			a11y_w_obj(b, &w, hit)
		} else {
			a11y_w_ref(&w, "", ATSPI_NULL)
		}
		a11y_ret_end(&w, m)
	case "GetExtents":
		if m.signature != "u" do return .Invalid_Args
		shift := a11y_shift(ui, k, dbus_r_u32(r))
		if !r.ok do return .Invalid_Args
		w := a11y_ret(b, m, "(iiii)")
		a11y_w_rect(&w, a.bounds, shift)
		a11y_ret_end(&w, m)
	case "GetPosition":
		if m.signature != "u" do return .Invalid_Args
		shift := a11y_shift(ui, k, dbus_r_u32(r))
		if !r.ok do return .Invalid_Args
		w := a11y_ret(b, m, "ii")
		dbus_w_i32(&w, i32(math.round(a.bounds.x + shift.x)))
		dbus_w_i32(&w, i32(math.round(a.bounds.y + shift.y)))
		a11y_ret_end(&w, m)
	case "GetSize":
		w := a11y_ret(b, m, "ii")
		dbus_w_i32(&w, i32(math.round(a.bounds.w)))
		dbus_w_i32(&w, i32(math.round(a.bounds.h)))
		a11y_ret_end(&w, m)
	case "GetLayer":
		layer: u32 = 3 // widget
		#partial switch a.role {
		case .Window:           layer = 7
		case .Tooltip, .Option, .Menu, .Menu_Item: layer = 5 // popup
		}
		a11y_ret_u32(b, m, layer)
	case "GetMDIZOrder":
		w := a11y_ret(b, m, "n")
		dbus_w_i16(&w, 0)
		a11y_ret_end(&w, m)
	case "GetAlpha":
		w := a11y_ret(b, m, "d")
		dbus_w_f64(&w, 1)
		a11y_ret_end(&w, m)
	case "GrabFocus":
		a11y_ret_bool(b, m, a11y_act(ui, a.node, .Focus))
	case "SetExtents", "SetPosition", "SetSize":
		a11y_ret_bool(b, m, false)
	case "ScrollTo", "ScrollToPoint":
		// Where it goes: how (AtspiScrollType), or a point.
		how: u32
		point: Maybe([2]f32)
		if m.member == "ScrollTo" {
			if m.signature != "u" do return .Invalid_Args
			how = dbus_r_u32(r)
			if how > u32(max(A11y_Scroll)) do return .Invalid_Args
		} else {
			if m.signature != "uii" do return .Invalid_Args
			shift := a11y_shift(ui, k, dbus_r_u32(r))
			x, y := f32(dbus_r_i32(r)), f32(dbus_r_i32(r))
			point = [2]f32{x - shift.x, y - shift.y}
		}
		if !r.ok do return .Invalid_Args
		done := a11y_scroll(ui, a.node, A11y_Scroll(how), point)
		if done do a11y_after(ui)
		a11y_ret_bool(b, m, done)
	case:
		return .Unknown_Method
	}
	return .Done
}

// Action names: what Activate does depends on the role.
@(private)
a11y_action_name :: proc(role: Role, action: A11y_Action) -> string {
	switch action {
	case .Activate:
		#partial switch role {
		case .Check_Box, .Switch:          return "toggle"
		case .Radio_Button, .Tab, .Option: return "select"
		case .Combo_Box:                   return "press"
		}
		return "click"
	case .Focus:     return "focus"
	case .Increment: return "increment"
	case .Decrement: return "decrement"
	case .Expand:    return "expand"
	case .Collapse:  return "collapse"
	}
	return ""
}

@(private)
a11y_action :: proc(ui: ^UI, k: i32, m: ^Dbus_Message) -> A11y_Result {
	b := &ui.a11y_backend
	a := &b.tree[k]
	// The node's own action first (clients take action 0 as the default),
	// focusing last.
	actions := a11y_actions(ui, a.node.index)
	list := make([dynamic]A11y_Action, context.temp_allocator)
	for action in actions - {.Focus} do append(&list, action)
	if .Focus in actions do append(&list, A11y_Action.Focus)
	switch m.member {
	case "GetName", "GetLocalizedName", "GetDescription", "GetKeyBinding", "DoAction":
		if m.signature != "i" do return .Invalid_Args
		n := int(dbus_r_i32(&m.body))
		if !m.body.ok do return .Invalid_Args
		if n < 0 || n >= len(list) {
			if m.member == "DoAction" {
				a11y_ret_bool(b, m, false)
			} else {
				a11y_ret_str(b, m, "")
			}
			return .Done
		}
		switch m.member {
		case "DoAction":       a11y_ret_bool(b, m, a11y_act(ui, a.node, list[n]))
		case "GetDescription": a11y_ret_str(b, m, ATSPI_ACTION_DESCRIPTIONS[list[n]])
		case "GetKeyBinding":  a11y_ret_str(b, m, "")
		case:                  a11y_ret_str(b, m, a11y_action_name(a.role, list[n]))
		}
	case "GetActions":
		w := a11y_ret(b, m, "a(sss)")
		mark := dbus_w_array_begin(&w, 8)
		for action in list {
			dbus_w_struct(&w)
			dbus_w_str(&w, a11y_action_name(a.role, action))
			dbus_w_str(&w, ATSPI_ACTION_DESCRIPTIONS[action])
			dbus_w_str(&w, "")
		}
		dbus_w_array_end(&w, mark)
		a11y_ret_end(&w, m)
	case:
		return .Unknown_Method
	}
	return .Done
}

// Does an action, then brings the UI and the tree up to date, so the reply
// and later requests see its effect (and listeners get its events first).
@(private)
a11y_act :: proc(ui: ^UI, node: Node, action: A11y_Action) -> bool {
	if !a11y_do(ui, node, action) do return false
	a11y_after(ui)
	return true
}

@(private)
a11y_after :: proc(ui: ^UI) {
	update(ui)
	a11y_refresh(ui)
}

// A text's characters: a field's value, a combo box's choice, a label's name.
@(private)
a11y_text_of :: proc(a: ^Accessible) -> string {
	return a.value if .Editable in a.states || a.role == .Combo_Box else a.name
}

@(private)
a11y_text :: proc(ui: ^UI, k: i32, m: ^Dbus_Message) -> A11y_Result {
	b := &ui.a11y_backend
	a := &b.tree[k]
	r := &m.body
	text := a11y_text_of(a)
	count := i32(utf8.rune_count_in_string(text))
	switch m.member {
	case "GetText":
		if m.signature != "ii" do return .Invalid_Args
		start, end := dbus_r_i32(r), dbus_r_i32(r)
		if !r.ok do return .Invalid_Args
		if end < 0 || end > count do end = count
		start = clamp(start, 0, end)
		a11y_ret_str(b, m, text[rune_offset(text, int(start)):rune_offset(text, int(end))])
	case "GetCaretOffset":
		a11y_ret_i32(b, m, a11y_chars(text, int(a.caret)))
	case "GetCharacterAtOffset":
		if m.signature != "i" do return .Invalid_Args
		n := dbus_r_i32(r)
		if !r.ok do return .Invalid_Args
		ch: rune
		if n >= 0 && n < count do ch, _ = utf8.decode_rune_in_string(text[rune_offset(text, int(n)):])
		a11y_ret_i32(b, m, i32(ch))
	case "GetNSelections":
		a11y_ret_i32(b, m, 1 if a.caret != a.anchor else 0)
	case "GetSelection":
		if m.signature != "i" do return .Invalid_Args
		start, end: i32
		index := dbus_r_i32(r)
		if !r.ok do return .Invalid_Args
		if index == 0 && a.caret != a.anchor {
			start, end = a11y_chars(text, int(min(a.caret, a.anchor))), a11y_chars(text, int(max(a.caret, a.anchor)))
		}
		w := a11y_ret(b, m, "ii")
		dbus_w_i32(&w, start)
		dbus_w_i32(&w, end)
		a11y_ret_end(&w, m)
	case "GetStringAtOffset", "GetTextAtOffset", "GetTextBeforeOffset", "GetTextAfterOffset":
		if m.signature != "iu" do return .Invalid_Args
		offset, kind := dbus_r_i32(r), dbus_r_u32(r)
		if !r.ok do return .Invalid_Args
		// GetStringAtOffset: granularity char, word, sentence, line,
		// paragraph; the older calls: boundary char, word start/end,
		// sentence start/end, line start/end. A line is a laid-out line (a
		// textarea wraps); sentences and paragraphs go by line breaks.
		unit := A11y_Text_Unit.Char
		if m.member == "GetStringAtOffset" {
			switch kind {
			case 1:    unit = .Word
			case 2, 4: unit = .Paragraph
			case 3:    unit = .Line
			}
		} else {
			switch kind {
			case 1, 2: unit = .Word
			case 3, 4: unit = .Paragraph
			case 5, 6: unit = .Line
			}
		}
		runes := utf8.string_to_runes(text, context.temp_allocator)
		lines := a11y_visual_lines(ui, a, text) if unit == .Line else nil
		start, end := a11y_segment(runes, offset, unit, lines)
		switch m.member {
		case "GetTextBeforeOffset":
			if start > 0 {
				start, end = a11y_segment(runes, start - 1, unit, lines)
			} else {
				start, end = 0, 0
			}
		case "GetTextAfterOffset":
			if end < count {
				start, end = a11y_segment(runes, end, unit, lines)
			} else {
				start, end = count, count
			}
		}
		w := a11y_ret(b, m, "sii")
		dbus_w_str(&w, text[rune_offset(text, int(start)):rune_offset(text, int(end))])
		dbus_w_i32(&w, start)
		dbus_w_i32(&w, end)
		a11y_ret_end(&w, m)
	case "GetAttributes", "GetAttributeRun":
		if m.signature != "i" && m.signature != "ib" do return .Invalid_Args
		w := a11y_ret(b, m, "a{ss}ii")
		dbus_w_array_end(&w, dbus_w_array_begin(&w, 8))
		dbus_w_i32(&w, 0)
		dbus_w_i32(&w, count)
		a11y_ret_end(&w, m)
	case "GetDefaultAttributes", "GetDefaultAttributeSet":
		w := a11y_ret(b, m, "a{ss}")
		dbus_w_array_end(&w, dbus_w_array_begin(&w, 8))
		a11y_ret_end(&w, m)
	case "GetCharacterExtents", "GetRangeExtents":
		// The field's box: Skald does not expose glyph positions.
		coord: u32
		switch m.signature {
		case "iu":  dbus_r_i32(r); coord = dbus_r_u32(r)
		case "iiu": dbus_r_i32(r); dbus_r_i32(r); coord = dbus_r_u32(r)
		case:       return .Invalid_Args
		}
		if !r.ok do return .Invalid_Args
		shift := a11y_shift(ui, k, coord)
		w := a11y_ret(b, m, "iiii")
		dbus_w_i32(&w, i32(math.round(a.bounds.x + shift.x)))
		dbus_w_i32(&w, i32(math.round(a.bounds.y + shift.y)))
		dbus_w_i32(&w, i32(math.round(a.bounds.w)))
		dbus_w_i32(&w, i32(math.round(a.bounds.h)))
		a11y_ret_end(&w, m)
	case "GetOffsetAtPoint":
		if m.signature != "iiu" do return .Invalid_Args
		x, y := f32(dbus_r_i32(r)), f32(dbus_r_i32(r))
		shift := a11y_shift(ui, k, dbus_r_u32(r))
		if !r.ok do return .Invalid_Args
		a11y_ret_i32(b, m, i32(a11y_offset_at(ui, a.node, text, {x - shift.x, y - shift.y})))
	case "SetCaretOffset", "AddSelection", "RemoveSelection", "SetSelection":
		// One selection, which a caret is the empty one of; offsets are
		// characters, the caret goes to the selection's end.
		anchor, caret := -1, -1
		selection := a.caret != a.anchor
		switch m.member {
		case "SetCaretOffset":
			if m.signature != "i" do return .Invalid_Args
			anchor = int(dbus_r_i32(r))
			caret = anchor
		case "AddSelection":
			if m.signature != "ii" do return .Invalid_Args
			anchor, caret = int(dbus_r_i32(r)), int(dbus_r_i32(r))
			if selection || anchor == caret do anchor = -1
		case "SetSelection":
			if m.signature != "iii" do return .Invalid_Args
			index := dbus_r_i32(r)
			anchor, caret = int(dbus_r_i32(r)), int(dbus_r_i32(r))
			if index != 0 do anchor = -1
		case "RemoveSelection":
			if m.signature != "i" do return .Invalid_Args
			if dbus_r_i32(r) == 0 && selection {
				anchor = int(a11y_chars(text, int(a.caret)))
				caret = anchor
			}
		}
		if !r.ok do return .Invalid_Args
		done := anchor >= 0 && anchor <= int(count) && caret <= int(count) && a11y_select(ui, a.node, text, anchor, caret)
		if done do a11y_after(ui)
		a11y_ret_bool(b, m, done)
	case:
		return .Unknown_Method
	}
	return .Done
}

@(private)
A11y_Text_Unit :: enum u8 {
	Char,
	Word,
	Line,      // a laid-out line where the node's lines are known (a11y_visual_lines), else as Paragraph
	Paragraph, // up to and with a line break
}

// Where each laid-out line of a textarea starts in `text` (its value as
// published), in characters, the first at 0; nil for other nodes, or when
// the value changed since it was published. The lines are of what shows (an
// IME composition in it): their starts map back into the value.
@(private)
a11y_visual_lines :: proc(ui: ^UI, a: ^Accessible, text: string) -> []i32 {
	if !valid(ui, a.node) do return nil
	i := a.node.index
	if ui.nodes[i].kind != .Textarea || ui.nodes[i].text != text do return nil
	lines := node_lines(ui, i)
	if len(lines) == 0 do return nil
	out := make([dynamic]i32, 0, len(lines), context.temp_allocator)
	for l in lines {
		at := a11y_chars(text, value_offset(ui, i, int(l.start)))
		if len(out) == 0 do at = 0
		if len(out) > 0 && at <= out[len(out) - 1] do continue // inside the composition: one line
		append(&out, at)
	}
	return out[:]
}

// The character range of the unit around `offset`; `lines` are where the
// laid-out lines start (Line), nil to go by line breaks.
@(private)
a11y_segment :: proc(runes: []rune, offset: i32, unit: A11y_Text_Unit, lines: []i32 = nil) -> (start, end: i32) {
	n := i32(len(runes))
	at := clamp(offset, 0, n)
	switch unit {
	case .Char:
		return at, min(at + 1, n)
	case .Word:
		space :: proc(r: rune) -> bool {return r == ' ' || r == '\t' || r == '\n'}
		start, end = at, at
		// A word is its characters and the spaces after it: from inside a run
		// of spaces, back over it first, to the word it follows.
		if at < n && space(runes[at]) do for start > 0 && space(runes[start - 1]) do start -= 1
		for start > 0 && !space(runes[start - 1]) do start -= 1
		for end < n && !space(runes[end]) do end += 1
		for end < n && space(runes[end]) do end += 1 // with the spaces after it
	case .Line, .Paragraph:
		if unit == .Line && len(lines) > 0 {
			// The laid-out line holding `at` (the last at the text's end), to
			// the next one's start: with the spaces or the break it ends in.
			k := 0
			for s, j in lines do if s <= at do k = j
			return lines[k], (lines[k + 1] if k + 1 < len(lines) else n)
		}
		start, end = at, at
		for start > 0 && runes[start - 1] != '\n' do start -= 1
		for end < n && runes[end] != '\n' do end += 1
		if end < n do end += 1
	}
	return
}

@(private)
a11y_editable_text :: proc(ui: ^UI, k: i32, m: ^Dbus_Message) -> A11y_Result {
	b := &ui.a11y_backend
	a := &b.tree[k]
	r := &m.body
	text := a.value
	count := i32(utf8.rune_count_in_string(text))
	next: string
	caret := -1 // where the caret goes, in `next`
	taken: string // what CutText took out
	switch m.member {
	case "SetTextContents":
		if m.signature != "s" do return .Invalid_Args
		next = dbus_r_str(r)
	case "InsertText":
		if m.signature != "isi" do return .Invalid_Args
		at := clamp(dbus_r_i32(r), 0, count)
		added := dbus_r_str(r)
		// Characters, as libatspi has it (a length from a byte count, which is
		// never less, inserts all of the text).
		length := int(dbus_r_i32(r))
		if length >= 0 && length < utf8.rune_count_in_string(added) do added = added[:rune_offset(added, length)]
		cut := rune_offset(text, int(at))
		next = strings.concatenate({text[:cut], added, text[cut:]}, context.temp_allocator)
		caret = cut + len(added)
	case "DeleteText":
		if m.signature != "ii" do return .Invalid_Args
		start, end := dbus_r_i32(r), dbus_r_i32(r)
		end = clamp(end, 0, count)
		start = clamp(start, 0, end)
		caret = rune_offset(text, int(start))
		next = strings.concatenate({text[:caret], text[rune_offset(text, int(end)):]}, context.temp_allocator)
	case "CopyText", "CutText":
		if m.signature != "ii" do return .Invalid_Args
		start, end := dbus_r_i32(r), dbus_r_i32(r)
		if !r.ok do return .Invalid_Args
		end = clamp(end, 0, count)
		start = clamp(start, 0, end)
		taken = text[rune_offset(text, int(start)):rune_offset(text, int(end))]
		if a.role == .Password_Text do taken = "" // its text never leaves it
		if m.member == "CopyText" {
			if taken != "" do set_clipboard(ui, taken)
			w := a11y_ret(b, m, "")
			a11y_ret_end(&w, m)
			return .Done
		}
		if taken == "" {
			a11y_ret_bool(b, m, false)
			return .Done
		}
		caret = rune_offset(text, int(start))
		next = strings.concatenate({text[:caret], text[rune_offset(text, int(end)):]}, context.temp_allocator)
	case "PasteText":
		if m.signature != "i" do return .Invalid_Args
		at := clamp(dbus_r_i32(r), 0, count)
		added := clipboard(ui)
		if !r.ok || added == "" {
			a11y_ret_bool(b, m, false)
			return .Done
		}
		cut := rune_offset(text, int(at))
		next = strings.concatenate({text[:cut], added, text[cut:]}, context.temp_allocator)
		caret = cut + len(added)
	case:
		return .Unknown_Method
	}
	if !r.ok do return .Invalid_Args
	done := a11y_set_text(ui, a.node, next, caret)
	if done && taken != "" do set_clipboard(ui, taken)
	if done do a11y_after(ui)
	a11y_ret_bool(b, m, done)
	return .Done
}

// org.freedesktop.DBus.Properties: Get, GetAll and Set.
@(private)
a11y_properties :: proc(ui: ^UI, k: i32, m: ^Dbus_Message, ifaces: bit_set[A11y_Iface]) -> A11y_Result {
	b := &ui.a11y_backend
	r := &m.body
	iface := dbus_r_str(r)
	f: A11y_Iface
	found := false
	for g in ifaces do if ATSPI_IFACES[g] == iface {
		f, found = g, true
	}
	switch m.member {
	case "Get":
		if m.signature != "ss" do return .Invalid_Args
		name := dbus_r_str(r)
		if !r.ok || (iface != "" && !found) do return .Invalid_Args
		w := a11y_ret(b, m, "v")
		// An empty interface name asks every interface of the object.
		ok := false
		for g in ifaces {
			if iface != "" && g != f do continue
			if a11y_property(ui, k, g, name, &w) {
				ok = true
				break
			}
		}
		if !ok {
			dbus_cancel(&w)
			return .Invalid_Args
		}
		a11y_ret_end(&w, m)
	case "GetAll":
		if m.signature != "s" || !r.ok do return .Invalid_Args
		w := a11y_ret(b, m, "a{sv}")
		mark := dbus_w_array_begin(&w, 8)
		for g in ifaces {
			if iface != "" && (!found || g != f) do continue
			for name in ATSPI_PROPS[g] {
				dbus_w_struct(&w)
				dbus_w_str(&w, name)
				a11y_property(ui, k, g, name, &w)
			}
		}
		dbus_w_array_end(&w, mark)
		a11y_ret_end(&w, m)
	case "Set":
		if m.signature != "ssv" do return .Invalid_Args
		name := dbus_r_str(r)
		value := dbus_r_number(r, dbus_r_sig(r))
		if !found || !r.ok do return .Invalid_Args
		switch {
		case f == .Application && name == "Id":
			b.app_id = i32(value)
		case f == .Value && name == "CurrentValue":
			if !a11y_set_value(ui, b.tree[k].node, value) do return .Invalid_Args
			a11y_after(ui)
		case:
			return .Invalid_Args
		}
		w := a11y_ret(b, m, "")
		a11y_ret_end(&w, m)
	case:
		return .Unknown_Method
	}
	return .Done
}

// Writes property `name` of interface `f` as a variant; false when there is
// no such property.
@(private)
a11y_property :: proc(ui: ^UI, k: i32, f: A11y_Iface, name: string, w: ^Dbus_Writer) -> bool {
	b := &ui.a11y_backend
	str :: proc(w: ^Dbus_Writer, s: string) {
		dbus_w_variant(w, "s")
		dbus_w_str(w, s)
	}
	int32 :: proc(w: ^Dbus_Writer, v: i32) {
		dbus_w_variant(w, "i")
		dbus_w_i32(w, v)
	}
	double :: proc(w: ^Dbus_Writer, v: f64) {
		dbus_w_variant(w, "d")
		dbus_w_f64(w, v)
	}
	switch f {
	case .Accessible:
		switch name {
		case "Name":
			if k >= 0 {
				str(w, b.tree[k].name)
			} else {
				str(w, ui.config.title if ui.config.title != "" else program_name())
			}
		case "Description":  str(w, b.tree[k].description if k >= 0 else "")
		case "Locale":       str(w, b.locale)
		case "AccessibleId": str(w, a11y_id(ui, k))
		case "HelpText":     str(w, "")
		case "ChildCount":   int32(w, i32(len(b.tree[k].children) if k >= 0 else min(len(b.tree), 1)))
		case "Parent":
			dbus_w_variant(w, "(so)")
			switch {
			case k >= 0:           a11y_w_obj(b, w, b.tree[k].parent) // the window's is the root
			case b.desktop[0] != "": a11y_w_ref(w, b.desktop[0], b.desktop[1])
			case:                  a11y_w_ref(w, "", ATSPI_NULL)
			}
		case:
			return false
		}
	case .Application:
		switch name {
		case "ToolkitName":  str(w, "Skald")
		case "Version":      str(w, ODIN_VERSION) // Skald has no releases; the compiler it was built with
		case "AtspiVersion": str(w, "2.1")
		case "Id":           int32(w, b.app_id)
		case:                return false
		}
	case .Action:
		if name != "NActions" do return false
		int32(w, i32(card(a11y_actions(ui, b.tree[k].node.index))))
	case .Value:
		a := &b.tree[k]
		switch name {
		case "MinimumValue":     double(w, a.range[1])
		case "MaximumValue":     double(w, a.range[2])
		case "MinimumIncrement": double(w, a.step)
		case "CurrentValue":     double(w, a.range[0])
		case "Text":             str(w, a.value)
		case:                    return false
		}
	case .Text:
		a := &b.tree[k]
		text := a11y_text_of(a)
		switch name {
		case "CharacterCount": int32(w, i32(utf8.rune_count_in_string(text)))
		case "CaretOffset":    int32(w, a11y_chars(text, int(a.caret)))
		case:                  return false
		}
	case .Component, .Editable_Text:
		return false
	}
	return true
}

// The object's states as AT-SPI's 64 state bits.
@(private)
a11y_states :: proc(ui: ^UI, k: i32) -> u64 {
	if k < 0 do return 0
	return transmute(u64)a11y_state_set(ui, &ui.a11y_backend.tree[k])
}

@(private)
a11y_state_set :: proc(ui: ^UI, a: ^Accessible) -> bit_set[Atspi_State; u64] {
	out: bit_set[Atspi_State; u64] = {.Visible}
	// Inert nodes (behind an open dialog) cannot be acted on: AT-SPI has no
	// such state, insensitive is the nearest.
	if .Disabled not_in a.states && .Inert not_in a.states do out += {.Enabled, .Sensitive}
	if a.bounds.w > 0 && a.bounds.h > 0 do out += {.Showing}
	if .Focusable in a.states do out += {.Focusable}
	if .Focused in a.states do out += {.Focused}
	if .Checked in a.states do out += {.Checked}
	if .Selected in a.states do out += {.Selected}
	if .Expandable in a.states do out += {.Expandable, .Expanded if .Expanded in a.states else .Collapsed}
	if .Modal in a.states do out += {.Modal}
	if .Editable in a.states do out += {.Editable if .Read_Only not_in a.states else .Read_Only, .Multi_Line if .Multiline in a.states else .Single_Line}
	if .Invalid in a.states do out += {.Invalid_Entry}
	if .Required in a.states do out += {.Required}
	if .Busy in a.states do out += {.Busy}
	if .Indeterminate in a.states && a.role == .Progress_Bar do out += {.Indeterminate}
	if a.description != "" && !a.described do out += {.Has_Tooltip}
	#partial switch a.role {
	case .Window:                               if a11y_active(ui) do out += {.Active}
	case .Check_Box, .Switch, .Radio_Button:    out += {.Checkable}
	case .Tab, .Option, .Tree_Item, .Table_Row: out += {.Selectable}
	case .Slider:                               out += {.Horizontal}
	case .Splitter:                             out += {.Vertical if a.bounds.h > a.bounds.w else .Horizontal}
	}
	return out
}

// The window has input focus (always, without a window).
@(private)
a11y_active :: proc(ui: ^UI) -> bool {
	return !window_is_open(ui) || window_focused(ui)
}

// The node's id, "" for none.
@(private)
a11y_id :: proc(ui: ^UI, k: i32) -> string {
	if k < 0 do return ""
	return ui.nodes[ui.a11y_backend.tree[k].node.index].id
}

// What to add to window coordinates for coordinate type `coord` (screen,
// window, parent) of object k.
@(private)
a11y_shift :: proc(ui: ^UI, k: i32, coord: u32) -> [2]f32 {
	b := &ui.a11y_backend
	switch coord {
	case 0:
		return a11y_window_pos(ui)
	case 2:
		if p := b.tree[k].parent; p >= 0 do return {-b.tree[p].bounds.x, -b.tree[p].bounds.y}
	}
	return {}
}

// The window's position on screen where the platform knows it (not on
// Wayland), else 0, 0: screen coordinates are then window coordinates.
@(private)
a11y_window_pos :: proc(ui: ^UI) -> [2]f32 {
	pos, _ := window_position(ui)
	return pos
}

@(private)
a11y_inside :: proc(r: Rect, p: [2]f32) -> bool {
	return p.x >= r.x && p.y >= r.y && p.x < r.x + r.w && p.y < r.y + r.h
}

// Replies

@(private)
a11y_ret :: proc(b: ^A11y_Backend, m: ^Dbus_Message, sig: string) -> Dbus_Writer {
	w, _ := dbus_begin(&b.bus, .Method_Return, {destination = m.sender, reply_serial = m.serial, signature = sig})
	return w
}

// Ends a reply; dropped when the caller wants none.
@(private)
a11y_ret_end :: proc(w: ^Dbus_Writer, m: ^Dbus_Message) {
	if m.flags & DBUS_NO_REPLY_EXPECTED != 0 {
		dbus_cancel(w)
	} else {
		dbus_end(w)
	}
}

@(private)
a11y_ret_str :: proc(b: ^A11y_Backend, m: ^Dbus_Message, v: string) {
	w := a11y_ret(b, m, "s")
	dbus_w_str(&w, v)
	a11y_ret_end(&w, m)
}

@(private)
a11y_ret_i32 :: proc(b: ^A11y_Backend, m: ^Dbus_Message, v: i32) {
	w := a11y_ret(b, m, "i")
	dbus_w_i32(&w, v)
	a11y_ret_end(&w, m)
}

@(private)
a11y_ret_u32 :: proc(b: ^A11y_Backend, m: ^Dbus_Message, v: u32) {
	w := a11y_ret(b, m, "u")
	dbus_w_u32(&w, v)
	a11y_ret_end(&w, m)
}

@(private)
a11y_ret_bool :: proc(b: ^A11y_Backend, m: ^Dbus_Message, v: bool) {
	w := a11y_ret(b, m, "b")
	dbus_w_bool(&w, v)
	a11y_ret_end(&w, m)
}

@(private)
a11y_error :: proc(b: ^A11y_Backend, m: ^Dbus_Message, name, text: string) {
	w, _ := dbus_begin(&b.bus, .Error, {destination = m.sender, reply_serial = m.serial, error_name = name, signature = "s"})
	dbus_w_str(&w, text)
	a11y_ret_end(&w, m)
}

// A reference to an object: (bus name, path).
@(private)
a11y_w_ref :: proc(w: ^Dbus_Writer, name, path: string) {
	dbus_w_struct(w)
	dbus_w_str(w, name)
	dbus_w_str(w, path)
}

// A reference to one of ours: tree index, -1 for the root.
@(private)
a11y_w_obj :: proc(b: ^A11y_Backend, w: ^Dbus_Writer, k: i32) {
	a11y_w_obj_in(b, b.tree, w, k)
}

// ...in `tree`, which need not be the published one.
@(private)
a11y_w_obj_in :: proc(b: ^A11y_Backend, tree: []Accessible, w: ^Dbus_Writer, k: i32) {
	a11y_w_ref(w, b.bus.name, ATSPI_ROOT if k < 0 else a11y_path(tree[k].node))
}

@(private)
a11y_w_rect :: proc(w: ^Dbus_Writer, r: Rect, shift: [2]f32) {
	dbus_w_struct(w)
	dbus_w_i32(w, i32(math.round(r.x + shift.x)))
	dbus_w_i32(w, i32(math.round(r.y + shift.y)))
	dbus_w_i32(w, i32(math.round(r.w)))
	dbus_w_i32(w, i32(math.round(r.h)))
}

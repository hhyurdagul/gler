#+build windows
package gler

import "base:runtime"
import "core:math"
import "core:slice"
import win "core:sys/windows"

// Requests: what UI Automation's clients call on an element and its
// patterns. (Its text: a11y_uia_text.odin.)

// The procedures of each interface, in its header's order.
@(private)
Uia_Unknown :: struct {
	query:   proc "system" (this: ^Uia_Slot, iid: ^win.GUID, out: ^rawptr) -> win.HRESULT,
	add_ref: proc "system" (this: ^Uia_Slot) -> win.ULONG,
	release: proc "system" (this: ^Uia_Slot) -> win.ULONG,
}
@(private)
UIA_UNKNOWN :: Uia_Unknown{uia_query, uia_add_ref, uia_release}

@(private)
Uia_Act :: proc "system" (this: ^Uia_Slot) -> win.HRESULT
@(private)
Uia_Get :: proc "system" (this: ^Uia_Slot, out: ^rawptr) -> win.HRESULT
@(private)
Uia_Get_I32 :: proc "system" (this: ^Uia_Slot, out: ^i32) -> win.HRESULT // an int, an enum or a BOOL
@(private)
Uia_Get_F64 :: proc "system" (this: ^Uia_Slot, out: ^f64) -> win.HRESULT

@(private)
UIA_PROCS := [Uia_Face]rawptr {
	.Simple          = &uia_simple,
	.Fragment        = &uia_fragment,
	.Root            = &uia_root,
	.Invoke          = &uia_invoke,
	.Toggle          = &uia_toggle,
	.Value           = &uia_value,
	.Range_Value     = &uia_range_value,
	.Selection       = &uia_selection,
	.Selection_Item  = &uia_selection_item,
	.Expand_Collapse = &uia_expand_collapse,
	.Scroll_Item     = &uia_scroll_item,
	.Window          = &uia_window,
	.Text            = &uia_text,
	.Range           = &uia_range,
}

// A call under way: the UI, and the caller's node in the published tree.
@(private)
Uia_Call :: struct {
	ui:   ^UI,
	b:    ^A11y_Backend,
	k:    i32,
	a:    ^Accessible, // valid until something acts on the UI
	link: ^Uia_Link,
}

// Begins a call on `this`: an error when its node or its UI is gone. The
// tree is brought up to date first, where the UI may be looked at
// (`pumping`).
@(private)
uia_enter :: proc(this: ^Uia_Slot) -> (c: Uia_Call, r: win.HRESULT) {
	o := this.object
	if win.GetCurrentThreadId() != o.link.thread do return {}, RPC_E_WRONG_THREAD
	ui := o.link.ui
	if ui == nil || !is_valid(ui, o.node) do return {}, UIA_E_ELEMENTNOTAVAILABLE
	if ui.window.os.pumping {
		if ui.dirty != {} {
			update(ui)
			window_wake(ui) // for the loop to go on with what that made
			if !is_valid(ui, o.node) do return {}, UIA_E_ELEMENTNOTAVAILABLE
		}
		uia_refresh(ui)
	}
	b := &ui.a11y_backend
	k, there := a11y_index_of(b.tree, b.at, o.node)
	if !there do return {}, UIA_E_ELEMENTNOTAVAILABLE
	return {ui, b, k, &b.tree[k], o.link}, win.S_OK
}

// Begins a call that acts on `this`: refused while the UI is in the middle
// of something, and for a node that takes nothing.
@(private)
uia_enter_act :: proc(this: ^Uia_Slot) -> (c: Uia_Call, r: win.HRESULT) {
	c, r = uia_enter(this)
	if r < 0 do return
	if !c.ui.window.os.pumping do return c, RPC_E_SERVERCALL_RETRYLATER
	if c.a.states & {.Disabled, .Inert} != {} do return c, UIA_E_ELEMENTNOTENABLED
	return
}

// Ends one: the UI is up to date for the next call, and the loop turns, for
// the app's events and what clients are told.
@(private)
uia_acted :: proc(ui: ^UI, done: bool) -> win.HRESULT {
	update(ui)
	window_wake(ui)
	return win.S_OK if done else UIA_E_INVALIDOPERATION
}

@(private)
uia_do :: proc(this: ^Uia_Slot, action: A11y_Action) -> win.HRESULT {
	c, r := uia_enter_act(this)
	if r < 0 do return r
	return uia_acted(c.ui, a11y_do(c.ui, c.a.node, action))
}

// `s` as a BSTR, the receiver's to free.
@(private)
uia_bstr :: proc(s: string) -> win.BSTR {
	wide := win.utf8_to_utf16(s, context.temp_allocator)
	return SysAllocStringLen(raw_data(wide), win.UINT(len(wide)))
}

@(private)
uia_string :: proc(s: win.BSTR) -> string {
	if s == nil do return ""
	out, _ := win.utf16_to_utf8(([^]u16)(s)[:SysStringLen(s)], context.temp_allocator)
	return out
}

@(private)
uia_v_i32 :: proc(v: i32) -> Uia_Variant {
	return {vt = VT_I4, value = {i4 = v}}
}

@(private)
uia_v_bool :: proc(v: bool) -> Uia_Variant {
	return {vt = VT_BOOL, value = {boolean = -1 if v else 0}}
}

@(private)
uia_v_str :: proc(s: string) -> Uia_Variant {
	return {vt = VT_BSTR, value = {bstr = uia_bstr(s)}}
}

// A SAFEARRAY of interfaces, which take a reference each: the callers' own go.
@(private)
uia_array :: proc(items: []rawptr) -> rawptr {
	out := SafeArrayCreateVector(VT_UNKNOWN, 0, win.ULONG(len(items)))
	for p, j in items {
		index := win.LONG(j)
		if out != nil do SafeArrayPutElement(out, &index, p)
		uia_release((^Uia_Slot)(p))
	}
	return out
}

// --- The element -----------------------------------------------------------

@(private)
uia_simple := struct {
	using unknown: Uia_Unknown,
	options:       Uia_Get_I32,
	pattern:       proc "system" (this: ^Uia_Slot, id: i32, out: ^rawptr) -> win.HRESULT,
	property:      proc "system" (this: ^Uia_Slot, id: i32, out: ^Uia_Variant) -> win.HRESULT,
	host:          Uia_Get,
} {
	unknown = UIA_UNKNOWN,
	options = proc "system" (this: ^Uia_Slot, out: ^i32) -> win.HRESULT {
		out^ = UIA_PROVIDER_OPTIONS
		return win.S_OK
	},
	pattern = proc "system" (this: ^Uia_Slot, id: i32, out: ^rawptr) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		out^ = nil
		c, r := uia_enter(this)
		if r < 0 do return r
		if face, known := uia_pattern_face(id); known && face in uia_patterns(c.ui, c.a) do out^ = &uia_make(c.link, face, c.a.node).slots[0]
		return win.S_OK
	},
	property = proc "system" (this: ^Uia_Slot, id: i32, out: ^Uia_Variant) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		out^ = {}
		c, r := uia_enter(this)
		if r < 0 do return r
		out^ = uia_property(c.ui, c.k, Uia_Property(id))
		return win.S_OK
	},
	host = proc "system" (this: ^Uia_Slot, out: ^rawptr) -> win.HRESULT {
		context = uia_call_context(this)
		out^ = nil
		o := this.object
		if o.slots[2].procs == nil do return win.S_OK // the window's element alone has one
		if win.GetCurrentThreadId() != o.link.thread do return RPC_E_WRONG_THREAD
		if o.link.ui == nil do return UIA_E_ELEMENTNOTAVAILABLE
		b := &o.link.ui.a11y_backend
		return b.core.UiaHostProviderFromHwnd(b.hwnd, out)
	},
}

@(private)
uia_call_context :: proc "contextless" (this: ^Uia_Slot) -> runtime.Context {
	link := this.object.link
	if win.GetCurrentThreadId() == link.thread && link.ui != nil do return uia_context(link.ui)
	return runtime.default_context()
}

@(private)
uia_fragment := struct {
	using unknown: Uia_Unknown,
	navigate:      proc "system" (this: ^Uia_Slot, direction: i32, out: ^rawptr) -> win.HRESULT,
	runtime_id:    Uia_Get,
	bounds:        proc "system" (this: ^Uia_Slot, out: ^Uia_Rect) -> win.HRESULT,
	embedded:      Uia_Get,
	focus:         Uia_Act,
	root:          Uia_Get,
} {
	unknown = UIA_UNKNOWN,
	navigate = proc "system" (this: ^Uia_Slot, direction: i32, out: ^rawptr) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		out^ = nil
		c, r := uia_enter(this)
		if r < 0 do return r
		to := i32(-1)
		kids := c.a.children
		switch direction {
		case 0: // the parent (the window's own is its host's to say)
			to = c.a.parent
		case 1, 2: // the next, the previous sibling
			if c.a.parent < 0 do break
			siblings := c.b.tree[c.a.parent].children // in the tree's order
			at, _ := slice.binary_search(siblings, c.k)
			at += 1 if direction == 1 else -1
			if at >= 0 && at < len(siblings) do to = siblings[at]
		case 3: // the first, the last child
			if len(kids) > 0 do to = kids[0]
		case 4:
			if len(kids) > 0 do to = kids[len(kids) - 1]
		}
		if to >= 0 do out^ = uia_give(uia_element(c.ui, c.b.tree[to].node), .Fragment)
		return win.S_OK
	},
	runtime_id = proc "system" (this: ^Uia_Slot, out: ^rawptr) -> win.HRESULT {
		out^ = nil
		o := this.object
		if o.slots[2].procs != nil do return win.S_OK // the window's: its host's
		id := [3]i32{UIA_APPEND_RUNTIME_ID, i32(o.node.index), i32(o.node.gen)}
		out^ = SafeArrayCreateVector(VT_I4, 0, len(id))
		for &part, k in id {
			index := win.LONG(k)
			SafeArrayPutElement(out^, &index, &part)
		}
		return win.S_OK
	},
	bounds = proc "system" (this: ^Uia_Slot, out: ^Uia_Rect) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		out^ = {}
		c, r := uia_enter(this)
		if r < 0 do return r
		if uia_shows(c.a) do out^ = uia_on_screen(c.ui, c.a.bounds)
		return win.S_OK
	},
	embedded = proc "system" (this: ^Uia_Slot, out: ^rawptr) -> win.HRESULT {
		out^ = nil
		return win.S_OK
	},
	focus = proc "system" (this: ^Uia_Slot) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		c, r := uia_enter(this)
		if r < 0 do return r
		if c.k == 0 || c.a.node == uia_focus(c.ui) do return win.S_OK // (UI Automation focuses the window itself)
		if !c.ui.window.os.pumping do return RPC_E_SERVERCALL_RETRYLATER
		return uia_acted(c.ui, a11y_do(c.ui, c.a.node, .Focus))
	},
	root = proc "system" (this: ^Uia_Slot, out: ^rawptr) -> win.HRESULT {
		context = uia_call_context(this)
		out^ = nil
		// (Of an element whose node is gone too: letting go of it asks.)
		link := this.object.link
		if win.GetCurrentThreadId() != link.thread do return RPC_E_WRONG_THREAD
		if link.ui == nil do return UIA_E_ELEMENTNOTAVAILABLE
		out^ = uia_give(uia_element(link.ui, handle(link.ui, link.ui.root)), .Root)
		return win.S_OK
	},
}

@(private)
uia_root := struct {
	using unknown: Uia_Unknown,
	at_point:      proc "system" (this: ^Uia_Slot, x, y: f64, out: ^rawptr) -> win.HRESULT,
	focused:       Uia_Get,
} {
	unknown = UIA_UNKNOWN,
	at_point = proc "system" (this: ^Uia_Slot, x, y: f64, out: ^rawptr) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		out^ = nil
		c, r := uia_enter(this)
		if r < 0 do return r
		// The topmost node there, or the nearest around it that the tree has.
		for i := hit_test(c.ui, uia_in_window(c.ui, x, y)); i != 0; i = c.ui.nodes[i].parent {
			k := a11y_index_of(c.b.tree, c.b.at, handle(c.ui, i)) or_continue
			if k > 0 do out^ = uia_give(uia_element(c.ui, c.b.tree[k].node), .Fragment)
			break
		}
		return win.S_OK
	},
	focused = proc "system" (this: ^Uia_Slot, out: ^rawptr) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		out^ = nil
		c, r := uia_enter(this)
		if r < 0 do return r
		if focus := uia_focus(c.ui); focus != {} && focus != c.a.node do out^ = uia_give(uia_element(c.ui, focus), .Fragment)
		return win.S_OK
	},
}

// Where the window's contents begin on the screen, in its px.
@(private)
uia_origin :: proc(ui: ^UI) -> [2]f64 {
	p: win.POINT
	win.ClientToScreen(ui.a11y_backend.hwnd, &p)
	return {f64(p.x), f64(p.y)}
}

@(private)
uia_on_screen :: proc(ui: ^UI, r: Rect) -> Uia_Rect {
	at, scale := uia_origin(ui), f64(ui.window.scale)
	x0, y0 := math.floor(f64(r.x) * scale), math.floor(f64(r.y) * scale)
	return {at.x + x0, at.y + y0, math.ceil(f64(r.x + r.w) * scale) - x0, math.ceil(f64(r.y + r.h) * scale) - y0}
}

@(private)
uia_in_window :: proc(ui: ^UI, x, y: f64) -> [2]f32 {
	at, scale := uia_origin(ui), f64(ui.window.scale)
	return {f32((x - at.x) / scale), f32((y - at.y) / scale)}
}

// The value of property `id` of `tree[k]`; empty for one it does not have
// (UI Automation's default then).
@(private)
uia_property :: proc(ui: ^UI, k: i32, id: Uia_Property) -> Uia_Variant {
	b := &ui.a11y_backend
	a := &b.tree[k]
	role := UIA_ROLES[a.role]
	#partial switch id {
	case .Control_Type:
		return uia_v_i32(50000 + role.control)
	case .Localized_Control_Type:
		if role.localized != "" do return uia_v_str(role.localized)
	case .Name:
		return uia_v_str(uia_name(ui, a))
	case .Has_Keyboard_Focus:
		return uia_v_bool(a.node == uia_focus(ui) && window_focused(ui))
	case .Is_Keyboard_Focusable:
		return uia_v_bool(.Focusable in a.states || a.node == uia_focus(ui))
	case .Is_Enabled:
		return uia_v_bool(a.states & {.Disabled, .Inert} == {})
	case .Automation_Id:
		if name := ui.nodes[a.node.index].id; name != "" do return uia_v_str(name)
	case .Help_Text:
		return uia_v_str(a.description)
	case .Is_Control_Element, .Is_Content_Element:
		// A box that says nothing itself: clients go through it to its content.
		plain := a.role == .Group && a.name == "" && a.description == "" && a.live == .Off && a.labelled_by == {} && a.states & {.Focusable, .Expandable} == {}
		return uia_v_bool(!plain)
	case .Labeled_By:
		if _, there := a11y_index_of(b.tree, b.at, a.labelled_by); there do return {vt = VT_UNKNOWN, value = {unknown = uia_give(uia_element(ui, a.labelled_by))}}
	case .Is_Password:
		return uia_v_bool(a.role == .Password_Text)
	case .Is_Offscreen:
		return uia_v_bool(!uia_shows(a))
	case .Orientation:
		#partial switch a.role {
		case .Slider, .Splitter: return uia_v_i32(2 if a.bounds.h > a.bounds.w else 1)
		}
	case .Framework_Id:
		return uia_v_str("Gler")
	case .Is_Required_For_Form:
		return uia_v_bool(.Required in a.states)
	case .Item_Status:
		if .Busy in a.states do return uia_v_str("busy")
	case .Value_Value:
		return uia_v_str(a.value)
	case .Range_Value_Value:
		return {vt = VT_R8, value = {r8 = a.range[0]}}
	case .Expand_Collapse_State:
		return uia_v_i32(uia_expansion(a))
	case .Selection_Item_Selected:
		return uia_v_bool(uia_picked(a))
	case .Toggle_State:
		return uia_v_i32(uia_toggle_state(a))
	case .Is_Data_Valid_For_Form:
		return uia_v_bool(.Invalid not_in a.states)
	case .Live_Setting:
		return uia_v_i32(i32(a.live)) // (LiveSetting has the same three)
	case .Position_In_Set, .Size_Of_Set:
		if at, of, ok := uia_place(ui, k); ok do return uia_v_i32(i32(at if id == .Position_In_Set else of))
	case .Level:
		if a.role == .Tree_Item && a.level > 0 do return uia_v_i32(i32(a.level))
	case .Landmark_Type:
		if role.region do return uia_v_i32(80000 + role.landmark)
	case .Localized_Landmark_Type:
		if role.region do return uia_v_str(role.localized)
	case .Heading_Level:
		return uia_v_i32(80050 + (min(i32(a.level), 9) if a.role == .Heading else 0))
	case .Is_Dialog:
		return uia_v_bool(a.role == .Dialog)
	}
	return {}
}

// `a`'s name. A row and a live region that have none are read by what they
// show: clients do not look inside them.
@(private)
uia_name :: proc(ui: ^UI, a: ^Accessible) -> string {
	if a.name == "" && (a.role == .List_Item || a.live != .Off) do return a11y_shown_text(ui, a.node.index)
	return a.name
}

// Which one `tree[k]` is of how many like it: of a list's rows (all of them,
// those out of view too), a dropdown's options, tabs, radio buttons, menu
// items.
@(private)
uia_place :: proc(ui: ^UI, k: i32) -> (at, of: int, ok: bool) {
	b := &ui.a11y_backend
	a := &b.tree[k]
	i := a.node.index
	if .List_Row in ui.nodes[i].flags {
		return int(ui.nodes[i].row_index) + 1, list_count(ui, handle(ui, ui.nodes[i].parent)), true
	}
	#partial switch a.role {
	case .Option, .Tab, .Radio_Button, .Menu_Item, .List_Item:
	case: return
	}
	for kid in b.tree[a.parent].children do if b.tree[kid].role == a.role {
		of += 1
		if kid <= k do at += 1
	}
	return at, of, true
}

// ToggleState: off, on, indeterminate.
@(private)
uia_toggle_state :: proc(a: ^Accessible) -> i32 {
	return 2 if .Indeterminate in a.states else i32(.Checked in a.states)
}

@(private)
uia_expansion :: proc(a: ^Accessible) -> i32 {
	if .Expandable not_in a.states do return 3 // a leaf
	return 1 if .Expanded in a.states else 0
}

// The patterns `a` has, by its role.
@(private)
uia_patterns :: proc(ui: ^UI, a: ^Accessible) -> Uia_Faces {
	out: Uia_Faces
	if a.role != .Window do out += {.Scroll_Item}
	if .Editable in a.states do out += {.Value, .Text}
	if a.text_name do out += {.Text}
	if .Expandable in a.states do out += {.Expand_Collapse}
	#partial switch a.role {
	case .Button, .Link, .Menu_Item: out += {.Invoke}
	case .Tree_Item, .Table_Row, .Cell, .Column_Header:
		if is_clickable_box(ui, a.node.index) do out += {.Invoke}
	}
	#partial switch a.role {
	case .Check_Box, .Switch:                                   out += {.Toggle}
	case .Radio_Button, .Tab, .Option, .Tree_Item, .Table_Row:  out += {.Selection_Item}
	case .Radio_Group, .Tab_List, .List_Box, .Tree, .Table:     out += {.Selection}
	case .Combo_Box:                                            out += {.Value}
	case .Slider:                                               out += {.Range_Value, .Value} // its value as it shows, "40 %"
	case .Progress_Bar, .Spin_Button, .Splitter:                if .Indeterminate not_in a.states do out += {.Range_Value}
	case .Dialog:                                               out += {.Window}
	}
	return out
}

// --- Patterns --------------------------------------------------------------

@(private)
uia_invoke := struct {
	using unknown: Uia_Unknown,
	invoke:        Uia_Act,
} {
	unknown = UIA_UNKNOWN,
	invoke = proc "system" (this: ^Uia_Slot) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		return uia_do(this, .Activate)
	},
}

@(private)
uia_toggle := struct {
	using unknown: Uia_Unknown,
	toggle:        Uia_Act,
	state:         Uia_Get_I32,
} {
	unknown = UIA_UNKNOWN,
	toggle = proc "system" (this: ^Uia_Slot) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		return uia_do(this, .Activate)
	},
	state = proc "system" (this: ^Uia_Slot, out: ^i32) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		c, r := uia_enter(this)
		if r >= 0 do out^ = uia_toggle_state(c.a)
		return r
	},
}

@(private)
uia_value := struct {
	using unknown: Uia_Unknown,
	set:           proc "system" (this: ^Uia_Slot, value: win.LPCWSTR) -> win.HRESULT,
	value:         proc "system" (this: ^Uia_Slot, out: ^win.BSTR) -> win.HRESULT,
	read_only:     Uia_Get_I32,
} {
	unknown = UIA_UNKNOWN,
	set = proc "system" (this: ^Uia_Slot, value: win.LPCWSTR) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		c, r := uia_enter_act(this)
		if r < 0 do return r
		if !uia_writable(c.a) do return UIA_E_INVALIDOPERATION
		text, _ := win.wstring_to_utf8(value, -1, context.temp_allocator)
		return uia_acted(c.ui, a11y_set_text(c.ui, c.a.node, text))
	},
	value = proc "system" (this: ^Uia_Slot, out: ^win.BSTR) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		out^ = nil
		c, r := uia_enter(this)
		if r >= 0 do out^ = uia_bstr(c.a.value)
		return r
	},
	read_only = proc "system" (this: ^Uia_Slot, out: ^i32) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		c, r := uia_enter(this)
		if r >= 0 do out^ = i32(!uia_writable(c.a))
		return r
	},
}

@(private)
uia_writable :: proc(a: ^Accessible) -> bool {
	return .Editable in a.states && .Read_Only not_in a.states
}

@(private)
uia_range_value := struct {
	using unknown: Uia_Unknown,
	set:           proc "system" (this: ^Uia_Slot, value: f64) -> win.HRESULT,
	value:         Uia_Get_F64,
	read_only:     Uia_Get_I32,
	maximum:       Uia_Get_F64,
	minimum:       Uia_Get_F64,
	large_change:  Uia_Get_F64,
	small_change:  Uia_Get_F64,
} {
	unknown = UIA_UNKNOWN,
	set = proc "system" (this: ^Uia_Slot, value: f64) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		c, r := uia_enter_act(this)
		if r < 0 do return r
		if !(value >= c.a.range[1] && value <= c.a.range[2]) do return COM_E_INVALIDARG
		return uia_acted(c.ui, a11y_set_value(c.ui, c.a.node, value))
	},
	value = proc "system" (this: ^Uia_Slot, out: ^f64) -> win.HRESULT {return uia_range_part(this, out, .Value)},
	read_only = proc "system" (this: ^Uia_Slot, out: ^i32) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		c, r := uia_enter(this)
		if r >= 0 do out^ = i32(c.a.role != .Slider)
		return r
	},
	maximum = proc "system" (this: ^Uia_Slot, out: ^f64) -> win.HRESULT {return uia_range_part(this, out, .Maximum)},
	minimum = proc "system" (this: ^Uia_Slot, out: ^f64) -> win.HRESULT {return uia_range_part(this, out, .Minimum)},
	large_change = proc "system" (this: ^Uia_Slot, out: ^f64) -> win.HRESULT {return uia_range_part(this, out, .Large)},
	small_change = proc "system" (this: ^Uia_Slot, out: ^f64) -> win.HRESULT {return uia_range_part(this, out, .Small)},
}

@(private)
Uia_Range_Part :: enum u8 {
	Value,
	Minimum,
	Maximum,
	Small, // its step, a hundredth of the range without one
	Large, // ten of them
}

@(private)
uia_range_part :: proc "contextless" (this: ^Uia_Slot, out: ^f64, part: Uia_Range_Part) -> win.HRESULT {
	context = uia_call_context(this)
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	c, r := uia_enter(this)
	if r < 0 do return r
	switch part {
	case .Value, .Minimum, .Maximum:
		out^ = c.a.range[int(part)]
	case .Small, .Large:
		out^ = c.a.step if c.a.step > 0 else (c.a.range[2] - c.a.range[1]) / 100
		if part == .Large do out^ = min(out^ * 10, c.a.range[2] - c.a.range[1])
	}
	return win.S_OK
}

@(private)
uia_selection := struct {
	using unknown: Uia_Unknown,
	selected:      Uia_Get,
	multiple:      Uia_Get_I32,
	required:      Uia_Get_I32,
} {
	unknown = UIA_UNKNOWN,
	selected = proc "system" (this: ^Uia_Slot, out: ^rawptr) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		out^ = nil
		c, r := uia_enter(this)
		if r < 0 do return r
		items := make([dynamic]rawptr, context.temp_allocator)
		for &a, k in c.b.tree[c.k + 1:] {
			if uia_picked(&a) && uia_container(c.b, c.k + 1 + i32(k)) == c.k do append(&items, uia_give(uia_element(c.ui, a.node)))
		}
		out^ = uia_array(items[:])
		return win.S_OK
	},
	multiple = proc "system" (this: ^Uia_Slot, out: ^i32) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		c, r := uia_enter(this)
		if r >= 0 do out^ = i32(c.a.role == .Tree || c.a.role == .Table) // the app's to say (set_row_selected)
		return r
	},
	required = proc "system" (this: ^Uia_Slot, out: ^i32) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		c, r := uia_enter(this)
		if r >= 0 do out^ = i32(c.a.role == .Tab_List)
		return r
	},
}

// The nearest node around item `tree[k]` that items are chosen in, -1 for
// none.
@(private)
uia_container :: proc(b: ^A11y_Backend, k: i32) -> i32 {
	want: bit_set[Role]
	#partial switch b.tree[k].role {
	case .Radio_Button: want = {.Radio_Group}
	case .Tab:          want = {.Tab_List}
	case .Option:       want = {.List_Box}
	case .Tree_Item:    want = {.Tree}
	case .Table_Row:    want = {.Table}
	case:               return -1
	}
	for p := b.tree[k].parent; p >= 0; p = b.tree[p].parent do if b.tree[p].role in want do return p
	return -1
}

@(private)
uia_selection_item := struct {
	using unknown: Uia_Unknown,
	select:        Uia_Act,
	add:           Uia_Act,
	remove:        Uia_Act,
	selected:      Uia_Get_I32,
	container:     Uia_Get,
} {
	unknown = UIA_UNKNOWN,
	select = proc "system" (this: ^Uia_Slot) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		return uia_do(this, .Activate)
	},
	add = proc "system" (this: ^Uia_Slot) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		c, r := uia_enter(this)
		if r < 0 do return r
		// One is chosen at a time: added only where none is.
		if uia_picked(c.a) do return win.S_OK
		group := uia_container(c.b, c.k)
		for &a, k in c.b.tree do if uia_picked(&a) && uia_container(c.b, i32(k)) == group do return UIA_E_INVALIDOPERATION
		return uia_do(this, .Activate)
	},
	remove = proc "system" (this: ^Uia_Slot) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		c, r := uia_enter(this)
		if r < 0 do return r
		return UIA_E_INVALIDOPERATION if uia_picked(c.a) else win.S_OK
	},
	selected = proc "system" (this: ^Uia_Slot, out: ^i32) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		c, r := uia_enter(this)
		if r >= 0 do out^ = i32(uia_picked(c.a))
		return r
	},
	container = proc "system" (this: ^Uia_Slot, out: ^rawptr) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		out^ = nil
		c, r := uia_enter(this)
		if r < 0 do return r
		if group := uia_container(c.b, c.k); group >= 0 do out^ = uia_give(uia_element(c.ui, c.b.tree[group].node))
		return win.S_OK
	},
}

@(private)
uia_expand_collapse := struct {
	using unknown: Uia_Unknown,
	expand:        Uia_Act,
	collapse:      Uia_Act,
	state:         Uia_Get_I32,
} {
	unknown = UIA_UNKNOWN,
	expand = proc "system" (this: ^Uia_Slot) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		return uia_expand(this, true)
	},
	collapse = proc "system" (this: ^Uia_Slot) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		return uia_expand(this, false)
	},
	state = proc "system" (this: ^Uia_Slot, out: ^i32) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		c, r := uia_enter(this)
		if r >= 0 do out^ = uia_expansion(c.a)
		return r
	},
}

@(private)
uia_expand :: proc(this: ^Uia_Slot, open: bool) -> win.HRESULT {
	c, r := uia_enter_act(this)
	if r < 0 do return r
	if .Expandable not_in c.a.states do return UIA_E_INVALIDOPERATION
	if (.Expanded in c.a.states) == open do return win.S_OK
	node := c.a.node
	#partial switch c.a.role {
	case .Combo_Box:
		return uia_acted(c.ui, a11y_do(c.ui, node, .Expand if open else .Collapse))
	case .Menu_Item:
		if sub := submenu_of(c.ui, node.index); !open && sub != 0 {
			close_popover(c.ui, handle(c.ui, sub))
			return uia_acted(c.ui, true)
		}
	case .Tree_Item, .Table_Row, .Cell:
		// What a click on one does is the app's: it may only choose it.
		return UIA_E_NOTSUPPORTED
	}
	// A disclosure: pressing it opens and closes it.
	return uia_acted(c.ui, a11y_do(c.ui, node, .Activate))
}

@(private)
uia_scroll_item := struct {
	using unknown: Uia_Unknown,
	show:          Uia_Act,
} {
	unknown = UIA_UNKNOWN,
	show = proc "system" (this: ^Uia_Slot) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		c, r := uia_enter(this)
		if r < 0 do return r
		if !c.ui.window.os.pumping do return RPC_E_SERVERCALL_RETRYLATER
		a11y_scroll(c.ui, c.a.node, .Anywhere)
		return uia_acted(c.ui, true)
	},
}

// A dialog's.
@(private)
uia_window := struct {
	using unknown: Uia_Unknown,
	set_state:     proc "system" (this: ^Uia_Slot, state: i32) -> win.HRESULT,
	close:         Uia_Act,
	wait:          proc "system" (this: ^Uia_Slot, ms: i32, out: ^i32) -> win.HRESULT,
	can_maximize:  Uia_Get_I32,
	can_minimize:  Uia_Get_I32,
	modal:         Uia_Get_I32,
	state:         Uia_Get_I32,
	interaction:   Uia_Get_I32,
	topmost:       Uia_Get_I32,
} {
	unknown = UIA_UNKNOWN,
	set_state = proc "system" (this: ^Uia_Slot, state: i32) -> win.HRESULT {
		return win.S_OK if state == 0 else UIA_E_INVALIDOPERATION
	},
	close = proc "system" (this: ^Uia_Slot) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		c, r := uia_enter_act(this)
		if r < 0 do return r
		// As Escape closes the one on top.
		i := c.a.node.index
		done := false
		if n := len(c.ui.popovers); n > 0 {
			if live(c.ui, c.ui.popovers[n - 1].node) == i do done = dismiss_top_popover(c.ui)
		} else if top_modal(c.ui) == i {
			done = dismiss_top_modal(c.ui)
		}
		return uia_acted(c.ui, done)
	},
	wait = proc "system" (this: ^Uia_Slot, ms: i32, out: ^i32) -> win.HRESULT {
		out^ = 1 // a call comes when the app is idle
		return win.S_OK
	},
	can_maximize = uia_window_never,
	can_minimize = uia_window_never,
	modal = proc "system" (this: ^Uia_Slot, out: ^i32) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		c, r := uia_enter(this)
		if r >= 0 do out^ = i32(.Modal in c.a.states)
		return r
	},
	state = uia_window_never, // 0: neither maximized nor minimized
	interaction = proc "system" (this: ^Uia_Slot, out: ^i32) -> win.HRESULT {
		context = uia_call_context(this)
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		c, r := uia_enter(this)
		if r >= 0 do out^ = 3 if .Inert in c.a.states else 2 // behind another dialog, or ready
		return r
	},
	topmost = uia_window_never,
}

@(private)
uia_window_never :: proc "system" (this: ^Uia_Slot, out: ^i32) -> win.HRESULT {
	out^ = 0
	return win.S_OK
}

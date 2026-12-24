#+build windows
package skald_tests

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:sync"
import win "core:sys/windows"
import "core:time"

// A UI Automation client, as a screen reader is one: what the test of the
// backend (uia_windows_test.odin) calls of UIAutomationClient.h. An interface
// is a rawptr; its procedures are called by their place in its table
// (after IUnknown's three).

foreign import uia_client_oleaut32 "system:OleAut32.lib"

@(default_calling_convention = "system")
foreign uia_client_oleaut32 {
	SysAllocString :: proc(s: win.wstring) -> win.BSTR ---
	SafeArrayGetUBound :: proc(array: rawptr, dimension: win.UINT, bound: ^win.LONG) -> win.HRESULT ---
	SafeArrayGetElement :: proc(array: rawptr, index: ^win.LONG, value: rawptr) -> win.HRESULT ---
	SafeArrayDestroy :: proc(array: rawptr) -> win.HRESULT ---
}

Uc_Variant :: struct {
	vt:    u16,
	_:     [3]u16,
	value: struct #raw_union {
		i4:      i32,
		boolean: i16,
		r8:      f64,
		bstr:    win.BSTR,
		_:       [2]rawptr,
	},
}

CLSID_CUIAUTOMATION_8 := win.GUID{0xe22ad333, 0xb25f, 0x460c, {0x83, 0xd0, 0x05, 0x81, 0x10, 0x73, 0x95, 0xc9}}
IID_IUIAUTOMATION := win.GUID{0x30cbe57d, 0xd9d0, 0x452a, {0xab, 0x13, 0x7a, 0xc5, 0xac, 0x48, 0x25, 0xee}}
IID_IUIAUTOMATION_5 := win.GUID{0x25f700c8, 0xd816, 0x4057, {0xa9, 0xdc, 0x3c, 0xbd, 0xee, 0x77, 0xe2, 0x56}}

// Pattern ids and the client's interface of each.
Uc_Pattern :: enum i32 {
	Invoke          = 10000,
	Selection       = 10001,
	Value           = 10002,
	Range_Value     = 10003,
	Expand_Collapse = 10005,
	Window          = 10009,
	Selection_Item  = 10010,
	Text            = 10014,
	Toggle          = 10015,
	Scroll_Item     = 10017,
	Text_2          = 10024,
}

UC_PATTERN_NAMES := #sparse[Uc_Pattern]string {
	.Invoke = "Invoke", .Selection = "Selection", .Value = "Value", .Range_Value = "RangeValue", .Expand_Collapse = "ExpandCollapse", .Window = "Window",
	.Selection_Item = "SelectionItem", .Text = "Text", .Toggle = "Toggle", .Scroll_Item = "ScrollItem", .Text_2 = "Text2",
}

uc_iid :: proc(p: Uc_Pattern) -> win.GUID {
	switch p {
	case .Invoke:          return {0xfb377fbe, 0x8ea6, 0x46d5, {0x9c, 0x73, 0x64, 0x99, 0x64, 0x2d, 0x30, 0x59}}
	case .Selection:       return {0x5ed5202e, 0xb2ac, 0x47a6, {0xb6, 0x38, 0x4b, 0x0b, 0xf1, 0x40, 0xd7, 0x8e}}
	case .Value:           return {0xa94cd8b1, 0x0844, 0x4cd6, {0x9d, 0x2d, 0x64, 0x05, 0x37, 0xab, 0x39, 0xe9}}
	case .Range_Value:     return {0x59213f4f, 0x7346, 0x49e5, {0xb1, 0x20, 0x80, 0x55, 0x59, 0x87, 0xa1, 0x48}}
	case .Expand_Collapse: return {0x619be086, 0x1f4e, 0x4ee4, {0xba, 0xfa, 0x21, 0x01, 0x28, 0x73, 0x87, 0x30}}
	case .Window:          return {0x0faef453, 0x9208, 0x43ef, {0xbb, 0xb2, 0x3b, 0x48, 0x51, 0x77, 0x86, 0x4f}}
	case .Selection_Item:  return {0xa8efa66a, 0x0fda, 0x421a, {0x91, 0x94, 0x38, 0x02, 0x1f, 0x35, 0x78, 0xea}}
	case .Text:            return {0x32eba289, 0x3583, 0x42c9, {0x9c, 0x59, 0x3b, 0x6d, 0x9a, 0x1e, 0x9b, 0x6a}}
	case .Toggle:          return {0x94cf8058, 0x9b8d, 0x4ab9, {0x8b, 0xfd, 0x4c, 0xd0, 0xa3, 0x3c, 0x8c, 0x70}}
	case .Scroll_Item:     return {0xb488300f, 0xd015, 0x4f19, {0x9c, 0x29, 0xbb, 0x59, 0x5e, 0x36, 0x45, 0xef}}
	case .Text_2:          return {0x506a921a, 0xfcc9, 0x409f, {0xb2, 0x3b, 0x37, 0xeb, 0x74, 0x10, 0x68, 0x72}}
	}
	return {}
}

// Procedure `index` of interface `p`.
uc :: proc "contextless" (p: rawptr, index: int, $T: typeid) -> T {
	table := (^[^]rawptr)(p)^
	return transmute(T)table[3 + index]
}

uc_release :: proc "contextless" (p: rawptr) {
	if p != nil do (^win.IUnknown)(p).Release((^win.IUnknown)(p))
}

Uc_Act :: proc "system" (this: rawptr) -> win.HRESULT
Uc_Get :: proc "system" (this: rawptr, out: ^rawptr) -> win.HRESULT
Uc_Get_Int :: proc "system" (this: rawptr, out: ^i32) -> win.HRESULT
Uc_Get_F64 :: proc "system" (this: rawptr, out: ^f64) -> win.HRESULT
Uc_Get_Str :: proc "system" (this: rawptr, out: ^win.BSTR) -> win.HRESULT

uc_act :: proc(p: rawptr, index: int) -> win.HRESULT {return uc(p, index, Uc_Act)(p)}

uc_get :: proc(p: rawptr, index: int) -> rawptr {
	out: rawptr
	uc(p, index, Uc_Get)(p, &out)
	return out
}

uc_int :: proc(p: rawptr, index: int) -> i32 {
	out: i32 = -999
	if r := uc(p, index, Uc_Get_Int)(p, &out); r < 0 do return i32(r)
	return out
}

uc_f64 :: proc(p: rawptr, index: int) -> f64 {
	out: f64 = -999
	uc(p, index, Uc_Get_F64)(p, &out)
	return out
}

// (The caller's temp memory.)
uc_take_bstr :: proc(s: win.BSTR) -> string {
	if s == nil do return ""
	defer win.SysFreeString(s)
	out, _ := win.wstring_to_utf8(win.wstring(s), -1, context.temp_allocator)
	return out
}

uc_str :: proc(p: rawptr, index: int) -> string {
	s: win.BSTR
	uc(p, index, Uc_Get_Str)(p, &s)
	return uc_take_bstr(s)
}

// IUIAutomationElement's properties.
uc_name :: proc(el: rawptr) -> string {return uc_str(el, 20)}
uc_id :: proc(el: rawptr) -> string {return uc_str(el, 26)}
uc_control :: proc(el: rawptr) -> i32 {return uc_int(el, 18)}

uc_property :: proc(el: rawptr, id: i32) -> Uc_Variant {
	v: Uc_Variant
	uc(el, 7, proc "system" (this: rawptr, id: i32, out: ^Uc_Variant) -> win.HRESULT)(el, id, &v)
	return v
}

uc_property_i32 :: proc(el: rawptr, id: i32) -> i32 {
	v := uc_property(el, id)
	return i32(v.value.boolean) if v.vt == 11 else v.value.i4
}

uc_property_str :: proc(el: rawptr, id: i32) -> string {
	v := uc_property(el, id)
	return uc_take_bstr(v.value.bstr) if v.vt == 8 else ""
}

uc_bounds :: proc(el: rawptr) -> win.RECT {
	r: win.RECT
	uc(el, 40, proc "system" (this: rawptr, out: ^win.RECT) -> win.HRESULT)(el, &r)
	return r
}

uc_pattern :: proc(el: rawptr, p: Uc_Pattern) -> rawptr {
	found, out: rawptr
	uc(el, 13, proc "system" (this: rawptr, id: i32, out: ^rawptr) -> win.HRESULT)(el, i32(p), &found)
	if found == nil do return nil
	defer uc_release(found)
	iid := uc_iid(p)
	(^win.IUnknown)(found).QueryInterface((^win.IUnknown)(found), &iid, &out)
	return out
}

// The patterns an element has, by name.
uc_patterns :: proc(el: rawptr) -> string {
	b := strings.builder_make(context.temp_allocator)
	for id in Uc_Pattern {
		if UC_PATTERN_NAMES[id] == "" || id == .Text_2 do continue
		p := uc_pattern(el, id)
		if p == nil do continue
		uc_release(p)
		if strings.builder_len(b) > 0 do strings.write_byte(&b, ' ')
		strings.write_string(&b, UC_PATTERN_NAMES[id])
	}
	return strings.to_string(b)
}

// Runs act `index` of pattern `p` of `el`.
uc_do :: proc(el: rawptr, p: Uc_Pattern, index: int) -> win.HRESULT {
	pattern := uc_pattern(el, p)
	if pattern == nil do return -1
	defer uc_release(pattern)
	return uc_act(pattern, index)
}

uc_pattern_int :: proc(el: rawptr, p: Uc_Pattern, index: int) -> i32 {
	pattern := uc_pattern(el, p)
	if pattern == nil do return -1
	defer uc_release(pattern)
	return uc_int(pattern, index)
}

uc_value :: proc(el: rawptr) -> string {
	pattern := uc_pattern(el, .Value)
	if pattern == nil do return "(no value)"
	defer uc_release(pattern)
	return uc_str(pattern, 1)
}

uc_bstr :: proc(s: string) -> win.BSTR {
	return SysAllocString(win.utf8_to_wstring(s, context.temp_allocator))
}

// The first element under `el` with automation id `id`.
uc_find :: proc(client, el: rawptr, id: string) -> rawptr {
	condition, out: rawptr
	v := Uc_Variant{vt = 8, value = {bstr = uc_bstr(id)}}
	uc(client, 20, proc "system" (this: rawptr, property: i32, value: Uc_Variant, out: ^rawptr) -> win.HRESULT)(client, 30011, v, &condition)
	win.SysFreeString(v.value.bstr)
	if condition == nil do return nil
	defer uc_release(condition)
	uc(el, 2, proc "system" (this: rawptr, scope: i32, condition: rawptr, out: ^rawptr) -> win.HRESULT)(el, 4, condition, &out) // descendants
	return out
}

// Text ranges.
uc_range_text :: proc(range: rawptr, limit: i32 = -1) -> string {
	s: win.BSTR
	uc(range, 9, proc "system" (this: rawptr, limit: i32, out: ^win.BSTR) -> win.HRESULT)(range, limit, &s)
	return uc_take_bstr(s)
}

uc_range_expand :: proc(range: rawptr, unit: i32) {
	uc(range, 3, proc "system" (this: rawptr, unit: i32) -> win.HRESULT)(range, unit)
}

uc_range_move :: proc(range: rawptr, unit, count: i32) -> i32 {
	moved: i32 = -999
	uc(range, 10, proc "system" (this: rawptr, unit, count: i32, out: ^i32) -> win.HRESULT)(range, unit, count, &moved)
	return moved
}

uc_range_move_end :: proc(range: rawptr, end, unit, count: i32) -> i32 {
	moved: i32 = -999
	uc(range, 11, proc "system" (this: rawptr, end, unit, count: i32, out: ^i32) -> win.HRESULT)(range, end, unit, count, &moved)
	return moved
}

uc_range_rects :: proc(range: rawptr) -> []f64 {
	array := uc_get(range, 7)
	if array == nil do return nil
	defer SafeArrayDestroy(array)
	last: win.LONG
	if SafeArrayGetUBound(array, 1, &last) < 0 do return nil
	out := make([]f64, int(last) + 1, context.temp_allocator)
	for &v, k in out {
		index := win.LONG(k)
		SafeArrayGetElement(array, &index, &v)
	}
	return out
}

// The first range of a range array, which it releases.
uc_first_range :: proc(ranges: rawptr) -> rawptr {
	if ranges == nil do return nil
	defer uc_release(ranges)
	out: rawptr
	uc(ranges, 1, proc "system" (this: rawptr, index: i32, out: ^rawptr) -> win.HRESULT)(ranges, 0, &out)
	return out
}

// --- Events ----------------------------------------------------------------

// An event a client heard: its kind (the event's or the property's id), whose
// (its automation id), and what it said.
Uc_Heard :: struct {
	id:   i32,
	who:  string,
	text: string,
}

Uc_Ear :: struct {
	mutex: sync.Mutex,
	heard: [dynamic]Uc_Heard, // all of it on the process's heap: events come on threads of UI Automation's own
}

// The client's five kinds of handler, each an object of one procedure.
Uc_Handler :: struct {
	procs: ^[4]rawptr,
	iid:   win.GUID,
	ear:   ^Uc_Ear,
	refs:  i32,
}

uc_hear :: proc(ear: ^Uc_Ear, sender: rawptr, id: i32, text := "") {
	who := uc_id(sender) if sender != nil else ""
	sync.mutex_lock(&ear.mutex)
	defer sync.mutex_unlock(&ear.mutex)
	heap := runtime.heap_allocator()
	if ear.heard == nil do ear.heard = make([dynamic]Uc_Heard, heap)
	append(&ear.heard, Uc_Heard{id, strings.clone(who, heap), strings.clone(text, heap)})
}

@(private = "file")
handler_query :: proc "system" (this: ^Uc_Handler, iid: ^win.GUID, out: ^rawptr) -> win.HRESULT {
	if iid^ != this.iid && iid^ != win.IUnknown_UUID^ {
		out^ = nil
		return win.HRESULT(0x80004002 - 1 << 32)
	}
	sync.atomic_add(&this.refs, 1)
	out^ = this
	return 0
}

@(private = "file")
handler_add_ref :: proc "system" (this: ^Uc_Handler) -> win.ULONG {return win.ULONG(sync.atomic_add(&this.refs, 1) + 1)}

@(private = "file")
handler_release :: proc "system" (this: ^Uc_Handler) -> win.ULONG {return win.ULONG(sync.atomic_sub(&this.refs, 1) - 1)}

@(private = "file")
focus_procs := [4]rawptr{rawptr(handler_query), rawptr(handler_add_ref), rawptr(handler_release), rawptr(proc "system" (this: ^Uc_Handler, sender: rawptr) -> win.HRESULT {
	context = runtime.default_context()
	uc_hear(this.ear, sender, 20005)
	return 0
})}

@(private = "file")
event_procs := [4]rawptr{rawptr(handler_query), rawptr(handler_add_ref), rawptr(handler_release), rawptr(proc "system" (this: ^Uc_Handler, sender: rawptr, id: i32) -> win.HRESULT {
	context = runtime.default_context()
	uc_hear(this.ear, sender, id)
	return 0
})}

@(private = "file")
property_procs := [4]rawptr{rawptr(handler_query), rawptr(handler_add_ref), rawptr(handler_release), rawptr(proc "system" (this: ^Uc_Handler, sender: rawptr, id: i32, value: Uc_Variant) -> win.HRESULT {
	context = runtime.default_context()
	text := ""
	switch value.vt {
	case 3:  text = fmt.tprint(value.value.i4)
	case 5:  text = fmt.tprint(value.value.r8)
	case 8:  text, _ = win.wstring_to_utf8(win.wstring(value.value.bstr), -1, context.temp_allocator)
	case 11: text = fmt.tprint(value.value.boolean != 0)
	}
	uc_hear(this.ear, sender, id, text)
	return 0
})}

@(private = "file")
structure_procs := [4]rawptr{rawptr(handler_query), rawptr(handler_add_ref), rawptr(handler_release), rawptr(proc "system" (this: ^Uc_Handler, sender: rawptr, change: i32, id: rawptr) -> win.HRESULT {
	context = runtime.default_context()
	uc_hear(this.ear, sender, 20002, fmt.tprint(change))
	return 0
})}

@(private = "file")
notification_procs := [4]rawptr{rawptr(handler_query), rawptr(handler_add_ref), rawptr(handler_release), rawptr(proc "system" (this: ^Uc_Handler, sender: rawptr, kind, processing: i32, text, activity: win.BSTR) -> win.HRESULT {
	context = runtime.default_context()
	said, _ := win.wstring_to_utf8(win.wstring(text), -1, context.temp_allocator)
	uc_hear(this.ear, sender, 20035, fmt.tprintf("%s (%d)", said, processing))
	return 0
})}

Uc_Handlers :: struct {
	focus, event, property, structure, notification: Uc_Handler,
}

// Hears every kind of event under `el`: the errors of subscribing ("" for none).
uc_listen :: proc(client, el: rawptr, h: ^Uc_Handlers, ear: ^Uc_Ear) -> string {
	h.focus = {&focus_procs, {0xc270f6b5, 0x5c69, 0x4290, {0x97, 0x45, 0x7a, 0x7f, 0x97, 0x16, 0x94, 0x68}}, ear, 1}
	h.event = {&event_procs, {0x146c3c17, 0xf12e, 0x4e22, {0x8c, 0x27, 0xf8, 0x94, 0xb9, 0xb7, 0x9c, 0x69}}, ear, 1}
	h.property = {&property_procs, {0x40cd37d4, 0xc756, 0x4b0c, {0x8c, 0x6f, 0xbd, 0xdf, 0xee, 0xb1, 0x3b, 0x50}}, ear, 1}
	h.structure = {&structure_procs, {0xe81d1b4e, 0x11c5, 0x42f8, {0x97, 0x54, 0xe7, 0x03, 0x6c, 0x79, 0xf0, 0x54}}, ear, 1}
	h.notification = {&notification_procs, {0xc7cb2637, 0xe6c2, 0x4d0c, {0x85, 0xde, 0x49, 0x48, 0xc0, 0x21, 0x75, 0xc7}}, ear, 1}
	SUBTREE :: 7
	b := strings.builder_make(context.temp_allocator)
	if r := uc(client, 36, proc "system" (this, cache, handler: rawptr) -> win.HRESULT)(client, nil, &h.focus); r < 0 do fmt.sbprintf(&b, "focus %x; ", u32(r))
	for id in ([]i32{20000, 20003, 20012, 20014, 20015, 20016, 20024}) {
		if r := uc(client, 29, proc "system" (this: rawptr, id: i32, el: rawptr, scope: i32, cache, handler: rawptr) -> win.HRESULT)(client, id, el, SUBTREE, nil, &h.event); r < 0 do fmt.sbprintf(&b, "event %d %x; ", id, u32(r))
	}
	properties := []i32{30005, 30010, 30013, 30045, 30047, 30070, 30079, 30086, 30103}
	if r := uc(client, 31, proc "system" (this, el: rawptr, scope: i32, cache, handler: rawptr, ids: [^]i32, n: i32) -> win.HRESULT)(client, el, SUBTREE, nil, &h.property, raw_data(properties), i32(len(properties))); r < 0 do fmt.sbprintf(&b, "properties %x; ", u32(r))
	if r := uc(client, 34, proc "system" (this, el: rawptr, scope: i32, cache, handler: rawptr) -> win.HRESULT)(client, el, SUBTREE, nil, &h.structure); r < 0 do fmt.sbprintf(&b, "structure %x; ", u32(r))
	five: rawptr
	iid := IID_IUIAUTOMATION_5
	(^win.IUnknown)(client).QueryInterface((^win.IUnknown)(client), &iid, &five)
	if five != nil {
		if r := uc(five, 65, proc "system" (this, el: rawptr, scope: i32, cache, handler: rawptr) -> win.HRESULT)(five, el, SUBTREE, nil, &h.notification); r < 0 do fmt.sbprintf(&b, "notifications %x; ", u32(r))
		uc_release(five)
	} else {
		fmt.sbprint(&b, "no IUIAutomation5; ")
	}
	return strings.to_string(b)
}

// Waits until event `id` of `who` came (with `text`, unless ""), taking what
// was heard before it.
uc_wait_for :: proc(ear: ^Uc_Ear, id: i32, who: string, text := "") -> bool {
	for _ in 0 ..< 250 {
		{
			sync.mutex_lock(&ear.mutex)
			defer sync.mutex_unlock(&ear.mutex)
			for h in ear.heard do if h.id == id && h.who == who && (text == "" || h.text == text) do return true
		}
		time.sleep(20 * time.Millisecond)
	}
	return false
}

uc_forget :: proc(ear: ^Uc_Ear) {
	sync.mutex_lock(&ear.mutex)
	defer sync.mutex_unlock(&ear.mutex)
	for h in ear.heard {
		delete(h.who, runtime.heap_allocator())
		delete(h.text, runtime.heap_allocator())
	}
	clear(&ear.heard)
}

// What was heard, for a failure's message.
uc_heard :: proc(ear: ^Uc_Ear) -> string {
	sync.mutex_lock(&ear.mutex)
	defer sync.mutex_unlock(&ear.mutex)
	b := strings.builder_make(context.temp_allocator)
	for h in ear.heard do fmt.sbprintf(&b, "%d:%s:%s ", h.id, h.who, h.text)
	return strings.to_string(b)
}

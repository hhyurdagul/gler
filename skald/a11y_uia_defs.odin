#+build windows
package skald

import win "core:sys/windows"

// What UI Automation's headers (UIAutomationCore.h, UIAutomationClient.h)
// define, as far as the backend uses it.

foreign import uia_oleaut32 "system:OleAut32.lib"

@(private, default_calling_convention = "system")
foreign uia_oleaut32 {
	SysAllocStringLen :: proc(s: [^]u16, n: win.UINT) -> win.BSTR ---
	SysStringLen :: proc(s: win.BSTR) -> win.UINT ---
	VariantClear :: proc(v: ^Uia_Variant) -> win.HRESULT ---
	SafeArrayCreateVector :: proc(vt: u16, lower: win.LONG, count: win.ULONG) -> rawptr ---
	SafeArrayPutElement :: proc(array: rawptr, index: ^win.LONG, value: rawptr) -> win.HRESULT ---
}

@(private)
VT_EMPTY :: 0
@(private)
VT_I4 :: 3
@(private)
VT_R8 :: 5
@(private)
VT_BSTR :: 8
@(private)
VT_BOOL :: 11
@(private)
VT_UNKNOWN :: 13

// A VARIANT.
@(private)
Uia_Variant :: struct {
	vt:    u16,
	_:     [3]u16,
	using value: struct #raw_union {
		i4:      i32,
		boolean: i16, // -1 or 0
		r8:      f64,
		bstr:    win.BSTR,
		unknown: rawptr,
		_:       [2]rawptr,
	},
}

@(private)
Uia_Rect :: struct {
	left, top, width, height: f64,
}

@(private)
UIA_ROOT_OBJECT_ID :: -25
@(private)
UIA_APPEND_RUNTIME_ID :: 3
// The provider runs in the app, and its calls arrive on the thread that made
// it, through its message loop.
@(private)
UIA_PROVIDER_OPTIONS :: 0x2 | 0x20

@(private)
UIA_E_ELEMENTNOTENABLED :: win.HRESULT(0x80040200 - 1 << 32)
@(private)
UIA_E_ELEMENTNOTAVAILABLE :: win.HRESULT(0x80040201 - 1 << 32)
@(private)
UIA_E_NOTSUPPORTED :: win.HRESULT(0x80040204 - 1 << 32)
@(private)
UIA_E_INVALIDOPERATION :: win.HRESULT(0x80131509 - 1 << 32)
@(private)
COM_E_NOINTERFACE :: win.HRESULT(0x80004002 - 1 << 32)
@(private)
COM_E_INVALIDARG :: win.HRESULT(0x80070057 - 1 << 32)
@(private)
RPC_E_WRONG_THREAD :: win.HRESULT(0x8001010E - 1 << 32)
@(private)
RPC_E_SERVERCALL_RETRYLATER :: win.HRESULT(0x8001010A - 1 << 32)

// The procedures of UIAutomationCore.dll, loaded when a client first asks
// about the window: an app nobody asks does not load it, and one on a system
// without some of them still starts.
@(private)
Uia_Core :: struct {
	UiaReturnRawElementProvider:           proc "system" (hwnd: win.HWND, w: win.WPARAM, l: win.LPARAM, provider: rawptr) -> win.LRESULT,
	UiaHostProviderFromHwnd:               proc "system" (hwnd: win.HWND, provider: ^rawptr) -> win.HRESULT,
	UiaClientsAreListening:                proc "system" () -> win.BOOL,
	UiaRaiseAutomationEvent:               proc "system" (provider: rawptr, event: i32) -> win.HRESULT,
	UiaRaiseAutomationPropertyChangedEvent: proc "system" (provider: rawptr, property: i32, old, new: Uia_Variant) -> win.HRESULT,
	UiaRaiseStructureChangedEvent:         proc "system" (provider: rawptr, change: i32, id: [^]i32, id_len: i32) -> win.HRESULT,
	UiaGetReservedNotSupportedValue:       proc "system" (value: ^rawptr) -> win.HRESULT,
	UiaDisconnectProvider:                 proc "system" (provider: rawptr) -> win.HRESULT, // Windows 8 and later
	UiaRaiseNotificationEvent:             proc "system" (provider: rawptr, kind, processing: i32, text, activity: win.BSTR) -> win.HRESULT, // Windows 10 1709 and later
}

// What a COM object of the backend is asked for by: an element's three
// interfaces, one of its patterns, or a range of its text.
@(private)
Uia_Face :: enum u8 {
	Simple,
	Fragment,
	Root,
	Invoke,
	Toggle,
	Value,
	Range_Value,
	Selection,
	Selection_Item,
	Expand_Collapse,
	Scroll_Item,
	Window,
	Text,
	Range,
}
@(private)
Uia_Faces :: bit_set[Uia_Face; u16]

@(private)
UIA_IID := [Uia_Face]win.GUID {
	.Simple          = {0xd6dd68d1, 0x86fd, 0x4332, {0x86, 0x66, 0x9a, 0xbe, 0xde, 0xa2, 0xd2, 0x4c}},
	.Fragment        = {0xf7063da8, 0x8359, 0x439c, {0x92, 0x97, 0xbb, 0xc5, 0x29, 0x9a, 0x7d, 0x87}},
	.Root            = {0x620ce2a5, 0xab8f, 0x40a9, {0x86, 0xcb, 0xde, 0x3c, 0x75, 0x59, 0x9b, 0x58}},
	.Invoke          = {0x54fcb24b, 0xe18e, 0x47a2, {0xb4, 0xd3, 0xec, 0xcb, 0xe7, 0x75, 0x99, 0xa2}},
	.Toggle          = {0x56d00bd0, 0xc4f4, 0x433c, {0xa8, 0x36, 0x1a, 0x52, 0xa5, 0x7e, 0x08, 0x92}},
	.Value           = {0xc7935180, 0x6fb3, 0x4201, {0xb1, 0x74, 0x7d, 0xf7, 0x3a, 0xdb, 0xf6, 0x4a}},
	.Range_Value     = {0x36dc7aef, 0x33e6, 0x4691, {0xaf, 0xe1, 0x2b, 0xe7, 0x27, 0x4b, 0x3d, 0x33}},
	.Selection       = {0xfb8b03af, 0x3bdf, 0x48d4, {0xbd, 0x36, 0x1a, 0x65, 0x79, 0x3b, 0xe1, 0x68}},
	.Selection_Item  = {0x2acad808, 0xb2d4, 0x452d, {0xa4, 0x07, 0x91, 0xff, 0x1a, 0xd1, 0x67, 0xb2}},
	.Expand_Collapse = {0xd847d3a5, 0xcab0, 0x4a98, {0x8c, 0x32, 0xec, 0xb4, 0x5c, 0x59, 0xad, 0x24}},
	.Scroll_Item     = {0x2360c714, 0x4bf1, 0x4b26, {0xba, 0x65, 0x9b, 0x21, 0x31, 0x61, 0x27, 0xeb}},
	.Window          = {0x987df77b, 0xdb06, 0x4d77, {0x8f, 0x8a, 0x86, 0xa9, 0xc3, 0xbb, 0x90, 0xb9}},
	.Text            = {0x3589c92c, 0x63f3, 0x4367, {0x99, 0xbb, 0xad, 0xa6, 0x53, 0xb7, 0x7c, 0xf2}},
	.Range           = {0x5347ad7b, 0xc355, 0x46f8, {0xaf, 0xf5, 0x90, 0x90, 0x33, 0x58, 0x2f, 0x63}},
}
@(private)
IID_IUNKNOWN := win.GUID{0x00000000, 0x0000, 0x0000, {0xc0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46}}
// ITextProvider2: ITextProvider's procedures and two more.
@(private)
IID_TEXT_2 := win.GUID{0x0dc5e6ed, 0x3e16, 0x4bf1, {0x8f, 0x9a, 0xa9, 0x79, 0x87, 0x8b, 0xc1, 0x95}}
// Skald's own: a text range asks another whether it is one of ours, too.
@(private)
IID_OWN_RANGE := win.GUID{0x5f1c7a52, 0x0b7e, 0x4c0e, {0x9d, 0x2b, 0x6a, 0x51, 0xd0, 0x3e, 0x8c, 0x17}}

// Pattern ids.
@(private)
uia_pattern_face :: proc(id: i32) -> (Uia_Face, bool) {
	switch id {
	case 10000:        return .Invoke, true
	case 10001:        return .Selection, true
	case 10002:        return .Value, true
	case 10003:        return .Range_Value, true
	case 10005:        return .Expand_Collapse, true
	case 10009:        return .Window, true
	case 10010:        return .Selection_Item, true
	case 10014, 10024: return .Text, true // TextPattern, TextPattern2
	case 10015:        return .Toggle, true
	case 10017:        return .Scroll_Item, true
	}
	return .Simple, false
}

// Property ids.
@(private)
Uia_Property :: enum i32 {
	Control_Type            = 30003,
	Localized_Control_Type  = 30004,
	Name                    = 30005,
	Has_Keyboard_Focus      = 30008,
	Is_Keyboard_Focusable   = 30009,
	Is_Enabled              = 30010,
	Automation_Id           = 30011,
	Help_Text               = 30013,
	Is_Control_Element      = 30016,
	Is_Content_Element      = 30017,
	Labeled_By              = 30018,
	Is_Password             = 30019,
	Is_Offscreen            = 30022,
	Orientation             = 30023,
	Framework_Id            = 30024,
	Is_Required_For_Form    = 30025,
	Item_Status             = 30026,
	Value_Value             = 30045,
	Range_Value_Value       = 30047,
	Expand_Collapse_State   = 30070,
	Selection_Item_Selected = 30079,
	Toggle_State            = 30086,
	Is_Data_Valid_For_Form  = 30103,
	Live_Setting            = 30135,
	Position_In_Set         = 30152,
	Size_Of_Set             = 30153,
	Level                   = 30154,
	Landmark_Type           = 30157,
	Localized_Landmark_Type = 30158,
	Heading_Level           = 30173,
	Is_Dialog               = 30174,
}

// What a role is to UI Automation. `control` and `landmark` are ids less
// their first (50000 and 80000); a landmark of 0 is a custom one, named by
// `localized`, where `region` says that the role is one.
@(private)
Uia_Role :: struct {
	control:   i32,
	localized: string, // where the control type's own name does not say it
	landmark:  i32,
	region:    bool,
}

@(private)
UIA_ROLES := [Role]Uia_Role {
	.None          = {control = 26},
	.Window        = {control = 32},
	.Group         = {control = 26},
	.Label         = {control = 20}, // text
	.Button        = {control = 0},
	.Text_Field    = {control = 4},  // edit
	.Text_Area     = {control = 4},
	.Check_Box     = {control = 2},
	.Switch        = {control = 0, localized = "toggle switch"}, // a button that toggles, as WinUI's
	.Radio_Group   = {control = 26, localized = "radio group"},
	.Radio_Button  = {control = 13},
	.Combo_Box     = {control = 3},
	.Option        = {control = 7},  // list item
	.Tab_List      = {control = 18},
	.Tab           = {control = 19},
	.Tab_Panel     = {control = 33, localized = "tab panel"}, // pane
	.Dialog        = {control = 32, localized = "dialog"},
	.List          = {control = 8},
	.List_Item     = {control = 7},
	.Image         = {control = 6},
	.Slider        = {control = 15},
	.Tooltip       = {control = 22},
	.Link          = {control = 5},
	.List_Box      = {control = 8},
	.Menu          = {control = 9},
	.Menu_Item     = {control = 11},
	.Separator     = {control = 38},
	.Password_Text = {control = 4},
	.Heading       = {control = 20, localized = "heading"},
	.Navigation    = {control = 26, localized = "navigation", region = true, landmark = 3},
	.Main          = {control = 26, localized = "main", region = true, landmark = 2},
	.Banner        = {control = 26, localized = "banner", region = true},
	.Content_Info  = {control = 26, localized = "content information", region = true},
	.Complementary = {control = 26, localized = "complementary", region = true},
	.Region        = {control = 26, localized = "region", region = true},
	.Search        = {control = 26, localized = "search", region = true, landmark = 4},
	.Form          = {control = 26, localized = "form", region = true, landmark = 1},
	.Alert         = {control = 26, localized = "alert"},
	.Status        = {control = 17}, // status bar
	.Progress_Bar  = {control = 12},
	.Tree          = {control = 23},
	.Tree_Item     = {control = 24},
	.Table         = {control = 36},
	.Table_Row     = {control = 29, localized = "row"}, // data item
	.Cell          = {control = 29, localized = "cell"},
	.Column_Header = {control = 35, localized = "column header"},
	.Toolbar       = {control = 21},
	.Spin_Button   = {control = 16},
	.Block_Quote   = {control = 26, localized = "block quote"},
	.Splitter      = {control = 38, localized = "splitter"}, // a separator with a value
}

// What clients are told of a node that changed: a property's new value, or
// an event.
@(private)
Uia_News :: enum u8 {
	Role,
	Name,
	Help,
	Enabled,
	Offscreen,
	Valid,
	Heading,
	Live_Setting,
	Value,
	Range,
	Toggled,
	Expanded,
	Picked,
	Children, // the structure changed under it
	Text,     // events from here on (UIA_EVENTS)
	Caret,    // ...or its selection
	Selected,
	Live,     // a live region has something new to say
	Tooltip,
	Menu,
	Dialog,
}

@(private)
UIA_NEWS_PROPERTIES := #partial [Uia_News]Uia_Property {
	.Role         = .Control_Type,
	.Name         = .Name,
	.Help         = .Help_Text,
	.Enabled      = .Is_Enabled,
	.Offscreen    = .Is_Offscreen,
	.Valid        = .Is_Data_Valid_For_Form,
	.Heading      = .Heading_Level,
	.Live_Setting = .Live_Setting,
	.Value        = .Value_Value,
	.Range        = .Range_Value_Value,
	.Toggled      = .Toggle_State,
	.Expanded     = .Expand_Collapse_State,
	.Picked       = .Selection_Item_Selected,
}

@(private)
UIA_EVENTS := #partial [Uia_News]i32 {
	.Text     = 20015, // Text_TextChanged
	.Caret    = 20014, // Text_TextSelectionChanged
	.Selected = 20012, // SelectionItem_ElementSelected
	.Live     = 20024, // LiveRegionChanged
	.Tooltip  = 20000, // ToolTipOpened
	.Menu     = 20003, // MenuOpened
	.Dialog   = 20016, // Window_WindowOpened
}
@(private)
UIA_EVENT_FOCUS :: 20005

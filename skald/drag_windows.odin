#+build windows
package skald

import "base:intrinsics"
import win "core:sys/windows"
import SDL "vendor:sdl3"

// Dragging out of a window on Windows, by OLE. The shell has the objects it
// takes: a data object that keeps what it is given, a drop source, and what
// shows a picture under the pointer. The drag is a loop of OLE's own that
// returns when it is over: the window draws nothing new meanwhile.

@(private)
Drag_Window :: struct {
	over, dropped: bool, // to be told by window_drag_poll
}

@(private = "file")
Unknown :: struct {
	query_interface: proc "system" (this: rawptr, iid: ^win.GUID, out: ^rawptr) -> win.HRESULT,
	add_ref:         proc "system" (this: rawptr) -> win.ULONG,
	release:         proc "system" (this: rawptr) -> win.ULONG,
}

@(private = "file")
Format :: struct {
	format: win.WORD, // a clipboard format
	device: rawptr,
	aspect: win.DWORD, // 1: the content
	index:  win.LONG, // -1: all of it
	medium: win.DWORD, // 1: global memory
}

@(private = "file")
Medium :: struct {
	kind:   win.DWORD,
	memory: win.HGLOBAL,
	owner:  rawptr,
}

@(private = "file")
Data_Object :: struct {
	using procs: ^struct {
		using unknown: Unknown,
		get_data, get_data_here, query_get_data, get_canonical: rawptr,
		set_data:      proc "system" (this: rawptr, format: ^Format, medium: ^Medium, takes: win.BOOL) -> win.HRESULT,
		rest:          [4]rawptr,
	},
}

@(private = "file")
Drag_Image :: struct {
	size:   win.SIZE,
	at:     win.POINT, // the pointer in it
	bitmap: win.HBITMAP,
	key:    win.COLORREF,
}

@(private = "file")
Helper :: struct { // IDragSourceHelper
	using procs: ^struct {
		using unknown: Unknown,
		from_bitmap: proc "system" (this: rawptr, image: ^Drag_Image, object: ^Data_Object) -> win.HRESULT,
		from_window: rawptr,
	},
}

foreign import drag_ole "system:Ole32.lib"
foreign import drag_shell "system:Shell32.lib"

@(private = "file", default_calling_convention = "system")
foreign drag_ole {
	OleInitialize :: proc(reserved: rawptr) -> win.HRESULT ---
	OleUninitialize :: proc() ---
}

@(private = "file", default_calling_convention = "system")
foreign drag_shell {
	SHCreateDataObject :: proc(folder: rawptr, count: win.UINT, items: rawptr, inner: rawptr, iid: ^win.GUID, out: ^rawptr) -> win.HRESULT ---
	SHDoDragDrop :: proc(window: win.HWND, object: ^Data_Object, source: rawptr, allowed: win.DWORD, done: ^win.DWORD) -> win.HRESULT ---
}

@(private = "file")
IID_DATA_OBJECT := win.GUID{0x0000010e, 0, 0, {0xC0, 0, 0, 0, 0, 0, 0, 0x46}}
@(private = "file")
CLSID_DRAG_HELPER := win.GUID{0x4657278a, 0x411b, 0x11d2, {0x83, 0x9a, 0x00, 0xc0, 0x4f, 0xd9, 0x18, 0xd0}}
@(private = "file")
IID_SOURCE_HELPER := win.GUID{0xde5bf786, 0x477a, 0x11d2, {0x83, 0x9d, 0x00, 0xc0, 0x4f, 0xd9, 0x18, 0xd0}}

@(private)
window_drag_start :: proc(ui: ^UI, out: ^Drag_Out) -> string {
	d := &ui.window.os.drag
	hwnd := win.HWND(SDL.GetPointerProperty(SDL.GetWindowProperties(ui.window.os.handle), SDL.PROP_WINDOW_WIN32_HWND_POINTER, nil))
	if hwnd == nil do return "the window is not one of Windows'"
	if OleInitialize(nil) < 0 do return "OLE does not start"
	defer OleUninitialize()
	object: ^Data_Object
	if SHCreateDataObject(nil, 0, nil, nil, &IID_DATA_OBJECT, (^rawptr)(&object)) < 0 do return "the shell gives no data object"
	defer object->release()
	if len(out.files) > 0 {
		// DROPFILES: where the names begin, nothing of use, wide names; each
		// ends with a zero, the list with another.
		names := make([dynamic]u16, context.temp_allocator)
		append(&names, 20, 0, 0, 0, 0, 0, 0, 0, 1, 0)
		for f in out.files {
			start := len(names)
			for c in win.utf8_to_utf16(f, context.temp_allocator) do append(&names, '\\' if c == '/' else c)
			if len(names) > start do append(&names, 0)
		}
		append(&names, 0)
		give(object, 15, raw_data(names), len(names) * 2) // CF_HDROP
	}
	if out.text != "" {
		wide := win.utf8_to_utf16(out.text, context.temp_allocator)
		whole := make([]u16, len(wide) + 1, context.temp_allocator) // (ends with a zero)
		copy(whole, wide)
		give(object, 13, raw_data(whole), len(whole) * 2) // CF_UNICODETEXT
	}
	if len(out.png) > 0 do give(object, win.WORD(win.RegisterClipboardFormatW(win.L("PNG"))), raw_data(out.png), len(out.png))
	show_picture(ui, object)
	copied: win.DWORD
	result := SHDoDragDrop(hwnd, object, nil, 1, &copied) // DROPEFFECT_COPY; nil: the shell's drop source
	// SDL never hears of the release: OLE had the mouse.
	win.PostMessageW(hwnd, win.WM_LBUTTONUP, 0, 0)
	if result < 0 do return "the drag could not begin"
	d.over, d.dropped = true, u32(result) == 0x00040100 && copied != 0 // DRAGDROP_S_DROP
	return ""
}

@(private = "file")
give :: proc(object: ^Data_Object, format: win.WORD, data: rawptr, size: int) {
	memory := win.HGLOBAL(win.GlobalAlloc(win.GMEM_MOVEABLE, win.SIZE_T(size)))
	if memory == nil do return
	intrinsics.mem_copy_non_overlapping(win.GlobalLock(memory), data, size)
	win.GlobalUnlock(memory)
	f := Format{format = format, aspect = 1, index = -1, medium = 1}
	m := Medium{kind = 1, memory = memory}
	if object->set_data(&f, &m, true) < 0 do win.GlobalFree(memory)
}

// The picture under the pointer; a drag goes without one where that fails.
@(private = "file")
show_picture :: proc(ui: ^UI, object: ^Data_Object) {
	pic, at := drag_picture(ui, ui.window.scale)
	if pic.w == 0 do return
	helper: ^Helper
	if win.CoCreateInstance(&CLSID_DRAG_HELPER, nil, 1, &IID_SOURCE_HELPER, (^rawptr)(&helper)) < 0 do return
	defer helper->release()
	info: win.BITMAPINFO
	info.bmiHeader = {biSize = size_of(win.BITMAPINFOHEADER), biWidth = win.LONG(pic.w), biHeight = -win.LONG(pic.h), biPlanes = 1, biBitCount = 32}
	bits: [^][4]u8
	bitmap := win.CreateDIBSection(nil, &info, 0, (^rawptr)(&bits), nil, 0)
	if bitmap == nil do return
	for p, k in pic.pixels do bits[k] = {p[2], p[1], p[0], p[3]}
	image := Drag_Image{size = {win.LONG(pic.w), win.LONG(pic.h)}, at = {win.LONG(at.x), win.LONG(at.y)}, bitmap = bitmap, key = 0xFFFFFFFF}
	if helper->from_bitmap(&image, object) < 0 do win.DeleteObject(win.HGDIOBJ(bitmap)) // (else it is the helper's)
}

@(private)
window_drag_poll :: proc(ui: ^UI) {
	d := &ui.window.os.drag
	if !d.over do return
	d.over = false
	drag_out_ended(ui, d.dropped)
}

@(private)
window_drag_watch :: proc(ui: ^UI) {}

@(private)
window_drag_close :: proc(ui: ^UI) {}

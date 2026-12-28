#+build windows
package gler

import "core:strings"
import win "core:sys/windows"

// What Windows' clipboard holds in the format of this name, up to its first zero byte;
// temp-allocated, "" when there is none.
@(private)
window_clipboard_bytes :: proc(format: string) -> string {
	kind := win.RegisterClipboardFormatW(win.utf8_to_wstring(format, context.temp_allocator))
	if kind == 0 do return ""
	for tries := 0; !win.OpenClipboard(nil); tries += 1 { // another program may be at it
		if tries == 5 do return ""
		win.Sleep(2)
	}
	defer win.CloseClipboard()
	memory := win.HGLOBAL(win.GetClipboardData(kind))
	if memory == nil do return ""
	data := ([^]byte)(win.GlobalLock(memory))
	if data == nil do return ""
	defer win.GlobalUnlock(memory)
	text := string(data[:win.GlobalSize(memory)])
	if end := strings.index_byte(text, 0); end >= 0 do text = text[:end]
	return strings.clone(text, context.temp_allocator)
}

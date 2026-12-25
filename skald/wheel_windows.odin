package skald

import win32 "core:sys/windows"
import SDL "vendor:sdl3"

@(private = "file")
wheel_ctrl: bool // the last wheel message had Ctrl held (messages come on the main thread)

@(private)
window_watch_wheel :: proc() {
	SDL.SetWindowsMessageHook(proc "c" (userdata: rawptr, msg: ^win32.MSG) -> bool {
		if msg.message == win32.WM_MOUSEWHEEL do wheel_ctrl = win32.LOWORD(msg.wParam) & win32.MK_CONTROL != 0
		return true
	}, nil)
}

@(private)
window_wheel_ctrl :: proc() -> bool {
	return wheel_ctrl
}

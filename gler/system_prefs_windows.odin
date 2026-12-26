package gler

import win "core:sys/windows"

// What the user set for every app besides the theme: Settings, Accessibility
// (Visual effects, Contrast themes), and how far a notch of the wheel goes.

@(private)
system_prefs :: proc(ui: ^UI, p: ^Media_Prefs) {
	GET_CLIENT_AREA_ANIMATION, GET_HIGH_CONTRAST, HIGH_CONTRAST_ON :: 0x1042, 0x0042, 1
	moves := win.BOOL(true)
	win.SystemParametersInfoW(GET_CLIENT_AREA_ANIMATION, 0, &moves, 0)
	p.reduced_motion = !moves
	High_Contrast :: struct {
		size, flags: win.UINT,
		scheme:      win.LPWSTR,
	}
	high := High_Contrast{size = size_of(High_Contrast)}
	win.SystemParametersInfoW(GET_HIGH_CONTRAST, high.size, &high, 0)
	p.contrast = .More if high.flags & HIGH_CONTRAST_ON != 0 else .No_Preference
}

@(private)
window_wheel_lines :: proc() -> f32 {
	GET_WHEEL_SCROLL_LINES :: 0x0068
	A_PAGE :: 24 // lines, for who set "one screen at a time"
	lines: win.UINT = 3
	win.SystemParametersInfoW(GET_WHEEL_SCROLL_LINES, 0, &lines, 0)
	return f32(lines) if lines != max(win.UINT) else A_PAGE
}

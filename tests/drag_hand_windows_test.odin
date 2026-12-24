#+build windows
package skald_tests

import win "core:sys/windows"

@(private)
hand :: proc(what: Hand, at: [2]f32) {
	win.SetCursorPos(win.INT(at.x), win.INT(at.y))
	// (Moved by input too: a drag looks again when the mouse says something.)
	flags := [Hand]win.DWORD{.Move = 1, .Drag = 1, .Down = 2, .Up = 4}
	e := win.INPUT{type = .MOUSE}
	e.mi.dwFlags = flags[what]
	win.SendInput(1, ([^]win.INPUT)(&e), size_of(e))
}

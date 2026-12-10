package skald

import "base:runtime"
import SDL "vendor:sdl3"

// The window's title bar, drawn by Skald like the rest of the UI (as Tern
// does): the window is borderless and the bar is ordinary nodes at the top of
// the tree, styled by CSS and visible to agents. SDL's hit test hands drags on
// the bar and on the window edges to the compositor, so moving and resizing
// stay native. Only windows get one; headless and command runs have no bar.

Titlebar :: enum u8 {
	Skald,  // borderless window with Skald's bar (default)
	System, // the platform's decorations (on Wayland without server-side decorations: libdecor's)
	None,   // borderless, no bar (tiling window managers); edges still resize
}

// Actions of the bar's buttons: handled by Skald, never reach the app.
@(private)
Window_Button :: enum u8 {
	Minimize,
	Maximize,
	Close,
}

RESIZE_EDGE :: 6 // px at the window's edges that resize it (borderless windows)

@(private)
titlebar_build :: proc(ui: ^UI) {
	title := ui.config.title if ui.config.title != "" else "Skald"
	ui.titlebar = build(ui, ui.root, row(id = "titlebar", children = {
		text(title, id = "window-title"),
		button("\u2212", Window_Button.Minimize, id = "window-minimize"),
		button("\u25a1", Window_Button.Maximize, id = "window-maximize"),
		button("\u00d7", Window_Button.Close, id = "window-close"),
	}))
}

// Node `i` is the bar or inside it.
@(private)
in_titlebar :: proc(ui: ^UI, i: u32) -> bool {
	if ui.titlebar == 0 do return false
	for n := i; n != 0; n = ui.nodes[n].parent do if n == ui.titlebar do return true
	return false
}

@(private)
window_button :: proc(ui: ^UI, b: Window_Button) {
	switch b {
	case .Close:
		ui.quit = true
	case .Minimize:
		if window_is_open(ui) do SDL.MinimizeWindow(ui.window.handle)
	case .Maximize:
		if !window_is_open(ui) do return
		if .MAXIMIZED in SDL.GetWindowFlags(ui.window.handle) {
			SDL.RestoreWindow(ui.window.handle)
		} else {
			SDL.MaximizeWindow(ui.window.handle)
		}
	}
}

// SDL asks, for a point in the window, whether the platform should treat it as
// a window edge (resize) or the bar (move). Runs on the main thread while SDL
// handles events.
@(private)
window_hit_test :: proc "c" (win: ^SDL.Window, area: ^SDL.Point, data: rawptr) -> SDL.HitTestResult {
	context = runtime.default_context()
	ui := (^UI)(data)
	p := [2]f32{f32(area.x), f32(area.y)}
	if SDL.GetWindowFlags(win) & {.MAXIMIZED, .FULLSCREEN} == {} {
		e := f32(RESIZE_EDGE)
		left, right := p.x < e, p.x >= ui.size.x - e
		top, bottom := p.y < e, p.y >= ui.size.y - e
		switch {
		case top && left:     return .RESIZE_TOPLEFT
		case top && right:    return .RESIZE_TOPRIGHT
		case bottom && left:  return .RESIZE_BOTTOMLEFT
		case bottom && right: return .RESIZE_BOTTOMRIGHT
		case top:             return .RESIZE_TOP
		case bottom:          return .RESIZE_BOTTOM
		case left:            return .RESIZE_LEFT
		case right:           return .RESIZE_RIGHT
		}
	}
	// The bar moves the window, except where its buttons are.
	if hit := hit_test(ui, p); hit != 0 && in_titlebar(ui, hit) && ui.nodes[hit].kind != .Button do return .DRAGGABLE
	return .NORMAL
}

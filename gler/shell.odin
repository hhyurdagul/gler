package gler

// Windows that are parts of the desktop rather than of an app: bars, docks,
// notifications, launchers, and the popups they open (`Config.shell`). They
// are UIs like any window. Only Wayland compositors with the layer shell
// protocol have them (niri, Sway, Hyprland, KDE's; not GNOME's): elsewhere
// `create` and `open_window` say so. An app without a window (tests,
// `run FILE`, `--headless`) takes no notice of it.
//
//	ui := gler.create({
//		size        = {0, 34}, // as wide as the screen
//		shell       = gler.Layer_Surface{edges = {.Top, .Left, .Right}, space = .Reserve},
//		transparent = true,
//	})
Shell_Surface :: union {
	Layer_Surface,
	Popup_Surface,
}

// A surface on a layer of the screen, held to its edges. `Config.size` is its
// size; 0 on an axis both of whose edges it is held to is all there is.
Layer_Surface :: struct {
	layer:     Shell_Layer,
	edges:     bit_set[Screen_Edge; u32], // an axis with neither is centered
	margin:    [4]f32,         // px it keeps from those edges: top, right, bottom, left
	space:     Shell_Space,
	keyboard:  Shell_Keyboard,
	namespace: string,         // what the compositor's rules call it; "" = "gler"
}

// From the front: over fullscreen windows, over windows, under them, the wallpaper's.
Shell_Layer :: enum u8 {
	Top,
	Overlay,
	Bottom,
	Background,
}

Screen_Edge :: enum u8 { // (the protocol's bits)
	Top,
	Bottom,
	Left,
	Right,
}

// How a layer surface shares the screen's edges.
Shell_Space :: enum u8 {
	Avoid,   // it stays clear of what others reserved
	Reserve, // it reserves its height (at the top or bottom) or width: windows stay clear of it
	Ignore,  // it reaches under and over what others reserved
}

Shell_Keyboard :: enum u8 { // (the protocol's numbers)
	None,      // never has the keyboard
	Exclusive, // has it as long as it shows
	On_Demand, // gets it as windows do, by a click
}

// A popup beside a part of the window that opens it (`open_window`), which it
// may reach out of. It closes with that window. The compositor may take it off
// the screen, as it does for a press elsewhere with `grab`: it then gets a
// Close_Request, which cannot be refused.
Popup_Surface :: struct {
	anchor: Rect,       // the part, in the opener's px: a button's `rect`
	side:   Popup_Side, // the other one where the screen has no room
	align:  Popup_Align,
	gap:    f32,        // px between them
	grab:   bool,       // it has the keyboard, and closes at a press outside the app. Only for one opened by a mouse press
}

Popup_Side :: enum u8 {
	Below,
	Above,
	Left,
	Right,
}

// Along the side: centered on the anchor, or from its left (or top) or right
// (or bottom) edge on.
Popup_Align :: enum u8 {
	Center,
	Start,
	End,
}

// What an empty frame of the window is: white, as a page, or nothing.
@(private)
frame_clear :: proc(ui: ^UI) -> [4]u8 {
	return {} if ui.config.transparent else {255, 255, 255, 255}
}

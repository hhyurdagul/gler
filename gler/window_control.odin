package gler

import "core:fmt"
import "core:math"

// What an app does with its window besides drawing in it: fullscreen,
// maximized, minimized, hidden, its icon, and where it was last time. The
// system has the last word: it may refuse, or do it a moment later, and the
// user may do the same without the app; `is_window_fullscreen` and the rest say how
// the window is. Without a window (`run FILE`, tests) each takes effect at once.

// Where a window is and how, to open it there again: save it (its fields are
// plain numbers) as the app ends and give it to `Config.placement` next time.
Placement :: struct {
	size:       [2]f32, // logical px, as it is neither maximized nor fullscreen; {0, 0} for none
	position:   [2]int, // the top left corner on the screen, in the system's coordinates...
	positioned: bool,   // ...where the system tells (not on Wayland)
	maximized:  bool,
	fullscreen: bool,
}

// The window's placement now. `Config.placement` with it opens the next one
// the same way (on a screen that is no longer there, it takes the system's
// place instead). In a browser there is only its size.
window_placement :: proc(ui: ^UI) -> Placement {
	size, position, positioned := ui.size, [2]int{}, false
	if is_window_open(ui) do size, position, positioned = window_normal(ui)
	else if n := ui.window.normal_size; n != {} && (ui.window.maximized || ui.window.fullscreen) do size = n
	return {
		size = {math.round(size.x), math.round(size.y)},
		position = position,
		positioned = positioned,
		maximized = ui.window.maximized,
		fullscreen = ui.window.fullscreen,
	}
}

// Fills the screen with the window, or takes it back. Gler's title bar goes
// while it does (`@media (display-mode: fullscreen)` holds). A browser allows
// it only as an answer to the user (a click, a key).
set_window_fullscreen :: proc(ui: ^UI, on := true) {
	// (A window is asked also when it is so already: the system may not have
	// answered the last call yet.)
	if is_window_open(ui) do window_set_fullscreen(ui, on)
	else do window_state_changed(ui, on, ui.window.maximized)
}

// As the system last told: a window is asked, and answers a moment later.
is_window_fullscreen :: proc(ui: ^UI) -> bool {
	return ui.window.fullscreen
}

// Maximizes the window, or takes it back to its size before. Not one of a
// fixed size (`Config.fixed_size`), nor in a browser.
set_window_maximized :: proc(ui: ^UI, on := true) {
	if ui.config.fixed_size do return
	if is_window_open(ui) do window_set_maximized(ui, on)
	else do window_state_changed(ui, ui.window.fullscreen, on)
}

is_window_maximized :: proc(ui: ^UI) -> bool {
	return ui.window.maximized
}

// Minimizes the window (to the taskbar or dock).
minimize_window :: proc(ui: ^UI) {
	if is_window_open(ui) do window_minimize(ui)
}

// Takes the window off the screen without closing it: its UI lives on, timers
// and posts reach the app. Most desktops take the windows attached to it off
// the screen too. An app whose main window is one of several equal
// ones refuses its Close_Request and hides it, and quits with the last one; an
// app without a visible window has to bring one back, or end, by itself.
hide_window :: proc(ui: ^UI) {
	set_window_hidden(ui, true)
}

// Shows a window that was hidden (`focus_window` does too).
show_window :: proc(ui: ^UI) {
	set_window_hidden(ui, false)
}

is_window_hidden :: proc(ui: ^UI) -> bool {
	return ui.window.hidden
}

// Brings the window to the front and gives it the keyboard's focus, as far as
// the system lets an app do that (some only mark it as asking for attention).
focus_window :: proc(ui: ^UI) {
	set_window_hidden(ui, false)
	if is_window_open(ui) do window_raise(ui)
}

// Gives the window an icon: `image` names one `add_image` registered, or a
// file; it should be square and at least 128 px a side. Windows opened later have the main
// window's until they get their own. Where windows have none of their own
// (macOS, most Wayland desktops), the icon is the one installed with the app
// (`Config.app_id`); in a browser it is the page's. Returns why it could not,
// "" when it was set.
@(require_results)
set_window_icon :: proc(ui: ^UI, image: string) -> string {
	p := lookup_image(ui, image)
	if p.w == 0 || p.drawn != nil do return fmt.tprintf("no image %q", image)
	ui.window.icon = p
	if is_window_open(ui) do window_set_icon(ui, p)
	return ""
}

@(private)
set_window_hidden :: proc(ui: ^UI, hidden: bool) {
	if ui.window.hidden == hidden do return
	ui.window.hidden = hidden
	window_exposed(ui)
	if is_window_open(ui) do window_set_hidden(ui, hidden)
}

// How the window is now, as the platform saw it change.
@(private)
window_state_changed :: proc(ui: ^UI, fullscreen, maximized: bool) {
	w := &ui.window
	if w.fullscreen == fullscreen && w.maximized == maximized do return
	if !w.fullscreen && !w.maximized do w.normal_size = ui.size
	w.fullscreen, w.maximized = fullscreen, maximized
	media_sync(ui)
}

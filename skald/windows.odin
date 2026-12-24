package skald

import "core:fmt"

// An app's windows. Each one is a `UI` of its own: its tree, stylesheets,
// fonts, images, focus, dialogs and timers, all used with the procedures a
// single window is. `create` makes the first, the main window; `open_window`
// the others. The app's loop runs them all: a batch of events comes from one
// window, whose `ui` the handler gets (`loop`), and they share one clock, one
// clipboard and, on the desktop, one GPU device.

// Opens another window of the app. `ui` is the window that asks for it (any
// of the app's); the new one is empty: give it its stylesheets and fonts, and
// `mount` what it shows. Its events come to the app's handler with its `ui`.
//
// When the user closes it, its Close_Request event arrives; if the app does
// not refuse it, the window goes once that batch was handled, and `win` with
// it: rather than keep a pointer that may be gone, ask `find_window`. An
// `attached` one closes with the window that opened it, and all of them with
// the main one, which ends the app: each gets a Close_Request first (`source`
// .Opener, .Quit), and one that is refused keeps them all open.
//
// Stylesheets, fonts and images are a window's own: add what it uses to each,
// as to the first.
//
// `config` is as for `create`, but for what belongs to the app, which is as
// the main window has it whatever `config` says: `headless`, `no_window`,
// `control`, `no_control`, `commands`, `out_dir`, `quiet`, `gpu`, `titlebar`,
// `no_system_fonts`, `ignore_args`, `a11y_bus`, `app_id`. An app without a window (tests,
// `run FILE`, `--headless`) gets another without one, driven the same way.
//
// `err` says why there is none (`win` is nil then): the name is taken, the
// system refused, or the app runs in a browser, whose page is one window (a
// dialog can take its place).
//
//	if shown, open := sk.find_window(ui, "settings"); open {
//		sk.focus_window(shown)
//	} else if win, err := sk.open_window(ui, {name = "settings", title = "Settings", size = {480, 360}, attached = true}); err == "" {
//		sk.add_stylesheet(win, "app.css", APP_CSS)
//		sk.mount(win, settings_view(app))
//	}
@(require_results)
open_window :: proc(ui: ^UI, config: Config) -> (win: ^UI, err: string) {
	when WINDOW_LOOP_HOSTED {
		return nil, "a browser page has one window"
	} else {
		if ui.main.quit || window_going(ui) do return nil, "the app is closing"
		if len(ui.main.windows) == MAX_WINDOWS do return nil, fmt.tprintf("%d windows are open", MAX_WINDOWS)
		if config.name != "" {
			if !window_name_ok(config.name) do return nil, fmt.tprintf("a window's name is one word, not %q", config.name)
			if _, taken := find_window(ui, config.name); taken do return nil, fmt.tprintf("a window named %q is open", config.name)
		}
		win, err, _ = create_ui(config, ui.main.allocator, ui)
		return
	}
}

// Closes `win` without asking the app (no Close_Request), once the events
// being handled are: until then it can still be used. Closing the main window
// ends the app (`request_quit`).
close_window :: proc(win: ^UI) {
	win.quit = true
}

// Whether further window `w` closes at the next `wait`: closed itself, or
// attached to one that is.
@(private)
window_going :: proc(w: ^UI) -> bool {
	for o := w; o != nil && o != o.main; o = o.opener {
		if o.quit do return true
		if !o.config.attached do break
	}
	return false
}

// The open window named `name` (`Config.name`; "main" is the app's first
// unless it was given another).
find_window :: proc(ui: ^UI, name: string) -> (win: ^UI, found: bool) {
	for w in ui.main.windows do if w.config.name == name && !window_going(w) do return w, true
	return nil, false
}

// The most windows an app has open at a time. The list of them has room for
// as many from the start, so it never moves (`windows`).
MAX_WINDOWS :: 256

// The app's windows, the main one first, then in the order they opened.
// Valid until the next `wait`: one that a handler opens meanwhile is not in
// it yet, and one that closes stays (its UI lives until then).
windows :: proc(ui: ^UI) -> []^UI {
	return ui.main.windows[:]
}

// The app's first window, which `create` made; its UI lives as long as the
// app does.
main_window :: proc(ui: ^UI) -> ^UI {
	return ui.main
}

// The window's name (`Config.name`).
window_name :: proc(ui: ^UI) -> string {
	return ui.config.name
}

// The window that opened this one with `open_window`: false for the main one,
// and once that window is gone.
window_opener :: proc(ui: ^UI) -> (win: ^UI, ok: bool) {
	return ui.opener, ui.opener != nil
}

// `Config.data`, the app's own for this window: the document it shows, say.
window_data :: proc(ui: ^UI) -> rawptr {
	return ui.config.data
}

// Physical pixels per logical px of the screen the window is on (1 without a
// window): how much larger to make a canvas for it to be sharp.
window_scale :: proc(ui: ^UI) -> f32 {
	return ui.window.scale if ui.window.scale > 0 else 1
}

// `@name` in a command is one word.
@(private)
window_name_ok :: proc(name: string) -> bool {
	for r in name do if r <= ' ' || r == '"' || r == '\'' || r == '@' do return false
	return name != ""
}

// What a further window takes from the app's main one, `m`, in `config`.
@(private)
window_config :: proc(config: ^Config, m: ^UI) {
	config.quiet = m.config.quiet
	config.gpu = m.config.gpu
	config.titlebar = m.config.titlebar
	config.no_system_fonts = m.config.no_system_fonts
	config.a11y_bus = m.config.a11y_bus
	config.app_id = "" // (the app's: the main window set it)
	config.out_dir = m.config.out_dir
	config.headless, config.control, config.commands = false, "", ""
	config.no_control, config.ignore_args = true, true
	config.no_window = !is_window_open(m)
	if config.no_window && !m.config.no_window do config.placement = {} // (as create_ui has it for the main one)
	m.windows_made += 1
	if config.name == "" {
		config.name = fmt.tprintf("w%d", m.windows_made)
		for {
			if _, taken := find_window(m, config.name); !taken do break
			config.name = fmt.tprintf("%s_", config.name)
		}
	}
}

// Before `ui` is freed: the windows that go with it do first (all of them
// with the main one), and nothing of the others names it any more.
@(private)
windows_drop :: proc(ui: ^UI) {
	m := ui.main
	for k := len(m.windows) - 1; k > 0; k = min(k, len(m.windows)) - 1 {
		w := m.windows[k]
		if w == ui do continue
		if ui == m || (w.opener == ui && w.config.attached) {
			// (A command that waits in a window that goes with its opener is
			// answered, as one in the opener was: windows_reap.)
			when SKALD_TOOLING do if ui != m do finish_closed(w)
			free_ui(w)
		}
	}
	for w in m.windows {
		if w.opener == ui do w.opener = nil
		if w.closing == ui do w.closing = nil
	}
	for w, k in m.windows do if w == ui {
		ordered_remove(&m.windows, k)
		break
	}
	if ui == m do return
	when SKALD_TOOLING {
		if r := m.recording; r != nil && r.ui == ui do record_switch(m)
		waits_drop(ui)
	}
}

// Frees the windows that closed (close_window, a Close_Request the app did not
// refuse) since the last turn. Not the main one: the app ends with it.
@(private)
windows_reap :: proc(ui: ^UI) {
	for k := len(ui.windows) - 1; k > 0; k = min(k, len(ui.windows)) - 1 {
		w := ui.windows[k]
		if !w.quit do continue
		when SKALD_TOOLING do finish_closed(w)
		free_ui(w)
	}
}

// Whether a window has events the app has not been handed.
@(private)
any_events :: proc(ui: ^UI) -> bool {
	for w in ui.main.windows do if len(w.events) > 0 do return true
	return false
}

// Whether a window's command waits for the app (command_reply.odin): the next
// one does not run yet.
@(private)
any_pending :: proc(ui: ^UI) -> bool {
	for w in ui.main.windows do if len(w.pending) > 0 do return true
	return false
}

package skald

import "core:fmt"
import "core:strings"

// The app's event handler, as `loop` stores it.
@(private)
App_Handler :: proc(ui: ^UI, app: rawptr, events: []Event)

// Runs the app on every platform: calls `handle` with the events of each
// wake-up until the app quits, then destroys `ui`. `app` is copied into
// memory the UI owns, so it outlives `main`: in a browser `main` returns at
// once and the page calls back every frame (web.odin). The temp allocator is
// freed after each call.
//
//	sk.loop(ui, App{count = sk.find(ui, "count")}, proc(ui: ^sk.UI, app: ^App, events: []sk.Event) {
//		for ev in events { ... }
//	})
loop :: proc(ui: ^UI, app: $T, handle: proc(ui: ^UI, app: ^T, events: []Event)) {
	ui.app = new_clone(app, ui.allocator)
	ui.app_size = size_of(T)
	ui.app_handle = transmute(App_Handler)handle
	when ODIN_OS == .JS {
		web_start(ui)
	} else {
		for wait(ui) {
			ui.app_handle(ui, ui.app, poll(ui))
			free_all(context.temp_allocator)
		}
		destroy(ui)
	}
}

// `for sk.wait(ui)` drives a desktop app directly (tests, tools); `loop`
// works in the browser too.
//
// Brings the UI up to date, draws the window, runs commands (from a commands
// file or pipe, or the control socket), and blocks until there are events for
// the app or the app should exit. Returns false to exit: after `quit`,
// `request_quit`, closing the window, the end of the commands, or when nothing
// could ever happen (no window and no commands).
//
//	for sk.wait(ui) {
//		defer free_all(context.temp_allocator)
//		for ev in sk.poll(ui) { ... }
//	}
wait :: proc(ui: ^UI) -> bool {
	when ODIN_OS == .JS do panic("skald: sk.wait blocks, which a browser cannot do; use sk.loop")
	clear(&ui.events)
	for {
		reload_poll(ui)
		update(ui)
		a11y_backend_sync(ui)
		// Update can make events (a list's Fill): the app handles them before
		// any command reply goes out, so replies show what it did.
		if len(ui.events) > 0 do return true
		finish_pending(ui)
		if ui.quit do return false
		if run_step(ui) do return true
		if ui.quit do return false
		if control_process(ui) do return true
		if ui.quit do return false
		if a11y_backend_poll(ui) do return true
		if ui.quit do return false
		if len(ui.pending) > 0 || run_ready(ui) do continue // replies to send, lines to run
		if window_is_open(ui) {
			window_present(ui)
			if window_wait(ui) do return true
			continue
		}
		if ui.control.active {
			control_io(ui, int(next_tick_ms(ui)))
			continue
		}
		if !ui.config.quiet {
			program := "app"
			if args := sys_args(); len(args) > 0 do program = args[0][strings.last_index_byte(args[0], '/') + 1:]
			fmt.eprintfln("skald: nothing to do: no window, no control socket and no commands (try `%s --headless` or `%s run FILE`)", program, program)
		}
		return false
	}
}

// Real-time ms until the next timed check (a stylesheet reload, an animation
// frame, a tooltip, a timer), -1 for none.
@(private)
next_tick_ms :: proc(ui: ^UI) -> i64 {
	next := reload_next_ms(ui)
	if a := anim_next_ms(ui); a >= 0 && (next < 0 || a < next) do next = a
	if t := tooltip_next_ms(ui); t >= 0 && (next < 0 || t < next) do next = t
	if t := timer_next_ms(ui); t >= 0 && (next < 0 || t < next) do next = t
	return next
}

// Events produced since the last `wait`.
poll :: proc(ui: ^UI) -> []Event {
	return ui.events[:]
}

// Makes the next `wait` return false.
request_quit :: proc(ui: ^UI) {
	ui.quit = true
}

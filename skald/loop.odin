package skald

import "core:fmt"
import "core:os"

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
	clear(&ui.events)
	for {
		reload_poll(ui)
		update(ui)
		finish_pending(ui)
		if ui.quit do return false
		if run_step(ui) do return true
		if ui.quit do return false
		if control_process(ui) do return true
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
			program := os.stem(os.args[0]) if len(os.args) > 0 else "app"
			fmt.eprintfln("skald: nothing to do: no window, no control socket and no commands (try `%s --headless` or `%s run FILE`)", program, program)
		}
		return false
	}
}

// Real-time ms until the next timed check (a stylesheet reload, an animation
// frame), -1 for none.
@(private)
next_tick_ms :: proc(ui: ^UI) -> i64 {
	next := reload_next_ms(ui)
	if a := anim_next_ms(ui); a >= 0 && (next < 0 || a < next) do next = a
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

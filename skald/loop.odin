package skald

import "core:fmt"
import "core:os"

// Brings the UI up to date, runs control commands (from the control endpoint
// and the script), and blocks until there are events for the app or the app
// should exit. Returns false to exit: after `quit`, `request_quit`, the end
// of a script, or when nothing could ever happen (no window yet, no control
// endpoint, no script).
//
//	for sk.wait(ui) {
//		defer free_all(context.temp_allocator)
//		for ev in sk.poll(ui) { ... }
//	}
wait :: proc(ui: ^UI) -> bool {
	clear(&ui.events)
	for {
		update(ui)
		finish_pending(ui)
		if ui.quit do return false
		if script_step(ui) do return true
		if ui.quit do return false
		if server_process(ui) do return true
		if ui.quit do return false
		if len(ui.pending) > 0 || script_ready(ui) do continue // replies to send, script lines to run
		if !ui.server.active {
			if !ui.config.quiet {
				program := os.stem(os.args[0]) if len(os.args) > 0 else "app"
				fmt.eprintfln("skald: nothing to do: no window yet, no control endpoint, no script (try `%s serve` or `%s ctl help`)", program, program)
			}
			return false
		}
		server_io(ui, -1)
	}
}

// Events produced since the last `wait`.
poll :: proc(ui: ^UI) -> []Event {
	return ui.events[:]
}

// Makes the next `wait` return false.
request_quit :: proc(ui: ^UI) {
	ui.quit = true
}

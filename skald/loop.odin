package skald

import "core:fmt"
import "core:os"

// Brings the UI up to date, runs commands (from socket clients and the
// playbook), and blocks until there are events for the app or the app should
// exit. Returns false to exit: after `stop`, `request_quit`, the end of a
// playbook, or when nothing could ever happen (no window yet, not listening,
// no playbook).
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
		if playbook_step(ui) do return true
		if ui.quit do return false
		if listener_process(ui) do return true
		if ui.quit do return false
		if len(ui.pending) > 0 || playbook_ready(ui) do continue // replies to send, playbook lines to run
		if !ui.listener.active {
			if !ui.config.quiet {
				program := os.stem(os.args[0]) if len(os.args) > 0 else "app"
				fmt.eprintfln("skald: nothing to do: no window yet, not listening, no playbook (try `%s headless` or `%s send help`)", program, program)
			}
			return false
		}
		listener_io(ui, -1)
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

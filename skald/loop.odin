package skald

// Brings the UI up to date, answers agent requests, and blocks until there are
// events for the app or the app should exit. Returns false to exit: after a
// `quit` request or `request_quit`, or when headless without a socket (nothing
// could ever happen).
//
//	for sk.wait(ui) {
//		defer free_all(context.temp_allocator)
//		for ev in sk.poll(ui) { ... }
//	}
wait :: proc(ui: ^UI) -> bool {
	clear(&ui.events)
	for {
		update(ui)
		server_finish_pending(ui)
		if ui.quit do return false
		if server_process(ui) do return true
		if ui.quit do return false
		if len(ui.server.pending) > 0 do continue // input without events: reply now
		if !ui.server.active do return false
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

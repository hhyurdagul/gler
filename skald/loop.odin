package skald

import "base:runtime"
import "core:time"

// The app's event handler, as `loop` stores it.
@(private)
App_Handler :: proc(ui: ^UI, app: rawptr, events: []Event)

// The app's `on_quit`, as `loop` stores it.
@(private)
App_Quit :: proc(ui: ^UI, app: rawptr)

// Runs the app on every platform: calls `handle` with the events of each
// wake-up until the app quits, then destroys `ui`. `app` is copied into
// memory the UI owns, so it outlives `main`: in a browser `main` returns at
// once and the page calls back every frame (web.odin). The temp allocator is
// freed after each call.
//
// `on_quit`, when given, is called once the app is ending (the window was
// closed, the app called `request_quit`, a `quit` command, the end of a
// commands file), before `ui` is destroyed: the nodes are all there to read,
// so it is where an app saves its state and frees what it owns. In a
// browser a page that goes away (`pagehide`: the tab closes, the page
// navigates) calls it too, as the last chance to save; the page may come
// back from the browser's back/forward cache, and the app then goes on
// (and `on_quit` may run again later).
//
//	sk.loop(ui, App{count = sk.find(ui, "count")}, proc(ui: ^sk.UI, app: ^App, events: []sk.Event) {
//		for ev in events { ... }
//	}, proc(ui: ^sk.UI, app: ^App) {
//		save_settings(app)
//	})
loop :: proc(ui: ^UI, app: $T, handle: proc(ui: ^UI, app: ^T, events: []Event), on_quit: proc(ui: ^UI, app: ^T) = nil) {
	ui.app = new_clone(app, ui.allocator)
	ui.app_size = size_of(T)
	ui.app_handle = transmute(App_Handler)handle
	ui.app_quit = transmute(App_Quit)on_quit
	when WINDOW_LOOP_HOSTED {
		window_host_loop(ui)
	} else {
		for wait(ui) {
			ui.app_handle(ui, ui.app, poll(ui))
			free_all(context.temp_allocator)
		}
		app_quit(ui)
		destroy(ui)
	}
}

// Calls the app's `on_quit` (loop), if it has one.
@(private)
app_quit :: proc(ui: ^UI) {
	if ui.app_quit == nil do return
	ui.app_quit(ui, ui.app)
	free_all(context.temp_allocator)
}

// `for sk.wait(ui)` drives a desktop app directly (tests, tools); `loop`
// works in the browser too.
//
// Brings the UI up to date, draws the window, runs commands (from a commands
// file or pipe, or the control socket), and blocks until there are events for
// the app or the app should exit. Returns false to exit: after `quit`,
// `request_quit`, closing the window (which the app may refuse: the
// Close_Request event), the end of the commands, or when nothing could ever
// happen (no window and no commands).
//
// The events it returns true for are the batch `poll` hands the app; the
// batch does not change while the app handles it. Events raised since the
// last batch was made, by the app's own calls meanwhile (a `focus` or
// `open_dialog` makes `update` announce a list's rows or fire a timer) or
// before the loop began, are the next batch, in order. Widgets
// (widget.odin) take their events here: the app gets the ones they left.
//
//	for sk.wait(ui) {
//		defer free_all(context.temp_allocator)
//		for ev in sk.poll(ui) { ... }
//	}
wait :: proc(ui: ^UI) -> (more: bool) {
	when WINDOW_LOOP_HOSTED do panic("skald: sk.wait blocks, which this platform cannot do; use sk.loop")
	close_settle(ui)
	clear_events(ui, &ui.batch) // the app handled it; what is raised since waits in ui.events
	for next_events(ui) do if take_batch(ui) do return true
	when SKALD_TOOLING {
		finish_waiting(ui) // the app ends: no `wait` goes unanswered
		run_ended(ui)
	}
	return false
}

// So many batches in a row that took so long: the loop gets a turn between
// them, whatever is in the next.
@(private)
EARLY_BATCHES_MAX :: 8
@(private)
EARLY_TIME_MAX :: 100 * time.Millisecond

// The turns of `wait` until `ui.events` has something to handle; false when
// the app should exit.
@(private)
next_events :: proc(ui: ^UI) -> bool {
	for {
		// Commands, replies, snapshots and hit tests allocate on the temp
		// allocator, and a turn that ends without events for the app (a
		// served `tree`, a hover, the blinking caret) would never let the
		// caller free them. What a turn keeps lives on `ui.allocator`, in the
		// pending replies' arenas or in the clients' buffers.
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		reload_poll(ui)
		update(ui)
		a11y_backend_sync(ui)
		// Update can make events (a list's Fill, a timer): the app handles
		// them before any command reply goes out, so replies show what it did.
		// A timer repeats by itself, though, and a handler slower than its
		// interval would get timer events from every `wait` and never let
		// the loop run commands, take input, draw or quit. So timer events
		// that come straight after a batch made this way wait for the turn
		// below (a browser runs timers as tasks between input and rendering),
		// and so does what a busy thread posts. A slow handler that makes other
		// events each time as well (a tick that scrolls a list: rows to fill)
		// gets there by EARLY_BATCHES_MAX and EARLY_TIME_MAX.
		// (Events are not handed out once the app asked to quit.)
		if !ui.quit && len(ui.events) > 0 && !(ui.early_batches > 0 && background_events_only(ui.events[:])) && !(ui.early_batches >= EARLY_BATCHES_MAX && time.tick_since(ui.serviced) > EARLY_TIME_MAX) {
			ui.early_batches += 1
			return true
		}
		ui.early_batches = 0
		ui.serviced = time.tick_now()
		when SKALD_TOOLING {
			defer told_drop(ui)
			if finish_pending(ui) do continue // a `key` command's next keys made events
			finish_waiting(ui)
			if ui.quit do return false
			if run_step(ui) do return true
			if ui.quit do return false
			when SKALD_CONTROL {
				if control_process(ui) do return true
				if ui.quit do return false
			}
		} else {
			if ui.quit do return false
		}
		polled := a11y_backend_poll(ui)
		// Every descriptor the window's watcher waits on was served: it
		// waits again.
		watcher_answer(ui)
		if polled do return true
		if ui.quit do return false
		when SKALD_TOOLING {
			if len(ui.pending) > 0 || run_ready(ui) do continue // replies to send, lines to run
			when SKALD_CONTROL {
				if ui.control.backlog {
					// A client sent more commands than one turn runs: the window and
					// the sockets get their turn, then the rest runs.
					control_served(ui)
					if window_is_open(ui) {
						window_present(ui)
						if window_wait(ui, 0) do return true
					} else {
						control_io(ui, 0)
					}
					continue
				}
			}
		}
		if len(ui.events) > 0 {
			// Held-back timer events and posts: input and the frame had their turn
			// (commands above, the window and the socket here).
			when SKALD_TOOLING && SKALD_CONTROL do control_served(ui)
			if window_is_open(ui) {
				window_present(ui)
				_ = window_wait(ui, 0)
			} else {
				when SKALD_TOOLING && SKALD_CONTROL {
					if ui.control.active do control_io(ui, 0)
				}
			}
			return !ui.quit
		}
		when SKALD_TOOLING && SKALD_CONTROL do control_served(ui)
		if window_is_open(ui) {
			window_present(ui)
			if window_wait(ui, window_wait_ms(ui)) do return true
			continue
		}
		when SKALD_TOOLING && SKALD_CONTROL {
			if ui.control.active {
				perf_present(ui) // as a window shows its frame before it waits
				control_io(ui, int(next_tick_ms(ui)))
				continue
			}
		}
		when SKALD_TOOLING {
			if len(ui.waiting) > 0 { // a commands file's `wait`: for a post, a timer or its deadline
				perf_present(ui)
				posts_wait(ui, next_tick_ms(ui))
				continue
			}
		}
		if !ui.config.quiet do nothing_to_do_notice()
		return false
	}
}

@(private)
FILE_DIALOG_POLL_MS :: 100

// Real-time ms until the next timed check (a stylesheet reload, an animation
// frame, a tooltip, a timer, a `wait` command's or a stalled client's
// deadline), -1 for none. At most what a 32-bit timeout can wait (about 24
// days), so the callers' narrowing never wraps it to a negative one (wait
// forever).
@(private)
next_tick_ms :: proc(ui: ^UI) -> i64 {
	next := reload_next_ms(ui)
	if a := anim_next_ms(ui); a >= 0 && (next < 0 || a < next) do next = a
	if t := tooltip_next_ms(ui); t >= 0 && (next < 0 || t < next) do next = t
	if t := menu_aim_next_ms(ui); t >= 0 && (next < 0 || t < next) do next = t
	if t := timer_next_ms(ui); t >= 0 && (next < 0 || t < next) do next = t
	// SDL hears a portal's dialog only when it is asked for events.
	if ui.file_request.shown && (next < 0 || next > FILE_DIALOG_POLL_MS) do next = FILE_DIALOG_POLL_MS
	when SKALD_TOOLING {
		if t := waiting_next_ms(ui); t >= 0 && (next < 0 || t < next) do next = t
	}
	when SKALD_TOOLING && SKALD_CONTROL {
		if t := control_next_ms(ui); t >= 0 && (next < 0 || t < next) do next = t
	}
	return min(next, i64(max(i32)))
}

// The events the app has to handle: the batch the last `wait` returned true
// for, valid and unchanged until the next `wait`. A caller that drives the UI
// itself and never waits gets the events raised since it last cleared them.
poll :: proc(ui: ^UI) -> []Event {
	if len(ui.batch) > 0 do return ui.batch[:]
	return ui.events[:]
}

// Makes the events raised so far the batch the app handles. Producers keep
// appending to `ui.events` (now empty): the batch stays as it is until the
// next `wait`, so the slice the app iterates never moves or changes. False
// when widgets took them all.
@(private)
take_batch :: proc(ui: ^UI) -> bool {
	ui.altgr = false // the app has its Key events now
	clear_events(ui, &ui.batch)
	if ui.widgets > 0 do return widgets_take_batch(ui)
	ui.batch, ui.events = ui.events, ui.batch
	when SKALD_TOOLING do if len(ui.pending) > 0 do for ev in ui.batch do log_event(ui, event_text(ui, ev), ev.kind)
	return true
}

// Makes the next `wait` return false: the app ends, without a Close_Request.
request_quit :: proc(ui: ^UI) {
	ui.quit = true
}

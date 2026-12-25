package gler

import "base:intrinsics"
import "base:runtime"
import "core:sync"
import "core:time"

// Work done off the main thread (a download, a decoder, a file scan) reports
// back with `post`: the one procedure of Gler that any thread may call.
// Each post is an Action event, handed to the app like a timer's, on the main
// thread.

// What was posted and not yet turned into events. Threads append under the
// mutex; `update` takes everything at once (`posts_take`).
@(private)
Posts :: struct {
	mutex:   sync.Mutex,
	cond:    sync.Cond,       // something was posted (posts_wait)
	queue:   [dynamic]Posted, // on the default allocator: `ui.allocator` need not be thread-safe
	waiting: bool,            // the queue holds something: read without the mutex
}

@(private)
Posted :: struct {
	ui:     ^UI, // the window it is for
	action: Action,
	owner:  Node,
}

// Reports `msg` to the app as an Action event (`gler.action(ev, T)`), with
// `data` as `ev.action.data`, and wakes the app if it sleeps. Any thread may
// call it, the main one too; what one thread posts arrives in order. The
// event is about `owner` (a widget's node, for what its thread did; dropped
// when that is gone) or no node, and is not tied to the UI clock (a paused
// clock does not hold it back). `data` can be an index into what the app
// shares with its threads, or a pointer to a result as an int: whoever
// handles the event owns it then (nobody does when the owner may go: a
// widget keeps results in what it shares with the thread).
//
// `ui` must outlive the call: end the threads that post before the UI is
// destroyed (`loop`'s `on_quit`, or the widget's `on_remove`, is the place),
// or post to the main window, which lives as long as the app.
// In a browser, which gives Gler no threads, a JavaScript callback into the
// app (a `fetch` that is done) posts the same way.
//
//	load :: proc(app: ^App) { // on its own thread
//		app.rows, app.err = fetch_rows()
//		gler.post(app.ui, Msg.Loaded)
//	}
post :: proc(ui: ^UI, msg: $T, data := 0, owner := Node{}) where intrinsics.type_is_enum(T) {
	post_action(ui, {ui, make_action(msg, data), owner})
}

@(private)
post_action :: proc(win: ^UI, posted: Posted) {
	ui := win.main
	p := &ui.posts
	sync.mutex_lock(&p.mutex)
	first := len(p.queue) == 0
	if p.queue.allocator.procedure == nil do p.queue.allocator = runtime.default_allocator()
	append(&p.queue, posted)
	sync.atomic_store(&p.waiting, true)
	sync.mutex_unlock(&p.mutex)
	// One wake-up until the queue is taken: a burst of posts does not fill the
	// window's event queue. (A wake-up lost because that queue is full does no
	// harm: the loop is awake for what fills it, and its next turn takes this.)
	if !first do return
	when WINDOW_LOOP_HOSTED {
		window_wake(ui)
	} else {
		if is_window_open(ui) {
			window_wake(ui)
		} else {
			sync.cond_signal(&p.cond)
			control_wake(ui)
		}
	}
}

// Whether something was posted that `update` has not taken yet.
@(private)
posts_waiting :: proc(ui: ^UI) -> bool {
	return sync.atomic_load(&ui.main.posts.waiting)
}

// Called by `update`: an Action event for everything posted to the window.
@(private)
posts_take :: proc(ui: ^UI) {
	if !posts_waiting(ui) do return
	p := &ui.main.posts
	sync.mutex_guard(&p.mutex)
	left := 0
	for q in p.queue {
		if q.ui != ui {
			p.queue[left] = q
			left += 1
			continue
		}
		if q.owner != {} && !is_valid(ui, q.owner) do continue
		append(&ui.events, Event{kind = .Action, node = q.owner, action = q.action, source = .Post})
	}
	resize(&p.queue, left)
	sync.atomic_store(&p.waiting, left > 0)
}

// Drops what was posted to `ui`, a window that closes.
@(private)
posts_drop :: proc(ui: ^UI) {
	p := &ui.main.posts
	sync.mutex_guard(&p.mutex)
	left := 0
	for q in p.queue do if q.ui != ui {
		p.queue[left] = q
		left += 1
	}
	resize(&p.queue, left)
	sync.atomic_store(&p.waiting, left > 0)
}

// Blocks until something is posted or `timeout_ms` passed: how `wait` sleeps
// with neither a window nor a control socket, for a commands file's `wait`.
@(private)
posts_wait :: proc(ui: ^UI, timeout_ms: i64) {
	p := &ui.posts
	sync.mutex_guard(&p.mutex)
	if len(p.queue) == 0 do sync.cond_wait_with_timeout(&p.cond, &p.mutex, time.Duration(timeout_ms) * time.Millisecond)
}

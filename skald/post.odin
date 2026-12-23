package skald

import "base:intrinsics"
import "base:runtime"
import "core:sync"
import "core:time"

// Work done off the main thread (a download, a decoder, a file scan) reports
// back with `post`: the one procedure of Skald that any thread may call.
// Each post is an Action event with no node, handed to the app like a
// timer's, on the main thread.

// What was posted and not yet turned into events. Threads append under the
// mutex; `update` takes everything at once (`posts_take`).
@(private)
Posts :: struct {
	mutex:   sync.Mutex,
	cond:    sync.Cond,       // something was posted (posts_wait)
	queue:   [dynamic]Action, // on the default allocator: `ui.allocator` need not be thread-safe
	waiting: bool,            // the queue holds something: read without the mutex
}

// Reports `msg` to the app as an Action event (`sk.action(ev, T)`), with
// `data` as `ev.action.data`, and wakes the app if it sleeps. Any thread may
// call it, the main one too; what one thread posts arrives in order. The
// event has no node, and is not tied to the UI clock (a paused clock does not
// hold it back). `data` can be an index into what the app shares with its
// threads, or a pointer to a result as an int: whoever handles the event
// owns it then.
//
// `ui` must outlive the call: end the threads that post before the UI is
// destroyed (`loop`'s `on_quit` is the place). In a browser, which gives
// Skald no threads, a JavaScript callback into the app (a `fetch` that is
// done) posts the same way.
//
//	load :: proc(app: ^App) { // on its own thread
//		app.rows, app.err = fetch_rows()
//		sk.post(app.ui, Msg.Loaded)
//	}
post :: proc(ui: ^UI, msg: $T, data := 0) where intrinsics.type_is_enum(T) {
	post_action(ui, make_action(msg, data))
}

@(private)
post_action :: proc(ui: ^UI, action: Action) {
	p := &ui.posts
	sync.mutex_lock(&p.mutex)
	first := len(p.queue) == 0
	if p.queue.allocator.procedure == nil do p.queue.allocator = runtime.default_allocator()
	append(&p.queue, action)
	sync.atomic_store(&p.waiting, true)
	sync.mutex_unlock(&p.mutex)
	// One wake-up until the queue is taken: a burst of posts does not fill the
	// window's event queue. (A wake-up lost because that queue is full does no
	// harm: the loop is awake for what fills it, and its next turn takes this.)
	if !first do return
	when WINDOW_LOOP_HOSTED {
		window_wake(ui)
	} else {
		if window_is_open(ui) {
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
	return sync.atomic_load(&ui.posts.waiting)
}

// Called by `update`: an Action event for everything posted.
@(private)
posts_take :: proc(ui: ^UI) {
	if !posts_waiting(ui) do return
	p := &ui.posts
	sync.mutex_guard(&p.mutex)
	for a in p.queue do append(&ui.events, Event{kind = .Action, action = a})
	clear(&p.queue)
	sync.atomic_store(&p.waiting, false)
}

// Blocks until something is posted or `timeout_ms` passed: how `wait` sleeps
// with neither a window nor a control socket, for a commands file's `wait`.
@(private)
posts_wait :: proc(ui: ^UI, timeout_ms: i64) {
	p := &ui.posts
	sync.mutex_guard(&p.mutex)
	if len(p.queue) == 0 do sync.cond_wait_with_timeout(&p.cond, &p.mutex, time.Duration(timeout_ms) * time.Millisecond)
}

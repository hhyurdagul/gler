#+build linux, darwin, freebsd, openbsd, netbsd
package skald

import "core:fmt"
import "core:mem"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import "core:time"

// While a window is open the main thread sleeps in `window_wait`, so one
// helper thread waits on every descriptor the app serves (the control
// socket's listener and clients, the accessibility bus's connection) and
// wakes it with `window_wake` when one is ready. It then waits for the main
// thread's answer (`fd_watcher_answer`), which comes once the main thread
// has served them all, and polls the set as it is then. A wake-up may not get
// through (SDL's event queue is full): the thread asks again, every
// WAKE_RETRY, until the answer comes.
//
// The thread polls a copy of the set. The main thread changes the set with
// `fd_watcher_set` (the thread polls the new one from its next round on); it
// holds the thread out of poll() (`fd_watcher_hold`) before it closes a
// descriptor of the set or switches one for another, and lets it go with the
// new set (`fd_watcher_release`): no thread ever polls a descriptor that is
// closed, or that a new file took over after.
//
// `Fd_Watcher` and its procedures are public for tests; the core keeps one
// per window (`ui.window.watcher`, the `watcher_*` procedures below).
Fd_Watcher :: struct {
	thread:    ^thread.Thread,
	mutex:     sync.Mutex,
	cond:      sync.Cond,              // the flags below changed
	fds:       [dynamic]posix.pollfd,  // the set to poll from the next round on (guarded by mutex, as the flags)
	pipe:      [2]posix.FD,            // a byte makes the thread's poll() return
	polling:   bool,                   // the thread polls a copy of `fds`
	woke:      bool,                   // the thread woke the main thread and waits for its answer
	held:      bool,                   // the main thread holds the thread out of poll()
	stop:      bool,
	served:    bool,                   // main thread only: the wake-up was handled (`watcher_woken`), the answer is due
	wake:      proc "contextless" (data: rawptr),
	data:      rawptr,
	allocator: mem.Allocator,
}

@(private)
WAKE_RETRY :: 50 * time.Millisecond

// Starts a thread that polls `fds` and calls `wake(data)` when one is ready.
// Nil when no pipe could be made (said on stderr).
fd_watcher_start :: proc(fds: []posix.pollfd, wake: proc "contextless" (data: rawptr), data: rawptr, allocator := context.allocator) -> ^Fd_Watcher {
	w := new(Fd_Watcher, allocator)
	if posix.pipe(&w.pipe) != .OK {
		fmt.eprintfln("skald: pipe(): %s", posix.strerror())
		free(w, allocator)
		return nil
	}
	set_nonblocking(w.pipe[0])
	set_nonblocking(w.pipe[1])
	w.fds = make([dynamic]posix.pollfd, 0, len(fds), allocator)
	append(&w.fds, ..fds)
	w.wake, w.data, w.allocator = wake, data, allocator
	w.thread = thread.create_and_start_with_poly_data(w, fd_watcher_run)
	return w
}

// Stops and frees the watcher, whatever it was doing: polling, held, or
// waiting for an answer to a wake-up (it wakes nothing after).
fd_watcher_stop :: proc(w: ^Fd_Watcher) {
	sync.mutex_lock(&w.mutex)
	w.stop = true
	if w.polling do fd_watcher_poke(w)
	sync.cond_broadcast(&w.cond)
	sync.mutex_unlock(&w.mutex)
	thread.join(w.thread)
	thread.destroy(w.thread)
	posix.close(w.pipe[0])
	posix.close(w.pipe[1])
	delete(w.fds)
	free(w, w.allocator)
}

// The set to poll from now on.
fd_watcher_set :: proc(w: ^Fd_Watcher, fds: []posix.pollfd) {
	sync.mutex_lock(&w.mutex)
	fd_watcher_replace(w, fds)
	sync.mutex_unlock(&w.mutex)
}

// Returns once the thread is out of poll(), and keeps it out until
// `fd_watcher_release`: the descriptors of its set may be closed meanwhile.
fd_watcher_hold :: proc(w: ^Fd_Watcher) {
	sync.mutex_lock(&w.mutex)
	defer sync.mutex_unlock(&w.mutex)
	w.held = true
	if !w.polling do return
	fd_watcher_poke(w)
	for w.polling do sync.cond_wait(&w.cond, &w.mutex)
}

// Lets the held thread poll again, on `fds`. One that woke the main thread
// still waits for the answer.
fd_watcher_release :: proc(w: ^Fd_Watcher, fds: []posix.pollfd) {
	sync.mutex_lock(&w.mutex)
	defer sync.mutex_unlock(&w.mutex)
	fd_watcher_replace(w, fds)
	w.held = false
	sync.cond_broadcast(&w.cond)
}

// The main thread's answer to a wake-up: what was ready was served; the
// thread polls `fds` again. (An answer to a wake-up asked for twice, or to
// none, changes nothing more than the set.)
fd_watcher_answer :: proc(w: ^Fd_Watcher, fds: []posix.pollfd) {
	sync.mutex_lock(&w.mutex)
	defer sync.mutex_unlock(&w.mutex)
	fd_watcher_replace(w, fds)
	w.woke = false
	sync.cond_broadcast(&w.cond)
}

// Under the mutex: a thread polling the old set polls the new one at once.
@(private)
fd_watcher_replace :: proc(w: ^Fd_Watcher, fds: []posix.pollfd) {
	if same_pollfds(w.fds[:], fds) do return
	clear(&w.fds)
	append(&w.fds, ..fds)
	if w.polling do fd_watcher_poke(w)
}

@(private)
fd_watcher_poke :: proc(w: ^Fd_Watcher) {
	poke := [1]u8{1}
	posix.write(w.pipe[1], raw_data(poke[:]), 1)
}

@(private)
same_pollfds :: proc(a, b: []posix.pollfd) -> bool {
	if len(a) != len(b) do return false
	for p, i in a do if p.fd != b[i].fd || p.events != b[i].events do return false
	return true
}

@(private)
fd_watcher_run :: proc(w: ^Fd_Watcher) {
	local := make([dynamic]posix.pollfd)
	defer delete(local)
	sync.mutex_lock(&w.mutex)
	for {
		for !w.stop && (w.woke || w.held) {
			// No answer within WAKE_RETRY: the wake-up may not have got through.
			if !sync.cond_wait_with_timeout(&w.cond, &w.mutex, WAKE_RETRY) && w.woke && !w.stop {
				sync.mutex_unlock(&w.mutex)
				w.wake(w.data)
				sync.mutex_lock(&w.mutex)
			}
		}
		if w.stop do break
		clear(&local)
		append(&local, ..w.fds[:])
		append(&local, posix.pollfd{fd = w.pipe[0], events = {.IN}})
		w.polling = true
		sync.mutex_unlock(&w.mutex)

		n := posix.poll(raw_data(local), posix.nfds_t(len(local)), -1)
		if n > 0 && .IN in local[len(local) - 1].revents {
			buf: [64]u8
			for posix.read(w.pipe[0], raw_data(buf[:]), len(buf)) > 0 {}
		}
		ready := false
		for p in local[:len(local) - 1] {
			if n > 0 && p.revents != {} {
				ready = true
				break
			}
		}

		sync.mutex_lock(&w.mutex)
		w.polling = false
		sync.cond_broadcast(&w.cond) // a main thread waits in fd_watcher_hold
		if ready && !w.stop {
			w.woke = true
			sync.mutex_unlock(&w.mutex)
			w.wake(w.data)
			sync.mutex_lock(&w.mutex)
		}
	}
	sync.mutex_unlock(&w.mutex)
}

// --- The window's watcher ---

// What the window's watcher waits on: the control socket's listener and
// clients, the accessibility bus's connection.
@(private)
watcher_fds :: proc(ui: ^UI) -> []posix.pollfd {
	fds := make([dynamic]posix.pollfd, 0, 8, context.temp_allocator)
	when SKALD_TOOLING && SKALD_CONTROL do control_pollfds(ui, &fds)
	when ODIN_OS == .Linux {
		if fd, events, ok := a11y_backend_pollfd(ui); ok do append(&fds, posix.pollfd{fd = fd, events = events})
	}
	return fds[:]
}

// Brings the window's watcher up to date with what the app serves: started
// with the first descriptor, stopped when none is left, else polling the set
// as it is now. Only while a window is open (else `control_io` polls them).
@(private)
watcher_sync :: proc(ui: ^UI) {
	if !window_is_open(ui) do return
	fds := watcher_fds(ui)
	w := ui.window.watcher
	switch {
	case len(fds) == 0: watcher_stop(ui)
	case w == nil:      ui.window.watcher = fd_watcher_start(fds, window_wake, ui, ui.allocator)
	case:               fd_watcher_set(w, fds)
	}
}

// Before a descriptor the watcher may poll is closed or switched; then
// `watcher_release`.
@(private)
watcher_hold :: proc(ui: ^UI) {
	if w := ui.window.watcher; w != nil do fd_watcher_hold(w)
}

@(private)
watcher_release :: proc(ui: ^UI) {
	w := ui.window.watcher
	if w == nil do return
	fds := watcher_fds(ui)
	if len(fds) == 0 {
		watcher_stop(ui)
		return
	}
	fd_watcher_release(w, fds)
}

// Main thread, on the watcher's wake-up (window_wait): the control socket
// is served at once (the loop then runs what came); the answer waits for the
// accessibility bus too (`watcher_answer`).
@(private)
watcher_woken :: proc(ui: ^UI) {
	w := ui.window.watcher
	if w == nil do return
	when SKALD_TOOLING && SKALD_CONTROL do control_io(ui, 0)
	w.served = true
}

// Main thread, in each turn of `wait` once the accessibility bus was read
// (a11y_backend_poll): answers a wake-up that was handled.
@(private)
watcher_answer :: proc(ui: ^UI) {
	w := ui.window.watcher
	if w == nil || !w.served do return
	w.served = false
	fd_watcher_answer(w, watcher_fds(ui))
}

// Before the window closes: the thread must not wake a window that is gone.
@(private)
watcher_stop :: proc(ui: ^UI) {
	w := ui.window.watcher
	if w == nil do return
	fd_watcher_stop(w)
	ui.window.watcher = nil
}

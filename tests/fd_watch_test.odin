package skald_tests

import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:time"
import sk "../skald"

// The window's watcher (skald/fd_watch_posix.odin): one thread that polls the
// descriptors an app serves while the main thread sleeps, wakes it, waits for
// its answer and never polls a descriptor that was closed under it. Driven
// here with pipes and a wake-up that counts.

Wakes :: struct {
	count: int, // atomic
	sema:  sync.Sema,
}

count_wake :: proc "contextless" (data: rawptr) {
	c := (^Wakes)(data)
	sync.atomic_add(&c.count, 1)
	sync.sema_post(&c.sema)
}

// A wake-up came (within 5 s).
woke :: proc(c: ^Wakes) -> bool {
	return sync.sema_wait_with_timeout(&c.sema, 5 * time.Second)
}

// No wake-up for a while (longer than the watcher's retry interval).
QUIET :: 150 * time.Millisecond

stays_quiet :: proc(c: ^Wakes) -> bool {
	return !sync.sema_wait_with_timeout(&c.sema, QUIET)
}

// After an answer: a wake-up the thread asked again for just before it
// came is let through and forgotten.
settle :: proc(c: ^Wakes) {
	time.sleep(QUIET)
	for sync.sema_wait_with_timeout(&c.sema, 0) {}
}

poke_pipe :: proc(fd: posix.FD) {
	b := [1]u8{1}
	posix.write(fd, raw_data(b[:]), 1)
}

drain_pipe :: proc(fd: posix.FD) {
	buf: [64]u8
	for {
		p := []posix.pollfd{{fd = fd, events = {.IN}}}
		if posix.poll(raw_data(p), 1, 0) <= 0 do return
		posix.read(fd, raw_data(buf[:]), len(buf))
	}
}

new_pipe :: proc(t: ^testing.T) -> (p: [2]posix.FD) {
	testing.expect(t, posix.pipe(&p) == .OK, "pipe")
	return
}

close_pipe :: proc(p: [2]posix.FD) {
	posix.close(p[0])
	posix.close(p[1])
}

@(test)
fd_watcher_wakes_until_answered_then_waits_again :: proc(t: ^testing.T) {
	a := new_pipe(t)
	defer close_pipe(a)
	c: Wakes
	w := sk.fd_watcher_start({{fd = a[0], events = {.IN}}}, count_wake, &c)
	defer sk.fd_watcher_stop(w)

	testing.expect(t, stays_quiet(&c), "nothing ready, no wake-up")
	poke_pipe(a[1])
	testing.expect(t, woke(&c), "ready: the main thread is woken")
	// Unanswered, the wake-up may have been lost: it is asked for again.
	testing.expect(t, woke(&c), "asked again until answered")

	drain_pipe(a[0])
	sk.fd_watcher_answer(w, {{fd = a[0], events = {.IN}}})
	settle(&c)
	testing.expect(t, stays_quiet(&c), "answered and nothing ready: quiet")
	poke_pipe(a[1])
	testing.expect(t, woke(&c), "after the answer it polls again")
}

// The main thread closes a polled descriptor and polls another in its place
// (the accessibility bus after the session bus, a client that left): held
// out of poll() first, the thread never sees the closed one, nor the file
// that takes its number over.
@(test)
fd_watcher_switches_descriptors_while_held :: proc(t: ^testing.T) {
	a := new_pipe(t)
	c: Wakes
	w := sk.fd_watcher_start({{fd = a[0], events = {.IN}}}, count_wake, &c)
	defer sk.fd_watcher_stop(w)
	testing.expect(t, stays_quiet(&c), "nothing ready")

	sk.fd_watcher_hold(w)
	poke_pipe(a[1])
	testing.expect(t, stays_quiet(&c), "held: not polling")
	close_pipe(a)
	b := new_pipe(t) // likely the numbers `a` had
	defer close_pipe(b)
	sk.fd_watcher_release(w, {{fd = b[0], events = {.IN}}})
	testing.expect(t, stays_quiet(&c), "the closed descriptor is not polled (POLLNVAL would wake)")
	poke_pipe(b[1])
	testing.expect(t, woke(&c), "polls the new one")
}

// The same while the thread waits for the answer to a wake-up: letting it
// go is not the answer.
@(test)
fd_watcher_switches_descriptors_while_awaiting_answer :: proc(t: ^testing.T) {
	a := new_pipe(t)
	c: Wakes
	w := sk.fd_watcher_start({{fd = a[0], events = {.IN}}}, count_wake, &c)
	defer sk.fd_watcher_stop(w)
	poke_pipe(a[1])
	testing.expect(t, woke(&c), "woken")

	sk.fd_watcher_hold(w)
	close_pipe(a)
	b := new_pipe(t)
	defer close_pipe(b)
	sk.fd_watcher_release(w, {{fd = b[0], events = {.IN}}})
	testing.expect(t, woke(&c), "released, it still asks for the answer")
	sk.fd_watcher_answer(w, {{fd = b[0], events = {.IN}}})
	settle(&c)
	testing.expect(t, stays_quiet(&c), "the closed descriptor is not polled")
	poke_pipe(b[1])
	testing.expect(t, woke(&c), "polls the new one")
}

@(test)
fd_watcher_stops_with_a_wake_up_pending :: proc(t: ^testing.T) {
	a := new_pipe(t)
	defer close_pipe(a)
	c: Wakes
	w := sk.fd_watcher_start({{fd = a[0], events = {.IN}}}, count_wake, &c)
	poke_pipe(a[1])
	testing.expect(t, woke(&c), "woken")
	sk.fd_watcher_stop(w) // returns: the thread does not wait for an answer that will not come
	settle(&c)
	n := sync.atomic_load(&c.count)
	time.sleep(QUIET)
	testing.expect_value(t, sync.atomic_load(&c.count), n) // and wakes nothing after

	held := sk.fd_watcher_start({{fd = a[0], events = {.IN}}}, count_wake, &c)
	sk.fd_watcher_hold(held)
	sk.fd_watcher_stop(held) // held, too
}

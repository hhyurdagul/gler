#+build !js
package gler

import "core:fmt"
import "core:os"

@(private)
CONTROL_SUPPORTED :: true

// Listens on the Unix socket at `path`, which must not be in use by a live
// app. Whatever else is at `path` stays: only a socket nobody listens on is
// replaced.
@(private)
control_open :: proc(ui: ^UI, path: string) -> bool {
	when ODIN_PLATFORM_SUBTARGET == .Android do return android_control_open(ui, path)
	if !socket_path_fits(path) {
		fmt.eprintfln("gler: socket path too long: %s", path)
		return false
	}
	if dir := os.dir(path); dir == control_dir() {
		if err := private_dir(dir, true); err != "" {
			fmt.eprintfln("gler: no control socket: %s", err)
			return false
		}
	}
	lock, locked := lock_path(path, 0)
	if !locked {
		// Its app's, or that of one that is coming, going or looking.
		if other, res, _ := dial(path, PROBE_MS); res == .Connected {
			socket_close(other)
			fmt.eprintfln("gler: another app is already controlled through %s (pass --control PATH)", path)
			return false
		}
		if lock, locked = lock_path(path, LOCK_MS); !locked {
			if path_locked(path) do fmt.eprintfln("gler: %s belongs to an app that does not answer; not replacing it (pass --control PATH)", path)
			else do fmt.eprintfln("gler: cannot lock %s.lock (is the directory writable? is it another program's file?)", path)
			return false
		}
	}
	defer if !ui.control.active do unlock_path(&lock, path)
	if err := clear_stale_socket(path); err != "" {
		fmt.eprintfln("gler: %s", err)
		return false
	}

	fd := socket_open()
	if fd == NO_SOCKET {
		fmt.eprintfln("gler: socket(): %s", socket_error_text(socket_error()))
		return false
	}
	if !socket_bind(fd, path) {
		fmt.eprintfln("gler: cannot listen on %s: %s", path, socket_error_text(socket_error()))
		socket_close(fd)
		return false
	}
	// The socket now at `path` is ours (we hold its lock and it did not
	// exist): remember which file it is, and drop it again on any failure.
	id, kind := socket_file(path)
	if kind != .Socket {
		fmt.eprintfln("gler: cannot listen on %s: the bound socket vanished", path)
		socket_close(fd)
		return false
	}
	fail :: proc(fd: Socket, path: string, id: File_Id, why: string) -> bool {
		fmt.eprintfln("gler: cannot listen on %s: %s", path, why)
		unlink_if_same(path, id)
		socket_close(fd)
		return false
	}
	if err := close_socket_file_to_others(path, id); err != "" do return fail(fd, path, id, err)
	if !socket_listen(fd, 64) do return fail(fd, path, id, socket_error_text(socket_error()))

	s := &ui.control
	if !is_window_open(ui) { // a window wakes by its event queue (window_wake)
		pair, made := socket_pair()
		if !made do return fail(fd, path, id, fmt.tprintf("pipe: %s", socket_error_text(socket_error())))
		s.wake_pair = pair
		s.wakes = true
	}
	s.active = true
	s.lock = lock
	s.fd = fd
	s.path = clone(path, ui.allocator)
	s.file = id
	s.clients = make([dynamic]Client, ui.allocator)
	return true
}

// Makes `path` free for a new socket: it must not exist, or be a socket
// with no listener (left by a crashed app). Returns why not. The caller
// holds the path's lock.
@(private)
clear_stale_socket :: proc(path: string) -> string {
	switch _, kind := socket_file(path); kind {
	case .None:    return ""
	case .Unknown: return fmt.tprintf("cannot use %s: %s", path, socket_error_text(socket_error()))
	case .Other:   return fmt.tprintf("%s exists and is not a socket; refusing to replace it (pick another --control PATH)", path)
	case .Foreign: return fmt.tprintf("%s is a socket of another user; refusing to replace it", path)
	case .Socket:
	}
	fd, res, err := dial(path, PROBE_MS, mine = true)
	switch res {
	case .Connected:
		socket_close(fd)
		return fmt.tprintf("another app is already controlled through %s (pass --control PATH)", path)
	case .Timeout:
		return fmt.tprintf("%s belongs to an app that does not answer; not replacing it (pass --control PATH)", path)
	case .Refused:
		if !remove_socket_file(path) do return fmt.tprintf("cannot remove the stale socket %s: %s", path, socket_error_text(socket_error()))
	case .Gone:
	case .Failed:
		return fmt.tprintf("cannot tell whether %s is in use: %s", path, socket_error_text(err))
	}
	return ""
}

@(private)
control_close :: proc(ui: ^UI) {
	s := &ui.control
	if !s.active do return
	control_drain(s)
	for &cl in s.clients do close_client(&cl)
	unlink_if_same(s.path, s.file) // only if it is still our file
	socket_close(s.fd)
	unlock_path(&s.lock, s.path)
	if s.wakes {
		signals_let_go(ui)
		for end in s.wake_pair do if end != NO_SOCKET do socket_close(end)
	}
	delete(s.clients)
	delete(s.path, ui.allocator)
	s^ = {}
}

// How long an app that ends waits for its clients to take the replies they
// have coming.
@(private)
DRAIN_MS :: 1000

// Writes the replies still queued (a client that pipelines `tree` and `quit`
// may not have read the first yet), as far as the clients take them in time.
@(private)
control_drain :: proc(s: ^Control) {
	deadline := monotonic_ms() + DRAIN_MS
	fds := make([dynamic]Poll_Fd, 0, len(s.clients), context.temp_allocator)
	for {
		clear(&fds)
		for &cl in s.clients {
			client_flush(&cl)
			if len(cl.outbuf) > 0 && !cl.closed do append(&fds, poll_fd(cl.fd, false, true))
		}
		left := deadline - monotonic_ms()
		if len(fds) == 0 || left <= 0 || socket_poll(fds[:], int(left)) <= 0 do return
	}
}

// Ends the poll() a windowless app sleeps in (control_io), from any thread.
@(private)
control_wake :: proc(ui: ^UI) {
	if ui.control.wakes do pair_poke(ui.control.wake_pair)
}

// Waits up to `timeout_ms` (-1 = forever) for socket activity or a
// `control_wake`, then accepts clients, reads their command lines and writes
// queued replies.
@(private)
control_io :: proc(ui: ^UI, timeout_ms: int) {
	s := &ui.control
	if !s.active do return
	control_reap(ui)
	fds := make([dynamic]Poll_Fd, 0, len(s.clients) + 2, context.temp_allocator)
	control_pollfds(ui, &fds)
	// The accessibility bus wakes a windowless app too (a11y_atspi.odin).
	when ODIN_OS == .Linux && !MOBILE {
		for w in ui.main.windows do if p, ok := a11y_backend_pollfd(w); ok do append(&fds, p)
	}
	wake_at := len(fds)
	if s.wakes do append(&fds, poll_fd(s.wake_pair[0], true, false))
	ready := socket_poll(fds[:], timeout_ms)
	if ready > 0 && s.wakes && poll_ready(fds[wake_at]).read do pair_drain(s.wake_pair)
	if end_asked() do ui.main.quit = true // (after that: a signal in between left a wake that is gone now)
	if ready <= 0 do return

	for &cl, k in s.clients {
		r := poll_ready(fds[k + 1])
		if !cl.eof && !cl.closed && (r.read || r.hangup || r.failed) do client_read(&cl)
		if cl.eof && !cl.mute && (r.failed || (r.hangup && HANGUP_IS_GONE)) do client_gone(&cl)
		if !cl.closed && (r.write || r.hangup || r.failed) do client_flush(&cl)
	}

	control_reap(ui) // peers that left do not count against the cap below
	if listening := poll_ready(fds[0]); listening != {} {
		// A bounded number per call: a flood of connections cannot hold the
		// UI thread here, and the rest is still pending for the next poll.
		for _ in 0 ..< MAX_ACCEPT {
			fd := socket_accept(s.fd)
			if fd == NO_SOCKET {
				// Out of descriptors, say: the connection stays pending, and
				// polling for it would end at once, again and again.
				if !would_block() || listening.hangup || listening.failed do s.accept_at = monotonic_ms() + ACCEPT_RETRY_MS
				break
			}
			// Between bind and chmod the socket path was open to others, and
			// `--control PATH` may sit in a directory they can reach: only
			// this user's own processes get to drive the app (the commands
			// read and write files).
			if !peer_is_me(fd) {
				socket_close(fd)
				continue
			}
			if len(s.clients) >= MAX_CLIENTS && !control_make_room(ui) {
				_ = socket_send(fd, transmute([]u8)string(TOO_MANY)) // as far as it goes
				socket_close(fd)
				continue
			}
			id := FIRST_CLIENT + Origin(s.next_client)
			s.next_client += 1
			append(&s.clients, Client{id = id, fd = fd, inbuf = make([dynamic]u8, ui.allocator), outbuf = make([dynamic]u8, ui.allocator)})
		}
	}

	control_reap(ui)
}

@(private)
MAX_ACCEPT :: 16
@(private)
ACCEPT_RETRY_MS :: 250
@(private = "file")
TOO_MANY :: `{"ok":false,"error":"too many connections: the app serves 32 at a time"}` + "\n"

// Ends the oldest client that is done sending and only waits (`wait`, which
// can take an hour), so that a new one gets in; false when there is none.
@(private)
control_make_room :: proc(ui: ^UI) -> bool {
	s := &ui.control
	at := -1
	for cl, k in s.clients do if cl.eof && !cl.closed && len(cl.inbuf) == 0 && is_waiting(ui, cl.id) && (at < 0 || cl.id < s.clients[at].id) do at = k
	if at < 0 do return false
	deliver(ui, s.clients[at].id, Reply{error = "stopped waiting: a new client needed the connection"})
	s.clients[at].closed = true
	control_reap(ui)
	return true
}

// What the control socket waits on: the listener, then each client
// (`client_pollfd`), in order.
@(private)
control_pollfds :: proc(ui: ^UI, fds: ^[dynamic]Poll_Fd) {
	s := &ui.control
	if !s.active do return
	append(fds, poll_fd(s.fd, s.accept_at == 0, false))
	for cl in s.clients do append(fds, client_pollfd(cl))
}

// Reads what the client has sent, up to MAX_INBUF unread bytes (the rest
// stays in the kernel's buffer, which holds the peer back). A line over
// MAX_LINE drops the client.
@(private)
client_read :: proc(cl: ^Client) {
	buf: [64 * 1024]u8
	for len(cl.inbuf) < MAX_INBUF {
		n := socket_recv(cl.fd, buf[:])
		if n > 0 {
			if !line_fits(cl, buf[:n]) {
				cl.closed = true
				return
			}
			append(&cl.inbuf, ..buf[:n])
			continue
		}
		if n == 0 {
			client_ended(cl)
		} else if !would_block() {
			// It closed without reading its replies, say. What it sent before
			// was read above.
			client_ended(cl)
			client_gone(cl)
		}
		return
	}
}

// The peer is done sending: the lines it finished still run, a half-written
// last one never will.
@(private)
client_ended :: proc(cl: ^Client) {
	cl.eof = true
	keep := 0
	#reverse for b, i in cl.inbuf {
		if b == '\n' {
			keep = i + 1
			break
		}
	}
	resize(&cl.inbuf, keep)
}

// Nobody reads the replies any more: they are dropped, but what the peer sent
// before it went still runs, all of it, however soon it went.
@(private)
client_gone :: proc(cl: ^Client) {
	cl.mute = true
	cl.stalled = 0
	clear(&cl.outbuf)
}

// What to wait for on a client: replies it can take, and commands while it is
// still sending. One that is done sending and has nothing queued is polled
// only for having closed for good (`HANGUP_IS_GONE`), once: elsewhere its
// hangup would be reported again and again. One whose unread commands fill
// its buffer is not read until they ran.
@(private)
client_pollfd :: proc(cl: Client) -> Poll_Fd {
	when HANGUP_IS_GONE do if cl.eof && !cl.mute && !cl.closed && len(cl.outbuf) == 0 do return {fd = cl.fd}
	return poll_fd(cl.fd, read = !cl.eof && !cl.closed && len(cl.inbuf) < MAX_INBUF, write = len(cl.outbuf) > 0 && !cl.closed)
}

// Closes clients that have nothing left to do: connections that failed, and
// ones whose peer is done sending once every command it sent has run and its
// replies (also deferred ones, see `finish_pending`) were written, unless
// nobody is there to read those. Replies
// find their client by id, so one retired early just loses them; what it
// waited for (`wait`) is dropped with it. The window's watcher is held out of
// poll() while their sockets close.
@(private)
control_reap :: proc(ui: ^UI) {
	s := &ui.control
	now := monotonic_ms()
	stall := s.stall_ms if s.stall_ms != 0 else STALL_MS
	held := false
	defer if held do watcher_release(ui)
	for k := len(s.clients) - 1; k >= 0; k -= 1 {
		cl := &s.clients[k]
		if cl.stalled != 0 && now - cl.stalled > stall do cl.closed = true // it never reads its replies
		if !cl.closed {
			if !cl.eof || len(cl.inbuf) > 0 || len(cl.outbuf) > 0 do continue
			awaited := is_waiting(ui, cl.id)
			for w in ui.windows do for p in w.pending do if p.origin == cl.id do awaited = true
			if awaited && !cl.mute do continue
		}
		if !held {
			watcher_hold(ui)
			held = true
		}
		for j := len(ui.main.waiting) - 1; j >= 0; j -= 1 do if ui.main.waiting[j].origin == cl.id {
			free_waiting(ui, &ui.main.waiting[j])
			ordered_remove(&ui.main.waiting, j)
		}
		close_client(cl)
		ordered_remove(&s.clients, k)
	}
}

// Real-time ms until the first stalled client is due to be dropped or the
// next try to accept one (at least 1), -1 for neither: an idle app wakes for
// it, or the client would hold its slot until some other socket event came.
@(private)
control_next_ms :: proc(ui: ^UI) -> i64 {
	s := &ui.control
	stall := s.stall_ms if s.stall_ms != 0 else STALL_MS
	now := monotonic_ms()
	next: i64 = -1
	if s.accept_at != 0 do next = max(s.accept_at - now, 1)
	for cl in s.clients {
		if cl.stalled == 0 || cl.closed do continue
		left := max(cl.stalled + stall - now + 1, 1)
		if next < 0 || left < next do next = left
	}
	return next
}

// Writes as much queued output as the socket accepts now. `stalled` marks
// since when it takes nothing.
@(private)
client_flush :: proc(cl: ^Client) {
	for len(cl.outbuf) > 0 && !cl.closed {
		n := socket_send(cl.fd, cl.outbuf[:])
		if n > 0 {
			remove_range(&cl.outbuf, 0, n)
			cl.stalled = 0
			continue
		}
		if n < 0 && would_block() {
			if cl.stalled == 0 do cl.stalled = monotonic_ms()
			return
		}
		client_gone(cl)
	}
	cl.stalled = 0
}

@(private)
close_client :: proc(cl: ^Client) {
	socket_close(cl.fd)
	delete(cl.inbuf)
	delete(cl.outbuf)
}

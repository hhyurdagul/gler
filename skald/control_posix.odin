#+build linux, darwin, freebsd, openbsd, netbsd
package skald

import "core:c"
import "core:fmt"
import "core:os"
import "core:sys/posix"

@(private)
CONTROL_SUPPORTED :: true

// Listens on the Unix socket at `path`, which must not be in use by a live
// app. Whatever else is at `path` stays: only a socket nobody listens on is
// replaced.
@(private)
control_open :: proc(ui: ^UI, path: string) -> bool {
	addr, ok := socket_address(path)
	if !ok {
		fmt.eprintfln("skald: socket path too long: %s", path)
		return false
	}
	if dir := os.dir(path); dir == control_dir() {
		if err := private_dir(dir, true); err != "" {
			fmt.eprintfln("skald: no control socket: %s", err)
			return false
		}
	}
	lock, locked := lock_path(path, LOCK_MS)
	if !locked {
		fmt.eprintfln("skald: cannot lock %s.lock (another app opening it? is the directory writable?)", path)
		return false
	}
	defer unlock_path(&lock)
	if err := clear_stale_socket(path); err != "" {
		fmt.eprintfln("skald: %s", err)
		return false
	}

	fd := posix.socket(.UNIX, .STREAM)
	if fd < 0 {
		fmt.eprintfln("skald: socket(): %s", posix.strerror())
		return false
	}
	set_nonblocking(fd) // also close-on-exec, before anything else can run
	if posix.bind(fd, (^posix.sockaddr)(&addr), posix.socklen_t(size_of(addr))) != .OK {
		fmt.eprintfln("skald: cannot listen on %s: %s", path, posix.strerror())
		posix.close(fd)
		return false
	}
	// The socket now at `path` is ours (we hold its lock and it did not
	// exist): remember which file it is, and drop it again on any failure.
	st: posix.stat_t
	if posix.lstat(cstr(path), &st) != .OK || !posix.S_ISSOCK(st.st_mode) {
		fmt.eprintfln("skald: cannot listen on %s: the bound socket vanished", path)
		posix.close(fd)
		return false
	}
	dev, ino := u64(st.st_dev), u64(st.st_ino)
	fail :: proc(fd: posix.FD, path: string, dev, ino: u64, why: string) -> bool {
		fmt.eprintfln("skald: cannot listen on %s: %s", path, why)
		unlink_if_same(path, dev, ino)
		posix.close(fd)
		return false
	}
	// Readable and writable by this user only: only you can drive the app.
	// chmod after bind, not umask around it: umask is process-wide and would
	// strip permissions from files other threads create meanwhile. The
	// default directory is closed to others, so nobody gets in before it.
	if posix.chmod(cstr(path), {.IRUSR, .IWUSR}) != .OK do return fail(fd, path, dev, ino, fmt.tprintf("chmod: %s", posix.strerror()))
	if posix.lstat(cstr(path), &st) != .OK || u64(st.st_dev) != dev || u64(st.st_ino) != ino {
		return fail(fd, path, dev, ino, "the socket was replaced while it was being set up")
	}
	if st.st_mode & {.IRGRP, .IWGRP, .IROTH, .IWOTH} != {} {
		return fail(fd, path, dev, ino, "the socket is not private to this user")
	}
	if posix.listen(fd, 8) != .OK do return fail(fd, path, dev, ino, string(posix.strerror()))

	s := &ui.control
	if !window_is_open(ui) { // a window wakes by its event queue (window_wake)
		pipe: [2]posix.FD
		if posix.pipe(&pipe) != .OK do return fail(fd, path, dev, ino, fmt.tprintf("pipe: %s", posix.strerror()))
		for end, k in pipe {
			set_nonblocking(end)
			s.wake_pipe[k] = i32(end)
		}
		s.wakes = true
	}
	s.active = true
	s.fd = i32(fd)
	s.path = clone(path, ui.allocator)
	s.sock_dev, s.sock_ino = dev, ino
	s.clients = make([dynamic]Client, ui.allocator)
	return true
}

// Makes `path` free for a new socket: it must not exist, or be a socket
// with no listener (left by a crashed app). Returns why not. The caller
// holds the path's lock.
@(private)
clear_stale_socket :: proc(path: string) -> string {
	cpath := cstr(path)
	st: posix.stat_t
	if posix.lstat(cpath, &st) != .OK {
		if posix.errno() == .ENOENT do return ""
		return fmt.tprintf("cannot use %s: %s", path, posix.strerror())
	}
	if !posix.S_ISSOCK(st.st_mode) do return fmt.tprintf("%s exists and is not a socket; refusing to replace it (pick another --control PATH)", path)
	if st.st_uid != posix.geteuid() do return fmt.tprintf("%s is a socket of another user; refusing to replace it", path)
	fd, res, _ := dial(path, PROBE_MS)
	switch res {
	case .Connected:
		posix.close(fd)
		return fmt.tprintf("another app is already controlled through %s (pass --control PATH)", path)
	case .Timeout:
		return fmt.tprintf("%s belongs to an app that does not answer; not replacing it (pass --control PATH)", path)
	case .Refused:
		if posix.unlink(cpath) != .OK do return fmt.tprintf("cannot remove the stale socket %s: %s", path, posix.strerror())
	case .Gone:
	case .Failed:
		return fmt.tprintf("cannot tell whether %s is in use: %s", path, posix.strerror())
	}
	return ""
}

@(private)
control_close :: proc(ui: ^UI) {
	s := &ui.control
	if !s.active do return
	for &cl in s.clients do close_client(&cl)
	// Unlink under the path's lock and while still listening, so nobody can
	// have taken the path for a dead socket; and only if it is still our file.
	if lock, locked := lock_path(s.path, LOCK_MS); locked {
		unlink_if_same(s.path, s.sock_dev, s.sock_ino)
		unlock_path(&lock)
	}
	posix.close(posix.FD(s.fd))
	if s.wakes do for end in s.wake_pipe do posix.close(posix.FD(end))
	delete(s.clients)
	delete(s.path, ui.allocator)
	s^ = {}
}

// Ends the poll() a windowless app sleeps in (control_io), from any thread. A
// pipe too full for another byte ends it as well.
@(private)
control_wake :: proc(ui: ^UI) {
	s := &ui.control
	if !s.wakes do return
	poke := [1]u8{1}
	posix.write(posix.FD(s.wake_pipe[1]), raw_data(poke[:]), 1)
}

// Waits up to `timeout_ms` (-1 = forever) for socket activity or a
// `control_wake`, then accepts clients, reads their command lines and writes
// queued replies.
@(private)
control_io :: proc(ui: ^UI, timeout_ms: int) {
	s := &ui.control
	if !s.active do return
	control_reap(ui)
	fds := make([dynamic]posix.pollfd, 0, len(s.clients) + 2, context.temp_allocator)
	control_pollfds(ui, &fds)
	// The accessibility bus wakes a windowless app too (a11y_atspi.odin).
	when ODIN_OS == .Linux {
		if fd, events, ok := a11y_backend_pollfd(ui); ok do append(&fds, posix.pollfd{fd = fd, events = events})
	}
	wake_at := len(fds)
	if s.wakes do append(&fds, posix.pollfd{fd = posix.FD(s.wake_pipe[0]), events = {.IN}})
	if posix.poll(raw_data(fds), posix.nfds_t(len(fds)), c.int(timeout_ms)) <= 0 do return
	if s.wakes && .IN in fds[wake_at].revents {
		buf: [64]u8
		for posix.read(posix.FD(s.wake_pipe[0]), raw_data(buf[:]), len(buf)) > 0 {}
	}

	for &cl, k in s.clients {
		rev := fds[k + 1].revents
		if !cl.eof && !cl.closed && (.IN in rev || .HUP in rev) do client_read(&cl)
		if .ERR in rev || .NVAL in rev do cl.closed = true
		if !cl.closed && (.OUT in rev || .HUP in rev) do client_flush(&cl)
	}

	control_reap(ui) // peers that left do not count against the cap below
	if .IN in fds[0].revents {
		// A bounded number per call: a flood of connections cannot hold the
		// UI thread here, and the rest is still pending for the next poll.
		for _ in 0 ..< MAX_ACCEPT {
			fd := posix.accept(posix.FD(s.fd), nil, nil)
			if fd < 0 do break
			set_nonblocking(fd)
			no_sigpipe(fd)
			// Between bind and chmod the socket path was open to others, and
			// `--control PATH` may sit in a directory they can reach: only
			// this user's own processes get to drive the app (the commands
			// read and write files).
			if len(s.clients) >= MAX_CLIENTS || !peer_is_me(fd) {
				posix.close(fd)
				continue
			}
			id := FIRST_CLIENT + Origin(s.next_client)
			s.next_client += 1
			append(&s.clients, Client{id = id, fd = i32(fd), inbuf = make([dynamic]u8, ui.allocator), outbuf = make([dynamic]u8, ui.allocator)})
		}
	}

	control_reap(ui)
}

@(private)
MAX_ACCEPT :: 16

// What the control socket waits on: the listener, then each client
// (`client_pollfd`), in order.
@(private)
control_pollfds :: proc(ui: ^UI, fds: ^[dynamic]posix.pollfd) {
	s := &ui.control
	if !s.active do return
	append(fds, posix.pollfd{fd = posix.FD(s.fd), events = {.IN}})
	for cl in s.clients do append(fds, client_pollfd(cl))
}

// Reads what the client has sent, up to MAX_INBUF unread bytes (the rest
// stays in the kernel's buffer, which holds the peer back). A line over
// MAX_LINE drops the client.
@(private)
client_read :: proc(cl: ^Client) {
	buf: [64 * 1024]u8
	for len(cl.inbuf) < MAX_INBUF {
		n := posix.recv(posix.FD(cl.fd), raw_data(buf[:]), len(buf), {})
		if n > 0 {
			if !line_fits(cl, buf[:n]) {
				cl.closed = true
				return
			}
			append(&cl.inbuf, ..buf[:n])
			continue
		}
		if n == 0 {
			// The peer is done sending: the lines it finished still
			// run, a half-written last one never will.
			cl.eof = true
			keep := 0
			#reverse for b, i in cl.inbuf {
				if b == '\n' {
					keep = i + 1
					break
				}
			}
			resize(&cl.inbuf, keep)
		} else if !would_block() {
			cl.closed = true
		}
		return
	}
}

// What to wait for on a client: replies it can take, and commands while it is
// still sending. A client that is done sending and has nothing queued waits
// for nothing (a negative descriptor is ignored by poll): polling it would
// report the hangup again and again. One whose unread commands fill its
// buffer is not read until they ran.
@(private)
client_pollfd :: proc(cl: Client) -> posix.pollfd {
	ev: posix.Poll_Event
	if !cl.eof && !cl.closed && len(cl.inbuf) < MAX_INBUF do ev += {.IN}
	if len(cl.outbuf) > 0 && !cl.closed do ev += {.OUT}
	if ev == {} do return posix.pollfd{fd = -1}
	return posix.pollfd{fd = posix.FD(cl.fd), events = ev}
}

// Closes clients that have nothing left to do: connections that failed, and
// ones whose peer is done sending once every command it sent has run and its
// replies (also deferred ones, see `finish_pending`) were written. Replies
// find their client by id, so one retired early just loses them. The window's
// watcher is held out of poll() while their sockets close.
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
			for p in ui.pending do if p.origin == cl.id do awaited = true
			if awaited do continue
		}
		if !held {
			watcher_hold(ui)
			held = true
		}
		close_client(cl)
		ordered_remove(&s.clients, k)
	}
}

// Real-time ms until the first stalled client is due to be dropped (at least
// 1), -1 when none is stalled: an idle app wakes for it, or the client would
// hold its slot until some other socket event came.
@(private)
control_next_ms :: proc(ui: ^UI) -> i64 {
	s := &ui.control
	stall := s.stall_ms if s.stall_ms != 0 else STALL_MS
	now := monotonic_ms()
	next: i64 = -1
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
		n := posix.send(posix.FD(cl.fd), raw_data(cl.outbuf), len(cl.outbuf), {.NOSIGNAL})
		if n > 0 {
			remove_range(&cl.outbuf, 0, int(n))
			cl.stalled = 0
			continue
		}
		if n < 0 && would_block() {
			if cl.stalled == 0 do cl.stalled = monotonic_ms()
			return
		}
		// The peer can't be written to any more (it is gone). Commands it sent
		// before still run; their replies have nowhere to go.
		cl.mute = true
		clear(&cl.outbuf)
	}
	cl.stalled = 0
}

@(private)
close_client :: proc(cl: ^Client) {
	posix.close(posix.FD(cl.fd))
	delete(cl.inbuf)
	delete(cl.outbuf)
}

#+build linux, darwin, freebsd, openbsd, netbsd
package skald

import "core:c"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import "core:time"

@(private)
CONTROL_SUPPORTED :: true

// The directory of the default sockets, private to this user:
// $XDG_RUNTIME_DIR/skald, or without it <$TMPDIR | /tmp>/skald-<uid>. It is
// created 0700 and checked before use (`private_dir`).
@(private)
control_dir :: proc() -> string {
	if dir := os.get_env("XDG_RUNTIME_DIR", context.temp_allocator); dir != "" do return fmt.tprintf("%s/skald", strings.trim_right(dir, "/"))
	dir := strings.trim_right(os.get_env("TMPDIR", context.temp_allocator), "/")
	if dir == "" do dir = "/tmp"
	return fmt.tprintf("%s/skald-%d", dir, posix.geteuid())
}

@(private)
cstr :: proc(s: string) -> cstring {
	return strings.clone_to_cstring(s, context.temp_allocator)
}

// `dir` exists, is a real directory (not a link) of this user and closed to
// everyone else; "" when it is, else why not. With `create` a missing one is
// made 0700 first. Nothing is trusted that another account could have put
// there: the socket's own mode protects the socket, but a directory someone
// else owns could swap, hide or fake it.
private_dir :: proc(dir: string, create: bool) -> string {
	cdir := cstr(dir)
	if create && posix.mkdir(cdir, {.IRUSR, .IWUSR, .IXUSR}) == .OK {
		// Created by us: umask may have taken bits away.
		if posix.chmod(cdir, {.IRUSR, .IWUSR, .IXUSR}) != .OK do return fmt.tprintf("cannot set the mode of %s: %s", dir, posix.strerror())
	} else if create && posix.errno() != .EEXIST {
		return fmt.tprintf("cannot create %s: %s", dir, posix.strerror())
	}
	st: posix.stat_t
	if posix.lstat(cdir, &st) != .OK do return fmt.tprintf("cannot use %s: %s", dir, posix.strerror())
	if !posix.S_ISDIR(st.st_mode) do return fmt.tprintf("%s is not a directory (a link?); refusing to use it", dir)
	if st.st_uid != posix.geteuid() do return fmt.tprintf("%s belongs to another user (uid %d); refusing to use it", dir, st.st_uid)
	if st.st_mode & {.IRGRP, .IWGRP, .IXGRP, .IROTH, .IWOTH, .IXOTH} != {} do return fmt.tprintf("%s is accessible to other users; refusing to use it (chmod 700 it)", dir)
	return ""
}

// This process's socket: <control dir>/<program>-<pid>.sock
@(private)
default_control_path :: proc() -> string {
	return fmt.tprintf("%s/%s-%d.sock", control_dir(), program_name(), posix.getpid())
}

// A running instance of this program that listens on its default socket.
Instance :: struct {
	pid:  int,
	path: string,
	busy: bool, // connecting timed out: running, but not answering now
}

// How long discovery waits for one socket to accept before calling the app
// busy, and how long startup and shutdown wait for another process that is
// reaping or opening the same path.
@(private)
PROBE_MS :: 1000
@(private)
LOCK_MS :: 2000

// Running instances of this program, found by their sockets. Sockets nobody
// listens on any more (the app crashed) are removed on the way. With
// `only_pid` just that instance's entry is looked at. `err` says why the
// socket directory cannot be used.
@(private)
find_instances :: proc(only_pid := 0) -> (instances: []Instance, err: string) {
	dir := control_dir()
	if os.exists(dir) {
		if err = private_dir(dir, false); err != "" do return nil, err
	}
	return scan_instances(dir, program_name(), only_pid, PROBE_MS), ""
}

// `find_instances` in `dir` for sockets named <program>-<pid>.sock. Only
// sockets of this user are looked at; anything else is left alone.
scan_instances :: proc(dir, program: string, only_pid: int, probe_ms: int) -> []Instance {
	prefix := strings.concatenate({program, "-"}, context.temp_allocator)
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil do return nil
	out := make([dynamic]Instance, context.temp_allocator)
	for e in entries {
		if !strings.has_prefix(e.name, prefix) || !strings.has_suffix(e.name, ".sock") do continue
		pid, ok := strconv.parse_int(e.name[len(prefix):len(e.name) - len(".sock")])
		if !ok || (only_pid != 0 && pid != only_pid) do continue
		path := fmt.tprintf("%s/%s", dir, e.name)
		st, is_ours := own_socket(path)
		if !is_ours do continue
		fd, res, _ := dial(path, probe_ms)
		switch res {
		case .Connected:
			mine := peer_is_me(fd)
			posix.close(fd)
			if mine do append(&out, Instance{pid, path, false})
		case .Timeout:
			append(&out, Instance{pid, path, true})
		case .Refused:
			reap_stale(path, st, probe_ms)
		case .Gone, .Failed:
		}
	}
	return out[:]
}

// `path` is a socket owned by this user (lstat, no links followed).
@(private)
own_socket :: proc(path: string) -> (st: posix.stat_t, ok: bool) {
	if posix.lstat(cstr(path), &st) != .OK do return {}, false
	return st, posix.S_ISSOCK(st.st_mode) && st.st_uid == posix.geteuid()
}

// Removes the socket at `path` if it is still the stale one `seen` (no
// listener). Under the path's lock, which every opener holds from before
// its bind until it listens: a socket that was just bound refuses
// connections too, and must not be taken for a dead one.
@(private)
reap_stale :: proc(path: string, seen: posix.stat_t, probe_ms: int) -> bool {
	lock, locked := lock_path(path, 0)
	if !locked do return false // someone is opening or closing it right now
	defer unlock_path(&lock)
	now, ours := own_socket(path)
	if !ours || now.st_dev != seen.st_dev || now.st_ino != seen.st_ino do return false
	fd, res, _ := dial(path, probe_ms)
	if res == .Connected do posix.close(fd)
	if res != .Refused do return false
	return posix.unlink(cstr(path)) == .OK
}

// What the lock file of a path protects: no two processes open, reap or
// close the same socket path at once. flock is per open file, so it also
// separates two apps of one process.
@(private)
Path_Lock :: struct {
	fd:   posix.FD,
	path: cstring,
}

foreign import libc "system:c"

@(private)
foreign libc {
	@(link_name = "flock") c_flock :: proc(fd: c.int, op: c.int) -> c.int ---
}

@(private)
LOCK_EX :: 2
@(private)
LOCK_NB :: 4

// Takes the lock of socket `path`, waiting up to `wait_ms`. The lock file
// (<path>.lock) is removed on release, so after locking it must still be the
// file at the path: else its holder released it between our open and lock.
@(private)
lock_path :: proc(path: string, wait_ms: int) -> (lock: Path_Lock, ok: bool) {
	lp := cstr(strings.concatenate({path, ".lock"}, context.temp_allocator))
	deadline := monotonic_ms() + i64(wait_ms)
	for {
		fd := posix.open(lp, {.CREAT, .RDWR, .NOFOLLOW, .CLOEXEC}, {.IRUSR, .IWUSR})
		if fd < 0 do return {}, false
		if c_flock(c.int(fd), LOCK_EX | LOCK_NB) == 0 {
			held, linked: posix.stat_t
			if posix.fstat(fd, &held) == .OK && posix.lstat(lp, &linked) == .OK && held.st_ino == linked.st_ino && held.st_dev == linked.st_dev {
				return {fd, lp}, true
			}
			posix.close(fd)
			// The holder released it between our open and lock: try again,
			// within the deadline (a wait of 0 tries once more, not forever).
			if monotonic_ms() >= deadline do return {}, false
			continue
		}
		posix.close(fd)
		if monotonic_ms() >= deadline do return {}, false
		sleep_ms(2)
	}
}

@(private)
unlock_path :: proc(lock: ^Path_Lock) {
	posix.unlink(lock.path)
	posix.close(lock.fd)
}

// Removes the file at `path` only while it is still the socket `dev`/`ino`.
@(private)
unlink_if_same :: proc(path: string, dev, ino: u64) -> bool {
	st, ok := own_socket(path)
	if !ok || u64(st.st_dev) != dev || u64(st.st_ino) != ino do return false
	return posix.unlink(cstr(path)) == .OK
}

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
	delete(s.clients)
	delete(s.path, ui.allocator)
	s^ = {}
}

// Waits up to `timeout_ms` (-1 = forever) for socket activity, then accepts
// clients, reads their command lines and writes queued replies.
@(private)
control_io :: proc(ui: ^UI, timeout_ms: int) {
	s := &ui.control
	if !s.active do return
	control_reap(ui)
	fds := make([dynamic]posix.pollfd, 0, len(s.clients) + 1, context.temp_allocator)
	append(&fds, posix.pollfd{fd = posix.FD(s.fd), events = {.IN}})
	for cl in s.clients do append(&fds, client_pollfd(cl))
	// The accessibility bus wakes a windowless app too (a11y_atspi.odin).
	when ODIN_OS == .Linux {
		if fd, events, ok := a11y_backend_pollfd(ui); ok do append(&fds, posix.pollfd{fd = fd, events = events})
	}
	if posix.poll(raw_data(fds), posix.nfds_t(len(fds)), c.int(timeout_ms)) <= 0 do return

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
// find their client by id, so one retired early just loses them.
@(private)
control_reap :: proc(ui: ^UI) {
	s := &ui.control
	now := monotonic_ms()
	stall := s.stall_ms if s.stall_ms != 0 else STALL_MS
	for k := len(s.clients) - 1; k >= 0; k -= 1 {
		cl := &s.clients[k]
		if cl.stalled != 0 && now - cl.stalled > stall do cl.closed = true // it never reads its replies
		if !cl.closed {
			if !cl.eof || len(cl.inbuf) > 0 || len(cl.outbuf) > 0 do continue
			awaited := false
			for p in ui.pending do if p.origin == cl.id do awaited = true
			if awaited do continue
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

// While a window is open the main thread sleeps in SDL_WaitEvent, so a helper
// thread waits on the sockets and wakes it with `wake` when one is ready. The
// thread then waits until the main thread has handled the sockets
// (`control_wake`) and picks up the new set of descriptors. `wake` may not
// get through (SDL's event queue is full): the thread asks again, every
// WAKE_RETRY, until the main thread answers.
@(private)
Control_Watcher :: struct {
	thread: ^thread.Thread,
	mutex:  sync.Mutex,
	resume: sync.Sema,
	fds:    [dynamic]posix.pollfd, // guarded by mutex
	pipe:   [2]posix.FD,           // written to make the thread re-read `fds`
	stop:   bool,
	parked: bool, // the thread waits for the main thread's answer: `control_wake` posts `resume` once for it
	wake:   proc "contextless" (data: rawptr),
	data:   rawptr,
}

@(private)
WAKE_RETRY :: 50 * time.Millisecond

@(private)
control_watch_start :: proc(ui: ^UI, wake: proc "contextless" (data: rawptr), data: rawptr) {
	if !ui.control.active do return
	w := new(Control_Watcher, ui.allocator)
	w.fds = make([dynamic]posix.pollfd, ui.allocator)
	w.wake, w.data = wake, data
	if posix.pipe(&w.pipe) != .OK {
		fmt.eprintfln("skald: pipe(): %s", posix.strerror())
		free(w, ui.allocator)
		return
	}
	set_nonblocking(w.pipe[0])
	set_nonblocking(w.pipe[1])
	ui.control.watcher = w
	watcher_set_fds(ui)
	w.thread = thread.create_and_start_with_poly_data(w, watcher_run)
}

@(private)
control_watch_stop :: proc(ui: ^UI) {
	w := ui.control.watcher
	if w == nil do return
	sync.atomic_store(&w.stop, true)
	poke := [1]u8{1}
	posix.write(w.pipe[1], raw_data(poke[:]), 1)
	sync.sema_post(&w.resume)
	thread.join(w.thread)
	thread.destroy(w.thread)
	posix.close(w.pipe[0])
	posix.close(w.pipe[1])
	delete(w.fds)
	free(w, ui.allocator)
	ui.control.watcher = nil
}

// Main thread, after the watcher's wake-up: handle the sockets, then let the
// watcher wait again on the updated descriptors. (A wake-up asked for twice
// is handled twice, and answered once.)
@(private)
control_wake :: proc(ui: ^UI) {
	w := ui.control.watcher
	if w == nil do return
	control_io(ui, 0)
	watcher_set_fds(ui)
	if sync.atomic_exchange(&w.parked, false) do sync.sema_post(&w.resume)
}

// Makes the watcher re-read the descriptors (e.g. to wait for a client to
// become writable after a large reply).
@(private)
control_poke :: proc(ui: ^UI) {
	w := ui.control.watcher
	if w == nil do return
	watcher_set_fds(ui)
	poke := [1]u8{1}
	posix.write(w.pipe[1], raw_data(poke[:]), 1)
}

@(private)
watcher_set_fds :: proc(ui: ^UI) {
	w := ui.control.watcher
	s := &ui.control
	sync.mutex_lock(&w.mutex)
	defer sync.mutex_unlock(&w.mutex)
	clear(&w.fds)
	append(&w.fds, posix.pollfd{fd = posix.FD(s.fd), events = {.IN}})
	for cl in s.clients do append(&w.fds, client_pollfd(cl))
}

@(private)
watcher_run :: proc(w: ^Control_Watcher) {
	local := make([dynamic]posix.pollfd)
	defer delete(local)
	for !sync.atomic_load(&w.stop) {
		clear(&local)
		sync.mutex_lock(&w.mutex)
		append(&local, ..w.fds[:])
		sync.mutex_unlock(&w.mutex)
		append(&local, posix.pollfd{fd = w.pipe[0], events = {.IN}})

		if posix.poll(raw_data(local), posix.nfds_t(len(local)), -1) <= 0 do continue
		if sync.atomic_load(&w.stop) do break
		if .IN in local[len(local) - 1].revents {
			buf: [64]u8
			for posix.read(w.pipe[0], raw_data(buf[:]), len(buf)) > 0 {}
		}
		ready := false
		for p in local[:len(local) - 1] {
			if p.revents != {} {
				ready = true
				break
			}
		}
		if ready {
			sync.atomic_store(&w.parked, true)
			w.wake(w.data)
			for !sync.sema_wait_with_timeout(&w.resume, WAKE_RETRY) {
				if sync.atomic_load(&w.stop) do break
				w.wake(w.data)
			}
		}
	}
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

@(private)
would_block :: proc() -> bool {
	e := posix.errno()
	return e == .EAGAIN || e == .EWOULDBLOCK || e == .EINTR
}

@(private)
set_nonblocking :: proc(fd: posix.FD) {
	flags := posix.fcntl(fd, .GETFL)
	posix.fcntl(fd, .SETFL, flags | transmute(c.int)posix.O_Flags{.NONBLOCK})
	posix.fcntl(fd, .SETFD, c.int(1)) // FD_CLOEXEC
}

// A send to a connected socket whose peer is gone fails with EPIPE instead of
// killing the process with SIGPIPE. Each send asks for that (MSG_NOSIGNAL),
// which older macOS releases do not know; there the socket's SO_NOSIGPIPE
// does it (every release has it).
@(private)
no_sigpipe :: proc(fd: posix.FD) {
	when ODIN_OS == .Darwin {
		SO_NOSIGPIPE :: 0x1022
		on: c.int = 1
		posix.setsockopt(fd, posix.SOL_SOCKET, posix.Sock_Option(SO_NOSIGPIPE), &on, size_of(on))
	}
}

@(private)
socket_address :: proc(path: string) -> (addr: posix.sockaddr_un, ok: bool) {
	if len(path) >= len(addr.sun_path) do return {}, false
	addr.sun_family = .UNIX
	for i in 0 ..< len(path) do addr.sun_path[i] = c.char(path[i])
	when ODIN_OS != .Linux do addr.sun_len = u8(size_of(addr))
	return addr, true
}

@(private)
monotonic_ms :: proc() -> i64 {
	ts: posix.timespec
	posix.clock_gettime(.MONOTONIC, &ts)
	return i64(ts.tv_sec) * 1000 + i64(ts.tv_nsec) / 1_000_000
}

@(private)
sleep_ms :: proc(ms: int) {
	time.sleep(time.Duration(ms) * time.Millisecond)
}

// Waits up to `deadline` (monotonic ms) for `fd` to be ready for `events`.
@(private)
wait_fd :: proc(fd: posix.FD, events: posix.Poll_Event, deadline: i64) -> bool {
	for {
		left := deadline - monotonic_ms()
		if left <= 0 do return false
		p := posix.pollfd{fd = fd, events = events}
		n := posix.poll(&p, 1, c.int(min(left, i64(max(c.int)))))
		if n > 0 do return true
		// 0: it timed out (the deadline check above ends it); errno means
		// something only after a failed call.
		if n < 0 && posix.errno() != .EINTR do return false
	}
}

Dial_Result :: enum u8 {
	Connected, // fd is a connection (non-blocking)
	Refused,   // the socket exists and nothing listens: stale
	Timeout,   // it listens but did not accept in time (backlog full, app stuck)
	Gone,      // nothing is at the path
	Failed,    // anything else (permissions, ...): says nothing about liveness
}

// Connects to the socket at `path`, waiting up to `timeout_ms`.
dial :: proc(path: string, timeout_ms: int) -> (fd: posix.FD, res: Dial_Result, err: posix.Errno) {
	addr, ok := socket_address(path)
	if !ok do return -1, .Failed, .ENAMETOOLONG
	fd = posix.socket(.UNIX, .STREAM)
	if fd < 0 do return -1, .Failed, posix.errno()
	set_nonblocking(fd)
	no_sigpipe(fd)
	deadline := monotonic_ms() + i64(timeout_ms)
	e: posix.Errno
	for {
		if posix.connect(fd, (^posix.sockaddr)(&addr), posix.socklen_t(size_of(addr))) == .OK do return fd, .Connected, .NONE
		e = posix.errno()
		if e == .EINTR do continue
		if e == .EINPROGRESS {
			if !wait_fd(fd, {.OUT}, deadline) {
				posix.close(fd)
				return -1, .Timeout, .ETIMEDOUT
			}
			so: c.int
			n := posix.socklen_t(size_of(so))
			if posix.getsockopt(fd, posix.SOL_SOCKET, .ERROR, &so, &n) != .OK do so = c.int(posix.errno())
			if so == 0 do return fd, .Connected, .NONE
			e = posix.Errno(so)
			break
		}
		if e == .EAGAIN || e == .EWOULDBLOCK {
			// A full backlog: the app has not accepted yet.
			if monotonic_ms() >= deadline {
				posix.close(fd)
				return -1, .Timeout, .ETIMEDOUT
			}
			sleep_ms(2)
			continue
		}
		break
	}
	posix.close(fd)
	#partial switch e {
	case .ECONNREFUSED: return -1, .Refused, e
	case .ENOENT, .ENOTDIR: return -1, .Gone, e
	}
	return -1, .Failed, e
}

// The user id of the process at the other end of the connected socket `fd`
// is this user's (SO_PEERCRED, getpeereid): a socket in a directory another
// account controls could be theirs.
@(private)
peer_is_me :: proc(fd: posix.FD) -> bool {
	when ODIN_OS == .Linux {
		Ucred :: struct {
			pid: c.int,
			uid: c.uint,
			gid: c.uint,
		}
		SO_PEERCRED :: 17 // the same on every architecture Odin supports
		cred: Ucred
		n := posix.socklen_t(size_of(cred))
		if posix.getsockopt(fd, posix.SOL_SOCKET, posix.Sock_Option(SO_PEERCRED), &cred, &n) != .OK do return false
		return posix.uid_t(cred.uid) == posix.geteuid()
	} else {
		uid: posix.uid_t
		gid: posix.gid_t
		if getpeereid(c.int(fd), &uid, &gid) != 0 do return false
		return uid == posix.geteuid()
	}
}

when ODIN_OS != .Linux {
	@(private)
	foreign libc {
		getpeereid :: proc(fd: c.int, euid: ^posix.uid_t, egid: ^posix.gid_t) -> c.int ---
	}
}

// Client side: a connection to an app's socket.
Connection :: struct {
	fd:      posix.FD,
	pending: [dynamic]u8,
}

// Connects to the app at `path` and checks that it is one of this user's
// processes. Waits up to `timeout_ms`.
connect_control :: proc(path: string, timeout_ms: int) -> (conn: Connection, err: string) {
	fd, res, e := dial(path, timeout_ms)
	switch res {
	case .Connected:
		if !peer_is_me(fd) {
			posix.close(fd)
			return {}, fmt.tprintf("%s is served by a process of another user; refusing to talk to it", path)
		}
		return Connection{fd = fd, pending = make([dynamic]u8, context.temp_allocator)}, ""
	case .Timeout:
		return {}, fmt.tprintf("timed out after %d s connecting to %s (the app is paused or busy)", (timeout_ms + 999) / 1000, path)
	case .Refused:
		return {}, fmt.tprintf("%s is stale: no app listens on it (it crashed?)", path)
	case .Gone, .Failed:
	}
	return {}, fmt.tprintf("cannot connect to %s: %s (is the app running, without --no-control?)", path, posix.strerror(e))
}

disconnect :: proc(conn: ^Connection) {
	posix.close(conn.fd)
}

// Sends one command line and returns the reply line. Sending and the wait
// for the reply together get `timeout_ms`.
round_trip :: proc(conn: ^Connection, line: string, timeout_ms: int) -> (string, string) {
	deadline := monotonic_ms() + i64(timeout_ms)
	secs := (timeout_ms + 999) / 1000
	out := strings.concatenate({line, "\n"}, context.temp_allocator)
	sent: int
	for sent < len(out) {
		remaining := out[sent:]
		n := posix.send(conn.fd, raw_data(remaining), c.size_t(len(remaining)), {.NOSIGNAL})
		if n > 0 {
			sent += int(n)
			continue
		}
		if n < 0 && would_block() {
			if !wait_fd(conn.fd, {.OUT}, deadline) do return "", fmt.tprintf("timed out after %d s sending the command (the app is paused or busy)", secs)
			continue
		}
		return "", fmt.tprintf("send failed: %s", posix.strerror())
	}
	for {
		for b, k in conn.pending {
			if b == '\n' {
				reply := strings.clone(string(conn.pending[:k]), context.temp_allocator)
				remove_range(&conn.pending, 0, k + 1)
				return reply, ""
			}
		}
		buf: [64 * 1024]u8
		n := posix.recv(conn.fd, raw_data(buf[:]), len(buf), {})
		if n > 0 {
			append(&conn.pending, ..buf[:n])
			continue
		}
		if n < 0 && would_block() {
			if !wait_fd(conn.fd, {.IN}, deadline) do return "", fmt.tprintf("no reply within %d s (the app is paused or busy)", secs)
			continue
		}
		return "", "connection closed before a reply"
	}
}

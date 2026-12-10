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

@(private)
CONTROL_SUPPORTED :: true

// <$XDG_RUNTIME_DIR | $TMPDIR | /tmp>/skald
@(private)
control_dir :: proc() -> string {
	dir := os.get_env("XDG_RUNTIME_DIR", context.temp_allocator)
	if dir == "" do dir = strings.trim_right(os.get_env("TMPDIR", context.temp_allocator), "/")
	if dir == "" do dir = "/tmp"
	return fmt.tprintf("%s/skald", dir)
}

@(private)
program_name :: proc() -> string {
	return os.stem(os.args[0]) if len(os.args) > 0 else "app"
}

// This process's socket: <control dir>/<program>-<pid>.sock
@(private)
default_control_path :: proc() -> string {
	return fmt.tprintf("%s/%s-%d.sock", control_dir(), program_name(), posix.getpid())
}

// A running instance of this program that listens on its default socket.
@(private)
Instance :: struct {
	pid:  int,
	path: string,
}

// Running instances of this program, found by their sockets. Sockets nobody
// listens on any more (the app crashed) are removed on the way.
@(private)
find_instances :: proc() -> []Instance {
	dir := control_dir()
	prefix := strings.concatenate({program_name(), "-"}, context.temp_allocator)
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil do return nil
	out := make([dynamic]Instance, context.temp_allocator)
	for e in entries {
		if !strings.has_prefix(e.name, prefix) || !strings.has_suffix(e.name, ".sock") do continue
		pid, ok := strconv.parse_int(e.name[len(prefix):len(e.name) - len(".sock")])
		if !ok do continue
		path := fmt.tprintf("%s/%s", dir, e.name)
		if fd, live := dial(path); live {
			posix.close(fd)
			append(&out, Instance{pid, path})
		} else {
			posix.unlink(strings.clone_to_cstring(path, context.temp_allocator))
		}
	}
	return out[:]
}

// Listens on the Unix socket at `path`, which must not be in use by a live app.
@(private)
control_open :: proc(ui: ^UI, path: string) -> bool {
	addr, ok := socket_address(path)
	if !ok {
		fmt.eprintfln("skald: socket path too long: %s", path)
		return false
	}
	if fd, live := dial(path); live {
		posix.close(fd)
		fmt.eprintfln("skald: another app is already controlled through %s (pass --control PATH)", path)
		return false
	}
	if dir := os.dir(path); dir != "" {
		posix.mkdir(strings.clone_to_cstring(dir, context.temp_allocator), {.IRUSR, .IWUSR, .IXUSR})
	}
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	posix.unlink(cpath)

	fd := posix.socket(.UNIX, .STREAM)
	if fd < 0 {
		fmt.eprintfln("skald: socket(): %s", posix.strerror())
		return false
	}
	// Readable and writable by this user only: only you can drive the app.
	// chmod after bind, not umask around it: umask is process-wide and would
	// strip permissions from files other threads create meanwhile. Until the
	// chmod the socket has the default mode, which (umask 022) already denies
	// others the write permission connecting needs.
	bound := posix.bind(fd, (^posix.sockaddr)(&addr), posix.socklen_t(size_of(addr))) == .OK
	if bound do posix.chmod(cpath, {.IRUSR, .IWUSR})
	if !bound || posix.listen(fd, 8) != .OK {
		fmt.eprintfln("skald: cannot listen on %s: %s", path, posix.strerror())
		posix.close(fd)
		return false
	}
	set_nonblocking(fd)

	s := &ui.control
	s.active = true
	s.fd = i32(fd)
	s.path = clone(path, ui.allocator)
	s.clients = make([dynamic]Client, ui.allocator)
	return true
}

@(private)
control_close :: proc(ui: ^UI) {
	s := &ui.control
	if !s.active do return
	for &cl in s.clients do close_client(&cl)
	posix.close(posix.FD(s.fd))
	posix.unlink(strings.clone_to_cstring(s.path, context.temp_allocator))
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
		if !cl.eof && !cl.closed && (.IN in rev || .HUP in rev) {
			buf: [64 * 1024]u8
			for {
				n := posix.recv(posix.FD(cl.fd), raw_data(buf[:]), len(buf), {})
				if n > 0 {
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
				break
			}
		}
		if .ERR in rev || .NVAL in rev do cl.closed = true
		if !cl.closed && (.OUT in rev || .HUP in rev) do client_flush(&cl)
	}

	if .IN in fds[0].revents {
		for {
			fd := posix.accept(posix.FD(s.fd), nil, nil)
			if fd < 0 do break
			set_nonblocking(fd)
			id := FIRST_CLIENT + Origin(s.next_client)
			s.next_client += 1
			append(&s.clients, Client{id = id, fd = i32(fd), inbuf = make([dynamic]u8, ui.allocator), outbuf = make([dynamic]u8, ui.allocator)})
		}
	}

	control_reap(ui)
}

// What to wait for on a client: replies it can take, and commands while it is
// still sending. A client that is done sending and has nothing queued waits
// for nothing (a negative descriptor is ignored by poll): polling it would
// report the hangup again and again.
@(private)
client_pollfd :: proc(cl: Client) -> posix.pollfd {
	ev: posix.Poll_Event
	if !cl.eof && !cl.closed do ev += {.IN}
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
	for k := len(s.clients) - 1; k >= 0; k -= 1 {
		cl := &s.clients[k]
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

// While a window is open the main thread sleeps in SDL_WaitEvent, so a helper
// thread waits on the sockets and wakes it with `wake` when one is ready. The
// thread then waits until the main thread has handled the sockets
// (`control_wake`) and picks up the new set of descriptors.
@(private)
Control_Watcher :: struct {
	thread: ^thread.Thread,
	mutex:  sync.Mutex,
	resume: sync.Sema,
	fds:    [dynamic]posix.pollfd, // guarded by mutex
	pipe:   [2]posix.FD,           // written to make the thread re-read `fds`
	stop:   bool,
	wake:   proc "contextless" (data: rawptr),
	data:   rawptr,
}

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
// watcher wait again on the updated descriptors.
@(private)
control_wake :: proc(ui: ^UI) {
	w := ui.control.watcher
	if w == nil do return
	control_io(ui, 0)
	watcher_set_fds(ui)
	sync.sema_post(&w.resume)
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
			w.wake(w.data)
			sync.sema_wait(&w.resume)
		}
	}
}

// Writes as much queued output as the socket accepts now.
@(private)
client_flush :: proc(cl: ^Client) {
	for len(cl.outbuf) > 0 && !cl.closed {
		n := posix.send(posix.FD(cl.fd), raw_data(cl.outbuf), len(cl.outbuf), {.NOSIGNAL})
		if n > 0 {
			remove_range(&cl.outbuf, 0, int(n))
			continue
		}
		if n < 0 && would_block() do return
		// The peer can't be written to any more (it is gone). Commands it sent
		// before still run; their replies have nowhere to go.
		cl.mute = true
		clear(&cl.outbuf)
	}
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

@(private)
socket_address :: proc(path: string) -> (addr: posix.sockaddr_un, ok: bool) {
	if len(path) >= len(addr.sun_path) do return {}, false
	addr.sun_family = .UNIX
	for i in 0 ..< len(path) do addr.sun_path[i] = c.char(path[i])
	when ODIN_OS != .Linux do addr.sun_len = u8(size_of(addr))
	return addr, true
}

@(private)
dial :: proc(path: string) -> (posix.FD, bool) {
	addr, ok := socket_address(path)
	if !ok do return 0, false
	fd := posix.socket(.UNIX, .STREAM)
	if fd < 0 do return 0, false
	if posix.connect(fd, (^posix.sockaddr)(&addr), posix.socklen_t(size_of(addr))) != .OK {
		posix.close(fd)
		return 0, false
	}
	return fd, true
}

// Client side: a connection to an app's socket.
@(private)
Connection :: struct {
	fd:      posix.FD,
	pending: [dynamic]u8,
}

@(private)
connect_control :: proc(path: string) -> (conn: Connection, err: string) {
	fd, ok := dial(path)
	if !ok do return {}, fmt.tprintf("cannot connect to %s: %s (is the app running, without --no-control?)", path, posix.strerror())
	return Connection{fd = fd, pending = make([dynamic]u8, context.temp_allocator)}, ""
}

@(private)
disconnect :: proc(conn: ^Connection) {
	posix.close(conn.fd)
}

// Sends one command line and returns the reply line.
@(private)
round_trip :: proc(conn: ^Connection, line: string) -> (string, string) {
	out := strings.concatenate({line, "\n"}, context.temp_allocator)
	sent: int
	for sent < len(out) {
		remaining := out[sent:]
		n := posix.send(conn.fd, raw_data(remaining), c.size_t(len(remaining)), {.NOSIGNAL})
		if n <= 0 do return "", fmt.tprintf("send failed: %s", posix.strerror())
		sent += int(n)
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
		if n <= 0 do return "", "connection closed before a reply"
		append(&conn.pending, ..buf[:n])
	}
}

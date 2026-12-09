#+build linux, darwin, freebsd, openbsd, netbsd
package skald

import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"

// <$XDG_RUNTIME_DIR | $TMPDIR | /tmp>/skald/<program>.sock
@(private)
default_control_path :: proc() -> string {
	dir := os.get_env("XDG_RUNTIME_DIR", context.temp_allocator)
	if dir == "" do dir = strings.trim_right(os.get_env("TMPDIR", context.temp_allocator), "/")
	if dir == "" do dir = "/tmp"
	program := os.stem(os.args[0]) if len(os.args) > 0 else "app"
	return fmt.tprintf("%s/skald/%s.sock", dir, program)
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
	if posix.bind(fd, (^posix.sockaddr)(&addr), posix.socklen_t(size_of(addr))) != .OK || posix.listen(fd, 8) != .OK {
		fmt.eprintfln("skald: cannot listen on %s: %s", path, posix.strerror())
		posix.close(fd)
		return false
	}
	posix.chmod(cpath, {.IRUSR, .IWUSR}) // only this user may drive the app
	set_nonblocking(fd)

	s := &ui.control
	s.active = true
	s.fd = i32(fd)
	s.path = clone(path, ui.allocator)
	s.clients = make([dynamic]Client, ui.allocator)
	if !ui.config.quiet do fmt.eprintfln("skald: control socket %s", path)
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
	fds := make([dynamic]posix.pollfd, 0, len(s.clients) + 1, context.temp_allocator)
	append(&fds, posix.pollfd{fd = posix.FD(s.fd), events = {.IN}})
	for cl in s.clients {
		ev: posix.Poll_Event = {.IN}
		if len(cl.outbuf) > 0 do ev += {.OUT}
		append(&fds, posix.pollfd{fd = posix.FD(cl.fd), events = ev})
	}
	if posix.poll(raw_data(fds), posix.nfds_t(len(fds)), c.int(timeout_ms)) <= 0 do return

	for &cl, k in s.clients {
		rev := fds[k + 1].revents
		if .IN in rev || .HUP in rev {
			buf: [64 * 1024]u8
			for {
				n := posix.recv(posix.FD(cl.fd), raw_data(buf[:]), len(buf), {})
				if n > 0 {
					append(&cl.inbuf, ..buf[:n])
					continue
				}
				if n == 0 || !would_block() do cl.closed = true
				break
			}
		}
		if .ERR in rev || .NVAL in rev do cl.closed = true
		if .OUT in rev do client_flush(&cl)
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

	// Drop closed clients once their remaining lines were read.
	for k := len(s.clients) - 1; k >= 0; k -= 1 {
		cl := &s.clients[k]
		if cl.closed && len(cl.inbuf) == 0 {
			close_client(cl)
			ordered_remove(&s.clients, k)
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
		cl.closed = true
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
	if !ok do return {}, fmt.tprintf("cannot connect to %s: %s (is the app running with --control or serve?)", path, posix.strerror())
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

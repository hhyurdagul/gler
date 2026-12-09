#+build linux, darwin, freebsd, openbsd, netbsd
package skald

import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"

// Opens the Unix socket: Config.socket_path, else $SKALD_SOCKET, else
// <$XDG_RUNTIME_DIR | $TMPDIR | /tmp>/skald/<program>-<pid>.sock.
@(private)
server_open :: proc(ui: ^UI) -> bool {
	path := ui.config.socket_path
	if path == "" do path = os.get_env("SKALD_SOCKET", context.temp_allocator)
	if path == "" {
		dir := os.get_env("XDG_RUNTIME_DIR", context.temp_allocator)
		if dir == "" do dir = strings.trim_right(os.get_env("TMPDIR", context.temp_allocator), "/")
		if dir == "" do dir = "/tmp"
		dir = strings.concatenate({dir, "/skald"}, context.temp_allocator)
		posix.mkdir(strings.clone_to_cstring(dir, context.temp_allocator), {.IRUSR, .IWUSR, .IXUSR})
		program := os.stem(os.args[0]) if len(os.args) > 0 else "app"
		path = fmt.tprintf("%s/%s-%d.sock", dir, program, posix.getpid())
	}

	addr: posix.sockaddr_un
	if len(path) >= len(addr.sun_path) {
		fmt.eprintfln("skald: socket path too long: %s", path)
		return false
	}
	addr.sun_family = .UNIX
	for i in 0 ..< len(path) do addr.sun_path[i] = c.char(path[i])
	when ODIN_OS != .Linux do addr.sun_len = u8(size_of(addr))

	fd := posix.socket(.UNIX, .STREAM)
	if fd < 0 {
		fmt.eprintfln("skald: socket(): %s", posix.strerror())
		return false
	}
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	posix.unlink(cpath)
	if posix.bind(fd, (^posix.sockaddr)(&addr), posix.socklen_t(size_of(addr))) != .OK || posix.listen(fd, 8) != .OK {
		fmt.eprintfln("skald: cannot listen on %s: %s", path, posix.strerror())
		posix.close(fd)
		return false
	}
	set_nonblocking(fd)

	s := &ui.server
	s.active = true
	s.listen = i32(fd)
	s.path = clone(path, ui.allocator)
	s.clients = make([dynamic]Client, ui.allocator)
	s.pending = make([dynamic]Pending, ui.allocator)
	if !ui.config.quiet do fmt.eprintfln("skald: agent socket %s", path)
	return true
}

@(private)
server_close :: proc(ui: ^UI) {
	s := &ui.server
	if !s.active do return
	for &c in s.clients do close_client(&c)
	for &p in s.pending do free_pending(ui, &p)
	posix.close(posix.FD(s.listen))
	posix.unlink(strings.clone_to_cstring(s.path, context.temp_allocator))
	delete(s.clients)
	delete(s.pending)
	delete(s.path, ui.allocator)
	s^ = {}
}

// Waits up to `timeout_ms` (-1 = forever) for socket activity, then accepts
// clients, reads requests into their buffers and writes queued replies.
@(private)
server_io :: proc(ui: ^UI, timeout_ms: int) {
	s := &ui.server
	if !s.active do return
	fds := make([dynamic]posix.pollfd, 0, len(s.clients) + 1, context.temp_allocator)
	append(&fds, posix.pollfd{fd = posix.FD(s.listen), events = {.IN}})
	for c in s.clients {
		ev: posix.Poll_Event = {.IN}
		if len(c.outbuf) > 0 do ev += {.OUT}
		append(&fds, posix.pollfd{fd = posix.FD(c.fd), events = ev})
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
				if n == 0 || (posix.errno() != .EAGAIN && posix.errno() != .EWOULDBLOCK && posix.errno() != .EINTR) do cl.closed = true
				break
			}
		}
		if .ERR in rev || .NVAL in rev do cl.closed = true
		if .OUT in rev do client_flush(&cl)
	}

	if .IN in fds[0].revents {
		for {
			fd := posix.accept(posix.FD(s.listen), nil, nil)
			if fd < 0 do break
			set_nonblocking(fd)
			s.next_client += 1
			append(&s.clients, Client{id = s.next_client, fd = i32(fd), inbuf = make([dynamic]u8, ui.allocator), outbuf = make([dynamic]u8, ui.allocator)})
		}
	}

	// Drop closed clients (after their remaining requests were read).
	for k := len(s.clients) - 1; k >= 0; k -= 1 {
		c := &s.clients[k]
		if c.closed && len(c.inbuf) == 0 {
			close_client(c)
			ordered_remove(&s.clients, k)
		}
	}
}

// Writes as much of the client's queued output as the socket accepts now.
@(private)
client_flush :: proc(c: ^Client) {
	for len(c.outbuf) > 0 && !c.closed {
		n := posix.send(posix.FD(c.fd), raw_data(c.outbuf), len(c.outbuf), {.NOSIGNAL})
		if n > 0 {
			remove_range(&c.outbuf, 0, int(n))
			continue
		}
		if n < 0 && (posix.errno() == .EAGAIN || posix.errno() == .EWOULDBLOCK || posix.errno() == .EINTR) do return
		c.closed = true
	}
}

@(private)
close_client :: proc(c: ^Client) {
	posix.close(posix.FD(c.fd))
	delete(c.inbuf)
	delete(c.outbuf)
}

@(private)
set_nonblocking :: proc(fd: posix.FD) {
	flags := posix.fcntl(fd, .GETFL)
	posix.fcntl(fd, .SETFL, flags | transmute(c.int)posix.O_Flags{.NONBLOCK})
	posix.fcntl(fd, .SETFD, c.int(1)) // FD_CLOEXEC
}

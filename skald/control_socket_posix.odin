#+build linux, darwin, freebsd, openbsd, netbsd
package skald

import "core:c"
import "core:fmt"
import "core:strings"
import "core:sys/posix"
import "core:time"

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

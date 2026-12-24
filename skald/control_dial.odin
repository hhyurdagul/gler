#+build !js
package skald

import "core:fmt"
import "core:strings"
import "core:time"

@(private)
monotonic_ms :: proc() -> i64 {
	return time.tick_now()._nsec / 1_000_000
}

@(private)
sleep_ms :: proc(ms: int) {
	time.sleep(time.Duration(ms) * time.Millisecond)
}

// Waits up to `deadline` (monotonic ms) for `s` to be readable or writable.
@(private)
wait_socket :: proc(s: Socket, read, write: bool, deadline: i64) -> bool {
	for {
		left := deadline - monotonic_ms()
		if left <= 0 do return false
		p := [1]Poll_Fd{poll_fd(s, read, write)}
		n := socket_poll(p[:], int(left))
		if n > 0 do return true
		// 0: it timed out (the deadline check above ends it).
		if n < 0 && !would_block() do return false
	}
}

Dial_Result :: enum u8 {
	Connected, // a connection (non-blocking)
	Refused,   // the socket exists and no app has it: stale
	Timeout,   // an app has it but did not accept in time (backlog full, app stuck)
	Gone,      // nothing is at the path
	Failed,    // anything else (permissions, ...): says nothing about liveness
}

// Connects to the socket at `path`, waiting up to `timeout_ms`. A socket that
// refuses while its lock is held is an app's all the same (Path_Lock), unless
// it is the caller who holds the lock (`mine`).
// Internal: may change in any release.
dial :: proc(path: string, timeout_ms: int, mine := false) -> (s: Socket, res: Dial_Result, err: Socket_Error) {
	s = socket_open()
	if s == NO_SOCKET do return s, .Failed, socket_error()
	deadline := monotonic_ms() + i64(timeout_ms)
	connected: Connect_Result
	for {
		connected, err = socket_connect(s, path)
		if connected == .Pending {
			if !wait_socket(s, false, true, deadline) do break
			connected, err = socket_connect_result(s, path)
		}
		if connected == .Refused && !mine && path_locked(path) {
			connected = .Busy
			socket_close(s) // what a refused one can still do differs
			if s = socket_open(); s == NO_SOCKET do return s, .Failed, socket_error()
		}
		// Busy, a full backlog: the app has not accepted yet.
		if connected != .Busy || monotonic_ms() >= deadline do break
		sleep_ms(2)
	}
	switch connected {
	case .Done:           return s, .Connected, err
	case .Pending, .Busy: res = .Timeout
	case .Refused:        res = .Refused
	case .Gone:           res = .Gone
	case .Failed:         res = .Failed
	}
	socket_close(s)
	return NO_SOCKET, res, err
}

// Client side: a connection to an app's socket.
Connection :: struct {
	fd:      Socket,
	pending: [dynamic]u8,
}

// Connects to the app at `path` and checks that it is one of this user's
// processes. Waits up to `timeout_ms`.
// Internal: may change in any release.
connect_control :: proc(path: string, timeout_ms: int) -> (conn: Connection, err: string) {
	fd, res, e := dial(path, timeout_ms)
	switch res {
	case .Connected:
		if !peer_is_me(fd) {
			socket_close(fd)
			return {}, fmt.tprintf("%s is served by a process of another user; refusing to talk to it", path)
		}
		return Connection{fd = fd, pending = make([dynamic]u8, context.temp_allocator)}, ""
	case .Timeout:
		return {}, fmt.tprintf("timed out after %d s connecting to %s (the app is paused or busy)", (timeout_ms + 999) / 1000, path)
	case .Refused:
		return {}, fmt.tprintf("%s is stale: no app listens on it (it crashed?)", path)
	case .Gone, .Failed:
	}
	return {}, fmt.tprintf("cannot connect to %s: %s (is the app running, without --no-control?)", path, socket_error_text(e))
}

// Internal: may change in any release.
disconnect :: proc(conn: ^Connection) {
	socket_close(conn.fd)
}

// Sends one command line and returns the reply line. Sending and the wait
// for the reply together get `timeout_ms`.
// Internal: may change in any release.
round_trip :: proc(conn: ^Connection, line: string, timeout_ms: int) -> (string, string) {
	deadline := monotonic_ms() + i64(timeout_ms)
	secs := (timeout_ms + 999) / 1000
	out := strings.concatenate({line, "\n"}, context.temp_allocator)
	sent: int
	for sent < len(out) {
		n := socket_send(conn.fd, transmute([]u8)out[sent:])
		if n > 0 {
			sent += n
			continue
		}
		if n < 0 && would_block() {
			if !wait_socket(conn.fd, false, true, deadline) do return "", fmt.tprintf("timed out after %d s sending the command (the app is paused or busy)", secs)
			continue
		}
		return "", fmt.tprintf("send failed: %s", socket_error_text(socket_error()))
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
		n := socket_recv(conn.fd, buf[:])
		if n > 0 {
			append(&conn.pending, ..buf[:n])
			continue
		}
		if n < 0 && would_block() {
			if !wait_socket(conn.fd, true, false, deadline) do return "", fmt.tprintf("no reply within %d s (the app is paused or busy)", secs)
			continue
		}
		return "", "connection closed before a reply"
	}
}

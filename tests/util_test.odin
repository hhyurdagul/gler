package gler_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import "../gler"

// A path in the system's temporary directory, temp allocated, with forward
// slashes on every system (it goes into commands and stylesheets).
tmp_path :: proc(format: string, args: ..any) -> string {
	dir, err := os.temp_directory(context.temp_allocator)
	assert(err == nil)
	slashes, _ := strings.replace_all(dir, "\\", "/", context.temp_allocator)
	return fmt.tprintf("%s/%s", strings.trim_right(slashes, "/"), fmt.tprintf(format, ..args))
}

// Connects to an app's control socket (it may not listen yet), NO_SOCKET
// when it never does.
connect_socket :: proc(path: string) -> gler.Socket {
	for _ in 0 ..< 200 {
		if s, res, _ := gler.dial(path, 1000); res == .Connected do return s
		time.sleep(5 * time.Millisecond)
	}
	return gler.NO_SOCKET
}

// Sends all of `data`, waiting while the peer takes none.
send_all :: proc(s: gler.Socket, data: string) -> bool {
	for rest := data; len(rest) > 0; {
		n := gler.socket_send(s, transmute([]u8)rest)
		if n > 0 {
			rest = rest[n:]
			continue
		}
		p := []gler.Poll_Fd{gler.poll_fd(s, false, true)}
		if gler.socket_poll(p, 10_000) <= 0 do return false
		if r := gler.poll_ready(p[0]); r.failed || r.hangup do return false // (a peer that is gone is a hangup alone on macOS)
	}
	return true
}

Receive :: enum {Data, Closed, Timeout}

// What arrives next, waiting up to 10 s.
receive :: proc(s: gler.Socket, buf: []u8) -> (n: int, res: Receive) {
	for {
		p := []gler.Poll_Fd{gler.poll_fd(s, true, false)}
		if gler.socket_poll(p, 10_000) <= 0 do return 0, .Timeout
		n = gler.socket_recv(s, buf)
		if n > 0 do return n, .Data
		return 0, .Closed
	}
}

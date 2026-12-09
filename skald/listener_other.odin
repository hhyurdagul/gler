#+build !linux
#+build !darwin
#+build !freebsd
#+build !openbsd
#+build !netbsd
package skald

import "core:fmt"

// No listener on this platform yet (Windows gets one with its window
// backend: a Unix socket on Windows 10 1803+ or a localhost TCP port).

@(private)
default_socket_path :: proc() -> string {
	return ""
}

@(private)
listener_open :: proc(ui: ^UI, path: string) -> bool {
	fmt.eprintln("skald: listening for commands is not supported on this platform yet")
	return false
}

@(private)
listener_close :: proc(ui: ^UI) {}

@(private)
listener_io :: proc(ui: ^UI, timeout_ms: int) {}

@(private)
client_flush :: proc(cl: ^Client) {}

@(private)
Connection :: struct {}

@(private)
connect_socket :: proc(path: string) -> (conn: Connection, err: string) {
	return {}, "sending commands is not supported on this platform yet"
}

@(private)
disconnect :: proc(conn: ^Connection) {}

@(private)
round_trip :: proc(conn: ^Connection, line: string) -> (string, string) {
	return "", "sending commands is not supported on this platform yet"
}

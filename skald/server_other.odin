#+build !linux
#+build !darwin
#+build !freebsd
#+build !openbsd
#+build !netbsd
package skald

import "core:fmt"

// No control endpoint on this platform yet (Windows gets one with its window
// backend: a Unix socket on Windows 10 1803+ or a localhost TCP port).

@(private)
default_endpoint :: proc() -> string {
	return ""
}

@(private)
server_open :: proc(ui: ^UI, path: string) -> bool {
	fmt.eprintln("skald: control endpoints are not supported on this platform yet")
	return false
}

@(private)
server_close :: proc(ui: ^UI) {}

@(private)
server_io :: proc(ui: ^UI, timeout_ms: int) {}

@(private)
client_flush :: proc(cl: ^Client) {}

@(private)
Connection :: struct {}

@(private)
connect_endpoint :: proc(path: string) -> (conn: Connection, err: string) {
	return {}, "control endpoints are not supported on this platform yet"
}

@(private)
disconnect :: proc(conn: ^Connection) {}

@(private)
round_trip :: proc(conn: ^Connection, line: string) -> (string, string) {
	return "", "control endpoints are not supported on this platform yet"
}

#+build !linux
#+build !darwin
#+build !freebsd
#+build !openbsd
#+build !netbsd
package skald

import "core:fmt"

// No control socket on this platform yet (Windows gets one with its window
// backend: a Unix socket on Windows 10 1803+ or a localhost TCP port).
@(private)
CONTROL_SUPPORTED :: false

@(private)
default_control_path :: proc() -> string {
	return ""
}

@(private)
Instance :: struct {
	pid:  int,
	path: string,
}

@(private)
find_instances :: proc() -> []Instance {
	return nil
}

@(private)
control_open :: proc(ui: ^UI, path: string) -> bool {
	fmt.eprintln("skald: --control is not supported on this platform yet")
	return false
}

@(private)
control_close :: proc(ui: ^UI) {}

@(private)
control_io :: proc(ui: ^UI, timeout_ms: int) {}

@(private)
Control_Watcher :: struct {}

@(private)
control_watch_start :: proc(ui: ^UI, wake: proc "contextless" (data: rawptr), data: rawptr) {}

@(private)
control_watch_stop :: proc(ui: ^UI) {}

@(private)
control_wake :: proc(ui: ^UI) {}

@(private)
control_poke :: proc(ui: ^UI) {}

@(private)
client_flush :: proc(cl: ^Client) {}

@(private)
Connection :: struct {}

@(private)
connect_control :: proc(path: string) -> (conn: Connection, err: string) {
	return {}, "ctl is not supported on this platform yet"
}

@(private)
disconnect :: proc(conn: ^Connection) {}

@(private)
round_trip :: proc(conn: ^Connection, line: string) -> (string, string) {
	return "", "ctl is not supported on this platform yet"
}

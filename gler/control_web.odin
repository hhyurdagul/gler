#+build js
package gler

import "core:fmt"

// No control socket in a browser: `window.gler.run` drives the app.
Socket :: distinct int
@(private)
File_Id :: struct {}
@(private)
Path_Lock :: struct {}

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
	busy: bool,
}

@(private)
find_instances :: proc(only_pid := 0) -> (instances: []Instance, err: string) {
	return nil, ""
}

@(private)
control_open :: proc(ui: ^UI, path: string) -> bool {
	fmt.eprintln("gler: --control is not supported on this platform yet")
	return false
}

@(private)
control_close :: proc(ui: ^UI) {}

@(private)
control_io :: proc(ui: ^UI, timeout_ms: int) {}

@(private)
control_wake :: proc(ui: ^UI) {}

@(private)
end_on_signals :: proc(ui: ^UI) {}

@(private)
monotonic_ms :: proc() -> i64 {
	return 0
}

@(private)
control_reap :: proc(ui: ^UI) {}

@(private)
control_next_ms :: proc(ui: ^UI) -> i64 {
	return -1
}

@(private)
client_flush :: proc(cl: ^Client) {}

Connection :: struct {}

connect_control :: proc(path: string, timeout_ms: int) -> (conn: Connection, err: string) {
	return {}, "ctl is not supported on this platform yet"
}

disconnect :: proc(conn: ^Connection) {}

round_trip :: proc(conn: ^Connection, line: string, timeout_ms: int) -> (string, string) {
	return "", "ctl is not supported on this platform yet"
}

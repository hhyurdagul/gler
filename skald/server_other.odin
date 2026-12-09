#+build !linux
#+build !darwin
#+build !freebsd
#+build !openbsd
#+build !netbsd
package skald

import "core:fmt"

// The agent socket is not available on this platform yet (Windows gets a
// transport together with its window backend).
@(private)
server_open :: proc(ui: ^UI) -> bool {
	if !ui.config.quiet do fmt.eprintln("skald: agent socket is not supported on this platform yet")
	return false
}

@(private)
server_close :: proc(ui: ^UI) {}

@(private)
server_io :: proc(ui: ^UI, timeout_ms: int) {}

@(private)
client_flush :: proc(c: ^Client) {}

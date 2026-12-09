package skald

import "core:strings"

// Control endpoint: a local socket where every client line is a control
// command and every reply one JSON line. Opt-in: `--control EP`, `app serve`,
// or Config.control. Transport lives in server_<platform>.odin.

Server :: struct {
	active:      bool,
	path:        string,
	listen:      i32,
	clients:     [dynamic]Client,
	next_client: u64,
}

@(private)
Client :: struct {
	id:     u64,
	fd:     i32,
	inbuf:  [dynamic]u8,
	outbuf: [dynamic]u8,
	closed: bool,
}

// Path of the control endpoint, or "" when none is open.
control_endpoint :: proc(ui: ^UI) -> string {
	return ui.server.path if ui.server.active else ""
}

// Runs every complete command line from every client. Stops early and returns
// true when a command produced events the app must handle first.
@(private)
server_process :: proc(ui: ^UI) -> bool {
	for ci := 0; ci < len(ui.server.clients); ci += 1 {
		for len(ui.pending) == 0 {
			c := &ui.server.clients[ci]
			if c.closed do break
			nl := -1
			for b, k in c.inbuf {
				if b == '\n' {
					nl = k
					break
				}
			}
			if nl < 0 {
				if len(c.inbuf) > MAX_LINE do c.closed = true
				break
			}
			line := strings.clone(string(c.inbuf[:nl]), context.temp_allocator)
			remove_range(&c.inbuf, 0, nl + 1)
			if strings.trim_space(line) == "" do continue
			id := c.id
			reply, deferred := execute(ui, line, id)
			if !deferred do deliver(ui, id, reply)
			if len(ui.events) > 0 do return true
		}
	}
	return false
}

@(private)
send_line :: proc(ui: ^UI, client: u64, line: string) {
	for &c in ui.server.clients {
		if c.id != client || c.closed do continue
		append(&c.outbuf, ..transmute([]u8)line)
		append(&c.outbuf, '\n')
		client_flush(&c)
		return
	}
}

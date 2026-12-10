package skald

import "core:strings"

// Control: a local socket where every client line is a command and every
// reply one JSON line. On by default for window and --headless apps (see
// `create`); `--no-control` or Config.no_control turn it off, `--control PATH`
// or Config.control pick the path. Transport lives in control_<platform>.odin.

Control :: struct {
	active:      bool,
	path:        string,
	fd:          i32,
	clients:     [dynamic]Client,
	next_client: u64,
	watcher:     ^Control_Watcher, // set while a window is open
}

@(private)
MAX_LINE :: 16 * 1024 * 1024

@(private)
Client :: struct {
	id:     Origin,
	fd:     i32,
	inbuf:  [dynamic]u8,
	outbuf: [dynamic]u8,
	eof:    bool, // the peer is done sending; its complete lines in inbuf still run
	mute:   bool, // replies can't be written any more and are dropped
	closed: bool, // the connection failed: nothing more is read, run or written
}

// Socket path the app accepts commands on, or "" when it isn't listening.
control_path :: proc(ui: ^UI) -> string {
	return ui.control.path if ui.control.active else ""
}

// Runs every complete command line from every client. Stops early and returns
// true when a command produced events the app must handle first.
@(private)
control_process :: proc(ui: ^UI) -> bool {
	for ci := 0; ci < len(ui.control.clients); ci += 1 {
		for len(ui.pending) == 0 {
			c := &ui.control.clients[ci]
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
send_line :: proc(ui: ^UI, client: Origin, line: string) {
	for &c in ui.control.clients {
		if c.id != client || c.closed || c.mute do continue
		append(&c.outbuf, ..transmute([]u8)line)
		append(&c.outbuf, '\n')
		client_flush(&c)
		if len(c.outbuf) > 0 do control_poke(ui)
		return
	}
}

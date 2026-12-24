package skald

import "core:bytes"
import "core:strings"

// Control: a local socket where every client line is a command and every
// reply one JSON line. On by default for window and --headless apps (see
// `create`); `--no-control` or Config.no_control turn it off, `--control PATH`
// or Config.control pick the path. Transport lives in control_socket.odin, on
// socket_<platform>.odin.

@(private)
Control :: struct {
	active:      bool,
	path:        string,
	fd:          Socket,
	clients:     [dynamic]Client,
	next_client: u64,
	backlog:     bool,             // the last turn ran out of its command budget with lines left
	first:       int,              // the client whose lines run first (an index into clients, wrapped): the one after the client that ran out the last budget
	ran:         int,              // commands run since the window and the sockets last had a turn (control_served)
	file:        File_Id,          // the socket file this app bound, so shutdown unlinks only that
	accept_at:   i64,              // monotonic ms of the next try to accept after one failed, 0: connections are waited for
	lock:        Path_Lock,        // held as long as the socket is there: what says that it is not a dead one
	stall_ms:    i64,              // how long a client may take no reply bytes; 0 = STALL_MS
	wakes:       bool,             // `wake_pair` is open: without a window, a byte in it ends the main thread's poll() (control_wake)
	wake_pair:   [2]Socket,
}

// What one peer can make the app hold or do (docs/DRIVING.md, "Limits").
MAX_LINE :: 1024 * 1024 // bytes in one command line, checked as the bytes arrive
@(private)
MAX_INBUF :: 2 * MAX_LINE // unread command bytes buffered per client; reading pauses there
MAX_CLIENTS :: 32 // open connections; past them the oldest that only waits goes, or the new one is turned away
@(private)
OUT_HIGH :: 256 * 1024 // unsent reply bytes after which a client's commands wait
@(private)
MAX_OUTBUF :: 16 * 1024 * 1024 // unsent reply bytes a client may hold: over it, it is dropped
@(private)
STALL_MS :: 30_000 // a client that takes no reply bytes for this long is dropped
@(private)
MAX_TURN :: 16 // commands run per `control_process` call, so the window gets its turns

@(private)
Client :: struct {
	id:     Origin,
	fd:     Socket,
	inbuf:  [dynamic]u8,
	outbuf: [dynamic]u8,
	line:   int,  // bytes of the line being received, newline excluded
	stalled: i64, // monotonic ms the peer last stopped taking reply bytes, 0 = not stalled
	eof:    bool, // the peer is done sending; its complete lines in inbuf still run
	mute:   bool, // replies can't be written any more and are dropped
	closed: bool, // the connection failed: nothing more is read, run or written
}

// Socket path the app accepts commands on, or "" when it isn't listening.
control_path :: proc(ui: ^UI) -> string {
	return ui.control.path if ui.control.active else ""
}

// Whether the line being received stays within MAX_LINE once `chunk` is
// added: checked as bytes arrive, so a peer cannot make the app buffer more
// than that before a newline.
@(private)
line_fits :: proc(cl: ^Client, chunk: []u8) -> bool {
	rest := chunk
	for {
		nl := bytes.index_byte(rest, '\n')
		if nl < 0 {
			cl.line += len(rest)
			return cl.line <= MAX_LINE
		}
		if cl.line + nl > MAX_LINE do return false
		cl.line = 0
		rest = rest[nl + 1:]
	}
}

// Runs complete command lines from the clients, at most MAX_TURN between two
// turns of the window and the sockets (`control_served`), however many calls
// that takes: a command whose events the app handles first ends a call, and
// the next call goes on counting (from the same client). Then `backlog` is
// set and the loop gives the window its turn before calling again; the
// client after the one that ran out the budget goes first then, so a long
// pipeline cannot keep the others waiting for more than a turn each. A
// client with a lot of unsent replies waits until it takes them. Stops
// early and returns true when a command produced events the app must
// handle first.
@(private)
control_process :: proc(ui: ^UI) -> bool {
	ui.control.backlog = false
	if at := ui.control.accept_at; at != 0 && monotonic_ms() >= at {
		ui.control.accept_at = 0
		watcher_sync(ui)
	}
	control_reap(ui) // a stalled client is dropped on time, not when the next socket event comes
	n := len(ui.control.clients)
	if n == 0 do return false
	first := ui.control.first % n
	for step in 0 ..< n {
		ci := (first + step) % n
		if ci >= len(ui.control.clients) do continue
		was_full := len(ui.control.clients[ci].inbuf) >= MAX_INBUF
		// The lines run are dropped from the buffer once, when this client's
		// turn ends (one shift, not one per line of a long pipeline).
		consumed := 0
		defer if ci < len(ui.control.clients) {
			c := &ui.control.clients[ci]
			remove_range(&c.inbuf, 0, min(consumed, len(c.inbuf)))
			if was_full && len(c.inbuf) < MAX_INBUF do watcher_sync(ui) // reading this client resumes
		}
		for !any_pending(ui) && !ui.quit { // commands after `quit` do not run
			c := &ui.control.clients[ci]
			if c.closed || len(c.outbuf) > OUT_HIGH || is_waiting(ui, c.id) do break
			if ui.control.ran >= MAX_TURN {
				ui.control.backlog = true
				ui.control.first = ci + 1
				return false
			}
			nl := -1
			for b, k in c.inbuf[consumed:] {
				if b == '\n' {
					nl = consumed + k
					break
				}
			}
			if nl < 0 do break
			if c.mute && only_replies(string(c.inbuf[consumed:nl])) {
				consumed = nl + 1
				continue
			}
			line := strings.clone(string(c.inbuf[consumed:nl]), context.temp_allocator)
			consumed = nl + 1
			ui.control.ran += 1
			if strings.trim_space(line) == "" do continue
			id := c.id
			reply, deferred := execute(ui, line, id)
			if !deferred do deliver(ui, id, reply)
			if any_events(ui) {
				ui.control.first = ci
				return true
			}
		}
	}
	return false
}

// Whether all the command `line` does is reply: nothing to do for a client
// that is gone.
@(private)
only_replies :: proc(line: string) -> bool {
	_, words := split_window(line)
	switch words[:first_word_end(words)] {
	case "", "tree", "dump", "diff", "pick", "explain", "expect", "check", "help", "errors", "selection", "windows": return true
	}
	return false
}

// The window (its input, a frame) and the sockets get their turn: the
// command budget of control_process starts over.
@(private)
control_served :: proc(ui: ^UI) {
	ui.control.ran = 0
}

@(private)
send_line :: proc(ui: ^UI, client: Origin, line: string) {
	for &c in ui.control.clients {
		if c.id != client || c.closed || c.mute do continue
		client_flush(&c) // make room before judging the backlog
		if len(c.outbuf) > 0 && len(c.outbuf) + len(line) + 1 > MAX_OUTBUF {
			c.closed = true // it does not read what it asked for
			return
		}
		append(&c.outbuf, ..transmute([]u8)line)
		append(&c.outbuf, '\n')
		client_flush(&c)
		if len(c.outbuf) > 0 do watcher_sync(ui) // the watcher waits for it to take the rest
		return
	}
}

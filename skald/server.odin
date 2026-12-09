package skald

import "base:runtime"
import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"

// Agent protocol: newline-delimited JSON requests and replies over a local
// socket. Spec: docs/PROTOCOL.md. Transport lives in server_<platform>.odin.

PROTOCOL_VERSION :: 1

@(private)
MAX_LINE :: 16 * 1024 * 1024

@(private)
METHODS :: "hello, snapshot, click, pointer, screenshot, explain, stylesheet, errors, resize, quit"

Server :: struct {
	active:      bool,
	path:        string,
	listen:      i32,
	clients:     [dynamic]Client,
	next_client: u64,
	pending:     [dynamic]Pending,
}

@(private)
Client :: struct {
	id:     u64,
	fd:     i32,
	inbuf:  [dynamic]u8,
	outbuf: [dynamic]u8,
	closed: bool,
}

// A request whose reply waits until the app has handled the events it caused.
@(private)
Pending :: struct {
	client: u64,
	id:     i64,
	result: string,
	before: []Snap_Node,
	arena:  ^mem.Dynamic_Arena,
}

@(private)
Request :: struct {
	id:     i64,
	m:      string,
	target: string,
	path:   string,
	name:   string,
	css:    string,
	action: string,
	x, y:   f32,
	w, h:   f32,
}

// Path of the agent socket, or "" when the server is not running.
socket_path :: proc(ui: ^UI) -> string {
	return ui.server.path if ui.server.active else ""
}

// Handles every complete request line from every client. Stops early and
// returns true when a request produced events the app must handle first.
@(private)
server_process :: proc(ui: ^UI) -> bool {
	for ci := 0; ci < len(ui.server.clients); ci += 1 {
		for {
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
			if handle_request(ui, c.id, line) do return true
		}
	}
	return false
}

@(private)
handle_request :: proc(ui: ^UI, client: u64, line: string) -> (produced_events: bool) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	req: Request
	if err := json.unmarshal_string(line, &req, allocator = context.temp_allocator); err != nil {
		reply_error(ui, client, 0, fmt.tprintf("invalid JSON request: %v", err))
		return false
	}
	update(ui)
	b := strings.builder_make(context.temp_allocator)

	switch req.m {
	case "hello":
		fmt.sbprintf(&b, `{{"name":`)
		write_json_string(&b, ui.config.title)
		fmt.sbprintf(&b, `,"protocol":%d,"frame":%d,"size":[%v,%v],"methods":`, PROTOCOL_VERSION, ui.frame, ui.size.x, ui.size.y)
		write_json_string(&b, METHODS)
		strings.write_byte(&b, '}')

	case "snapshot":
		fmt.sbprintf(&b, `{{"frame":%d,"tree":`, ui.frame)
		write_json_string(&b, snapshot_text(ui, context.temp_allocator))
		strings.write_byte(&b, '}')

	case "click":
		node, err := resolve_target(ui, req.target, false)
		if err != "" {
			reply_error(ui, client, req.id, err)
			return false
		}
		p := begin_pending(ui, client, req.id)
		p.result = CLICK_RESULT_NAMES[click(ui, node)]
		return len(ui.events) > 0

	case "pointer":
		pos := [2]f32{req.x, req.y}
		p := begin_pending(ui, client, req.id)
		// Result strings must be static: the reply is sent after this request's temp memory is gone.
		switch req.action {
		case "", "move":
			pointer_move(ui, pos)
			p.result = "move"
		case "down":
			pointer_down(ui, pos)
			p.result = "down"
		case "up":
			pointer_up(ui, pos)
			p.result = "up"
		case:
			pop_pending(ui)
			reply_error(ui, client, req.id, fmt.tprintf("unknown pointer action '%s' (move, down, up)", req.action))
			return false
		}
		return len(ui.events) > 0

	case "screenshot":
		node, err := resolve_target(ui, req.target, true)
		if err != "" {
			reply_error(ui, client, req.id, err)
			return false
		}
		data, ok := screenshot_png(ui, node, context.temp_allocator)
		if !ok {
			reply_error(ui, client, req.id, "failed to encode PNG")
			return false
		}
		w := int(data[16]) << 24 | int(data[17]) << 16 | int(data[18]) << 8 | int(data[19])
		h := int(data[20]) << 24 | int(data[21]) << 16 | int(data[22]) << 8 | int(data[23])
		fmt.sbprintf(&b, `{{"frame":%d,"size":[%d,%d],`, ui.frame, w, h)
		if req.path != "" {
			if werr := os.write_entire_file(req.path, data); werr != nil {
				reply_error(ui, client, req.id, fmt.tprintf("cannot write %s: %v", req.path, werr))
				return false
			}
			strings.write_string(&b, `"path":`)
			write_json_string(&b, req.path)
		} else {
			strings.write_string(&b, `"png":"`)
			strings.write_string(&b, base64.encode(data, allocator = context.temp_allocator))
			strings.write_byte(&b, '"')
		}
		strings.write_byte(&b, '}')

	case "explain":
		node, err := resolve_target(ui, req.target, false)
		if err != "" {
			reply_error(ui, client, req.id, err)
			return false
		}
		fmt.sbprintf(&b, `{{"frame":%d,"text":`, ui.frame)
		write_json_string(&b, explain(ui, node, context.temp_allocator))
		strings.write_byte(&b, '}')

	case "stylesheet":
		name := req.name if req.name != "" else "agent"
		if name == UA_SHEET_NAME {
			reply_error(ui, client, req.id, "the user-agent sheet cannot be replaced")
			return false
		}
		errs := add_stylesheet(ui, name, req.css)
		update(ui)
		fmt.sbprintf(&b, `{{"frame":%d,"errors":`, ui.frame)
		write_errors(&b, errs)
		strings.write_byte(&b, '}')

	case "errors":
		update(ui)
		strings.write_string(&b, `{"errors":`)
		write_errors(&b, style_errors(ui, context.temp_allocator))
		strings.write_byte(&b, '}')

	case "resize":
		if req.w <= 0 || req.h <= 0 {
			reply_error(ui, client, req.id, "resize needs positive w and h")
			return false
		}
		set_window_size(ui, {req.w, req.h})
		update(ui)
		fmt.sbprintf(&b, `{{"frame":%d,"size":[%v,%v]}}`, ui.frame, ui.size.x, ui.size.y)

	case "quit":
		ui.quit = true
		strings.write_string(&b, "true")

	case:
		reply_error(ui, client, req.id, fmt.tprintf("unknown method '%s' (methods: %s)", req.m, METHODS))
		return false
	}

	reply_ok(ui, client, req.id, strings.to_string(b))
	return false
}

// Resolves "#id" or "id". With `allow_window`, "" and "window" mean the whole window.
@(private)
resolve_target :: proc(ui: ^UI, target: string, allow_window: bool) -> (Node, string) {
	if allow_window && (target == "" || target == "window") do return {}, ""
	if target == "" do return {}, "missing 'target' (a node id like \"#save\")"
	id := strings.trim_prefix(target, "#")
	node, ok := try_find(ui, id)
	if !ok do return {}, fmt.tprintf("no node with id '%s'", id)
	return node, ""
}

@(private)
begin_pending :: proc(ui: ^UI, client: u64, id: i64) -> ^Pending {
	arena := new(mem.Dynamic_Arena, ui.allocator)
	mem.dynamic_arena_init(arena, ui.allocator, ui.allocator)
	p := Pending{client = client, id = id, arena = arena}
	p.before = take_snapshot(ui, mem.dynamic_arena_allocator(arena))
	append(&ui.server.pending, p)
	return &ui.server.pending[len(ui.server.pending) - 1]
}

@(private)
pop_pending :: proc(ui: ^UI) {
	p := pop(&ui.server.pending)
	free_pending(ui, &p)
}

@(private)
free_pending :: proc(ui: ^UI, p: ^Pending) {
	mem.dynamic_arena_destroy(p.arena)
	free(p.arena, ui.allocator)
}

// Replies to input requests once the app has handled their events.
@(private)
server_finish_pending :: proc(ui: ^UI) {
	if len(ui.server.pending) == 0 do return
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	after := take_snapshot(ui, context.temp_allocator)
	for &p in ui.server.pending {
		diff := diff_snapshots(p.before, after, context.temp_allocator)
		b := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&b, `{{"frame":%d,"result":`, ui.frame)
		write_json_string(&b, p.result)
		strings.write_string(&b, `,"diff":[`)
		for d, k in diff {
			if k > 0 do strings.write_byte(&b, ',')
			write_json_string(&b, d)
		}
		strings.write_string(&b, "]}")
		reply_ok(ui, p.client, p.id, strings.to_string(b))
		free_pending(ui, &p)
	}
	clear(&ui.server.pending)
}

@(private)
reply_ok :: proc(ui: ^UI, client: u64, id: i64, ok_json: string) {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, `{{"id":%d,"ok":%s}}`, id, ok_json)
	strings.write_byte(&b, '\n')
	send_to(ui, client, strings.to_string(b))
}

@(private)
reply_error :: proc(ui: ^UI, client: u64, id: i64, message: string) {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, `{{"id":%d,"error":`, id)
	write_json_string(&b, message)
	strings.write_string(&b, "}\n")
	send_to(ui, client, strings.to_string(b))
}

@(private)
send_to :: proc(ui: ^UI, client: u64, data: string) {
	for &c in ui.server.clients {
		if c.id != client || c.closed do continue
		append(&c.outbuf, ..transmute([]u8)data)
		client_flush(&c)
		return
	}
}

@(private)
write_errors :: proc(b: ^strings.Builder, errs: []Style_Error) {
	strings.write_byte(b, '[')
	for e, k in errs {
		if k > 0 do strings.write_byte(b, ',')
		strings.write_string(b, `{"sheet":`)
		write_json_string(b, e.sheet)
		fmt.sbprintf(b, `,"line":%d,"col":%d,"message":`, e.line, e.col)
		write_json_string(b, e.message)
		strings.write_byte(b, '}')
	}
	strings.write_byte(b, ']')
}

@(private)
write_json_string :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for i in 0 ..< len(s) {
		ch := s[i]
		switch ch {
		case '"':  strings.write_string(b, `\"`)
		case '\\': strings.write_string(b, `\\`)
		case '\n': strings.write_string(b, `\n`)
		case '\r': strings.write_string(b, `\r`)
		case '\t': strings.write_string(b, `\t`)
		case:
			if ch < 0x20 {
				fmt.sbprintf(b, `\u%04x`, ch)
			} else {
				strings.write_byte(b, ch)
			}
		}
	}
	strings.write_byte(b, '"')
}

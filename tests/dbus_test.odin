#+build linux
package gler_tests

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"
import "core:unicode/utf8"
import "../gler"

// The AT-SPI backend (a11y_atspi.odin, dbus.odin) against a fake bus: a
// thread listening on a unix socket of its own that speaks just enough D-Bus
// (EXTERNAL authentication, Hello, the registry's Embed and
// GetRegisteredEvents) for the app to come up, then plays one scenario.
// `Config.a11y_bus` points the app at it, so no process-wide environment is
// touched. The app is driven by calling `gler.wait`, which does one pass of its
// accessibility I/O when nothing else is going on.

@(private = "file")
FB_STAGE_DONE :: 99

@(private = "file")
FB_APP_NAME :: ":1.50" // what the fake bus names the app

@(private = "file")
FB_REGISTRY :: ":1.2" // the registry's unique name

@(private = "file")
FB_ROOT :: "/org/a11y/atspi/accessible/root"

// A little-endian message to build.
@(private = "file")
Fb_Msg :: struct {
	type:         u8, // 1 call, 2 return, 3 error, 4 signal
	flags:        u8,
	serial:       u32,
	reply_serial: u32,
	path:         string,
	interface:    string,
	member:       string,
	error_name:   string,
	destination:  string,
	sender:       string,
	signature:    string,
	body:         []u8,
}

@(private = "file")
fb_pad :: proc(w: ^[dynamic]u8, to: int) {
	for len(w^) % to != 0 do append(w, 0)
}

@(private = "file")
fb_u32 :: proc(w: ^[dynamic]u8, v: u32) {
	fb_pad(w, 4)
	for i in 0 ..< 4 do append(w, u8(v >> (8 * uint(i))))
}

@(private = "file")
fb_str :: proc(w: ^[dynamic]u8, s: string) {
	fb_u32(w, u32(len(s)))
	append(w, ..transmute([]u8)s)
	append(w, 0)
}

@(private = "file")
fb_sig :: proc(w: ^[dynamic]u8, s: string) {
	append(w, u8(len(s)))
	append(w, ..transmute([]u8)s)
	append(w, 0)
}

// Builds a message with a valid header; the caller frees it.
@(private = "file")
fb_build :: proc(m: Fb_Msg) -> [dynamic]u8 {
	fields: [dynamic]u8
	defer delete(fields)
	text :: proc(f: ^[dynamic]u8, code: u8, sig, value: string) {
		if value == "" do return
		fb_pad(f, 8)
		append(f, code)
		fb_sig(f, sig)
		fb_str(f, value)
	}
	text(&fields, 1, "o", m.path)
	text(&fields, 2, "s", m.interface)
	text(&fields, 3, "s", m.member)
	text(&fields, 4, "s", m.error_name)
	text(&fields, 6, "s", m.destination)
	text(&fields, 7, "s", m.sender)
	if m.reply_serial != 0 {
		fb_pad(&fields, 8)
		append(&fields, 5)
		fb_sig(&fields, "u")
		fb_u32(&fields, m.reply_serial)
	}
	if m.signature != "" {
		fb_pad(&fields, 8)
		append(&fields, 8)
		fb_sig(&fields, "g")
		fb_sig(&fields, m.signature)
	}
	out: [dynamic]u8
	append(&out, 'l', m.type, m.flags, 1)
	fb_u32(&out, u32(len(m.body)))
	fb_u32(&out, m.serial)
	fb_u32(&out, u32(len(fields)))
	append(&out, ..fields[:])
	fb_pad(&out, 8)
	append(&out, ..m.body)
	return out
}

// A header whose fields and lengths the caller chooses, for hostile input.
@(private = "file")
fb_raw :: proc(body_len, serial, fields_len: u32, fields: []u8) -> [dynamic]u8 {
	out: [dynamic]u8
	append(&out, 'l', 1, 0, 1)
	fb_u32(&out, body_len)
	fb_u32(&out, serial)
	fb_u32(&out, fields_len)
	append(&out, ..fields)
	fb_pad(&out, 8)
	return out
}

// What the fake bus reads of the app's messages (little-endian, as it sends).
@(private = "file")
Fb_Got :: struct {
	type:         u8,
	flags:        u8,
	serial:       u32,
	reply_serial: u32,
	path:         string,
	interface:    string,
	member:       string,
	error_name:   string,
	destination:  string,
	signature:    string,
	body:         []u8,
}

@(private = "file")
fb_rd_u32 :: proc(b: []u8, at: int) -> u32 {
	return u32(b[at]) | u32(b[at + 1]) << 8 | u32(b[at + 2]) << 16 | u32(b[at + 3]) << 24
}

// The size of the message at the start of `b`, 0 when it is not all there.
@(private = "file")
fb_parse :: proc(b: []u8) -> (g: Fb_Got, size: int) {
	if len(b) < 16 do return {}, 0
	body_len, fields_len := int(fb_rd_u32(b, 4)), int(fb_rd_u32(b, 12))
	head := (16 + fields_len + 7) &~ 7
	if len(b) < head + body_len do return {}, 0
	g.type, g.flags, g.serial = b[1], b[2], fb_rd_u32(b, 8)
	pos := 16
	for pos < 16 + fields_len {
		pos = (pos + 7) &~ 7
		code := b[pos]
		sig_len := int(b[pos + 1])
		sig := string(b[pos + 2:][:sig_len])
		pos += 3 + sig_len
		switch sig {
		case "s", "o":
			pos = (pos + 3) &~ 3
			n := int(fb_rd_u32(b, pos))
			s := string(b[pos + 4:][:n])
			pos += 5 + n
			switch code {
			case 1: g.path = s
			case 2: g.interface = s
			case 3: g.member = s
			case 4: g.error_name = s
			case 6: g.destination = s
			}
		case "u":
			pos = (pos + 3) &~ 3
			if code == 5 do g.reply_serial = fb_rd_u32(b, pos)
			pos += 4
		case "g":
			n := int(b[pos])
			if code == 8 do g.signature = string(b[pos + 1:][:n])
			pos += 2 + n
		}
	}
	g.body = b[head:][:body_len]
	return g, head + body_len
}

// A reader over a reply's body.
@(private = "file")
Fb_Rd :: struct {
	b:   []u8,
	pos: int,
}

@(private = "file")
fb_r_align :: proc(r: ^Fb_Rd, to: int) {
	r.pos = (r.pos + to - 1) &~ (to - 1)
}

@(private = "file")
fb_r_u32 :: proc(r: ^Fb_Rd) -> u32 {
	fb_r_align(r, 4)
	v := fb_rd_u32(r.b, r.pos)
	r.pos += 4
	return v
}

@(private = "file")
fb_r_str :: proc(r: ^Fb_Rd) -> string {
	n := int(fb_r_u32(r))
	s := string(r.b[r.pos:][:n])
	r.pos += n + 1
	return s
}

// The (bus name, path) entries of an a(so) body.
@(private = "file")
fb_refs :: proc(body: []u8, allocator := context.temp_allocator) -> [][2]string {
	r := Fb_Rd{b = body}
	n := int(fb_r_u32(&r))
	fb_r_align(&r, 8)
	end := r.pos + n
	out := make([dynamic][2]string, allocator)
	for r.pos < end {
		fb_r_align(&r, 8)
		name := fb_r_str(&r)
		path := fb_r_str(&r)
		append(&out, [2]string{name, path})
	}
	return out[:]
}

// A signal the app sent, kept (on the heap) for the test to read.
@(private = "file")
Fb_Signal :: struct {
	path:      string,
	interface: string,
	member:    string,
	signature: string,
	body:      []u8,
}

// What the app answered a call with; the strings and body are on the heap.
@(private = "file")
Fb_Reply :: struct {
	type:         u8,
	reply_serial: u32,
	error_name:   string,
	signature:    string,
	body:         []u8,
}

@(private = "file")
fb_reply_free :: proc(r: Fb_Reply) {
	h := runtime.heap_allocator()
	delete(r.error_name, h)
	delete(r.signature, h)
	delete(r.body, h)
}

@(private = "file")
Fb_Recv :: enum {
	Message,
	Timeout,
	Eof,
}

@(private = "file")
Fake :: struct {
	path:     string,
	listener: posix.FD,
	conn:     posix.FD,
	thread:   ^thread.Thread,
	scenario: proc(f: ^Fake),

	// What the scenario plays.
	signals:  []Fb_Msg, // sent once the app has embedded
	bad:      []u8,     // sent as it is
	closes:   bool,     // whether the app should drop the connection because of `bad`
	hold_ms:  int,      // how long a connection `bad` must not break
	burst:    int,      // calls to pipeline
	calls:    [4]string, // object paths for the tree calls
	script:   []Fb_Msg,  // calls for fb_scenario_script

	// What the thread learned; read after it ended.
	stage:    int,  // atomic: how far the scenario is (FB_STAGE_DONE when over)
	go:       bool, // atomic: the app's side is ready for the scenario's next step
	failure:  string,
	rules:    [dynamic]string, // AddMatch rules
	replies:  [dynamic]Fb_Reply,
	events:   int, // event signals from the app after `go`
	bounds:   int, // ...of them BoundsChanged
	closed:   bool, // the app dropped the connection
	answered: int,
	removed:  [dynamic]i32, // the index of each ChildrenChanged "remove" event after `go`, in order
	record:   bool,           // keep every signal the app sends after `go` in `seen`
	seen:     [dynamic]Fb_Signal,
	join:     Fb_Msg,         // fb_open's listener registration

	inbuf:    [dynamic]u8,
	taken:    int,
	serial:   u32,
}

@(private = "file")
fb_send :: proc(f: ^Fake, b: []u8) {
	rest := b
	for len(rest) > 0 {
		n := posix.send(f.conn, raw_data(rest), len(rest), {.NOSIGNAL})
		if n <= 0 do return
		rest = rest[n:]
	}
}

@(private = "file")
fb_send_msg :: proc(f: ^Fake, m: Fb_Msg) {
	m := m
	f.serial += 1
	m.serial = f.serial
	b := fb_build(m)
	defer delete(b)
	fb_send(f, b[:])
}

// Reads from the socket into `inbuf`.
@(private = "file")
fb_fill :: proc(f: ^Fake, timeout_ms: int) -> Fb_Recv {
	pfd := posix.pollfd{fd = f.conn, events = {.IN}}
	if posix.poll(&pfd, 1, c.int(timeout_ms)) <= 0 do return .Timeout
	buf: [16 * 1024]u8
	n := posix.recv(f.conn, raw_data(buf[:]), len(buf), {})
	if n <= 0 do return .Eof
	append(&f.inbuf, ..buf[:n])
	return .Message
}

// The next message of the app; valid until the next call.
@(private = "file")
fb_recv :: proc(f: ^Fake, timeout_ms: int) -> (g: Fb_Got, st: Fb_Recv) {
	if f.taken > 0 {
		remove_range(&f.inbuf, 0, f.taken)
		f.taken = 0
	}
	start := time.now()
	for {
		if len(f.inbuf) > 0 {
			got, size := fb_parse(f.inbuf[:])
			if size > 0 {
				f.taken = size
				if got.type == 4 && strings.has_prefix(got.interface, "org.a11y.atspi.Event.") && sync.atomic_load(&f.go) {
					f.events += 1
					if got.member == "BoundsChanged" do f.bounds += 1
				}
				if got.type == 4 && f.record && sync.atomic_load(&f.go) {
					h := runtime.heap_allocator()
					append(&f.seen, Fb_Signal{strings.clone(got.path, h), strings.clone(got.interface, h), strings.clone(got.member, h), strings.clone(got.signature, h), fb_clone(got.body, h)})
				}
				if got.type == 4 && got.member == "ChildrenChanged" && sync.atomic_load(&f.go) {
					rd := Fb_Rd{b = got.body}
					if fb_r_str(&rd) == "remove" do append(&f.removed, i32(fb_r_u32(&rd)))
				}
				return got, .Message
			}
		}
		left := timeout_ms - int(time.duration_milliseconds(time.since(start)))
		if left < 0 do return {}, .Timeout
		if st = fb_fill(f, left); st != .Message do return {}, st
	}
}

// Waits for the app to drop the connection; false when it did not in time.
@(private = "file")
fb_wait_eof :: proc(f: ^Fake, timeout_ms: int) -> bool {
	deadline := time.now()
	for {
		left := timeout_ms - int(time.duration_milliseconds(time.since(deadline)))
		if left < 0 do return false
		buf: [4096]u8
		pfd := posix.pollfd{fd = f.conn, events = {.IN}}
		if posix.poll(&pfd, 1, c.int(left)) <= 0 do return false
		if posix.recv(f.conn, raw_data(buf[:]), len(buf), {}) <= 0 do return true
	}
}

// Calls a method of the app and waits for the reply to it.
@(private = "file")
fb_call :: proc(f: ^Fake, m: Fb_Msg) -> (r: Fb_Reply, ok: bool) {
	m := m
	m.type = 1
	m.sender = ":1.9"
	m.destination = FB_APP_NAME
	f.serial += 1
	m.serial = f.serial
	b := fb_build(m)
	defer delete(b)
	fb_send(f, b[:])
	for {
		g, st := fb_recv(f, 2000)
		if st != .Message do return {}, false
		if g.reply_serial != m.serial || (g.type != 2 && g.type != 3) do continue
		h := runtime.heap_allocator()
		return Fb_Reply {
			type         = g.type,
			reply_serial = g.reply_serial,
			error_name   = strings.clone(g.error_name, h),
			signature    = strings.clone(g.signature, h),
			body         = fb_clone(g.body, h),
		}, true
	}
}

@(private = "file")
fb_clone :: proc(b: []u8, allocator: runtime.Allocator) -> []u8 {
	out := make([]u8, len(b), allocator)
	copy(out, b)
	return out
}

// Replies to the app's call `g` as the bus daemon or the registry would.
@(private = "file")
fb_answer :: proc(f: ^Fake, g: Fb_Got, sender, sig: string, body: []u8) {
	fb_send_msg(f, {type = 2, reply_serial = g.serial, sender = sender, destination = FB_APP_NAME, signature = sig, body = body})
}

// Accepts the app, authenticates it and answers what it sends up to the
// registry's GetRegisteredEvents; false when it did not get that far.
@(private = "file")
fb_handshake :: proc(f: ^Fake) -> bool {
	lfd := posix.pollfd{fd = f.listener, events = {.IN}}
	if posix.poll(&lfd, 1, 2000) <= 0 do return false
	f.conn = posix.accept(f.listener, nil, nil)
	if f.conn < 0 do return false
	for !strings.contains(string(f.inbuf[:]), "\r\n") {
		if fb_fill(f, 2000) != .Message do return false
	}
	end := strings.index(string(f.inbuf[:]), "\r\n")
	if !strings.has_prefix(string(f.inbuf[:end]), "\x00AUTH EXTERNAL ") do return false
	remove_range(&f.inbuf, 0, end + 2)
	ok := "OK 0123456789abcdef0123456789abcdef\r\n"
	fb_send(f, transmute([]u8)ok)
	for len(f.inbuf) < 7 {
		if fb_fill(f, 2000) != .Message do return false
	}
	if string(f.inbuf[:7]) != "BEGIN\r\n" do return false
	remove_range(&f.inbuf, 0, 7)
	for {
		g, st := fb_recv(f, 2000)
		if st != .Message do return false
		switch g.member {
		case "Hello":
			body: [dynamic]u8
			defer delete(body)
			fb_str(&body, FB_APP_NAME)
			fb_answer(f, g, "org.freedesktop.DBus", "s", body[:])
		case "AddMatch":
			r := Fb_Rd{b = g.body}
			append(&f.rules, strings.clone(fb_r_str(&r), runtime.heap_allocator()))
		case "Embed":
			body: [dynamic]u8
			defer delete(body)
			fb_str(&body, FB_REGISTRY)
			fb_str(&body, FB_ROOT)
			fb_answer(f, g, FB_REGISTRY, "(so)", body[:])
		case "GetRegisteredEvents":
			body: [dynamic]u8 // an empty a(ss), its padding included
			defer delete(body)
			fb_u32(&body, 0)
			fb_pad(&body, 8)
			fb_answer(f, g, FB_REGISTRY, "a(ss)", body[:])
			return true
		}
	}
}

@(private = "file")
fb_main :: proc(f: ^Fake) {
	defer sync.atomic_store(&f.stage, FB_STAGE_DONE)
	defer delete(f.inbuf)
	if !fb_handshake(f) {
		f.failure = "the app did not get through the handshake"
		if f.conn > 0 do posix.close(f.conn)
		return
	}
	defer posix.close(f.conn)
	f.scenario(f)
}

// Starts the fake bus: its socket listens when this returns, so the app's
// connect succeeds at once.
@(private = "file")
fb_start :: proc(f: ^Fake, name: string, scenario: proc(f: ^Fake)) -> (address: string) {
	f.path = fmt.aprintf("/tmp/gler-dbus-test-%d-%s.sock", posix.getpid(), name)
	f.scenario = scenario
	f.serial = 1000
	cpath := strings.clone_to_cstring(f.path, context.temp_allocator)
	posix.unlink(cpath)
	addr: posix.sockaddr_un
	addr.sun_family = .UNIX
	for i in 0 ..< len(f.path) do addr.sun_path[i] = c.char(f.path[i])
	f.listener = posix.socket(.UNIX, .STREAM)
	if posix.bind(f.listener, (^posix.sockaddr)(&addr), posix.socklen_t(size_of(addr))) != .OK || posix.listen(f.listener, 4) != .OK {
		f.failure = "cannot listen"
		return ""
	}
	f.thread = thread.create_and_start_with_poly_data(f, fb_main)
	return fmt.tprintf("unix:path=%s", f.path)
}

// Joins the thread and removes the socket and what the thread kept.
@(private = "file")
fb_finish :: proc(f: ^Fake) {
	if f.thread != nil {
		thread.join(f.thread)
		thread.destroy(f.thread)
	}
	posix.close(f.listener)
	posix.unlink(strings.clone_to_cstring(f.path, context.temp_allocator))
	for r in f.replies do fb_reply_free(r)
	for r in f.rules do delete(r, runtime.heap_allocator())
	h := runtime.heap_allocator()
	for s in f.seen {
		delete(s.path, h)
		delete(s.interface, h)
		delete(s.member, h)
		delete(s.signature, h)
		delete(s.body, h)
	}
	delete(f.seen)
	delete(f.replies)
	delete(f.rules)
	delete(f.removed)
	delete(f.path)
}

// Drives the app until the fake bus is at `stage`.
@(private = "file")
fb_pump :: proc(ui: ^gler.UI, f: ^Fake, stage: int) -> bool {
	if f.thread == nil do return false
	start := time.now()
	for sync.atomic_load(&f.stage) < stage {
		if time.since(start) > 5 * time.Second do return false
		_ = gler.wait(ui)
		time.sleep(100 * time.Microsecond)
	}
	return true
}

@(private = "file")
fb_ui :: proc(address: string) -> ^gler.UI {
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, a11y_bus = address})
	gler.mount(ui, gler.col(id = "form", children = {
		gler.text("Hello", id = "hello"),
		gler.button("Save", Msg.Inc, id = "save"),
	}))
	gler.update(ui)
	return ui
}

@(private = "file")
fb_obj_path :: proc(node: gler.Node) -> string {
	return fmt.tprintf("/org/a11y/atspi/accessible/%d_%d", node.index, node.gen)
}

// Round trips for the tree: the root's and the window's children, a
// label's text, a node that does not exist, a call with the wrong arguments.
@(private = "file")
fb_scenario_tree :: proc(f: ^Fake) {
	text_body :: proc(start, end: i32) -> [dynamic]u8 {
		b: [dynamic]u8
		fb_u32(&b, u32(start))
		fb_u32(&b, u32(end))
		return b
	}
	call :: proc(f: ^Fake, path, iface, member, sig: string, body: []u8) {
		r, ok := fb_call(f, {path = path, interface = iface, member = member, signature = sig, body = body})
		if !ok do f.failure = "no reply"
		append(&f.replies, r)
	}
	ACC :: "org.a11y.atspi.Accessible"
	call(f, FB_ROOT, ACC, "GetChildren", "", nil)
	call(f, f.calls[0], ACC, "GetChildren", "", nil)
	all := text_body(0, -1)
	part := text_body(1, 3)
	defer delete(all)
	defer delete(part)
	call(f, f.calls[1], "org.a11y.atspi.Text", "GetText", "ii", all[:])
	call(f, f.calls[1], "org.a11y.atspi.Text", "GetText", "ii", part[:])
	call(f, "/org/a11y/atspi/accessible/9999_9999", ACC, "GetChildren", "", nil)
	call(f, f.calls[1], "org.a11y.atspi.Text", "GetText", "", nil)
}

// The app's replies come from the published tree: the window is the root's
// only child, the controls are the window's, and a label's text is read by
// character range. Bad paths and arguments are errors for the caller.
@(test)
dbus_answers_tree_requests :: proc(t: ^testing.T) {
	f: Fake
	addr := fb_start(&f, "tree", fb_scenario_tree)
	defer fb_finish(&f)
	ui := fb_ui(addr)
	defer gler.destroy(ui)
	tree := gler.a11y_tree(ui)
	window := tree[0]
	hello := gler.find(ui, "hello")
	f.calls[0] = fb_obj_path(window.node)
	f.calls[1] = fb_obj_path(hello)
	if !testing.expect(t, fb_pump(ui, &f, FB_STAGE_DONE), "the scenario ended") do return
	testing.expect_value(t, f.failure, "")
	if !testing.expect_value(t, len(f.replies), 6) do return

	root := f.replies[0]
	testing.expect(t, root.type == 2 && root.signature == "a(so)", "root's children reply")
	refs := fb_refs(root.body)
	if testing.expect_value(t, len(refs), 1) {
		testing.expect_value(t, refs[0], [2]string{FB_APP_NAME, f.calls[0]})
	}
	kids := fb_refs(f.replies[1].body)
	if testing.expect_value(t, len(kids), len(window.children)) {
		for k, i in window.children do testing.expect_value(t, kids[i], [2]string{FB_APP_NAME, fb_obj_path(tree[k].node)})
	}
	for r, i in f.replies[2:4] {
		testing.expect_value(t, r.type, u8(2))
		testing.expect_value(t, r.signature, "s")
		rd := Fb_Rd{b = r.body}
		testing.expect_value(t, fb_r_str(&rd), "Hello" if i == 0 else "el")
	}
	testing.expect_value(t, f.replies[4].type, u8(3))
	testing.expect_value(t, f.replies[4].error_name, "org.freedesktop.DBus.Error.UnknownObject")
	testing.expect_value(t, f.replies[5].type, u8(3))
	testing.expect_value(t, f.replies[5].error_name, "org.freedesktop.DBus.Error.InvalidArgs")
}

// The match rules the app registers name the registry as the only sender of
// listener news, and watch the bus's name changes.
@(private = "file")
fb_scenario_rules :: proc(f: ^Fake) {}

@(test)
dbus_match_rules_pin_the_senders :: proc(t: ^testing.T) {
	f: Fake
	addr := fb_start(&f, "rules", fb_scenario_rules)
	defer fb_finish(&f)
	ui := fb_ui(addr)
	defer gler.destroy(ui)
	if !testing.expect(t, fb_pump(ui, &f, FB_STAGE_DONE), "the scenario ended") do return
	testing.expect_value(t, f.failure, "")
	registered, deregistered, owners := false, false, false
	for rule in f.rules {
		if strings.contains(rule, "member='EventListenerRegistered'") do registered = strings.contains(rule, "sender='org.a11y.atspi.Registry'")
		if strings.contains(rule, "member='EventListenerDeregistered'") do deregistered = strings.contains(rule, "sender='org.a11y.atspi.Registry'")
		if strings.contains(rule, "member='NameOwnerChanged'") do owners = strings.contains(rule, "sender='org.freedesktop.DBus'")
	}
	testing.expect(t, registered, "EventListenerRegistered only from the registry")
	testing.expect(t, deregistered, "EventListenerDeregistered only from the registry")
	testing.expect(t, owners, "NameOwnerChanged from the bus")
}

// A message split across several writes is answered once it is whole.
@(private = "file")
fb_scenario_split :: proc(f: ^Fake) {
	b := fb_build({type = 1, serial = 77, path = FB_ROOT, interface = "org.a11y.atspi.Accessible", member = "GetChildren", sender = ":1.9", destination = FB_APP_NAME})
	defer delete(b)
	third := len(b) / 3
	for piece in ([3][]u8{b[:10], b[10:third + 10], b[third + 10:]}) {
		fb_send(f, piece)
		time.sleep(5 * time.Millisecond)
	}
	for {
		g, st := fb_recv(f, 2000)
		if st != .Message do break
		if g.reply_serial == 77 {
			f.answered = 1 if g.type == 2 else 2
			break
		}
	}
}

@(test)
dbus_reassembles_split_messages :: proc(t: ^testing.T) {
	f: Fake
	addr := fb_start(&f, "split", fb_scenario_split)
	defer fb_finish(&f)
	ui := fb_ui(addr)
	defer gler.destroy(ui)
	if !testing.expect(t, fb_pump(ui, &f, FB_STAGE_DONE), "the scenario ended") do return
	testing.expect_value(t, f.failure, "")
	testing.expect_value(t, f.answered, 1)
}

// Hundreds of calls in one write: each is answered, in order, though the
// replies are more than the socket takes at once (the rest goes out as the
// peer reads).
@(private = "file")
fb_scenario_burst :: proc(f: ^Fake) {
	all: [dynamic]u8
	defer delete(all)
	first := f.serial + 1
	for _ in 0 ..< f.burst {
		f.serial += 1
		b := fb_build({type = 1, serial = f.serial, path = FB_ROOT, interface = "org.a11y.atspi.Accessible", member = "GetIndexInParent", sender = ":1.9", destination = FB_APP_NAME})
		append(&all, ..b[:])
		delete(b)
	}
	fb_send(f, all[:])
	time.sleep(20 * time.Millisecond) // the app's replies pile up unread
	for i in 0 ..< f.burst {
		g, st := fb_recv(f, 3000)
		if st != .Message {
			f.failure = "the replies stopped"
			return
		}
		if g.type != 2 || g.reply_serial != first + u32(i) || g.signature != "i" {
			f.failure = "a reply is wrong or out of order"
			return
		}
		f.answered += 1
	}
}

@(test)
dbus_answers_a_burst_of_calls_in_order :: proc(t: ^testing.T) {
	f: Fake
	f.burst = 12000 // more than one turn of the app reads
	addr := fb_start(&f, "burst", fb_scenario_burst)
	defer fb_finish(&f)
	ui := fb_ui(addr)
	defer gler.destroy(ui)
	if !testing.expect(t, fb_pump(ui, &f, FB_STAGE_DONE), "the scenario ended") do return
	testing.expect_value(t, f.failure, "")
	testing.expect_value(t, f.answered, 12000)
}

// Hostile bytes after the handshake.
@(private = "file")
fb_scenario_bad :: proc(f: ^Fake) {
	fb_send(f, f.bad)
	switch {
	case f.hold_ms > 0:
		// Not all of a message: the app waits for the rest.
		f.closed = fb_wait_eof(f, f.hold_ms)
	case f.closes:
		f.closed = fb_wait_eof(f, 3000)
	case:
		// Ignored: the app still answers.
		r, ok := fb_call(f, {path = FB_ROOT, interface = "org.a11y.atspi.Accessible", member = "GetChildren"})
		if !ok do f.failure = "no reply after the bad message"
		f.answered = 1 if r.type == 2 else 0
		fb_reply_free(r)
	}
}

@(private = "file")
Fb_Bad :: struct {
	name:    string,
	bytes:   []u8,
	closes:  bool, // the app drops the connection
	hold_ms: int,  // or waits for the rest of it
}

// Malformed messages from the bus never crash the app: it drops the
// connection (accessibility is off from then on) or waits for the rest, and
// the UI goes on.
@(test)
dbus_malformed_messages_do_not_crash :: proc(t: ^testing.T) {
	// The header field with a one-character container signature (A11Y-1).
	paren := fb_raw(0, 1, 8, {9, 1, '(', 0, 0, 0, 0, 0})
	brace := fb_raw(0, 1, 8, {9, 1, '{', 0, 0, 0, 0, 0})
	endian := fb_raw(0, 1, 0, nil)
	endian[0] = 'x'
	huge_body := fb_raw(max(u32), 1, 0, nil)
	huge_fields := fb_raw(0, 1, u32(max(i32)), nil)
	zero_serial := fb_raw(0, 0, 0, nil)
	version := fb_raw(0, 1, 0, nil)
	version[3] = 2
	long_string := fb_raw(0, 1, 8, {1, 1, 'o', 0, 0xff, 0xff, 0, 0})
	long_array := fb_raw(0, 1, 12, {9, 2, 'a', 'y', 0, 0, 0, 0, 0xff, 0xff, 0xff, 0xff})
	no_type := fb_raw(0, 1, 8, {9, 0, 0, 0, 0, 0, 0, 0})
	nested: [dynamic]u8
	append(&nested, 9, 1, 'v', 0)
	for _ in 0 ..< 100 do append(&nested, 1, 'v', 0)
	append(&nested, 1, 'y', 0, 0)
	deep := fb_raw(0, 1, u32(len(nested)), nested[:])
	unknown := fb_raw(0, 1, 0, nil)
	unknown[1] = 9
	invalid := fb_raw(0, 1, 0, nil) // type 0 is INVALID
	invalid[1] = 0
	both := fb_raw(40 * 1024 * 1024, 1, 40 * 1024 * 1024, nil) // each within the limit, together not
	short_head := fb_raw(0, 1, 0, nil)
	short_body := fb_raw(100, 1, 0, nil)
	defer {
		for b in ([]^[dynamic]u8{&paren, &brace, &endian, &huge_body, &huge_fields, &zero_serial, &version, &long_string, &long_array, &no_type, &deep, &unknown, &invalid, &both, &short_head, &short_body, &nested}) {
			delete(b^)
		}
	}
	cases := []Fb_Bad {
		{"( signature", paren[:], true, 0},
		{"{ signature", brace[:], true, 0},
		{"wrong endianness byte", endian[:], true, 0},
		{"oversized body", huge_body[:], true, 0},
		{"oversized fields", huge_fields[:], true, 0},
		{"zero serial", zero_serial[:], true, 0},
		{"protocol version 2", version[:], true, 0},
		{"string longer than its fields", long_string[:], true, 0},
		{"array longer than its fields", long_array[:], true, 0},
		{"empty signature", no_type[:], true, 0},
		{"variants nested too deep", deep[:], true, 0},
		{"unknown message type", unknown[:], false, 0},
		{"message type 0", invalid[:], true, 0},
		{"header and body over the limit together", both[:], true, 0},
		{"truncated header", short_head[:10], false, 50},
		{"truncated body", short_body[:], false, 50},
	}
	for c, i in cases {
		f: Fake
		f.bad, f.closes, f.hold_ms = c.bytes, c.closes, c.hold_ms
		addr := fb_start(&f, fmt.tprintf("bad%d", i), fb_scenario_bad)
		ui := fb_ui(addr)
		finished := fb_pump(ui, &f, FB_STAGE_DONE)
		// The app goes on after the connection ended, too.
		for _ in 0 ..< 3 do _ = gler.wait(ui)
		gler.update(ui)
		alive := gler.find(ui, "hello") != {}
		gler.destroy(ui)
		fb_finish(&f)
		testing.expectf(t, finished, "%s: the scenario ended", c.name)
		testing.expectf(t, f.failure == "", "%s: %s", c.name, f.failure)
		testing.expectf(t, f.closed == c.closes, "%s: the app %s the connection", c.name, "dropped" if f.closed else "kept")
		testing.expectf(t, alive, "%s: the UI is intact", c.name)
		if !c.closes && c.hold_ms == 0 do testing.expectf(t, f.answered == 1, "%s: the app still answers", c.name)
	}
}

// Sends `signals` after the handshake, changes the UI, and counts the event
// signals the app raises for the change.
@(private = "file")
fb_scenario_events :: proc(f: ^Fake) {
	for s in f.signals do fb_send_msg(f, s)
	// Answered after the signals were handled, in order.
	r, ok := fb_call(f, {path = FB_ROOT, interface = "org.a11y.atspi.Accessible", member = "GetChildren"})
	fb_reply_free(r)
	if !ok {
		f.failure = "no reply"
		return
	}
	sync.atomic_store(&f.stage, 1)
	start := time.now()
	for !sync.atomic_load(&f.go) {
		if time.since(start) > 5 * time.Second {
			f.failure = "the app did not change"
			return
		}
		time.sleep(100 * time.Microsecond)
	}
	// The change was made before `go`: its events (if anyone listens) go out
	// before this reply.
	r, ok = fb_call(f, {path = FB_ROOT, interface = "org.a11y.atspi.Accessible", member = "GetChildren"})
	fb_reply_free(r)
	if !ok do f.failure = "no reply"
}

@(private = "file")
fb_listener_signal :: proc(sender, member: string, args: []string) -> Fb_Msg {
	body: [dynamic]u8
	for a in args do fb_str(&body, a)
	sig := "ss" if len(args) == 2 else "sss"
	if sender == "org.freedesktop.DBus" {
		return {type = 4, path = "/org/freedesktop/DBus", interface = "org.freedesktop.DBus", member = member, sender = sender, signature = sig, body = body[:]}
	}
	return {type = 4, path = "/org/a11y/atspi/registry", interface = "org.a11y.atspi.Registry", member = member, sender = sender, signature = sig, body = body[:]}
}

// How many event signals the app raised for a change of its UI after
// `signals` reached it.
@(private = "file")
fb_events_after :: proc(t: ^testing.T, name: string, signals: []Fb_Msg) -> int {
	events, _ := fb_change_events(t, name, signals, proc(ui: ^gler.UI) {gler.set_text(ui, gler.find(ui, "hello"), "Changed")})
	return events
}

// The event signals the app raised for `change` after `signals` reached
// it: all of them, and its BoundsChanged.
@(private = "file")
fb_change_events :: proc(t: ^testing.T, name: string, signals: []Fb_Msg, change: proc(ui: ^gler.UI)) -> (events, bounds: int) {
	f: Fake
	f.signals = signals
	addr := fb_start(&f, name, fb_scenario_events)
	defer fb_finish(&f)
	ui := fb_ui(addr)
	defer gler.destroy(ui)
	if !testing.expect(t, fb_pump(ui, &f, 1), "the app is up") do return -1, -1
	change(ui)
	sync.atomic_store(&f.go, true)
	testing.expect(t, fb_pump(ui, &f, FB_STAGE_DONE), "the scenario ended")
	testing.expect_value(t, f.failure, "")
	return f.events, f.bounds
}

@(private = "file")
fb_free_bodies :: proc(msgs: []Fb_Msg) {
	for m in msgs do delete(m.body)
}

// Whoever else is on the accessibility bus can send EventListenerRegistered:
// only the registry is believed. Without listeners the app builds no tree and
// raises no events; a forged listener must not change that (A11Y-2).
@(test)
dbus_believes_only_the_registry_about_listeners :: proc(t: ^testing.T) {
	// The registry's own news turns events on...
	real := [1]Fb_Msg{fb_listener_signal(FB_REGISTRY, "EventListenerRegistered", {":1.77", "object:"})}
	defer fb_free_bodies(real[:])
	testing.expect(t, fb_events_after(t, "real", real[:]) > 0, "a registered listener gets events")

	// ...a stranger's does not, however many names it invents.
	forged: [40]Fb_Msg
	defer fb_free_bodies(forged[:])
	for i in 0 ..< len(forged) do forged[i] = fb_listener_signal(":1.99", "EventListenerRegistered", {fmt.tprintf(":1.%d", 1000 + i), "object:"})
	testing.expect_value(t, fb_events_after(t, "forged", forged[:]), 0)
}

// Bounds change with every scroll and animation and update no client's
// cache: as at-spi2-core's bridge, the app sends them only when a listener
// registered for them (in the registry's form or as the client wrote it),
// and the rest of the events still to the others.
@(test)
dbus_sends_bounds_only_to_who_asks :: proc(t: ^testing.T) {
	Case :: struct {
		events: []string,
		bounds: bool,
	}
	cases := []Case {
		{{"object:"}, true},
		{{"Object:BoundsChanged:"}, true},
		{{"object:bounds-changed"}, true},
		{{""}, true},
		{{"object:state-changed", "object:children-changed", "focus:", "window:"}, false},
		{{"object:bounds-changed:detail"}, false},
	}
	// The window shrinks (every box moves) and a label changes (its name).
	change :: proc(ui: ^gler.UI) {
		gler.set_window_size(ui, {300, 200})
		gler.set_text(ui, gler.find(ui, "hello"), "Changed")
	}
	for c, k in cases {
		signals := make([]Fb_Msg, len(c.events))
		defer {
			for s in signals do delete(s.body)
			delete(signals)
		}
		for e, j in c.events do signals[j] = fb_listener_signal(FB_REGISTRY, "EventListenerRegistered", {":1.77", e})
		events, bounds := fb_change_events(t, fmt.tprintf("bounds%d", k), signals, change)
		testing.expectf(t, events > 0, "%v: the app raised events", c.events)
		testing.expectf(t, (bounds > 0) == c.bounds, "%v: %d BoundsChanged", c.events, bounds)
	}
	// Deregistering the bounds events ends them; the rest go on.
	join := fb_listener_signal(FB_REGISTRY, "EventListenerRegistered", {":1.77", "object:bounds-changed"})
	name := fb_listener_signal(FB_REGISTRY, "EventListenerRegistered", {":1.77", "object:property-change"})
	leave := fb_listener_signal(FB_REGISTRY, "EventListenerDeregistered", {":1.77", "object:bounds-changed"})
	defer {
		delete(join.body)
		delete(name.body)
		delete(leave.body)
	}
	events, bounds := fb_change_events(t, "deregistered", {join, name, leave}, change)
	testing.expect(t, events > 0, "the other listener stays")
	testing.expect_value(t, bounds, 0)
}

// A listener that leaves the bus is forgotten, on the bus's word alone
// (A11Y-2): the registry may not say so, and nobody else may either.
@(test)
dbus_forgets_listeners_that_leave_the_bus :: proc(t: ^testing.T) {
	join := fb_listener_signal(FB_REGISTRY, "EventListenerRegistered", {":1.77", "object:"})
	leave := fb_listener_signal("org.freedesktop.DBus", "NameOwnerChanged", {":1.77", ":1.77", ""})
	forged_leave := fb_listener_signal(":1.99", "NameOwnerChanged", {":1.77", ":1.77", ""})
	forged_leave.interface = "org.freedesktop.DBus"
	forged_leave.path = "/org/freedesktop/DBus"
	defer {
		delete(join.body)
		delete(leave.body)
		delete(forged_leave.body)
	}
	testing.expect_value(t, fb_events_after(t, "left", {join, leave}), 0)
	testing.expect(t, fb_events_after(t, "stayed", {join, forged_leave}) > 0, "a stranger cannot remove listeners")
}

// A UI over `root` that talks to the fake bus at `address`.
@(private = "file")
fb_ui_of :: proc(address: string, root: gler.Desc) -> ^gler.UI {
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, a11y_bus = address})
	gler.mount(ui, root)
	gler.update(ui)
	return ui
}

// Makes the calls of `f.script`, in order, and keeps the replies.
@(private = "file")
fb_scenario_script :: proc(f: ^Fake) {
	for m in f.script {
		r, ok := fb_call(f, m)
		if !ok {
			f.failure = "no reply"
			return
		}
		append(&f.replies, r)
	}
}

@(private = "file")
fb_body :: proc() -> [dynamic]u8 {
	return make([dynamic]u8, context.temp_allocator)
}

@(private = "file")
fb_reply_str :: proc(r: Fb_Reply) -> string {
	rd := Fb_Rd{b = r.body}
	return fb_r_str(&rd)
}

// What the object interfaces answer: a combo box's choice is its text, an
// empty interface name asks every interface, a text insertion counts
// characters, a word is its characters and the spaces after it from any
// offset in them, an argument list too short is an error for the caller, and
// so is setting a value that was refused.
@(test)
dbus_answers_text_and_property_requests :: proc(t: ^testing.T) {
	f: Fake
	addr := fb_start(&f, "text", fb_scenario_script)
	defer fb_finish(&f)
	ui := fb_ui_of(addr, gler.col(children = {
		gler.dropdown({"Red", "Blue"}, 1, id = "color", label = "Color"),
		gler.input("ab", id = "query", label = "Query"),
		gler.text("a   b", id = "spaced"),
		gler.slider(5, 0, 10, 1, id = "volume", disabled = true, label = "Volume"),
	}))
	defer gler.destroy(ui)
	color, query, spaced, volume := fb_obj_path(gler.find(ui, "color")), fb_obj_path(gler.find(ui, "query")), fb_obj_path(gler.find(ui, "spaced")), fb_obj_path(gler.find(ui, "volume"))
	TEXT :: "org.a11y.atspi.Text"
	PROPS :: "org.freedesktop.DBus.Properties"

	whole := fb_body()
	fb_u32(&whole, 0)
	fb_u32(&whole, max(u32)) // -1: to the end
	all_props := fb_body()
	fb_str(&all_props, "")
	one_prop := fb_body()
	fb_str(&one_prop, "")
	fb_str(&one_prop, "CharacterCount")
	insert := fb_body()
	fb_u32(&insert, 1)
	fb_str(&insert, "é€x")
	fb_u32(&insert, 2) // two characters: é and €
	word := fb_body()
	fb_u32(&word, 2) // inside the spaces
	fb_u32(&word, 1) // word granularity
	set := fb_body()
	fb_str(&set, "org.a11y.atspi.Value")
	fb_str(&set, "CurrentValue")
	fb_sig(&set, "d")
	fb_pad(&set, 8)
	nine := transmute([8]u8)f64le(9)
	append(&set, ..nine[:])
	short_args := fb_body()
	fb_u32(&short_args, 0) // GetText takes two numbers
	f.script = {
		{path = color, interface = TEXT, member = "GetText", signature = "ii", body = whole[:]},
		{path = color, interface = PROPS, member = "GetAll", signature = "s", body = all_props[:]},
		{path = color, interface = PROPS, member = "Get", signature = "ss", body = one_prop[:]},
		{path = query, interface = "org.a11y.atspi.EditableText", member = "InsertText", signature = "isi", body = insert[:]},
		{path = spaced, interface = TEXT, member = "GetStringAtOffset", signature = "iu", body = word[:]},
		{path = volume, interface = PROPS, member = "Set", signature = "ssv", body = set[:]},
		{path = query, interface = "org.a11y.atspi.Accessible", member = "GetChildAtIndex", signature = "i"},
		{path = query, interface = TEXT, member = "GetText", signature = "ii", body = short_args[:]},
	}
	if !testing.expect(t, fb_pump(ui, &f, FB_STAGE_DONE), "the scenario ended") do return
	testing.expect_value(t, f.failure, "")
	if !testing.expect_value(t, len(f.replies), len(f.script)) do return
	rs := f.replies[:]

	testing.expect_value(t, rs[0].type, u8(2))
	testing.expect_value(t, fb_reply_str(rs[0]), "Blue")
	testing.expect_value(t, rs[1].signature, "a{sv}")
	rd := Fb_Rd{b = rs[1].body}
	testing.expect(t, rs[1].type == 2 && fb_r_u32(&rd) > 0, "an empty interface name lists the properties of all")
	testing.expect_value(t, rs[2].type, u8(2))
	testing.expect_value(t, rs[2].signature, "v")
	rd = Fb_Rd{b = rs[2].body[4:]} // the variant's signature "i", then the number
	testing.expect_value(t, fb_r_u32(&rd), 4)

	testing.expect_value(t, rs[3].type, u8(2))
	testing.expect_value(t, gler.get_text(ui, gler.find(ui, "query")), "aé€b")

	testing.expect_value(t, rs[4].type, u8(2))
	testing.expect_value(t, rs[4].signature, "sii")
	rd = Fb_Rd{b = rs[4].body}
	testing.expect_value(t, fb_r_str(&rd), "a   ")
	testing.expect_value(t, fb_r_u32(&rd), 0)
	testing.expect_value(t, fb_r_u32(&rd), 4)

	for i in 5 ..= 7 {
		testing.expectf(t, rs[i].type == 3 && rs[i].error_name == "org.freedesktop.DBus.Error.InvalidArgs", "call %d is an error for the caller: %v %s", i, rs[i].type, rs[i].error_name)
	}
	testing.expect_value(t, gler.slider_value(ui, gler.find(ui, "volume")), 5)
}

// Behind an open dialog a node is not enabled or sensitive: nothing can be
// done to it.
@(test)
dbus_states_of_inert_nodes_are_insensitive :: proc(t: ^testing.T) {
	f: Fake
	addr := fb_start(&f, "inert", fb_scenario_script)
	defer fb_finish(&f)
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, a11y_bus = addr})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.button("Save", Msg.Inc, id = "save")}))
	gler.mount(ui, gler.dialog(id = "dialog", children = {gler.button("OK", Msg.Inc, id = "ok")}))
	gler.open_dialog(ui, gler.find(ui, "dialog"))
	gler.update(ui)
	f.script = {
		{path = fb_obj_path(gler.find(ui, "save")), interface = "org.a11y.atspi.Accessible", member = "GetState"},
		{path = fb_obj_path(gler.find(ui, "ok")), interface = "org.a11y.atspi.Accessible", member = "GetState"},
	}
	if !testing.expect(t, fb_pump(ui, &f, FB_STAGE_DONE), "the scenario ended") do return
	testing.expect_value(t, f.failure, "")
	if !testing.expect_value(t, len(f.replies), 2) do return
	ENABLED, SENSITIVE :: u32(1 << 8), u32(1 << 24)
	for r, i in f.replies {
		testing.expect_value(t, r.signature, "au")
		rd := Fb_Rd{b = r.body}
		fb_r_u32(&rd) // the array's length
		bits := fb_r_u32(&rd)
		want := u32(0) if i == 0 else ENABLED | SENSITIVE
		testing.expect_value(t, bits & (ENABLED | SENSITIVE), want)
	}
}

// Children that left are announced last first, so each index still names the
// child it did in the client's list when its turn comes.
@(test)
dbus_announces_removed_children_last_first :: proc(t: ^testing.T) {
	join := fb_listener_signal(FB_REGISTRY, "EventListenerRegistered", {":1.77", "object:"})
	defer delete(join.body)
	f: Fake
	f.signals = {join}
	addr := fb_start(&f, "removal", fb_scenario_events)
	defer fb_finish(&f)
	ui := fb_ui_of(addr, gler.col(id = "list", children = {
		gler.text("a", id = "t0"), gler.text("b", id = "t1"), gler.text("c", id = "t2"), gler.text("d", id = "t3"), gler.text("e", id = "t4"),
	}))
	defer gler.destroy(ui)
	if !testing.expect(t, fb_pump(ui, &f, 1), "the app is up") do return
	for id in ([]string{"t1", "t2", "t3"}) do gler.remove(ui, gler.find(ui, id))
	sync.atomic_store(&f.go, true)
	testing.expect(t, fb_pump(ui, &f, FB_STAGE_DONE), "the scenario ended")
	testing.expect_value(t, f.failure, "")
	if testing.expect_value(t, len(f.removed), 3) do testing.expect_value(t, [3]i32{f.removed[0], f.removed[1], f.removed[2]}, [3]i32{3, 2, 1})
}

// Calls with big answers that the caller never reads: past the output
// buffer's ceiling the app drops the connection, rather than keep them all.
@(private = "file")
fb_scenario_flood :: proc(f: ^Fake) {
	all: [dynamic]u8
	defer delete(all)
	for _ in 0 ..< f.burst {
		f.serial += 1
		b := fb_build({type = 1, serial = f.serial, path = f.calls[0], interface = "org.a11y.atspi.Accessible", member = "GetChildren", sender = ":1.9", destination = FB_APP_NAME})
		append(&all, ..b[:])
		delete(b)
	}
	fb_send(f, all[:])
	// The answers pile up unread: nothing is read here, the hang-up of the
	// connection is all that is watched for.
	start := time.now()
	for time.since(start) < 4 * time.Second && !f.closed {
		pfd := posix.pollfd{fd = f.conn, events = {.IN}}
		posix.poll(&pfd, 1, 0)
		f.closed = .HUP in pfd.revents
		time.sleep(2 * time.Millisecond)
	}
}

@(test)
dbus_drops_a_peer_that_does_not_read_its_answers :: proc(t: ^testing.T) {
	f: Fake
	f.burst = 800
	addr := fb_start(&f, "flood", fb_scenario_flood)
	defer fb_finish(&f)
	kids := make([]gler.Desc, 300, context.temp_allocator)
	for &k in kids do k = gler.text("x")
	ui := fb_ui_of(addr, gler.col(id = "wide", children = kids))
	defer gler.destroy(ui)
	f.calls[0] = fb_obj_path(gler.find(ui, "wide"))
	if !testing.expect(t, fb_pump(ui, &f, FB_STAGE_DONE), "the scenario ended") do return
	testing.expect_value(t, f.failure, "")
	testing.expect(t, f.closed, "the app dropped the connection")
	for _ in 0 ..< 3 do _ = gler.wait(ui)
	testing.expect(t, gler.find(ui, "wide") != {}, "the UI is intact")
}

// A NUL inside an address's path would end the path early: such an address
// is not connected to (the one before the NUL is not what it names).
@(test)
dbus_refuses_a_nul_in_a_socket_path :: proc(t: ^testing.T) {
	f: Fake
	addr := fb_start(&f, "nul", fb_scenario_rules)
	defer fb_finish(&f)
	ui := fb_ui(strings.concatenate({addr, "%00x"}, context.temp_allocator))
	defer gler.destroy(ui)
	testing.expect(t, fb_pump(ui, &f, FB_STAGE_DONE), "the fake bus gave up waiting")
	testing.expect_value(t, f.failure, "the app did not get through the handshake")
}

// Line queries on a textarea that wraps one paragraph over three lines go
// by the laid-out lines, in characters of the value (an IME composition
// showing in it leaves them alone); paragraph queries take the whole of it.
@(test)
dbus_line_queries_follow_wrapping :: proc(t: ^testing.T) {
	f: Fake
	addr := fb_start(&f, "lines", fb_scenario_script)
	defer fb_finish(&f)
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, a11y_bus = addr})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "t.css", "#area { width: 90px; height: 120px; padding: 0; border: none }")
	text := "aé bé cé dé eé fé gé hé iì jé"
	area := gler.mount(ui, gler.textarea(text, id = "area", label = "Area"))
	testing.expect(t, gler.focus(ui, area))
	gler.set_preedit(ui, "ñññ") // at the caret, the end of the value
	gler.update(ui)
	lines := ui.lines[ui.nodes[area.index].line_first:][:ui.nodes[area.index].line_count]
	if !testing.expectf(t, len(lines) >= 3, "%d lines", len(lines)) do return
	chars :: proc(s: string, at: i32) -> u32 {return u32(utf8.rune_count_in_string(s[:at]))}
	l1, l2, l3 := chars(text, lines[1].start), chars(text, lines[2].start), u32(0)
	l3 = chars(text, lines[3].start) if len(lines) > 3 else u32(utf8.rune_count_in_string(text))
	at := l1 + 1 // inside the second line
	TEXT :: "org.a11y.atspi.Text"
	query :: proc(offset, kind: u32) -> [dynamic]u8 {
		b := fb_body()
		fb_u32(&b, offset)
		fb_u32(&b, kind)
		return b
	}
	line, before, after, para := query(at, 3), query(at, 5), query(at, 5), query(at, 4)
	path := fb_obj_path(area)
	f.script = {
		{path = path, interface = TEXT, member = "GetStringAtOffset", signature = "iu", body = line[:]},
		{path = path, interface = TEXT, member = "GetTextBeforeOffset", signature = "iu", body = before[:]},
		{path = path, interface = TEXT, member = "GetTextAfterOffset", signature = "iu", body = after[:]},
		{path = path, interface = TEXT, member = "GetStringAtOffset", signature = "iu", body = para[:]},
	}
	if !testing.expect(t, fb_pump(ui, &f, FB_STAGE_DONE), "the scenario ended") do return
	if !testing.expect_value(t, len(f.replies), len(f.script)) do return
	want := [][2]u32{{l1, l2}, {0, l1}, {l2, l3}, {0, u32(utf8.rune_count_in_string(text))}}
	for r, k in f.replies {
		rd := Fb_Rd{b = r.body}
		s := fb_r_str(&rd)
		start, end := fb_r_u32(&rd), fb_r_u32(&rd)
		testing.expectf(t, start == want[k][0] && end == want[k][1], "call %d: %q [%d, %d), want [%d, %d)", k, s, start, end, want[k][0], want[k][1])
	}
}

// Plays random bytes: whatever the app does with them (answers, ignores,
// drops the connection), it must not crash.
@(private = "file")
fb_scenario_random :: proc(f: ^Fake) {
	fb_send(f, f.bad)
	f.closed = fb_wait_eof(f, 150)
}

// Calls to the app's objects, built valid and then mutated (bytes changed,
// a body cut or grown, the byte order flipped): the app answers, ignores or
// drops the connection, and never crashes; the UI goes on.
@(test)
dbus_random_messages_do_not_crash :: proc(t: ^testing.T) {
	Rng :: struct {
		s: u64,
	}
	next :: proc(r: ^Rng, n: int) -> int {
		r.s ~= r.s << 13
		r.s ~= r.s >> 7
		r.s ~= r.s << 17
		return int(r.s % u64(max(n, 1)))
	}
	PATHS := []string{FB_ROOT, "/org/a11y/atspi/accessible/2_0", "/org/a11y/atspi/accessible/3_0", "/org/a11y/atspi/accessible/9999_7", "/", "/org/a11y/atspi/accessible/x"}
	INTERFACES := []string{"org.a11y.atspi.Accessible", "org.a11y.atspi.Text", "org.a11y.atspi.Action", "org.a11y.atspi.Component", "org.a11y.atspi.Value", "org.a11y.atspi.EditableText", "org.a11y.atspi.Selection", "org.freedesktop.DBus.Properties", "org.freedesktop.DBus.Introspectable", "", "x.y"}
	MEMBERS := []string{"GetChildren", "GetChildAtIndex", "GetState", "GetRole", "GetText", "GetStringAtOffset", "GetTextAtOffset", "DoAction", "GetActions", "Get", "GetAll", "Set", "GetExtents", "SetTextContents", "InsertText", "GetCaretOffset", "SelectChild", "Introspect", "GetAttributes", "Nope"}
	SIGS := []string{"", "s", "i", "ii", "iu", "ss", "ssv", "isi", "u", "a{sv}", "(i)", "v", "ay", "aai", "b", "d", "iiu", "g", "o"}
	r := Rng{0x9e3779b97f4a7c15}
	for round in 0 ..< 40 {
		bad: [dynamic]u8
		for _ in 0 ..< 1 + next(&r, 3) {
			body := make([dynamic]u8, context.temp_allocator)
			for _ in 0 ..< next(&r, 48) do append(&body, u8(next(&r, 256)) if next(&r, 3) == 0 else u8(next(&r, 4)))
			msg := fb_build({
				type = u8(1 + next(&r, 4)) if next(&r, 8) > 0 else u8(next(&r, 256)),
				flags = u8(next(&r, 4)),
				serial = u32(1 + next(&r, 1000)),
				reply_serial = u32(next(&r, 3)),
				path = PATHS[next(&r, len(PATHS))],
				interface = INTERFACES[next(&r, len(INTERFACES))],
				member = MEMBERS[next(&r, len(MEMBERS))],
				destination = FB_APP_NAME,
				sender = FB_REGISTRY,
				signature = SIGS[next(&r, len(SIGS))],
				body = body[:],
			})
			// Mutations: bytes changed (most in the header), the byte order
			// flipped, the end cut.
			for _ in 0 ..< next(&r, 4) {
				at := next(&r, min(len(msg), 64)) if next(&r, 3) > 0 else next(&r, len(msg))
				msg[at] = u8(next(&r, 256))
			}
			if next(&r, 6) == 0 do msg[0] = 'B'
			if next(&r, 8) == 0 do resize(&msg, next(&r, len(msg)))
			append(&bad, ..msg[:])
			delete(msg)
		}
		f: Fake
		f.bad = bad[:]
		addr := fb_start(&f, fmt.tprintf("rnd%d", round), fb_scenario_random)
		ui := fb_ui(addr)
		finished := fb_pump(ui, &f, FB_STAGE_DONE)
		for _ in 0 ..< 3 do _ = gler.wait(ui)
		gler.update(ui)
		alive := gler.find(ui, "hello") != {}
		gler.destroy(ui)
		fb_finish(&f)
		delete(bad)
		testing.expectf(t, finished && f.failure == "", "round %d: the scenario did not end (%s)", round, f.failure)
		testing.expectf(t, alive, "round %d: the UI is not intact", round)
	}
}

// --- sessions: a UI that changes, then calls, and what the app sent ---

// Makes the calls of `f.script` after the UI changed (`go`), keeping the
// replies; the signals the app sends meanwhile are kept in `f.seen`.
@(private = "file")
fb_scenario_session :: proc(f: ^Fake) {
	for s in f.signals do fb_send_msg(f, s)
	r, ok := fb_call(f, {path = FB_ROOT, interface = "org.a11y.atspi.Accessible", member = "GetChildren"})
	fb_reply_free(r)
	if !ok {
		f.failure = "no reply"
		return
	}
	sync.atomic_store(&f.stage, 1)
	start := time.now()
	for !sync.atomic_load(&f.go) {
		if time.since(start) > 5 * time.Second {
			f.failure = "the app did not change"
			return
		}
		time.sleep(100 * time.Microsecond)
	}
	for m in f.script {
		r, ok = fb_call(f, m)
		if !ok {
			f.failure = "no reply"
			return
		}
		append(&f.replies, r)
	}
	// Answered after everything the script made: its events went out before.
	r, ok = fb_call(f, {path = FB_ROOT, interface = "org.a11y.atspi.Accessible", member = "GetChildren"})
	fb_reply_free(r)
	if !ok do f.failure = "no reply"
}

// Starts a fake bus and a UI of `root` (with stylesheet `css`) on it, up to
// the first stage; an event listener has registered (`listen`) or none.
@(private = "file")
fb_open :: proc(f: ^Fake, name: string, root: gler.Desc, css := "", listen := true) -> ^gler.UI {
	if listen {
		f.join = fb_listener_signal(FB_REGISTRY, "EventListenerRegistered", {":1.77", "object:"})
		f.signals = ([^]Fb_Msg)(&f.join)[:1]
	}
	f.record = true
	addr := fb_start(f, name, fb_scenario_session)
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, a11y_bus = addr})
	if css != "" do gler.add_stylesheet(ui, "t.css", css)
	gler.mount(ui, root)
	gler.update(ui)
	if !fb_pump(ui, f, 1) do f.failure = "the app did not come up"
	return ui
}

// Lets the script play against the UI as it is now.
@(private = "file")
fb_run :: proc(t: ^testing.T, f: ^Fake, ui: ^gler.UI, script: []Fb_Msg) -> bool {
	f.script = script
	sync.atomic_store(&f.go, true)
	ok := testing.expect(t, fb_pump(ui, f, FB_STAGE_DONE), "the scenario ended")
	testing.expect_value(t, f.failure, "")
	return ok && f.failure == "" && len(f.replies) == len(script)
}

@(private = "file")
fb_close :: proc(f: ^Fake, ui: ^gler.UI) {
	gler.destroy(ui)
	fb_finish(f)
	delete(f.join.body)
}

// A call's arguments: numbers (as i32 or u32), strings of the call.
@(private = "file")
fb_nums :: proc(vals: ..i32) -> []u8 {
	b := fb_body()
	for v in vals do fb_u32(&b, u32(v))
	return b[:]
}

@(private = "file")
fb_reply_bool :: proc(r: Fb_Reply) -> bool {
	rd := Fb_Rd{b = r.body}
	return r.type == 2 && r.signature == "b" && fb_r_u32(&rd) != 0
}

@(private = "file")
fb_reply_i32 :: proc(r: Fb_Reply) -> i32 {
	rd := Fb_Rd{b = r.body}
	return i32(fb_r_u32(&rd))
}

// The entries of an a{ss} reply.
@(private = "file")
fb_attrs :: proc(r: Fb_Reply) -> map[string]string {
	out := make(map[string]string, context.temp_allocator)
	rd := Fb_Rd{b = r.body}
	n := int(fb_r_u32(&rd))
	fb_r_align(&rd, 8)
	end := rd.pos + n
	for rd.pos < end {
		fb_r_align(&rd, 8)
		key := fb_r_str(&rd)
		out[key] = fb_r_str(&rd)
	}
	return out
}

// The two words of an au reply's states.
@(private = "file")
fb_reply_states :: proc(r: Fb_Reply) -> [2]u32 {
	rd := Fb_Rd{b = r.body}
	fb_r_u32(&rd)
	return {fb_r_u32(&rd), fb_r_u32(&rd)}
}

// An object as the cache lists it.
@(private = "file")
Fb_Item :: struct {
	path:     string,
	parent:   string,
	index:    i32,
	children: i32,
	ifaces:   []string,
	name:     string,
	role:     u32,
	desc:     string,
	states:   [2]u32,
}

// Reads one cache item (the struct at the reader).
@(private = "file")
fb_r_item :: proc(r: ^Fb_Rd) -> (item: Fb_Item) {
	fb_r_align(r, 8)
	ref :: proc(r: ^Fb_Rd) -> (name, path: string) {
		fb_r_align(r, 8)
		return fb_r_str(r), fb_r_str(r)
	}
	_, item.path = ref(r)
	ref(r) // the application
	_, item.parent = ref(r)
	item.index = i32(fb_r_u32(r))
	item.children = i32(fb_r_u32(r))
	n := int(fb_r_u32(r))
	end := r.pos + n
	ifaces := make([dynamic]string, context.temp_allocator)
	for r.pos < end do append(&ifaces, fb_r_str(r))
	item.ifaces = ifaces[:]
	item.name = fb_r_str(r)
	item.role = fb_r_u32(r)
	item.desc = fb_r_str(r)
	fb_r_u32(r)
	item.states = {fb_r_u32(r), fb_r_u32(r)}
	return
}

@(private = "file")
fb_items :: proc(r: Fb_Reply) -> []Fb_Item {
	rd := Fb_Rd{b = r.body}
	n := int(fb_r_u32(&rd))
	fb_r_align(&rd, 8)
	end := rd.pos + n
	out := make([dynamic]Fb_Item, context.temp_allocator)
	for rd.pos < end do append(&out, fb_r_item(&rd))
	return out[:]
}

// An Object event's kind, its two details and its text (when the value is a
// string).
@(private = "file")
fb_event :: proc(s: Fb_Signal) -> (kind: string, d1, d2: i32, text: string) {
	rd := Fb_Rd{b = s.body}
	kind = fb_r_str(&rd)
	d1, d2 = i32(fb_r_u32(&rd)), i32(fb_r_u32(&rd))
	sig := int(rd.b[rd.pos])
	if sig == 1 && rd.b[rd.pos + 1] == 's' {
		rd.pos += 3
		text = fb_r_str(&rd)
	}
	return
}

@(private = "file")
CACHE_PATH :: "/org/a11y/atspi/cache"

// The cache holds every object: the application root, the window and each
// node of the tree, with the parent, the index in it, the child count, the
// interfaces, name, role, description and states a client would ask for one
// by one.
@(test)
dbus_cache_lists_every_object :: proc(t: ^testing.T) {
	f: Fake
	ui := fb_open(&f, "cache", gler.col(id = "form", children = {
		gler.text("Hello", id = "hello"),
		gler.button("Save", Msg.Inc, id = "save", tooltip = "Saves it"),
		gler.input("x", id = "query", label = "Query", required = true),
		gler.heading("Title", 2, id = "title"),
	}))
	defer fb_close(&f, ui)
	if !fb_run(t, &f, ui, {{path = CACHE_PATH, interface = "org.a11y.atspi.Cache", member = "GetItems"}}) do return
	r := f.replies[0]
	testing.expect_value(t, r.signature, "a((so)(so)(so)iiassusau)")
	items := fb_items(r)
	tree := gler.a11y_tree(ui)
	if !testing.expect_value(t, len(items), len(tree) + 1) do return
	root := items[0]
	testing.expect(t, root.path == FB_ROOT && root.role == 75 && root.children == 1 && root.index == -1, "the application root first")
	for a, k in tree {
		it := items[k + 1]
		testing.expect_value(t, it.path, fb_obj_path(a.node))
		testing.expect_value(t, it.name, a.name)
		testing.expect_value(t, it.desc, a.description)
		testing.expect_value(t, it.children, i32(len(a.children)))
		parent := FB_ROOT if a.parent < 0 else fb_obj_path(tree[a.parent].node)
		testing.expectf(t, it.parent == parent, "%s's parent", a.name)
		want_index := i32(0)
		if a.parent >= 0 do for kid, j in tree[a.parent].children do if int(kid) == k do want_index = i32(j)
		testing.expectf(t, it.index == want_index, "%s is child %d, the cache says %d", a.name, want_index, it.index)
	}
	byid :: proc(ui: ^gler.UI, items: []Fb_Item, id: string) -> Fb_Item {
		for it in items do if it.path == fb_obj_path(gler.find(ui, id)) do return it
		return {}
	}
	testing.expect_value(t, byid(ui, items, "hello").role, 29) // label
	testing.expect_value(t, byid(ui, items, "save").role, 43) // push button
	testing.expect_value(t, byid(ui, items, "save").desc, "Saves it")
	testing.expect_value(t, byid(ui, items, "title").role, 83) // heading
	query := byid(ui, items, "query")
	testing.expect_value(t, query.role, 79) // entry
	testing.expect_value(t, query.name, "Query")
	testing.expect(t, query.states[1] & (1 << (33 - 32)) != 0, "required, in the second word")
	has :: proc(ifaces: []string, name: string) -> bool {
		for i in ifaces do if i == name do return true
		return false
	}
	testing.expect(t, has(query.ifaces, "org.a11y.atspi.Text") && has(query.ifaces, "org.a11y.atspi.EditableText"), "a field's interfaces")
	testing.expect(t, has(byid(ui, items, "save").ifaces, "org.a11y.atspi.Action") && !has(byid(ui, items, "hello").ifaces, "org.a11y.atspi.Action"), "actions only where there are some")
}

// Objects that enter the tree reach the clients' caches before their parent
// names them, and those that leave (with everything under them) are removed
// from them.
@(test)
dbus_cache_follows_the_tree :: proc(t: ^testing.T) {
	f: Fake
	ui := fb_open(&f, "cacheevents", gler.col(id = "list", children = {
		gler.text("a", id = "a"),
		gler.col(id = "group", children = {gler.text("inner", id = "inner")}),
		gler.text("c", id = "c"),
	}))
	defer fb_close(&f, ui)
	gone := [?]string{fb_obj_path(gler.find(ui, "group")), fb_obj_path(gler.find(ui, "inner"))}
	gler.remove(ui, gler.find(ui, "group"))
	fresh := gler.add(ui, gler.find(ui, "list"), gler.col(id = "fresh", children = {gler.text("new text", id = "fresh_text")}))
	fresh_text := gler.find(ui, "fresh_text")
	gler.update(ui)
	if !fb_run(t, &f, ui, nil) do return
	added := make([dynamic]Fb_Item, context.temp_allocator)
	removed := make([dynamic]string, context.temp_allocator)
	add_at, child_at := -1, -1 // positions among the signals: the first AddAccessible, the ChildrenChanged that names `fresh`
	for s, k in f.seen {
		switch s.member {
		case "AddAccessible":
			rd := Fb_Rd{b = s.body}
			append(&added, fb_r_item(&rd))
			if add_at < 0 do add_at = k
		case "RemoveAccessible":
			rd := Fb_Rd{b = s.body}
			fb_r_align(&rd, 8)
			fb_r_str(&rd)
			append(&removed, fb_r_str(&rd))
		case "ChildrenChanged":
			kind, _, _, _ := fb_event(s)
			if kind == "add" && child_at < 0 do child_at = k
		}
	}
	if testing.expect_value(t, len(added), 2) {
		testing.expect(t, added[0].path == fb_obj_path(fresh) && added[0].parent == fb_obj_path(gler.find(ui, "list")) && added[0].children == 1, "the new group, with its parent and child count")
		testing.expect(t, added[1].path == fb_obj_path(fresh_text) && added[1].parent == added[0].path && added[1].name == "new text" && added[1].index == 0, "and its text")
		testing.expect_value(t, added[0].index, 2) // after a and c
	}
	testing.expect(t, add_at >= 0 && child_at > add_at, "added to the cache before the parent names it")
	if testing.expect_value(t, len(removed), 2) {
		for g in gone do testing.expectf(t, removed[0] == g || removed[1] == g, "%s removed", g)
	}
}

// Setting a caret or a selection takes characters, in fields (password
// fields count their mask's characters) and in paragraphs; there is one
// selection, which a caret is the empty one of.
@(test)
dbus_text_selection_methods :: proc(t: ^testing.T) {
	f: Fake
	ui := fb_open(&f, "selection", gler.col(children = {
		gler.input("aé€b hello", id = "q", label = "Q"),
		gler.input("secret", id = "pw", label = "PW", password = true),
		gler.text("Hello paragraph", id = "para"),
		gler.text("Other", id = "other"),
		gler.text("Fixed", id = "fixed", class = "ns"),
		gler.input("ro", id = "ro", label = "RO", read_only = true),
		gler.textarea("one\ntwo", id = "notes", label = "Notes"),
	}), ".ns { user-select: none }")
	defer fb_close(&f, ui)
	notes := fb_obj_path(gler.find(ui, "notes"))
	q, pw, para, other, fixed, ro := fb_obj_path(gler.find(ui, "q")), fb_obj_path(gler.find(ui, "pw")), fb_obj_path(gler.find(ui, "para")), fb_obj_path(gler.find(ui, "other")), fb_obj_path(gler.find(ui, "fixed")), fb_obj_path(gler.find(ui, "ro"))
	TEXT :: "org.a11y.atspi.Text"
	call :: proc(path, member, sig: string, args: ..i32) -> Fb_Msg {
		return {path = path, interface = TEXT, member = member, signature = sig, body = fb_nums(..args)}
	}
	script := []Fb_Msg {
		call(q, "SetCaretOffset", "i", 3),       // 0 -> true: after a, é and €
		call(q, "SetSelection", "iii", 0, 1, 5), // 1 -> true
		call(q, "AddSelection", "ii", 0, 2),     // 2 -> false: it has one
		call(q, "GetNSelections", ""),           // 3 -> 1
		call(q, "GetSelection", "i", 0),         // 4 -> 1, 5
		call(q, "SetSelection", "iii", 1, 0, 2), // 5 -> false: there is no second
		call(q, "RemoveSelection", "i", 0),      // 6 -> true: a caret at 5
		call(q, "GetNSelections", ""),           // 7 -> 0
		call(q, "AddSelection", "ii", 0, 99),    // 8 -> false: past the end
		call(q, "SetCaretOffset", "i", -1),      // 9 -> false
		call(q, "SetCaretOffset", "i", 99),      // 10 -> false
		call(q, "AddSelection", "ii", 2, 4),     // 11 -> true: € and b
		call(pw, "SetSelection", "iii", 0, 1, 4),    // 12 -> true: characters of the mask
		call(para, "SetSelection", "iii", 0, 6, 15), // 13 -> true
		call(para, "GetSelection", "i", 0),          // 14 -> 6, 15
		call(fixed, "SetSelection", "iii", 0, 0, 3), // 15 -> false: user-select: none
		call(ro, "SetSelection", "iii", 0, 0, 2),    // 16 -> true: a read-only field's text can be selected
		call(other, "SetCaretOffset", "i", 2),       // 17 -> true, and it takes the paragraph's selection
		call(notes, "SetSelection", "iii", 0, 2, 6), // 18 -> true: across the line break
	}
	if !fb_run(t, &f, ui, script) do return
	want_bool := [19]bool{true, true, false, false, false, false, true, false, false, false, false, true, true, true, false, false, true, true, true}
	for k in ([]int{0, 1, 2, 5, 6, 8, 9, 10, 11, 12, 13, 15, 16, 17, 18}) do testing.expectf(t, fb_reply_bool(f.replies[k]) == want_bool[k], "call %d answered %v", k, !want_bool[k])
	testing.expect_value(t, fb_reply_i32(f.replies[3]), 1)
	testing.expect_value(t, fb_reply_i32(f.replies[7]), 0)
	for c in ([2][3]i32{{4, 1, 5}, {14, 6, 15}}) { // call, start, end
		rd := Fb_Rd{b = f.replies[c[0]].body}
		start, end := i32(fb_r_u32(&rd)), i32(fb_r_u32(&rd))
		testing.expectf(t, start == c[1] && end == c[2], "call %d's selection is [%d, %d)", c[0], start, end)
	}
	anchor, caret := gler.selection(ui, gler.find(ui, "q"))
	testing.expect_value(t, [2]int{anchor, caret}, [2]int{3, 7}) // bytes: a é | € b
	anchor, caret = gler.selection(ui, gler.find(ui, "pw"))
	testing.expect_value(t, [2]int{anchor, caret}, [2]int{1, 4}) // in the real text
	anchor, caret = gler.selection(ui, gler.find(ui, "ro"))
	testing.expect_value(t, [2]int{anchor, caret}, [2]int{0, 2})
	anchor, caret = gler.selection(ui, gler.find(ui, "notes"))
	testing.expect_value(t, [2]int{anchor, caret}, [2]int{2, 6}) // "e\ntw"
	// The paragraph's selection moved to the other one, which holds a caret.
	testing.expect_value(t, ui.selected, gler.find(ui, "other"))
	testing.expect_value(t, ui.nodes[gler.find(ui, "other").index].caret, 2)
	testing.expect_value(t, ui.nodes[gler.find(ui, "para").index].anchor, 0)
}

// A paragraph's selection shows in the tree as offsets in its text, and its
// changes are the events a screen reader follows.
@(test)
dbus_paragraph_selection_is_in_the_tree :: proc(t: ^testing.T) {
	f: Fake
	ui := fb_open(&f, "paraselect", gler.col(children = {gler.text("  Hello paragraph", id = "para")}))
	defer fb_close(&f, ui)
	para := gler.find(ui, "para")
	script := []Fb_Msg{{path = fb_obj_path(para), interface = "org.a11y.atspi.Text", member = "SetSelection", signature = "iii", body = fb_nums(0, 0, 5)}}
	if !fb_run(t, &f, ui, script) do return
	testing.expect(t, fb_reply_bool(f.replies[0]), "a selection in a paragraph")
	a: gler.Accessible
	for x in gler.a11y_tree(ui) do if x.node == para do a = x
	// The name is the text trimmed ("Hello paragraph"): characters 0 to 5
	// of it are "Hello".
	testing.expect_value(t, a.name, "Hello paragraph")
	testing.expect_value(t, [2]i32{a.anchor, a.caret}, [2]i32{0, 5})
	caret_moved, selection_changed := false, false
	for s in f.seen {
		kind, d1, _, _ := fb_event(s)
		if s.member == "TextCaretMoved" && s.path == fb_obj_path(para) {
			caret_moved = d1 == 5
		}
		if s.member == "TextSelectionChanged" && s.path == fb_obj_path(para) do selection_changed = true
		_ = kind
	}
	testing.expect(t, caret_moved, "the caret moved to 5")
	testing.expect(t, selection_changed, "the selection changed")
}

// A point in a field or a paragraph is an offset in its text; a point
// outside it is none.
@(test)
dbus_offset_at_point :: proc(t: ^testing.T) {
	f: Fake
	ui := fb_open(&f, "offset", gler.col(children = {
		gler.input("a€c", id = "q", label = "Q"),
		gler.text("Hello", id = "para"),
		gler.button("Go", Msg.Inc, id = "go"),
	}), "#q { width: 300px }")
	defer fb_close(&f, ui)
	rq, rp := gler.rect(ui, gler.find(ui, "q")), gler.rect(ui, gler.find(ui, "para"))
	point :: proc(path: string, x, y: f32) -> Fb_Msg {
		return {path = path, interface = "org.a11y.atspi.Text", member = "GetOffsetAtPoint", signature = "iiu", body = fb_nums(i32(x), i32(y), 1)} // window coordinates
	}
	q, para := fb_obj_path(gler.find(ui, "q")), fb_obj_path(gler.find(ui, "para"))
	script := []Fb_Msg {
		point(q, rq.x + 1, rq.y + rq.h / 2),           // 0: before the text
		point(q, rq.x + rq.w - 2, rq.y + rq.h / 2),    // 1: past its end: after the last character
		point(q, rq.x - 10, rq.y + rq.h / 2),          // 2: outside the field
		point(para, rp.x, rp.y + rp.h / 2),            // 3: the start
		point(para, rp.x + rp.w - 0.5, rp.y + rp.h / 2), // 4: its end
		point(para, rp.x + rp.w + 20, rp.y + rp.h / 2), // 5: outside
	}
	if !fb_run(t, &f, ui, script) do return
	got := [6]i32{}
	for r, k in f.replies do got[k] = fb_reply_i32(r)
	testing.expect_value(t, got, [6]i32{0, 3, -1, 0, 5, -1})
}

// Characters have boxes of their own, line by line, in the text as the tree
// has it: a label's without the spaces around it, a password's of its mask,
// an editable paragraph's without its generated text.
@(test)
dbus_character_extents :: proc(t: ^testing.T) {
	f: Fake
	ui := fb_open(&f, "extents", gler.col(children = {
		gler.input("abcdef", id = "q", label = "Q"),
		gler.textarea("one two", id = "area", label = "Area"),
		gler.text("  Hello", id = "para"),
		gler.para(id = "doc", editable = true, children = {gler.span(" bold "), gler.span("move")}),
	}), "#root { align-items: start } #q { width: 300px } #area { width: 60px; font-size: 20px } #doc::before { content: '>> ' }")
	defer fb_close(&f, ui)
	path :: proc(ui: ^gler.UI, id: string) -> string {return fb_obj_path(gler.find(ui, id))}
	extents :: proc(path: string, from, to: i32) -> Fb_Msg {
		return {path = path, interface = "org.a11y.atspi.Text", member = "GetRangeExtents", signature = "iiu", body = fb_nums(from, to, 1)}
	}
	script := []Fb_Msg {
		extents(path(ui, "q"), 0, 1),
		extents(path(ui, "q"), 1, 2),
		extents(path(ui, "q"), 0, 2),
		extents(path(ui, "area"), 0, 3), // "one"
		extents(path(ui, "area"), 4, 7), // "two", on the second line
		extents(path(ui, "para"), 0, 5),
		extents(path(ui, "doc"), 0, 1),
		{path = path(ui, "doc"), interface = "org.a11y.atspi.Text", member = "SetSelection", signature = "iii", body = fb_nums(0, 1, 5)},
	}
	if !fb_run(t, &f, ui, script) do return
	box: [7][4]i32
	for &b, k in box do if len(f.replies[k].body) >= 16 do mem.copy(&b, raw_data(f.replies[k].body), 16)
	testing.expectf(t, box[0].z > 0 && abs(box[0].x + box[0].z - box[1].x) <= 1, "b after a: %v %v", box[0], box[1])
	testing.expectf(t, abs(box[2].z - box[0].z - box[1].z) <= 2, "both: %v", box[2])
	testing.expectf(t, box[3].x == box[4].x && box[4].y > box[3].y, "a line under the other: %v %v", box[3], box[4])
	para := gler.rect(ui, gler.find(ui, "para"))
	testing.expectf(t, f32(box[5].x + box[5].z) <= para.x + para.w + 1 && box[5].z > 0, "Hello: %v in %v", box[5], para)
	testing.expectf(t, f32(box[6].x) > gler.rect(ui, gler.find(ui, "doc")).x + 5, "after the generated text: %v", box[6])
	testing.expect(t, fb_reply_bool(f.replies[7]), "a selection in the editable paragraph")
	doc := gler.find(ui, "doc").index
	testing.expect_value(t, [2]i32{ui.nodes[doc].anchor, ui.nodes[doc].caret}, [2]i32{1, 5})
}

// The page of a scroller moves to bring an object into view (as little as
// it can, or to an edge), or to put it where a point is, as far as the
// scroller goes; nothing moves when it is already there.
@(test)
dbus_scroll_to :: proc(t: ^testing.T) {
	css := "#box { width: 200px; height: 100px; overflow: auto; padding: 0; border: none } button { height: 30px; flex-shrink: 0; margin: 0; border: none }"
	buttons := make([]gler.Desc, 12, context.temp_allocator)
	for &b, k in buttons do b = gler.button(fmt.tprintf("b%d", k), Msg.Inc, id = fmt.tprintf("b%d", k))
	f: Fake
	ui := fb_open(&f, "scroll", gler.col(children = {gler.col(id = "box", children = buttons)}), css)
	defer fb_close(&f, ui)
	box := gler.find(ui, "box")
	rb := gler.rect(ui, box)
	b := proc(ui: ^gler.UI, k: int) -> string {return fb_obj_path(gler.find(ui, fmt.tprintf("b%d", k)))}
	to :: proc(path: string, how: i32) -> Fb_Msg {
		return {path = path, interface = "org.a11y.atspi.Component", member = "ScrollTo", signature = "u", body = fb_nums(how)}
	}
	to_point :: proc(path: string, x, y: f32) -> Fb_Msg {
		return {path = path, interface = "org.a11y.atspi.Component", member = "ScrollToPoint", signature = "uii", body = fb_nums(1, i32(x), i32(y))}
	}
	ANYWHERE, TOP_LEFT, BOTTOM_RIGHT, TOP_EDGE :: 6, 0, 1, 2
	// The buttons are 30px tall in a 100px box: b10 spans 300 to 330 of the
	// content.
	script := []Fb_Msg {
		to(b(ui, 10), ANYWHERE),       // 0: scrolls until its bottom is the box's: 230
		to(b(ui, 10), ANYWHERE),       // 1: in view already
		to(b(ui, 4), TOP_LEFT),        // 2: its top at the box's top: 120
		to(b(ui, 6), BOTTOM_RIGHT),    // 3: its bottom at the box's bottom: 180 + 30 - 100 = 110
		to(b(ui, 3), TOP_EDGE),        // 4: 90
		to_point(b(ui, 7), rb.x + 5, rb.y + 10), // 5: its top 10px below the box's top: 200
	}
	if !fb_run(t, &f, ui, script) do return
	want_bool := [6]bool{true, false, true, true, true, true}
	for r, k in f.replies do testing.expectf(t, fb_reply_bool(r) == want_bool[k], "call %d", k)
	testing.expect_value(t, gler.scroll_offset(ui, box).y, 200)
	r5 := gler.rect(ui, gler.find(ui, "b7"))
	testing.expect_value(t, r5.y, rb.y + 10)
}

// Each way of ScrollTo, one at a time, against a fresh scroller.
@(test)
dbus_scroll_to_each_way :: proc(t: ^testing.T) {
	css := "#box { width: 200px; height: 100px; overflow: auto; padding: 0; border: none } button { height: 30px; flex-shrink: 0; margin: 0; border: none }"
	Case :: struct {
		id:     string,
		how:    i32,
		offset: f32,
	}
	// b_k spans 30k to 30k + 30 of the content; the box shows 100 of its
	// 360. Left and right edges leave the vertical offset alone.
	cases := []Case {
		{"b10", 6, 230}, // anywhere: the least that shows it
		{"b4", 0, 120},  // top left
		{"b6", 1, 110},  // bottom right: 210 - 100
		{"b3", 2, 90},   // top edge
		{"b9", 3, 200},  // bottom edge: 300 - 100
		{"b4", 4, 0},    // left edge: no horizontal overflow, nothing moves
		{"b2", 6, 0},    // visible at the top already
	}
	for c, k in cases {
		buttons := make([]gler.Desc, 12, context.temp_allocator)
		for &b, j in buttons do b = gler.button(fmt.tprintf("b%d", j), Msg.Inc, id = fmt.tprintf("b%d", j))
		f: Fake
		ui := fb_open(&f, fmt.tprintf("scroll%d", k), gler.col(children = {gler.col(id = "box", children = buttons)}), css)
		script := []Fb_Msg{{path = fb_obj_path(gler.find(ui, c.id)), interface = "org.a11y.atspi.Component", member = "ScrollTo", signature = "u", body = fb_nums(c.how)}}
		if fb_run(t, &f, ui, script) do testing.expectf(t, gler.scroll_offset(ui, gler.find(ui, "box")).y == c.offset, "%s, way %d: %v", c.id, c.how, gler.scroll_offset(ui, gler.find(ui, "box")))
		fb_close(&f, ui)
	}
	// A way that does not exist is an error for the caller.
	f: Fake
	ui := fb_open(&f, "scrollbad", gler.col(children = {gler.button("b", Msg.Inc, id = "b")}))
	defer fb_close(&f, ui)
	if fb_run(t, &f, ui, {{path = fb_obj_path(gler.find(ui, "b")), interface = "org.a11y.atspi.Component", member = "ScrollTo", signature = "u", body = fb_nums(9)}}) {
		testing.expect(t, f.replies[0].type == 3 && f.replies[0].error_name == "org.freedesktop.DBus.Error.InvalidArgs", "an unknown way")
	}
}

// CopyText, CutText and PasteText go through the clipboard (the UI's own,
// without a window); a password field's text never goes to it.
@(test)
dbus_editable_text_uses_the_clipboard :: proc(t: ^testing.T) {
	f: Fake
	ui := fb_open(&f, "clipboard", gler.col(children = {
		gler.input("hello", id = "q", label = "Q"),
		gler.input("secret", id = "pw", label = "PW", password = true),
	}))
	defer fb_close(&f, ui)
	q, pw := fb_obj_path(gler.find(ui, "q")), fb_obj_path(gler.find(ui, "pw"))
	EDIT :: "org.a11y.atspi.EditableText"
	call :: proc(path, member, sig: string, args: ..i32) -> Fb_Msg {
		return {path = path, interface = EDIT, member = member, signature = sig, body = fb_nums(..args)}
	}
	script := []Fb_Msg {
		call(q, "CopyText", "ii", 0, 2),  // 0: "he" to the clipboard, nothing in the reply
		call(q, "CutText", "ii", 0, 2),   // 1: true; "llo"
		call(q, "PasteText", "i", 3),     // 2: true; "llohe"
		call(pw, "CopyText", "ii", 0, 3), // 3: the clipboard keeps "he"
		call(pw, "CutText", "ii", 0, 3),  // 4: false
		call(q, "CutText", "ii", 2, 2),   // 5: an empty range cuts nothing: false
	}
	if !fb_run(t, &f, ui, script) do return
	testing.expect_value(t, f.replies[0].signature, "")
	testing.expect_value(t, f.replies[0].type, u8(2))
	testing.expect(t, fb_reply_bool(f.replies[1]) && fb_reply_bool(f.replies[2]), "cut and paste")
	testing.expect(t, !fb_reply_bool(f.replies[4]) && !fb_reply_bool(f.replies[5]), "a password field's text stays, so does nothing")
	testing.expect_value(t, gler.get_text(ui, gler.find(ui, "q")), "llohe")
	testing.expect_value(t, gler.get_text(ui, gler.find(ui, "pw")), "secret")
	testing.expect_value(t, ui.clipboard, "he")
}

// Roles, attributes and states a screen reader reads: a heading with its
// level, a landmark with its ARIA role, live regions (the region and what is
// in it), a field that is invalid and required.
@(test)
dbus_exposes_structure_and_validation :: proc(t: ^testing.T) {
	f: Fake
	ui := fb_open(&f, "structure", gler.col(children = {
		gler.heading("Title", 3, id = "title"),
		gler.col(id = "nav", role = .Navigation, label = "Menu"),
		gler.col(id = "box", live = .Assertive, children = {gler.text("count: 3", id = "count")}),
		gler.text("Done", id = "alert", role = .Alert),
		gler.input("", id = "email", label = "Email", required = true, invalid = true),
		gler.text("plain", id = "plain"),
		gler.col(id = "work", label = "Work"),
	}))
	defer fb_close(&f, ui)
	path :: proc(ui: ^gler.UI, id: string) -> string {return fb_obj_path(gler.find(ui, id))}
	ACC :: "org.a11y.atspi.Accessible"
	script := []Fb_Msg {
		{path = path(ui, "title"), interface = ACC, member = "GetAttributes"},   // 0
		{path = path(ui, "title"), interface = ACC, member = "GetRole"},         // 1
		{path = path(ui, "nav"), interface = ACC, member = "GetAttributes"},     // 2
		{path = path(ui, "nav"), interface = ACC, member = "GetRole"},           // 3
		{path = path(ui, "box"), interface = ACC, member = "GetAttributes"},     // 4
		{path = path(ui, "count"), interface = ACC, member = "GetAttributes"},   // 5: inside the region
		{path = path(ui, "alert"), interface = ACC, member = "GetAttributes"},   // 6: an alert is a live region
		{path = path(ui, "email"), interface = ACC, member = "GetState"},        // 7
		{path = path(ui, "email"), interface = ACC, member = "GetAttributes"},   // 8
		{path = path(ui, "plain"), interface = ACC, member = "GetAttributes"},   // 9: neither
		{path = path(ui, "alert"), interface = ACC, member = "GetRole"},         // 10
	}
	if !fb_run(t, &f, ui, script) do return
	r := f.replies
	title := fb_attrs(r[0])
	testing.expect_value(t, title["level"], "3")
	testing.expect_value(t, fb_reply_i32(r[1]), 83) // heading
	nav := fb_attrs(r[2])
	testing.expect_value(t, nav["xml-roles"], "navigation")
	testing.expect_value(t, fb_reply_i32(r[3]), 110) // landmark
	box, count := fb_attrs(r[4]), fb_attrs(r[5])
	testing.expect_value(t, box["live"], "assertive")
	testing.expect_value(t, box["container-live"], "assertive")
	testing.expect_value(t, count["container-live"], "assertive")
	testing.expect_value(t, count["live"], "")
	alert := fb_attrs(r[6])
	testing.expect(t, alert["live"] == "assertive" && alert["xml-roles"] == "alert", "an alert is assertive")
	testing.expect_value(t, fb_reply_i32(r[10]), 2) // alert
	state := fb_reply_states(r[7])
	testing.expect(t, state[1] & (1 << (33 - 32)) != 0, "required")
	testing.expect(t, state[1] & (1 << (36 - 32)) != 0, "invalid entry")
	testing.expect_value(t, fb_attrs(r[8])["invalid"], "true")
	plain := fb_attrs(r[9])
	testing.expect(t, plain["live"] == "" && plain["container-live"] == "" && plain["level"] == "" && plain["xml-roles"] == "", "a plain text says none of it")
}

// Announcements go out as Announcement events with their politeness in
// detail1 and the text as the value, in order, while someone listens; a
// change of the text in a live region is one too, beside the text change it is
// for any label (screen readers follow live regions in web pages only).
// Nobody listening: nothing is kept for later.
@(test)
dbus_announces :: proc(t: ^testing.T) {
	f: Fake
	ui := fb_open(&f, "announce", gler.col(children = {gler.col(id = "box", live = .Polite, children = {gler.text("count: 3", id = "count")})}))
	defer fb_close(&f, ui)
	gler.announce(ui, "Saved")
	gler.announce(ui, "Disk full", .Assertive)
	gler.set_text(ui, gler.find(ui, "count"), "count: 4")
	gler.update(ui)
	if !fb_run(t, &f, ui, nil) do return
	said := make([dynamic]string, context.temp_allocator)
	text_events := make([dynamic]string, context.temp_allocator)
	for s in f.seen {
		kind, d1, _, text := fb_event(s)
		switch s.member {
		case "Announcement":
			testing.expect_value(t, kind, "")
			append(&said, fmt.tprintf("%d:%s", d1, text))
		case "TextChanged":
			if s.path == fb_obj_path(gler.find(ui, "count")) do append(&text_events, fmt.tprintf("%s:%s", kind, text))
		}
	}
	if testing.expect_value(t, len(said), 3) {
		testing.expect_value(t, said[0], "1:count: 4")
		testing.expect_value(t, said[1], "1:Saved")
		testing.expect_value(t, said[2], "2:Disk full")
	}
	if testing.expect_value(t, len(text_events), 2) {
		testing.expect_value(t, text_events[0], "delete:3")
		testing.expect_value(t, text_events[1], "insert:4")
	}
	testing.expect_value(t, len(ui.a11y_announcements), 0)

	// Without a listener the announcement is dropped, not queued.
	g: Fake
	quiet := fb_open(&g, "announce_quiet", gler.text("x"), listen = false)
	defer fb_close(&g, quiet)
	gler.announce(quiet, "Hello")
	gler.update(quiet)
	if !fb_run(t, &g, quiet, nil) do return
	testing.expect_value(t, len(quiet.a11y_announcements), 0)
	for s in g.seen do testing.expect(t, s.member != "Announcement", "nobody listens")
}

// Plays the cache's GetItems after each of the steps the test makes (one
// per `f.step` it raises), keeping the replies.
@(private = "file")
fb_scenario_steps :: proc(f: ^Fake) {
	for s in f.signals do fb_send_msg(f, s)
	r, ok := fb_call(f, {path = FB_ROOT, interface = "org.a11y.atspi.Accessible", member = "GetChildren"})
	fb_reply_free(r)
	if !ok {
		f.failure = "no reply"
		return
	}
	sync.atomic_store(&f.stage, 1)
	for step in 1 ..= f.burst {
		start := time.now()
		for sync.atomic_load(&f.answered) < step {
			if time.since(start) > 5 * time.Second {
				f.failure = "the app did not change"
				return
			}
			time.sleep(100 * time.Microsecond)
		}
		r, ok = fb_call(f, {path = CACHE_PATH, interface = "org.a11y.atspi.Cache", member = "GetItems"})
		if !ok {
			f.failure = "no reply"
			return
		}
		append(&f.replies, r)
		// Where each object is, as a client would ask for it.
		sync.atomic_store(&f.stage, 1 + step)
	}
}

// The tree a client reads (the cache, which is what the backend published)
// is the one a fresh build gives, whatever the UI went through: edits of
// texts, labels, states, classes that resize, rows added and removed, the
// scroll, the window, focus, a dialog. (The backend does not copy a tree
// that the diff says is the same: this is what keeps that honest.)
@(test)
dbus_published_tree_is_a_fresh_build_after_random_edits :: proc(t: ^testing.T) {
	STEPS :: 60
	rows := make([]gler.Desc, 8, context.temp_allocator)
	for &r, k in rows do r = gler.row(id = fmt.tprintf("row%d", k), class = "row", children = {gler.text(fmt.tprintf("item %d", k), id = fmt.tprintf("t%d", k)), gler.button("x", Msg.Inc, id = fmt.tprintf("b%d", k)), gler.col(class = "bar")})
	f: Fake
	f.burst = STEPS
	f.join = fb_listener_signal(FB_REGISTRY, "EventListenerRegistered", {":1.77", "object:"})
	f.signals = ([^]Fb_Msg)(&f.join)[:1]
	addr := fb_start(&f, "random", fb_scenario_steps)
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, a11y_bus = addr})
	defer fb_close(&f, ui)
	gler.add_stylesheet(ui, "t.css", ".row { height: 30px } .wide { width: 350px } .tall { height: 70px } .bar { width: 20px; height: 10px } #list { height: 120px; overflow: auto } .gone { display: none } .hidden { visibility: hidden }")
	gler.mount(ui, gler.col(id = "page", children = {
		gler.heading("Title", 1, id = "title"),
		gler.input("abc", id = "q", label = "Query"),
		gler.checkbox("Agree", id = "agree"),
		gler.slider(5, 0, 10, 1, id = "volume", label = "Volume"),
		gler.dropdown({"a", "b", "c"}, id = "pick", label = "Pick"),
		gler.col(id = "list", children = rows),
		gler.text("status", id = "status", role = .Status),
	}))
	gler.mount(ui, gler.dialog(id = "dialog", children = {gler.text("sure?", id = "sure"), gler.button("OK", Msg.Inc, id = "ok")}))
	gler.update(ui)
	if !fb_pump(ui, &f, 1) {
		testing.expect(t, false, "the app did not come up")
		return
	}
	seed := u64(0x2545f4914f6cdd1d)
	next :: proc(seed: ^u64, n: int) -> int {
		seed^ ~= seed^ << 13
		seed^ ~= seed^ >> 7
		seed^ ~= seed^ << 17
		return int(seed^ % u64(max(n, 1)))
	}
	snapshots := make([dynamic][]gler.Accessible, context.temp_allocator)
	spare := 0
	for step in 1 ..= STEPS {
		for _ in 0 ..< 1 + next(&seed, 3) {
			k := next(&seed, 8)
			row, _ := gler.try_find(ui, fmt.tprintf("row%d", k))
			text, _ := gler.try_find(ui, fmt.tprintf("t%d", k))
			switch next(&seed, 18) {
			case 0:  if text != {} do gler.set_text(ui, text, fmt.tprintf("changed %d", next(&seed, 100)))
			case 1:  gler.set_text(ui, gler.find(ui, "q"), fmt.tprintf("query %d", next(&seed, 100)))
			case 2:  if text != {} do gler.set_label(ui, text, fmt.tprintf("name %d", next(&seed, 5)) if next(&seed, 2) == 0 else "")
			case 3:  gler.set_disabled(ui, gler.find(ui, "agree"), next(&seed, 2) == 0)
			case 4:  _ = gler.a11y_do(ui, gler.find(ui, "agree"), .Activate)
			case 5:  _ = gler.a11y_do(ui, gler.find(ui, "volume"), .Increment)
			case 6:  if row != {} do gler.set_class(ui, row, "wide", next(&seed, 2) == 0)
			case 7:  if row != {} do gler.set_class(ui, row, "tall", next(&seed, 2) == 0)
			case 8:  if row != {} do gler.set_class(ui, row, "gone", next(&seed, 3) == 0)
			case 9:  if row != {} do gler.set_class(ui, row, "hidden", next(&seed, 3) == 0)
			case 10: if row != {} do gler.remove(ui, row)
			case 11:
				spare += 1
				gler.add(ui, gler.find(ui, "list"), gler.row(id = fmt.tprintf("spare%d", spare), class = "row", children = {gler.text("spare"), gler.col(class = "bar")}))
			case 12: _ = gler.scroll_to(ui, gler.find(ui, "list"), {0, f32(next(&seed, 200))})
			case 13: gler.set_window_size(ui, {f32(300 + next(&seed, 200)), f32(200 + next(&seed, 200))})
			case 14:
				ids := [4]string{"q", "agree", "volume", "pick"}
				_ = gler.focus(ui, gler.find(ui, ids[next(&seed, 4)]))
			case 15:
				if next(&seed, 2) == 0 {
					gler.open_dialog(ui, gler.find(ui, "dialog"))
				} else {
					gler.close_dialog(ui, gler.find(ui, "dialog"))
				}
			case 16: gler.set_invalid(ui, gler.find(ui, "q"), next(&seed, 2) == 0)
			case 17: gler.set_tooltip(ui, gler.find(ui, "title"), "tip" if next(&seed, 2) == 0 else "")
			}
		}
		gler.update(ui)
		// What a fresh build says now, kept (its strings are the nodes').
		fresh := gler.a11y_tree(ui)
		copied := make([]gler.Accessible, len(fresh), context.temp_allocator)
		for a, k in fresh {
			copied[k] = a
			copied[k].name = strings.clone(a.name, context.temp_allocator)
			copied[k].description = strings.clone(a.description, context.temp_allocator)
		}
		append(&snapshots, copied)
		sync.atomic_store(&f.answered, step)
		if !fb_pump(ui, &f, 1 + step) {
			testing.expectf(t, false, "step %d: no answer", step)
			return
		}
	}
	testing.expect_value(t, f.failure, "")
	if !testing.expect_value(t, len(f.replies), STEPS) do return
	for step in 0 ..< STEPS {
		items, tree := fb_items(f.replies[step]), snapshots[step]
		if !testing.expectf(t, len(items) == len(tree) + 1, "step %d: %d objects in the cache, %d in a fresh tree", step + 1, len(items), len(tree) + 1) do continue
		seen := make([]i32, len(tree), context.temp_allocator)
		for a, k in tree {
			it := items[k + 1]
			at := i32(0)
			if a.parent >= 0 {
				at = seen[a.parent]
				seen[a.parent] += 1
			}
			parent := FB_ROOT if a.parent < 0 else fb_obj_path(tree[a.parent].node)
			// Focused, checked, enabled (not disabled, not behind the dialog) and
			// showing (its bounds hold something) as the bits say.
			bit :: proc(it: Fb_Item, n: u32) -> bool {return it.states[n / 32] & (1 << (n % 32)) != 0}
			bits := bit(it, 12) == (.Focused in a.states) && bit(it, 4) == (.Checked in a.states) && bit(it, 8) == (.Disabled not_in a.states && .Inert not_in a.states) && bit(it, 25) == (a.bounds.w > 0 && a.bounds.h > 0)
			ok := bits && it.path == fb_obj_path(a.node) && it.name == a.name && it.desc == a.description && it.children == i32(len(a.children)) && it.parent == parent && it.index == at
			testing.expectf(t, ok, "step %d, object %d: the cache has %v, a fresh tree %s %q %q with %d children", step + 1, k, it, fb_obj_path(a.node), a.name, a.description, len(a.children))
		}
	}
}

// The roles a UI kit gives its boxes reach the bus as AT-SPI roles; a
// progress bar is read through the Value interface (indeterminate without a
// value), a tree item is selectable, expandable and has its level; changing
// them raises the events a slider's value and a combo box's opening do.
@(test)
dbus_exposes_kit_widgets :: proc(t: ^testing.T) {
	f: Fake
	ui := fb_open(&f, "kit", gler.col(children = {
		gler.col(id = "files", role = .Tree, label = "Files", children = {
			gler.clickable(gler.row(id = "src", role = .Tree_Item, children = {gler.text("src")}), Msg.Inc),
		}),
		gler.col(id = "upload", role = .Progress_Bar, label = "Upload"),
		gler.col(id = "wait", role = .Progress_Bar, label = "Waiting"),
		gler.col(id = "grid", role = .Table, label = "People", children = {
			gler.row(id = "head", role = .Table_Row, children = {gler.col(id = "name", role = .Column_Header, children = {gler.text("Name")})}),
			gler.row(id = "r1", role = .Table_Row, children = {gler.text("Ada", id = "c1", role = .Cell)}),
		}),
		gler.row(id = "tools", role = .Toolbar, label = "Tools", children = {gler.button("Bold", Msg.Inc)}),
	}))
	defer fb_close(&f, ui)
	// Published as mounted; then the changes the script sees, whose events
	// it gets first.
	src, upload := gler.find(ui, "src"), gler.find(ui, "upload")
	gler.set_role(ui, src, .Tree_Item, 2)
	gler.set_expanded(ui, src, true)
	gler.set_row_selected(ui, src, true)
	gler.set_range_value(ui, upload, 60)
	gler.update(ui)
	path :: proc(ui: ^gler.UI, id: string) -> string {return fb_obj_path(gler.find(ui, id))}
	ACC :: "org.a11y.atspi.Accessible"
	value := fb_body()
	fb_str(&value, "org.a11y.atspi.Value")
	fb_str(&value, "CurrentValue")
	role :: proc(ui: ^gler.UI, id: string) -> Fb_Msg {return {path = fb_obj_path(gler.find(ui, id)), interface = ACC, member = "GetRole"}}
	script := []Fb_Msg {
		role(ui, "files"),  // 0
		role(ui, "src"),    // 1
		role(ui, "upload"), // 2
		role(ui, "grid"),   // 3
		role(ui, "head"),   // 4
		role(ui, "name"),   // 5
		role(ui, "c1"),     // 6
		role(ui, "tools"),  // 7
		{path = path(ui, "upload"), interface = "org.freedesktop.DBus.Properties", member = "Get", signature = "ss", body = value[:]}, // 8
		{path = path(ui, "src"), interface = ACC, member = "GetState"},      // 9
		{path = path(ui, "wait"), interface = ACC, member = "GetState"},     // 10
		{path = path(ui, "src"), interface = ACC, member = "GetAttributes"}, // 11
		{path = path(ui, "upload"), interface = ACC, member = "GetInterfaces"}, // 12
	}
	if !fb_run(t, &f, ui, script) do return
	r := f.replies
	want := []i32{65, 91, 42, 55, 90, 10, 56, 63} // tree, tree item, progress bar, table, table row, column header, table cell, tool bar
	for w, k in want do testing.expectf(t, fb_reply_i32(r[k]) == w, "script %d: role %d, not %d", k, fb_reply_i32(r[k]), w)
	// The variant's signature "d", padded to 8, then the number.
	if testing.expect(t, r[8].type == 2 && len(r[8].body) >= 16, "a progress bar's value") {
		bits: [8]u8
		copy(bits[:], r[8].body[8:16])
		testing.expect_value(t, f64(transmute(f64le)bits), 60)
	}
	bit :: proc(s: [2]u32, n: u32) -> bool {return s[n / 32] & (1 << (n % 32)) != 0}
	s := fb_reply_states(r[9])
	testing.expect(t, bit(s, 9) && bit(s, 10) && !bit(s, 5), "expandable, expanded")
	testing.expect(t, bit(s, 22) && bit(s, 23), "selectable, selected")
	testing.expect(t, bit(fb_reply_states(r[10]), 32), "indeterminate")
	testing.expect_value(t, fb_attrs(r[11])["level"], "2")
	has_value := false
	rd := Fb_Rd{b = r[12].body}
	n := int(fb_r_u32(&rd))
	for rd.pos < 4 + n do if fb_r_str(&rd) == "org.a11y.atspi.Value" do has_value = true
	testing.expect(t, has_value, "a progress bar has the Value interface")

	expandable, expanded, selected, value_changed := false, false, false, false
	for sig in f.seen {
		kind, d1, _, _ := fb_event(sig)
		on_src := sig.path == path(ui, "src") && sig.member == "StateChanged" && d1 == 1
		switch {
		case on_src && kind == "expandable": expandable = true
		case on_src && kind == "expanded":   expanded = true
		case on_src && kind == "selected":   selected = true
		case sig.path == path(ui, "upload") && sig.member == "PropertyChange" && kind == "accessible-value": value_changed = true
		}
	}
	testing.expect(t, expandable && expanded && selected, "expanding and selecting are StateChanged events")
	testing.expect(t, value_changed, "a new value is a value change")
}

// The row a focused field is on (set_active_row) is told as its active
// descendant, which screen readers read as if it had the focus.
@(test)
atspi_active_row_is_the_active_descendant :: proc(t: ^testing.T) {
	f: Fake
	ui := fb_open(&f, "active", gler.col(children = {
		gler.input(id = "find", label = "Find"),
		gler.col(id = "rows", role = .List, children = {gler.text("One", id = "one", role = .List_Item), gler.text("Two", id = "two", role = .List_Item)}),
	}))
	defer fb_close(&f, ui)
	find, two := gler.find(ui, "find"), gler.find(ui, "two")
	gler.focus(ui, find)
	gler.set_active_row(ui, find, two)
	gler.update(ui)
	if !fb_run(t, &f, ui, {{path = fb_obj_path(find), interface = "org.a11y.atspi.Accessible", member = "GetRole"}}) do return
	told := 0
	for sig in f.seen do if sig.member == "ActiveDescendantChanged" {
		testing.expect_value(t, sig.path, fb_obj_path(find))
		testing.expect(t, strings.contains(string(sig.body), fb_obj_path(two)), "it names the row")
		told += 1
	}
	testing.expect_value(t, told, 1)
}

// What a screen reader needs to read a dropdown while the user chooses: the
// option the keys are on is its active descendant while it is open, and a new
// choice of a closed one is a change of its selection. A virtual list says how
// many rows it stands for, a row which it is; a toggle that it is a switch.
@(test)
atspi_dropdown_choices_and_list_places :: proc(t: ^testing.T) {
	f: Fake
	ui := fb_open(&f, "choices", gler.col(children = {
		gler.dropdown({"Red", "Green", "Blue"}, id = "pick", label = "Color"),
		gler.dropdown({"S", "M"}, id = "size", label = "Size"),
		gler.list(500, 30, id = "rows", label = "Rows"),
		gler.toggle("Wifi", id = "wifi"),
	}))
	defer fb_close(&f, ui)
	pick, size, rows, wifi := gler.find(ui, "pick"), gler.find(ui, "size"), gler.find(ui, "rows"), gler.find(ui, "wifi")
	gler.focus(ui, size)
	gler.key_down(ui, .Down)
	gler.update(ui)
	gler.focus(ui, pick)
	gler.key_down(ui, .Space)
	gler.update(ui)
	gler.key_down(ui, .Down)
	gler.update(ui)
	ACC :: "org.a11y.atspi.Accessible"
	script := []Fb_Msg {
		{path = fb_obj_path(rows), interface = ACC, member = "GetAttributes"},
		{path = fb_obj_path(gler.children(ui, rows)[2]), interface = ACC, member = "GetAttributes"},
		{path = fb_obj_path(wifi), interface = ACC, member = "GetAttributes"},
	}
	if !fb_run(t, &f, ui, script) do return
	chose, on := 0, 0
	for s in f.seen {
		if s.member == "SelectionChanged" && s.path == fb_obj_path(size) do chose += 1
		if s.member == "ActiveDescendantChanged" && s.path == fb_obj_path(pick) do on += 1
	}
	testing.expect_value(t, chose, 1)
	testing.expect(t, on >= 1, "the option the keys are on")
	testing.expect_value(t, fb_attrs(f.replies[0])["setsize"], "500")
	row := fb_attrs(f.replies[1])
	testing.expect(t, row["posinset"] == "3" && row["setsize"] == "500", "the third of 500")
	testing.expect_value(t, fb_attrs(f.replies[2])["xml-roles"], "switch")
}

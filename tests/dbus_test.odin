#+build linux
package skald_tests

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"
import "core:unicode/utf8"
import sk "../skald"

// The AT-SPI backend (a11y_atspi.odin, dbus.odin) against a fake bus: a
// thread listening on a unix socket of its own that speaks just enough D-Bus
// (EXTERNAL authentication, Hello, the registry's Embed and
// GetRegisteredEvents) for the app to come up, then plays one scenario.
// `Config.a11y_bus` points the app at it, so no process-wide environment is
// touched. The app is driven by calling `sk.wait`, which does one pass of its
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
	f.path = fmt.aprintf("/tmp/skald-dbus-test-%d-%s.sock", posix.getpid(), name)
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
	delete(f.replies)
	delete(f.rules)
	delete(f.removed)
	delete(f.path)
}

// Drives the app until the fake bus is at `stage`.
@(private = "file")
fb_pump :: proc(ui: ^sk.UI, f: ^Fake, stage: int) -> bool {
	if f.thread == nil do return false
	start := time.now()
	for sync.atomic_load(&f.stage) < stage {
		if time.since(start) > 5 * time.Second do return false
		_ = sk.wait(ui)
		time.sleep(100 * time.Microsecond)
	}
	return true
}

@(private = "file")
fb_ui :: proc(address: string) -> ^sk.UI {
	ui := sk.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, a11y_bus = address})
	sk.mount(ui, sk.col(id = "form", children = {
		sk.text("Hello", id = "hello"),
		sk.button("Save", Msg.Inc, id = "save"),
	}))
	sk.update(ui)
	return ui
}

@(private = "file")
fb_obj_path :: proc(node: sk.Node) -> string {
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
	defer sk.destroy(ui)
	tree := sk.accessibility_tree(ui)
	window := tree[0]
	hello := sk.find(ui, "hello")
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
	defer sk.destroy(ui)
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
	defer sk.destroy(ui)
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
	defer sk.destroy(ui)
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
		for _ in 0 ..< 3 do _ = sk.wait(ui)
		sk.update(ui)
		alive := sk.find(ui, "hello") != {}
		sk.destroy(ui)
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
	events, _ := fb_change_events(t, name, signals, proc(ui: ^sk.UI) {sk.set_text(ui, sk.find(ui, "hello"), "Changed")})
	return events
}

// The event signals the app raised for `change` after `signals` reached
// it: all of them, and its BoundsChanged.
@(private = "file")
fb_change_events :: proc(t: ^testing.T, name: string, signals: []Fb_Msg, change: proc(ui: ^sk.UI)) -> (events, bounds: int) {
	f: Fake
	f.signals = signals
	addr := fb_start(&f, name, fb_scenario_events)
	defer fb_finish(&f)
	ui := fb_ui(addr)
	defer sk.destroy(ui)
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
	change :: proc(ui: ^sk.UI) {
		sk.set_window_size(ui, {300, 200})
		sk.set_text(ui, sk.find(ui, "hello"), "Changed")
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
fb_ui_of :: proc(address: string, root: sk.Desc) -> ^sk.UI {
	ui := sk.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, a11y_bus = address})
	sk.mount(ui, root)
	sk.update(ui)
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
	ui := fb_ui_of(addr, sk.col(children = {
		sk.dropdown({"Red", "Blue"}, 1, id = "color", label = "Color"),
		sk.input("ab", id = "query", label = "Query"),
		sk.text("a   b", id = "spaced"),
		sk.slider(5, 0, 10, 1, id = "volume", disabled = true, label = "Volume"),
	}))
	defer sk.destroy(ui)
	color, query, spaced, volume := fb_obj_path(sk.find(ui, "color")), fb_obj_path(sk.find(ui, "query")), fb_obj_path(sk.find(ui, "spaced")), fb_obj_path(sk.find(ui, "volume"))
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
	testing.expect_value(t, sk.get_text(ui, sk.find(ui, "query")), "aé€b")

	testing.expect_value(t, rs[4].type, u8(2))
	testing.expect_value(t, rs[4].signature, "sii")
	rd = Fb_Rd{b = rs[4].body}
	testing.expect_value(t, fb_r_str(&rd), "a   ")
	testing.expect_value(t, fb_r_u32(&rd), 0)
	testing.expect_value(t, fb_r_u32(&rd), 4)

	for i in 5 ..= 7 {
		testing.expectf(t, rs[i].type == 3 && rs[i].error_name == "org.freedesktop.DBus.Error.InvalidArgs", "call %d is an error for the caller: %v %s", i, rs[i].type, rs[i].error_name)
	}
	testing.expect_value(t, sk.slider_value(ui, sk.find(ui, "volume")), 5)
}

// Behind an open dialog a node is not enabled or sensitive: nothing can be
// done to it.
@(test)
dbus_states_of_inert_nodes_are_insensitive :: proc(t: ^testing.T) {
	f: Fake
	addr := fb_start(&f, "inert", fb_scenario_script)
	defer fb_finish(&f)
	ui := sk.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, a11y_bus = addr})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.button("Save", Msg.Inc, id = "save")}))
	sk.mount(ui, sk.dialog(id = "dialog", children = {sk.button("OK", Msg.Inc, id = "ok")}))
	sk.open_dialog(ui, sk.find(ui, "dialog"))
	sk.update(ui)
	f.script = {
		{path = fb_obj_path(sk.find(ui, "save")), interface = "org.a11y.atspi.Accessible", member = "GetState"},
		{path = fb_obj_path(sk.find(ui, "ok")), interface = "org.a11y.atspi.Accessible", member = "GetState"},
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
	ui := fb_ui_of(addr, sk.col(id = "list", children = {
		sk.text("a", id = "t0"), sk.text("b", id = "t1"), sk.text("c", id = "t2"), sk.text("d", id = "t3"), sk.text("e", id = "t4"),
	}))
	defer sk.destroy(ui)
	if !testing.expect(t, fb_pump(ui, &f, 1), "the app is up") do return
	for id in ([]string{"t1", "t2", "t3"}) do sk.remove(ui, sk.find(ui, id))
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
	kids := make([]sk.Desc, 300, context.temp_allocator)
	for &k in kids do k = sk.text("x")
	ui := fb_ui_of(addr, sk.col(id = "wide", children = kids))
	defer sk.destroy(ui)
	f.calls[0] = fb_obj_path(sk.find(ui, "wide"))
	if !testing.expect(t, fb_pump(ui, &f, FB_STAGE_DONE), "the scenario ended") do return
	testing.expect_value(t, f.failure, "")
	testing.expect(t, f.closed, "the app dropped the connection")
	for _ in 0 ..< 3 do _ = sk.wait(ui)
	testing.expect(t, sk.find(ui, "wide") != {}, "the UI is intact")
}

// A NUL inside an address's path would end the path early: such an address
// is not connected to (the one before the NUL is not what it names).
@(test)
dbus_refuses_a_nul_in_a_socket_path :: proc(t: ^testing.T) {
	f: Fake
	addr := fb_start(&f, "nul", fb_scenario_rules)
	defer fb_finish(&f)
	ui := fb_ui(strings.concatenate({addr, "%00x"}, context.temp_allocator))
	defer sk.destroy(ui)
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
	ui := sk.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, a11y_bus = addr})
	defer sk.destroy(ui)
	sk.add_stylesheet(ui, "t.css", "#area { width: 90px; height: 120px; padding: 0; border: none }")
	text := "aé bé cé dé eé fé gé hé iì jé"
	area := sk.mount(ui, sk.textarea(text, id = "area", label = "Area"))
	testing.expect(t, sk.focus(ui, area))
	sk.set_preedit(ui, "ñññ") // at the caret, the end of the value
	sk.update(ui)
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
		for _ in 0 ..< 3 do _ = sk.wait(ui)
		sk.update(ui)
		alive := sk.find(ui, "hello") != {}
		sk.destroy(ui)
		fb_finish(&f)
		delete(bad)
		testing.expectf(t, finished && f.failure == "", "round %d: the scenario did not end (%s)", round, f.failure)
		testing.expectf(t, alive, "round %d: the UI is not intact", round)
	}
}

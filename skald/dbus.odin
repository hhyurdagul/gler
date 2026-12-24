#+build linux
package skald

import "core:c"
import "core:encoding/endian"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sys/posix"
import "core:unicode/utf8"

// A small D-Bus client, the AT-SPI backend's transport (a11y_atspi.odin):
// Unix socket transports, EXTERNAL authentication, the wire format (either
// byte order in, little-endian out) and non-blocking I/O. Messages are
// written straight into the output buffer (`dbus_begin` .. `dbus_end`) and
// read in place from the input buffer: a received message's strings point
// into it until the next `dbus_next` or `dbus_read`.

@(private)
Dbus_Type :: enum u8 {
	Invalid,
	Method_Call,
	Method_Return,
	Error,
	Signal,
}

@(private)
DBUS_NO_REPLY_EXPECTED :: 0x1

@(private)
Dbus_State :: enum u8 {
	Closed,
	Auth,   // waiting for the server's OK
	Hello,  // waiting for our unique name
	Ready,
	Broken, // the peer broke the protocol: its owner closes it (dbus_close)
}

@(private)
Dbus_Conn :: struct {
	fd:        posix.FD,
	state:     Dbus_State,
	serial:    u32,
	hello:     u32,    // serial of the Hello call
	name:      string, // our unique name, once Ready
	inbuf:     [dynamic]u8,
	outbuf:    [dynamic]u8,
	batch:     int, // the most bytes put in outbuf at once (one answer, one update's events) since it was empty (dbus_batch)
	consumed:  int, // bytes at the start of inbuf already taken by messages; dropped by the next dbus_read, once for all of them
	allocator: mem.Allocator,
}

// A received message; its strings and body point into the input buffer.
@(private)
Dbus_Message :: struct {
	type:         Dbus_Type,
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
	body:         Dbus_Reader,
}

// The header fields of an outgoing message.
@(private)
Dbus_Header :: struct {
	path:         string,
	interface:    string,
	member:       string,
	error_name:   string,
	destination:  string,
	signature:    string,
	reply_serial: u32,
	flags:        u8,
}

@(private)
Dbus_Reader :: struct {
	data: []u8, // starts 8-aligned in its message: alignment counts from here
	pos:  int,
	big:  bool, // big-endian
	ok:   bool, // false once anything was out of bounds or malformed
}

@(private)
Dbus_Writer :: struct {
	buf:  ^[dynamic]u8,
	base: int, // where the message starts: alignment counts from there
	body: int, // where its body starts
}

// Bigger messages are refused (the specification's limit is 128 MiB): header
// and body together.
@(private)
DBUS_MAX_MESSAGE :: 64 * 1024 * 1024

// The handshake's lines are short: a server that sends more than this
// without ending one is not one.
@(private)
DBUS_AUTH_MAX :: 4096

// What one `dbus_read` takes in at most. A peer that never stops sending
// gets one turn of the UI thread at a time; the socket stays readable, so
// the next turn goes on.
@(private)
DBUS_TURN_READ :: 1024 * 1024

// The output buffer's ceiling, on top of the biggest thing in it (`batch`:
// the cache of a big tree is one answer of more than this): a peer that asks
// for more (calls with big answers, never reading them) is cut off.
@(private)
DBUS_MAX_OUT :: 8 * 1024 * 1024

// Buffers bigger than this are freed once empty, not kept at their peak.
@(private)
DBUS_KEEP :: 1024 * 1024

// The socket address of the first Unix transport in a D-Bus address, e.g.
// "unix:path=/run/user/1000/bus" or "unix:abstract=/tmp/dbus-x,guid=...".
@(private)
dbus_address :: proc(address: string) -> (addr: posix.sockaddr_un, size: posix.socklen_t, ok: bool) {
	entries := address
	for entry in strings.split_iterator(&entries, ";") {
		if !strings.has_prefix(entry, "unix:") do continue
		params := entry[len("unix:"):]
		for kv in strings.split_iterator(&params, ",") {
			eq := strings.index_byte(kv, '=')
			if eq < 0 do continue
			key := kv[:eq]
			abstract := key == "abstract"
			if key != "path" && !abstract do continue
			value, valid := dbus_unescape(kv[eq + 1:])
			// A path ends with a NUL; an abstract name starts with one. None
			// has one inside (it would name something else than it says).
			if !valid || value == "" || strings.index_byte(value, 0) >= 0 || len(value) + 1 > len(addr.sun_path) do continue
			addr = {}
			addr.sun_family = .UNIX
			at := 1 if abstract else 0
			for k in 0 ..< len(value) do addr.sun_path[at + k] = c.char(value[k])
			size = posix.socklen_t(int(offset_of(posix.sockaddr_un, sun_path)) + 1 + len(value))
			return addr, size, true
		}
	}
	return {}, 0, false
}

// Undoes the %XX escapes of an address value.
@(private)
dbus_unescape :: proc(s: string) -> (string, bool) {
	if strings.index_byte(s, '%') < 0 do return s, true
	out := make([dynamic]u8, 0, len(s), context.temp_allocator)
	for k := 0; k < len(s); k += 1 {
		if s[k] != '%' {
			append(&out, s[k])
			continue
		}
		if k + 2 >= len(s) do return "", false
		hi, lo := hex_digit(s[k + 1]), hex_digit(s[k + 2])
		if hi < 0 || lo < 0 do return "", false
		append(&out, u8(hi << 4 | lo))
		k += 2
	}
	return string(out[:]), true

	hex_digit :: proc(ch: u8) -> int {
		switch ch {
		case '0' ..= '9': return int(ch - '0')
		case 'a' ..= 'f': return int(ch - 'a' + 10)
		case 'A' ..= 'F': return int(ch - 'A' + 10)
		}
		return -1
	}
}

// Connects to the bus at `address` and starts authenticating as this user;
// the connection has its unique name once `state` is Ready (dbus_next gets
// it there). Nothing blocks: the socket is non-blocking from the start, so a
// bus whose queue is full refuses the connection like one that is not there.
@(private)
dbus_open :: proc(conn: ^Dbus_Conn, address: string, allocator: mem.Allocator) -> bool {
	addr, size, ok := dbus_address(address)
	if !ok do return false
	fd := posix.socket(.UNIX, .STREAM)
	if fd < 0 do return false
	set_nonblocking(fd)
	if posix.connect(fd, (^posix.sockaddr)(&addr), size) != .OK {
		posix.close(fd)
		return false
	}
	conn^ = {
		fd        = fd,
		state     = .Auth,
		allocator = allocator,
		inbuf     = make([dynamic]u8, allocator),
		outbuf    = make([dynamic]u8, allocator),
	}
	// A NUL byte opens the conversation; EXTERNAL sends the uid as hex of
	// its decimal digits (1000 -> 31303030): the effective one, which is
	// what the bus reads off the socket.
	append(&conn.outbuf, 0)
	append(&conn.outbuf, "AUTH EXTERNAL ")
	hex := "0123456789abcdef"
	for ch in transmute([]u8)fmt.tprint(posix.geteuid()) {
		append(&conn.outbuf, hex[ch >> 4], hex[ch & 15])
	}
	append(&conn.outbuf, "\r\n")
	if !dbus_flush(conn) {
		dbus_close(conn)
		return false
	}
	return true
}

@(private)
dbus_close :: proc(conn: ^Dbus_Conn) {
	if conn.state == .Closed do return
	posix.close(conn.fd)
	delete(conn.inbuf)
	delete(conn.outbuf)
	delete(conn.name, conn.allocator)
	conn^ = {}
}

// Writes what the socket takes now; false when the connection broke or the
// peer lets more than DBUS_MAX_OUT pile up unread (dbus_piled_up).
@(private)
dbus_flush :: proc(conn: ^Dbus_Conn) -> bool {
	sent := 0
	ok := true
	for sent < len(conn.outbuf) {
		rest := conn.outbuf[sent:]
		n := posix.send(conn.fd, raw_data(rest), len(rest), {.NOSIGNAL})
		if n > 0 {
			sent += int(n)
			continue
		}
		ok = n < 0 && would_block()
		break
	}
	// What was not taken moves to the front once, not after every send.
	if sent == len(conn.outbuf) {
		clear(&conn.outbuf)
		conn.batch = 0
		if cap(conn.outbuf) > DBUS_KEEP do shrink(&conn.outbuf)
	} else if sent > 0 {
		remove_range(&conn.outbuf, 0, sent)
	}
	return ok && !dbus_piled_up(conn)
}

// What was written since the output buffer held `had` bytes belongs together.
@(private)
dbus_batch :: proc(conn: ^Dbus_Conn, had: int) {
	conn.batch = max(conn.batch, len(conn.outbuf) - had)
}

@(private)
dbus_piled_up :: proc(conn: ^Dbus_Conn) -> bool {
	return len(conn.outbuf) > DBUS_MAX_OUT + conn.batch
}

// Reads what arrived, up to DBUS_TURN_READ (what the handshake allows, while
// it lasts): false when the connection broke or the bus closed it.
@(private)
dbus_read :: proc(conn: ^Dbus_Conn) -> bool {
	CHUNK :: 64 * 1024
	// The messages handled since the last read go in one move, however many.
	if conn.consumed > 0 {
		remove_range(&conn.inbuf, 0, conn.consumed)
		conn.consumed = 0
	}
	budget := DBUS_TURN_READ
	if conn.state == .Auth do budget = min(budget, DBUS_AUTH_MAX + 1 - len(conn.inbuf)) // dbus_next ends it past the limit
	for budget > 0 {
		take := min(CHUNK, budget)
		had := len(conn.inbuf)
		resize(&conn.inbuf, had + take)
		n := posix.recv(conn.fd, &conn.inbuf[had], uint(take), {})
		resize(&conn.inbuf, had + max(int(n), 0))
		if n > 0 {
			budget -= int(n)
			continue
		}
		return n < 0 && would_block()
	}
	return true // more may wait: the socket stays readable
}

// The next complete message that arrived. Authentication and the Hello
// reply are handled here. False when there is none yet, or the connection
// failed (state Broken: the descriptor stays open until its owner closes it,
// which may first have to take it from a thread that polls it).
@(private)
dbus_next :: proc(conn: ^Dbus_Conn, m: ^Dbus_Message) -> bool {
	for {
		if conn.consumed == len(conn.inbuf) {
			clear(&conn.inbuf)
			if cap(conn.inbuf) > DBUS_KEEP do shrink(&conn.inbuf)
			conn.consumed = 0
		}
		pending := conn.inbuf[conn.consumed:]
		switch conn.state {
		case .Closed, .Broken:
			return false
		case .Auth:
			end := strings.index(string(pending), "\r\n")
			if end < 0 {
				if len(pending) > DBUS_AUTH_MAX do conn.state = .Broken
				return false
			}
			if !strings.has_prefix(string(pending[:end]), "OK ") {
				conn.state = .Broken // REJECTED: no way in
				return false
			}
			conn.consumed += end + 2
			append(&conn.outbuf, "BEGIN\r\n")
			conn.state = .Hello
			w: Dbus_Writer
			w, conn.hello = dbus_begin(conn, .Method_Call, {destination = "org.freedesktop.DBus", path = "/org/freedesktop/DBus", interface = "org.freedesktop.DBus", member = "Hello"})
			dbus_end(&w)
		case .Hello, .Ready:
			size := dbus_parse(pending, m)
			if size == 0 do return false
			if size < 0 {
				conn.state = .Broken
				return false
			}
			conn.consumed += size
			if conn.state == .Hello && m.reply_serial == conn.hello && (m.type == .Method_Return || m.type == .Error) {
				name := dbus_r_str(&m.body)
				if m.type == .Error || !m.body.ok {
					conn.state = .Broken
					return false
				}
				conn.name = strings.clone(name, conn.allocator)
				conn.state = .Ready
				continue
			}
			return true
		}
	}
}

// Parses the message at the start of `data`: returns its size, 0 when it
// has not all arrived yet, -1 when it is malformed.
@(private)
dbus_parse :: proc(data: []u8, m: ^Dbus_Message) -> int {
	if len(data) < 16 do return 0
	r := Dbus_Reader{data = data, pos = 4, ok = true}
	switch data[0] {
	case 'l':
	case 'B': r.big = true
	case:     return -1
	}
	// Lengths are compared as they are on the wire (u64: nothing wraps on
	// 32-bit targets).
	body_len := u64(dbus_r_u32(&r))
	serial := dbus_r_u32(&r)
	fields_len := u64(dbus_r_u32(&r))
	// Type 0 is INVALID: no message is of it (bigger numbers are future
	// types, ignored).
	if data[1] == 0 || data[3] != 1 || serial == 0 do return -1
	header_end := (16 + fields_len + 7) &~ 7
	total := header_end + body_len
	if total > DBUS_MAX_MESSAGE do return -1
	if u64(len(data)) < total do return 0

	m^ = {type = Dbus_Type(data[1]) if data[1] <= 4 else .Invalid, flags = data[2], serial = serial}
	r.data = data[:16 + int(fields_len)] // within the message: total fits, and is at most DBUS_MAX_MESSAGE
	for r.ok && r.pos < len(r.data) {
		dbus_r_align(&r, 8)
		code := dbus_r_u8(&r)
		sig := dbus_r_sig(&r)
		switch {
		case code == 5 && sig == "u":
			m.reply_serial = dbus_r_u32(&r)
		case code == 8 && sig == "g":
			m.signature = dbus_r_sig(&r)
		case code >= 1 && code <= 7 && code != 5 && (sig == "s" || sig == "o"):
			s := dbus_r_str(&r)
			switch code {
			case 1: m.path = s
			case 2: m.interface = s
			case 3: m.member = s
			case 4: m.error_name = s
			case 6: m.destination = s
			case 7: m.sender = s
			}
		case:
			dbus_r_skip(&r, sig)
		}
	}
	if !r.ok do return -1
	m.body = Dbus_Reader{data = data[int(header_end):int(total)], big = r.big, ok = true}
	return int(total)
}

// Starts a message in the output buffer; write its body (matching
// `h.signature`) with the dbus_w_* procedures, then `dbus_end` it.
// `dbus_flush` sends what was ended.
@(private)
dbus_begin :: proc(conn: ^Dbus_Conn, type: Dbus_Type, h: Dbus_Header) -> (w: Dbus_Writer, serial: u32) {
	conn.serial += 1
	if conn.serial == 0 do conn.serial = 1
	serial = conn.serial
	w = {buf = &conn.outbuf, base = len(conn.outbuf)}
	append(w.buf, u8('l'), u8(type), h.flags, 1)
	dbus_w_u32(&w, 0) // the body length, set by dbus_end
	dbus_w_u32(&w, serial)
	fields := dbus_w_array_begin(&w, 8)
	field :: proc(w: ^Dbus_Writer, code: u8, sig: string) {
		dbus_w_pad(w, 8)
		dbus_w_u8(w, code)
		dbus_w_sig(w, sig)
	}
	if h.path != "" {
		field(&w, 1, "o")
		dbus_w_str(&w, h.path)
	}
	for s, k in ([5]string{h.interface, h.member, h.error_name, "", h.destination}) {
		if s == "" do continue
		field(&w, u8(k + 2), "s")
		dbus_w_str(&w, s)
	}
	if h.reply_serial != 0 {
		field(&w, 5, "u")
		dbus_w_u32(&w, h.reply_serial)
	}
	if h.signature != "" {
		field(&w, 8, "g")
		dbus_w_sig(&w, h.signature)
	}
	dbus_w_array_end(&w, fields)
	dbus_w_pad(&w, 8)
	w.body = len(w.buf)
	return
}

@(private)
dbus_end :: proc(w: ^Dbus_Writer) {
	n := transmute([4]u8)u32le(len(w.buf) - w.body)
	copy(w.buf[w.base + 4:][:4], n[:])
}

// Drops a message begun but not wanted after all.
@(private)
dbus_cancel :: proc(w: ^Dbus_Writer) {
	resize(w.buf, w.base)
}

@(private)
dbus_align :: #force_inline proc(n, to: int) -> int {
	return (n + to - 1) & ~(to - 1)
}

// The alignment of the type that starts `sig`.
@(private)
dbus_alignment :: proc(sig: string) -> int {
	if sig == "" do return 1
	switch sig[0] {
	case 'n', 'q':                     return 2
	case 'b', 'i', 'u', 'h', 's', 'o', 'a': return 4
	case 'x', 't', 'd', '(', '{':      return 8
	}
	return 1 // y g v
}

// The length of the single complete type that starts `sig`, 0 when there
// is none.
@(private)
dbus_sig_len :: proc(sig: string) -> int {
	if sig == "" do return 0
	switch sig[0] {
	case 'y', 'b', 'n', 'q', 'i', 'u', 'x', 't', 'd', 's', 'o', 'g', 'v', 'h':
		return 1
	case 'a':
		n := dbus_sig_len(sig[1:])
		return n + 1 if n > 0 else 0
	case '(', '{':
		close: u8 = ')' if sig[0] == '(' else '}'
		k := 1
		for k < len(sig) && sig[k] != close {
			n := dbus_sig_len(sig[k:])
			if n == 0 do return 0
			k += n
		}
		return k + 1 if k < len(sig) && k > 1 else 0
	}
	return 0
}

// Writing: values are aligned as the wire format wants, counting from the
// message's start.

@(private)
dbus_w_pad :: proc(w: ^Dbus_Writer, to: int) {
	for (len(w.buf) - w.base) % to != 0 do append(w.buf, 0)
}

@(private)
dbus_w_u8 :: proc(w: ^Dbus_Writer, v: u8) {
	append(w.buf, v)
}

@(private)
dbus_w_bool :: proc(w: ^Dbus_Writer, v: bool) {
	dbus_w_u32(w, 1 if v else 0)
}

@(private)
dbus_w_i16 :: proc(w: ^Dbus_Writer, v: i16) {
	dbus_w_pad(w, 2)
	b := transmute([2]u8)i16le(v)
	append(w.buf, ..b[:])
}

@(private)
dbus_w_u32 :: proc(w: ^Dbus_Writer, v: u32) {
	dbus_w_pad(w, 4)
	b := transmute([4]u8)u32le(v)
	append(w.buf, ..b[:])
}

@(private)
dbus_w_i32 :: proc(w: ^Dbus_Writer, v: i32) {
	dbus_w_u32(w, u32(v))
}

@(private)
dbus_w_u64 :: proc(w: ^Dbus_Writer, v: u64) {
	dbus_w_pad(w, 8)
	b := transmute([8]u8)u64le(v)
	append(w.buf, ..b[:])
}

@(private)
dbus_w_f64 :: proc(w: ^Dbus_Writer, v: f64) {
	dbus_w_u64(w, transmute(u64)v)
}

// Strings (and object paths) must be UTF-8 without NULs, or the bus drops
// the connection: anything else is replaced.
@(private)
dbus_w_str :: proc(w: ^Dbus_Writer, s: string) {
	text := s
	if !utf8.valid_string(text) || strings.index_byte(text, 0) >= 0 {
		text, _ = strings.replace_all(strings.to_valid_utf8(text, "\uFFFD", context.temp_allocator), "\x00", "\uFFFD", context.temp_allocator)
	}
	dbus_w_u32(w, u32(len(text)))
	append(w.buf, text)
	append(w.buf, 0)
}

@(private)
dbus_w_sig :: proc(w: ^Dbus_Writer, sig: string) {
	append(w.buf, u8(len(sig)))
	append(w.buf, sig)
	append(w.buf, 0)
}

// Starts an array of elements aligned to `align`; returns what
// `dbus_w_array_end` needs to set its length.
@(private)
dbus_w_array_begin :: proc(w: ^Dbus_Writer, align: int) -> [2]int {
	dbus_w_u32(w, 0)
	at := len(w.buf) - 4
	dbus_w_pad(w, align)
	return {at, len(w.buf)}
}

@(private)
dbus_w_array_end :: proc(w: ^Dbus_Writer, mark: [2]int) {
	n := transmute([4]u8)u32le(len(w.buf) - mark[1])
	copy(w.buf[mark[0]:][:4], n[:])
}

// Structs and dict entries start 8-aligned.
@(private)
dbus_w_struct :: proc(w: ^Dbus_Writer) {
	dbus_w_pad(w, 8)
}

// A variant: its signature; the value follows.
@(private)
dbus_w_variant :: proc(w: ^Dbus_Writer, sig: string) {
	dbus_w_sig(w, sig)
}

// Reading: past the end or malformed, values read as zero and `ok` turns
// false.

@(private)
dbus_r_align :: proc(r: ^Dbus_Reader, to: int) {
	r.pos = dbus_align(r.pos, to)
	if r.pos > len(r.data) do r.ok = false
}

@(private)
dbus_r_bytes :: proc(r: ^Dbus_Reader, n: int) -> []u8 {
	if !r.ok || n < 0 || r.pos + n > len(r.data) {
		r.ok = false
		return nil
	}
	b := r.data[r.pos:][:n]
	r.pos += n
	return b
}

@(private)
dbus_r_u8 :: proc(r: ^Dbus_Reader) -> u8 {
	b := dbus_r_bytes(r, 1)
	return b[0] if len(b) == 1 else 0
}

@(private)
dbus_r_u16 :: proc(r: ^Dbus_Reader) -> u16 {
	dbus_r_align(r, 2)
	v, _ := endian.get_u16(dbus_r_bytes(r, 2), .Big if r.big else .Little)
	return v
}

@(private)
dbus_r_u32 :: proc(r: ^Dbus_Reader) -> u32 {
	dbus_r_align(r, 4)
	v, _ := endian.get_u32(dbus_r_bytes(r, 4), .Big if r.big else .Little)
	return v
}

@(private)
dbus_r_u64 :: proc(r: ^Dbus_Reader) -> u64 {
	dbus_r_align(r, 8)
	v, _ := endian.get_u64(dbus_r_bytes(r, 8), .Big if r.big else .Little)
	return v
}

@(private)
dbus_r_i32 :: proc(r: ^Dbus_Reader) -> i32 {
	return i32(dbus_r_u32(r))
}

@(private)
dbus_r_bool :: proc(r: ^Dbus_Reader) -> bool {
	v := dbus_r_u32(r)
	if v > 1 do r.ok = false
	return v == 1
}

@(private)
dbus_r_f64 :: proc(r: ^Dbus_Reader) -> f64 {
	return transmute(f64)dbus_r_u64(r)
}

// Strings and object paths. Lengths are checked as the u32s they are on the
// wire: as an `int` on a 32-bit target, 0xFFFFFFFF would be -1.
@(private)
dbus_r_str :: proc(r: ^Dbus_Reader) -> string {
	n := dbus_r_u32(r)
	if !r.ok || u64(n) + 1 > u64(len(r.data) - r.pos) {
		r.ok = false
		return ""
	}
	b := dbus_r_bytes(r, int(n) + 1)
	if b[n] != 0 {
		r.ok = false
		return ""
	}
	return string(b[:n])
}

@(private)
dbus_r_sig :: proc(r: ^Dbus_Reader) -> string {
	n := int(dbus_r_u8(r))
	b := dbus_r_bytes(r, n + 1)
	if len(b) != n + 1 || b[n] != 0 {
		r.ok = false
		return ""
	}
	return string(b[:n])
}

// Starts an array of elements aligned to `align`: returns where it ends.
@(private)
dbus_r_array :: proc(r: ^Dbus_Reader, align: int) -> int {
	n := dbus_r_u32(r)
	dbus_r_align(r, align)
	if !r.ok || u64(n) > u64(len(r.data) - r.pos) {
		r.ok = false
		return r.pos
	}
	return r.pos + int(n)
}

// A number of any integer or floating type (variants carry what the
// client chose).
@(private)
dbus_r_number :: proc(r: ^Dbus_Reader, sig: string) -> f64 {
	switch sig {
	case "y": return f64(dbus_r_u8(r))
	case "n": return f64(i16(dbus_r_u16(r)))
	case "q": return f64(dbus_r_u16(r))
	case "i": return f64(dbus_r_i32(r))
	case "u": return f64(dbus_r_u32(r))
	case "x": return f64(i64(dbus_r_u64(r)))
	case "t": return f64(dbus_r_u64(r))
	case "d": return dbus_r_f64(r)
	}
	r.ok = false
	return 0
}

// Skips one value of the single complete type `sig`. `sig` comes off the
// wire: it is checked once here, so the container cases below only ever see
// well-formed signatures (`depth` > 0 are pieces of one that was checked).
@(private)
dbus_r_skip :: proc(r: ^Dbus_Reader, sig: string, depth := 0) {
	if !r.ok do return
	if sig == "" || depth > 64 || (depth == 0 && dbus_sig_len(sig) != len(sig)) {
		r.ok = false
		return
	}
	switch sig[0] {
	case 'y':                     dbus_r_u8(r)
	case 'n', 'q':                dbus_r_u16(r)
	case 'b', 'i', 'u', 'h':      dbus_r_u32(r)
	case 'x', 't', 'd':           dbus_r_u64(r)
	case 's', 'o':                dbus_r_str(r)
	case 'g':                     dbus_r_sig(r)
	case 'v':
		inner := dbus_r_sig(r)
		if dbus_sig_len(inner) != len(inner) {
			r.ok = false
			return
		}
		dbus_r_skip(r, inner, depth + 1)
	case 'a':
		elem := sig[1:][:dbus_sig_len(sig[1:])]
		end := dbus_r_array(r, dbus_alignment(elem))
		for r.ok && r.pos < end do dbus_r_skip(r, elem, depth + 1)
		if r.pos != end do r.ok = false
	case '(', '{':
		dbus_r_align(r, 8)
		inner := sig[1:len(sig) - 1]
		for inner != "" && r.ok {
			n := dbus_sig_len(inner)
			if n == 0 {
				r.ok = false
				return
			}
			dbus_r_skip(r, inner[:n], depth + 1)
			inner = inner[n:]
		}
	case:
		r.ok = false
	}
}

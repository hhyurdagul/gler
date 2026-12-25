#+build linux
package gler_tests

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"
import "../gler"

// The AT-SPI backend against a bus of a few lines: it lets the app in, then
// calls one method of it and counts what comes back (dbus_test.odin has the
// thorough one).

@(private = "file")
Bus :: struct {
	path:      string,
	listener:  posix.FD,
	conn:      posix.FD,
	object:    string, // the call: path, interface, member, signature, body
	interface: string,
	member:    string,
	signature: string,
	body:      []u8,
	slow_ms:   int, // before it reads the answer
	listens:   bool, // assistive technology is attached, for all events
	frames:    int,  // how many frames the UI had
	trees:     int,  // ...and how many of them the accessibility tree was taken of
	answered:  u8,  // the reply's type: 2 return, 3 error, 0: the app hung up
	size:      int, // ...and its size
	done:      bool, // atomic
}

@(private = "file")
put_u32 :: proc(b: ^[dynamic]u8, v: u32) {
	for len(b) % 4 != 0 do append(b, 0)
	v := transmute([4]u8)v
	append(b, ..v[:])
}

@(private = "file")
put_str :: proc(b: ^[dynamic]u8, s: string) {
	put_u32(b, u32(len(s)))
	append(b, s)
	append(b, 0)
}

@(private = "file")
send_msg :: proc(b: ^Bus, type: u8, reply: u32, path, interface, member, signature: string, body: []u8) {
	out := make([dynamic]u8, context.temp_allocator)
	append(&out, 'l', type, 0, 1)
	put_u32(&out, u32(len(body)))
	put_u32(&out, 777)
	put_u32(&out, 0)
	field :: proc(out: ^[dynamic]u8, code: u8, sig: u8) {
		for len(out) % 8 != 0 do append(out, 0)
		append(out, code, 1, sig, 0)
	}
	for s, k in ([3]string{path, interface, member}) do if s != "" {
		field(&out, u8(k + 1), 'o' if k == 0 else 's')
		put_str(&out, s)
	}
	field(&out, 7, 's')
	put_str(&out, ":1.9")
	if reply != 0 {
		field(&out, 5, 'u')
		put_u32(&out, reply)
	}
	if signature != "" {
		field(&out, 8, 'g')
		append(&out, u8(len(signature)))
		append(&out, signature)
		append(&out, 0)
	}
	n := transmute([4]u8)u32(len(out) - 16)
	copy(out[12:16], n[:])
	for len(out) % 8 != 0 do append(&out, 0)
	append(&out, ..body)
	send_all(b.conn, string(out[:]))
}

@(private = "file")
run_bus :: proc(b: ^Bus) {
	defer sync.atomic_store(&b.done, true)
	p := []posix.pollfd{{fd = b.listener, events = {.IN}}}
	if posix.poll(raw_data(p), 1, 20_000) <= 0 do return
	b.conn = posix.accept(b.listener, nil, nil)
	defer posix.close(b.conn)
	in_ := make([dynamic]u8)
	defer delete(in_)
	fill :: proc(b: ^Bus, buf: ^[dynamic]u8) -> bool {
		chunk: [65536]u8
		n, res := receive(b.conn, chunk[:])
		append(buf, ..chunk[:n])
		return res == .Data
	}
	for !strings.contains(string(in_[:]), "\r\n") do if !fill(b, &in_) do return
	ok := "OK 0123456789abcdef0123456789abcdef\r\n"
	send_all(b.conn, ok)
	for !strings.contains(string(in_[:]), "BEGIN\r\n") do if !fill(b, &in_) do return
	remove_range(&in_, 0, strings.index(string(in_[:]), "BEGIN\r\n") + 7)
	u32_at :: proc(b: []u8) -> u32 {return (^u32)(raw_data(b))^}
	called := false
	for {
		size := 0
		if len(in_) >= 16 do size = (16 + int(u32_at(in_[12:])) + 7) &~ 7 + int(u32_at(in_[4:]))
		if size == 0 || len(in_) < size {
			if !fill(b, &in_) do return
			continue
		}
		type, serial, text := in_[1], u32_at(in_[8:]), string(in_[:min(size, 400)])
		body := make([dynamic]u8, context.temp_allocator)
		switch {
		case called && (type == 2 || type == 3):
			b.answered, b.size = type, size
			return
		case type != 1:
		case strings.contains(text, "Hello"):
			put_str(&body, ":1.50")
			send_msg(b, 2, serial, "", "", "", "s", body[:])
		case strings.contains(text, "Embed"):
			put_str(&body, ":1.2")
			put_str(&body, "/org/a11y/atspi/accessible/root")
			send_msg(b, 2, serial, "", "", "", "(so)", body[:])
		case strings.contains(text, "GetRegisteredEvents"):
			put_u32(&body, 24 if b.listens else 0)
			put_u32(&body, 0)
			if b.listens {
				put_str(&body, ":1.77")
				put_str(&body, "object:")
			}
			send_msg(b, 2, serial, "", "", "", "a(ss)", body[:])
			send_msg(b, 1, 0, b.object, b.interface, b.member, b.signature, b.body)
			called = true
			time.sleep(time.Duration(b.slow_ms) * time.Millisecond)
		}
		remove_range(&in_, 0, size)
	}
}

// Drives `ui`, made by `make_ui` for the bus's address, until the call is
// answered (or 20 s).
@(private = "file")
ask :: proc(t: ^testing.T, b: ^Bus, build: proc(ui: ^gler.UI)) {
	b.path = fmt.aprintf("/tmp/gler-review-bus-%d-%x.sock", posix.getpid(), uintptr(b)) // (the tests run side by side)
	defer delete(b.path)
	s := gler.socket_open()
	if !testing.expect(t, gler.socket_bind(s, b.path) && gler.socket_listen(s, 1)) do return
	b.listener = s
	defer gler.socket_close(s)
	defer posix.unlink(strings.clone_to_cstring(b.path, context.temp_allocator))
	th := thread.create_and_start_with_poly_data(b, run_bus)
	defer thread.destroy(th)
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, a11y_bus = fmt.tprintf("unix:path=%s", b.path)})
	defer gler.destroy(ui)
	build(ui)
	start := time.tick_now()
	taken: u64
	for !sync.atomic_load(&b.done) && time.tick_since(start) < 20 * time.Second {
		_ = gler.wait(ui)
		if ui.a11y_backend.frame != taken {
			taken = ui.a11y_backend.frame
			b.trees += 1
		}
		b.frames = int(ui.frame)
		time.sleep(200 * time.Microsecond)
	}
	thread.join(th)
}

// A window the stylesheet shows nothing of has an empty tree: the
// application has no children then.
@(test)
review_system_dbus_root_of_an_undisplayed_window :: proc(t: ^testing.T) {
	index := [4]u8{}
	for b in ([]Bus {
		{member = "GetChildren"},
		{member = "GetChildAtIndex", signature = "i", body = index[:]},
		{member = "GetItems", object = "/org/a11y/atspi/cache", interface = "org.a11y.atspi.Cache"},
	}) {
		b := b
		if b.object == "" do b.object, b.interface = "/org/a11y/atspi/accessible/root", "org.a11y.atspi.Accessible"
		ask(t, &b, proc(ui: ^gler.UI) {
			gler.add_stylesheet(ui, "a.css", ":root { display: none }")
			gler.mount(ui, gler.text("x"))
		})
		testing.expectf(t, b.answered == 2, "%s: %d", b.member, b.answered)
	}
}

// The cache of a big tree is one answer of more than 8 MiB: the client gets
// it, slow as it is to read.
@(test)
review_system_dbus_cache_of_a_big_tree :: proc(t: ^testing.T) {
	b := Bus{member = "GetItems", object = "/org/a11y/atspi/cache", interface = "org.a11y.atspi.Cache", slow_ms = 300}
	ask(t, &b, proc(ui: ^gler.UI) {
		for _ in 0 ..< 60 {
			rows := make([]gler.Desc, 600, context.temp_allocator)
			for &r in rows do r = gler.text("a row of text")
			gler.mount(ui, gler.col(children = rows))
			free_all(context.temp_allocator)
		}
	})
	testing.expectf(t, b.answered == 2 && b.size > 9 << 20, "%d, %d bytes", b.answered, b.size)
}

// An animation is nothing assistive technology asks to hear of frame by
// frame: the tree is not built for each.
@(test)
review_system_dbus_animation_builds_no_trees :: proc(t: ^testing.T) {
	b := Bus{object = "/org/a11y/atspi/accessible/root", interface = "org.a11y.atspi.Accessible", member = "GetChildren", slow_ms = 400, listens = true}
	ask(t, &b, proc(ui: ^gler.UI) {
		gler.add_stylesheet(ui, "a.css", "#spin { width: 20px; height: 20px; animation: spin 1s linear infinite } @keyframes spin { to { transform: rotate(360deg) } }")
		gler.run_clock(ui) // as in a window
		gler.mount(ui, gler.row(children = {gler.button("Spin", Act.One, id = "spin")}))
	})
	testing.expect_value(t, b.answered, 2)
	testing.expectf(t, b.frames > 20, "%d frames", b.frames)
	testing.expectf(t, b.trees > 0 && b.trees < 8, "%d trees in %d frames", b.trees, b.frames)
}

@(private = "file")
Act :: enum {One}

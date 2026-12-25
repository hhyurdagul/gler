#+build linux
package gler_tests

import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"
import "../gler"

// The control socket and clients that go, stay, or come when there is no
// room; an app too busy to take a connection.

@(private = "file")
Count :: enum {Up}

// An app that counts clicks on `#inc` in `#count` until `quit`.
@(private = "file")
serve :: proc(t: ^testing.T, name: string, data: ^$T, client: proc(d: ^T)) {
	data.path = strings.clone(tmp_path("gler-control-%s-%d.sock", name, os.get_pid()))
	defer delete(data.path)
	ui := control_ui(data.path)
	defer gler.destroy(ui)
	if !testing.expect(t, gler.control_path(ui) == data.path, "no control socket") do return
	count := gler.find(ui, "count")
	th := thread.create_and_start_with_poly_data(data, client)
	n := 0
	for gler.wait(ui) {
		for ev in gler.poll(ui) do if act, ok := gler.action(ev, Count); ok && act == .Up {
			n += 1
			gler.set_text(ui, count, fmt.tprint(n))
		}
		free_all(context.temp_allocator)
	}
	thread.join(th)
	thread.destroy(th)
}

@(private = "file")
control_ui :: proc(path: string) -> ^gler.UI {
	ui := gler.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, control = path})
	gler.mount(ui, gler.col(children = {gler.text("0", id = "count"), gler.button("+", Count.Up, id = "inc")}))
	return ui
}

// What `s` gets until a newline or its end; false when nothing came in 10 s.
@(private = "file")
line_of :: proc(s: gler.Socket, buf: []u8) -> (string, bool) {
	n := 0
	for n < len(buf) {
		got, res := receive(s, buf[n:])
		if res != .Data do break
		n += got
		if strings.index_byte(string(buf[:n]), '\n') >= 0 do break
	}
	return string(buf[:n]), n > 0
}

@(private = "file")
Once :: struct {
	path:  string,
	reply: [512]u8,
	said:  string,
}

// A client that closes without reading what it got has all it sent run: how
// much of it did hung on how soon it went.
@(test)
review_control_a_gone_clients_lines_run :: proc(t: ^testing.T) {
	d: Once
	serve(t, "gone", &d, proc(d: ^Once) {
		s := connect_socket(d.path)
		send_all(s, strings.repeat("click #inc\n", 300, context.temp_allocator))
		p := []gler.Poll_Fd{gler.poll_fd(s, true, false)}
		_ = gler.socket_poll(p, 10_000) // the first replies are there, unread
		gler.socket_close(s)
		s = connect_socket(d.path)
		send_all(s, "wait --timeout 5 #count 300\nquit\n")
		d.said, _ = line_of(s, d.reply[:])
		gler.socket_close(s)
	})
	testing.expectf(t, strings.contains(d.said, `"ok":true`), "%s", d.said)
}

@(private = "file")
Crowd :: struct {
	path:        string,
	gone:        bool, // they close for good
	reply, last: [512]u8,
	said, first: string,
}

@(private = "file")
crowd :: proc(d: ^Crowd) {
	waiting: [gler.MAX_CLIENTS]gler.Socket
	for &s in waiting {
		s = connect_socket(d.path)
		send_all(s, "wait --timeout 600 #never\n")
		if d.gone do gler.socket_close(s)
		else do gler.socket_end(s)
		time.sleep(2 * time.Millisecond) // (accepted in order, 16 at a time)
	}
	time.sleep(50 * time.Millisecond)
	s := connect_socket(d.path)
	send_all(s, "expect #count 0\n")
	d.said, _ = line_of(s, d.reply[:])
	if !d.gone {
		d.first, _ = line_of(waiting[0], d.last[:])
		for w in waiting do gler.socket_close(w)
	}
	send_all(s, "quit\n")
	buf: [512]u8
	_, _ = line_of(s, buf[:])
	gler.socket_close(s)
}

// Clients that only wait give their connection to one that has work.
@(test)
review_control_waiters_make_room :: proc(t: ^testing.T) {
	d: Crowd
	serve(t, "room", &d, crowd)
	testing.expectf(t, strings.contains(d.said, `"ok":true`), "%q", d.said)
	testing.expectf(t, strings.contains(d.first, "stopped waiting"), "%q", d.first)
}

// ...and those that closed hold none.
@(test)
review_control_gone_waiters_hold_nothing :: proc(t: ^testing.T) {
	d := Crowd{gone = true}
	serve(t, "left", &d, crowd)
	testing.expectf(t, strings.contains(d.said, `"ok":true`), "%q", d.said)
}

// An app whose socket refuses connections (macOS and Windows do so when its
// queue is full) keeps its socket.
@(test)
review_control_a_refusing_app_is_not_dead :: proc(t: ^testing.T) {
	dir := tmp_path("gler-control-busy-%d", os.get_pid())
	testing.expect_value(t, gler.private_dir(dir, true), "")
	defer os.remove(dir)
	path := fmt.tprintf("%s/app-1.sock", dir)
	ui := control_ui(path)
	id, _ := gler.socket_file(path)
	posix.shutdown(ui.control.fd, .RD) // refuses from now on
	_, res, _ := gler.dial(path, 20)
	testing.expect_value(t, res, gler.Dial_Result.Timeout)
	found := gler.scan_instances(dir, "app", 0, 20)
	testing.expect(t, len(found) == 1 && found[0].busy, "not listed as a busy app")
	now, _ := gler.socket_file(path)
	testing.expect(t, now == id, "the socket of a live app is gone")
	gler.destroy(ui)
	_, kind := gler.socket_file(path)
	testing.expect_value(t, kind, gler.Path_Kind.None)
	testing.expect(t, !os.exists(fmt.tprintf("%s.lock", path)))

	// One nobody holds is dead, whatever lock file lies there.
	s := gler.socket_open()
	testing.expect(t, gler.socket_bind(s, path))
	gler.socket_close(s)
	testing.expect(t, os.write_entire_file(fmt.tprintf("%s.lock", path), "") == nil)
	testing.expect_value(t, len(gler.scan_instances(dir, "app", 0, 20)), 0)
	_, kind = gler.socket_file(path)
	testing.expect_value(t, kind, gler.Path_Kind.None)
	testing.expect(t, !os.exists(fmt.tprintf("%s.lock", path)))
}

// A connection that cannot be accepted (no descriptor left) does not keep
// the app busy trying.
@(test)
review_control_accept_that_fails_backs_off :: proc(t: ^testing.T) {
	path := tmp_path("gler-control-accept-%d.sock", os.get_pid())
	ui := control_ui(path)
	defer gler.destroy(ui)
	posix.shutdown(ui.control.fd, .RDWR) // accept() finds nothing now, and poll() ends at once
	gler.run_clock(ui)
	gler.after(ui, 400, Count.Up)
	cpu :: proc() -> time.Duration {
		ts: posix.timespec
		posix.clock_gettime(.THREAD_CPUTIME_ID, &ts)
		return time.Duration(ts.tv_sec) * time.Second + time.Duration(ts.tv_nsec)
	}
	start := cpu()
	testing.expect(t, gler.wait(ui))
	used := cpu() - start
	testing.expectf(t, used < 100 * time.Millisecond, "%v of work in 400 ms", used)
}

// The socket file is closed to others from the moment it is there.
@(test)
review_control_socket_file_is_private_from_the_start :: proc(t: ^testing.T) {
	path := tmp_path("gler-control-mode-%d.sock", os.get_pid())
	s := gler.socket_open()
	defer gler.socket_close(s)
	testing.expect(t, gler.socket_bind(s, path))
	defer posix.unlink(strings.clone_to_cstring(path, context.temp_allocator))
	st: posix.stat_t
	posix.lstat(strings.clone_to_cstring(path, context.temp_allocator), &st)
	testing.expectf(t, transmute(c.uint)st.st_mode & 0o777 == 0o600, "mode %o", transmute(c.uint)st.st_mode & 0o777)
}

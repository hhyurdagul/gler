package skald_tests

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"
import sk "../skald"

@(private = "file")
Socket_Client :: struct {
	path:     string,
	requests: []string,
	replies:  [dynamic]string,
}

// Connects to the app's control socket (it may not listen yet), -1 when it never does.
@(private = "file")
connect_socket :: proc(path: string) -> posix.FD {
	for _ in 0 ..< 200 {
		addr: posix.sockaddr_un
		addr.sun_family = .UNIX
		for i in 0 ..< len(path) do addr.sun_path[i] = c.char(path[i])
		when ODIN_OS != .Linux do addr.sun_len = u8(size_of(addr))
		fd := posix.socket(.UNIX, .STREAM)
		if posix.connect(fd, (^posix.sockaddr)(&addr), posix.socklen_t(size_of(addr))) == .OK do return fd
		posix.close(fd)
		time.sleep(5 * time.Millisecond)
	}
	return -1
}

// Connects to the app's control socket and sends each line, collecting replies.
@(private = "file")
run_client :: proc(s: ^Socket_Client) {
	fd := connect_socket(s.path)
	if fd < 0 do return
	defer posix.close(fd)

	pending := make([dynamic]u8)
	defer delete(pending)
	for req in s.requests {
		line := strings.concatenate({req, "\n"}, context.temp_allocator)
		posix.send(fd, raw_data(line), c.size_t(len(line)), {.NOSIGNAL})
		for {
			if nl := strings.index_byte(string(pending[:]), '\n'); nl >= 0 {
				append(&s.replies, strings.clone(string(pending[:nl]), runtime.heap_allocator()))
				remove_range(&pending, 0, nl + 1)
				break
			}
			buf: [4096]u8
			n := posix.recv(fd, raw_data(buf[:]), len(buf), {})
			if n <= 0 do return
			append(&pending, ..buf[:n])
		}
	}
}

@(private = "file")
counter_ui :: proc(config: sk.Config) -> ^sk.UI {
	cfg := config
	cfg.quiet = true
	cfg.ignore_args = true
	cfg.no_window = true
	ui := sk.create(cfg)
	sk.add_stylesheet(ui, "app.css", `#root { flex: 1; align-items: center }`)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.text("0", id = "count"),
		sk.button("+", Msg.Inc, id = "inc"),
		sk.button("-", Msg.Dec, id = "dec", disabled = true),
	}))
	return ui
}

// The app side of the counter: handles Inc by updating #count.
@(private = "file")
counter_loop :: proc(ui: ^sk.UI) -> int {
	count := sk.find(ui, "count")
	n := 0
	for sk.wait(ui) {
		for ev in sk.poll(ui) {
			msg := sk.action(ev, Msg) or_continue
			if msg == .Inc do n += 1
			sk.set_text(ui, count, fmt.tprint(n))
		}
	}
	return n
}

@(test)
control_socket_answers_commands :: proc(t: ^testing.T) {
	path := fmt.tprintf("/tmp/skald-test-%d.sock", posix.getpid())
	ui := counter_ui({title = "T", size = {200, 100}, control = path})
	defer sk.destroy(ui)

	client := Socket_Client {
		path = path,
		requests = {
			`tree`,
			`click #inc`,
			`click #dec`,
			`click #missing`,
			`explain #count`,
			`tree col > button`,
			`quit`,
		},
		replies = make([dynamic]string, runtime.heap_allocator()),
	}
	defer {
		for r in client.replies do delete(r, runtime.heap_allocator())
		delete(client.replies)
	}
	th := thread.create_and_start_with_poly_data(&client, run_client)
	n := counter_loop(ui)
	thread.join(th)
	thread.destroy(th)

	r := client.replies[:]
	testing.expect_value(t, len(r), 7)
	if len(r) != 7 do return
	testing.expect(t, strings.contains(r[0], `button #inc \"+\" action=Inc`))
	testing.expect(t, strings.contains(r[1], `"result":"clicked"`) && strings.contains(r[1], `#count text \"0\" → \"1\"`))
	testing.expect(t, strings.contains(r[2], `"result":"disabled"`))
	testing.expect_value(t, r[3], `{"ok":false,"error":"no node matches '#missing'"}`)
	testing.expect(t, strings.contains(r[4], `"text":"text #count \"1\"`))
	testing.expect(t, strings.contains(r[5], `button #dec`) && !strings.contains(r[5], `#count`))
	testing.expect_value(t, r[6], `{"ok":true}`)
	testing.expect_value(t, n, 1)
}

// Peers that leave early: one finishes a command and dies in the middle of the
// next, one half-closes after its request, then a regular client ends the run.
@(private = "file")
Leaving_Clients :: struct {
	using client: Socket_Client,
	half_reply:   string,
	half_eof:     bool, // the app closed its end after replying
}

@(private = "file")
run_leaving_clients :: proc(l: ^Leaving_Clients) {
	if fd := connect_socket(l.path); fd >= 0 {
		partial := "click #inc\nclick #inc\ntree"
		posix.send(fd, raw_data(partial), c.size_t(len(partial)), {.NOSIGNAL})
		posix.close(fd)
	}
	if fd := connect_socket(l.path); fd >= 0 {
		req := "tree\n"
		posix.send(fd, raw_data(req), c.size_t(len(req)), {.NOSIGNAL})
		posix.shutdown(fd, .WR)
		timeout := posix.timeval{tv_sec = 5} // a regression fails instead of hanging
		posix.setsockopt(fd, posix.SOL_SOCKET, .RCVTIMEO, &timeout, size_of(timeout))
		got := make([dynamic]u8, context.temp_allocator)
		for {
			buf: [4096]u8
			n := posix.recv(fd, raw_data(buf[:]), len(buf), {})
			if n < 0 do break
			if n == 0 {
				l.half_eof = true
				break
			}
			append(&got, ..buf[:n])
		}
		l.half_reply = strings.clone(string(got[:]), runtime.heap_allocator())
		posix.close(fd)
	}
	run_client(&l.client)
}

@(test)
control_socket_retires_clients_that_leave :: proc(t: ^testing.T) {
	path := fmt.tprintf("/tmp/skald-test-leave-%d.sock", posix.getpid())
	ui := counter_ui({title = "T", size = {200, 100}, control = path})
	defer sk.destroy(ui)

	l := Leaving_Clients {
		client = {path = path, requests = {`quit`}, replies = make([dynamic]string, runtime.heap_allocator())},
	}
	defer {
		for r in l.replies do delete(r, runtime.heap_allocator())
		delete(l.replies)
		delete(l.half_reply, runtime.heap_allocator())
	}
	th := thread.create_and_start_with_poly_data(&l, run_leaving_clients)
	n := counter_loop(ui)
	thread.join(th)
	thread.destroy(th)

	// Both clicks arrived complete before the first client died, so they run;
	// its half-written `tree` does not.
	testing.expect_value(t, n, 2)
	// A client that only stopped sending still gets its reply, and the app
	// closes the connection afterwards.
	testing.expect(t, strings.has_prefix(l.half_reply, `{"ok":true`) && strings.has_suffix(l.half_reply, "\n"))
	testing.expect(t, strings.count(l.half_reply, "\n") == 1)
	testing.expect(t, l.half_eof)
	testing.expect_value(t, len(l.replies), 1)
	// Neither departed client is kept (the last one may not be seen to leave yet).
	testing.expect(t, len(ui.control.clients) <= 1)
}

@(test)
commands_file_drives_the_app_and_writes_screenshots :: proc(t: ^testing.T) {
	dir := fmt.tprintf("/tmp/skald-screenshots-%d", posix.getpid())
	defer os.remove_all(dir)
	ui := counter_ui({size = {200, 100}, out_dir = dir, commands = `
# comment lines and blank lines are skipped
expect #count 0
click #inc
click "col > button:last-child"
expect #count 1
click 100 10
tree col > button
dump #count
pick 100 10
explain #inc
css
errors
size 220 120
media prefers-color-scheme dark
matches (prefers-color-scheme: dark) and (min-width: 200px)
media prefers-color-scheme auto
screenshot after
screenshot buttons/inc #inc
`})
	defer sk.destroy(ui)
	n := counter_loop(ui)

	testing.expect_value(t, sk.run_failure(ui), "")
	testing.expect_value(t, n, 1) // the second click hit the disabled #dec
	testing.expect(t, os.exists(fmt.tprintf("%s/after.png", dir)))
	layout, err := os.read_entire_file(fmt.tprintf("%s/after.json", dir), context.temp_allocator)
	testing.expect(t, err == nil)
	testing.expect(t, strings.contains(string(layout), `"size":[220,120]`))
	testing.expect(t, strings.contains(string(layout), `{"key":"#count","kind":"text","depth":2,`))
	testing.expect(t, strings.contains(string(layout), `"text":"1"`))
	testing.expect(t, os.exists(fmt.tprintf("%s/buttons/inc.png", dir)))
}

@(test)
commands_file_stops_at_the_first_failure :: proc(t: ^testing.T) {
	cases := []struct {
		commands: string,
		clicks:   int,
		failure:  string,
	} {
		{"click #inc\nexpect #count 5\nclick #inc\n", 1, `check.txt:2: expect #count 5: #count shows "1", expected "5"`},
		{"click #missing\n", 0, `check.txt:1: click #missing: no node matches '#missing'`},
		{"\nclick div\n", 0, `check.txt:2: click div: bad selector 'div': unknown element kind 'div' (kinds: window, col, row, text, button, input, textarea, checkbox, toggle, dropdown, image, option)`},
		{"frobnicate\n", 0, `check.txt:1: frobnicate: unknown command 'frobnicate' (send 'help' for the list)`},
		{"click \"#inc\n", 0, `check.txt:1: click "#inc: unclosed quote`},
		{"check\ncheck --target 100 #inc\n", 0, "check.txt:2: check --target 100 #inc: 1 usability problem:\n  small-target: #inc is 39x31, smaller than 100x100"},
		{"check --contrast 0\n", 0, `check.txt:1: check --contrast 0: usage: check [--target PX] [--contrast RATIO] [SEL]`},
	}
	for c in cases {
		ui := counter_ui({commands_name = "check.txt", commands = c.commands})
		n := counter_loop(ui)
		testing.expect_value(t, n, c.clicks)
		testing.expect_value(t, sk.run_failure(ui), c.failure)
		sk.destroy(ui)
	}
}

@(test)
click_reports_hidden_and_covered_nodes :: proc(t: ^testing.T) {
	ui := new_ui(`
#stack { flex-direction: row }
#under { width: 40px; height: 40px }
#over { width: 40px; height: 40px; margin-left: -40px }
#gone { display: none }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.row(id = "stack", children = {
		sk.button("a", Msg.Inc, id = "under"),
		sk.button("b", Msg.Dec, id = "over"),
		sk.button("c", Msg.Inc, id = "gone"),
	}))
	testing.expect_value(t, sk.click(ui, sk.find(ui, "under")), sk.Click_Result.Covered)
	testing.expect_value(t, sk.click(ui, sk.find(ui, "gone")), sk.Click_Result.Hidden)
	testing.expect_value(t, len(sk.poll(ui)), 0)
	testing.expect_value(t, sk.click(ui, sk.find(ui, "over")), sk.Click_Result.Clicked)
	events := sk.poll(ui)
	testing.expect_value(t, len(events), 1)
	if len(events) == 1 {
		msg, ok := sk.action(events[0], Msg)
		testing.expect(t, ok && msg == .Dec)
	}
}

@(test)
keyboard_commands_drive_inputs :: proc(t: ^testing.T) {
	commands := `
fill #name "Ada Lovelace"
expect #name "Ada Lovelace"
key ctrl+a backspace
expect #name ""
type "Grace"
key shift+left shift+left
type "ce!"
expect #name "Grace!"
key tab
expect #save:focus
key enter
expect #status "saved Grace!"
focus #name
key escape
expect #status "escape"
blur
focus #status
`
	ui := sk.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, commands_name = "keys.txt", commands = commands})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.input(id = "name", placeholder = "Name"),
		sk.button("Save", Msg.Inc, id = "save"),
		sk.text("", id = "status"),
	}))
	name, status := sk.find(ui, "name"), sk.find(ui, "status")
	for sk.wait(ui) {
		for ev in sk.poll(ui) {
			switch {
			case ev.kind == .Action:
				sk.set_text(ui, status, strings.concatenate({"saved ", sk.get_text(ui, name)}, context.temp_allocator))
			case sk.is_key(ev, .Escape):
				sk.set_text(ui, status, "escape")
			}
		}
	}
	// Everything up to the last line passes; a text node cannot take focus.
	testing.expect_value(t, sk.run_failure(ui), `keys.txt:18: focus #status: #status cannot take focus (only enabled, visible buttons, clickable boxes and inputs can)`)
}

// A screenshot of a node with no box says so (it used to fail encoding an
// empty PNG).
@(test)
commands_screenshot_of_a_hidden_node :: proc(t: ^testing.T) {
	dir := fmt.tprintf("/tmp/skald-hidden-shot-%d", posix.getpid())
	defer os.remove_all(dir)
	ui := counter_ui({size = {200, 100}, out_dir = dir, commands = "screenshot gone #count\n"})
	defer sk.destroy(ui)
	sk.add_stylesheet(ui, "hide.css", `#count { display: none }`)
	counter_loop(ui)
	testing.expectf(t, strings.contains(sk.run_failure(ui), "#count has no visible box to capture"), "got %q", sk.run_failure(ui))
}

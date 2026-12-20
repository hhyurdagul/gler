package skald_tests

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:log"
import "core:math"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:unicode/utf8"
import "core:encoding/json"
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

// `tree` shows a paragraph's spans and links with their text; `click` on a
// link activates it (on a plain span it presses the paragraph's text);
// `expect` reads a span's text.
@(test)
commands_click_and_show_spans :: proc(t: ^testing.T) {
	path := fmt.tprintf("/tmp/skald-spans-test-%d.sock", posix.getpid())
	ui := sk.create({quiet = true, ignore_args = true, no_window = true, size = {300, 100}, control = path})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.text("0", id = "count"),
		sk.para(id = "p", children = {sk.span("Read ", id = "s"), sk.span("this", class = "b"), sk.span(" or "), sk.link("count it", Msg.Inc, id = "l")}),
	}))
	client := Socket_Client {
		path = path,
		requests = {`tree #p`, `click #l`, `click #s`, `expect #l "count it"`, `focus #l`, `key enter`, `quit`},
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
	testing.expectf(t, strings.contains(r[0], `text #p \"\"`) && strings.contains(r[0], `span #s \"Read \"`) && strings.contains(r[0], `span #p/span[1] .b \"this\"`) && strings.contains(r[0], `link #l \"count it\" action=Inc`), "tree: %s", r[0])
	testing.expectf(t, strings.contains(r[1], `"result":"clicked"`) && strings.contains(r[1], `#count text \"0\" → \"1\"`), "click #l: %s", r[1])
	testing.expectf(t, strings.contains(r[2], `"result":"clicked"`) && !strings.contains(r[2], `#count`), "click #s: %s", r[2])
	testing.expectf(t, strings.has_prefix(r[3], `{"ok":true`), "expect #l: %s", r[3])
	testing.expectf(t, strings.contains(r[5], `#count text \"1\" → \"2\"`), "key enter: %s", r[5])
	testing.expect_value(t, n, 2)
}

// `perf`: the reply's shape, `perf reset` zeroing it, and its usage errors.
// Times are wall clock: only their presence is checked.
@(test)
perf_command_replies :: proc(t: ^testing.T) {
	path := fmt.tprintf("/tmp/skald-perf-test-%d.sock", posix.getpid())
	ui := counter_ui({size = {200, 100}, control = path})
	defer sk.destroy(ui)
	client := Socket_Client {
		path = path,
		requests = {
			`perf frames on 1.5`,
			`hover #inc`,
			`perf`,
			`perf reset`,
			`perf`,
			`perf frames on 0`,
			`perf frames sideways`,
			`perf frames off`,
			`quit`,
		},
		replies = make([dynamic]string, runtime.heap_allocator()),
	}
	defer {
		for r in client.replies do delete(r, runtime.heap_allocator())
		delete(client.replies)
	}
	th := thread.create_and_start_with_poly_data(&client, run_client)
	counter_loop(ui)
	thread.join(th)
	thread.destroy(th)

	r := client.replies[:]
	testing.expect_value(t, len(r), 9)
	if len(r) != 9 do return
	STAGES :: []string{"update", "style", "layout", "scroll", "paint", "damage", "encode", "wait", "submit"}
	COUNTERS :: []string{"frames", "presented", "skipped", "partial", "drawn_px", "cascades"}
	perf_of :: proc(t: ^testing.T, reply: string) -> json.Object {
		v, err := json.parse_string(reply, allocator = context.temp_allocator)
		testing.expect_value(t, err, json.Error.None)
		obj := v.(json.Object) or_else nil
		testing.expect(t, obj["ok"].(json.Boolean) or_else false)
		testing.expect(t, "frame" in obj)
		return obj["perf"].(json.Object) or_else nil
	}
	stat :: proc(p: json.Object, group, name: string, field := "") -> f64 {
		g := p[group].(json.Object) or_else nil
		if field == "" do return f64(g[name].(json.Float) or_else -1)
		s := g[name].(json.Object) or_else nil
		return f64(s[field].(json.Float) or_else -1)
	}

	before := perf_of(t, r[2])
	testing.expect(t, (before["since_ms"].(json.Float) or_else -1) >= 0)
	testing.expect_value(t, before["frames_from"].(json.String) or_else "", "windowless")
	testing.expect_value(t, before["scale"].(json.Float) or_else 0, 1.5)
	for s in STAGES do for f in ([]string{"calls", "avg_us", "max_us", "last_us"}) {
		testing.expectf(t, stat(before, "stages", s, f) >= 0, "stages.%s.%s missing", s, f)
	}
	for c in COUNTERS do testing.expectf(t, stat(before, "counters", c) >= 0, "counters.%s missing", c)
	for g in ([]string{"nodes", "draw_cmds", "gpu_instances", "shapes", "glyphs"}) {
		testing.expectf(t, stat(before, "gauges", g) >= 0, "gauges.%s missing", g)
	}
	// The hover restyled #inc and the windowless frame drew it, partly.
	testing.expect(t, stat(before, "stages", "update", "calls") >= 1)
	testing.expect(t, stat(before, "stages", "style", "calls") >= 1)
	testing.expect(t, stat(before, "counters", "presented") >= 2) // `perf frames on` drew the frame whole
	testing.expect(t, stat(before, "counters", "partial") >= 1)
	testing.expect(t, stat(before, "counters", "cascades") >= 1)
	testing.expect_value(t, stat(before, "gauges", "nodes"), 5) // the root and the app's four
	// The process's own peak: at least the memory the test runner holds now.
	when ODIN_OS == .Linux {
		testing.expect(t, stat(before, "memory", "peak_kib") > 1024)
	} else {
		testing.expect(t, stat(before, "memory", "peak_kib") >= 0)
	}
	// Fonts and the UA sheet took some time; no window, no GPU; the
	// windowless frame came after them.
	testing.expect(t, stat(before, "startup", "fonts_us") > 0)
	testing.expect(t, stat(before, "startup", "stylesheet_us") > 0)
	testing.expect_value(t, stat(before, "startup", "window_us"), 0)
	testing.expect_value(t, stat(before, "startup", "gpu_us"), 0)
	testing.expect(t, stat(before, "startup", "first_frame_us") > stat(before, "startup", "fonts_us"))

	testing.expect(t, strings.has_prefix(r[3], `{"ok":true,"frame":`))
	after := perf_of(t, r[4])
	for s in STAGES do testing.expectf(t, stat(after, "stages", s, "calls") == 0, "stages.%s.calls not reset", s)
	for c in COUNTERS do testing.expectf(t, stat(after, "counters", c) == 0, "counters.%s not reset", c)
	testing.expect_value(t, r[5], `{"ok":false,"error":"usage: perf frames on [SCALE] (0 < SCALE <= 8)"}`)
	testing.expect_value(t, r[6], `{"ok":false,"error":"usage: perf | perf reset | perf frames on [SCALE] | perf frames off"}`)
	testing.expect(t, strings.has_prefix(r[7], `{"ok":true,"frame":`))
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
		{"\nclick div\n", 0, `check.txt:2: click div: bad selector 'div': unknown element kind 'div' (kinds: window, col, row, text, button, input, textarea, checkbox, toggle, dropdown, image, option, slider, radio-group, radio, tabs, tab-list, tab, tab-panel, dialog, tooltip, list, span, link, popover, menu, menu-item, separator)`},
		{"frobnicate\n", 0, `check.txt:1: frobnicate: unknown command 'frobnicate' (send 'help' for the list)`},
		{"click \"#inc\n", 0, `check.txt:1: click "#inc: unclosed quote`},
		{"check\ncheck --target 100 #inc\n", 0, "check.txt:2: check --target 100 #inc: 1 usability problem:\n  small-target: #inc is 39x31, smaller than 100x100"},
		{"check --contrast 0\n", 0, `check.txt:1: check --contrast 0: usage: check [--target PX] [--contrast RATIO] [SEL]`},
		// "NaN" and "Inf" parse as numbers, but no argument can be one (a reply with one is not JSON).
		{"size NaN 100\n", 0, `check.txt:1: size NaN 100: usage: size W H (positive numbers)`},
		{"size 100 -inf\n", 0, `check.txt:1: size 100 -inf: usage: size W H (positive numbers)`},
		{"size 1e999 100\n", 0, `check.txt:1: size 1e999 100: usage: size W H (positive numbers)`},
		{"click nan nan\n", 0, `check.txt:1: click nan nan: usage: click [--button left|right|middle|back|forward] [--mods MODS] [--clicks N] (X Y | SEL)`},
		{"check --target NaN\n", 0, `check.txt:1: check --target NaN: usage: check [--target PX] [--contrast RATIO] [SEL]`},
		{"wheel 10 10 inf 4\n", 0, `check.txt:1: wheel 10 10 inf 4: usage: wheel X Y DX DY (DY > 0 scrolls down)`},
		// A device is not a stylesheet (`/dev/zero` never ends).
		{"css zero /dev/zero\n", 0, `check.txt:1: css zero /dev/zero: cannot read /dev/zero: not a regular file`},
		// A quoted command name is the command; what follows it is its selector.
		{"\"tree\" #zzz\n", 0, `check.txt:1: "tree" #zzz: no node matches '#zzz'`},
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
	events := without_focus(ui)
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

// A private (0700) scratch directory for sockets under /tmp, unique per test.
// The caller removes it. Never the real runtime directory of a running app.
socket_test_dir :: proc(name: string) -> string {
	dir := fmt.aprintf("/tmp/skald-%s-%d", name, posix.getpid(), allocator = context.temp_allocator)
	cdir := strings.clone_to_cstring(dir, context.temp_allocator)
	posix.mkdir(cdir, {.IRUSR, .IWUSR, .IXUSR})
	posix.chmod(cdir, {.IRUSR, .IWUSR, .IXUSR})
	return dir
}

// A raw socket bound at `path` (listening when `backlog` >= 0), -1 on failure.
bind_socket :: proc(path: string, backlog: int) -> posix.FD {
	addr: posix.sockaddr_un
	addr.sun_family = .UNIX
	for i in 0 ..< len(path) do addr.sun_path[i] = c.char(path[i])
	when ODIN_OS != .Linux do addr.sun_len = u8(size_of(addr))
	fd := posix.socket(.UNIX, .STREAM)
	if posix.bind(fd, (^posix.sockaddr)(&addr), posix.socklen_t(size_of(addr))) != .OK {
		posix.close(fd)
		return -1
	}
	if backlog >= 0 && posix.listen(fd, c.int(backlog)) != .OK {
		posix.close(fd)
		return -1
	}
	return fd
}

@(private = "file")
socket_info :: proc(path: string) -> (st: posix.stat_t, is_socket: bool) {
	if posix.lstat(strings.clone_to_cstring(path, context.temp_allocator), &st) != .OK do return {}, false
	return st, posix.S_ISSOCK(st.st_mode)
}

@(test)
control_open_keeps_files_and_live_listeners :: proc(t: ^testing.T) {
	dir := socket_test_dir("ctl3a")
	defer os.remove_all(dir)

	// A path that is a regular file is refused, and the file stays.
	file := fmt.tprintf("%s/notes.txt", dir)
	testing.expect_value(t, os.write_entire_file(file, "precious"), nil)
	ui := counter_ui({control = file})
	testing.expect(t, !ui.control.active)
	data, _ := os.read_entire_file(file, context.temp_allocator)
	testing.expect_value(t, string(data), "precious")
	sk.destroy(ui)

	// A second app on a live app's path is refused; the live one keeps it.
	path := fmt.tprintf("%s/live.sock", dir)
	first := counter_ui({control = path})
	second := counter_ui({control = path})
	testing.expect(t, first.control.active)
	testing.expect(t, !second.control.active)
	sk.destroy(second)
	fd := connect_socket(path)
	testing.expect(t, fd >= 0)
	posix.close(fd)
	sk.destroy(first)
	testing.expect(t, !os.exists(path))
	testing.expect(t, !os.exists(fmt.tprintf("%s.lock", path)))
}

@(test)
control_open_replaces_stale_sockets_and_close_keeps_foreign_ones :: proc(t: ^testing.T) {
	dir := socket_test_dir("ctl3b")
	defer os.remove_all(dir)
	path := fmt.tprintf("%s/app.sock", dir)

	// A socket nobody listens on (the app that bound it crashed) is replaced.
	stale := bind_socket(path, -1)
	testing.expect(t, stale >= 0)
	posix.close(stale)
	ui := counter_ui({control = path})
	testing.expect(t, ui.control.active)
	fd := connect_socket(path)
	testing.expect(t, fd >= 0)
	posix.close(fd)

	// Someone else's socket at the path by the time this app exits is theirs.
	os.remove(path)
	other := bind_socket(path, 4)
	testing.expect(t, other >= 0)
	before, _ := socket_info(path)
	sk.destroy(ui)
	after, still_socket := socket_info(path)
	testing.expect(t, still_socket)
	testing.expect_value(t, after.st_ino, before.st_ino)
	posix.close(other)
}

// Tells the app to quit, on a connection of its own (so a test never hangs).
@(private = "file")
send_quit :: proc(path: string) {
	fd := connect_socket(path)
	if fd < 0 do return
	defer posix.close(fd)
	bye := "quit\n"
	posix.send(fd, raw_data(bye), c.size_t(len(bye)), {.NOSIGNAL})
	buf: [256]u8
	posix.recv(fd, raw_data(buf[:]), len(buf), {})
}

@(private = "file")
Flood :: struct {
	path:    string,
	replies: int,
	valid:   int, // replies that are `tree` replies
	closed:  bool,
}

// Pipelines many commands, reads nothing for a while (the app has to hold
// the replies back), then reads them all.
@(private = "file")
run_flood :: proc(f: ^Flood) {
	COMMANDS :: 4000
	defer send_quit(f.path)
	fd := connect_socket(f.path)
	if fd < 0 do return
	defer posix.close(fd)
	timeout := posix.timeval{tv_sec = 10}
	posix.setsockopt(fd, posix.SOL_SOCKET, .RCVTIMEO, &timeout, size_of(timeout))
	req := strings.repeat("tree\n", COMMANDS, context.temp_allocator)
	sent: int
	for sent < len(req) {
		rest := req[sent:]
		n := posix.send(fd, raw_data(rest), c.size_t(len(rest)), {.NOSIGNAL})
		if n <= 0 do return
		sent += int(n)
	}
	posix.shutdown(fd, .WR) // the app answers everything, then closes
	time.sleep(100 * time.Millisecond)
	got := make([dynamic]u8, context.temp_allocator)
	for {
		buf: [64 * 1024]u8
		n := posix.recv(fd, raw_data(buf[:]), len(buf), {})
		if n <= 0 do break
		append(&got, ..buf[:n])
	}
	for line in strings.split_lines(string(got[:]), context.temp_allocator) {
		if line == "" do continue
		f.replies += 1
		if strings.has_prefix(line, `{"ok":true,"frame":`) && strings.contains(line, `,"tree":`) do f.valid += 1
	}
}

@(test)
control_pipelined_commands_are_all_answered_in_turns :: proc(t: ^testing.T) {
	dir := socket_test_dir("ctl5a")
	defer os.remove_all(dir)
	path := fmt.tprintf("%s/app.sock", dir)
	ui := counter_ui({control = path})
	defer sk.destroy(ui)
	f := Flood{path = path}
	th := thread.create_and_start_with_poly_data(&f, run_flood)
	counter_loop(ui)
	thread.join(th)
	thread.destroy(th)
	// Every `tree` was answered, though the replies far exceed what the
	// socket holds.
	testing.expect_value(t, f.valid, 4000)
	testing.expect_value(t, f.replies, 4000)
}

@(private = "file")
Turns :: struct {
	path:    string,
	busy:    int,  // replies the pipelining client got in all
	at:      int,  // ...when the other client's reply came (-1: it never came)
}

// One client pipelines many commands and reads its replies as they come;
// once its first reply is in, a second client sends one command.
@(private = "file")
run_turns :: proc(f: ^Turns) {
	COMMANDS :: 4000
	f.at = -1
	defer send_quit(f.path)
	busy := connect_socket(f.path)
	if busy < 0 do return
	defer posix.close(busy)
	req := strings.repeat("tree\n", COMMANDS, context.temp_allocator)
	for sent := 0; sent < len(req); {
		rest := req[sent:]
		n := posix.send(busy, raw_data(rest), c.size_t(len(rest)), {.NOSIGNAL})
		if n <= 0 do return
		sent += int(n)
	}
	other := connect_socket(f.path)
	if other < 0 do return
	defer posix.close(other)
	asked := false
	for f.busy < COMMANDS || f.at < 0 {
		fds := [2]posix.pollfd{{fd = busy, events = {.IN}}, {fd = other, events = {.IN}}}
		if posix.poll(&fds[0], 2, 10_000) <= 0 do return
		buf: [64 * 1024]u8
		if .IN in fds[0].revents {
			n := posix.recv(busy, raw_data(buf[:]), len(buf), {})
			if n <= 0 do return
			for b in buf[:n] do if b == '\n' do f.busy += 1
		}
		if .IN in fds[1].revents {
			n := posix.recv(other, raw_data(buf[:]), len(buf), {})
			if n <= 0 do return
			if f.at < 0 do f.at = f.busy
		}
		if !asked && f.busy > 0 {
			asked = true
			one := "tree\n"
			posix.send(other, raw_data(one), c.size_t(len(one)), {.NOSIGNAL})
		}
	}
}

// A client that pipelines thousands of commands (and reads the replies)
// lets another client's command run within a turn or two, not after its
// whole pipeline.
@(test)
control_clients_take_turns :: proc(t: ^testing.T) {
	dir := socket_test_dir("ctl5t")
	defer os.remove_all(dir)
	path := fmt.tprintf("%s/app.sock", dir)
	ui := counter_ui({control = path})
	defer sk.destroy(ui)
	f := Turns{path = path}
	th := thread.create_and_start_with_poly_data(&f, run_turns)
	counter_loop(ui)
	thread.join(th)
	thread.destroy(th)
	testing.expect_value(t, f.busy, 4000)
	testing.expectf(t, f.at >= 0 && f.at < 1000, "the other client was answered after %d of the pipeline's 4000 replies", f.at)
}

@(private = "file")
Abuser :: struct {
	path:        string,
	too_long:    bool, // an over-long line got the connection closed
	over_cap:    bool, // the connection past the cap was closed
	capped_live: bool, // a connection within the cap still worked meanwhile
}

// Whether the peer closed `fd` (EOF or reset) within 5 s.
@(private = "file")
peer_closed :: proc(fd: posix.FD) -> bool {
	timeout := posix.timeval{tv_sec = 5}
	posix.setsockopt(fd, posix.SOL_SOCKET, .RCVTIMEO, &timeout, size_of(timeout))
	for {
		buf: [4096]u8
		n := posix.recv(fd, raw_data(buf[:]), len(buf), {})
		if n > 0 do continue
		return n == 0 || posix.errno() != .EAGAIN
	}
}

@(private = "file")
run_abuser :: proc(a: ^Abuser) {
	defer send_quit(a.path)
	if fd := connect_socket(a.path); fd >= 0 {
		chunk := strings.repeat("a", 64 * 1024, context.temp_allocator)
		for _ in 0 ..= sk.MAX_LINE / len(chunk) {
			if posix.send(fd, raw_data(chunk), c.size_t(len(chunk)), {.NOSIGNAL}) <= 0 do break
		}
		a.too_long = peer_closed(fd)
		posix.close(fd)
	}
	fds: [sk.MAX_CLIENTS]posix.FD
	opened := 0
	defer for i in 0 ..< opened do posix.close(fds[i]) // before the quit: the slots are free again
	for i in 0 ..< sk.MAX_CLIENTS {
		fds[i] = connect_socket(a.path)
		if fds[i] < 0 do return
		opened += 1
	}
	if extra := connect_socket(a.path); extra >= 0 {
		a.over_cap = peer_closed(extra)
		posix.close(extra)
	}
	req := "expect #count 0\n"
	posix.send(fds[0], raw_data(req), c.size_t(len(req)), {.NOSIGNAL})
	buf: [4096]u8
	n := posix.recv(fds[0], raw_data(buf[:]), len(buf), {})
	a.capped_live = n > 0 && strings.has_prefix(string(buf[:n]), `{"ok":true`)
}

@(test)
control_limits_line_length_and_clients :: proc(t: ^testing.T) {
	dir := socket_test_dir("ctl5b")
	defer os.remove_all(dir)
	path := fmt.tprintf("%s/app.sock", dir)
	ui := counter_ui({control = path})
	defer sk.destroy(ui)
	a := Abuser{path = path}
	th := thread.create_and_start_with_poly_data(&a, run_abuser)
	counter_loop(ui)
	thread.join(th)
	thread.destroy(th)
	testing.expect(t, a.too_long, "a line over MAX_LINE must drop the client")
	testing.expect(t, a.over_cap, "a connection past MAX_CLIENTS must be closed")
	testing.expect(t, a.capped_live, "clients within the cap keep working")
}

@(test)
json_replies_replace_malformed_utf8 :: proc(t: ^testing.T) {
	dir := fmt.tprintf("/tmp/skald-utf8-%d", posix.getpid())
	defer os.remove_all(dir)
	ui := sk.create({size = {200, 100}, quiet = true, ignore_args = true, no_window = true, out_dir = dir, commands = "screenshot s\n"})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.text("bad \xff\xc3( ok \u00e9 \xf0\x9f\x98\x80 \xed\xa0\x80", id = "label")}))
	for sk.wait(ui) {}
	testing.expect_value(t, sk.run_failure(ui), "")
	data, err := os.read_entire_file(fmt.tprintf("%s/s.json", dir), context.temp_allocator)
	testing.expect_value(t, err, nil)
	testing.expect(t, utf8.valid_string(string(data)))
	_, perr := json.parse(data, allocator = context.temp_allocator)
	testing.expect_value(t, perr, json.Error.None)
	// Each malformed byte is one U+FFFD; valid sequences pass through.
	testing.expect(t, strings.contains(string(data), "bad \ufffd\ufffd( ok \u00e9 \U0001F600 \ufffd\ufffd\ufffd"), string(data))
}

// Temp memory the calling thread holds (0 where the temp allocator is not the default one).
@(private = "file")
temp_used :: proc() -> uint {
	if context.temp_allocator.procedure != runtime.default_temp_allocator_proc do return 0
	return (^runtime.Default_Temp_Allocator)(context.temp_allocator.data).arena.total_used
}

// An app that serves commands and never has an event for its handler never
// reaches the caller's `free_all`: `wait` (and a commands file, one command
// at a time) must give the temp memory back by themselves.
@(test)
serving_commands_does_not_pile_up_temp_memory :: proc(t: ^testing.T) {
	if context.temp_allocator.procedure != runtime.default_temp_allocator_proc {
		log.warn("the temp allocator is not the default one; this test did NOT run")
		return
	}
	LIMIT :: 256 * 1024
	free_all(context.temp_allocator)

	// A commands file: 300 `dump`s, replies printed (quiet: discarded) one by one.
	file := counter_ui({commands = strings.repeat("dump\n", 300, context.temp_allocator)})
	free_all(context.temp_allocator)
	before := temp_used()
	for sk.wait(file) do _ = sk.poll(file)
	grew := temp_used() - before
	testing.expectf(t, grew < LIMIT, "a commands file left %d bytes of temp memory", grew)
	sk.destroy(file)

	// A control client asking for 300 `dump`s, one after the other.
	path := fmt.tprintf("/tmp/skald-temp-%d.sock", posix.getpid())
	ui := counter_ui({control = path})
	defer sk.destroy(ui)
	requests := make([]string, 301, context.temp_allocator)
	for i in 0 ..< 300 do requests[i] = "dump"
	requests[300] = "quit"
	client := Socket_Client{path = path, requests = requests, replies = make([dynamic]string, runtime.heap_allocator())}
	defer {
		for r in client.replies do delete(r, runtime.heap_allocator())
		delete(client.replies)
	}
	th := thread.create_and_start_with_poly_data(&client, run_client)
	before = temp_used() // (the client's requests and path live in temp memory: no free_all now)
	for sk.wait(ui) do _ = sk.poll(ui)
	grew = temp_used() - before
	thread.join(th)
	thread.destroy(th)
	testing.expect_value(t, len(client.replies), 301)
	testing.expectf(t, grew < LIMIT, "serving a control client left %d bytes of temp memory", grew)
}

// After `quit` nothing more runs: not the file's later lines, not the
// commands a client had already sent behind it.
@(test)
commands_after_quit_do_not_run :: proc(t: ^testing.T) {
	ui := counter_ui({commands_name = "quit.txt", commands = "click #inc\nquit\nexpect #missing\nclick #inc\n"})
	defer sk.destroy(ui)
	testing.expect_value(t, counter_loop(ui), 1)
	testing.expect_value(t, sk.run_failure(ui), "")

	path := fmt.tprintf("/tmp/skald-quit-%d.sock", posix.getpid())
	served := counter_ui({control = path})
	defer sk.destroy(served)
	p := Pipeline{path = path, lines = "quit\nclick #inc\n"}
	th := thread.create_and_start_with_poly_data(&p, run_pipeline)
	testing.expect_value(t, counter_loop(served), 0)
	thread.join(th)
	thread.destroy(th)
}

@(private = "file")
Pipeline :: struct {
	path:  string,
	lines: string, // sent at once; the reply is not waited for
}

@(private = "file")
run_pipeline :: proc(p: ^Pipeline) {
	fd := connect_socket(p.path)
	if fd < 0 do return
	defer posix.close(fd)
	timeout := posix.timeval{tv_sec = 5}
	posix.setsockopt(fd, posix.SOL_SOCKET, .RCVTIMEO, &timeout, size_of(timeout))
	posix.send(fd, raw_data(p.lines), c.size_t(len(p.lines)), {.NOSIGNAL})
	buf: [4096]u8
	for posix.recv(fd, raw_data(buf[:]), len(buf), {}) > 0 {}
}

// The events `update` raised are not handed out once the app asked to quit.
@(test)
wait_hands_out_no_events_after_request_quit :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.button("Go", Msg.Inc, id = "go")}))
	testing.expect_value(t, sk.click(ui, sk.find(ui, "go")), sk.Click_Result.Clicked)
	sk.request_quit(ui)
	testing.expect(t, !sk.wait(ui))
	testing.expect_value(t, len(ui.batch), 0) // nothing was handed out
}

// `choose` for an option whose item is gone says so (it used to name node 0,
// which has no key: endless recursion).
@(test)
choose_names_an_item_that_is_gone :: proc(t: ^testing.T) {
	ui := sk.create({size = {300, 300}, quiet = true, ignore_args = true, no_window = true, commands_name = "gone.txt", commands = "choose #size Large\n"})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.radio_group({"Small", "Large"}, id = "size")}))
	sk.remove(ui, sk.children(ui, sk.find(ui, "size"))[1])
	for sk.wait(ui) do _ = sk.poll(ui)
	testing.expect_value(t, sk.run_failure(ui), `gone.txt:1: choose #size Large: #size has no item for "Large"`)
}

// `hover` goes where `click` goes: a hidden node is not hovered, and `tree`
// prints a node once however many of its ancestors match too.
@(test)
hover_skips_hidden_nodes_and_tree_prints_nested_matches_once :: proc(t: ^testing.T) {
	path := fmt.tprintf("/tmp/skald-nested-%d.sock", posix.getpid())
	ui := sk.create({size = {200, 100}, quiet = true, ignore_args = true, no_window = true, control = path})
	defer sk.destroy(ui)
	sk.add_stylesheet(ui, "x.css", `.gone { display: none }`)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.col(id = "outer", class = "n", children = {sk.col(id = "inner", class = "n", children = {sk.text("deep", id = "leaf")})}),
		sk.button("x", Msg.Inc, id = "hid", class = "gone"),
	}))
	client := Socket_Client {
		path = path,
		requests = {`"tree" .n`, `tree .n`, `hover #hid`, `hover #leaf`, `quit`},
		replies = make([dynamic]string, runtime.heap_allocator()),
	}
	defer {
		for r in client.replies do delete(r, runtime.heap_allocator())
		delete(client.replies)
	}
	th := thread.create_and_start_with_poly_data(&client, run_client)
	for sk.wait(ui) do _ = sk.poll(ui)
	thread.join(th)
	thread.destroy(th)
	r := client.replies[:]
	testing.expect_value(t, len(r), 5)
	if len(r) != 5 do return
	for tree in r[:2] {
		testing.expectf(t, strings.count(tree, "col #outer") == 1 && strings.count(tree, "col #inner") == 1 && strings.count(tree, "text #leaf") == 1, "got %s", tree)
	}
	testing.expectf(t, strings.contains(r[2], `"result":"hidden"`), "got %s", r[2])
	testing.expectf(t, strings.contains(r[3], `"result":"moved"`), "got %s", r[3])
}

// `up X Y` moves the pointer there before it releases, as documented: a
// drag's last position comes from that move (a recorded drag is `down` and
// `up` only).
@(private = "file")
slider_ui :: proc(commands: string, name: string) -> ^sk.UI {
	ui := sk.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands_name = name, commands = commands})
	sk.add_stylesheet(ui, "slider.css", `#root { align-items: flex-start; padding: 20px } #vol { width: 200px; height: 30px }`)
	sk.mount(ui, sk.col(id = "root", children = {sk.slider(0, id = "vol")}))
	return ui
}

@(test)
up_command_moves_the_pointer_first :: proc(t: ^testing.T) {
	ui := slider_ui("down 30 30\nup 170 30\n", "drag.txt")
	defer sk.destroy(ui)
	for sk.wait(ui) do _ = sk.poll(ui)
	testing.expect_value(t, sk.run_failure(ui), "")
	v := sk.slider_value(ui, sk.find(ui, "vol"))
	testing.expectf(t, v > 60 && v < 90, "the slider is at %v, not where the drag ended", v)
}

@(test)
screenshot_names_with_a_colon_stay_in_the_out_dir :: proc(t: ^testing.T) {
	dir := fmt.tprintf("/tmp/skald-colon-%d", posix.getpid())
	defer os.remove_all(dir)
	ui := counter_ui({size = {200, 100}, out_dir = dir, commands = "screenshot ab:c\n"})
	defer sk.destroy(ui)
	counter_loop(ui)
	testing.expect_value(t, sk.run_failure(ui), "")
	testing.expect(t, os.exists(fmt.tprintf("%s/ab:c.png", dir)))
}

// Every string of a snapshot belongs to the allocator it was taken with:
// freeing them all is a valid thing to do (a static "window" or action name
// was a bad free).
@(test)
snapshot_strings_are_the_callers_to_free :: proc(t: ^testing.T) {
	ui := counter_ui({})
	defer sk.destroy(ui)
	snap := sk.take_snapshot(ui)
	for n in snap {
		delete(n.key)
		for c in n.classes do delete(c)
		delete(n.classes)
		delete(n.text)
		delete(n.placeholder)
		delete(n.tooltip)
		delete(n.action)
		delete(n.info)
		delete(n.caret)
	}
	delete(snap)
}

// `explain` looks at the cascade; it does not run one.
@(test)
explain_leaves_the_cascade_counters_alone :: proc(t: ^testing.T) {
	ui := new_ui(`#b { color: red }`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.text("x", id = "b")}))
	sk.update(ui)
	cascades := ui.cascades
	text := sk.explain(ui, sk.find(ui, "b"), context.temp_allocator)
	testing.expect(t, strings.contains(text, "color"))
	testing.expect_value(t, ui.cascades, cascades)
}

// A window size that is not positive and finite is no size (a minimized window
// reports 0x0): the layout keeps the last one.
@(test)
window_size_ignores_sizes_a_window_cannot_have :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	for bad in ([][2]f32{{0, 0}, {-5, 100}, {100, 0}, {math.nan_f32(), 100}, {100, math.inf_f32(1)}}) {
		sk.set_window_size(ui, bad)
		testing.expect_value(t, sk.window_size(ui), [2]f32{400, 300})
	}
	sk.set_window_size(ui, {320, 240})
	testing.expect_value(t, sk.window_size(ui), [2]f32{320, 240})
}

@(private = "file")
Staller :: struct {
	path:   string,
	closed: bool, // the app dropped the client that took no replies
}

// Asks for far more replies than the socket holds, then reads nothing.
@(private = "file")
run_staller :: proc(s: ^Staller) {
	defer send_quit(s.path)
	fd := connect_socket(s.path)
	if fd < 0 do return
	defer posix.close(fd)
	req := strings.repeat("tree\n", 3000, context.temp_allocator)
	posix.send(fd, raw_data(req), c.size_t(len(req)), {.NOSIGNAL})
	time.sleep(700 * time.Millisecond) // many times the app's stall limit below
	s.closed = peer_closed(fd)
}

// A client that takes no replies is dropped on time even when the app is
// otherwise idle (it used to hold its slot until some other socket event).
@(test)
idle_app_drops_a_client_that_reads_nothing :: proc(t: ^testing.T) {
	dir := socket_test_dir("stall")
	defer os.remove_all(dir)
	ui := counter_ui({control = fmt.tprintf("%s/app.sock", dir)})
	defer sk.destroy(ui)
	ui.control.stall_ms = 100
	s := Staller{path = ui.control.path}
	th := thread.create_and_start_with_poly_data(&s, run_staller)
	counter_loop(ui)
	thread.join(th)
	thread.destroy(th)
	testing.expect(t, s.closed, "the app kept a client that never read its replies")
}

// `key a enter b`: the app handles the Submit of "a" before "b" is typed,
// as it does with the three keys sent one by one; the command replies once,
// after the last key's events were handled.
@(test)
key_command_lets_the_app_handle_each_keys_events :: proc(t: ^testing.T) {
	for split in ([]bool{false, true}) {
		commands := "focus #entry\nkey a\nkey enter\nkey b\nexpect #entry b\nexpect #items a\n" if split else "focus #entry\nkey a enter b\nexpect #entry b\nexpect #items a\nkey c enter d enter\nexpect #items abcd\nexpect #entry \"\"\n"
		ui := sk.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, commands_name = "submit.txt", commands = commands})
		defer sk.destroy(ui)
		sk.mount(ui, sk.col(children = {sk.input(id = "entry"), sk.text("", id = "items")}))
		entry, items := sk.find(ui, "entry"), sk.find(ui, "items")
		for sk.wait(ui) {
			for ev in sk.poll(ui) {
				if ev.kind != .Submit do continue
				// As the todo example does: read the live value, then clear it.
				sk.set_text(ui, items, strings.concatenate({sk.get_text(ui, items), sk.get_text(ui, entry)}, context.temp_allocator))
				sk.set_text(ui, entry, "")
			}
		}
		testing.expectf(t, sk.run_failure(ui) == "", "split %v: %s", split, sk.run_failure(ui))
	}
}

// Pipelined commands whose replies wait for the app (clicks) still run at
// most 16 between two turns of the window and the sockets: each such reply
// ends a call of the command loop, which must not start the count over.
@(private = "file")
run_click_flood :: proc(f: ^Flood) {
	COMMANDS :: 40
	defer send_quit(f.path)
	fd := connect_socket(f.path)
	if fd < 0 do return
	defer posix.close(fd)
	timeout := posix.timeval{tv_sec = 10}
	posix.setsockopt(fd, posix.SOL_SOCKET, .RCVTIMEO, &timeout, size_of(timeout))
	req := strings.repeat("click #inc\nmove 1 1\n", COMMANDS / 2, context.temp_allocator)
	if posix.send(fd, raw_data(req), c.size_t(len(req)), {.NOSIGNAL}) != c.ssize_t(len(req)) do return
	posix.shutdown(fd, .WR)
	got := make([dynamic]u8, context.temp_allocator)
	for {
		buf: [64 * 1024]u8
		n := posix.recv(fd, raw_data(buf[:]), len(buf), {})
		if n <= 0 do break
		append(&got, ..buf[:n])
	}
	for line in strings.split_lines(string(got[:]), context.temp_allocator) {
		if line == "" do continue
		f.replies += 1
		if strings.has_prefix(line, `{"ok":true`) do f.valid += 1
	}
}

@(test)
control_deferred_commands_keep_the_turn_budget :: proc(t: ^testing.T) {
	dir := socket_test_dir("ctl5d")
	defer os.remove_all(dir)
	path := fmt.tprintf("%s/app.sock", dir)
	ui := counter_ui({control = path})
	defer sk.destroy(ui)
	f := Flood{path = path}
	th := thread.create_and_start_with_poly_data(&f, run_click_flood)
	count := sk.find(ui, "count")
	n, most := 0, 0
	for sk.wait(ui) {
		most = max(most, ui.control.ran)
		for ev in sk.poll(ui) {
			msg := sk.action(ev, Msg) or_continue
			if msg == .Inc do n += 1
			sk.set_text(ui, count, fmt.tprint(n))
		}
	}
	thread.join(th)
	thread.destroy(th)
	testing.expect_value(t, f.valid, 40)
	testing.expect_value(t, n, 20)
	testing.expectf(t, most <= 16, "%d commands ran in one turn", most)
}

// `size` past MAX_WINDOW_SIDE is an error the reply says; set_window_size
// takes that much at most, and a screenshot of the largest still works.
@(test)
size_is_bounded :: proc(t: ^testing.T) {
	ui := sk.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, commands_name = "size.txt", commands = "size 100000 100000\n"})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col())
	for sk.wait(ui) do clear(&ui.batch)
	testing.expect_value(t, sk.run_failure(ui), "size.txt:1: size 100000 100000: at most 16384 px a side")
	sk.set_window_size(ui, {1e9, 3})
	testing.expect_value(t, sk.window_size(ui), [2]f32{sk.MAX_WINDOW_SIDE, 3})
	data, ok := sk.screenshot_png(ui, {}, context.temp_allocator)
	testing.expect(t, ok && len(data) > 0)
}

@(private = "file")
Pointer_Msg :: enum {Go}

// The input commands for buttons, modifiers, double clicks, drags, drops and
// the clipboard reach the app as a person's input would; editing commands
// refuse a read-only field and `expect` sees a password field's mask.
@(test)
commands_drive_pointer_buttons_drops_and_the_clipboard :: proc(t: ^testing.T) {
	tmp, _ := os.temp_directory(context.temp_allocator)
	dir := fmt.tprintf("%s/skald-cmd-drop-%d", tmp, posix.getpid())
	_ = os.make_directory(dir)
	defer os.remove_all(dir)
	file := fmt.tprintf("%s/notes.txt", dir)
	_ = os.write_entire_file(file, transmute([]byte)string("12345"))
	commands := fmt.tprintf(`click --button right #go
click --mods ctrl+shift #go
click --clicks 2 #go
click --button middle #go
drop #go %q
drag #vol --by 300 0
clipboard set "pasted"
focus #name
key primary+v
expect #name "pasted"
drop #name --text " world"
expect #name "pasted world"
drop #go --text hi
fill #pw secret
expect #pw "••••••"
fill #ro x
`, file)
	ui := sk.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands_name = "ptr.txt", commands = commands})
	defer sk.destroy(ui)
	sk.add_stylesheet(ui, "p.css", `#vol { width: 200px; height: 30px; flex-shrink: 0 }`)
	sk.mount(ui, sk.col(children = {
		sk.button("Go", Pointer_Msg.Go, id = "go"),
		sk.slider(0, id = "vol"),
		sk.input(id = "name"),
		sk.input(id = "pw", password = true),
		sk.input("fixed", id = "ro", read_only = true),
	}))
	menus, actions, doubles, aux, drops := 0, 0, 0, 0, 0
	mods: sk.Mods
	dropped: string
	for sk.wait(ui) {
		for ev in sk.poll(ui) {
			#partial switch ev.kind {
			case .Context_Menu: menus += 1
			case .Action:
				actions += 1
				if actions == 1 do mods = ev.mods
			case .Double_Click: doubles += 1
			case .Aux_Click:    if ev.button == .Middle do aux += 1
			case .Drop:
				drops += 1
				if len(ev.files) == 0 do testing.expect_value(t, ev.text, "hi")
				if len(ev.files) == 1 {
					data, _ := sk.read_dropped(ev.files[0], context.temp_allocator)
					dropped = strings.clone(string(data), context.temp_allocator)
				}
			}
		}
	}
	testing.expect_value(t, sk.run_failure(ui), "ptr.txt:16: fill #ro x: #ro is read-only")
	testing.expect_value(t, menus, 1)
	testing.expect_value(t, actions, 3) // the modifier click, the double click's two
	testing.expect_value(t, mods, sk.Mods{.Ctrl, .Shift})
	testing.expect_value(t, doubles, 1)
	testing.expect_value(t, aux, 1)
	testing.expect_value(t, drops, 2) // the file, the text on a button
	testing.expect_value(t, dropped, "12345")
	testing.expect_value(t, sk.slider_value(ui, sk.find(ui, "vol")), 100)
	testing.expect_value(t, sk.get_text(ui, sk.find(ui, "pw")), "secret")
}

// Sends `requests` over the control socket to an app built by `build` and
// returns the replies (temp allocated); the app quits after the last.
@(private = "file")
ask :: proc(name: string, build: proc(ui: ^sk.UI), requests: []string) -> []string {
	path := fmt.tprintf("/tmp/skald-test-%d-%s.sock", posix.getpid(), name)
	ui := sk.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, control = path})
	defer sk.destroy(ui)
	build(ui)
	all := make([dynamic]string, context.temp_allocator)
	append(&all, ..requests)
	append(&all, "quit")
	client := Socket_Client{path = path, requests = all[:], replies = make([dynamic]string, runtime.heap_allocator())}
	defer {
		for r in client.replies do delete(r, runtime.heap_allocator())
		delete(client.replies)
	}
	th := thread.create_and_start_with_poly_data(&client, run_client)
	for sk.wait(ui) do _ = sk.poll(ui)
	thread.join(th)
	thread.destroy(th)
	out := make([]string, len(client.replies), context.temp_allocator)
	for r, k in client.replies do out[k] = strings.clone(r, context.temp_allocator)
	return out
}

@(private = "file")
agent_ui :: proc(ui: ^sk.UI) {
	sk.add_stylesheet(ui, "app.css", `#root { flex: 1; align-items: flex-start; gap: 6px; padding: 8px } #tiny { width: 10px; height: 10px; padding: 0; flex-shrink: 0 } #in { width: 160px }`)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.button("", Msg.Inc, id = "tiny"),
		sk.button("Off", Msg.Dec, id = "off", disabled = true),
		sk.text("one", class = "item"),
		sk.text("two", class = "item"),
		sk.text("three", class = "item"),
		sk.input("héllo wörld", id = "in"),
		sk.text("some text here", id = "para"),
	}))
}

// `check` fails with the text for humans and lists the problems as data:
// the rule, the node and its selector, the message and the box.
@(test)
check_failure_carries_structured_issues :: proc(t: ^testing.T) {
	r := ask("issues", agent_ui, {"check #tiny", "check #off"})
	testing.expect_value(t, len(r), 3)
	if len(r) != 3 do return
	value, err := json.parse_string(r[0], allocator = context.temp_allocator)
	testing.expect_value(t, err, json.Error.None)
	obj, _ := value.(json.Object)
	testing.expect_value(t, obj["ok"].(json.Boolean) or_else true, false)
	testing.expect(t, strings.contains(obj["error"].(json.String) or_else "", "1 usability problem:\n  small-target: #tiny is 10x10"), r[0])
	issues, _ := obj["issues"].(json.Array)
	testing.expect_value(t, len(issues), 1)
	if len(issues) != 1 do return
	issue, _ := issues[0].(json.Object)
	testing.expect_value(t, issue["rule"].(json.String) or_else "", "small-target")
	testing.expect_value(t, issue["selector"].(json.String) or_else "", "#tiny")
	testing.expect(t, strings.has_prefix(issue["node"].(json.String) or_else "", "button #tiny"), r[0])
	testing.expect_value(t, issue["message"].(json.String) or_else "", "#tiny is 10x10, smaller than 24x24")
	rect, _ := issue["rect"].(json.Array)
	testing.expect_value(t, len(rect), 4)
	if len(rect) == 4 do testing.expect_value(t, rect[2].(json.Float) or_else 0, 10)
	// A disabled control is exempt: no problems, an empty list.
	testing.expect(t, strings.contains(r[1], `"issues":[]`), r[1])
}

// `expect` takes --not, --count and --state, and says what was found.
@(test)
expect_flags_assert_counts_states_and_negations :: proc(t: ^testing.T) {
	requests := []string {
		"expect --count 3 .item",          // 0 ok
		"expect --count 2 .item",          // 1
		"expect --not --count 2 .item",    // 2 ok
		"expect --not --count 3 .item",    // 3
		"expect --count 0 #missing",       // 4 ok
		"expect --not #missing",           // 5 ok
		"expect --not #off",               // 6
		"expect --state disabled #off",    // 7 ok
		"expect --state focused #off",     // 8
		"expect --not --state focused #off", // 9 ok
		"expect --not --state disabled #off", // 10
		"focus #in",                       // 11
		"expect --state focused #in",      // 12 ok
		"expect --state focus #in \"héllo wörld\"", // 13 ok
		"expect --state focus #in nope",   // 14
		"expect --not #in nope",           // 15 ok
		"expect --not #in \"héllo wörld\"", // 16
		"expect --state bogus #in",        // 17
		"expect --count 1 #in x",          // 18
		"expect --count",                  // 19
		"expect --state hover #tiny",      // 20
		"expect #missing",                 // 21
	}
	r := ask("expect", agent_ui, requests)
	testing.expect_value(t, len(r), len(requests) + 1)
	if len(r) != len(requests) + 1 do return
	ok :: proc(t: ^testing.T, reply: string, request: string) {
		testing.expectf(t, strings.has_prefix(reply, `{"ok":true`), "%s: %s", request, reply)
	}
	failed_with :: proc(t: ^testing.T, reply: string, request: string, error: string) {
		testing.expect_value(t, reply, fmt.tprintf(`{{"ok":false,"error":%q}}`, error))
	}
	for k in ([]int{0, 2, 4, 5, 7, 9, 11, 12, 13, 15}) do ok(t, r[k], requests[k])
	failed_with(t, r[1], requests[1], "'.item' matches 3 nodes, expected 2")
	failed_with(t, r[3], requests[3], "'.item' matches 3 nodes, expected anything else")
	failed_with(t, r[6], requests[6], "#off matches '#off', expected no match")
	failed_with(t, r[8], requests[8], "#off is not focus (states: disabled)")
	failed_with(t, r[10], requests[10], "expected not: #off is disabled")
	failed_with(t, r[14], requests[14], `#in shows "héllo wörld", expected "nope"`)
	failed_with(t, r[16], requests[16], `expected not: #in shows "héllo wörld"`)
	testing.expect(t, strings.contains(r[17], "unknown state 'bogus'"), r[17])
	testing.expect(t, strings.contains(r[18], "--count takes the selector alone"), r[18])
	testing.expect(t, strings.contains(r[19], "--count takes a number"), r[19])
	failed_with(t, r[20], requests[20], "#tiny is not hover (states: none)")
	failed_with(t, r[21], requests[21], "no node matches '#missing'")
}

// `select` takes characters (not bytes) of an input or of selectable text;
// `selection` reads what is selected back; copying takes the selected text.
@(test)
select_and_selection_work_in_characters :: proc(t: ^testing.T) {
	requests := []string {
		"selection",                // 0: nothing yet
		"select #in 1 3",           // 1: "él"
		"selection",                // 2
		"key primary+c",            // 3
		"clipboard",                // 4
		"select #in",               // 5: a bare SEL selects all
		"selection",                // 6
		"select #para 5 9",         // 7
		"selection",                // 8
		"select #in 3 99",          // 9: out of range
		"select #tiny",             // 10: no text
		"select #in 4 2",           // 11: backwards
		"selection",                // 12
	}
	r := ask("select", agent_ui, requests)
	testing.expect_value(t, len(r), len(requests) + 1)
	if len(r) != len(requests) + 1 do return
	testing.expect(t, strings.contains(r[0], `"selection":null`), r[0])
	testing.expect(t, strings.contains(r[1], `"result":"selected"`), r[1])
	testing.expect(t, strings.contains(r[2], `"selection":{"node":"#in","from":1,"to":3,"text":"él"}`), r[2])
	testing.expect(t, strings.contains(r[4], `"clipboard":"él"`), r[4])
	testing.expect(t, strings.contains(r[6], `"from":0,"to":11,"text":"héllo wörld"`), r[6])
	testing.expect(t, strings.contains(r[8], `"selection":{"node":"#para","from":5,"to":9,"text":"text"}`), r[8])
	testing.expect(t, strings.contains(r[9], "#in has 11 characters: FROM and TO go from 0 to 11"), r[9])
	testing.expect(t, strings.contains(r[10], "no selectable text"), r[10])
	testing.expect(t, strings.contains(r[12], `"selection":{"node":"#in","from":4,"to":2,"text":"ll"}`), r[12])
}

// `explain --json` gives the same facts as the text, as data.
@(test)
explain_json_lists_rules_declarations_and_box :: proc(t: ^testing.T) {
	r := ask("explainjson", agent_ui, {"explain --json #in", "explain --json #missing"})
	testing.expect_value(t, len(r), 3)
	if len(r) != 3 do return
	value, err := json.parse_string(r[0], allocator = context.temp_allocator)
	testing.expect_value(t, err, json.Error.None)
	obj, _ := value.(json.Object)
	ex, _ := obj["explain"].(json.Object)
	testing.expect(t, strings.has_prefix(ex["node"].(json.String) or_else "", "input #in"), r[0])
	has_rule := false
	for rule in ex["rules"].(json.Array) or_else nil {
		o, _ := rule.(json.Object)
		if (o["selector"].(json.String) or_else "") == "#in" && (o["sheet"].(json.String) or_else "") == "app.css" do has_rule = true
	}
	testing.expect(t, has_rule, r[0])
	width := false
	for d in ex["declarations"].(json.Array) or_else nil {
		o, _ := d.(json.Object)
		if (o["name"].(json.String) or_else "") == "width" && (o["value"].(json.String) or_else "") == "160px" && !(o["important"].(json.Boolean) or_else true) do width = true
	}
	testing.expect(t, width, r[0])
	box, _ := ex["box"].(json.Object)
	content, _ := box["content"].(json.Array)
	testing.expect_value(t, len(content), 2)
	computed, _ := ex["computed"].(json.Object)
	testing.expect(t, "color" in computed && "font_size" in computed, r[0])
	testing.expect_value(t, r[1], `{"ok":false,"error":"no node matches '#missing'"}`)
}

// The editing commands drive an editable paragraph as a field: `type`
// takes the style at the caret, `key` moves, selects, copies and pastes
// across spans, `fill` replaces its text, `expect` reads its spans' text,
// and `tree` shows it with its caret or selection.
@(test)
commands_edit_an_editable_paragraph :: proc(t: ^testing.T) {
	commands := `focus #ed
key end
type "er"
expect #ed "plain bolder"
key shift+left shift+left shift+left
key primary+c
key home
key primary+v
expect #ed "derplain bolder"
expect #ed/span[0] "der"
key primary+z
expect #ed "plain bolder"
select #ed 1 3
type X
expect #ed "pXin bolder"
fill #ed "all new"
expect #ed "all new"
key shift+home
tree
`
	ui := sk.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands_name = "ed.txt", commands = commands})
	defer sk.destroy(ui)
	sk.add_stylesheet(ui, "e.css", `.b { font-weight: 700 }`)
	sk.mount(ui, sk.col(children = {sk.para(id = "ed", editable = true, children = {sk.span("plain "), sk.span("bold", class = "b")})}))
	for sk.wait(ui) do sk.poll(ui)
	testing.expect_value(t, sk.run_failure(ui), "")
	p := sk.find(ui, "ed")
	spans := sk.rich_spans(ui, p)
	testing.expect(t, len(spans) == 1 && spans[0].text == "all new" && spans[0].class == "", "fill makes it plain")
	tree := sk.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, `text #ed "all new" focus selection=0-7`), "the tree shows its text and selection:\n%s", tree)
}

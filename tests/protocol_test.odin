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

// Connects to the app's socket and sends each line, collecting replies.
@(private = "file")
run_client :: proc(s: ^Socket_Client) {
	fd: posix.FD = -1
	for _ in 0 ..< 200 {
		addr: posix.sockaddr_un
		addr.sun_family = .UNIX
		for i in 0 ..< len(s.path) do addr.sun_path[i] = c.char(s.path[i])
		when ODIN_OS != .Linux do addr.sun_len = u8(size_of(addr))
		fd = posix.socket(.UNIX, .STREAM)
		if posix.connect(fd, (^posix.sockaddr)(&addr), posix.socklen_t(size_of(addr))) == .OK do break
		posix.close(fd)
		fd = -1
		time.sleep(5 * time.Millisecond)
	}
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
	ui := sk.create(config)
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
listening_app_answers_commands :: proc(t: ^testing.T) {
	path := fmt.tprintf("/tmp/skald-test-%d.sock", posix.getpid())
	ui := counter_ui({title = "T", size = {200, 100}, listen = path, quiet = true, ignore_args = true})
	defer sk.destroy(ui)

	client := Socket_Client {
		path = path,
		requests = {
			`outline`,
			`click #inc`,
			`click #dec`,
			`click #missing`,
			`click "col > button:last-child"`,
			`explain #count`,
			`outline col > button`,
			`frobnicate`,
			`stop`,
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
	testing.expect_value(t, len(r), 9)
	if len(r) != 9 do return
	testing.expect(t, strings.has_prefix(r[0], `{"status":"ok","frame":`))
	testing.expect(t, strings.contains(r[0], `button #inc \"+\" action=Inc`))
	testing.expect(t, strings.contains(r[1], `"outcome":"clicked"`))
	testing.expect(t, strings.contains(r[1], `#count text \"0\" → \"1\"`))
	testing.expect(t, strings.contains(r[2], `"outcome":"disabled"`))
	testing.expect(t, !strings.contains(r[2], `#count text`))
	testing.expect_value(t, r[3], `{"status":"error","message":"no node matches '#missing'"}`)
	testing.expect(t, strings.contains(r[4], `"outcome":"disabled"`)) // the last button is #dec
	testing.expect(t, strings.contains(r[5], `"text":"text #count \"1\"`))
	testing.expect(t, strings.contains(r[6], `button #inc`) && strings.contains(r[6], `button #dec`) && !strings.contains(r[6], `#count`))
	testing.expect_value(t, r[7], `{"status":"error","message":"unknown command 'frobnicate' (send 'help' for the list)"}`)
	testing.expect_value(t, r[8], `{"status":"ok"}`)
	testing.expect_value(t, n, 1)
}

@(test)
playbook_runs_commands_and_writes_snaps :: proc(t: ^testing.T) {
	dir := fmt.tprintf("/tmp/skald-snaps-%d", posix.getpid())
	defer os.remove_all(dir)
	ui := counter_ui({size = {200, 100}, quiet = true, ignore_args = true, out_dir = dir, playbook = `
# comment lines and blank lines are skipped
assert #count 0
click #inc
click #inc
assert #count 2
snap after-two
snap buttons/inc #inc
`})
	defer sk.destroy(ui)
	n := counter_loop(ui)

	testing.expect_value(t, sk.playbook_failure(ui), "")
	testing.expect_value(t, n, 2)
	testing.expect(t, os.exists(fmt.tprintf("%s/after-two.png", dir)))
	layout, err := os.read_entire_file(fmt.tprintf("%s/after-two.layout.json", dir), context.temp_allocator)
	testing.expect(t, err == nil)
	testing.expect(t, strings.contains(string(layout), `{"key":"#count","kind":"text","depth":2,`))
	testing.expect(t, strings.contains(string(layout), `"text":"2"`))
	testing.expect(t, os.exists(fmt.tprintf("%s/buttons/inc.png", dir)))
}

@(test)
playbook_stops_at_the_first_failure :: proc(t: ^testing.T) {
	ui := counter_ui({quiet = true, ignore_args = true, playbook_name = "check.play", playbook = "click #inc\nassert #count 5\nclick #inc\n"})
	defer sk.destroy(ui)
	n := counter_loop(ui)
	testing.expect_value(t, n, 1)
	testing.expect_value(t, sk.playbook_failure(ui), `check.play:2: assert #count 5: #count shows "1", expected "5"`)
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

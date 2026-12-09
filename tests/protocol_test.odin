package skald_tests

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"
import sk "../skald"

@(private = "file")
Script :: struct {
	path:     string,
	requests: []string,
	replies:  [dynamic]string,
}

// Connects to the app's socket and sends each request, collecting replies.
@(private = "file")
run_script :: proc(s: ^Script) {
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

@(test)
protocol_drives_an_app_end_to_end :: proc(t: ^testing.T) {
	path := fmt.tprintf("/tmp/skald-test-%d.sock", posix.getpid())
	ui := sk.create({title = "T", size = {200, 100}, socket_path = path, quiet = true})
	defer sk.destroy(ui)
	sk.add_stylesheet(ui, "app.css", `#root { flex: 1; align-items: center }`)
	sk.mount(ui, sk.col(id = "root", children = {sk.text("0", id = "count"), sk.button("+", Msg.Inc, id = "inc"), sk.button("-", Msg.Dec, id = "dec", disabled = true)}))
	count := sk.find(ui, "count")

	script := Script {
		path = path,
		requests = {
			`{"id":1,"m":"snapshot"}`,
			`{"id":2,"m":"click","target":"#inc"}`,
			`{"id":3,"m":"click","target":"#dec"}`,
			`{"id":4,"m":"click","target":"#missing"}`,
			`{"id":5,"m":"stylesheet","name":"agent","css":"#count { colr: red }"}`,
			`{"id":6,"m":"explain","target":"count"}`,
			`not json`,
			`{"id":7,"m":"quit"}`,
		},
		replies = make([dynamic]string, runtime.heap_allocator()),
	}
	defer {
		for r in script.replies do delete(r, runtime.heap_allocator())
		delete(script.replies)
	}
	th := thread.create_and_start_with_poly_data(&script, run_script)

	n := 0
	for sk.wait(ui) {
		for ev in sk.poll(ui) {
			msg := sk.action(ev, Msg) or_continue
			if msg == .Inc do n += 1
			sk.set_text(ui, count, fmt.tprint(n))
		}
	}
	thread.join(th)
	thread.destroy(th)

	r := script.replies[:]
	testing.expect_value(t, len(r), 8)
	if len(r) != 8 do return
	testing.expect(t, strings.has_prefix(r[0], `{"id":1,"ok":{"frame":`))
	testing.expect(t, strings.contains(r[0], `button #inc \"+\" action=Inc`))
	testing.expect(t, strings.contains(r[1], `"result":"clicked"`))
	testing.expect(t, strings.contains(r[1], `#count text \"0\" → \"1\"`))
	testing.expect(t, strings.contains(r[2], `"result":"disabled"`))
	testing.expect(t, !strings.contains(r[2], `#count text`))
	testing.expect_value(t, r[3], `{"id":4,"error":"no node with id 'missing'"}`)
	testing.expect(t, strings.contains(r[4], `"message":"unknown property 'colr' (did you mean 'color'?)"`))
	testing.expect(t, strings.contains(r[5], `"text":"text #count \"1\"`))
	testing.expect(t, strings.has_prefix(r[6], `{"id":0,"error":"invalid JSON request`))
	testing.expect_value(t, r[7], `{"id":7,"ok":true}`)
	testing.expect_value(t, n, 1)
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

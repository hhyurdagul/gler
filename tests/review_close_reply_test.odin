package skald_tests

import "base:runtime"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import sk "../skald"

@(private = "file")
Msg :: enum {
	App,
	Widget,
}

@(private = "file")
Client :: struct {
	path:  string,
	reply: string,
}

// `window close` is answered once the window closed or was refused: here the
// tool window that closes along hears of it late, behind a widget's events and
// a slow app's, and the reply said "refused" of a window that then closed.
@(test)
review_close_reply_waits_for_every_answer :: proc(t: ^testing.T) {
	c := Client{path = tmp_path("skald-review-reply-%d.sock", os.get_pid())}
	ui := sk.create({quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, control = c.path})
	defer sk.destroy(ui)
	doc, _ := sk.open_window(ui, {name = "doc"})
	tools, _ := sk.open_window(doc, {name = "tools", attached = true})
	none := 0
	part := sk.mount(tools, sk.widget(sk.col(), &none, proc(ui: ^sk.UI, node: sk.Node, s: ^int, ev: sk.Event) -> bool {return true}))
	th := thread.create_and_start_with_poly_data(&c, proc(c: ^Client) {
		conn: sk.Connection
		err := "not tried"
		for _ in 0 ..< 200 do if conn, err = sk.connect_control(c.path, 1000); err == "" do break
		if err != "" do return
		defer sk.disconnect(&conn)
		reply, _ := sk.round_trip(&conn, "@doc window close", 10_000)
		c.reply = strings.clone(reply, runtime.heap_allocator())
		sk.round_trip(&conn, "quit", 10_000)
	})
	for sk.wait(ui) do for w in sk.windows(ui) do for ev in sk.poll(w) {
		if ev.kind == .Close_Request && w == doc do for _ in 0 ..< 12 {
			sk.post(tools, Msg.App)
			sk.post(tools, Msg.Widget, owner = part)
			sk.update(tools)
		}
		if _, ok := sk.action(ev, Msg); ok do time.sleep(15 * time.Millisecond)
	}
	thread.destroy(th)
	defer delete(c.reply, runtime.heap_allocator())
	testing.expect(t, strings.contains(c.reply, `"result":"closing"`), c.reply)
	testing.expect_value(t, len(sk.windows(ui)), 1)
}

package gler_tests

import "base:runtime"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import "../gler"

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
	c := Client{path = tmp_path("gler-review-reply-%d.sock", os.get_pid())}
	ui := gler.create({quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, control = c.path})
	defer gler.destroy(ui)
	doc, _ := gler.open_window(ui, {name = "doc"})
	tools, _ := gler.open_window(doc, {name = "tools", attached = true})
	none := 0
	part := gler.mount(tools, gler.widget(gler.col(), &none, proc(ui: ^gler.UI, node: gler.Node, s: ^int, ev: gler.Event) -> bool {return true}))
	th := thread.create_and_start_with_poly_data(&c, proc(c: ^Client) {
		conn: gler.Connection
		err := "not tried"
		for _ in 0 ..< 200 do if conn, err = gler.connect_control(c.path, 1000); err == "" do break
		if err != "" do return
		defer gler.disconnect(&conn)
		reply, _ := gler.round_trip(&conn, "@doc window close", 10_000)
		c.reply = strings.clone(reply, runtime.heap_allocator())
		gler.round_trip(&conn, "quit", 10_000)
	})
	for gler.wait(ui) do for w in gler.windows(ui) do for ev in gler.poll(w) {
		if ev.kind == .Close_Request && w == doc do for _ in 0 ..< 12 {
			gler.post(tools, Msg.App)
			gler.post(tools, Msg.Widget, owner = part)
			gler.update(tools)
		}
		if _, ok := gler.action(ev, Msg); ok do time.sleep(15 * time.Millisecond)
	}
	thread.destroy(th)
	defer delete(c.reply, runtime.heap_allocator())
	testing.expect(t, strings.contains(c.reply, `"result":"closing"`), c.reply)
	testing.expect_value(t, len(gler.windows(ui)), 1)
}

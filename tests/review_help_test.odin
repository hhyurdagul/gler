package gler_tests

import "base:runtime"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import "../gler"

@(private = "file")
Msg :: enum {
	Do,
}

@(private = "file")
Client :: struct {
	path:    string,
	replies: [3]string,
}

// The app's commands work in every window (docs/DRIVING.md, "Several
// windows"): `help` in one that is not the main one lists them too, and a
// mistyped one is told its neighbour.
@(test)
review_app_commands_are_listed_in_every_window :: proc(t: ^testing.T) {
	c := Client{path = tmp_path("gler-review-help-%d.sock", os.get_pid())}
	ui := gler.create({quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, control = c.path})
	defer gler.destroy(ui)
	gler.add_command(ui, "export", "PATH: write it", Msg.Do)
	gler.add_command(ui, "poke", "a widget's", Msg.Do, owner = gler.mount(ui, gler.col()))
	side, _ := gler.open_window(ui, {name = "side"})
	gler.add_command(side, "tint", "its own", Msg.Do)
	th := thread.create_and_start_with_poly_data(&c, proc(c: ^Client) {
		conn: gler.Connection
		err := "not tried"
		for _ in 0 ..< 200 do if conn, err = gler.connect_control(c.path, 1000); err == "" do break
		if err != "" do return
		defer gler.disconnect(&conn)
		for line, k in ([?]string{"help", "@side help", "@side exprt"}) {
			reply, _ := gler.round_trip(&conn, line, 10_000)
			c.replies[k] = strings.clone(reply, runtime.heap_allocator())
		}
		gler.round_trip(&conn, "quit", 10_000)
	})
	for gler.wait(ui) do for w in gler.windows(ui) do _ = gler.poll(w)
	thread.destroy(th)
	defer for r in c.replies do delete(r, runtime.heap_allocator())
	own :: proc(reply: string) -> string {
		at := strings.index(reply, "this app's own commands")
		return reply[at:] if at >= 0 else ""
	}
	testing.expect_value(t, own(c.replies[0]), `this app's own commands:\n  export PATH: write it\n  poke a widget's\n"}`)
	testing.expect_value(t, own(c.replies[1]), `this app's own commands:\n  tint its own\n  export PATH: write it\n"}`)
	testing.expect(t, strings.contains(c.replies[2], "did you mean 'export'?"), c.replies[2])
}

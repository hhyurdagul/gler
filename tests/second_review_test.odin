#+build linux
package skald_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import sk "../skald"

@(private = "file")
Review_Msg :: enum {Go, Up}

@(private = "file")
review_menu :: proc(ui: ^sk.UI) {
	sk.mount(ui, sk.col(children = {sk.input(id = "name")}))
	sk.mount(ui, sk.menu(id = "ctx", items = {
		sk.submenu("More", id = "more", items = {sk.menu_item("Small", Review_Msg.Go, id = "small", class = "item"), sk.menu_item("Medium", Review_Msg.Go, class = "item"), sk.menu_item("Large", Review_Msg.Go, id = "large", class = "item")}),
		sk.menu_item("Below", Review_Msg.Go, id = "below"),
		sk.menu_item("Last", Review_Msg.Go, id = "last"),
	}))
}
@(private = "file")
review_mid :: proc(ui: ^sk.UI, id: string) -> [2]f32 {
	r := sk.rect(ui, sk.find(ui, id))
	return {r.x + r.w / 2, r.y + r.h / 2}
}
@(private = "file")
review_focus :: proc(ui: ^sk.UI) -> string {
	f, ok := sk.focused(ui)
	return sk.node_id(ui, f) if ok else ""
}

// A key pressed after the pointer stopped on the way wins over its timer.
@(test)
second_menu_key_after_aim :: proc(t: ^testing.T) {
	ui := new_ui("#more .item { height: 30px }", {500, 400})
	defer sk.destroy(ui)
	sk.pause_clock(ui)
	review_menu(ui)
	more := sk.find(ui, "more")
	sub := sk.children(ui, more)[0]
	sk.open_popover_at(ui, sk.find(ui, "ctx"), {20, 20})
	sk.pointer_move(ui, review_mid(ui, "more"))
	sk.update(ui)
	m, b := sk.rect(ui, more), sk.rect(ui, sk.find(ui, "below"))
	sk.pointer_move(ui, {m.x + m.w - 12, m.y + m.h - 2})
	sk.pointer_move(ui, {b.x + b.w - 4, b.y + 3})
	testing.expect_value(t, review_focus(ui), "more")
	sk.key_down(ui, .Right) // into the submenu
	testing.expect_value(t, review_focus(ui), "small")
	sk.key_down(ui, .Down)
	sk.step_clock(ui, 260)
	sk.update(ui)
	testing.expect(t, sk.is_popover_open(ui, sub), "the submenu the keyboard is in closed")
	testing.expectf(t, review_focus(ui) != "below", "focus went to %q", review_focus(ui))
}

// A submenu the keyboard opened: the pointer was never on its item.
@(test)
second_menu_stale_from :: proc(t: ^testing.T) {
	ui := new_ui("#more .item { height: 60px }", {500, 400})
	defer sk.destroy(ui)
	sk.pause_clock(ui)
	review_menu(ui)
	sk.open_popover_at(ui, sk.find(ui, "ctx"), {20, 20})
	sk.key_down(ui, .Home)
	sk.key_down(ui, .Right)
	sk.update(ui)
	testing.expect_value(t, review_focus(ui), "small")
	sk.pointer_move(ui, review_mid(ui, "last"))
	testing.expect_value(t, review_focus(ui), "last")
}

@(test)
second_menu_stale_from_commands :: proc(t: ^testing.T) {
	ui := sk.create({size = {500, 400}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = "popover #ctx 20 20\nkey home right\nexpect #small:focus\nhover #last\nexpect #last:focus\n"})
	defer sk.destroy(ui)
	sk.add_stylesheet(ui, "a.css", "#more .item { height: 60px }")
	review_menu(ui)
	for sk.wait(ui) {}
	testing.expect_value(t, sk.run_failure(ui), "")
}

// Same, right to left.
@(test)
second_menu_rtl_aim :: proc(t: ^testing.T) {
	ui := new_ui("#ctx, #more menu { direction: rtl } #more .item { height: 30px }", {500, 400})
	defer sk.destroy(ui)
	sk.pause_clock(ui)
	review_menu(ui)
	more := sk.find(ui, "more")
	sub := sk.children(ui, more)[0]
	sk.open_popover_at(ui, sk.find(ui, "ctx"), {400, 20})
	sk.pointer_move(ui, review_mid(ui, "more"))
	sk.update(ui)
	m, b, s := sk.rect(ui, more), sk.rect(ui, sk.find(ui, "below")), sk.rect(ui, sub)
	testing.expect(t, s.x + s.w < m.x)
	sk.pointer_move(ui, {m.x + 12, m.y + m.h - 2})
	sk.pointer_move(ui, {b.x + 4, b.y + 3})
	testing.expect(t, sk.is_popover_open(ui, sub))
	// the item goes while aimed at
	sk.remove(ui, sk.find(ui, "below"))
	sk.step_clock(ui, 300)
	sk.update(ui)
	testing.expect(t, ui.menu_aim == {})
}

@(test)
second_popover_as_wide_as_the_window :: proc(t: ^testing.T) {
	ui := new_ui("#b { margin: 20px; width: 100px } #pp { width: 100% }", {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.button("Open", Review_Msg.Go, id = "b"), sk.popover(id = "pp", children = {sk.text("Hello")})}))
	pp := sk.find(ui, "pp")
	sk.open_popover(ui, pp, sk.find(ui, "b"))
	sk.update(ui)
	r := sk.rect(ui, pp)
	testing.expectf(t, r.x >= 0 && r.x + r.w <= 400, "%v sticks out of a 400px window", r)
	for i in sk.check_usability(ui, {}, {}, context.temp_allocator) do testing.expectf(t, false, "%v %s", i.kind, i.message)
}

@(test)
second_submenu_as_tall_as_the_window :: proc(t: ^testing.T) {
	ui := new_ui("#more .item { height: 60px; flex-shrink: 0 } #more menu { overflow: auto }", {500, 150})
	defer sk.destroy(ui)
	review_menu(ui)
	sk.open_popover_at(ui, sk.find(ui, "ctx"), {20, 20})
	sk.pointer_move(ui, review_mid(ui, "more"))
	sk.update(ui)
	r := sk.rect(ui, sk.children(ui, sk.find(ui, "more"))[0])
	testing.expectf(t, r.y >= 0 && r.y + r.h <= 150, "%v sticks out of a 150px window", r)
}

@(private = "file")
Gone :: struct {
	path:  string,
	reply: [2048]u8,
	n:     int,
}

@(test)
second_control_a_gone_clients_media_runs :: proc(t: ^testing.T) {
	d := Gone{path = tmp_path("skald-gone-media-%d.sock", os.get_pid())}
	ui := sk.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, control = d.path})
	defer sk.destroy(ui)
	sk.mount(ui, sk.text("x", id = "x"))
	th := thread.create_and_start_with_poly_data(&d, proc(d: ^Gone) {
		s := connect_socket(d.path)
		send_all(s, "media prefers-color-scheme dark\nsize 310 210\n")
		sk.socket_close(s)
		time.sleep(100 * time.Millisecond)
		s = connect_socket(d.path)
		send_all(s, "media\n")
		d.n, _ = receive(s, d.reply[:])
		send_all(s, "quit\n")
		sk.socket_close(s)
	})
	for sk.wait(ui) {}
	thread.join(th)
	thread.destroy(th)
	got := string(d.reply[:d.n])
	testing.expectf(t, strings.contains(got, `"width":310`), "%s", got)
	testing.expectf(t, strings.contains(got, `"prefers-color-scheme":"dark"`), "%s", got)
}

@(test)
second_active_row_recycled :: proc(t: ^testing.T) {
	for options in ([]sk.List_Options{{}, {.Recycle}}) {
		ui := new_ui("#rows { height: 100px }", {400, 300})
		defer sk.destroy(ui)
		sk.mount(ui, sk.col(children = {sk.input(id = "find"), sk.list(200, 20, id = "rows", options = options)}))
		fill :: proc(ui: ^sk.UI) {
			for _ in 0 ..< 4 {
				sk.update(ui)
				for ev in sk.poll(ui) do if ev.kind == .Fill {
					if kids := sk.children(ui, ev.node); len(kids) > 0 do sk.set_text(ui, kids[0], fmt.tprintf("Song %d", ev.index))
					else do sk.add(ui, ev.node, sk.text(fmt.tprintf("Song %d", ev.index)))
				}
				clear(&ui.events)
			}
		}
		fill(ui)
		find, rows := sk.find(ui, "find"), sk.find(ui, "rows")
		sk.focus(ui, find)
		row := sk.children(ui, rows)[2]
		sk.set_active_row(ui, find, row)
		sk.scroll_to_row(ui, rows, 100)
		fill(ui)
		for a in sk.accessibility_tree(ui) do if a.node == find {
			if a.active != {} do testing.expectf(t, false, "%v: the field's active row is now %q", options, sk.get_text(ui, sk.children(ui, a.active)[0]))
		}
	}
}

@(private = "file")
Room :: struct {
	path: string,
	said: string,
	buf:  [512]u8,
}

// A client that has commands left after its `wait` is not one that only waits.
@(test)
second_control_room_keeps_commands :: proc(t: ^testing.T) {
	d := Room{path = tmp_path("skald-full-room-%d.sock", os.get_pid())}
	ui := sk.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, control = d.path})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.text("0", id = "count"), sk.button("+", Review_Msg.Up, id = "inc")}))
	th := thread.create_and_start_with_poly_data(&d, proc(d: ^Room) {
		first := connect_socket(d.path)
		send_all(first, "wait --timeout 1 #never\nclick #inc\n")
		sk.socket_close(first)
		time.sleep(50 * time.Millisecond)
		open: [sk.MAX_CLIENTS]sk.Socket // idle ones; the last finds no room
		for &s in open {
			s = connect_socket(d.path)
			time.sleep(2 * time.Millisecond)
		}
		time.sleep(1300 * time.Millisecond)
		send_all(open[0], "expect #count 1\nquit\n")
		n, _ := receive(open[0], d.buf[:])
		d.said = string(d.buf[:n])
		for s in open do sk.socket_close(s)
	})
	for sk.wait(ui) do for ev in sk.poll(ui) do if act, ok := sk.action(ev, Review_Msg); ok && act == .Up do sk.set_text(ui, sk.find(ui, "count"), "1")
	thread.join(th)
	thread.destroy(th)
	testing.expectf(t, strings.has_prefix(d.said, `{"ok":true`), "%s", d.said)
}

// Back out of the submenu to an item of its menu: that is no way to it.
@(test)
second_menu_back_out :: proc(t: ^testing.T) {
	ui := new_ui("#more .item { height: 30px }", {500, 400})
	defer sk.destroy(ui)
	sk.pause_clock(ui)
	review_menu(ui)
	sub := sk.children(ui, sk.find(ui, "more"))[0]
	sk.open_popover_at(ui, sk.find(ui, "ctx"), {20, 20})
	sk.pointer_move(ui, review_mid(ui, "more"))
	sk.update(ui)
	l, b := sk.rect(ui, sk.find(ui, "large")), sk.rect(ui, sk.find(ui, "last"))
	sk.pointer_move(ui, {l.x + 10, l.y + l.h / 2})
	testing.expect_value(t, review_focus(ui), "large")
	sk.pointer_move(ui, {b.x + b.w - 5, b.y + b.h / 2})
	testing.expect_value(t, review_focus(ui), "last")
	testing.expect(t, !sk.is_popover_open(ui, sub))
}

// Right to left: a popover lines up with its anchor's right end, or its left when only that fits.
@(test)
second_popover_rtl_ends :: proc(t: ^testing.T) {
	ui := new_ui("#a { position: absolute; left: 10px; top: 10px; width: 60px } #b { position: absolute; left: 300px; top: 10px; width: 60px } #pp { width: 150px; direction: rtl }", {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.button("A", Review_Msg.Go, id = "a"), sk.button("B", Review_Msg.Go, id = "b"), sk.popover(id = "pp", children = {sk.text("Hello")})}))
	pp := sk.find(ui, "pp")
	sk.open_popover(ui, pp, sk.find(ui, "b"))
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, pp).x + 150, 360)
	sk.open_popover(ui, pp, sk.find(ui, "a"))
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, pp).x, 10)
}

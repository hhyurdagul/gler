#+build linux
package gler_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import "../gler"

@(private = "file")
Review_Msg :: enum {Go, Up}

@(private = "file")
review_menu :: proc(ui: ^gler.UI) {
	gler.mount(ui, gler.col(children = {gler.input(id = "name")}))
	gler.mount(ui, gler.menu(id = "ctx", items = {
		gler.submenu("More", id = "more", items = {gler.menu_item("Small", Review_Msg.Go, id = "small", class = "item"), gler.menu_item("Medium", Review_Msg.Go, class = "item"), gler.menu_item("Large", Review_Msg.Go, id = "large", class = "item")}),
		gler.menu_item("Below", Review_Msg.Go, id = "below"),
		gler.menu_item("Last", Review_Msg.Go, id = "last"),
	}))
}
@(private = "file")
review_mid :: proc(ui: ^gler.UI, id: string) -> [2]f32 {
	r := gler.rect(ui, gler.find(ui, id))
	return {r.x + r.w / 2, r.y + r.h / 2}
}
@(private = "file")
review_focus :: proc(ui: ^gler.UI) -> string {
	f, ok := gler.focused(ui)
	return gler.node_id(ui, f) if ok else ""
}

// A key pressed after the pointer stopped on the way wins over its timer.
@(test)
second_menu_key_after_aim :: proc(t: ^testing.T) {
	ui := new_ui("#more .item { height: 30px }", {500, 400})
	defer gler.destroy(ui)
	gler.pause_clock(ui)
	review_menu(ui)
	more := gler.find(ui, "more")
	sub := gler.children(ui, more)[0]
	gler.open_popover_at(ui, gler.find(ui, "ctx"), {20, 20})
	gler.pointer_move(ui, review_mid(ui, "more"))
	gler.update(ui)
	m, b := gler.rect(ui, more), gler.rect(ui, gler.find(ui, "below"))
	gler.pointer_move(ui, {m.x + m.w - 12, m.y + m.h - 2})
	gler.pointer_move(ui, {b.x + b.w - 4, b.y + 3})
	testing.expect_value(t, review_focus(ui), "more")
	gler.key_down(ui, .Right) // into the submenu
	testing.expect_value(t, review_focus(ui), "small")
	gler.key_down(ui, .Down)
	gler.step_clock(ui, 260)
	gler.update(ui)
	testing.expect(t, gler.is_popover_open(ui, sub), "the submenu the keyboard is in closed")
	testing.expectf(t, review_focus(ui) != "below", "focus went to %q", review_focus(ui))
}

// A submenu the keyboard opened: the pointer was never on its item.
@(test)
second_menu_stale_from :: proc(t: ^testing.T) {
	ui := new_ui("#more .item { height: 60px }", {500, 400})
	defer gler.destroy(ui)
	gler.pause_clock(ui)
	review_menu(ui)
	gler.open_popover_at(ui, gler.find(ui, "ctx"), {20, 20})
	gler.key_down(ui, .Home)
	gler.key_down(ui, .Right)
	gler.update(ui)
	testing.expect_value(t, review_focus(ui), "small")
	gler.pointer_move(ui, review_mid(ui, "last"))
	testing.expect_value(t, review_focus(ui), "last")
}

@(test)
second_menu_stale_from_commands :: proc(t: ^testing.T) {
	ui := gler.create({size = {500, 400}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = "popover #ctx 20 20\nkey home right\nexpect #small:focus\nhover #last\nexpect #last:focus\n"})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "a.css", "#more .item { height: 60px }")
	review_menu(ui)
	for gler.wait(ui) {}
	testing.expect_value(t, gler.run_failure(ui), "")
}

// Same, right to left.
@(test)
second_menu_rtl_aim :: proc(t: ^testing.T) {
	ui := new_ui("#ctx, #more menu { direction: rtl } #more .item { height: 30px }", {500, 400})
	defer gler.destroy(ui)
	gler.pause_clock(ui)
	review_menu(ui)
	more := gler.find(ui, "more")
	sub := gler.children(ui, more)[0]
	gler.open_popover_at(ui, gler.find(ui, "ctx"), {400, 20})
	gler.pointer_move(ui, review_mid(ui, "more"))
	gler.update(ui)
	m, b, s := gler.rect(ui, more), gler.rect(ui, gler.find(ui, "below")), gler.rect(ui, sub)
	testing.expect(t, s.x + s.w < m.x)
	gler.pointer_move(ui, {m.x + 12, m.y + m.h - 2})
	gler.pointer_move(ui, {b.x + 4, b.y + 3})
	testing.expect(t, gler.is_popover_open(ui, sub))
	// the item goes while aimed at
	gler.remove(ui, gler.find(ui, "below"))
	gler.step_clock(ui, 300)
	gler.update(ui)
	testing.expect(t, ui.menu_aim == {})
}

@(test)
second_popover_as_wide_as_the_window :: proc(t: ^testing.T) {
	ui := new_ui("#b { margin: 20px; width: 100px } #pp { width: 100% }", {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.button("Open", Review_Msg.Go, id = "b"), gler.popover(id = "pp", children = {gler.text("Hello")})}))
	pp := gler.find(ui, "pp")
	gler.open_popover(ui, pp, gler.find(ui, "b"))
	gler.update(ui)
	r := gler.rect(ui, pp)
	testing.expectf(t, r.x >= 0 && r.x + r.w <= 400, "%v sticks out of a 400px window", r)
	for i in gler.check_usability(ui, {}, {}, context.temp_allocator) do testing.expectf(t, false, "%v %s", i.kind, i.message)
}

@(test)
second_submenu_as_tall_as_the_window :: proc(t: ^testing.T) {
	ui := new_ui("#more .item { height: 60px; flex-shrink: 0 } #more menu { overflow: auto }", {500, 150})
	defer gler.destroy(ui)
	review_menu(ui)
	gler.open_popover_at(ui, gler.find(ui, "ctx"), {20, 20})
	gler.pointer_move(ui, review_mid(ui, "more"))
	gler.update(ui)
	r := gler.rect(ui, gler.children(ui, gler.find(ui, "more"))[0])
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
	d := Gone{path = tmp_path("gler-gone-media-%d.sock", os.get_pid())}
	ui := gler.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, control = d.path})
	defer gler.destroy(ui)
	gler.mount(ui, gler.text("x", id = "x"))
	th := thread.create_and_start_with_poly_data(&d, proc(d: ^Gone) {
		s := connect_socket(d.path)
		send_all(s, "media prefers-color-scheme dark\nsize 310 210\n")
		gler.socket_close(s)
		time.sleep(100 * time.Millisecond)
		s = connect_socket(d.path)
		send_all(s, "media\n")
		d.n, _ = receive(s, d.reply[:])
		send_all(s, "quit\n")
		gler.socket_close(s)
	})
	for gler.wait(ui) {}
	thread.join(th)
	thread.destroy(th)
	got := string(d.reply[:d.n])
	testing.expectf(t, strings.contains(got, `"width":310`), "%s", got)
	testing.expectf(t, strings.contains(got, `"prefers-color-scheme":"dark"`), "%s", got)
}

@(test)
second_active_row_recycled :: proc(t: ^testing.T) {
	for options in ([]gler.List_Options{{}, {.Recycle}}) {
		ui := new_ui("#rows { height: 100px }", {400, 300})
		defer gler.destroy(ui)
		gler.mount(ui, gler.col(children = {gler.input(id = "find"), gler.list(200, 20, id = "rows", options = options)}))
		fill :: proc(ui: ^gler.UI) {
			for _ in 0 ..< 4 {
				gler.update(ui)
				for ev in gler.poll(ui) do if ev.kind == .Fill {
					if kids := gler.children(ui, ev.node); len(kids) > 0 do gler.set_text(ui, kids[0], fmt.tprintf("Song %d", ev.index))
					else do gler.add(ui, ev.node, gler.text(fmt.tprintf("Song %d", ev.index)))
				}
				clear(&ui.events)
			}
		}
		fill(ui)
		find, rows := gler.find(ui, "find"), gler.find(ui, "rows")
		gler.focus(ui, find)
		row := gler.children(ui, rows)[2]
		gler.set_active_row(ui, find, row)
		gler.scroll_to_row(ui, rows, 100)
		fill(ui)
		for a in gler.a11y_tree(ui) do if a.node == find {
			if a.active != {} do testing.expectf(t, false, "%v: the field's active row is now %q", options, gler.get_text(ui, gler.children(ui, a.active)[0]))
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
	d := Room{path = tmp_path("gler-full-room-%d.sock", os.get_pid())}
	ui := gler.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, control = d.path})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.text("0", id = "count"), gler.button("+", Review_Msg.Up, id = "inc")}))
	th := thread.create_and_start_with_poly_data(&d, proc(d: ^Room) {
		first := connect_socket(d.path)
		send_all(first, "wait --timeout 1 #never\nclick #inc\n")
		gler.socket_close(first)
		time.sleep(50 * time.Millisecond)
		open: [gler.MAX_CLIENTS]gler.Socket // idle ones; the last finds no room
		for &s in open {
			s = connect_socket(d.path)
			time.sleep(2 * time.Millisecond)
		}
		time.sleep(1300 * time.Millisecond)
		send_all(open[0], "expect #count 1\nquit\n")
		n, _ := receive(open[0], d.buf[:])
		d.said = string(d.buf[:n])
		for s in open do gler.socket_close(s)
	})
	for gler.wait(ui) do for ev in gler.poll(ui) do if act, ok := gler.action(ev, Review_Msg); ok && act == .Up do gler.set_text(ui, gler.find(ui, "count"), "1")
	thread.join(th)
	thread.destroy(th)
	testing.expectf(t, strings.has_prefix(d.said, `{"ok":true`), "%s", d.said)
}

// Back out of the submenu to an item of its menu: that is no way to it.
@(test)
second_menu_back_out :: proc(t: ^testing.T) {
	ui := new_ui("#more .item { height: 30px }", {500, 400})
	defer gler.destroy(ui)
	gler.pause_clock(ui)
	review_menu(ui)
	sub := gler.children(ui, gler.find(ui, "more"))[0]
	gler.open_popover_at(ui, gler.find(ui, "ctx"), {20, 20})
	gler.pointer_move(ui, review_mid(ui, "more"))
	gler.update(ui)
	l, b := gler.rect(ui, gler.find(ui, "large")), gler.rect(ui, gler.find(ui, "last"))
	gler.pointer_move(ui, {l.x + 10, l.y + l.h / 2})
	testing.expect_value(t, review_focus(ui), "large")
	gler.pointer_move(ui, {b.x + b.w - 5, b.y + b.h / 2})
	testing.expect_value(t, review_focus(ui), "last")
	testing.expect(t, !gler.is_popover_open(ui, sub))
}

// Right to left: a popover lines up with its anchor's right end, or its left when only that fits.
@(test)
second_popover_rtl_ends :: proc(t: ^testing.T) {
	ui := new_ui("#a { position: absolute; left: 10px; top: 10px; width: 60px } #b { position: absolute; left: 300px; top: 10px; width: 60px } #pp { width: 150px; direction: rtl }", {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.button("A", Review_Msg.Go, id = "a"), gler.button("B", Review_Msg.Go, id = "b"), gler.popover(id = "pp", children = {gler.text("Hello")})}))
	pp := gler.find(ui, "pp")
	gler.open_popover(ui, pp, gler.find(ui, "b"))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, pp).x + 150, 360)
	gler.open_popover(ui, pp, gler.find(ui, "a"))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, pp).x, 10)
}

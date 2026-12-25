#+build !js
package gler_tests

import "base:runtime"
import "core:os"
import "core:strings"
import "core:testing"
import SDL "vendor:sdl3"
import "../gler"

// What reviewers found in apps with several windows, and in using the API to
// write them.

@(private = "file")
Msg :: enum {
	Open,
	Shut,
	Go,
	Late,
	Quote,
}

// docs/DESIGN.md, "Handles": "a node used with another window's `ui` is a
// stale handle there, and asserts, rather than another node." The windows'
// generations began one apart, so a slot used a second time in one window had
// the generation of the next window's first.
@(test)
review_node_of_another_window_is_stale :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	a, _ := gler.open_window(ui, {})
	b, _ := gler.open_window(ui, {})
	// One node of `a` is removed and its slot used again, as any app does.
	first := gler.mount(a, gler.text("old", id = "x"))
	gler.remove(a, first)
	mine := gler.mount(a, gler.text("A's", id = "x"))
	theirs := gler.mount(b, gler.text("B's", id = "x"))
	testing.expect_value(t, mine.index, theirs.index)
	testing.expect(t, !gler.is_valid(a, theirs), "B's node is taken for A's")
	testing.expect(t, !gler.is_valid(b, mine), "A's node is taken for B's")
	if gler.is_valid(a, theirs) do testing.expect_value(t, gler.get_text(a, theirs), "B's")
}

// `wait`'s own example, `for win in gler.windows(ui) do for ev in gler.poll(win)`,
// with a handler that opens a window ("File > New"): the ninth one moved the
// list the loop was going through (AddressSanitizer: heap-use-after-free,
// with the UI on libc's heap as here).
@(test)
review_wait_example_survives_open_window :: proc(t: ^testing.T) {
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = "click #new\nclick #new\nclick #new\nclick #new\nclick #new\nclick #new\nclick #new\nclick #new\nclick #new\n@w9 click #new\n"}, runtime.heap_allocator())
	defer gler.destroy(ui)
	gler.mount(ui, gler.button("New", Msg.Open, id = "new"))
	handled := 0
	for gler.wait(ui) {
		list := gler.windows(ui)
		for win in list do for ev in gler.poll(win) {
			msg := gler.action(ev, Msg) or_continue
			if msg != .Open do continue
			handled += 1
			w, err := gler.open_window(win, {})
			testing.expect_value(t, err, "")
			gler.mount(w, gler.button("New", Msg.Open, id = "new"))
		}
		// Without a sanitizer: the list the loop went through is where it was.
		testing.expect(t, raw_data(list) == raw_data(gler.windows(ui)), "the list of windows moved under the loop")
	}
	testing.expect_value(t, gler.run_failure(ui), "")
	testing.expect_value(t, handled, 10)
	testing.expect_value(t, len(gler.windows(ui)), 11)
}

// As many windows as the list has room for, and a word for the next.
@(test)
review_windows_have_a_limit :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	for _ in 1 ..< 256 { // gler.MAX_WINDOWS
		_, err := gler.open_window(ui, {})
		testing.expect_value(t, err, "")
	}
	win, err := gler.open_window(ui, {})
	testing.expect(t, win == nil && err == "256 windows are open", err)
	gler.close_window(gler.windows(ui)[1])
	gler.wait(ui) // it goes now
	_, err = gler.open_window(ui, {})
	testing.expect_value(t, err, "")
}

// A tool window's button closes the document it belongs to, and so itself
// (`attached`). The command that clicked it was never answered: `run FILE`
// gave up the rest of the file and ended with status 0, and `ctl` waited for
// its timeout. Here the file goes on to the command that fails.
@(test)
review_command_in_an_attached_window_that_closes_its_opener :: proc(t: ^testing.T) {
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands_name = "c.txt", commands = "click #new\n@w2 click #new\n@w3 click #shut\nexpect #new\nexpect #nope\n"})
	defer gler.destroy(ui)
	gler.mount(ui, gler.button("New", Msg.Open, id = "new"))
	for gler.wait(ui) {
		for win in gler.windows(ui) do for ev in gler.poll(win) {
			msg := gler.action(ev, Msg) or_continue
			#partial switch msg {
			case .Open:
				w, _ := gler.open_window(win, {attached = win != ui})
				gler.mount(w, gler.row(children = {gler.button("New", Msg.Open, id = "new"), gler.button("Shut", Msg.Shut, id = "shut")}))
			case .Shut:
				if doc, open := gler.find_window(win, "w2"); open do gler.close_window(doc)
			}
		}
	}
	testing.expect_value(t, gler.run_failure(ui), "c.txt:5: expect #nope: no node matches '#nope'")
	testing.expect_value(t, len(gler.windows(ui)), 1)
}

@(private = "file")
Loader :: struct {ui: ^gler.UI}

// A widget's thread may post until its `on_remove` ends it. What it posted
// last to a window that closes stays in the queue no longer than the window:
// a queue that never emptied woke the app for no post after it, and a window
// made at the same address got the event.
@(test)
posts_of_a_closing_windows_widgets_go_with_it :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	win, _ := gler.open_window(ui, {})
	loader := Loader{win}
	gler.mount(win, gler.widget(gler.col(), &loader, proc(ui: ^gler.UI, node: gler.Node, l: ^Loader, ev: gler.Event) -> bool {return false}, on_remove = proc(l: ^Loader) {
		gler.post(l.ui, Msg.Late) // (as its thread may before it is joined here)
	}))
	gler.destroy(win)
	gler.wait(ui) // it goes now
	testing.expect_value(t, len(ui.posts.queue), 0)
	testing.expect(t, !ui.posts.waiting)
}

// The last call counts, also before the system told of the first.
@(test)
fullscreen_on_and_off_before_the_system_answers :: proc(t: ^testing.T) {
	ui := review_render_try_window(t)
	if ui == nil do return
	defer review_render_done(ui)
	turns :: proc(ui: ^gler.UI) {
		for _ in 0 ..< 12 {
			gler.post(ui, Msg.Go)
			gler.wait(ui)
		}
	}
	turns(ui)
	gler.set_window_fullscreen(ui, true)
	gler.set_window_fullscreen(ui, false)
	turns(ui)
	testing.expect(t, !gler.is_window_fullscreen(ui))
	gler.set_window_fullscreen(ui, true)
	turns(ui)
	testing.expect(t, gler.is_window_fullscreen(ui))
}

// What the user closes is closed in the replay too: else a window opened again
// is still there, with what was typed in it.
@(test)
recording_has_the_windows_the_user_closed :: proc(t: ^testing.T) {
	ui := review_render_try_window(t)
	if ui == nil do return
	defer review_render_done(ui)
	path := tmp_path("gler-record-close-%d.txt", os.get_pid())
	defer os.remove(path)
	testing.expect_value(t, gler.start_recording(ui, path), "")
	win, err := gler.open_window(ui, {name = "side"})
	testing.expect_value(t, err, "")
	e: SDL.Event
	e.window = {type = .WINDOW_CLOSE_REQUESTED, windowID = SDL.GetWindowID(win.window.os.handle)}
	_ = SDL.PushEvent(&e)
	for _ in 0 ..< 12 {
		gler.post(ui, Msg.Go)
		gler.wait(ui)
	}
	testing.expect_value(t, len(gler.windows(ui)), 1)
	_, _, _ = gler.stop_recording(ui)
	data, _ := os.read_entire_file(path, context.temp_allocator)
	testing.expect_value(t, string(data), "# Recorded by gler; replay with: APP run FILE\nsize 200 150\n@side window close\n")
}

// A window that is open as the recording starts and is not used in it is not
// in the file: the replay, which starts without it, failed at once.
@(test)
recording_leaves_out_windows_not_used :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	path := tmp_path("gler-record-open-%d.txt", os.get_pid())
	defer os.remove(path)
	gler.mount(ui, gler.button("Go", Msg.Go, id = "go"))
	win, _ := gler.open_window(ui, {name = "side", size = {300, 100}})
	field := gler.mount(win, gler.input(id = "name"))
	gler.update(ui)
	gler.update(win)
	press :: proc(ui: ^gler.UI, node: gler.Node) {
		r := gler.rect(ui, node)
		at := [2]f32{r.x + r.w / 2, r.y + r.h / 2}
		gler.pointer_move(ui, at)
		gler.pointer_down(ui, at)
		gler.pointer_up(ui, at)
	}
	for used in ([]bool{false, true}) {
		testing.expect_value(t, gler.start_recording(ui, path), "")
		press(ui, gler.find(ui, "go"))
		if used {
			press(win, field)
			gler.text_input(win, "hi")
		}
		_, _, _ = gler.stop_recording(ui)
		data, _ := os.read_entire_file(path, context.temp_allocator)
		testing.expect_value(t, string(data), "# Recorded by gler; replay with: APP run FILE\nsize 400 300\nclick \"#go\"\n@side size 300 100\n@side fill \"#name\" \"hi\"\n" if used else "# Recorded by gler; replay with: APP run FILE\nsize 400 300\nclick \"#go\"\n")
	}
}

// Naming the main window changes nothing.
@(test)
main_window_closed_by_name_ends_the_run :: proc(t: ^testing.T) {
	for commands in ([]string{"window close\nexpect #a\n", "@main window close\nexpect #a\n"}) {
		ui := gler.create({quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = commands})
		defer gler.destroy(ui)
		for gler.wait(ui) do _ = gler.poll(ui)
		testing.expect_value(t, gler.run_failure(ui), "")
	}
}

// `ctl @settings COMMAND` sends COMMAND as `ctl COMMAND` does.
@(test)
ctl_commands_for_a_window_are_sent_alike :: proc(t: ^testing.T) {
	testing.expect_value(t, gler.command_line({"@side", "tree", "#a b"}), "@side tree #a b")
	testing.expect_value(t, gler.command_line({"@side", "click", "#a b"}), `@side click "#a b"`)
	for words in ([][]string{{"files", "x.txt"}, {"css", "app", "x.css"}, {"record", "x.txt"}}) {
		named := make([dynamic]string, context.temp_allocator)
		append(&named, "@side")
		append(&named, ..words)
		testing.expect_value(t, gler.command_line(named[:]), strings.concatenate({"@side ", gler.command_line(words)}, context.temp_allocator))
	}
}

@(private = "file")
press_at :: proc(ui: ^gler.UI, at: [2]f32, button := gler.Mouse_Button.Left) {
	gler.pointer_move(ui, at)
	gler.pointer_down(ui, at, button = button)
	gler.pointer_up(ui, at, button = button)
	gler.update(ui)
}

@(private = "file")
center :: proc(ui: ^gler.UI, id: string) -> [2]f32 {
	r := gler.rect(ui, gler.find(ui, id))
	return {r.x + r.w / 2, r.y + r.h / 2}
}

// What `selected_text` gives the app when its "Quote" control reports its
// Action: `how` is "button" or "menu" (a context menu's item, opened by a right
// press on the selection); the selection is a field's or a text's.
@(private = "file")
quote_through :: proc(t: ^testing.T, how: string, field: bool) -> string {
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = "select #field 0 5\n" if field else "select #words 0 5\n"})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.text("Hello world, said the text", id = "words"),
		gler.input("Hello field", id = "field"),
		gler.button("Quote", Msg.Quote, id = "quote"),
		gler.menu({gler.menu_item("Quote", Msg.Quote, id = "item")}, id = "menu"),
	}))
	for gler.wait(ui) do for _ in gler.poll(ui) {}
	gler.update(ui)
	testing.expect_value(t, gler.selected_text(ui), "Hello") // selected, as the command did
	switch how {
	case "button":
		press_at(ui, center(ui, "quote"))
	case "menu":
		r := gler.rect(ui, gler.find(ui, "field" if field else "words"))
		press_at(ui, {r.x + 12, r.y + r.h / 2}, .Right) // on the selection
		opened := false
		for ev in gler.poll(ui) do if ev.kind == .Context_Menu {
			gler.open_popover_at(ui, gler.find(ui, "menu"), ev.pos)
			opened = true
		}
		testing.expect(t, opened, "a Context_Menu event")
		gler.update(ui)
		press_at(ui, center(ui, "item"))
	}
	got := "(no Action)"
	for ev in gler.poll(ui) do if _, ok := gler.action(ev, Msg); ok do got = strings.clone(gler.selected_text(ui), context.temp_allocator)
	return got
}

// selected_text's doc: "what a "Copy" or "Quote" item of the app's own menu
// works on". The press on the item (or on a button) dropped a text's
// selection before the Action arrived: the app always read "".
@(test)
review_selected_text_for_a_quote_item :: proc(t: ^testing.T) {
	testing.expect_value(t, quote_through(t, "menu", false), "Hello")
	testing.expect_value(t, quote_through(t, "menu", true), "Hello")
	testing.expect_value(t, quote_through(t, "button", false), "Hello")
	testing.expect_value(t, quote_through(t, "button", true), "Hello")
}

// A field's selection is for the control that took its focus, and those after
// it; not for Primary+C there, as it does not show.
@(test)
selection_of_the_field_left_for_a_control :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.input("Hello field", id = "field"),
		gler.button("One", Msg.Quote, id = "one"),
		gler.button("Two", Msg.Quote, id = "two"),
		gler.input("secret", id = "password", password = true),
	}))
	field, password := gler.find(ui, "field"), gler.find(ui, "password")
	select :: proc(ui: ^gler.UI, n: gler.Node) {
		gler.focus(ui, n)
		gler.key_down(ui, .A, {gler.PRIMARY_MOD})
	}
	select(ui, field)
	gler.focus(ui, gler.find(ui, "one"))
	testing.expect_value(t, gler.selected_text(ui), "Hello field")
	gler.focus(ui, gler.find(ui, "two"))
	testing.expect_value(t, gler.selected_text(ui), "Hello field")
	gler.set_clipboard(ui, "kept")
	gler.key_down(ui, .C, {gler.PRIMARY_MOD})
	testing.expect_value(t, gler.clipboard(ui), "kept")
	gler.set_text(ui, field, "Hi")
	testing.expect(t, len(gler.selected_text(ui)) <= 2)
	select(ui, password)
	gler.focus(ui, gler.find(ui, "one"))
	testing.expect_value(t, gler.selected_text(ui), "")
	select(ui, field)
	gler.focus(ui, gler.find(ui, "one"))
	gler.remove(ui, field)
	testing.expect_value(t, gler.selected_text(ui), "")
	// The focus gone, so is what it left.
	field = gler.mount(ui, gler.input("again"))
	select(ui, field)
	gler.focus(ui, gler.find(ui, "one"))
	gler.pointer_down(ui, {790, 590})
	gler.pointer_up(ui, {790, 590})
	testing.expect_value(t, gler.selected_text(ui), "")
}

// Pressing what does not act still drops the selection, as before.
@(test)
review_selection_still_drops_elsewhere :: proc(t: ^testing.T) {
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = "select #words 0 5\n"})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.text("Hello world", id = "words"), gler.input("field", id = "field"), gler.col(id = "space")}))
	gler.add_stylesheet(ui, "a.css", "#root { width: 400px; height: 300px; } #space { height: 100px; }")
	for gler.wait(ui) do for _ in gler.poll(ui) {}
	gler.update(ui)
	testing.expect_value(t, gler.selected_text(ui), "Hello")
	press_at(ui, center(ui, "space"))
	testing.expect_value(t, gler.selected_text(ui), "")
}

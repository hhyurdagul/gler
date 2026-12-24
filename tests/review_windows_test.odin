#+build !js
package skald_tests

import "base:runtime"
import "core:os"
import "core:strings"
import "core:testing"
import SDL "vendor:sdl3"
import sk "../skald"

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
	defer sk.destroy(ui)
	a, _ := sk.open_window(ui, {})
	b, _ := sk.open_window(ui, {})
	// One node of `a` is removed and its slot used again, as any app does.
	first := sk.mount(a, sk.text("old", id = "x"))
	sk.remove(a, first)
	mine := sk.mount(a, sk.text("A's", id = "x"))
	theirs := sk.mount(b, sk.text("B's", id = "x"))
	testing.expect_value(t, mine.index, theirs.index)
	testing.expect(t, !sk.is_valid(a, theirs), "B's node is taken for A's")
	testing.expect(t, !sk.is_valid(b, mine), "A's node is taken for B's")
	if sk.is_valid(a, theirs) do testing.expect_value(t, sk.get_text(a, theirs), "B's")
}

// `wait`'s own example, `for win in sk.windows(ui) do for ev in sk.poll(win)`,
// with a handler that opens a window ("File > New"): the ninth one moved the
// list the loop was going through (AddressSanitizer: heap-use-after-free,
// with the UI on libc's heap as here).
@(test)
review_wait_example_survives_open_window :: proc(t: ^testing.T) {
	ui := sk.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = "click #new\nclick #new\nclick #new\nclick #new\nclick #new\nclick #new\nclick #new\nclick #new\nclick #new\n@w9 click #new\n"}, runtime.heap_allocator())
	defer sk.destroy(ui)
	sk.mount(ui, sk.button("New", Msg.Open, id = "new"))
	handled := 0
	for sk.wait(ui) {
		list := sk.windows(ui)
		for win in list do for ev in sk.poll(win) {
			msg := sk.action(ev, Msg) or_continue
			if msg != .Open do continue
			handled += 1
			w, err := sk.open_window(win, {})
			testing.expect_value(t, err, "")
			sk.mount(w, sk.button("New", Msg.Open, id = "new"))
		}
		// Without a sanitizer: the list the loop went through is where it was.
		testing.expect(t, raw_data(list) == raw_data(sk.windows(ui)), "the list of windows moved under the loop")
	}
	testing.expect_value(t, sk.run_failure(ui), "")
	testing.expect_value(t, handled, 10)
	testing.expect_value(t, len(sk.windows(ui)), 11)
}

// As many windows as the list has room for, and a word for the next.
@(test)
review_windows_have_a_limit :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	for _ in 1 ..< 256 { // sk.MAX_WINDOWS
		_, err := sk.open_window(ui, {})
		testing.expect_value(t, err, "")
	}
	win, err := sk.open_window(ui, {})
	testing.expect(t, win == nil && err == "256 windows are open", err)
	sk.close_window(sk.windows(ui)[1])
	sk.wait(ui) // it goes now
	_, err = sk.open_window(ui, {})
	testing.expect_value(t, err, "")
}

// A tool window's button closes the document it belongs to, and so itself
// (`attached`). The command that clicked it was never answered: `run FILE`
// gave up the rest of the file and ended with status 0, and `ctl` waited for
// its timeout. Here the file goes on to the command that fails.
@(test)
review_command_in_an_attached_window_that_closes_its_opener :: proc(t: ^testing.T) {
	ui := sk.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands_name = "c.txt", commands = "click #new\n@w2 click #new\n@w3 click #shut\nexpect #new\nexpect #nope\n"})
	defer sk.destroy(ui)
	sk.mount(ui, sk.button("New", Msg.Open, id = "new"))
	for sk.wait(ui) {
		for win in sk.windows(ui) do for ev in sk.poll(win) {
			msg := sk.action(ev, Msg) or_continue
			#partial switch msg {
			case .Open:
				w, _ := sk.open_window(win, {attached = win != ui})
				sk.mount(w, sk.row(children = {sk.button("New", Msg.Open, id = "new"), sk.button("Shut", Msg.Shut, id = "shut")}))
			case .Shut:
				if doc, open := sk.find_window(win, "w2"); open do sk.close_window(doc)
			}
		}
	}
	testing.expect_value(t, sk.run_failure(ui), "c.txt:5: expect #nope: no node matches '#nope'")
	testing.expect_value(t, len(sk.windows(ui)), 1)
}

@(private = "file")
Loader :: struct {ui: ^sk.UI}

// A widget's thread may post until its `on_remove` ends it. What it posted
// last to a window that closes stays in the queue no longer than the window:
// a queue that never emptied woke the app for no post after it, and a window
// made at the same address got the event.
@(test)
posts_of_a_closing_windows_widgets_go_with_it :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	win, _ := sk.open_window(ui, {})
	loader := Loader{win}
	sk.mount(win, sk.widget(sk.col(), &loader, proc(ui: ^sk.UI, node: sk.Node, l: ^Loader, ev: sk.Event) -> bool {return false}, on_remove = proc(l: ^Loader) {
		sk.post(l.ui, Msg.Late) // (as its thread may before it is joined here)
	}))
	sk.destroy(win)
	sk.wait(ui) // it goes now
	testing.expect_value(t, len(ui.posts.queue), 0)
	testing.expect(t, !ui.posts.waiting)
}

// The last call counts, also before the system told of the first.
@(test)
fullscreen_on_and_off_before_the_system_answers :: proc(t: ^testing.T) {
	ui := review_render_try_window(t)
	if ui == nil do return
	defer review_render_done(ui)
	turns :: proc(ui: ^sk.UI) {
		for _ in 0 ..< 12 {
			sk.post(ui, Msg.Go)
			sk.wait(ui)
		}
	}
	turns(ui)
	sk.set_window_fullscreen(ui, true)
	sk.set_window_fullscreen(ui, false)
	turns(ui)
	testing.expect(t, !sk.is_window_fullscreen(ui))
	sk.set_window_fullscreen(ui, true)
	turns(ui)
	testing.expect(t, sk.is_window_fullscreen(ui))
}

// What the user closes is closed in the replay too: else a window opened again
// is still there, with what was typed in it.
@(test)
recording_has_the_windows_the_user_closed :: proc(t: ^testing.T) {
	ui := review_render_try_window(t)
	if ui == nil do return
	defer review_render_done(ui)
	path := tmp_path("skald-record-close-%d.txt", os.get_pid())
	defer os.remove(path)
	testing.expect_value(t, sk.start_recording(ui, path), "")
	win, err := sk.open_window(ui, {name = "side"})
	testing.expect_value(t, err, "")
	e: SDL.Event
	e.window = {type = .WINDOW_CLOSE_REQUESTED, windowID = SDL.GetWindowID(win.window.os.handle)}
	_ = SDL.PushEvent(&e)
	for _ in 0 ..< 12 {
		sk.post(ui, Msg.Go)
		sk.wait(ui)
	}
	testing.expect_value(t, len(sk.windows(ui)), 1)
	_, _, _ = sk.stop_recording(ui)
	data, _ := os.read_entire_file(path, context.temp_allocator)
	testing.expect_value(t, string(data), "# Recorded by skald; replay with: APP run FILE\nsize 200 150\n@side window close\n")
}

// A window that is open as the recording starts and is not used in it is not
// in the file: the replay, which starts without it, failed at once.
@(test)
recording_leaves_out_windows_not_used :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	path := tmp_path("skald-record-open-%d.txt", os.get_pid())
	defer os.remove(path)
	sk.mount(ui, sk.button("Go", Msg.Go, id = "go"))
	win, _ := sk.open_window(ui, {name = "side", size = {300, 100}})
	field := sk.mount(win, sk.input(id = "name"))
	sk.update(ui)
	sk.update(win)
	press :: proc(ui: ^sk.UI, node: sk.Node) {
		r := sk.rect(ui, node)
		at := [2]f32{r.x + r.w / 2, r.y + r.h / 2}
		sk.pointer_move(ui, at)
		sk.pointer_down(ui, at)
		sk.pointer_up(ui, at)
	}
	for used in ([]bool{false, true}) {
		testing.expect_value(t, sk.start_recording(ui, path), "")
		press(ui, sk.find(ui, "go"))
		if used {
			press(win, field)
			sk.text_input(win, "hi")
		}
		_, _, _ = sk.stop_recording(ui)
		data, _ := os.read_entire_file(path, context.temp_allocator)
		testing.expect_value(t, string(data), "# Recorded by skald; replay with: APP run FILE\nsize 400 300\nclick \"#go\"\n@side size 300 100\n@side fill \"#name\" \"hi\"\n" if used else "# Recorded by skald; replay with: APP run FILE\nsize 400 300\nclick \"#go\"\n")
	}
}

// Naming the main window changes nothing.
@(test)
main_window_closed_by_name_ends_the_run :: proc(t: ^testing.T) {
	for commands in ([]string{"window close\nexpect #a\n", "@main window close\nexpect #a\n"}) {
		ui := sk.create({quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = commands})
		defer sk.destroy(ui)
		for sk.wait(ui) do _ = sk.poll(ui)
		testing.expect_value(t, sk.run_failure(ui), "")
	}
}

// `ctl @settings COMMAND` sends COMMAND as `ctl COMMAND` does.
@(test)
ctl_commands_for_a_window_are_sent_alike :: proc(t: ^testing.T) {
	testing.expect_value(t, sk.command_line({"@side", "tree", "#a b"}), "@side tree #a b")
	testing.expect_value(t, sk.command_line({"@side", "click", "#a b"}), `@side click "#a b"`)
	for words in ([][]string{{"files", "x.txt"}, {"css", "app", "x.css"}, {"record", "x.txt"}}) {
		named := make([dynamic]string, context.temp_allocator)
		append(&named, "@side")
		append(&named, ..words)
		testing.expect_value(t, sk.command_line(named[:]), strings.concatenate({"@side ", sk.command_line(words)}, context.temp_allocator))
	}
}

@(private = "file")
press_at :: proc(ui: ^sk.UI, at: [2]f32, button := sk.Mouse_Button.Left) {
	sk.pointer_move(ui, at)
	sk.pointer_down(ui, at, button = button)
	sk.pointer_up(ui, at, button = button)
	sk.update(ui)
}

@(private = "file")
center :: proc(ui: ^sk.UI, id: string) -> [2]f32 {
	r := sk.rect(ui, sk.find(ui, id))
	return {r.x + r.w / 2, r.y + r.h / 2}
}

// What `selected_text` gives the app when its "Quote" control reports its
// Action: `how` is "button" or "menu" (a context menu's item, opened by a right
// press on the selection); the selection is a field's or a text's.
@(private = "file")
quote_through :: proc(t: ^testing.T, how: string, field: bool) -> string {
	ui := sk.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = "select #field 0 5\n" if field else "select #words 0 5\n"})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.text("Hello world, said the text", id = "words"),
		sk.input("Hello field", id = "field"),
		sk.button("Quote", Msg.Quote, id = "quote"),
		sk.menu({sk.menu_item("Quote", Msg.Quote, id = "item")}, id = "menu"),
	}))
	for sk.wait(ui) do for _ in sk.poll(ui) {}
	sk.update(ui)
	testing.expect_value(t, sk.selected_text(ui), "Hello") // selected, as the command did
	switch how {
	case "button":
		press_at(ui, center(ui, "quote"))
	case "menu":
		r := sk.rect(ui, sk.find(ui, "field" if field else "words"))
		press_at(ui, {r.x + 12, r.y + r.h / 2}, .Right) // on the selection
		opened := false
		for ev in sk.poll(ui) do if ev.kind == .Context_Menu {
			sk.open_popover_at(ui, sk.find(ui, "menu"), ev.pos)
			opened = true
		}
		testing.expect(t, opened, "a Context_Menu event")
		sk.update(ui)
		press_at(ui, center(ui, "item"))
	}
	got := "(no Action)"
	for ev in sk.poll(ui) do if _, ok := sk.action(ev, Msg); ok do got = strings.clone(sk.selected_text(ui), context.temp_allocator)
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.input("Hello field", id = "field"),
		sk.button("One", Msg.Quote, id = "one"),
		sk.button("Two", Msg.Quote, id = "two"),
		sk.input("secret", id = "password", password = true),
	}))
	field, password := sk.find(ui, "field"), sk.find(ui, "password")
	select :: proc(ui: ^sk.UI, n: sk.Node) {
		sk.focus(ui, n)
		sk.key_down(ui, .A, {sk.PRIMARY_MOD})
	}
	select(ui, field)
	sk.focus(ui, sk.find(ui, "one"))
	testing.expect_value(t, sk.selected_text(ui), "Hello field")
	sk.focus(ui, sk.find(ui, "two"))
	testing.expect_value(t, sk.selected_text(ui), "Hello field")
	sk.set_clipboard(ui, "kept")
	sk.key_down(ui, .C, {sk.PRIMARY_MOD})
	testing.expect_value(t, sk.clipboard(ui), "kept")
	sk.set_text(ui, field, "Hi")
	testing.expect(t, len(sk.selected_text(ui)) <= 2)
	select(ui, password)
	sk.focus(ui, sk.find(ui, "one"))
	testing.expect_value(t, sk.selected_text(ui), "")
	select(ui, field)
	sk.focus(ui, sk.find(ui, "one"))
	sk.remove(ui, field)
	testing.expect_value(t, sk.selected_text(ui), "")
	// The focus gone, so is what it left.
	field = sk.mount(ui, sk.input("again"))
	select(ui, field)
	sk.focus(ui, sk.find(ui, "one"))
	sk.pointer_down(ui, {790, 590})
	sk.pointer_up(ui, {790, 590})
	testing.expect_value(t, sk.selected_text(ui), "")
}

// Pressing what does not act still drops the selection, as before.
@(test)
review_selection_still_drops_elsewhere :: proc(t: ^testing.T) {
	ui := sk.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = "select #words 0 5\n"})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.text("Hello world", id = "words"), sk.input("field", id = "field"), sk.col(id = "space")}))
	sk.add_stylesheet(ui, "a.css", "#root { width: 400px; height: 300px; } #space { height: 100px; }")
	for sk.wait(ui) do for _ in sk.poll(ui) {}
	sk.update(ui)
	testing.expect_value(t, sk.selected_text(ui), "Hello")
	press_at(ui, center(ui, "space"))
	testing.expect_value(t, sk.selected_text(ui), "")
}

package gler_tests

import "core:os"
import "core:strings"
import "core:testing"
import "../gler"

// Several windows of an app (gler/windows.odin). Without a window on screen
// they run the same loop, and commands files drive them.

@(private = "file")
Msg :: enum {
	Open,
	Tools,
	Save,
	Shut,
	Late,
	Quit,
	Which,
	Posted,
}

@(private = "file")
App :: struct {
	log:    [dynamic]string,
	refuse: bool,
}

@(private = "file")
note :: proc(app: ^App, ui: ^gler.UI, what: string) {
	append(&app.log, strings.concatenate({gler.window_name(ui), ":", what}, context.temp_allocator))
}

@(private = "file")
handle :: proc(t: ^testing.T, ui: ^gler.UI, app: ^App, events: []gler.Event) {
	for ev in events {
		#partial switch ev.kind {
		case .Close_Request:
			note(app, ui, "close" if ev.source == .None else strings.concatenate({"close-", "quit" if ev.source == .Quit else "opener"}, context.temp_allocator))
			if app.refuse do gler.refuse_close(ui)
			app.refuse = false
			continue
		case .Change:
			note(app, ui, gler.get_text(ui, ev.node))
			continue
		}
		msg := gler.action(ev, Msg) or_continue
		switch msg {
		case .Open:
			win, err := gler.open_window(ui, {name = "settings", title = "Settings", size = {200, 300}})
			testing.expect_value(t, err, "")
			gler.mount(win, gler.col(children = {
				gler.input(id = "name"),
				gler.button("Save", Msg.Save, id = "ok"),
				gler.button("Tools", Msg.Tools, id = "tools"),
				gler.button("Shut", Msg.Shut, id = "shut"),
				gler.button("Late", Msg.Late, id = "late"),
			}))
		case .Tools:
			win, err := gler.open_window(ui, {name = "tools", attached = true})
			testing.expect_value(t, err, "")
			gler.mount(win, gler.button("Quit", Msg.Quit, id = "ok"))
		case .Save:
			note(app, ui, "save")
			gler.set_text(gler.main_window(ui), gler.find(gler.main_window(ui), "out"), "saved")
		case .Shut:
			note(app, ui, "shut")
			gler.close_window(ui)
		case .Late:
			gler.run_clock(ui)
			gler.after(ui, 30, Msg.Shut)
		case .Quit:
			gler.quit(ui)
		case .Which:
			note(app, ui, "which")
		case .Posted:
			note(app, ui, "posted")
		}
	}
}

// Runs `commands` on an app whose window has a button that opens another,
// returning what its handler heard from which window and the run's failure.
@(private = "file")
run :: proc(t: ^testing.T, commands: string, refuse := false) -> (log: string, failure: string) {
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands_name = "win.txt", commands = commands})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.button("Settings", Msg.Open, id = "ok"), gler.text("-", id = "out")}))
	gler.add_command(ui, "which", "", Msg.Which)
	app := App{refuse = refuse, log = make([dynamic]string, context.temp_allocator)}
	for gler.wait(ui) {
		for win in gler.windows(ui) do handle(t, win, &app, gler.poll(win))
	}
	return strings.join(app.log[:], " ", context.temp_allocator), strings.clone(gler.run_failure(ui), context.temp_allocator)
}

@(test)
windows_are_driven_by_name :: proc(t: ^testing.T) {
	log, failure := run(t, `expect --count 1 #out
click #ok
@settings fill #name "Ana"
@settings click #ok
expect #out "saved"
@settings expect #name "Ana"
expect --not #name
@main expect #ok "Settings"
windows
`)
	testing.expect_value(t, failure, "")
	testing.expect_value(t, log, "settings:Ana settings:save")
	_, failure = run(t, "@settings click #ok\n")
	testing.expect_value(t, failure, "win.txt:1: @settings click #ok: no window named 'settings' (`windows` lists them)")
}

@(test)
closing_a_window_asks_it_first :: proc(t: ^testing.T) {
	// Refused, then not: only that window goes, and its name is free again.
	log, failure := run(t, `click #ok
@settings window close
@settings expect #name
@settings window close
expect #ok
click #ok
@settings expect #name ""
@settings click #shut
click #ok
`, refuse = true)
	testing.expect_value(t, failure, "")
	testing.expect_value(t, log, "settings:close settings:close settings:shut")

	// The main window's closing ends the app, whatever is open.
	log, failure = run(t, "click #ok\nwindow close\nexpect #ok\n")
	testing.expect_value(t, log, "main:close settings:close-quit")
	testing.expect_value(t, failure, "")
}

@(test)
attached_windows_close_with_their_opener :: proc(t: ^testing.T) {
	_, failure := run(t, `click #ok
@settings click #tools
@tools expect #ok "Quit"
@settings click #shut
@tools expect #ok
`)
	testing.expect_value(t, failure, "win.txt:5: @tools expect #ok: no window named 'tools' (`windows` lists them)")
	// quit from any window ends the app.
	_, failure = run(t, "click #ok\n@settings click #tools\n@tools click #ok\n")
	testing.expect_value(t, failure, "")
}

@(test)
waiting_on_a_window_that_closes_fails :: proc(t: ^testing.T) {
	log, failure := run(t, "click #ok\n@settings click #late\n@settings wait --timeout 60 #never\n")
	testing.expect_value(t, failure, "win.txt:3: @settings wait --timeout 60 #never: the window 'settings' closed")
	testing.expect_value(t, log, "settings:shut")
}

@(test)
nodes_belong_to_their_window :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	mine := gler.mount(ui, gler.input("main", id = "x"))
	win, err := gler.open_window(ui, {})
	testing.expect_value(t, err, "")
	theirs := gler.mount(win, gler.input("other", id = "x"))
	testing.expect_value(t, mine.index, theirs.index)
	testing.expect(t, gler.is_valid(ui, mine) && gler.is_valid(win, theirs), "each in its own")
	testing.expect(t, !gler.is_valid(win, mine) && !gler.is_valid(ui, theirs), "stale in the other")
	// Focus is each window's own.
	gler.focus(ui, mine)
	gler.focus(win, theirs)
	gler.update(ui)
	gler.update(win)
	a, _ := gler.focused(ui)
	b, _ := gler.focused(win)
	testing.expect(t, a == mine && b == theirs)
}

@(test)
windows_have_names_and_an_order :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	a, _ := gler.open_window(ui, {})
	b, _ := gler.open_window(a, {name = "b"}) // from any window
	testing.expect_value(t, gler.window_name(a), "w2")
	testing.expect(t, gler.main_window(b) == ui)
	list := gler.windows(b)
	testing.expect(t, len(list) == 3 && list[0] == ui && list[1] == a && list[2] == b)
	c, err := gler.open_window(ui, {name = "b"})
	testing.expect(t, c == nil && err == `a window named "b" is open`, err)
	c, err = gler.open_window(ui, {name = "two words"})
	testing.expect(t, c == nil && err == `a window's name is one word, not "two words"`, err)
	gler.close_window(b)
	_, open := gler.find_window(ui, "b")
	testing.expect(t, !open, "a closing window is not found")
	c, err = gler.open_window(ui, {name = "b"}) // while the old one is still there
	testing.expect_value(t, err, "")
	found, _ := gler.find_window(ui, "b")
	testing.expect(t, found == c)
}

@(test)
windows_share_the_clock_and_the_clipboard :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	win, _ := gler.open_window(ui, {})
	gler.add_stylesheet(win, "a.css", "#x { width: 10px; transition: width 1s linear; } #x.on { width: 110px; }")
	x := gler.mount(win, gler.col(id = "x"))
	gler.update(win)
	gler.step_clock(ui, 40)
	testing.expect_value(t, gler.clock_ms(win), 40)
	gler.set_class(win, x, "on", true)
	gler.update(win)
	gler.settle_clock(ui) // the main window's clock waits for the other's transition
	gler.update(win)
	testing.expect_value(t, gler.clock_ms(ui), 1040)
	testing.expect_value(t, gler.rect(win, x).w, 110)
	gler.set_clipboard(win, "copied")
	testing.expect_value(t, gler.clipboard(ui), "copied")
}

@(test)
posts_reach_the_window_they_are_for :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	win, _ := gler.open_window(ui, {})
	gone, _ := gler.open_window(ui, {})
	gler.post(win, Msg.Posted, 7)
	gler.post(gone, Msg.Posted, 8)
	gler.post(ui, Msg.Posted, 9)
	gler.destroy(gone)
	gler.update(ui)
	gler.update(win)
	mine, theirs := gler.poll(ui), gler.poll(win)
	testing.expect(t, len(mine) == 1 && mine[0].action.data == 9)
	testing.expect(t, len(theirs) == 1 && theirs[0].action.data == 7)
}

@(test)
recording_names_the_window :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	path := tmp_path("gler-windows-record-%d.txt", os.get_pid())
	defer os.remove(path)
	gler.mount(ui, gler.button("Go", Msg.Save, id = "go"))
	testing.expect_value(t, gler.start_recording(ui, path), "")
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
	press(ui, gler.find(ui, "go"))
	press(win, field)
	gler.text_input(win, "hi")
	press(ui, gler.find(ui, "go"))
	_, _, err := gler.stop_recording(ui)
	testing.expect_value(t, err, "")
	data, _ := os.read_entire_file(path, context.temp_allocator)
	testing.expect_value(t, string(data), "# Recorded by gler; replay with: APP run FILE\nsize 400 300\nclick \"#go\"\n@side fill \"#name\" \"hi\"\nclick \"#go\"\n")
}

@(test)
window_state_without_a_window :: proc(t: ^testing.T) {
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, placement = {size = {500, 320}, maximized = true}})
	defer gler.destroy(ui)
	testing.expect(t, gler.is_window_maximized(ui) && gler.window_size(ui) == {500, 320})
	gler.set_window_maximized(ui, false)
	gler.add_stylesheet(ui, "a.css", "#x { width: 10px; } @media (display-mode: fullscreen) { #x { width: 20px; } }")
	x := gler.mount(ui, gler.col(id = "x"))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, x).w, 10)
	gler.set_window_fullscreen(ui)
	gler.set_window_size(ui, {1920, 1080}) // as a screen would give it
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, x).w, 20)
	testing.expect_value(t, gler.window_placement(ui), gler.Placement{size = {500, 320}, fullscreen = true})
	gler.hide_window(ui)
	testing.expect(t, gler.is_window_hidden(ui))
	gler.focus_window(ui) // shows it
	testing.expect(t, !gler.is_window_hidden(ui))
	testing.expect_value(t, gler.set_window_icon(ui, "nothing.png"), `no image "nothing.png"`)

	fixed, _ := gler.open_window(ui, {fixed_size = true, size = {200, 100}, placement = {size = {900, 900}, maximized = true}})
	testing.expect(t, !gler.is_window_maximized(fixed) && gler.window_size(fixed) == {200, 100}, "a fixed window keeps its size")
	gler.set_window_maximized(fixed)
	testing.expect(t, !gler.is_window_maximized(fixed))
}

// What a user left behind does not change what a commands file shows.
@(test)
driven_runs_ignore_the_placement :: proc(t: ^testing.T) {
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, commands = "tree\n", placement = {size = {900, 700}, maximized = true}})
	defer gler.destroy(ui)
	testing.expect(t, gler.window_size(ui) == {400, 300} && !gler.is_window_maximized(ui))
	win, _ := gler.open_window(ui, {size = {200, 100}, placement = {size = {900, 700}}})
	testing.expect(t, gler.window_size(win) == {200, 100})
}

// Closing a window asks those that go with it too, once it agreed; one that
// refuses keeps them all.
@(test)
windows_that_go_along_are_asked :: proc(t: ^testing.T) {
	Asked :: struct {
		log: [dynamic]string,
	}
	// Has the close events handled, `refuse` named as the window that does.
	settle :: proc(ui: ^gler.UI, a: ^Asked, refuse := "") -> string {
		clear(&a.log)
		ui.exit_on_failure = false
		for gler.wait(ui) {
			for w in gler.windows(ui) do for ev in gler.poll(w) do if ev.kind == .Close_Request {
				append(&a.log, strings.concatenate({gler.window_name(w), " " if ev.source == .None else "+"}, context.temp_allocator))
				if gler.window_name(w) == refuse do gler.refuse_close(w)
			}
		}
		return strings.trim_space(strings.concatenate(a.log[:], context.temp_allocator))
	}
	a := Asked{log = make([dynamic]string, context.temp_allocator)}
	names :: proc(ui: ^gler.UI) -> string {
		list := make([dynamic]string, context.temp_allocator)
		for w in gler.windows(ui) do append(&list, gler.window_name(w))
		return strings.join(list[:], " ", context.temp_allocator)
	}
	ui := new_ui()
	defer gler.destroy(ui)
	doc, _ := gler.open_window(ui, {name = "doc"})
	tools, _ := gler.open_window(doc, {name = "tools", attached = true})
	_, _ = gler.open_window(tools, {name = "color", attached = true})
	_, _ = gler.open_window(doc, {name = "other"}) // not attached: it stays
	opener, has := gler.window_opener(tools)
	testing.expect(t, has && opener == doc)

	gler.ask_to_close(doc)
	testing.expect_value(t, settle(ui, &a, "doc"), "doc") // the others are not even asked
	testing.expect_value(t, names(ui), "main doc tools color other")
	gler.ask_to_close(doc)
	testing.expect_value(t, settle(ui, &a, "color"), "doc tools+color+")
	testing.expect_value(t, names(ui), "main doc tools color other")
	testing.expect(t, !doc.quit && doc.closing == nil && tools.closing == nil)
	gler.ask_to_close(doc)
	testing.expect_value(t, settle(ui, &a), "doc tools+color+")
	testing.expect_value(t, names(ui), "main other")
	// The app's end asks every window, too.
	gler.ask_to_quit(ui)
	testing.expect_value(t, settle(ui, &a, "other"), "main+other+")
	testing.expect(t, !ui.quit)
	gler.ask_to_quit(ui)
	testing.expect_value(t, settle(ui, &a), "main+other+")
	testing.expect(t, ui.quit)
}

@(test)
app_commands_work_in_every_window :: proc(t: ^testing.T) {
	log, failure := run(t, "click #ok\n@settings which\nwhich\n@settings nothing\n")
	testing.expect_value(t, log, "settings:which main:which")
	testing.expect(t, strings.contains(failure, "unknown command 'nothing'"), failure)
}

@(test)
windows_carry_the_apps_data :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	n := 7
	win, _ := gler.open_window(ui, {data = &n})
	testing.expect(t, gler.window_data(win) == &n && gler.window_data(ui) == nil)
	testing.expect_value(t, gler.window_scale(win), 1)
	_, has := gler.window_opener(ui)
	testing.expect(t, !has)
}

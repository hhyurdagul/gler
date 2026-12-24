package skald_tests

import "core:os"
import "core:strings"
import "core:testing"
import sk "../skald"

// Several windows of an app (skald/windows.odin). Without a window on screen
// they run the same loop, and commands files drive them.

@(private = "file")
Msg :: enum {
	Open,
	Tools,
	Save,
	Shut,
	Late,
	Quit,
	Posted,
}

@(private = "file")
App :: struct {
	log:    [dynamic]string,
	refuse: bool,
}

@(private = "file")
note :: proc(app: ^App, ui: ^sk.UI, what: string) {
	append(&app.log, strings.concatenate({sk.window_name(ui), ":", what}, context.temp_allocator))
}

@(private = "file")
handle :: proc(t: ^testing.T, ui: ^sk.UI, app: ^App, events: []sk.Event) {
	for ev in events {
		#partial switch ev.kind {
		case .Close_Request:
			note(app, ui, "close")
			if app.refuse do sk.refuse_close(ui)
			app.refuse = false
			continue
		case .Change:
			note(app, ui, sk.get_text(ui, ev.node))
			continue
		}
		msg := sk.action(ev, Msg) or_continue
		switch msg {
		case .Open:
			win, err := sk.open_window(ui, {name = "settings", title = "Settings", size = {200, 300}})
			testing.expect_value(t, err, "")
			sk.mount(win, sk.col(children = {
				sk.input(id = "name"),
				sk.button("Save", Msg.Save, id = "ok"),
				sk.button("Tools", Msg.Tools, id = "tools"),
				sk.button("Shut", Msg.Shut, id = "shut"),
				sk.button("Late", Msg.Late, id = "late"),
			}))
		case .Tools:
			win, err := sk.open_window(ui, {name = "tools", attached = true})
			testing.expect_value(t, err, "")
			sk.mount(win, sk.button("Quit", Msg.Quit, id = "ok"))
		case .Save:
			note(app, ui, "save")
			sk.set_text(sk.main_window(ui), sk.find(sk.main_window(ui), "out"), "saved")
		case .Shut:
			note(app, ui, "shut")
			sk.close_window(ui)
		case .Late:
			sk.run_clock(ui)
			sk.after(ui, 30, Msg.Shut)
		case .Quit:
			sk.request_quit(ui)
		case .Posted:
			note(app, ui, "posted")
		}
	}
}

// Runs `commands` on an app whose window has a button that opens another,
// returning what its handler heard from which window and the run's failure.
@(private = "file")
run :: proc(t: ^testing.T, commands: string, refuse := false) -> (log: string, failure: string) {
	ui := sk.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands_name = "win.txt", commands = commands})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.button("Settings", Msg.Open, id = "ok"), sk.text("-", id = "out")}))
	app := App{refuse = refuse, log = make([dynamic]string, context.temp_allocator)}
	for sk.wait(ui) {
		for win in sk.windows(ui) do handle(t, win, &app, sk.poll(win))
	}
	return strings.join(app.log[:], " ", context.temp_allocator), strings.clone(sk.run_failure(ui), context.temp_allocator)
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
	testing.expect_value(t, log, "main:close")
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
	// request_quit from any window ends the app.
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
	defer sk.destroy(ui)
	mine := sk.mount(ui, sk.input("main", id = "x"))
	win, err := sk.open_window(ui, {})
	testing.expect_value(t, err, "")
	theirs := sk.mount(win, sk.input("other", id = "x"))
	testing.expect_value(t, mine.index, theirs.index)
	testing.expect(t, sk.valid(ui, mine) && sk.valid(win, theirs), "each in its own")
	testing.expect(t, !sk.valid(win, mine) && !sk.valid(ui, theirs), "stale in the other")
	// Focus is each window's own.
	sk.focus(ui, mine)
	sk.focus(win, theirs)
	sk.update(ui)
	sk.update(win)
	a, _ := sk.focused(ui)
	b, _ := sk.focused(win)
	testing.expect(t, a == mine && b == theirs)
}

@(test)
windows_have_names_and_an_order :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	a, _ := sk.open_window(ui, {})
	b, _ := sk.open_window(a, {name = "b"}) // from any window
	testing.expect_value(t, sk.window_name(a), "w2")
	testing.expect(t, sk.main_window(b) == ui)
	list := sk.windows(b)
	testing.expect(t, len(list) == 3 && list[0] == ui && list[1] == a && list[2] == b)
	c, err := sk.open_window(ui, {name = "b"})
	testing.expect(t, c == nil && err == `a window named "b" is open`, err)
	c, err = sk.open_window(ui, {name = "two words"})
	testing.expect(t, c == nil && err == `a window's name is one word, not "two words"`, err)
	sk.close_window(b)
	_, open := sk.find_window(ui, "b")
	testing.expect(t, !open, "a closing window is not found")
	c, err = sk.open_window(ui, {name = "b"}) // while the old one is still there
	testing.expect_value(t, err, "")
	found, _ := sk.find_window(ui, "b")
	testing.expect(t, found == c)
}

@(test)
windows_share_the_clock_and_the_clipboard :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	win, _ := sk.open_window(ui, {})
	sk.add_stylesheet(win, "a.css", "#x { width: 10px; transition: width 1s linear; } #x.on { width: 110px; }")
	x := sk.mount(win, sk.col(id = "x"))
	sk.update(win)
	sk.step_clock(ui, 40)
	testing.expect_value(t, sk.clock_ms(win), 40)
	sk.set_class(win, x, "on", true)
	sk.update(win)
	sk.settle_clock(ui) // the main window's clock waits for the other's transition
	sk.update(win)
	testing.expect_value(t, sk.clock_ms(ui), 1040)
	testing.expect_value(t, sk.rect(win, x).w, 110)
	sk.set_clipboard(win, "copied")
	testing.expect_value(t, sk.clipboard(ui), "copied")
}

@(test)
posts_reach_the_window_they_are_for :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	win, _ := sk.open_window(ui, {})
	gone, _ := sk.open_window(ui, {})
	sk.post(win, Msg.Posted, 7)
	sk.post(gone, Msg.Posted, 8)
	sk.post(ui, Msg.Posted, 9)
	sk.destroy(gone)
	sk.update(ui)
	sk.update(win)
	mine, theirs := sk.poll(ui), sk.poll(win)
	testing.expect(t, len(mine) == 1 && mine[0].action.data == 9)
	testing.expect(t, len(theirs) == 1 && theirs[0].action.data == 7)
}

@(test)
recording_names_the_window :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	path := tmp_path("skald-windows-record-%d.txt", os.get_pid())
	defer os.remove(path)
	sk.mount(ui, sk.button("Go", Msg.Save, id = "go"))
	testing.expect_value(t, sk.start_recording(ui, path), "")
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
	press(ui, sk.find(ui, "go"))
	press(win, field)
	sk.text_input(win, "hi")
	press(ui, sk.find(ui, "go"))
	_, _, err := sk.stop_recording(ui)
	testing.expect_value(t, err, "")
	data, _ := os.read_entire_file(path, context.temp_allocator)
	testing.expect_value(t, string(data), "# Recorded by skald; replay with: APP run FILE\nsize 400 300\nclick \"#go\"\n@side fill \"#name\" \"hi\"\nclick \"#go\"\n")
}

@(test)
window_state_without_a_window :: proc(t: ^testing.T) {
	ui := sk.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, placement = {size = {500, 320}, maximized = true}})
	defer sk.destroy(ui)
	testing.expect(t, sk.is_maximized(ui) && sk.window_size(ui) == {500, 320})
	sk.set_maximized(ui, false)
	sk.add_stylesheet(ui, "a.css", "#x { width: 10px; } @media (display-mode: fullscreen) { #x { width: 20px; } }")
	x := sk.mount(ui, sk.col(id = "x"))
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, x).w, 10)
	sk.set_fullscreen(ui)
	sk.set_window_size(ui, {1920, 1080}) // as a screen would give it
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, x).w, 20)
	testing.expect_value(t, sk.window_placement(ui), sk.Placement{size = {500, 320}, fullscreen = true})
	sk.hide_window(ui)
	testing.expect(t, sk.is_window_hidden(ui))
	sk.focus_window(ui) // shows it
	testing.expect(t, !sk.is_window_hidden(ui))
	testing.expect_value(t, sk.set_window_icon(ui, "nothing.png"), `no image "nothing.png"`)

	fixed, _ := sk.open_window(ui, {fixed_size = true, size = {200, 100}, placement = {size = {900, 900}, maximized = true}})
	testing.expect(t, !sk.is_maximized(fixed) && sk.window_size(fixed) == {200, 100}, "a fixed window keeps its size")
	sk.set_maximized(fixed)
	testing.expect(t, !sk.is_maximized(fixed))
}

// What a user left behind does not change what a commands file shows.
@(test)
driven_runs_ignore_the_placement :: proc(t: ^testing.T) {
	ui := sk.create({size = {400, 300}, quiet = true, ignore_args = true, commands = "tree\n", placement = {size = {900, 700}, maximized = true}})
	defer sk.destroy(ui)
	testing.expect(t, sk.window_size(ui) == {400, 300} && !sk.is_maximized(ui))
	win, _ := sk.open_window(ui, {size = {200, 100}, placement = {size = {900, 700}}})
	testing.expect(t, sk.window_size(win) == {200, 100})
}

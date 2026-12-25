package gler_tests

import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "core:testing"
import "../gler"

@(private = "file")
FORM_CSS :: `
#root { flex: 1; align-items: flex-start; gap: 8px; padding: 8px }
#name { width: 160px }
#note { height: 30px }
`

@(private = "file")
form_ui :: proc(commands := "", commands_name := "") -> ^gler.UI {
	ui := gler.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, commands = commands, commands_name = commands_name})
	gler.add_stylesheet(ui, "app.css", FORM_CSS)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.input(id = "name", placeholder = "Name"),
		gler.button("Save", Msg.Inc, id = "save"),
		gler.text("Some note text", id = "note"),
		gler.row(children = {gler.button("Other", Msg.Dec)}),
	}))
	gler.update(ui)
	return ui
}

// Typing as a keyboard does: the key, then the character it types.
@(private = "file")
keyboard_type :: proc(ui: ^gler.UI, text: string) {
	for ch in text {
		key, _, _ := gler.parse_key(fmt.tprintf("%c", ch | 0x20))
		gler.key_down(ui, key, {.Shift} if ch >= 'A' && ch <= 'Z' else {})
		gler.text_input(ui, fmt.tprintf("%c", ch))
	}
}

@(test)
recording_turns_input_into_a_replayable_commands_file :: proc(t: ^testing.T) {
	path := tmp_path("gler-record-%d.txt", os.get_pid())
	defer os.remove(path)

	ui := form_ui()
	testing.expect_value(t, gler.start_recording(ui, path), "")
	gler.click(ui, gler.find(ui, "name"))
	keyboard_type(ui, "Ada")
	gler.key_down(ui, .Backspace)
	keyboard_type(ui, "a")
	gler.key_down(ui, .Tab)
	gler.key_down(ui, .Enter)
	note := gler.rect(ui, gler.find(ui, "note"))
	gler.pointer_down(ui, {note.x + 2, note.y + 8})                     // drag-select the note
	gler.pointer_up(ui, {note.x + 40, note.y + 8})
	selected: string // "selection=A-B" in characters, as the tree shows it
	for n in gler.take_snapshot(ui, context.temp_allocator) do if n.key == "#note" do selected = n.caret
	gler.pointer_wheel(ui, {50, 50}, {0, 40})                          // nothing scrolls, still input
	gler.pointer_wheel(ui, {50, 50}, {0, 40})
	gler.click(ui, gler.children(ui, gler.children(ui, gler.find(ui, "root"))[3])[0]) // no id: a key path
	_, n, _ := gler.stop_recording(ui)
	clicks := 0
	for ev in gler.poll(ui) do if ev.kind == .Action do clicks += 1
	gler.destroy(ui)

	data, err := os.read_entire_file(path, context.temp_allocator)
	testing.expect_value(t, err, nil)
	sel_args, _ := strings.replace(strings.trim_prefix(selected, "selection="), "-", " ", 1, context.temp_allocator)
	want := fmt.tprintf(`# Recorded by gler; replay with: APP run FILE
size 300 200
fill "#name" "Ada"
key backspace
type "a"
key tab enter
select "#note" %s
wheel 50 50 0 80
click "#root/row[0]/button[0]"
`, sel_args)
	testing.expect(t, strings.has_prefix(selected, "selection="), "the drag selected the note's text")
	testing.expect_value(t, string(data), want)
	testing.expect_value(t, n, 8) // the first is the window size

	// Replaying the file does the same: same value, same two button presses.
	replay := form_ui(string(data), "replay.txt")
	defer gler.destroy(replay)
	replayed := 0
	for gler.wait(replay) do for ev in gler.poll(replay) do if ev.kind == .Action do replayed += 1
	testing.expect_value(t, gler.run_failure(replay), "")
	testing.expect_value(t, gler.get_text(replay, gler.find(replay, "name")), "Ada")
	testing.expect_value(t, replayed, clicks)
	testing.expect_value(t, clicks, 2)
}

@(test)
recording_keeps_commands_as_sent :: proc(t: ^testing.T) {
	path := tmp_path("gler-record-cmd-%d.txt", os.get_pid())
	defer os.remove(path)
	commands := fmt.tprintf(`record %s
fill #name "Bob \"B\""
expect #name "Bob \"B\""
click "#root/button[0]"
tree
record stop
record stop
`, path)
	ui := form_ui(commands, "cmds.txt")
	defer gler.destroy(ui)
	for gler.wait(ui) do _ = gler.poll(ui)
	testing.expect_value(t, gler.run_failure(ui), "cmds.txt:7: record stop: not recording")
	data, _ := os.read_entire_file(path, context.temp_allocator)
	// fill's own keys and text are not recorded again; expect and tree are not input.
	lines := strings.split_lines(strings.trim_space(string(data)), context.temp_allocator)
	testing.expect_value(t, len(lines), 4)
	if len(lines) == 4 {
		testing.expect_value(t, lines[2], `fill #name "Bob \"B\""`)
		testing.expect_value(t, lines[3], `click "#root/button[0]"`)
	}
}

@(test)
node_keys_work_as_selectors :: proc(t: ^testing.T) {
	ui := form_ui(`click "#root/row[0]/button[0]"
expect "#root/text[0]" "Some note text"
expect window
click "#root/row[3]"
`, "keys.txt")
	defer gler.destroy(ui)
	decs := 0
	for gler.wait(ui) {
		for ev in gler.poll(ui) {
			msg, ok := gler.action(ev, Msg)
			if ok && msg == .Dec do decs += 1
		}
	}
	testing.expect_value(t, decs, 1)
	testing.expect_value(t, gler.run_failure(ui), `keys.txt:4: click "#root/row[3]": no node matches '#root/row[3]'`)
}

// The file stops taking writes (a full disk): the recording must say so
// instead of reporting commands it never wrote.
@(test)
recording_reports_a_failing_file :: proc(t: ^testing.T) {
	if ODIN_OS != .Linux do return // needs /dev/full
	path := tmp_path("gler-record-full-%d.txt", os.get_pid())
	defer os.remove(path)
	ui := form_ui()
	defer gler.destroy(ui)
	testing.expect_value(t, gler.start_recording(ui, path), "")
	gler.click(ui, gler.find(ui, "name"))
	gler.key_down(ui, .Escape) // the click is written (a next click could have made it a double click)
	// /dev/full refuses every write.
	full, err_open := os.open("/dev/full", {.Write})
	testing.expect_value(t, err_open, nil)
	_ = os.close(ui.recording.file)
	ui.recording.file = full
	gler.click(ui, gler.find(ui, "save"))
	gler.click(ui, gler.find(ui, "name"))
	_, n, err := gler.stop_recording(ui)
	testing.expect(t, err != "", "the lost writes must be reported")
	// Only lines that were written whole count: size and the first click.
	testing.expect_value(t, n, 2)
}

@(test)
recording_to_an_unwritable_file_fails_at_start :: proc(t: ^testing.T) {
	if ODIN_OS != .Linux do return
	ui := form_ui()
	defer gler.destroy(ui)
	testing.expect(t, gler.start_recording(ui, "/dev/full") != "")
	testing.expect(t, ui.recording == nil)
}

@(private = "file")
drag_ui :: proc(commands := "", name := "") -> ^gler.UI {
	ui := gler.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = commands, commands_name = name})
	gler.add_stylesheet(ui, "drag.css", `#root { align-items: flex-start; padding: 20px } #vol { width: 200px; height: 30px }`)
	gler.mount(ui, gler.col(id = "root", children = {gler.slider(0, id = "vol")}))
	gler.update(ui)
	return ui
}

// A slider dragged with the mouse is recorded as `down` and `up`; replaying
// the file puts the slider where the drag ended (the release used to find no
// drag left to finish).
@(test)
recorded_slider_drag_replays_to_where_it_ended :: proc(t: ^testing.T) {
	path := tmp_path("gler-record-drag-%d.txt", os.get_pid())
	defer os.remove(path)
	ui := drag_ui()
	testing.expect_value(t, gler.start_recording(ui, path), "")
	gler.pointer_down(ui, {30, 30})
	gler.pointer_move(ui, {100, 30})
	gler.pointer_move(ui, {170, 30})
	gler.pointer_up(ui, {170, 30})
	dragged := gler.slider_value(ui, gler.find(ui, "vol"))
	gler.stop_recording(ui)
	gler.destroy(ui)
	testing.expect(t, dragged > 60, "the drag moved the slider")

	data, err := os.read_entire_file(path, context.temp_allocator)
	testing.expect_value(t, err, nil)
	replay := drag_ui(string(data), "replay.txt")
	defer gler.destroy(replay)
	for gler.wait(replay) do _ = gler.poll(replay)
	testing.expect_value(t, gler.run_failure(replay), "")
	testing.expect_value(t, gler.slider_value(replay, gler.find(replay, "vol")), dragged)
}

// Presses where the point matters are recorded by the point, not as a
// click at the center: a slider pressed near its end, a caret placed in a
// field's text, a clickable box pressed beside the button its center holds.
// The replay gets the same value, caret and action.
@(test)
recording_keeps_the_point_where_it_matters :: proc(t: ^testing.T) {
	path := tmp_path("gler-record-point-%d.txt", os.get_pid())
	defer os.remove(path)
	CSS :: `
#root { flex: 1; align-items: flex-start; gap: 8px; padding: 8px }
#vol { width: 200px }
#name { width: 200px }
#box { width: 200px; height: 40px; flex-direction: row; justify-content: center; align-items: center }
#inner { width: 40px; height: 24px }
`
	build :: proc(commands, commands_name: string) -> ^gler.UI {
		ui := gler.create({size = {300, 240}, quiet = true, ignore_args = true, no_window = true, commands = commands, commands_name = commands_name})
		gler.add_stylesheet(ui, "app.css", CSS)
		gler.mount(ui, gler.col(id = "root", children = {
			gler.slider(0, 0, 100, 1, id = "vol"),
			gler.input("hello world", id = "name"),
			gler.clickable(gler.row(id = "box", children = {gler.button("in", Msg.Dec, id = "inner")}), Msg.Inc),
		}))
		gler.update(ui)
		return ui
	}
	ui := build("", "")
	testing.expect_value(t, gler.start_recording(ui, path), "")
	v := gler.rect(ui, gler.find(ui, "vol"))
	gler.pointer_down(ui, {v.x + v.w * 0.9, v.y + v.h / 2})
	gler.pointer_up(ui, {v.x + v.w * 0.9, v.y + v.h / 2})
	n := gler.rect(ui, gler.find(ui, "name"))
	gler.pointer_down(ui, {n.x + 8, n.y + n.h / 2})
	gler.pointer_up(ui, {n.x + 8, n.y + n.h / 2})
	gler.text_input(ui, "X")
	b := gler.rect(ui, gler.find(ui, "box"))
	gler.pointer_down(ui, {b.x + 10, b.y + b.h / 2})
	gler.pointer_up(ui, {b.x + 10, b.y + b.h / 2})
	actions := make([dynamic]int, context.temp_allocator)
	for ev in gler.poll(ui) do if msg, ok := gler.action(ev, Msg); ok do append(&actions, int(msg))
	value, text := gler.slider_value(ui, gler.find(ui, "vol")), strings.clone(gler.get_text(ui, gler.find(ui, "name")), context.temp_allocator)
	gler.stop_recording(ui)
	gler.destroy(ui)
	testing.expect(t, value > 80)

	data, err := os.read_entire_file(path, context.temp_allocator)
	testing.expect_value(t, err, nil)
	replay := build(string(data), "replay.txt")
	defer gler.destroy(replay)
	replayed := make([dynamic]int, context.temp_allocator)
	for gler.wait(replay) do for ev in gler.poll(replay) do if msg, ok := gler.action(ev, Msg); ok do append(&replayed, int(msg))
	testing.expectf(t, gler.run_failure(replay) == "", "%s\n%s", gler.run_failure(replay), string(data))
	testing.expectf(t, gler.slider_value(replay, gler.find(replay, "vol")) == value, "slider %v, recorded %v:\n%s", gler.slider_value(replay, gler.find(replay, "vol")), value, string(data))
	testing.expectf(t, gler.get_text(replay, gler.find(replay, "name")) == text, "text %q, recorded %q:\n%s", gler.get_text(replay, gler.find(replay, "name")), text, string(data))
	testing.expectf(t, slice_equal(replayed[:], actions[:]), "actions %v, recorded %v:\n%s", replayed, actions, string(data))
}

@(private = "file")
slice_equal :: proc(a, b: []int) -> bool {
	if len(a) != len(b) do return false
	for x, k in a do if x != b[k] do return false
	return true
}

// A recording made in a window with Gler's title bar replays in `APP run`,
// which has none: keys of nodes without ids leave the bar out, points and
// the size are the app's (the bar's height off), presses on the bar are not
// recorded. (The bar is made by hand here, under ids of its own, since the
// window's are reserved: tests open no window.)
@(test)
recording_with_a_title_bar_replays_without_one :: proc(t: ^testing.T) {
	path := tmp_path("gler-record-bar-%d.txt", os.get_pid())
	defer os.remove(path)
	CSS :: `
#bar { height: 30px; flex-shrink: 0 }
#app { flex: 1; padding: 8px; gap: 8px; align-items: flex-start }
#list { height: 60px; width: 150px; overflow: auto; flex-shrink: 0 }
.item { height: 30px; flex-shrink: 0 }
`
	app :: proc(ui: ^gler.UI) {
		gler.mount(ui, gler.col(id = "app", children = {
			gler.row(children = {gler.button("Go", Msg.Inc)}),
			gler.col(id = "list", children = {gler.col(class = "item"), gler.col(class = "item"), gler.col(class = "item"), gler.col(class = "item")}),
		}))
	}
	ui := gler.create({size = {300, 230}, quiet = true, ignore_args = true, no_window = true})
	gler.add_stylesheet(ui, "app.css", CSS)
	bar := gler.mount(ui, gler.row(id = "bar", children = {gler.button("x", Msg.Dec, id = "bar-close")}))
	ui.titlebar = bar
	app(ui)
	gler.update(ui)
	testing.expect_value(t, gler.start_recording(ui, path), "")
	go := gler.children(ui, gler.children(ui, gler.find(ui, "app"))[0])[0]
	gler.click(ui, go)
	gler.click(ui, gler.find(ui, "bar-close")) // chrome: not recorded
	l := gler.rect(ui, gler.find(ui, "list"))
	gler.pointer_wheel(ui, {l.x + 10, l.y + 10}, {0, 40})
	scrolled := gler.scroll_offset(ui, gler.find(ui, "list"))
	gler.stop_recording(ui)
	gler.destroy(ui)

	data, err := os.read_entire_file(path, context.temp_allocator)
	testing.expect_value(t, err, nil)
	text := string(data)
	testing.expectf(t, strings.contains(text, "size 300 200\n"), "%s", text)
	testing.expectf(t, strings.contains(text, `click "#app/row[0]/button[0]"`), "%s", text)
	testing.expectf(t, !strings.contains(text, "bar-close"), "%s", text)

	replay := gler.create({size = {300, 230}, quiet = true, ignore_args = true, no_window = true, commands = text, commands_name = "replay.txt"})
	defer gler.destroy(replay)
	gler.add_stylesheet(replay, "app.css", CSS)
	app(replay)
	incs, decs := 0, 0
	for gler.wait(replay) do for ev in gler.poll(replay) {
		if msg, ok := gler.action(ev, Msg); ok {
			if msg == .Inc do incs += 1
			if msg == .Dec do decs += 1
		}
	}
	testing.expectf(t, gler.run_failure(replay) == "", "%s\n%s", gler.run_failure(replay), text)
	testing.expect_value(t, incs, 1)
	testing.expect_value(t, decs, 0)
	testing.expect_value(t, gler.scroll_offset(replay, gler.find(replay, "list")), scrolled)
}

// Ids of every allowed kind (letters, digits, '-', '_', non-ASCII) key their
// nodes and the nodes without ids below them: every button's key, as the
// tree shows it, clicks that button.
@(test)
every_node_key_resolves_to_its_node :: proc(t: ^testing.T) {
	build :: proc(commands: string) -> ^gler.UI {
		ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = commands, commands_name = "keys.txt"})
		gler.mount(ui, gler.row(children = {
			gler.col(id = "panel", children = {gler.button("a", Msg.Inc, data = 1), gler.button("b", Msg.Inc, data = 2)}),
			gler.col(id = "Panel_2-x", children = {gler.button("c", Msg.Inc, data = 3)}),
			gler.col(id = "ünïcode", children = {gler.row(children = {gler.button("d", Msg.Inc, data = 4)})}),
			gler.button("e", Msg.Inc, data = 5, id = "9lives"),
		}))
		gler.update(ui)
		return ui
	}
	ui := build("")
	tree := gler.snapshot_text(ui, context.temp_allocator)
	gler.destroy(ui)
	b := strings.builder_make(context.temp_allocator)
	for line in strings.split_lines(tree, context.temp_allocator) {
		l := strings.trim_space(line)
		if !strings.has_prefix(l, "button ") do continue
		key := strings.fields(l, context.temp_allocator)[1]
		fmt.sbprintf(&b, "click \"%s\"\n", key)
	}
	replay := build(strings.to_string(b))
	defer gler.destroy(replay)
	got := make([dynamic]int, context.temp_allocator)
	for gler.wait(replay) do for ev in gler.poll(replay) do if _, ok := gler.action(ev, Msg); ok do append(&got, ev.action.data)
	testing.expectf(t, gler.run_failure(replay) == "", "%s\n%s", gler.run_failure(replay), strings.to_string(b))
	testing.expectf(t, slice_equal(got[:], {1, 2, 3, 4, 5}), "clicked %v:\n%s", got, strings.to_string(b))
}

// AltGr reports Ctrl+Alt on Windows: a Ctrl+Alt key whose text follows
// typed that text. It is no Key event for the app and is recorded once, as
// the text; a Ctrl+Alt key that types nothing stays a shortcut, also when
// typing follows later.
@(test)
altgr_typing_is_text_not_a_shortcut :: proc(t: ^testing.T) {
	if ODIN_OS == .Darwin do return // Option types there, alone: Ctrl+Option is a shortcut (may_be_altgr)
	path := tmp_path("gler-record-altgr-%d.txt", os.get_pid())
	defer os.remove(path)

	ui := form_ui()
	testing.expect_value(t, gler.start_recording(ui, path), "")
	name := gler.find(ui, "name")
	testing.expect(t, gler.focus(ui, name))
	clear(&ui.events)
	gler.key_down(ui, .Q, {.Ctrl, .Alt}) // AltGr+Q on a German layout
	gler.text_input(ui, "@")
	gler.key_down(ui, .S, {.Ctrl, .Alt}) // a shortcut
	keyboard_type(ui, "x")
	keys := 0
	for ev in gler.poll(ui) do if ev.kind == .Key {
		keys += 1
		testing.expect(t, gler.is_key(ev, .S, {.Ctrl, .Alt}), "a Key event for AltGr's typing")
	}
	testing.expect_value(t, keys, 1)
	testing.expect_value(t, gler.get_text(ui, name), "@x")
	gler.stop_recording(ui)
	gler.destroy(ui)

	data, err := os.read_entire_file(path, context.temp_allocator)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, string(data), `# Recorded by gler; replay with: APP run FILE
size 300 200
type "@"
key ctrl+alt+s
type "x"
`)
}

// A double click, a modifier click and a right click are recorded with
// their flags, and replay as one: the double click selects the word again.
// What is typed into a password field is left out.
@(test)
recording_keeps_click_runs_buttons_and_modifiers :: proc(t: ^testing.T) {
	path := tmp_path("gler-record-clicks-%d.txt", os.get_pid())
	defer os.remove(path)
	ui := form_ui()
	gler.add(ui, gler.find(ui, "root"), gler.input(id = "pw", password = true))
	gler.update(ui)
	testing.expect_value(t, gler.start_recording(ui, path), "")
	gler.click(ui, gler.find(ui, "save"), mods = {.Ctrl})
	gler.click(ui, gler.find(ui, "save"), clicks = 2)
	gler.click(ui, gler.find(ui, "save"), button = .Right)
	gler.click(ui, gler.find(ui, "pw"))
	gler.text_input(ui, "hunter2")
	_, _, err := gler.stop_recording(ui)
	testing.expect_value(t, err, "")
	r := gler.rect(ui, gler.find(ui, "save"))
	gler.destroy(ui)

	data, _ := os.read_entire_file(path, context.temp_allocator)
	want := fmt.tprintf(`# Recorded by gler; replay with: APP run FILE
size 300 200
click --mods ctrl "#save"
click --clicks 2 "#save"
click --button right %v %v
click "#pw"
`, math.round(r.x + r.w / 2), math.round(r.y + r.h / 2))
	testing.expect_value(t, string(data), want)
}

@(private = "file")
Meant_Msg :: enum {Change}

@(private = "file")
meant_ui :: proc(commands := "", name := "") -> ^gler.UI {
	ui := gler.create({size = {300, 600}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = commands, commands_name = name})
	gler.add_stylesheet(ui, "app.css", `
#root { flex: 1; align-items: flex-start; gap: 6px; padding: 8px }
#name, #other { width: 160px }
#vol { width: 200px; flex-shrink: 0 }
#drop { width: 100px; height: 30px; flex-shrink: 0 }
`)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.input(id = "name"),
		gler.input("", id = "other"),
		gler.dropdown({"Small", "Medium", "Large"}, 0, id = "size"),
		gler.radio_group({"Red", "Green", "Blue"}, 0, id = "color"),
		gler.tabs({"One", "Two"}, {gler.text("first"), gler.text("second")}, id = "pages"),
		gler.slider(0, 0, 100, 1, id = "vol"),
		gler.text("Some note text", id = "note"),
		gler.col(id = "drop"),
	}))
	gler.update(ui)
	return ui
}

// What a person does with a form is recorded as what they meant: filling an
// input, choosing an option, moving a slider, selecting text, pasting,
// dropping files; replaying the file ends in the same state.
@(test)
recording_writes_meaning_and_replays_it :: proc(t: ^testing.T) {
	path := tmp_path("gler-record-meant-%d.txt", os.get_pid())
	defer os.remove(path)
	dropped := tmp_path("gler-record-dropped-%d.txt", os.get_pid())
	_ = os.write_entire_file(dropped, transmute([]byte)string("data"))
	defer os.remove(dropped)

	click_at :: proc(ui: ^gler.UI, id: string, dx: f32 = 0.5, dy: f32 = 0.5) {
		r := gler.rect(ui, gler.find(ui, id))
		gler.pointer_down(ui, {r.x + r.w * dx, r.y + r.h * dy})
		gler.pointer_up(ui, {r.x + r.w * dx, r.y + r.h * dy})
	}
	ui := meant_ui()
	testing.expect_value(t, gler.start_recording(ui, path), "")
	// An empty input clicked off its center, then typed in: a fill.
	click_at(ui, "name", 0.2)
	keyboard_type(ui, "Ana")
	// A dropdown opened and its third option clicked.
	click_at(ui, "size")
	gler.update(ui)
	options := gler.children(ui, gler.children(ui, gler.find(ui, "size"))[0])
	third := gler.rect(ui, options[2])
	gler.pointer_down(ui, {third.x + 4, third.y + third.h / 2})
	gler.pointer_up(ui, {third.x + 4, third.y + third.h / 2})
	// A radio and a tab.
	radios := gler.children(ui, gler.find(ui, "color"))
	rb := gler.rect(ui, radios[2])
	gler.pointer_down(ui, {rb.x + 3, rb.y + rb.h / 2})
	gler.pointer_up(ui, {rb.x + 3, rb.y + rb.h / 2})
	tabs := gler.children(ui, gler.children(ui, gler.find(ui, "pages"))[0])
	tb := gler.rect(ui, tabs[1])
	gler.pointer_down(ui, {tb.x + 3, tb.y + tb.h / 2})
	gler.pointer_up(ui, {tb.x + 3, tb.y + tb.h / 2})
	// A slider dragged.
	v := gler.rect(ui, gler.find(ui, "vol"))
	gler.pointer_down(ui, {v.x + 10, v.y + v.h / 2})
	gler.pointer_move(ui, {v.x + 100, v.y + v.h / 2})
	gler.pointer_up(ui, {v.x + 150, v.y + v.h / 2})
	// A copy from the name, pasted into the other input; then a paste of
	// text another program copied.
	click_at(ui, "name")
	gler.key_down(ui, .A, {gler.PRIMARY_MOD})
	gler.key_down(ui, .C, {gler.PRIMARY_MOD})
	click_at(ui, "other")
	gler.key_down(ui, .V, {gler.PRIMARY_MOD})
	delete(ui.clipboard)
	ui.clipboard = strings.clone("from elsewhere")
	gler.key_down(ui, .V, {gler.PRIMARY_MOD})
	// Files dropped on a box.
	d := gler.rect(ui, gler.find(ui, "drop"))
	gler.pointer_drop(ui, {d.x + 20, d.y + 10}, {{name = dropped, size = 4}})
	value, text, other := gler.slider_value(ui, gler.find(ui, "vol")), strings.clone(gler.get_text(ui, gler.find(ui, "name")), context.temp_allocator), strings.clone(gler.get_text(ui, gler.find(ui, "other")), context.temp_allocator)
	size, color, page := gler.selected_index(ui, gler.find(ui, "size")), gler.selected_index(ui, gler.find(ui, "color")), gler.selected_index(ui, gler.find(ui, "pages"))
	drops := 0
	for ev in gler.poll(ui) do if ev.kind == .Drop do drops += 1
	gler.stop_recording(ui)
	gler.destroy(ui)
	testing.expect_value(t, text, "Ana")
	testing.expect_value(t, other, "Anafrom elsewhere")
	testing.expect_value(t, size, 2)
	testing.expect_value(t, color, 2)
	testing.expect_value(t, page, 1)
	testing.expect(t, value > 40, "the slider moved")
	testing.expect_value(t, drops, 1)

	data, err := os.read_entire_file(path, context.temp_allocator)
	testing.expect_value(t, err, nil)
	mod := "super" when ODIN_OS == .Darwin else "ctrl"
	want := fmt.tprintf(`# Recorded by gler; replay with: APP run FILE
size 300 600
fill "#name" "Ana"
choose "#size" "Large"
choose "#color" "Blue"
choose "#pages" "Two"
slide "#vol" %v
click "#name"
key %s+a %s+c
click "#other"
key %s+v
clipboard set "from elsewhere"
key %s+v
drop "#drop" %q
`, value, mod, mod, mod, mod, dropped)
	testing.expect_value(t, string(data), want)

	replay := meant_ui(string(data), "replay.txt")
	defer gler.destroy(replay)
	replayed_drops := 0
	for gler.wait(replay) do for ev in gler.poll(replay) do if ev.kind == .Drop do replayed_drops += 1
	testing.expectf(t, gler.run_failure(replay) == "", "%s\n%s", gler.run_failure(replay), string(data))
	testing.expect_value(t, gler.get_text(replay, gler.find(replay, "name")), text)
	testing.expect_value(t, gler.get_text(replay, gler.find(replay, "other")), other)
	testing.expect_value(t, gler.selected_index(replay, gler.find(replay, "size")), size)
	testing.expect_value(t, gler.selected_index(replay, gler.find(replay, "color")), color)
	testing.expect_value(t, gler.selected_index(replay, gler.find(replay, "pages")), page)
	testing.expect_value(t, gler.slider_value(replay, gler.find(replay, "vol")), value)
	testing.expect_value(t, replayed_drops, 1)
}

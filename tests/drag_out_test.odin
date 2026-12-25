package gler_tests

import "core:os"
import "core:strings"
import "core:testing"
import "../gler"

// Dragging out of the app (gler/drag_out.odin), without a system behind it.

@(private = "file")
Msg :: enum {Open}

@(private = "file")
App :: struct {
	log:   [dynamic]string,
	text:  string,
	files: []string,
	image: string,
	err:   string,
}

@(private = "file")
run :: proc(t: ^testing.T, commands: string, a: App) -> (log: string, failure: string) {
	a := a
	a.log = make([dynamic]string, context.temp_allocator)
	ui := gler.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = commands})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "a.css", "#row, #box { width: 200px; height: 40px; } #in { height: 40px; } #btn { height: 20px; }")
	gler.mount(ui, gler.col(children = {
		gler.clickable(gler.col(id = "row", children = {gler.text("report.txt", id = "name"), gler.button("x", Msg.Open, data = 9, id = "btn")}), Msg.Open, data = 5),
		gler.col(id = "box"),
		gler.input(id = "in"),
	}))
	gler.set_draggable(ui, gler.find(ui, "row"), true)
	_ = gler.add_rgba_image(ui, "pic", 2, 2, {0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255})
	for gler.wait(ui) do for ev in gler.poll(ui) {
		word := ""
		#partial switch ev.kind {
		case .Drag_Start:
			word = "start"
			testing.expect_value(t, ev.action.data, 5)
			testing.expect_value(t, ev.node, gler.find(ui, "row"))
			if err := gler.start_drag(ui, a.text, a.files, a.image); err != "" do word = strings.concatenate({"start:", err}, context.temp_allocator)
		case .Drag_End:
			word = "end-dropped" if ev.dropped else "end"
		case .Drop:
			word = strings.concatenate({"drop:", gler.node_id(ui, ev.node), ":", ev.text, "" if len(ev.files) == 0 else ev.files[0].name}, context.temp_allocator)
		case .Action:
			word = "click"
		case .Change:
			word = strings.concatenate({"in=", gler.get_text(ui, ev.node)}, context.temp_allocator)
		}
		if word != "" do append(&a.log, strings.clone(word, context.temp_allocator))
	}
	return strings.join(a.log[:], " ", context.temp_allocator), strings.clone(gler.run_failure(ui), context.temp_allocator)
}

@(test)
dragging_a_node_out :: proc(t: ^testing.T) {
	path := tmp_path("gler-drag-%d.txt", os.get_pid())
	defer os.remove(path)
	_ = os.write_entire_file(path, "x")
	log, _ := run(t, "drag #name #box\n", {files = {path}})
	testing.expect_value(t, log, strings.concatenate({"start drop:box:", path, " end-dropped"}, context.temp_allocator))
	log, _ = run(t, "drag #name #in\n", {text = "hello"}) // text goes in
	testing.expect_value(t, log, "start in=hello end-dropped")
	log, _ = run(t, "drag #name 290 -50\n", {text = "hello"})
	testing.expect_value(t, log, "start end")
	// A click is one still, on the row and on the button in it, and the button is
	// not what drags the row.
	log, _ = run(t, "click #name\nclick #btn\ndrag #btn #box\n", {text = "hello"})
	testing.expect_value(t, log, "click click")
	log, _ = run(t, "drag #name #box\nclick #name\n", {})
	testing.expect_value(t, log, "start:nothing to drag click")
	log, _ = run(t, "drag #name #box\n", {image = "none"})
	testing.expect_value(t, log, "start:no such image")
	log, _ = run(t, "drag #name #box\n", {image = "pic"})
	testing.expect_value(t, log, "start end-dropped")
}

@(test)
nothing_drags_unasked :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	n := gler.mount(ui, gler.text("some words to select"))
	testing.expect(t, gler.start_drag(ui, "x") != "")
	drag :: proc(ui: ^gler.UI, n: gler.Node) -> string {
		r := gler.rect(ui, n)
		gler.pointer_down(ui, {r.x + 1, r.y + 5})
		gler.pointer_move(ui, {r.x + 60, r.y + 5})
		gler.pointer_up(ui, {r.x + 60, r.y + 5})
		return gler.selected_text(ui)
	}
	testing.expect(t, drag(ui, n) != "") // text is selected as ever
	gler.set_draggable(ui, n, true)
	clear(&ui.events)
	testing.expect_value(t, drag(ui, n), "")
	testing.expect(t, len(ui.events) >= 1 && ui.events[0].kind == .Drag_Start)
	// Left unanswered it is over with the next press.
	gler.pointer_down(ui, {290, 190})
	gler.pointer_up(ui, {290, 190})
	gler.set_draggable(ui, n, false)
	testing.expect(t, drag(ui, n) != "")
}

// A flick is over before the app answers: a drag to nowhere, no error to show.
@(test)
a_flick_drags_to_nowhere :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	n := gler.mount(ui, gler.text("some words to drag"))
	gler.set_draggable(ui, n, true)
	r := gler.rect(ui, n)
	gler.pointer_down(ui, {r.x + 1, r.y + 5})
	ui.drag_out.simulated = false // (as in a window)
	gler.pointer_move(ui, {r.x + 60, r.y + 5})
	gler.pointer_up(ui, {r.x + 60, r.y + 5})
	testing.expect_value(t, gler.start_drag(ui, "x"), "")
	last := ui.events[len(ui.events) - 1]
	testing.expect(t, last.kind == .Drag_End && !last.dropped)
	testing.expect(t, gler.start_drag(ui, "x") != "")
}

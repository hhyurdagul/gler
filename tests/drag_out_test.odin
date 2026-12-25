package skald_tests

import "core:os"
import "core:strings"
import "core:testing"
import sk "../skald"

// Dragging out of the app (skald/drag_out.odin), without a system behind it.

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
	ui := sk.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = commands})
	defer sk.destroy(ui)
	sk.add_stylesheet(ui, "a.css", "#row, #box { width: 200px; height: 40px; } #in { height: 40px; } #btn { height: 20px; }")
	sk.mount(ui, sk.col(children = {
		sk.clickable(sk.col(id = "row", children = {sk.text("report.txt", id = "name"), sk.button("x", Msg.Open, data = 9, id = "btn")}), Msg.Open, data = 5),
		sk.col(id = "box"),
		sk.input(id = "in"),
	}))
	sk.set_draggable(ui, sk.find(ui, "row"), true)
	_ = sk.add_rgba_image(ui, "pic", 2, 2, {0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255})
	for sk.wait(ui) do for ev in sk.poll(ui) {
		word := ""
		#partial switch ev.kind {
		case .Drag_Start:
			word = "start"
			testing.expect_value(t, ev.action.data, 5)
			testing.expect_value(t, ev.node, sk.find(ui, "row"))
			if err := sk.start_drag(ui, a.text, a.files, a.image); err != "" do word = strings.concatenate({"start:", err}, context.temp_allocator)
		case .Drag_End:
			word = "end-dropped" if ev.dropped else "end"
		case .Drop:
			word = strings.concatenate({"drop:", sk.node_id(ui, ev.node), ":", ev.text, "" if len(ev.files) == 0 else ev.files[0].name}, context.temp_allocator)
		case .Action:
			word = "click"
		case .Change:
			word = strings.concatenate({"in=", sk.get_text(ui, ev.node)}, context.temp_allocator)
		}
		if word != "" do append(&a.log, strings.clone(word, context.temp_allocator))
	}
	return strings.join(a.log[:], " ", context.temp_allocator), strings.clone(sk.run_failure(ui), context.temp_allocator)
}

@(test)
dragging_a_node_out :: proc(t: ^testing.T) {
	path := tmp_path("skald-drag-%d.txt", os.get_pid())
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
	defer sk.destroy(ui)
	n := sk.mount(ui, sk.text("some words to select"))
	testing.expect(t, sk.start_drag(ui, "x") != "")
	drag :: proc(ui: ^sk.UI, n: sk.Node) -> string {
		r := sk.rect(ui, n)
		sk.pointer_down(ui, {r.x + 1, r.y + 5})
		sk.pointer_move(ui, {r.x + 60, r.y + 5})
		sk.pointer_up(ui, {r.x + 60, r.y + 5})
		return sk.selected_text(ui)
	}
	testing.expect(t, drag(ui, n) != "") // text is selected as ever
	sk.set_draggable(ui, n, true)
	clear(&ui.events)
	testing.expect_value(t, drag(ui, n), "")
	testing.expect(t, len(ui.events) >= 1 && ui.events[0].kind == .Drag_Start)
	// Left unanswered it is over with the next press.
	sk.pointer_down(ui, {290, 190})
	sk.pointer_up(ui, {290, 190})
	sk.set_draggable(ui, n, false)
	testing.expect(t, drag(ui, n) != "")
}

// A flick is over before the app answers: a drag to nowhere, no error to show.
@(test)
a_flick_drags_to_nowhere :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	n := sk.mount(ui, sk.text("some words to drag"))
	sk.set_draggable(ui, n, true)
	r := sk.rect(ui, n)
	sk.pointer_down(ui, {r.x + 1, r.y + 5})
	ui.drag_out.simulated = false // (as in a window)
	sk.pointer_move(ui, {r.x + 60, r.y + 5})
	sk.pointer_up(ui, {r.x + 60, r.y + 5})
	testing.expect_value(t, sk.start_drag(ui, "x"), "")
	last := ui.events[len(ui.events) - 1]
	testing.expect(t, last.kind == .Drag_End && !last.dropped)
	testing.expect(t, sk.start_drag(ui, "x") != "")
}

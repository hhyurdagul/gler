package gler_tests

import "core:fmt"
import "core:strings"
import "core:testing"

import "../gler"

@(private = "file")
Msg :: enum {
	None,
	Tick,
}

// get_text reads what a paragraph shows, set_text replaces it.
@(test)
paragraph_text_reads_and_replaces_its_spans :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.para(id = "p", children = {gler.span("one "), gler.span("two", class = "b")}),
		gler.para(id = "e", editable = true, children = {gler.span("draft")}),
	}))
	p, e := gler.find(ui, "p"), gler.find(ui, "e")
	testing.expect_value(t, gler.get_text(ui, p), "one two")
	gler.set_text(ui, p, "Bye")
	testing.expect_value(t, gler.get_text(ui, p), "Bye")
	testing.expect_value(t, len(gler.children(ui, p)), 0)
	gler.set_text(ui, e, "all new")
	testing.expect_value(t, gler.get_text(ui, e), "all new")
}

// New children may be made of the texts of the ones they replace.
@(test)
replace_children_with_their_own_texts :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	long := strings.repeat("a longer text than fits in place ", 8, context.temp_allocator)
	gler.mount(ui, gler.col(id = "box", children = {gler.text(long, id = "title")}))
	box := gler.find(ui, "box")
	for _ in 0 ..< 3 {
		title := gler.find(ui, "title")
		gler.replace_children(ui, box, {gler.row(children = {gler.text(gler.get_text(ui, title), id = gler.node_id(ui, title))})})
		testing.expect_value(t, gler.get_text(ui, gler.find(ui, "title")), long)
	}
}

// A new value keeps the range given before.
@(test)
range_value_keeps_its_range :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "bar", role = .Progress_Bar)}))
	bar := gler.find(ui, "bar")
	gler.set_range_value(ui, bar, 5, 0, 10)
	gler.set_range_value(ui, bar, 6)
	gler.update(ui)
	for a in gler.a11y_tree(ui) do if a.node == bar do testing.expect_value(t, a.range, [3]f64{6, 0, 10})
}

// An image can go, and a file that comes late is found.
@(test)
images_go_and_come :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	px := make([]u8, 4 * 4 * 4, context.temp_allocator)
	testing.expect_value(t, gler.add_rgba_image(ui, "pic", 4, 4, px), "")
	gler.mount(ui, gler.col(id = "box", children = {gler.image("pic", id = "pic"), gler.image("late.png", id = "late")}))
	pic, late := gler.find(ui, "pic"), gler.find(ui, "late")
	testing.expect_value(t, gler.image_size(ui, pic), [2]int{4, 4})
	testing.expect(t, gler.remove_image(ui, "pic"))
	testing.expect(t, !gler.remove_image(ui, "pic"))
	gler.update(ui)
	testing.expect_value(t, gler.image_size(ui, pic), [2]int{})
	// Put there again under the same name: what shows it shows it.
	testing.expect_value(t, gler.add_rgba_image(ui, "late.png", 2, 2, px[:16]), "")
	testing.expect_value(t, gler.image_size(ui, late), [2]int{2, 2})
}

// A timer of one window is no other's.
@(test)
timers_are_told_apart_across_windows :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	win, err := gler.open_window(ui, {name = "two", no_window = true, quiet = true})
	testing.expect_value(t, err, "")
	a, b := gler.every(ui, 10, Msg.Tick), gler.every(win, 10, Msg.Tick)
	testing.expect(t, a != b)
	gler.stop_timer(win, a)
	testing.expect(t, gler.is_timer_active(ui, a) && gler.is_timer_active(win, b))
}

// The app's command takes the place of a built-in one, and `APP run` says why
// a command failed in an app that is `quiet`.
@(test)
app_commands_win :: proc(t: ^testing.T) {
	ui := gler.create({quiet = true, ignore_args = true, no_window = true, commands = "zoom in\n"})
	defer gler.destroy(ui)
	gler.add_command(ui, "zoom", "HOW: the app's own", Msg.Tick)
	seen := ""
	for gler.wait(ui) do for ev in gler.poll(ui) {
		if m, ok := gler.action(ev, Msg); ok && m == .Tick do seen = fmt.tprint(gler.command_args(ev))
	}
	testing.expect_value(t, seen, `["in"]`)
	testing.expect_value(t, gler.run_failure(ui), "")
}

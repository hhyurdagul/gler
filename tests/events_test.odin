package gler_tests

import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"
import "../gler"
import raster "../gler/raster"

@(private = "file")
Ev_Act :: enum {Go, A, B}

@(private = "file")
Ev_Tick :: enum {First, Second}

// Fills the rows a list announced with an "Item N" text; returns their indices.
@(private = "file")
fill_list :: proc(ui: ^gler.UI, filled: ^[dynamic]int) {
	for ev in gler.poll(ui) {
		if ev.kind != .Fill do continue
		gler.add(ui, ev.node, gler.text(fmt.tprintf("Item %d", ev.index)))
		append(filled, ev.index)
	}
	clear(&ui.events)
}

// The app mounts a list and focuses an input while it handles an event:
// `update` announces the rows then. They reach the app in the next batch (the
// reply to the click waits for them), and the batch the app is iterating does
// not move or grow meanwhile.
@(test)
events_raised_by_the_handler_arrive_in_the_next_batch :: proc(t: ^testing.T) {
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, commands_name = "events.txt", commands = `click #go
expect "#l text" "Item 0"
`})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "test.css", "#l { height: 100px }")
	gler.mount(ui, gler.col(children = {gler.button("Go", Ev_Act.Go, id = "go"), gler.input(id = "in")}))
	filled := make([dynamic]int, context.temp_allocator)
	batches := 0
	for gler.wait(ui) {
		batches += 1
		batch := gler.poll(ui)
		for ev in batch {
			#partial switch ev.kind {
			case .Fill:
				gler.add(ui, ev.node, gler.text(fmt.tprintf("Item %d", ev.index)))
				append(&filled, ev.index)
			case .Action:
				gler.mount(ui, gler.list(100, 20, id = "l"))
				testing.expect(t, gler.focus(ui, gler.find(ui, "in")))
				// The focus call announced rows; the app's batch is as it was.
				testing.expect_value(t, len(gler.poll(ui)), len(batch))
				testing.expect(t, raw_data(gler.poll(ui)) == raw_data(batch))
			case .Key, .Change, .Submit, .Close, .Focus, .Blur, .Double_Click, .Context_Menu, .Aux_Click, .Drop, .Paste_Image, .Transition_End, .Animation_Iteration, .Animation_End, .Pointer_Down, .Pointer_Move, .Pointer_Up, .Pointer_Cancel, .Window_Focus, .Window_Blur, .Close_Request:
			}
		}
	}
	testing.expect_value(t, gler.run_failure(ui), "")
	testing.expect_value(t, batches, 2) // the click, then the rows
	testing.expect(t, len(filled) >= 5, "the rows in view were announced")
	for index, k in filled do testing.expect_value(t, index, k) // in order, none twice
}

// A timer that fires inside the update a handler's `focus` runs is not lost,
// and the timers arrive in the order they fired.
@(test)
events_timers_fired_by_the_handler_arrive_in_order :: proc(t: ^testing.T) {
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, commands_name = "events.txt", commands = `click #go
`})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.button("Go", Ev_Act.Go, id = "go"), gler.input(id = "in")}))
	input := gler.find(ui, "in")
	ticks := make([dynamic]Ev_Tick, context.temp_allocator)
	for gler.wait(ui) {
		for ev in gler.poll(ui) {
			if tick, ok := gler.action(ev, Ev_Tick); ok {
				append(&ticks, tick)
			} else if msg, is_act := gler.action(ev, Ev_Act); is_act && msg == .Go {
				gler.after(ui, 0, Ev_Tick.First)
				testing.expect(t, gler.focus(ui, input)) // its update fires the first
				gler.after(ui, 0, Ev_Tick.Second)
				_, _ = gler.node_at(ui, {0, 0}) // and this update fires the second
			}
		}
	}
	testing.expect_value(t, gler.run_failure(ui), "")
	testing.expect_value(t, len(ticks), 2)
	if len(ticks) == 2 {
		testing.expect_value(t, ticks[0], Ev_Tick.First)
		testing.expect_value(t, ticks[1], Ev_Tick.Second)
	}
}

// Events raised before the loop starts (the app's setup focuses an input
// while a list is mounted) are not lost: `poll` shows them until then, and
// the first batch is made of them.
@(test)
events_raised_before_the_loop_are_the_first_batch :: proc(t: ^testing.T) {
	ui := new_ui(`#l { height: 100px }`, {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.input(id = "in"), gler.list(100, 20, id = "l")}))
	testing.expect(t, gler.focus(ui, gler.find(ui, "in")))
	announced := len(without_focus(ui))
	testing.expect(t, announced >= 5, "the rows in view were announced")
	filled := make([dynamic]int, context.temp_allocator)
	batches := 0
	for gler.wait(ui) {
		batches += 1
		for ev in gler.poll(ui) {
			if ev.kind != .Fill do continue
			gler.add(ui, ev.node, gler.text(fmt.tprintf("Item %d", ev.index)))
			append(&filled, ev.index)
		}
	}
	testing.expect_value(t, batches, 1)
	testing.expect_value(t, len(filled), announced)
	for index, k in filled do testing.expect_value(t, index, k)
}

// A press on a node that is removed before the release is no press on the
// node that took its index.
@(test)
events_press_on_a_removed_button_does_not_click_its_successor :: proc(t: ^testing.T) {
	ui := new_ui(`#a, #b { width: 100px; height: 40px }`, {400, 300})
	defer gler.destroy(ui)
	a := gler.mount(ui, gler.button("A", Ev_Act.A, id = "a"))
	gler.update(ui)
	r := gler.rect(ui, a)
	p := [2]f32{r.x + r.w / 2, r.y + r.h / 2}
	gler.pointer_down(ui, p)
	gler.remove(ui, a)
	b := gler.mount(ui, gler.button("B", Ev_Act.B, id = "b"))
	gler.update(ui)
	testing.expect_value(t, b.index, a.index) // the case: B has A's index, under the pointer
	testing.expect_value(t, gler.rect(ui, b), r)
	clear(&ui.events)
	gler.pointer_up(ui, p)
	testing.expect_value(t, len(gler.poll(ui)), 0)

	// B works as any button: a press and release on it clicks it.
	gler.pointer_down(ui, p)
	gler.pointer_up(ui, p)
	events := without_focus(ui)
	testing.expect_value(t, len(events), 1)
	if len(events) == 1 {
		msg, ok := gler.action(events[0], Ev_Act)
		testing.expect(t, ok && msg == .B)
	}
}

// Dragging a text selection out of a virtual list scrolls it; the row the
// text is in is recycled once it is far enough away. The drag ends with the
// row, and nothing else is selected in its place.
@(test)
events_selecting_text_in_a_recycled_row_ends_the_selection :: proc(t: ^testing.T) {
	ui := new_ui(`#l { height: 100px }`, {300, 300})
	defer gler.destroy(ui)
	l := gler.mount(ui, gler.list(10, 20, id = "l"))
	gler.update(ui)
	filled := make([dynamic]int, context.temp_allocator)
	fill_list(ui, &filled)
	gler.update(ui)
	row := gler.children(ui, l)[0]
	text := gler.children(ui, row)[0]
	r := gler.rect(ui, text)
	p := [2]f32{r.x + 2, r.y + 2}
	gler.pointer_down(ui, p)
	testing.expect_value(t, ui.selecting, text) // the press started a selection in row 0

	// Below the list, the pointer keeps scrolling it (a step per move). The
	// first step builds the last two rows; the second takes row 0 away with
	// nothing built in its place, so its index stays free.
	moves := 0
	for gler.is_valid(ui, text) && moves < 20 {
		gler.pointer_move(ui, {p.x + 5, 250})
		fill_list(ui, &filled)
		moves += 1
	}
	testing.expect(t, !gler.is_valid(ui, text), "row 0 was recycled")
	testing.expect(t, !gler.is_valid(ui, ui.selecting))
	testing.expect(t, !gler.is_valid(ui, ui.selected))
	gler.pointer_move(ui, {p.x + 10, 260})
	gler.pointer_up(ui, {p.x + 10, 260})
	tree := gler.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, !strings.contains(tree, "selection="), "nothing is selected:\n%s", tree)
}

// A dropdown that is open and focused when its row scrolls out keeps the row
// (the row with focus is pinned); once focus leaves it the row and the
// dropdown go: nothing keeps their index, and no node is freed twice.
@(test)
events_open_dropdown_in_a_recycled_row_is_closed :: proc(t: ^testing.T) {
	ui := new_ui(`#l { height: 100px; width: 200px }`, {300, 300})
	defer gler.destroy(ui)
	l := gler.mount(ui, gler.list(100, 30, id = "l"))
	gler.update(ui)
	for ev in gler.poll(ui) do if ev.kind == .Fill {
		gler.add(ui, ev.node, gler.dropdown({"one", "two", "three"}))
	}
	clear(&ui.events)
	gler.update(ui)
	row := gler.children(ui, l)[0]
	dropdown := gler.children(ui, row)[0]
	testing.expect_value(t, gler.click(ui, dropdown), gler.Click_Result.Clicked)
	testing.expect_value(t, ui.open_dropdown, dropdown)

	gler.pointer_wheel(ui, {100, 50}, {0, 600}) // row 0 is far out of view
	gler.update(ui)
	clear(&ui.events)
	testing.expect(t, gler.is_valid(ui, dropdown), "the row with focus stays")
	testing.expect_value(t, ui.open_dropdown, dropdown)
	gler.blur(ui) // closes it too (focus left)
	gler.update(ui)
	clear(&ui.events)
	testing.expect(t, !gler.is_valid(ui, dropdown))
	testing.expect(t, !gler.is_valid(ui, ui.open_dropdown))
	_, focused := gler.focused(ui)
	testing.expect(t, !focused)
	seen := make(map[u32]bool, context.temp_allocator)
	for i in ui.free_list {
		testing.expectf(t, !seen[i], "node %d is on the free list twice", i)
		seen[i] = true
	}
}

// A scrollbar thumb being dragged when its node is removed: the next node
// built at that index is not scrolled by the rest of the drag.
@(test)
events_scrollbar_drag_ends_with_its_node :: proc(t: ^testing.T) {
	ui := new_ui(`#a, #b { width: 100px; height: 100px; overflow: scroll } .tall { height: 500px; flex-shrink: 0 }`, {300, 300})
	defer gler.destroy(ui)
	a := gler.mount(ui, gler.col(id = "a", children = {gler.col(class = "tall")}))
	gler.update(ui)
	r := gler.rect(ui, a)
	grab := [2]f32{r.x + r.w - 6, r.y + 8} // on the thumb, at the top of the bar
	gler.pointer_down(ui, grab)
	testing.expect_value(t, ui.scroll_drag.node, a)
	gler.remove(ui, a)
	b := gler.mount(ui, gler.col(id = "b", children = {gler.col(class = "tall")}))
	gler.update(ui)
	testing.expect_value(t, b.index, a.index)
	gler.pointer_move(ui, {grab.x, grab.y + 40})
	testing.expect_value(t, gler.scroll_offset(ui, b), [2]f32{0, 0})
	gler.pointer_up(ui, {grab.x, grab.y + 40})
	testing.expect_value(t, gler.scroll_offset(ui, b), [2]f32{0, 0})
}

// The same for a resize grip.
@(test)
events_resize_drag_ends_with_its_node :: proc(t: ^testing.T) {
	ui := new_ui(`#a, #b { width: 100px; height: 60px; overflow: hidden; resize: both }`, {300, 300})
	defer gler.destroy(ui)
	a := gler.mount(ui, gler.col(id = "a"))
	gler.update(ui)
	r := gler.rect(ui, a)
	grip := [2]f32{r.x + r.w - 4, r.y + r.h - 4}
	gler.pointer_down(ui, grip)
	testing.expect_value(t, ui.resizing.node, a)
	gler.remove(ui, a)
	b := gler.mount(ui, gler.col(id = "b"))
	gler.update(ui)
	testing.expect_value(t, b.index, a.index)
	gler.pointer_move(ui, {grip.x + 40, grip.y + 40})
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, b).w, r.w)
	testing.expect_value(t, gler.rect(ui, b).h, r.h)
	gler.pointer_up(ui, {grip.x + 40, grip.y + 40})
}

// The same for a slider's thumb and a middle-button press: what the UI holds
// of a node is a handle, so the node built at its index is not the one
// dragged or pressed.
@(test)
events_slider_drag_and_aux_press_end_with_their_node :: proc(t: ^testing.T) {
	ui := new_ui(`#a, #b { width: 200px; height: 20px }`, {300, 300})
	defer gler.destroy(ui)
	a := gler.mount(ui, gler.slider(50, id = "a"))
	gler.update(ui)
	r := gler.rect(ui, a)
	mid := [2]f32{r.x + r.w / 2, r.y + r.h / 2}
	gler.pointer_down(ui, mid)
	gler.remove(ui, a)
	b := gler.mount(ui, gler.slider(50, id = "b"))
	gler.update(ui)
	testing.expect_value(t, b.index, a.index)
	gler.pointer_move(ui, {r.x + r.w - 2, mid.y})
	testing.expect_value(t, gler.slider_value(ui, b), 50)
	gler.pointer_up(ui, {r.x + r.w - 2, mid.y})

	gler.pointer_down(ui, mid, button = .Middle)
	gler.remove(ui, b)
	c := gler.mount(ui, gler.slider(50, id = "a"))
	gler.update(ui)
	testing.expect_value(t, c.index, b.index)
	clear(&ui.events)
	gler.pointer_up(ui, mid, button = .Middle)
	for ev in gler.poll(ui) do testing.expectf(t, ev.kind != .Aux_Click, "an Aux_Click on the node built at the pressed one's index: %v", ev)
}

// The lines a text node was laid out with can outlast its text (an IME
// composition ends before the next layout): pressing in it must not read
// past the text.
@(test)
events_press_in_a_textarea_with_stale_lines_stays_in_its_text :: proc(t: ^testing.T) {
	ui := new_ui(`#ta { width: 200px; height: 100px }`, {300, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.textarea("hello world", id = "ta"), gler.text("x", id = "other")}))
	ta := gler.find(ui, "ta")
	testing.expect(t, gler.focus(ui, ta))
	gler.set_selection(ui, ta, 11, 11)
	gler.set_preedit(ui, "abc") // shown after the value: its line is 14 bytes long
	gler.set_text(ui, gler.find(ui, "other"), "y") // a layout while the composition shows
	gler.update(ui)
	gler.set_preedit(ui, "") // the composition ends; no layout has run since
	r := gler.rect(ui, ta)
	gler.pointer_down(ui, {r.x + r.w - 6, r.y + 8})
	gler.pointer_up(ui, {r.x + r.w - 6, r.y + 8})
	anchor, caret := gler.selection(ui, ta)
	testing.expect_value(t, caret, 11) // the end of its one line
	testing.expect_value(t, anchor, 11)
}

// A field's lines hold its composition, so ending the composition lays the
// field out again before it paints (painting used to slice the text with the
// longer lines).
@(test)
events_ending_a_composition_lays_the_field_out :: proc(t: ^testing.T) {
	ui := new_ui(`#ta { width: 200px; height: 100px }`, {300, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.textarea("hello world", id = "ta")}))
	ta := gler.find(ui, "ta")
	testing.expect(t, gler.focus(ui, ta))
	gler.set_selection(ui, ta, 11, 11)
	gler.set_preedit(ui, "abc")
	c := gler.render(ui)
	raster.destroy_canvas(&c)
	gler.set_preedit(ui, "")
	c = gler.render(ui)
	raster.destroy_canvas(&c)
	gler.set_preedit(ui, "abcdefghijklmnopqrstuvwxyz abcdefghijklmnopqrstuvwxyz") // wraps
	c = gler.render(ui)
	raster.destroy_canvas(&c)
	gler.set_preedit(ui, "") // ends the composition
	gler.blur(ui)
	c = gler.render(ui)
	raster.destroy_canvas(&c)
	testing.expect_value(t, gler.get_text(ui, ta), "hello world")
}

// A resized flex item keeps the size it was dragged to along the main axis,
// whatever its flex-basis and grow factor say.
@(test)
resize_drag_overrides_the_flex_basis :: proc(t: ^testing.T) {
	ui := new_ui(`
#row { flex-direction: row; width: 300px; align-items: flex-start }
#a, #b { flex: 1; height: 60px; overflow: hidden }
#a { resize: both }
`, {400, 300})
	defer gler.destroy(ui)
	a := gler.mount(ui, gler.row(id = "row", children = {gler.col(id = "a"), gler.col(id = "b")}))
	a = gler.find(ui, "a")
	gler.update(ui)
	r := gler.rect(ui, a)
	testing.expect_value(t, r.w, 150)
	grip := [2]f32{r.x + r.w - 4, r.y + r.h - 4}
	gler.pointer_down(ui, grip)
	gler.pointer_move(ui, {grip.x - 50, grip.y})
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, a).w, 100)
	gler.pointer_up(ui, {grip.x - 50, grip.y})
}

// A content-box item with a percentage padding follows the drag exactly
// instead of jumping by the padding.
@(test)
resize_drag_of_a_content_box_with_percent_padding_does_not_jump :: proc(t: ^testing.T) {
	ui := new_ui(`
#a { box-sizing: content-box; width: 100px; height: 60px; padding-left: 10%; overflow: hidden; resize: both; align-self: flex-start }
`, {300, 300})
	defer gler.destroy(ui)
	a := gler.mount(ui, gler.col(id = "a"))
	gler.update(ui)
	r := gler.rect(ui, a)
	testing.expect_value(t, r.w, 130) // 100 + 10% of 300
	grip := [2]f32{r.x + r.w - 4, r.y + r.h - 4}
	gler.pointer_down(ui, grip)
	gler.pointer_move(ui, {grip.x + 10, grip.y})
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, a).w, 140)
	gler.pointer_up(ui, {grip.x + 10, grip.y})
}

// A press the platform takes away (pointer_cancel) is no click: nothing
// acts, even with the pointer still over what was pressed; a drag keeps
// what it did; the next click works.
@(test)
a_cancelled_press_acts_on_nothing :: proc(t: ^testing.T) {
	ui := new_ui("#s { width: 200px }")
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.button("Go", Msg.Inc, id = "go"),
		gler.checkbox("Box", id = "box"),
		gler.slider(0, 0, 100, 1, id = "s"),
	}))
	go, box, s := gler.find(ui, "go"), gler.find(ui, "box"), gler.find(ui, "s")
	gler.update(ui)
	clear(&ui.events)
	center :: proc(ui: ^gler.UI, n: gler.Node) -> [2]f32 {
		r := gler.rect(ui, n)
		return {r.x + r.w / 2, r.y + r.h / 2}
	}
	gler.pointer_down(ui, center(ui, go))
	gler.pointer_cancel(ui)
	gler.pointer_down(ui, center(ui, box))
	gler.pointer_cancel(ui)
	testing.expect(t, !gler.is_checked(ui, box), "a cancelled press flipped the checkbox")
	for ev in gler.poll(ui) do testing.expectf(t, ev.kind != .Action, "a cancelled press acted: %v", ev)
	clear(&ui.events)

	r := gler.rect(ui, s)
	gler.pointer_down(ui, {r.x + 2, r.y + r.h / 2})
	gler.pointer_move(ui, {r.x + r.w * 0.75, r.y + r.h / 2})
	moved := gler.slider_value(ui, s)
	testing.expect(t, moved > 50)
	gler.pointer_cancel(ui)
	gler.pointer_move(ui, {r.x + r.w - 1, r.y + r.h / 2})
	testing.expect_value(t, gler.slider_value(ui, s), moved) // the drag ended where it was

	clear(&ui.events)
	testing.expect_value(t, gler.click(ui, go), gler.Click_Result.Clicked)
	acted := 0
	for ev in gler.poll(ui) do if ev.kind == .Action do acted += 1
	testing.expect_value(t, acted, 1)
}

// A turned box's grip stays under the pointer while it is dragged: the drag
// is anchored in the window, not in the box, whose transform moves as it
// grows (about its center). Holding still changes nothing.
@(test)
resize_drag_of_a_rotated_box_follows_the_pointer :: proc(t: ^testing.T) {
	ui := new_ui(`#a { width: 100px; height: 60px; margin: 60px; overflow: hidden; resize: both; align-self: flex-start; transform: rotate(30deg) }`, {400, 400})
	defer gler.destroy(ui)
	a := gler.mount(ui, gler.col(id = "a"))
	gler.update(ui)
	// The grip's point 4px in from the border box's corner, on screen
	// (rotated about the box's center).
	grip :: proc(r: gler.Rect) -> [2]f32 {
		c := math.cos(f32(math.PI) / 6)
		s := math.sin(f32(math.PI) / 6)
		p := [2]f32{r.w / 2 - 4, r.h / 2 - 4}
		return {r.x + r.w / 2 + c * p.x - s * p.y, r.y + r.h / 2 + s * p.x + c * p.y}
	}
	start := grip(gler.rect(ui, a))
	gler.pointer_down(ui, start)
	testing.expect_value(t, ui.resizing.node, a)
	for step in 1 ..= 3 {
		to := start + f32(step) * [2]f32{12, 7}
		for _ in 0 ..< 2 { // the same point twice: no change the second time
			gler.pointer_move(ui, to)
			gler.update(ui)
			at := grip(gler.rect(ui, a))
			testing.expectf(t, abs(at.x - to.x) < 1 && abs(at.y - to.y) < 1, "step %d: the grip is at %v, the pointer at %v", step, at, to)
		}
	}
	gler.pointer_move(ui, start)
	gler.update(ui)
	r := gler.rect(ui, a)
	testing.expect_value(t, r.w, 100)
	testing.expect_value(t, r.h, 60)
	gler.pointer_up(ui, start)
}

// Closing the window asks the app: one that does not answer ends, one that
// refuses goes on, can be asked again, and closes itself when it is ready.
@(test)
closing_asks_the_app :: proc(t: ^testing.T) {
	App :: struct {
		asked:  int,
		unsaved: bool,
	}
	run :: proc(t: ^testing.T, app: ^App, commands: string, loc := #caller_location) -> (moves: string) {
		ui := gler.create({title = "One", size = {200, 100}, quiet = true, ignore_args = true, no_window = true, commands_name = "close.txt", commands = commands})
		defer gler.destroy(ui)
		label := gler.mount(ui, gler.text("", id = "said"))
		b := strings.builder_make(context.temp_allocator)
		for gler.wait(ui) {
			for ev in gler.poll(ui) {
				#partial switch ev.kind {
				case .Window_Focus: strings.write_string(&b, "focus ")
				case .Window_Blur:  strings.write_string(&b, "blur ")
				case .Close_Request:
					app.asked += 1
					testing.expect_value(t, ev.node, gler.root(ui), loc = loc)
					if app.unsaved {
						gler.refuse_close(ui)
						gler.set_text(ui, label, "unsaved")
						gler.set_window_title(ui, "Two *")
						app.unsaved = false
					}
				}
			}
		}
		testing.expect_value(t, gler.run_failure(ui), "", loc = loc)
		return strings.to_string(b)
	}

	// What comes after the window closed never runs, as after `quit`.
	app: App
	run(t, &app, "window close\nexpect #said never")
	testing.expect_value(t, app.asked, 1)

	app = {unsaved = true}
	moves := run(t, &app, `expect window One
window blur
window focus
window close
expect window "Two *"
expect #said unsaved
window close
expect #said never`)
	testing.expect_value(t, app.asked, 2)
	testing.expect_value(t, moves, "blur focus ")

	// `quit` does not ask.
	app = {unsaved = true}
	run(t, &app, "quit")
	testing.expect_value(t, app.asked, 0)
}

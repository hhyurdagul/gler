package skald_tests

import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

@(private = "file")
Ev_Act :: enum {Go, A, B}

@(private = "file")
Ev_Tick :: enum {First, Second}

// Fills the rows a list announced with an "Item N" text; returns their indices.
@(private = "file")
fill_list :: proc(ui: ^sk.UI, filled: ^[dynamic]int) {
	for ev in sk.poll(ui) {
		if ev.kind != .Fill do continue
		sk.add(ui, ev.node, sk.text(fmt.tprintf("Item %d", ev.index)))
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
	ui := sk.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, commands_name = "events.txt", commands = `click #go
expect "#l text" "Item 0"
`})
	defer sk.destroy(ui)
	sk.add_stylesheet(ui, "test.css", "#l { height: 100px }")
	sk.mount(ui, sk.col(children = {sk.button("Go", Ev_Act.Go, id = "go"), sk.input(id = "in")}))
	filled := make([dynamic]int, context.temp_allocator)
	batches := 0
	for sk.wait(ui) {
		batches += 1
		batch := sk.poll(ui)
		for ev in batch {
			#partial switch ev.kind {
			case .Fill:
				sk.add(ui, ev.node, sk.text(fmt.tprintf("Item %d", ev.index)))
				append(&filled, ev.index)
			case .Action:
				sk.mount(ui, sk.list(100, 20, id = "l"))
				testing.expect(t, sk.focus(ui, sk.find(ui, "in")))
				// The focus call announced rows; the app's batch is as it was.
				testing.expect_value(t, len(sk.poll(ui)), len(batch))
				testing.expect(t, raw_data(sk.poll(ui)) == raw_data(batch))
			case .Key, .Change, .Submit, .Close, .Focus, .Blur, .Double_Click, .Context_Menu, .Aux_Click, .Drop, .Paste_Image, .Transition_End, .Animation_Iteration, .Animation_End, .Pointer_Down, .Pointer_Move, .Pointer_Up, .Pointer_Cancel, .Window_Focus, .Window_Blur, .Close_Request:
			}
		}
	}
	testing.expect_value(t, sk.run_failure(ui), "")
	testing.expect_value(t, batches, 2) // the click, then the rows
	testing.expect(t, len(filled) >= 5, "the rows in view were announced")
	for index, k in filled do testing.expect_value(t, index, k) // in order, none twice
}

// A timer that fires inside the update a handler's `focus` runs is not lost,
// and the timers arrive in the order they fired.
@(test)
events_timers_fired_by_the_handler_arrive_in_order :: proc(t: ^testing.T) {
	ui := sk.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, commands_name = "events.txt", commands = `click #go
`})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.button("Go", Ev_Act.Go, id = "go"), sk.input(id = "in")}))
	input := sk.find(ui, "in")
	ticks := make([dynamic]Ev_Tick, context.temp_allocator)
	for sk.wait(ui) {
		for ev in sk.poll(ui) {
			if tick, ok := sk.action(ev, Ev_Tick); ok {
				append(&ticks, tick)
			} else if msg, is_act := sk.action(ev, Ev_Act); is_act && msg == .Go {
				sk.after(ui, 0, Ev_Tick.First)
				testing.expect(t, sk.focus(ui, input)) // its update fires the first
				sk.after(ui, 0, Ev_Tick.Second)
				_, _ = sk.node_at(ui, {0, 0}) // and this update fires the second
			}
		}
	}
	testing.expect_value(t, sk.run_failure(ui), "")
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.input(id = "in"), sk.list(100, 20, id = "l")}))
	testing.expect(t, sk.focus(ui, sk.find(ui, "in")))
	announced := len(without_focus(ui))
	testing.expect(t, announced >= 5, "the rows in view were announced")
	filled := make([dynamic]int, context.temp_allocator)
	batches := 0
	for sk.wait(ui) {
		batches += 1
		for ev in sk.poll(ui) {
			if ev.kind != .Fill do continue
			sk.add(ui, ev.node, sk.text(fmt.tprintf("Item %d", ev.index)))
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
	defer sk.destroy(ui)
	a := sk.mount(ui, sk.button("A", Ev_Act.A, id = "a"))
	sk.update(ui)
	r := sk.rect(ui, a)
	p := [2]f32{r.x + r.w / 2, r.y + r.h / 2}
	sk.pointer_down(ui, p)
	sk.remove(ui, a)
	b := sk.mount(ui, sk.button("B", Ev_Act.B, id = "b"))
	sk.update(ui)
	testing.expect_value(t, b.index, a.index) // the case: B has A's index, under the pointer
	testing.expect_value(t, sk.rect(ui, b), r)
	clear(&ui.events)
	sk.pointer_up(ui, p)
	testing.expect_value(t, len(sk.poll(ui)), 0)

	// B works as any button: a press and release on it clicks it.
	sk.pointer_down(ui, p)
	sk.pointer_up(ui, p)
	events := without_focus(ui)
	testing.expect_value(t, len(events), 1)
	if len(events) == 1 {
		msg, ok := sk.action(events[0], Ev_Act)
		testing.expect(t, ok && msg == .B)
	}
}

// Dragging a text selection out of a virtual list scrolls it; the row the
// text is in is recycled once it is far enough away. The drag ends with the
// row, and nothing else is selected in its place.
@(test)
events_selecting_text_in_a_recycled_row_ends_the_selection :: proc(t: ^testing.T) {
	ui := new_ui(`#l { height: 100px }`, {300, 300})
	defer sk.destroy(ui)
	l := sk.mount(ui, sk.list(10, 20, id = "l"))
	sk.update(ui)
	filled := make([dynamic]int, context.temp_allocator)
	fill_list(ui, &filled)
	sk.update(ui)
	row := sk.children(ui, l)[0]
	text := sk.children(ui, row)[0]
	r := sk.rect(ui, text)
	p := [2]f32{r.x + 2, r.y + 2}
	sk.pointer_down(ui, p)
	testing.expect_value(t, ui.selecting, text) // the press started a selection in row 0

	// Below the list, the pointer keeps scrolling it (a step per move). The
	// first step builds the last two rows; the second takes row 0 away with
	// nothing built in its place, so its index stays free.
	moves := 0
	for sk.is_valid(ui, text) && moves < 20 {
		sk.pointer_move(ui, {p.x + 5, 250})
		fill_list(ui, &filled)
		moves += 1
	}
	testing.expect(t, !sk.is_valid(ui, text), "row 0 was recycled")
	testing.expect(t, !sk.is_valid(ui, ui.selecting))
	testing.expect(t, !sk.is_valid(ui, ui.selected))
	sk.pointer_move(ui, {p.x + 10, 260})
	sk.pointer_up(ui, {p.x + 10, 260})
	tree := sk.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, !strings.contains(tree, "selection="), "nothing is selected:\n%s", tree)
}

// A dropdown that is open and focused when its row scrolls out keeps the row
// (the row with focus is pinned); once focus leaves it the row and the
// dropdown go: nothing keeps their index, and no node is freed twice.
@(test)
events_open_dropdown_in_a_recycled_row_is_closed :: proc(t: ^testing.T) {
	ui := new_ui(`#l { height: 100px; width: 200px }`, {300, 300})
	defer sk.destroy(ui)
	l := sk.mount(ui, sk.list(100, 30, id = "l"))
	sk.update(ui)
	for ev in sk.poll(ui) do if ev.kind == .Fill {
		sk.add(ui, ev.node, sk.dropdown({"one", "two", "three"}))
	}
	clear(&ui.events)
	sk.update(ui)
	row := sk.children(ui, l)[0]
	dropdown := sk.children(ui, row)[0]
	testing.expect_value(t, sk.click(ui, dropdown), sk.Click_Result.Clicked)
	testing.expect_value(t, ui.open_dropdown, dropdown)

	sk.pointer_wheel(ui, {100, 50}, {0, 600}) // row 0 is far out of view
	sk.update(ui)
	clear(&ui.events)
	testing.expect(t, sk.is_valid(ui, dropdown), "the row with focus stays")
	testing.expect_value(t, ui.open_dropdown, dropdown)
	sk.blur(ui) // closes it too (focus left)
	sk.update(ui)
	clear(&ui.events)
	testing.expect(t, !sk.is_valid(ui, dropdown))
	testing.expect(t, !sk.is_valid(ui, ui.open_dropdown))
	_, focused := sk.focused(ui)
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
	defer sk.destroy(ui)
	a := sk.mount(ui, sk.col(id = "a", children = {sk.col(class = "tall")}))
	sk.update(ui)
	r := sk.rect(ui, a)
	grab := [2]f32{r.x + r.w - 6, r.y + 8} // on the thumb, at the top of the bar
	sk.pointer_down(ui, grab)
	testing.expect_value(t, ui.scroll_drag.node, a)
	sk.remove(ui, a)
	b := sk.mount(ui, sk.col(id = "b", children = {sk.col(class = "tall")}))
	sk.update(ui)
	testing.expect_value(t, b.index, a.index)
	sk.pointer_move(ui, {grab.x, grab.y + 40})
	testing.expect_value(t, sk.scroll_offset(ui, b), [2]f32{0, 0})
	sk.pointer_up(ui, {grab.x, grab.y + 40})
	testing.expect_value(t, sk.scroll_offset(ui, b), [2]f32{0, 0})
}

// The same for a resize grip.
@(test)
events_resize_drag_ends_with_its_node :: proc(t: ^testing.T) {
	ui := new_ui(`#a, #b { width: 100px; height: 60px; overflow: hidden; resize: both }`, {300, 300})
	defer sk.destroy(ui)
	a := sk.mount(ui, sk.col(id = "a"))
	sk.update(ui)
	r := sk.rect(ui, a)
	grip := [2]f32{r.x + r.w - 4, r.y + r.h - 4}
	sk.pointer_down(ui, grip)
	testing.expect_value(t, ui.resizing.node, a)
	sk.remove(ui, a)
	b := sk.mount(ui, sk.col(id = "b"))
	sk.update(ui)
	testing.expect_value(t, b.index, a.index)
	sk.pointer_move(ui, {grip.x + 40, grip.y + 40})
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, b).w, r.w)
	testing.expect_value(t, sk.rect(ui, b).h, r.h)
	sk.pointer_up(ui, {grip.x + 40, grip.y + 40})
}

// The same for a slider's thumb and a middle-button press: what the UI holds
// of a node is a handle, so the node built at its index is not the one
// dragged or pressed.
@(test)
events_slider_drag_and_aux_press_end_with_their_node :: proc(t: ^testing.T) {
	ui := new_ui(`#a, #b { width: 200px; height: 20px }`, {300, 300})
	defer sk.destroy(ui)
	a := sk.mount(ui, sk.slider(50, id = "a"))
	sk.update(ui)
	r := sk.rect(ui, a)
	mid := [2]f32{r.x + r.w / 2, r.y + r.h / 2}
	sk.pointer_down(ui, mid)
	sk.remove(ui, a)
	b := sk.mount(ui, sk.slider(50, id = "b"))
	sk.update(ui)
	testing.expect_value(t, b.index, a.index)
	sk.pointer_move(ui, {r.x + r.w - 2, mid.y})
	testing.expect_value(t, sk.slider_value(ui, b), 50)
	sk.pointer_up(ui, {r.x + r.w - 2, mid.y})

	sk.pointer_down(ui, mid, button = .Middle)
	sk.remove(ui, b)
	c := sk.mount(ui, sk.slider(50, id = "a"))
	sk.update(ui)
	testing.expect_value(t, c.index, b.index)
	clear(&ui.events)
	sk.pointer_up(ui, mid, button = .Middle)
	for ev in sk.poll(ui) do testing.expectf(t, ev.kind != .Aux_Click, "an Aux_Click on the node built at the pressed one's index: %v", ev)
}

// The lines a text node was laid out with can outlast its text (an IME
// composition ends before the next layout): pressing in it must not read
// past the text.
@(test)
events_press_in_a_textarea_with_stale_lines_stays_in_its_text :: proc(t: ^testing.T) {
	ui := new_ui(`#ta { width: 200px; height: 100px }`, {300, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.textarea("hello world", id = "ta"), sk.text("x", id = "other")}))
	ta := sk.find(ui, "ta")
	testing.expect(t, sk.focus(ui, ta))
	sk.set_selection(ui, ta, 11, 11)
	sk.set_preedit(ui, "abc") // shown after the value: its line is 14 bytes long
	sk.set_text(ui, sk.find(ui, "other"), "y") // a layout while the composition shows
	sk.update(ui)
	sk.set_preedit(ui, "") // the composition ends; no layout has run since
	r := sk.rect(ui, ta)
	sk.pointer_down(ui, {r.x + r.w - 6, r.y + 8})
	sk.pointer_up(ui, {r.x + r.w - 6, r.y + 8})
	anchor, caret := sk.selection(ui, ta)
	testing.expect_value(t, caret, 11) // the end of its one line
	testing.expect_value(t, anchor, 11)
}

// A field's lines hold its composition, so ending the composition lays the
// field out again before it paints (painting used to slice the text with the
// longer lines).
@(test)
events_ending_a_composition_lays_the_field_out :: proc(t: ^testing.T) {
	ui := new_ui(`#ta { width: 200px; height: 100px }`, {300, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.textarea("hello world", id = "ta")}))
	ta := sk.find(ui, "ta")
	testing.expect(t, sk.focus(ui, ta))
	sk.set_selection(ui, ta, 11, 11)
	sk.set_preedit(ui, "abc")
	c := sk.render(ui)
	raster.destroy_canvas(&c)
	sk.set_preedit(ui, "")
	c = sk.render(ui)
	raster.destroy_canvas(&c)
	sk.set_preedit(ui, "abcdefghijklmnopqrstuvwxyz abcdefghijklmnopqrstuvwxyz") // wraps
	c = sk.render(ui)
	raster.destroy_canvas(&c)
	sk.blur(ui) // ends the composition
	c = sk.render(ui)
	raster.destroy_canvas(&c)
	testing.expect_value(t, sk.get_text(ui, ta), "hello world")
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
	defer sk.destroy(ui)
	a := sk.mount(ui, sk.row(id = "row", children = {sk.col(id = "a"), sk.col(id = "b")}))
	a = sk.find(ui, "a")
	sk.update(ui)
	r := sk.rect(ui, a)
	testing.expect_value(t, r.w, 150)
	grip := [2]f32{r.x + r.w - 4, r.y + r.h - 4}
	sk.pointer_down(ui, grip)
	sk.pointer_move(ui, {grip.x - 50, grip.y})
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, a).w, 100)
	sk.pointer_up(ui, {grip.x - 50, grip.y})
}

// A content-box item with a percentage padding follows the drag exactly
// instead of jumping by the padding.
@(test)
resize_drag_of_a_content_box_with_percent_padding_does_not_jump :: proc(t: ^testing.T) {
	ui := new_ui(`
#a { box-sizing: content-box; width: 100px; height: 60px; padding-left: 10%; overflow: hidden; resize: both; align-self: flex-start }
`, {300, 300})
	defer sk.destroy(ui)
	a := sk.mount(ui, sk.col(id = "a"))
	sk.update(ui)
	r := sk.rect(ui, a)
	testing.expect_value(t, r.w, 130) // 100 + 10% of 300
	grip := [2]f32{r.x + r.w - 4, r.y + r.h - 4}
	sk.pointer_down(ui, grip)
	sk.pointer_move(ui, {grip.x + 10, grip.y})
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, a).w, 140)
	sk.pointer_up(ui, {grip.x + 10, grip.y})
}

// A press the platform takes away (pointer_cancel) is no click: nothing
// acts, even with the pointer still over what was pressed; a drag keeps
// what it did; the next click works.
@(test)
a_cancelled_press_acts_on_nothing :: proc(t: ^testing.T) {
	ui := new_ui("#s { width: 200px }")
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.button("Go", Msg.Inc, id = "go"),
		sk.checkbox("Box", id = "box"),
		sk.slider(0, 0, 100, 1, id = "s"),
	}))
	go, box, s := sk.find(ui, "go"), sk.find(ui, "box"), sk.find(ui, "s")
	sk.update(ui)
	clear(&ui.events)
	center :: proc(ui: ^sk.UI, n: sk.Node) -> [2]f32 {
		r := sk.rect(ui, n)
		return {r.x + r.w / 2, r.y + r.h / 2}
	}
	sk.pointer_down(ui, center(ui, go))
	sk.pointer_cancel(ui)
	sk.pointer_down(ui, center(ui, box))
	sk.pointer_cancel(ui)
	testing.expect(t, !sk.is_checked(ui, box), "a cancelled press flipped the checkbox")
	for ev in sk.poll(ui) do testing.expectf(t, ev.kind != .Action, "a cancelled press acted: %v", ev)
	clear(&ui.events)

	r := sk.rect(ui, s)
	sk.pointer_down(ui, {r.x + 2, r.y + r.h / 2})
	sk.pointer_move(ui, {r.x + r.w * 0.75, r.y + r.h / 2})
	moved := sk.slider_value(ui, s)
	testing.expect(t, moved > 50)
	sk.pointer_cancel(ui)
	sk.pointer_move(ui, {r.x + r.w - 1, r.y + r.h / 2})
	testing.expect_value(t, sk.slider_value(ui, s), moved) // the drag ended where it was

	clear(&ui.events)
	testing.expect_value(t, sk.click(ui, go), sk.Click_Result.Clicked)
	acted := 0
	for ev in sk.poll(ui) do if ev.kind == .Action do acted += 1
	testing.expect_value(t, acted, 1)
}

// A turned box's grip stays under the pointer while it is dragged: the drag
// is anchored in the window, not in the box, whose transform moves as it
// grows (about its center). Holding still changes nothing.
@(test)
resize_drag_of_a_rotated_box_follows_the_pointer :: proc(t: ^testing.T) {
	ui := new_ui(`#a { width: 100px; height: 60px; margin: 60px; overflow: hidden; resize: both; align-self: flex-start; transform: rotate(30deg) }`, {400, 400})
	defer sk.destroy(ui)
	a := sk.mount(ui, sk.col(id = "a"))
	sk.update(ui)
	// The grip's point 4px in from the border box's corner, on screen
	// (rotated about the box's center).
	grip :: proc(r: sk.Rect) -> [2]f32 {
		c := math.cos(f32(math.PI) / 6)
		s := math.sin(f32(math.PI) / 6)
		p := [2]f32{r.w / 2 - 4, r.h / 2 - 4}
		return {r.x + r.w / 2 + c * p.x - s * p.y, r.y + r.h / 2 + s * p.x + c * p.y}
	}
	start := grip(sk.rect(ui, a))
	sk.pointer_down(ui, start)
	testing.expect_value(t, ui.resizing.node, a)
	for step in 1 ..= 3 {
		to := start + f32(step) * [2]f32{12, 7}
		for _ in 0 ..< 2 { // the same point twice: no change the second time
			sk.pointer_move(ui, to)
			sk.update(ui)
			at := grip(sk.rect(ui, a))
			testing.expectf(t, abs(at.x - to.x) < 1 && abs(at.y - to.y) < 1, "step %d: the grip is at %v, the pointer at %v", step, at, to)
		}
	}
	sk.pointer_move(ui, start)
	sk.update(ui)
	r := sk.rect(ui, a)
	testing.expect_value(t, r.w, 100)
	testing.expect_value(t, r.h, 60)
	sk.pointer_up(ui, start)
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
		ui := sk.create({title = "One", size = {200, 100}, quiet = true, ignore_args = true, no_window = true, commands_name = "close.txt", commands = commands})
		defer sk.destroy(ui)
		label := sk.mount(ui, sk.text("", id = "said"))
		b := strings.builder_make(context.temp_allocator)
		for sk.wait(ui) {
			for ev in sk.poll(ui) {
				#partial switch ev.kind {
				case .Window_Focus: strings.write_string(&b, "focus ")
				case .Window_Blur:  strings.write_string(&b, "blur ")
				case .Close_Request:
					app.asked += 1
					testing.expect_value(t, ev.node, sk.root(ui), loc = loc)
					if app.unsaved {
						sk.refuse_close(ui)
						sk.set_text(ui, label, "unsaved")
						sk.set_window_title(ui, "Two *")
						app.unsaved = false
					}
				}
			}
		}
		testing.expect_value(t, sk.run_failure(ui), "", loc = loc)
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

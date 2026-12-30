package gler_tests

import "core:testing"
import "../gler"

@(private = "file")
Track_Act :: enum {Box, Inner}

@(private = "file")
Pads :: struct {
	pad, plain, boxed, inner: gler.Node,
}

// A pad that tracks the pointer, a plain box beside it, and a tracking pad
// inside a clickable box holding a button.
@(private = "file")
pads_ui :: proc(p: ^Pads) -> ^gler.UI {
	ui := new_ui(`#root { padding: 20px; align-items: flex-start } #pad, #plain, #boxed { width: 100px; height: 40px; flex-shrink: 0 } #inner { width: 40px; height: 20px }`)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.col(id = "pad", ref = &p.pad),
		gler.col(id = "plain", ref = &p.plain),
		gler.clickable(gler.row(children = {
			gler.col(id = "boxed", ref = &p.boxed, children = {gler.button("In", Track_Act.Inner, id = "inner", ref = &p.inner)}),
		}), Track_Act.Box),
	}))
	gler.set_track_pointer(ui, p.pad, true)
	gler.set_track_pointer(ui, p.boxed, true)
	gler.update(ui)
	return ui
}

// The Pointer_* events and Actions raised since the last call, then cleared.
@(private = "file")
take :: proc(ui: ^gler.UI) -> []gler.Event {
	out := make([dynamic]gler.Event, context.temp_allocator)
	for ev in gler.poll(ui) {
		#partial switch ev.kind {
		case .Pointer_Down, .Pointer_Move, .Pointer_Up, .Pointer_Cancel, .Action: append(&out, ev)
		}
	}
	clear(&ui.events)
	return out[:]
}

@(private = "file")
corner :: proc(ui: ^gler.UI, n: gler.Node) -> [2]f32 {
	r := gler.rect(ui, n)
	return {r.x, r.y}
}

// A press on the pad, moves inside it, outside it and outside the window,
// and the release all go to it, with the window and the pad's points.
@(test)
track_pointer_press_moves_and_release_are_captured :: proc(t: ^testing.T) {
	p: Pads
	ui := pads_ui(&p)
	defer gler.destroy(ui)
	o := corner(ui, p.pad)
	gler.pointer_down(ui, o + {10, 20}, mods = {.Ctrl})
	gler.pointer_move(ui, o + {40, 30})
	gler.pointer_move(ui, {390, 290}) // over the plain box's side of the window
	gler.pointer_move(ui, {500, -20}) // outside the window
	gler.pointer_up(ui, {500, -20}, mods = {.Shift})
	gler.pointer_move(ui, o + {5, 5}) // no button held: nothing
	evs := take(ui)
	want := []struct {
		kind:       gler.Event_Kind,
		pos, local: [2]f32,
	}{
		{.Pointer_Down, o + {10, 20}, {10, 20}},
		{.Pointer_Move, o + {40, 30}, {40, 30}},
		{.Pointer_Move, {390, 290}, [2]f32{390, 290} - o},
		{.Pointer_Move, {500, -20}, [2]f32{500, -20} - o},
		{.Pointer_Up, {500, -20}, [2]f32{500, -20} - o},
	}
	testing.expect_value(t, len(evs), len(want))
	if len(evs) != len(want) do return
	for w, k in want {
		testing.expect_value(t, evs[k].kind, w.kind)
		testing.expect_value(t, evs[k].node, p.pad)
		testing.expect_value(t, evs[k].pos, w.pos)
		testing.expect_value(t, evs[k].local, w.local)
	}
	testing.expect_value(t, evs[0].mods, gler.Mods{.Ctrl})
	testing.expect_value(t, evs[0].index, 1)
	testing.expect_value(t, evs[4].mods, gler.Mods{.Shift})

	// A node that does not track the pointer reports nothing of the kind.
	q := corner(ui, p.plain)
	gler.pointer_down(ui, q + {5, 5})
	gler.pointer_move(ui, q + {50, 5})
	gler.pointer_up(ui, q + {50, 5})
	testing.expect_value(t, len(take(ui)), 0)
}

// A tracking pad inside a clickable box takes the press: the box does not
// act; a button inside the pad keeps its click.
@(test)
track_pointer_inside_a_clickable_box :: proc(t: ^testing.T) {
	p: Pads
	ui := pads_ui(&p)
	defer gler.destroy(ui)
	r := gler.rect(ui, p.boxed)
	at := [2]f32{r.x + r.w - 5, r.y + r.h - 5} // beside the button
	gler.pointer_down(ui, at)
	gler.pointer_up(ui, at)
	evs := take(ui)
	testing.expect_value(t, len(evs), 2)
	if len(evs) == 2 {
		testing.expect_value(t, evs[0].kind, gler.Event_Kind.Pointer_Down)
		testing.expect_value(t, evs[1].kind, gler.Event_Kind.Pointer_Up)
	}
	testing.expect_value(t, gler.click(ui, p.inner), gler.Click_Result.Clicked)
	evs = take(ui)
	testing.expect_value(t, len(evs), 1)
	if len(evs) == 1 {
		a, ok := gler.action(evs[0], Track_Act)
		testing.expect(t, ok && a == .Inner)
	}
}

// The pad losing the pointer reports a Pointer_Cancel: removed (the event
// stays, with its stale handle), disabled, the platform taking the pointer.
// Nothing follows it.
@(test)
track_pointer_cancels :: proc(t: ^testing.T) {
	p: Pads
	ui := pads_ui(&p)
	defer gler.destroy(ui)
	o := corner(ui, p.pad) + {10, 10}

	gler.pointer_down(ui, o)
	gler.pointer_move(ui, o + {5, 0})
	gler.pointer_cancel(ui)
	gler.pointer_move(ui, o + {9, 0})
	gler.pointer_up(ui, o + {9, 0})
	evs := take(ui)
	testing.expect_value(t, len(evs), 3)
	if len(evs) == 3 {
		testing.expect_value(t, evs[2].kind, gler.Event_Kind.Pointer_Cancel)
		testing.expect_value(t, evs[2].pos, o + {5, 0})
	}

	gler.pointer_down(ui, o)
	gler.set_disabled(ui, p.pad, true)
	gler.pointer_move(ui, o + {5, 0})
	gler.pointer_up(ui, o + {5, 0})
	evs = take(ui)
	testing.expect_value(t, len(evs), 2)
	if len(evs) == 2 do testing.expect_value(t, evs[1].kind, gler.Event_Kind.Pointer_Cancel)
	gler.set_disabled(ui, p.pad, false)

	gler.pointer_down(ui, o)
	gler.remove(ui, p.pad)
	gler.pointer_move(ui, o + {5, 0})
	gler.pointer_up(ui, o + {5, 0})
	evs = take(ui)
	testing.expect_value(t, len(evs), 1) // the Pointer_Down went with the node
	if len(evs) == 1 {
		testing.expect_value(t, evs[0].kind, gler.Event_Kind.Pointer_Cancel)
		testing.expect_value(t, evs[0].node, p.pad)
		testing.expect(t, !gler.is_valid(ui, evs[0].node))
	}
}

// One finger on the pad presses it at once and drags it, no scrolling.
@(test)
track_pointer_follows_a_finger :: proc(t: ^testing.T) {
	p: Pads
	ui := pads_ui(&p)
	defer gler.destroy(ui)
	o := corner(ui, p.pad)
	gler.touch_down(ui, o + {10, 10})
	gler.touch_move(ui, o + {60, 10})
	gler.touch_up(ui, o + {60, 10})
	evs := take(ui)
	testing.expect_value(t, len(evs), 3)
	if len(evs) == 3 {
		testing.expect_value(t, evs[0].kind, gler.Event_Kind.Pointer_Down)
		testing.expect_value(t, evs[1].local, [2]f32{60, 10})
		testing.expect_value(t, evs[2].kind, gler.Event_Kind.Pointer_Up)
	}
}

// With `finger_scrolls` a finger that moves scrolls what the pad is in; its tap still presses the pad,
// and a mouse drags it.
@(test)
track_pointer_lets_a_finger_scroll :: proc(t: ^testing.T) {
	ui := new_ui("#box { height: 100px; overflow: auto } #pad { height: 400px; flex-shrink: 0 }")
	defer gler.destroy(ui)
	pad: gler.Node
	box := gler.mount(ui, gler.col(id = "box", children = {gler.col(id = "pad", ref = &pad)}))
	gler.set_track_pointer(ui, pad, true, finger_scrolls = true)
	gler.update(ui)
	gler.touch_down(ui, {10, 80})
	gler.touch_move(ui, {10, 50})
	gler.touch_move(ui, {10, 20})
	gler.touch_up(ui, {10, 20})
	testing.expect_value(t, len(take(ui)), 0)
	testing.expect(t, gler.scroll_offset(ui, box).y > 20)
	gler.touch_down(ui, {10, 80})
	gler.touch_up(ui, {10, 80})
	evs := take(ui)
	testing.expect_value(t, len(evs), 2)
	if len(evs) == 2 {
		testing.expect_value(t, evs[0].kind, gler.Event_Kind.Pointer_Down)
		testing.expect_value(t, evs[1].kind, gler.Event_Kind.Pointer_Up)
	}
	gler.pointer_down(ui, {10, 80})
	gler.pointer_move(ui, {10, 50})
	gler.pointer_up(ui, {10, 50})
	testing.expect_value(t, len(take(ui)), 3)
}

// A finger held on such a row is the right button, on its text too (elsewhere a held finger selects
// the word there: the left button twice, which here would press the row).
@(test)
track_pointer_held_finger_opens_the_menu :: proc(t: ^testing.T) {
	ui := new_ui("#box { height: 100px; overflow: auto } #pad { height: 400px; flex-shrink: 0 }")
	defer gler.destroy(ui)
	pad: gler.Node
	gler.mount(ui, gler.col(id = "box", children = {gler.col(id = "pad", ref = &pad, children = {gler.text("A page's name")})}))
	gler.set_track_pointer(ui, pad, true, finger_scrolls = true)
	gler.update(ui)
	clear(&ui.events)
	gler.touch_down(ui, {20, 8})
	gler.step_clock(ui, 600)
	gler.update(ui)
	gler.touch_move(ui, {20, 40})
	gler.touch_up(ui, {20, 40})
	menus := 0
	for ev in gler.poll(ui) {
		testing.expectf(t, ev.kind != .Pointer_Down && ev.kind != .Pointer_Move && ev.kind != .Pointer_Up, "the held finger pressed the row: %v", ev.kind)
		menus += int(ev.kind == .Context_Menu)
	}
	testing.expect_value(t, menus, 1)
	testing.expect_value(t, gler.selected_text(ui), "")
}

// The `drag` and `click` commands reach a node that tracks the pointer.
@(test)
track_pointer_drag_command :: proc(t: ^testing.T) {
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands_name = "pad.txt", commands = "drag #pad --by 50 0\nclick #pad\n"})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "pad.css", `#pad { width: 100px; height: 40px; flex-shrink: 0 }`)
	pad: gler.Node
	gler.mount(ui, gler.col(children = {gler.col(id = "pad", ref = &pad)}))
	gler.set_track_pointer(ui, pad, true)
	log := make([dynamic]gler.Event, context.temp_allocator)
	for gler.wait(ui) {
		for ev in gler.poll(ui) {
			#partial switch ev.kind {
			case .Pointer_Down, .Pointer_Move, .Pointer_Up, .Pointer_Cancel, .Action: append(&log, ev)
			}
		}
	}
	testing.expect_value(t, gler.run_failure(ui), "")
	// The drag: a press at its center, three steps, the release 50 px on;
	// then the click's press and release.
	testing.expect_value(t, len(log), 7)
	if len(log) != 7 do return
	kinds := [7]gler.Event_Kind{.Pointer_Down, .Pointer_Move, .Pointer_Move, .Pointer_Move, .Pointer_Up, .Pointer_Down, .Pointer_Up}
	for k in 0 ..< 7 do testing.expect_value(t, log[k].kind, kinds[k])
	testing.expect_value(t, log[0].local, [2]f32{50, 20})
	testing.expect_value(t, log[4].local, [2]f32{100, 20})
}

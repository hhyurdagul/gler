package skald_tests

import "core:testing"
import sk "../skald"

@(private = "file")
Track_Act :: enum {Box, Inner}

@(private = "file")
Pads :: struct {
	pad, plain, boxed, inner: sk.Node,
}

// A pad that tracks the pointer, a plain box beside it, and a tracking pad
// inside a clickable box holding a button.
@(private = "file")
pads_ui :: proc(p: ^Pads) -> ^sk.UI {
	ui := new_ui(`#root { padding: 20px; align-items: flex-start } #pad, #plain, #boxed { width: 100px; height: 40px; flex-shrink: 0 } #inner { width: 40px; height: 20px }`)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.col(id = "pad", ref = &p.pad),
		sk.col(id = "plain", ref = &p.plain),
		sk.clickable(sk.row(children = {
			sk.col(id = "boxed", ref = &p.boxed, children = {sk.button("In", Track_Act.Inner, id = "inner", ref = &p.inner)}),
		}), Track_Act.Box),
	}))
	sk.set_track_pointer(ui, p.pad, true)
	sk.set_track_pointer(ui, p.boxed, true)
	sk.update(ui)
	return ui
}

// The Pointer_* events and Actions raised since the last call, then cleared.
@(private = "file")
take :: proc(ui: ^sk.UI) -> []sk.Event {
	out := make([dynamic]sk.Event, context.temp_allocator)
	for ev in sk.poll(ui) {
		#partial switch ev.kind {
		case .Pointer_Down, .Pointer_Move, .Pointer_Up, .Pointer_Cancel, .Action: append(&out, ev)
		}
	}
	clear(&ui.events)
	return out[:]
}

@(private = "file")
corner :: proc(ui: ^sk.UI, n: sk.Node) -> [2]f32 {
	r := sk.rect(ui, n)
	return {r.x, r.y}
}

// A press on the pad, moves inside it, outside it and outside the window,
// and the release all go to it, with the window and the pad's points.
@(test)
track_pointer_press_moves_and_release_are_captured :: proc(t: ^testing.T) {
	p: Pads
	ui := pads_ui(&p)
	defer sk.destroy(ui)
	o := corner(ui, p.pad)
	sk.pointer_down(ui, o + {10, 20}, mods = {.Ctrl})
	sk.pointer_move(ui, o + {40, 30})
	sk.pointer_move(ui, {390, 290}) // over the plain box's side of the window
	sk.pointer_move(ui, {500, -20}) // outside the window
	sk.pointer_up(ui, {500, -20}, mods = {.Shift})
	sk.pointer_move(ui, o + {5, 5}) // no button held: nothing
	evs := take(ui)
	want := []struct {
		kind:       sk.Event_Kind,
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
	testing.expect_value(t, evs[0].mods, sk.Mods{.Ctrl})
	testing.expect_value(t, evs[0].index, 1)
	testing.expect_value(t, evs[4].mods, sk.Mods{.Shift})

	// A node that does not track the pointer reports nothing of the kind.
	q := corner(ui, p.plain)
	sk.pointer_down(ui, q + {5, 5})
	sk.pointer_move(ui, q + {50, 5})
	sk.pointer_up(ui, q + {50, 5})
	testing.expect_value(t, len(take(ui)), 0)
}

// A tracking pad inside a clickable box takes the press: the box does not
// act; a button inside the pad keeps its click.
@(test)
track_pointer_inside_a_clickable_box :: proc(t: ^testing.T) {
	p: Pads
	ui := pads_ui(&p)
	defer sk.destroy(ui)
	r := sk.rect(ui, p.boxed)
	at := [2]f32{r.x + r.w - 5, r.y + r.h - 5} // beside the button
	sk.pointer_down(ui, at)
	sk.pointer_up(ui, at)
	evs := take(ui)
	testing.expect_value(t, len(evs), 2)
	if len(evs) == 2 {
		testing.expect_value(t, evs[0].kind, sk.Event_Kind.Pointer_Down)
		testing.expect_value(t, evs[1].kind, sk.Event_Kind.Pointer_Up)
	}
	testing.expect_value(t, sk.click(ui, p.inner), sk.Click_Result.Clicked)
	evs = take(ui)
	testing.expect_value(t, len(evs), 1)
	if len(evs) == 1 {
		a, ok := sk.action(evs[0], Track_Act)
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
	defer sk.destroy(ui)
	o := corner(ui, p.pad) + {10, 10}

	sk.pointer_down(ui, o)
	sk.pointer_move(ui, o + {5, 0})
	sk.pointer_cancel(ui)
	sk.pointer_move(ui, o + {9, 0})
	sk.pointer_up(ui, o + {9, 0})
	evs := take(ui)
	testing.expect_value(t, len(evs), 3)
	if len(evs) == 3 {
		testing.expect_value(t, evs[2].kind, sk.Event_Kind.Pointer_Cancel)
		testing.expect_value(t, evs[2].pos, o + {5, 0})
	}

	sk.pointer_down(ui, o)
	sk.set_disabled(ui, p.pad, true)
	sk.pointer_move(ui, o + {5, 0})
	sk.pointer_up(ui, o + {5, 0})
	evs = take(ui)
	testing.expect_value(t, len(evs), 2)
	if len(evs) == 2 do testing.expect_value(t, evs[1].kind, sk.Event_Kind.Pointer_Cancel)
	sk.set_disabled(ui, p.pad, false)

	sk.pointer_down(ui, o)
	sk.remove(ui, p.pad)
	sk.pointer_move(ui, o + {5, 0})
	sk.pointer_up(ui, o + {5, 0})
	evs = take(ui)
	testing.expect_value(t, len(evs), 1) // the Pointer_Down went with the node
	if len(evs) == 1 {
		testing.expect_value(t, evs[0].kind, sk.Event_Kind.Pointer_Cancel)
		testing.expect_value(t, evs[0].node, p.pad)
		testing.expect(t, !sk.is_valid(ui, evs[0].node))
	}
}

// One finger on the pad presses it at once and drags it, no scrolling.
@(test)
track_pointer_follows_a_finger :: proc(t: ^testing.T) {
	p: Pads
	ui := pads_ui(&p)
	defer sk.destroy(ui)
	o := corner(ui, p.pad)
	sk.touch_down(ui, o + {10, 10})
	sk.touch_move(ui, o + {60, 10})
	sk.touch_up(ui, o + {60, 10})
	evs := take(ui)
	testing.expect_value(t, len(evs), 3)
	if len(evs) == 3 {
		testing.expect_value(t, evs[0].kind, sk.Event_Kind.Pointer_Down)
		testing.expect_value(t, evs[1].local, [2]f32{60, 10})
		testing.expect_value(t, evs[2].kind, sk.Event_Kind.Pointer_Up)
	}
}

// The `drag` and `click` commands reach a node that tracks the pointer.
@(test)
track_pointer_drag_command :: proc(t: ^testing.T) {
	ui := sk.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands_name = "pad.txt", commands = "drag #pad --by 50 0\nclick #pad\n"})
	defer sk.destroy(ui)
	sk.add_stylesheet(ui, "pad.css", `#pad { width: 100px; height: 40px; flex-shrink: 0 }`)
	pad: sk.Node
	sk.mount(ui, sk.col(children = {sk.col(id = "pad", ref = &pad)}))
	sk.set_track_pointer(ui, pad, true)
	log := make([dynamic]sk.Event, context.temp_allocator)
	for sk.wait(ui) {
		for ev in sk.poll(ui) {
			#partial switch ev.kind {
			case .Pointer_Down, .Pointer_Move, .Pointer_Up, .Pointer_Cancel, .Action: append(&log, ev)
			}
		}
	}
	testing.expect_value(t, sk.run_failure(ui), "")
	// The drag: a press at its center, three steps, the release 50 px on;
	// then the click's press and release.
	testing.expect_value(t, len(log), 7)
	if len(log) != 7 do return
	kinds := [7]sk.Event_Kind{.Pointer_Down, .Pointer_Move, .Pointer_Move, .Pointer_Move, .Pointer_Up, .Pointer_Down, .Pointer_Up}
	for k in 0 ..< 7 do testing.expect_value(t, log[k].kind, kinds[k])
	testing.expect_value(t, log[0].local, [2]f32{50, 20})
	testing.expect_value(t, log[4].local, [2]f32{100, 20})
}

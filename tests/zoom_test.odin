#+build !js
package gler_tests

import "core:os"
import "core:strings"
import "core:testing"
import SDL "vendor:sdl3"
import "../gler"

// Zoom events: pinches, and the wheel with Primary held (gler/zoom.odin).

@(private = "file")
mounted :: proc() -> ^gler.UI {
	ui := new_ui("#list { height: 100px; width: 200px; overflow: auto; } #tall { height: 500px; flex-shrink: 0; } #map { width: 200px; height: 100px; } #in { width: 20px; height: 20px; }", {200, 200})
	gler.mount(ui, gler.col(children = {gler.col(id = "list", children = {gler.col(id = "tall")}), gler.col(id = "map", children = {gler.col(id = "in")})}))
	gler.set_zoomable(ui, gler.find(ui, "map"), true)
	gler.update(ui)
	_ = events(ui)
	return ui
}

@(private = "file")
events :: proc(ui: ^gler.UI) -> []gler.Event {
	out := make([dynamic]gler.Event, context.temp_allocator)
	for e in gler.poll(ui) do append(&out, e)
	clear(&ui.events) // (no `wait` between)
	return out[:]
}

@(private = "file")
near :: proc(a, b: f32) -> bool {
	return abs(a - b) < 0.001
}

@(test)
zoom_goes_to_what_is_zoomable :: proc(t: ^testing.T) {
	ui := mounted()
	defer gler.destroy(ui)
	testing.expect(t, gler.pointer_zoom(ui, {10, 110}, 2)) // over a box in it
	ev := events(ui)
	testing.expect(t, len(ev) == 1 && ev[0].kind == .Zoom && ev[0].node == gler.find(ui, "map"))
	testing.expect_value(t, ev[0].zoom, 2)
	testing.expect_value(t, ev[0].local, [2]f32{10, 10})
	testing.expect(t, !gler.pointer_zoom(ui, {10, 50}, 2)) // the list
	testing.expect(t, !gler.pointer_zoom(ui, {10, 110}, 0))
	testing.expect_value(t, len(events(ui)), 0)
	gler.set_disabled(ui, gler.find(ui, "map"), true)
	testing.expect(t, !gler.pointer_zoom(ui, {10, 110}, 2))
	gler.set_disabled(ui, gler.find(ui, "map"), false)
	gler.set_zoomable(ui, gler.find(ui, "map"), false)
	testing.expect(t, !gler.pointer_zoom(ui, {10, 110}, 2))
}

@(test)
two_fingers_zoom_and_move :: proc(t: ^testing.T) {
	ui := mounted()
	defer gler.destroy(ui)
	gler.touch_down(ui, {80, 150})
	gler.touch_second_down(ui, {120, 150})
	gler.touch_second_move(ui, {160, 150})
	ev := events(ui)
	testing.expect_value(t, len(ev), 1)
	testing.expect(t, near(ev[0].zoom, 2))
	testing.expect_value(t, ev[0].pos, [2]f32{120, 150})
	testing.expect_value(t, ev[0].moved, [2]f32{20, 0})
	// Both go right: no other size, only a move.
	gler.touch_move(ui, {90, 150})
	gler.touch_second_move(ui, {170, 150})
	zoom, moved := f32(1), [2]f32{}
	for e in events(ui) {
		zoom *= e.zoom
		moved += e.moved
	}
	testing.expect(t, near(zoom, 1))
	testing.expect_value(t, moved, [2]f32{10, 0})
	// One lifts: the other does nothing more, and no tap comes of it.
	gler.touch_second_up(ui)
	gler.touch_move(ui, {20, 150})
	gler.touch_up(ui, {20, 150})
	testing.expect_value(t, len(events(ui)), 0)
}

@(test)
a_pinch_calls_off_the_press :: proc(t: ^testing.T) {
	ui := mounted()
	defer gler.destroy(ui)
	gler.set_track_pointer(ui, gler.find(ui, "map"), true)
	gler.touch_down(ui, {80, 150})
	gler.touch_second_down(ui, {120, 150})
	gler.touch_move(ui, {40, 150})
	ev := events(ui)
	testing.expect(t, len(ev) == 3 && ev[0].kind == .Pointer_Down && ev[1].kind == .Pointer_Cancel && ev[2].kind == .Zoom)
	gler.touch_up(ui, {40, 150})
	testing.expect_value(t, len(events(ui)), 0)
	// Over the list a second finger is nothing: the first scrolls on.
	gler.touch_down(ui, {80, 90})
	gler.touch_second_down(ui, {120, 90})
	gler.touch_move(ui, {80, 50})
	testing.expect(t, gler.scroll_offset(ui, gler.find(ui, "list")).y > 0)
	gler.touch_up(ui, {80, 50})
}

@(test)
wheel_with_primary_zooms :: proc(t: ^testing.T) {
	{
		ui := mounted()
		defer gler.destroy(ui)
		b: gler.Pointer_Batch
		gler.pointer_batch_wheel(ui, &b, {100, 150}, {0, -100}, {gler.PRIMARY_MOD}) // a notch
		gler.pointer_batch_wheel(ui, &b, {100, 150}, {0, -100}, {gler.PRIMARY_MOD})
		gler.pointer_batch_flush(ui, &b)
		ev := events(ui)
		testing.expect(t, len(ev) == 1 && near(ev[0].zoom, 1.44))
		// Where nothing zooms it scrolls, as before.
		gler.pointer_batch_wheel(ui, &b, {100, 50}, {0, 40}, {gler.PRIMARY_MOD})
		gler.pointer_batch_flush(ui, &b)
		testing.expect(t, gler.scroll_offset(ui, gler.find(ui, "list")).y > 0)
		// A touchpad's steps, then a move: the zoom comes first.
		gler.pointer_batch_zoom(ui, &b, {100, 150}, 1.5)
		gler.pointer_batch_move(ui, &b, {10, 10})
		testing.expect_value(t, len(events(ui)), 1)
	}
}

@(test)
zoom_command :: proc(t: ^testing.T) {
	ui := gler.create({size = {200, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = "zoom #map 2\nzoom 100 50 2\nzoom 100 50 0.5\nzoom #map no\n"})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "a.css", "#map { width: 100px; height: 100px; }")
	gler.mount(ui, gler.col(id = "map"))
	gler.set_zoomable(ui, gler.find(ui, "map"), true)
	zoom := f32(1)
	for gler.wait(ui) do for ev in gler.poll(ui) do if ev.kind == .Zoom do zoom *= ev.zoom
	testing.expect_value(t, zoom, 2)
	testing.expect(t, strings.contains(gler.run_failure(ui), "usage: zoom"), gler.run_failure(ui))
}

// SDL's events of a touchpad's pinch: on Wayland and
// X11 they tell the scale since the pinch began.
@(test)
sdl_pinch_events_zoom :: proc(t: ^testing.T) {
	ui := review_render_try_window(t)
	if ui == nil do return
	defer review_render_done(ui)
	n := gler.mount(ui, gler.col(id = "map"))
	gler.add_stylesheet(ui, "a.css", "#map { width: 200px; height: 150px; }")
	gler.set_zoomable(ui, n, true)
	zoom := f32(1)
	turn :: proc(ui: ^gler.UI, zoom: ^f32) {
		for _ in 0 ..< 12 {
			gler.post(ui, Zoom_Turn.Go)
			if gler.wait(ui) do for ev in gler.poll(ui) do if ev.kind == .Zoom do zoom^ *= ev.zoom
		}
	}
	turn(ui, &zoom)
	for _ in 0 ..< 2 {
		for step in ([]struct {type: SDL.EventType, scale: f32}{{.PINCH_BEGIN, 0}, {.PINCH_UPDATE, 1.5}, {.PINCH_UPDATE, 2}, {.PINCH_END, 0}}) {
			e := SDL.Event{pinch = {scale = step.scale, windowID = SDL.GetWindowID(ui.window.os.handle)}}
			e.type = step.type
			_ = SDL.PushEvent(&e)
		}
	}
	turn(ui, &zoom)
	testing.expect(t, near(zoom, 4 if ODIN_OS != .Darwin else 9))
}

@(private = "file")
Zoom_Turn :: enum {Go}

// Two fingers keep to what they went down on, count from where the first is
// (not from where it went down), and say how far they came in the node's space.
@(test)
a_pinch_stays_with_its_node :: proc(t: ^testing.T) {
	ui := new_ui("#a, #b { width: 100px; height: 100px; }", {200, 100})
	defer gler.destroy(ui)
	gler.mount(ui, gler.row(children = {gler.col(id = "a"), gler.col(id = "b")}))
	for id in ([]string{"a", "b"}) do gler.set_zoomable(ui, gler.find(ui, id), true)
	gler.update(ui)
	_ = events(ui)
	gler.touch_down(ui, {30, 50})
	gler.touch_move(ui, {35, 50}) // (within a tap's slop)
	gler.touch_second_down(ui, {75, 50})
	gler.touch_move(ui, {35, 50})
	testing.expect_value(t, len(events(ui)), 0)
	zoom, moved := f32(1), f32(0)
	for k in 1 ..= 10 {
		gler.touch_move(ui, {35 + 10 * f32(k), 50})
		gler.touch_second_move(ui, {75 + 10 * f32(k), 50})
		for e in events(ui) {
			testing.expect(t, e.node == gler.find(ui, "a"))
			zoom *= e.zoom
			moved += e.moved.x
		}
	}
	testing.expect(t, near(zoom, 1) && near(moved, 100))
	gler.touch_second_up(ui)
	gler.touch_up(ui, {135, 50})
	gler.add_stylesheet(ui, "half.css", "#a { transform-origin: 0 0; transform: scale(0.5); }")
	testing.expect(t, gler.pointer_zoom(ui, {20, 20}, 1, {5, 0}))
	ev := events(ui)
	testing.expect(t, len(ev) == 1 && ev[0].local == {40, 40} && ev[0].moved == {10, 0})
}

@(test)
zooms_are_recorded_as_they_were :: proc(t: ^testing.T) {
	path := tmp_path("gler-record-zoom-%d.txt", os.get_pid())
	defer os.remove(path)
	ui := mounted()
	defer gler.destroy(ui)
	testing.expect_value(t, gler.start_recording(ui, path), "")
	for _ in 0 ..< 60 do gler.pointer_zoom(ui, {50, 150}, 1 / 1.2)
	gler.pointer_zoom(ui, {60, 150}, 1.5, {10, 0})
	_, _, _ = gler.stop_recording(ui)
	_ = events(ui)
	data, err := os.read_entire_file(path, context.temp_allocator)
	testing.expect_value(t, err, nil)
	testing.expectf(t, strings.contains(string(data), "zoom 50 150 1.77") && strings.contains(string(data), "zoom 60 150 1.5 10.0 0.0\n"), "%s", string(data))
	again := gler.create({size = {200, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = string(data)})
	defer gler.destroy(again)
	gler.add_stylesheet(again, "a.css", "#map { width: 200px; height: 200px; }")
	gler.set_zoomable(again, gler.mount(again, gler.col(id = "map")), true)
	zooms, moved := 0, f32(0)
	for gler.wait(again) do for ev in gler.poll(again) do if ev.kind == .Zoom {
		zooms += 1
		moved += ev.moved.x
	}
	testing.expect_value(t, gler.run_failure(again), "")
	testing.expect(t, zooms == 2 && moved == 10)
}

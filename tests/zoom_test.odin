#+build !js
package skald_tests

import "core:os"
import "core:strings"
import "core:testing"
import SDL "vendor:sdl3"
import sk "../skald"

// Zoom events: pinches, and the wheel with Primary held (skald/zoom.odin).

@(private = "file")
mounted :: proc() -> ^sk.UI {
	ui := new_ui("#list { height: 100px; width: 200px; overflow: auto; } #tall { height: 500px; flex-shrink: 0; } #map { width: 200px; height: 100px; } #in { width: 20px; height: 20px; }", {200, 200})
	sk.mount(ui, sk.col(children = {sk.col(id = "list", children = {sk.col(id = "tall")}), sk.col(id = "map", children = {sk.col(id = "in")})}))
	sk.set_zoomable(ui, sk.find(ui, "map"), true)
	sk.update(ui)
	_ = events(ui)
	return ui
}

@(private = "file")
events :: proc(ui: ^sk.UI) -> []sk.Event {
	out := make([dynamic]sk.Event, context.temp_allocator)
	for e in sk.poll(ui) do append(&out, e)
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
	defer sk.destroy(ui)
	testing.expect(t, sk.pointer_zoom(ui, {10, 110}, 2)) // over a box in it
	ev := events(ui)
	testing.expect(t, len(ev) == 1 && ev[0].kind == .Zoom && ev[0].node == sk.find(ui, "map"))
	testing.expect_value(t, ev[0].zoom, 2)
	testing.expect_value(t, ev[0].local, [2]f32{10, 10})
	testing.expect(t, !sk.pointer_zoom(ui, {10, 50}, 2)) // the list
	testing.expect(t, !sk.pointer_zoom(ui, {10, 110}, 0))
	testing.expect_value(t, len(events(ui)), 0)
	sk.set_disabled(ui, sk.find(ui, "map"), true)
	testing.expect(t, !sk.pointer_zoom(ui, {10, 110}, 2))
	sk.set_disabled(ui, sk.find(ui, "map"), false)
	sk.set_zoomable(ui, sk.find(ui, "map"), false)
	testing.expect(t, !sk.pointer_zoom(ui, {10, 110}, 2))
}

@(test)
two_fingers_zoom_and_move :: proc(t: ^testing.T) {
	ui := mounted()
	defer sk.destroy(ui)
	sk.touch_down(ui, {80, 150})
	sk.touch_second_down(ui, {120, 150})
	sk.touch_second_move(ui, {160, 150})
	ev := events(ui)
	testing.expect_value(t, len(ev), 1)
	testing.expect(t, near(ev[0].zoom, 2))
	testing.expect_value(t, ev[0].pos, [2]f32{120, 150})
	testing.expect_value(t, ev[0].moved, [2]f32{20, 0})
	// Both go right: no other size, only a move.
	sk.touch_move(ui, {90, 150})
	sk.touch_second_move(ui, {170, 150})
	zoom, moved := f32(1), [2]f32{}
	for e in events(ui) {
		zoom *= e.zoom
		moved += e.moved
	}
	testing.expect(t, near(zoom, 1))
	testing.expect_value(t, moved, [2]f32{10, 0})
	// One lifts: the other does nothing more, and no tap comes of it.
	sk.touch_second_up(ui)
	sk.touch_move(ui, {20, 150})
	sk.touch_up(ui, {20, 150})
	testing.expect_value(t, len(events(ui)), 0)
}

@(test)
a_pinch_calls_off_the_press :: proc(t: ^testing.T) {
	ui := mounted()
	defer sk.destroy(ui)
	sk.set_track_pointer(ui, sk.find(ui, "map"), true)
	sk.touch_down(ui, {80, 150})
	sk.touch_second_down(ui, {120, 150})
	sk.touch_move(ui, {40, 150})
	ev := events(ui)
	testing.expect(t, len(ev) == 3 && ev[0].kind == .Pointer_Down && ev[1].kind == .Pointer_Cancel && ev[2].kind == .Zoom)
	sk.touch_up(ui, {40, 150})
	testing.expect_value(t, len(events(ui)), 0)
	// Over the list a second finger is nothing: the first scrolls on.
	sk.touch_down(ui, {80, 90})
	sk.touch_second_down(ui, {120, 90})
	sk.touch_move(ui, {80, 50})
	testing.expect(t, sk.scroll_offset(ui, sk.find(ui, "list")).y > 0)
	sk.touch_up(ui, {80, 50})
}

@(test)
wheel_with_primary_zooms :: proc(t: ^testing.T) {
	{
		ui := mounted()
		defer sk.destroy(ui)
		b: sk.Pointer_Batch
		sk.pointer_batch_wheel(ui, &b, {100, 150}, {0, -40}, {sk.PRIMARY_MOD})
		sk.pointer_batch_wheel(ui, &b, {100, 150}, {0, -40}, {sk.PRIMARY_MOD})
		sk.pointer_batch_flush(ui, &b)
		ev := events(ui)
		testing.expect(t, len(ev) == 1 && near(ev[0].zoom, 1.44))
		// Where nothing zooms it scrolls, as before.
		sk.pointer_batch_wheel(ui, &b, {100, 50}, {0, 40}, {sk.PRIMARY_MOD})
		sk.pointer_batch_flush(ui, &b)
		testing.expect(t, sk.scroll_offset(ui, sk.find(ui, "list")).y > 0)
		// A touchpad's steps, then a move: the zoom comes first.
		sk.pointer_batch_zoom(ui, &b, {100, 150}, 1.5)
		sk.pointer_batch_move(ui, &b, {10, 10})
		testing.expect_value(t, len(events(ui)), 1)
	}
}

@(test)
zoom_command :: proc(t: ^testing.T) {
	ui := sk.create({size = {200, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = "zoom #map 2\nzoom 100 50 2\nzoom 100 50 0.5\nzoom #map no\n"})
	defer sk.destroy(ui)
	sk.add_stylesheet(ui, "a.css", "#map { width: 100px; height: 100px; }")
	sk.mount(ui, sk.col(id = "map"))
	sk.set_zoomable(ui, sk.find(ui, "map"), true)
	zoom := f32(1)
	for sk.wait(ui) do for ev in sk.poll(ui) do if ev.kind == .Zoom do zoom *= ev.zoom
	testing.expect_value(t, zoom, 2)
	testing.expect(t, strings.contains(sk.run_failure(ui), "usage: zoom"), sk.run_failure(ui))
}

// SDL's events of a touchpad's pinch (the bindings have none): on Wayland and
// X11 they tell the scale since the pinch began.
@(test)
sdl_pinch_events_zoom :: proc(t: ^testing.T) {
	ui := review_render_try_window(t)
	if ui == nil do return
	defer review_render_done(ui)
	n := sk.mount(ui, sk.col(id = "map"))
	sk.add_stylesheet(ui, "a.css", "#map { width: 200px; height: 150px; }")
	sk.set_zoomable(ui, n, true)
	zoom := f32(1)
	turn :: proc(ui: ^sk.UI, zoom: ^f32) {
		for _ in 0 ..< 12 {
			sk.post(ui, Zoom_Turn.Go)
			if sk.wait(ui) do for ev in sk.poll(ui) do if ev.kind == .Zoom do zoom^ *= ev.zoom
		}
	}
	turn(ui, &zoom)
	for _ in 0 ..< 2 {
		for step in ([]struct {type: u32, scale: f32}{{0x710, 0}, {0x711, 1.5}, {0x711, 2}, {0x712, 0}}) {
			e: SDL.Event
			raw := (^struct {type, reserved: u32, time: u64, scale: f32, window: SDL.WindowID})(&e)
			raw.type, raw.scale, raw.window = step.type, step.scale, SDL.GetWindowID(ui.window.os.handle)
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.row(children = {sk.col(id = "a"), sk.col(id = "b")}))
	for id in ([]string{"a", "b"}) do sk.set_zoomable(ui, sk.find(ui, id), true)
	sk.update(ui)
	_ = events(ui)
	sk.touch_down(ui, {30, 50})
	sk.touch_move(ui, {35, 50}) // (within a tap's slop)
	sk.touch_second_down(ui, {75, 50})
	sk.touch_move(ui, {35, 50})
	testing.expect_value(t, len(events(ui)), 0)
	zoom, moved := f32(1), f32(0)
	for k in 1 ..= 10 {
		sk.touch_move(ui, {35 + 10 * f32(k), 50})
		sk.touch_second_move(ui, {75 + 10 * f32(k), 50})
		for e in events(ui) {
			testing.expect(t, e.node == sk.find(ui, "a"))
			zoom *= e.zoom
			moved += e.moved.x
		}
	}
	testing.expect(t, near(zoom, 1) && near(moved, 100))
	sk.touch_second_up(ui)
	sk.touch_up(ui, {135, 50})
	sk.add_stylesheet(ui, "half.css", "#a { transform-origin: 0 0; transform: scale(0.5); }")
	testing.expect(t, sk.pointer_zoom(ui, {20, 20}, 1, {5, 0}))
	ev := events(ui)
	testing.expect(t, len(ev) == 1 && ev[0].local == {40, 40} && ev[0].moved == {10, 0})
}

@(test)
zooms_are_recorded_as_they_were :: proc(t: ^testing.T) {
	path := tmp_path("skald-record-zoom-%d.txt", os.get_pid())
	defer os.remove(path)
	ui := mounted()
	defer sk.destroy(ui)
	testing.expect_value(t, sk.start_recording(ui, path), "")
	for _ in 0 ..< 60 do sk.pointer_zoom(ui, {50, 150}, 1 / 1.2)
	sk.pointer_zoom(ui, {60, 150}, 1.5, {10, 0})
	_, _, _ = sk.stop_recording(ui)
	_ = events(ui)
	data, err := os.read_entire_file(path, context.temp_allocator)
	testing.expect_value(t, err, nil)
	testing.expectf(t, strings.contains(string(data), "zoom 50 150 1.77") && strings.contains(string(data), "zoom 60 150 1.5 10.0 0.0\n"), "%s", string(data))
	again := sk.create({size = {200, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = string(data)})
	defer sk.destroy(again)
	sk.add_stylesheet(again, "a.css", "#map { width: 200px; height: 200px; }")
	sk.set_zoomable(again, sk.mount(again, sk.col(id = "map")), true)
	zooms, moved := 0, f32(0)
	for sk.wait(again) do for ev in sk.poll(again) do if ev.kind == .Zoom {
		zooms += 1
		moved += ev.moved.x
	}
	testing.expect_value(t, sk.run_failure(again), "")
	testing.expect(t, zooms == 2 && moved == 10)
}

package gler_tests

import "core:strings"
import "core:testing"
import "../gler"
import raster "../gler/raster"

@(test)
slider_by_command_keys_and_drag :: proc(t: ^testing.T) {
	commands := `
expect #vol "50"
slide #vol 30
expect #vol:focus "30"
key right
expect #vol "31"
key pageup
expect #vol "41"
key end
expect #vol "100"
key home left
expect #vol "0"
slide #off 10
`
	ui := gler.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, commands_name = "vol.txt", commands = commands})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "test.css", "#root { align-items: flex-start; padding: 20px; gap: 10px }")
	gler.mount(ui, gler.col(id = "root", children = {
		gler.slider(50, id = "vol"),
		gler.slider(10, id = "off", disabled = true),
	}))
	changes := 0
	for gler.wait(ui) do for ev in gler.poll(ui) do if ev.kind == .Change do changes += 1
	testing.expect_value(t, gler.run_failure(ui), "vol.txt:13: slide #off 10: #off cannot be used (disabled or hidden)")
	// slide, right, pageup, end, home: `left` at 0 changes nothing.
	testing.expect_value(t, changes, 5)

	// Dragging: the press jumps the thumb to the pointer, the move drags it,
	// past the end it stops at the maximum.
	vol := gler.find(ui, "vol")
	r := gler.rect(ui, vol)
	y := r.y + r.h / 2
	clear(&ui.events)
	gler.pointer_down(ui, {r.x + r.w / 2, y})
	testing.expect_value(t, gler.slider_value(ui, vol), 50)
	gler.pointer_move(ui, {r.x + r.w + 50, y})
	gler.pointer_up(ui, {r.x + r.w + 50, y})
	testing.expect_value(t, gler.slider_value(ui, vol), 100)
	testing.expect_value(t, len(gler.poll(ui)), 2)
	// After the release, moving does nothing.
	gler.pointer_move(ui, {r.x, y})
	testing.expect_value(t, gler.slider_value(ui, vol), 100)

	// The app sets it without an event; the tree shows value, range and step.
	gler.set_slider_value(ui, vol, 12.4)
	testing.expect_value(t, len(gler.poll(ui)), 2)
	tree := gler.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, `slider #vol "12" min=0 max=100 step=1`), "tree:\n%s", tree)
}

@(test)
slider_snaps_to_its_step :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.slider(0.3, min = 0, max = 1, step = 0.1, id = "fine"),
		gler.slider(7, min = 0, max = 12, step = 5, id = "coarse"),
		gler.slider(0.123456, min = 0, max = 1, step = 0, id = "free"),
	}))
	fine := gler.find(ui, "fine")
	coarse := gler.find(ui, "coarse")
	testing.expect_value(t, gler.get_text(ui, fine), "0.3")
	gler.focus(ui, fine)
	gler.key_down(ui, .Right)
	gler.key_down(ui, .Right)
	gler.key_down(ui, .Right)
	// Decimal steps add up without float noise.
	testing.expect_value(t, gler.get_text(ui, fine), "0.6")
	testing.expect_value(t, gler.slider_value(ui, fine), 0.6)
	// 7 snaps to 5; the end is the last whole step (10), not 12.
	testing.expect_value(t, gler.slider_value(ui, coarse), 5)
	gler.focus(ui, coarse)
	gler.key_down(ui, .End)
	testing.expect_value(t, gler.slider_value(ui, coarse), 10)
	// Step 0: any value.
	testing.expect_value(t, gler.get_text(ui, gler.find(ui, "free")), "0.123456")
}

@(test)
slider_draws_track_and_thumb :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff; color: #000000 }
#root { align-items: flex-start; padding: 20px }
`, {300, 100})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.slider(25, id = "s")}))
	gler.update(ui)
	canvas := gler.render(ui)
	defer raster.destroy_canvas(&canvas)
	r := gler.rect(ui, gler.find(ui, "s"))
	testing.expect_value(t, r.w, 160)
	testing.expect_value(t, r.h, 24) // the thumb and the padding: a full target
	y := int(r.y + r.h / 2)
	// Filled with the accent color before the thumb, tinted after it.
	testing.expect_value(t, raster.pixel(&canvas, int(r.x + 10), y), [4]u8{47, 111, 237, 255})
	after := raster.pixel(&canvas, int(r.x + r.w - 10), y)
	testing.expectf(t, after[0] > 150 && after[0] < 255 && after[0] == after[2], "tinted track: %v", after)
	// The thumb, a quarter of the way: accent at its center.
	cx := r.x + 8 + 0.25 * (r.w - 16)
	testing.expect_value(t, raster.pixel(&canvas, int(cx), y), [4]u8{47, 111, 237, 255})
}

// The range follows the app (a track's length): the value is kept inside
// it, and no Change event is reported.
@(test)
slider_range_changes :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.slider(50, id = "seek")}))
	seek := gler.find(ui, "seek")
	gler.set_slider_range(ui, seek, 0, 30)
	lo, hi := gler.slider_range(ui, seek)
	testing.expect(t, lo == 0 && hi == 30, "new range")
	testing.expect_value(t, gler.slider_value(ui, seek), 30)
	testing.expect_value(t, gler.get_text(ui, seek), "30")
	gler.set_slider_range(ui, seek, 0, 245)
	testing.expect_value(t, gler.slider_value(ui, seek), 30)
	gler.set_slider_value(ui, seek, 200)
	testing.expect_value(t, gler.slider_value(ui, seek), 200)
	gler.set_slider_range(ui, seek, 10, 5) // max below min: just min
	lo, hi = gler.slider_range(ui, seek)
	testing.expect(t, lo == 10 && hi == 10, "collapsed range")
	testing.expect_value(t, gler.slider_value(ui, seek), 10)
	testing.expect_value(t, len(gler.poll(ui)), 0)
}

// Values are `min + k * step`, also when the minimum has more decimals than
// the step, and so is their text.
@(test)
slider_grid_starts_at_the_minimum :: proc(t: ^testing.T) {
	ui := new_ui("#root { align-items: flex-start; padding: 20px; gap: 10px }")
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.slider(0.25, min = 0.25, max = 10, step = 1, id = "a"),
		gler.slider(1, min = 0.5, max = 3, step = 1, id = "b"),
	}))
	a, b := gler.find(ui, "a"), gler.find(ui, "b")
	testing.expect_value(t, gler.slider_value(ui, a), 0.25)
	testing.expect_value(t, gler.get_text(ui, a), "0.25")
	gler.focus(ui, a)
	gler.key_down(ui, .Right)
	testing.expect_value(t, gler.slider_value(ui, a), 1.25)
	testing.expect_value(t, gler.get_text(ui, a), "1.25")
	gler.key_down(ui, .Right)
	testing.expect_value(t, gler.slider_value(ui, a), 2.25)
	gler.key_down(ui, .Page_Up)
	testing.expect_value(t, gler.slider_value(ui, a), 3.25)
	gler.set_slider_value(ui, a, 7.9)
	testing.expect_value(t, gler.slider_value(ui, a), 8.25)

	// The minimum itself is reachable: 0.5 snaps to 0.5, not to 0 or 1.
	testing.expect_value(t, gler.slider_value(ui, b), 1.5)
	gler.set_slider_value(ui, b, 0)
	testing.expect_value(t, gler.slider_value(ui, b), 0.5)
	testing.expect_value(t, gler.get_text(ui, b), "0.5")
	// The last whole step stays on the grid.
	gler.set_slider_value(ui, b, 3)
	testing.expect_value(t, gler.slider_value(ui, b), 2.5)

	// A new minimum changes the decimals of the text as well.
	gler.set_slider_range(ui, b, 0, 3)
	testing.expect_value(t, gler.slider_value(ui, b), 3)
	testing.expect_value(t, gler.get_text(ui, b), "3")
}

// Every value of the grid is reachable, the maximum too, whatever the float
// error of `k * step` (3 * 0.1 is past 0.3 by a hair).
@(test)
slider_reaches_every_step_up_to_its_maximum :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.slider(0, min = 0, max = 0.3, step = 0.1, id = "a"),
		gler.slider(0, min = 0, max = 1.2, step = 0.1, id = "b"),
		gler.slider(0, min = -1, max = 0.7, step = 0.1, id = "c"),
	}))
	a, b, c := gler.find(ui, "a"), gler.find(ui, "b"), gler.find(ui, "c")
	gler.set_slider_value(ui, a, 0.3)
	testing.expect_value(t, gler.slider_value(ui, a), 0.3)
	testing.expect_value(t, gler.get_text(ui, a), "0.3")
	gler.focus(ui, a)
	gler.key_down(ui, .End)
	testing.expect_value(t, gler.slider_value(ui, a), 0.3)
	for k in 0 ..= 12 {
		want := f64(k) / 10
		gler.set_slider_value(ui, b, want)
		testing.expect_value(t, gler.slider_value(ui, b), want)
	}
	for k in -10 ..= 7 {
		want := f64(k) / 10
		gler.set_slider_value(ui, c, want)
		testing.expect_value(t, gler.slider_value(ui, c), want)
	}
	// A maximum that is no step of the grid still ends on the last one.
	gler.set_slider_range(ui, b, 0, 1.15)
	gler.set_slider_value(ui, b, 5)
	testing.expect_value(t, gler.slider_value(ui, b), 1.1)
}

// A far negative minimum with decimals does not make every value print nine.
@(test)
slider_decimals_of_a_negative_minimum :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	n := gler.mount(ui, gler.slider(-33213.484, min = -33213.484, max = 0, step = 1, id = "far"))
	testing.expect_value(t, gler.get_text(ui, n), "-33213.484")
}

// A large minimum with a fractional part keeps it: the grid of values
// starts there, and one Right press goes a step from it.
@(test)
slider_keeps_a_large_fractional_minimum :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	s := gler.mount(ui, gler.slider(1000000000.25, 1000000000.25, 1000000010.25, 1, id = "s"))
	testing.expect(t, gler.focus(ui, s))
	testing.expect_value(t, gler.get_text(ui, s), "1000000000.25")
	gler.key_down(ui, .Right)
	testing.expect_value(t, gler.slider_value(ui, s), 1000000001.25)
	testing.expect_value(t, gler.get_text(ui, s), "1000000001.25")
}

// In right-to-left text the minimum is at the right, for the drawing, the
// pointer and the arrow keys; a slider taller than wide has it at the bottom.
@(test)
slider_runs_the_way_of_its_box_and_text :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff; color: #000000 }
#root { align-items: flex-start; padding: 20px }
#rtl { direction: rtl }
#up { width: 24px; height: 160px }
`, {300, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.slider(25, id = "rtl"), gler.slider(25, id = "up")}))
	gler.update(ui)
	accent := [4]u8{47, 111, 237, 255}
	canvas := gler.render(ui)
	defer raster.destroy_canvas(&canvas)
	rtl, up := gler.find(ui, "rtl"), gler.find(ui, "up")
	r, u := gler.rect(ui, rtl), gler.rect(ui, up)
	at :: proc(c: ^raster.Canvas, p: [2]f32) -> [4]u8 {return raster.pixel(c, int(p.x), int(p.y))}
	testing.expect(t, at(&canvas, {r.x + r.w - 10, r.y + 12}) == accent && at(&canvas, {r.x + 10, r.y + 12}) != accent)
	testing.expect(t, at(&canvas, {u.x + 12, u.y + u.h - 10}) == accent && at(&canvas, {u.x + 12, u.y + 10}) != accent)

	gler.focus(ui, rtl)
	gler.key_down(ui, .Right)
	testing.expect_value(t, gler.slider_value(ui, rtl), 24)
	gler.key_down(ui, .Left)
	gler.key_down(ui, .Up)
	testing.expect_value(t, gler.slider_value(ui, rtl), 26)
	press :: proc(ui: ^gler.UI, p: [2]f32) {
		gler.pointer_down(ui, p)
		gler.pointer_up(ui, p)
	}
	press(ui, {r.x + 1, r.y + 12})
	testing.expect_value(t, gler.slider_value(ui, rtl), 100)
	press(ui, {u.x + 12, u.y + 1})
	testing.expect_value(t, gler.slider_value(ui, up), 100)
	press(ui, {u.x + 12, u.y + u.h / 2})
	testing.expect_value(t, gler.slider_value(ui, up), 50)
}

// A finger that moves along a slider drags its thumb, one that moves across
// it scrolls.
@(test)
finger_drags_a_slider :: proc(t: ^testing.T) {
	ui := new_ui("#page { height: 200px; overflow: auto } .tall { height: 900px; flex-shrink: 0 }", {300, 200})
	defer gler.destroy(ui)
	page := gler.mount(ui, gler.col(id = "page", children = {gler.slider(50, id = "s"), gler.col(class = "tall")}))
	s := gler.find(ui, "s")
	gler.update(ui)
	r := gler.rect(ui, s)
	swipe :: proc(ui: ^gler.UI, from, by: [2]f32) {
		gler.touch_down(ui, from)
		for k in 1 ..= 5 do gler.touch_move(ui, from + by * f32(k) / 5)
		gler.touch_up(ui, from + by)
	}
	middle := [2]f32{r.x + r.w / 2, r.y + r.h / 2}
	swipe(ui, middle, {200, 10})
	testing.expect_value(t, gler.slider_value(ui, s), 100)
	testing.expect_value(t, gler.scroll_offset(ui, page).y, 0)
	swipe(ui, middle, {5, -50})
	testing.expect_value(t, gler.slider_value(ui, s), 100)
	testing.expect_value(t, gler.scroll_offset(ui, page).y, 50)
}

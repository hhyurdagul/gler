package skald_tests

import "core:strings"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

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
	ui := sk.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, commands_name = "vol.txt", commands = commands})
	defer sk.destroy(ui)
	sk.add_stylesheet(ui, "test.css", "#root { align-items: flex-start; padding: 20px; gap: 10px }")
	sk.mount(ui, sk.col(id = "root", children = {
		sk.slider(50, id = "vol"),
		sk.slider(10, id = "off", disabled = true),
	}))
	changes := 0
	for sk.wait(ui) do for ev in sk.poll(ui) do if ev.kind == .Change do changes += 1
	testing.expect_value(t, sk.run_failure(ui), "vol.txt:13: slide #off 10: #off cannot be used (disabled or hidden)")
	// slide, right, pageup, end, home: `left` at 0 changes nothing.
	testing.expect_value(t, changes, 5)

	// Dragging: the press jumps the thumb to the pointer, the move drags it,
	// past the end it stops at the maximum.
	vol := sk.find(ui, "vol")
	r := sk.rect(ui, vol)
	y := r.y + r.h / 2
	clear(&ui.events)
	sk.pointer_down(ui, {r.x + r.w / 2, y})
	testing.expect_value(t, sk.slider_value(ui, vol), 50)
	sk.pointer_move(ui, {r.x + r.w + 50, y})
	sk.pointer_up(ui, {r.x + r.w + 50, y})
	testing.expect_value(t, sk.slider_value(ui, vol), 100)
	testing.expect_value(t, len(sk.poll(ui)), 2)
	// After the release, moving does nothing.
	sk.pointer_move(ui, {r.x, y})
	testing.expect_value(t, sk.slider_value(ui, vol), 100)

	// The app sets it without an event; the tree shows value, range and step.
	sk.set_slider_value(ui, vol, 12.4)
	testing.expect_value(t, len(sk.poll(ui)), 2)
	tree := sk.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, `slider #vol "12" min=0 max=100 step=1`), "tree:\n%s", tree)
}

@(test)
slider_snaps_to_its_step :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.slider(0.3, min = 0, max = 1, step = 0.1, id = "fine"),
		sk.slider(7, min = 0, max = 12, step = 5, id = "coarse"),
		sk.slider(0.123456, min = 0, max = 1, step = 0, id = "free"),
	}))
	fine := sk.find(ui, "fine")
	coarse := sk.find(ui, "coarse")
	testing.expect_value(t, sk.get_text(ui, fine), "0.3")
	sk.focus(ui, fine)
	sk.key_down(ui, .Right)
	sk.key_down(ui, .Right)
	sk.key_down(ui, .Right)
	// Decimal steps add up without float noise.
	testing.expect_value(t, sk.get_text(ui, fine), "0.6")
	testing.expect_value(t, sk.slider_value(ui, fine), 0.6)
	// 7 snaps to 5; the end is the last whole step (10), not 12.
	testing.expect_value(t, sk.slider_value(ui, coarse), 5)
	sk.focus(ui, coarse)
	sk.key_down(ui, .End)
	testing.expect_value(t, sk.slider_value(ui, coarse), 10)
	// Step 0: any value.
	testing.expect_value(t, sk.get_text(ui, sk.find(ui, "free")), "0.123456")
}

@(test)
slider_draws_track_and_thumb :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff; color: #000000 }
#root { align-items: flex-start; padding: 20px }
`, {300, 100})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.slider(25, id = "s")}))
	sk.update(ui)
	canvas := sk.render(ui)
	defer raster.destroy_canvas(&canvas)
	r := sk.rect(ui, sk.find(ui, "s"))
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.slider(50, id = "seek")}))
	seek := sk.find(ui, "seek")
	sk.set_slider_range(ui, seek, 0, 30)
	lo, hi := sk.slider_range(ui, seek)
	testing.expect(t, lo == 0 && hi == 30, "new range")
	testing.expect_value(t, sk.slider_value(ui, seek), 30)
	testing.expect_value(t, sk.get_text(ui, seek), "30")
	sk.set_slider_range(ui, seek, 0, 245)
	testing.expect_value(t, sk.slider_value(ui, seek), 30)
	sk.set_slider_value(ui, seek, 200)
	testing.expect_value(t, sk.slider_value(ui, seek), 200)
	sk.set_slider_range(ui, seek, 10, 5) // max below min: just min
	lo, hi = sk.slider_range(ui, seek)
	testing.expect(t, lo == 10 && hi == 10, "collapsed range")
	testing.expect_value(t, sk.slider_value(ui, seek), 10)
	testing.expect_value(t, len(sk.poll(ui)), 0)
}

// Values are `min + k * step`, also when the minimum has more decimals than
// the step, and so is their text.
@(test)
slider_grid_starts_at_the_minimum :: proc(t: ^testing.T) {
	ui := new_ui("#root { align-items: flex-start; padding: 20px; gap: 10px }")
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.slider(0.25, min = 0.25, max = 10, step = 1, id = "a"),
		sk.slider(1, min = 0.5, max = 3, step = 1, id = "b"),
	}))
	a, b := sk.find(ui, "a"), sk.find(ui, "b")
	testing.expect_value(t, sk.slider_value(ui, a), 0.25)
	testing.expect_value(t, sk.get_text(ui, a), "0.25")
	sk.focus(ui, a)
	sk.key_down(ui, .Right)
	testing.expect_value(t, sk.slider_value(ui, a), 1.25)
	testing.expect_value(t, sk.get_text(ui, a), "1.25")
	sk.key_down(ui, .Right)
	testing.expect_value(t, sk.slider_value(ui, a), 2.25)
	sk.key_down(ui, .Page_Up)
	testing.expect_value(t, sk.slider_value(ui, a), 3.25)
	sk.set_slider_value(ui, a, 7.9)
	testing.expect_value(t, sk.slider_value(ui, a), 8.25)

	// The minimum itself is reachable: 0.5 snaps to 0.5, not to 0 or 1.
	testing.expect_value(t, sk.slider_value(ui, b), 1.5)
	sk.set_slider_value(ui, b, 0)
	testing.expect_value(t, sk.slider_value(ui, b), 0.5)
	testing.expect_value(t, sk.get_text(ui, b), "0.5")
	// The last whole step stays on the grid.
	sk.set_slider_value(ui, b, 3)
	testing.expect_value(t, sk.slider_value(ui, b), 2.5)

	// A new minimum changes the decimals of the text as well.
	sk.set_slider_range(ui, b, 0, 3)
	testing.expect_value(t, sk.slider_value(ui, b), 3)
	testing.expect_value(t, sk.get_text(ui, b), "3")
}

// Every value of the grid is reachable, the maximum too, whatever the float
// error of `k * step` (3 * 0.1 is past 0.3 by a hair).
@(test)
slider_reaches_every_step_up_to_its_maximum :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {
		sk.slider(0, min = 0, max = 0.3, step = 0.1, id = "a"),
		sk.slider(0, min = 0, max = 1.2, step = 0.1, id = "b"),
		sk.slider(0, min = -1, max = 0.7, step = 0.1, id = "c"),
	}))
	a, b, c := sk.find(ui, "a"), sk.find(ui, "b"), sk.find(ui, "c")
	sk.set_slider_value(ui, a, 0.3)
	testing.expect_value(t, sk.slider_value(ui, a), 0.3)
	testing.expect_value(t, sk.get_text(ui, a), "0.3")
	sk.focus(ui, a)
	sk.key_down(ui, .End)
	testing.expect_value(t, sk.slider_value(ui, a), 0.3)
	for k in 0 ..= 12 {
		want := f64(k) / 10
		sk.set_slider_value(ui, b, want)
		testing.expect_value(t, sk.slider_value(ui, b), want)
	}
	for k in -10 ..= 7 {
		want := f64(k) / 10
		sk.set_slider_value(ui, c, want)
		testing.expect_value(t, sk.slider_value(ui, c), want)
	}
	// A maximum that is no step of the grid still ends on the last one.
	sk.set_slider_range(ui, b, 0, 1.15)
	sk.set_slider_value(ui, b, 5)
	testing.expect_value(t, sk.slider_value(ui, b), 1.1)
}

// A far negative minimum with decimals does not make every value print nine.
@(test)
slider_decimals_of_a_negative_minimum :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	n := sk.mount(ui, sk.slider(-33213.484, min = -33213.484, max = 0, step = 1, id = "far"))
	testing.expect_value(t, sk.get_text(ui, n), "-33213.484")
}

// A large minimum with a fractional part keeps it: the grid of values
// starts there, and one Right press goes a step from it.
@(test)
slider_keeps_a_large_fractional_minimum :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	s := sk.mount(ui, sk.slider(1000000000.25, 1000000000.25, 1000000010.25, 1, id = "s"))
	testing.expect(t, sk.focus(ui, s))
	testing.expect_value(t, sk.get_text(ui, s), "1000000000.25")
	sk.key_down(ui, .Right)
	testing.expect_value(t, sk.slider_value(ui, s), 1000000001.25)
	testing.expect_value(t, sk.get_text(ui, s), "1000000001.25")
}

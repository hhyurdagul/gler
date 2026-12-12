package skald_tests

import "core:slice"
import "core:testing"
import "core:time"
import sk "../skald"
import raster "../skald/raster"

@(private = "file")
same :: proc(a, b: ^raster.Canvas) -> bool {
	return slice.equal(a.pixels, b.pixels)
}

@(test)
caret_blinks_on_the_virtual_clock :: proc(t: ^testing.T) {
	ui := new_ui(`#name { width: 160px }`, {240, 80})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.input(id = "name")}))
	sk.focus(ui, sk.find(ui, "name"))
	// No window: the clock starts paused at 0, so the caret is on.
	testing.expect_value(t, sk.clock_ms(ui), 0)
	on := sk.render(ui)
	defer raster.destroy_canvas(&on)

	sk.step_clock(ui, 500)
	off := sk.render(ui)
	defer raster.destroy_canvas(&off)
	testing.expect(t, !same(&on, &off))

	sk.step_clock(ui, 500)
	on_again := sk.render(ui)
	defer raster.destroy_canvas(&on_again)
	testing.expect(t, same(&on, &on_again))

	// Typing restarts the blink: the caret shows right away, mid-period.
	sk.step_clock(ui, 600)
	sk.text_input(ui, "a")
	sk.step_clock(ui, 400)
	typed := sk.render(ui)
	defer raster.destroy_canvas(&typed)
	sk.step_clock(ui, 200)
	typed_off := sk.render(ui)
	defer raster.destroy_canvas(&typed_off)
	testing.expect(t, !same(&typed, &typed_off))

	// After 10 s without changes the caret stays on.
	sk.step_clock(ui, 10_000)
	idle := sk.render(ui)
	defer raster.destroy_canvas(&idle)
	sk.step_clock(ui, 500)
	idle_later := sk.render(ui)
	defer raster.destroy_canvas(&idle_later)
	testing.expect(t, same(&typed, &idle))
	testing.expect(t, same(&idle, &idle_later))
}

@(test)
clock_command :: proc(t: ^testing.T) {
	ui := sk.create({quiet = true, ignore_args = true, no_window = true, commands_name = "clock.txt", commands = `clock
clock step 250
clock run
clock pause
clock step 50
clock step soon
`})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col())
	for sk.wait(ui) do _ = sk.poll(ui)
	testing.expect_value(t, sk.run_failure(ui), "clock.txt:6: clock step soon: usage: clock step MS (MS >= 0)")
	testing.expect(t, sk.clock_ms(ui) >= 300) // 250 + 50, and whatever ran in between
	before := sk.clock_ms(ui)
	testing.expect_value(t, sk.clock_ms(ui), before) // paused
}

// A step past the largest time stops there; it does not wrap to a past time.
@(test)
clock_stops_at_the_largest_time_it_holds :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.step_clock(ui, max(i64) - 5)
	sk.step_clock(ui, 100)
	testing.expect_value(t, sk.clock_ms(ui), max(i64))
	sk.run_clock(ui)
	time.sleep(2 * time.Millisecond)
	testing.expect_value(t, sk.clock_ms(ui), max(i64))
}

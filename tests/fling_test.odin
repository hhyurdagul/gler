package gler_tests

import "core:fmt"
import "core:testing"
import "../gler"
import raster "../gler/raster"

// Whether the UI asks for frames now (a window or page would run them): on a
// clock that follows real time for a moment, so call it when nothing exact is
// left to check.
@(private = "file")
wants_frames :: proc(ui: ^gler.UI) -> bool {
	gler.run_clock(ui)
	defer gler.pause_clock(ui)
	return gler.anim_next_ms(ui) >= 0
}

// A 100px-high scroll container with 5000px of content under (50, 50).
@(private = "file")
scroller_ui :: proc(extra := "") -> (ui: ^gler.UI, list: gler.Node) {
	ui = new_ui(fmt.tprint("#s { width: 200px; height: 100px; overflow: auto } .tall { height: 5000px; flex-shrink: 0 }", extra, sep = " "), {300, 200})
	list = gler.mount(ui, gler.col(id = "s", children = {gler.col(class = "tall")}))
	gler.update(ui)
	return
}

// Each notch of the wheel on a container with `scroll-behavior: smooth`
// moves the glide's target, and the glide eases out over 140 ms: at half the
// time, 1 - (1/2)^3 = 87.5% of the way.
@(test)
smooth_wheel_eases_out_and_piles_up_turns :: proc(t: ^testing.T) {
	ui, s := scroller_ui("#s { scroll-behavior: smooth }")
	defer gler.destroy(ui)
	testing.expect(t, gler.pointer_wheel(ui, {50, 50}, {0, 40}))
	testing.expect_value(t, gler.scroll_offset(ui, s).y, 0) // it has not moved yet
	gler.step_clock(ui, 70)
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, s).y, 35)
	// A second notch moves the target on: 40 + 40, reached 140 ms after it.
	gler.pointer_wheel(ui, {50, 50}, {0, 40})
	gler.step_clock(ui, 140)
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, s).y, 80)

	// A touchpad's steps (precise) are not eased.
	gler.pointer_wheel(ui, {50, 50}, {0, 7}, precise = true)
	testing.expect_value(t, gler.scroll_offset(ui, s).y, 87)
	// A wheel notch back moves the target back from where the content is.
	gler.pointer_wheel(ui, {50, 50}, {0, -40})
	gler.step_clock(ui, 140)
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, s).y, 47)
	gler.step_clock(ui, 2000) // the bar's waiting out
	gler.update(ui)
	testing.expect(t, !wants_frames(ui), "the gliding is over")
}

// A smooth container's glide that reaches its end takes no more, so the
// container around it gets the rest (scroll chaining).
@(test)
smooth_wheel_chains_to_the_container_around :: proc(t: ^testing.T) {
	ui := new_ui(`#outer { width: 200px; height: 150px; overflow: auto } #inner { width: 180px; height: 100px; overflow: auto; flex-shrink: 0; scroll-behavior: smooth } .a { height: 130px; flex-shrink: 0 } .b { height: 600px; flex-shrink: 0 }`, {300, 300})
	defer gler.destroy(ui)
	outer := gler.mount(ui, gler.col(id = "outer", children = {gler.col(id = "inner", children = {gler.col(class = "a")}), gler.col(class = "b")}))
	gler.update(ui)
	inner := gler.find(ui, "inner")
	testing.expect_value(t, gler.pointer_wheel(ui, {50, 50}, {0, 100}), true) // the inner takes the 30px it has, then the outer's turn
	testing.expect_value(t, gler.scroll_offset(ui, outer).y, 70)
	gler.step_clock(ui, 200)
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, inner).y, 30)
}

// A finger that drags and lifts while still moving flicks the content on: it
// slows as e^(-t/325 ms), covering v * 325 px less what is left under 0.02
// px/ms, and a finger down again stops it.
@(test)
touch_drag_flicks_on :: proc(t: ^testing.T) {
	ui, s := scroller_ui()
	defer gler.destroy(ui)
	gler.touch_down(ui, {50, 90})
	y: f32 = 90
	v: f32
	for _ in 0 ..< 4 { // 20 px up every 16 ms
		gler.step_clock(ui, 16)
		y -= 20
		gler.touch_move(ui, {50, y})
		v = 0.8 * (20.0 / 16.0) + 0.2 * v
	}
	testing.expect_value(t, gler.scroll_offset(ui, s).y, 80) // the content follows the finger at once
	gler.step_clock(ui, 20)
	gler.touch_up(ui, {50, y})
	testing.expect(t, wants_frames(ui), "a flick asks for frames")
	for _ in 0 ..< 200 {
		gler.step_clock(ui, 16)
		gler.update(ui)
	}
	want := 80 + 325 * (v - 0.02)
	testing.expectf(t, abs(gler.scroll_offset(ui, s).y - want) < 3, "flicked to %v, want about %v", gler.scroll_offset(ui, s).y, want)
	gler.step_clock(ui, 2000)
	gler.update(ui)
	testing.expect(t, !wants_frames(ui), "it stopped by itself")

	// Again, stopped by the next finger.
	gler.touch_down(ui, {50, 90})
	gler.touch_move(ui, {50, 60})
	gler.step_clock(ui, 16)
	gler.touch_move(ui, {50, 30})
	gler.step_clock(ui, 16)
	gler.touch_up(ui, {50, 30})
	gler.step_clock(ui, 50)
	gler.update(ui)
	flicking := gler.scroll_offset(ui, s).y
	gler.touch_down(ui, {50, 90})
	gler.step_clock(ui, 200)
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, s).y, flicking) // held still
}

// A finger that stops before it lifts does not flick, and one that never
// moved past the slop taps (and a second tap soon after is a double click).
@(test)
touch_tap_and_rest :: proc(t: ^testing.T) {
	ui := new_ui(`#b { width: 80px; height: 30px } #s { width: 200px; height: 100px; overflow: auto } .tall { height: 5000px; flex-shrink: 0 }`, {300, 300})
	defer gler.destroy(ui)
	s := gler.mount(ui, gler.col(id = "s", children = {gler.button("tap", Msg.Inc, id = "b"), gler.col(class = "tall")}))
	gler.update(ui)
	b := gler.rect(ui, gler.find(ui, "b"))
	p := [2]f32{b.x + 10, b.y + 10}
	gler.touch_down(ui, p)
	gler.touch_move(ui, p + {3, 3}) // under the slop: still a tap
	gler.touch_up(ui, p + {3, 3})
	evs := without_focus(ui)
	testing.expect_value(t, len(evs), 1)
	testing.expect_value(t, gler.scroll_offset(ui, s).y, 0)
	clear(&ui.events)

	// Drag, hold still for a while, lift: no flick.
	gler.touch_down(ui, {50, 90})
	gler.step_clock(ui, 16)
	gler.touch_move(ui, {50, 40})
	gler.step_clock(ui, 500)
	gler.touch_up(ui, {50, 40})
	gler.step_clock(ui, 300)
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, s).y, 50)
}

// A touchpad's scroll (precise wheel steps) that ends while fast flicks on;
// a slow one, a wheel's notches and a UI that turned it off do not.
@(test)
touchpad_scroll_flicks_on_when_it_ends_fast :: proc(t: ^testing.T) {
	scroll :: proc(ui: ^gler.UI, step: f32, precise := true) {
		for _ in 0 ..< 5 {
			gler.step_clock(ui, 16)
			gler.pointer_wheel(ui, {50, 50}, {0, step}, precise)
		}
	}
	rest :: proc(ui: ^gler.UI, s: gler.Node) -> f32 {
		at := gler.scroll_offset(ui, s).y
		gler.step_clock(ui, 50) // no step for a while: the fingers lifted
		gler.update(ui)
		for _ in 0 ..< 200 {
			gler.step_clock(ui, 16)
			gler.update(ui)
		}
		return gler.scroll_offset(ui, s).y - at
	}
	{
		ui, s := scroller_ui()
		defer gler.destroy(ui)
		gler.set_touchpad_momentum(ui, true)
		scroll(ui, 20) // 1.25 px/ms
		testing.expect_value(t, gler.scroll_offset(ui, s).y, 100)
		extra := rest(ui, s)
		testing.expectf(t, extra > 100, "a flick of %v px", extra)
	}
	{
		ui, s := scroller_ui()
		defer gler.destroy(ui)
		gler.set_touchpad_momentum(ui, true)
		scroll(ui, 2) // 0.125 px/ms: a slow scroll
		testing.expect_value(t, rest(ui, s), 0)
	}
	{
		ui, s := scroller_ui()
		defer gler.destroy(ui)
		gler.set_touchpad_momentum(ui, true)
		scroll(ui, 20, precise = false) // notches
		testing.expect_value(t, rest(ui, s), 0)
	}
	{
		ui, s := scroller_ui()
		defer gler.destroy(ui)
		gler.set_touchpad_momentum(ui, false)
		scroll(ui, 20)
		testing.expect_value(t, rest(ui, s), 0)
	}
}

// A flick that reaches the end of the content stops there.
@(test)
fling_stops_at_the_end :: proc(t: ^testing.T) {
	ui := new_ui(`#s { width: 200px; height: 100px; overflow: auto } .tall { height: 300px; flex-shrink: 0 }`, {300, 300})
	defer gler.destroy(ui)
	s := gler.mount(ui, gler.col(id = "s", children = {gler.col(class = "tall")}))
	gler.update(ui)
	gler.touch_down(ui, {50, 90})
	for k in 1 ..= 3 {
		gler.step_clock(ui, 16)
		gler.touch_move(ui, {50, 90 - 30 * f32(k)})
	}
	gler.step_clock(ui, 10)
	gler.touch_up(ui, {50, 0})
	for _ in 0 ..< 10 {
		gler.step_clock(ui, 16)
		gler.update(ui)
	}
	testing.expect_value(t, gler.scroll_offset(ui, s).y, 200)
	gler.step_clock(ui, 2000) // the bar's waiting out
	gler.update(ui)
	testing.expect(t, !wants_frames(ui))
}

// Holding the mouse on the track goes on paging, 400 ms after the first
// page and then every 90 ms, until the thumb reaches the pointer or the
// button is let go.
@(test)
track_press_repeats_while_held :: proc(t: ^testing.T) {
	ui := new_ui(`#s { width: 200px; height: 100px; overflow: auto } .tall { height: 300px; flex-shrink: 0 }`, {300, 200})
	defer gler.destroy(ui)
	s := gler.mount(ui, gler.col(id = "s", children = {gler.col(class = "tall")}))
	gler.update(ui)
	gler.pointer_move(ui, {100, 50})
	gler.pointer_down(ui, {196, 95})
	testing.expect_value(t, gler.scroll_offset(ui, s).y, 90)
	gler.step_clock(ui, 399)
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, s).y, 90) // not yet
	gler.step_clock(ui, 1)
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, s).y, 180)
	gler.step_clock(ui, 90)
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, s).y, 200) // the end: the thumb is at the pointer
	gler.pointer_up(ui, {196, 95})

	// Let go before the repeat: one page only.
	gler.scroll_to(ui, s, {0, 0})
	gler.update(ui)
	gler.pointer_down(ui, {196, 95})
	gler.step_clock(ui, 300)
	gler.pointer_up(ui, {196, 95})
	gler.step_clock(ui, 2000)
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, s).y, 90)

	// Holding on a stepped clock that jumped far owes every page.
	gler.scroll_to(ui, s, {0, 0})
	gler.update(ui)
	gler.pointer_down(ui, {196, 95})
	gler.step_clock(ui, 2000)
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, s).y, 200)
	gler.pointer_up(ui, {196, 95})
}

// The bar shows while the box is hovered, stays for 700 ms after the pointer
// left and fades out over 250 ms; scrolling without the pointer there shows
// it too.
@(test)
scrollbar_lingers_and_fades_after_hover_and_scrolling :: proc(t: ^testing.T) {
	ui := bar_ui_fade()
	defer gler.destroy(ui)
	s := gler.find(ui, "list")
	pixel :: proc(ui: ^gler.UI, y: f32 = 10) -> [4]u8 {
		gler.update(ui)
		return thumb_pixel_fade(ui, y)
	}
	testing.expect_value(t, pixel(ui), WHITE) // overflow auto: hidden until hovered
	gler.pointer_move(ui, {100, 50})
	full := pixel(ui)
	testing.expect(t, full != WHITE)
	gler.pointer_move(ui, {250, 150}) // away
	testing.expect_value(t, pixel(ui), full)
	gler.step_clock(ui, 600)
	testing.expect_value(t, pixel(ui), full)
	gler.step_clock(ui, 225) // 700 + 125: half way out
	half := pixel(ui)
	testing.expect(t, half != WHITE && half != full, "half faded")
	testing.expect(t, half[0] > full[0], "lighter than the thumb")
	gler.step_clock(ui, 200)
	testing.expect_value(t, pixel(ui), WHITE)

	// A scroll shows it again, without the pointer in the box.
	gler.scroll_to(ui, s, {0, 50}) // the thumb moved to y 18-51
	testing.expect(t, pixel(ui, 40) != WHITE)
	gler.step_clock(ui, 1000)
	testing.expect_value(t, pixel(ui, 40), WHITE)
}

@(private = "file")
bar_ui_fade :: proc() -> ^gler.UI {
	ui := new_ui(`
:root { background: #ffffff }
#root { align-items: flex-start }
#list { width: 200px; height: 100px; overflow: auto; background: #ffffff }
.row { height: 30px; flex-shrink: 0; background: #ffffff; border-width: 0 }
#list.thin { scrollbar-width: thin }`, {300, 200})
	rows := make([]gler.Desc, 10, context.temp_allocator)
	for &r, k in rows do r = gler.button(fmt.tprintf("row %d", k), Msg.Inc, id = fmt.tprintf("row-%d", k), class = "row")
	gler.mount(ui, gler.col(id = "root", children = {gler.col(id = "list", children = rows)}))
	gler.update(ui)
	return ui
}

@(private = "file")
thumb_pixel_fade :: proc(ui: ^gler.UI, y: f32) -> [4]u8 {
	canvas := gler.render(ui, context.temp_allocator)
	return raster.pixel(&canvas, 200 - 2 - 4, int(y))
}

// A thin bar (5px) is grabbed from further in: up to 12px from the box's
// edge, so it is not a needle; content further in keeps its clicks.
@(test)
thin_scrollbar_has_a_wider_grab :: proc(t: ^testing.T) {
	ui := bar_ui_fade()
	defer gler.destroy(ui)
	gler.set_class(ui, gler.find(ui, "list"), "thin", true)
	gler.update(ui)
	gler.pointer_move(ui, {100, 50})
	// The thumb is at x 193-198; x 190 is 3px away from it.
	row0 := gler.rect(ui, gler.find(ui, "row-0")).y
	gler.pointer_down(ui, {190, 10})
	gler.pointer_move(ui, {190, 42})
	gler.pointer_up(ui, {190, 42})
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "row-0")).y, row0 - 100) // dragged, not clicked
	testing.expect_value(t, len(without_focus(ui)), 0)
	// Further in is content.
	gler.pointer_down(ui, {170, 50})
	gler.pointer_up(ui, {170, 50})
	testing.expect_value(t, len(without_focus(ui)), 1)
}

// While the pointer rests below a container a selection is dragged out of,
// it goes on scrolling with the clock, 40 px per 16 ms at most.
@(test)
selection_autoscroll_goes_on_while_the_pointer_rests :: proc(t: ^testing.T) {
	ui := new_ui(`#s { width: 200px; height: 100px; overflow: auto } .tall { height: 2000px; flex-shrink: 0 }`, {300, 300})
	defer gler.destroy(ui)
	s := gler.mount(ui, gler.col(id = "s", children = {gler.text("selectable text", id = "t"), gler.col(class = "tall")}))
	gler.update(ui)
	text := gler.find(ui, "t")
	r := gler.rect(ui, text)
	gler.pointer_down(ui, {r.x + 2, r.y + 2})
	testing.expect_value(t, ui.selecting, text)
	gler.pointer_move(ui, {r.x + 5, 150}) // 50px below: the full 40 px a frame
	testing.expect_value(t, gler.scroll_offset(ui, s).y, 40) // (a paused clock: one frame's worth)
	// No more pointer events: the clock alone scrolls.
	for _ in 0 ..< 5 {
		gler.step_clock(ui, 16)
		gler.update(ui)
	}
	testing.expect_value(t, gler.scroll_offset(ui, s).y, 40 + 5 * 40)
	// Nearer the edge it is slower: 10px below is a quarter.
	gler.pointer_move(ui, {r.x + 5, 110})
	at := gler.scroll_offset(ui, s).y
	gler.step_clock(ui, 32)
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, s).y - at, 20)
	testing.expect(t, wants_frames(ui), "the drag needs frames to go on")
	gler.pointer_up(ui, {r.x + 5, 110})
	at = gler.scroll_offset(ui, s).y
	gler.step_clock(ui, 200)
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, s).y, at) // let go: it stops
}

// A high-resolution wheel turns by parts of a notch: no touchpad, whose scroll
// would flick on when it stops.
@(test)
wheel_parts_are_no_touchpad :: proc(t: ^testing.T) {
	PARTS :: 120
	s: gler.Wheel_Stream
	for k in 1 ..= 8 do testing.expect(t, !gler.wheel_is_fine(&s, {0, 0.125}, i64(k) * 7, PARTS))
	testing.expect(t, !gler.wheel_is_fine(&s, {0, -1}, 100, PARTS))
	testing.expect(t, gler.wheel_is_fine(&s, {0, 0.1171875}, 1000, PARTS)) // 1.171875 px of a finger
	testing.expect(t, gler.wheel_is_fine(&s, {0, 0.125}, 1010, PARTS)) // one of its steps happens to be a part
	testing.expect(t, !gler.wheel_is_fine(&s, {0, 0.125}, 2000, PARTS)) // much later: a wheel
	// Where the system has no parts, half a notch is a touchpad's.
	s = {}
	testing.expect(t, !gler.wheel_is_fine(&s, {0, 2}, 0, 1))
	testing.expect(t, gler.wheel_is_fine(&s, {0, 0.5}, 10, 1))
}

// A finger presses no scrollbar: a tap near a list's edge, where a pointer
// grabs its bar, reaches the row, and a drag from there scrolls the content.
@(test)
a_finger_presses_no_scrollbar :: proc(t: ^testing.T) {
	ui := bar_ui_fade()
	defer gler.destroy(ui)
	s := gler.find(ui, "list")
	for x in ([]f32{100, 192, 197}) {
		clear(&ui.events)
		gler.touch_down(ui, {x, 75})
		gler.touch_up(ui, {x, 75})
		gler.update(ui)
		n := 0
		for ev in gler.poll(ui) do if _, ok := gler.action(ev, Msg); ok do n += 1
		testing.expectf(t, n == 1 && gler.scroll_offset(ui, s).y == 0, "a tap at x %v: %d actions, scrolled to %v", x, n, gler.scroll_offset(ui, s).y)
	}
	gler.touch_down(ui, {197, 75})
	gler.touch_move(ui, {197, 45})
	gler.step_clock(ui, 300)
	gler.touch_up(ui, {197, 45})
	testing.expect_value(t, gler.scroll_offset(ui, s).y, 30)

	// The pointer still does.
	gler.pointer_down(ui, {197, 95})
	gler.pointer_up(ui, {197, 95})
	gler.update(ui)
	testing.expect(t, gler.scroll_offset(ui, s).y > 30, "a click on the track pages")
}

// What a finger tapped is not hovered by a pointer: no scrollbar stays for it.
@(test)
a_tap_shows_no_scrollbar :: proc(t: ^testing.T) {
	ui := bar_ui_fade()
	defer gler.destroy(ui)
	gler.touch_down(ui, {100, 50})
	gler.touch_up(ui, {100, 50})
	gler.pointer_move(ui, {100, 50}) // a pointer's move there does show it
	gler.update(ui)
	testing.expect(t, thumb_pixel_fade(ui, 10) != WHITE)
	gler.touch_down(ui, {100, 50})
	gler.touch_up(ui, {100, 50})
	gler.update(ui)
	gler.step_clock(ui, 5000)
	gler.update(ui)
	testing.expect_value(t, thumb_pixel_fade(ui, 10), WHITE)
}

package skald_tests

import "core:fmt"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

// Whether the UI asks for frames now (a window or page would run them): on a
// clock that follows real time for a moment, so call it when nothing exact is
// left to check.
@(private = "file")
wants_frames :: proc(ui: ^sk.UI) -> bool {
	sk.run_clock(ui)
	defer sk.pause_clock(ui)
	return sk.anim_next_ms(ui) >= 0
}

// A 100px-high scroll container with 5000px of content under (50, 50).
@(private = "file")
scroller_ui :: proc(extra := "") -> (ui: ^sk.UI, list: sk.Node) {
	ui = new_ui(fmt.tprint("#s { width: 200px; height: 100px; overflow: auto } .tall { height: 5000px; flex-shrink: 0 }", extra, sep = " "), {300, 200})
	list = sk.mount(ui, sk.col(id = "s", children = {sk.col(class = "tall")}))
	sk.update(ui)
	return
}

// Each notch of the wheel on a container with `scroll-behavior: smooth`
// moves the glide's target, and the glide eases out over 140 ms: at half the
// time, 1 - (1/2)^3 = 87.5% of the way.
@(test)
smooth_wheel_eases_out_and_piles_up_turns :: proc(t: ^testing.T) {
	ui, s := scroller_ui("#s { scroll-behavior: smooth }")
	defer sk.destroy(ui)
	testing.expect(t, sk.pointer_wheel(ui, {50, 50}, {0, 40}))
	testing.expect_value(t, sk.scroll_offset(ui, s).y, 0) // it has not moved yet
	sk.step_clock(ui, 70)
	sk.update(ui)
	testing.expect_value(t, sk.scroll_offset(ui, s).y, 35)
	// A second notch moves the target on: 40 + 40, reached 140 ms after it.
	sk.pointer_wheel(ui, {50, 50}, {0, 40})
	sk.step_clock(ui, 140)
	sk.update(ui)
	testing.expect_value(t, sk.scroll_offset(ui, s).y, 80)

	// A touchpad's steps (precise) are not eased.
	sk.pointer_wheel(ui, {50, 50}, {0, 7}, precise = true)
	testing.expect_value(t, sk.scroll_offset(ui, s).y, 87)
	// A wheel notch back moves the target back from where the content is.
	sk.pointer_wheel(ui, {50, 50}, {0, -40})
	sk.step_clock(ui, 140)
	sk.update(ui)
	testing.expect_value(t, sk.scroll_offset(ui, s).y, 47)
	sk.step_clock(ui, 2000) // the bar's waiting out
	sk.update(ui)
	testing.expect(t, !wants_frames(ui), "the gliding is over")
}

// A smooth container's glide that reaches its end takes no more, so the
// container around it gets the rest (scroll chaining).
@(test)
smooth_wheel_chains_to_the_container_around :: proc(t: ^testing.T) {
	ui := new_ui(`#outer { width: 200px; height: 150px; overflow: auto } #inner { width: 180px; height: 100px; overflow: auto; flex-shrink: 0; scroll-behavior: smooth } .a { height: 130px; flex-shrink: 0 } .b { height: 600px; flex-shrink: 0 }`, {300, 300})
	defer sk.destroy(ui)
	outer := sk.mount(ui, sk.col(id = "outer", children = {sk.col(id = "inner", children = {sk.col(class = "a")}), sk.col(class = "b")}))
	sk.update(ui)
	inner := sk.find(ui, "inner")
	testing.expect_value(t, sk.pointer_wheel(ui, {50, 50}, {0, 100}), true) // the inner takes the 30px it has, then the outer's turn
	testing.expect_value(t, sk.scroll_offset(ui, outer).y, 70)
	sk.step_clock(ui, 200)
	sk.update(ui)
	testing.expect_value(t, sk.scroll_offset(ui, inner).y, 30)
}

// A finger that drags and lifts while still moving flicks the content on: it
// slows as e^(-t/325 ms), covering v * 325 px less what is left under 0.02
// px/ms, and a finger down again stops it.
@(test)
touch_drag_flicks_on :: proc(t: ^testing.T) {
	ui, s := scroller_ui()
	defer sk.destroy(ui)
	sk.touch_down(ui, {50, 90})
	y: f32 = 90
	v: f32
	for _ in 0 ..< 4 { // 20 px up every 16 ms
		sk.step_clock(ui, 16)
		y -= 20
		sk.touch_move(ui, {50, y})
		v = 0.8 * (20.0 / 16.0) + 0.2 * v
	}
	testing.expect_value(t, sk.scroll_offset(ui, s).y, 80) // the content follows the finger at once
	sk.step_clock(ui, 20)
	sk.touch_up(ui, {50, y})
	testing.expect(t, wants_frames(ui), "a flick asks for frames")
	for _ in 0 ..< 200 {
		sk.step_clock(ui, 16)
		sk.update(ui)
	}
	want := 80 + 325 * (v - 0.02)
	testing.expectf(t, abs(sk.scroll_offset(ui, s).y - want) < 3, "flicked to %v, want about %v", sk.scroll_offset(ui, s).y, want)
	sk.step_clock(ui, 2000)
	sk.update(ui)
	testing.expect(t, !wants_frames(ui), "it stopped by itself")

	// Again, stopped by the next finger.
	sk.touch_down(ui, {50, 90})
	sk.touch_move(ui, {50, 60})
	sk.step_clock(ui, 16)
	sk.touch_move(ui, {50, 30})
	sk.step_clock(ui, 16)
	sk.touch_up(ui, {50, 30})
	sk.step_clock(ui, 50)
	sk.update(ui)
	flicking := sk.scroll_offset(ui, s).y
	sk.touch_down(ui, {50, 90})
	sk.step_clock(ui, 200)
	sk.update(ui)
	testing.expect_value(t, sk.scroll_offset(ui, s).y, flicking) // held still
}

// A finger that stops before it lifts does not flick, and one that never
// moved past the slop taps (and a second tap soon after is a double click).
@(test)
touch_tap_and_rest :: proc(t: ^testing.T) {
	ui := new_ui(`#b { width: 80px; height: 30px } #s { width: 200px; height: 100px; overflow: auto } .tall { height: 5000px; flex-shrink: 0 }`, {300, 300})
	defer sk.destroy(ui)
	s := sk.mount(ui, sk.col(id = "s", children = {sk.button("tap", Msg.Inc, id = "b"), sk.col(class = "tall")}))
	sk.update(ui)
	b := sk.rect(ui, sk.find(ui, "b"))
	p := [2]f32{b.x + 10, b.y + 10}
	sk.touch_down(ui, p)
	sk.touch_move(ui, p + {3, 3}) // under the slop: still a tap
	sk.touch_up(ui, p + {3, 3})
	evs := without_focus(ui)
	testing.expect_value(t, len(evs), 1)
	testing.expect_value(t, sk.scroll_offset(ui, s).y, 0)
	clear(&ui.events)

	// Drag, hold still for a while, lift: no flick.
	sk.touch_down(ui, {50, 90})
	sk.step_clock(ui, 16)
	sk.touch_move(ui, {50, 40})
	sk.step_clock(ui, 500)
	sk.touch_up(ui, {50, 40})
	sk.step_clock(ui, 300)
	sk.update(ui)
	testing.expect_value(t, sk.scroll_offset(ui, s).y, 50)
}

// A touchpad's scroll (precise wheel steps) that ends while fast flicks on;
// a slow one, a wheel's notches and a UI that turned it off do not.
@(test)
touchpad_scroll_flicks_on_when_it_ends_fast :: proc(t: ^testing.T) {
	scroll :: proc(ui: ^sk.UI, step: f32, precise := true) {
		for _ in 0 ..< 5 {
			sk.step_clock(ui, 16)
			sk.pointer_wheel(ui, {50, 50}, {0, step}, precise)
		}
	}
	rest :: proc(ui: ^sk.UI, s: sk.Node) -> f32 {
		at := sk.scroll_offset(ui, s).y
		sk.step_clock(ui, 50) // no step for a while: the fingers lifted
		sk.update(ui)
		for _ in 0 ..< 200 {
			sk.step_clock(ui, 16)
			sk.update(ui)
		}
		return sk.scroll_offset(ui, s).y - at
	}
	{
		ui, s := scroller_ui()
		defer sk.destroy(ui)
		sk.set_touchpad_momentum(ui, true)
		scroll(ui, 20) // 1.25 px/ms
		testing.expect_value(t, sk.scroll_offset(ui, s).y, 100)
		extra := rest(ui, s)
		testing.expectf(t, extra > 100, "a flick of %v px", extra)
	}
	{
		ui, s := scroller_ui()
		defer sk.destroy(ui)
		sk.set_touchpad_momentum(ui, true)
		scroll(ui, 2) // 0.125 px/ms: a slow scroll
		testing.expect_value(t, rest(ui, s), 0)
	}
	{
		ui, s := scroller_ui()
		defer sk.destroy(ui)
		sk.set_touchpad_momentum(ui, true)
		scroll(ui, 20, precise = false) // notches
		testing.expect_value(t, rest(ui, s), 0)
	}
	{
		ui, s := scroller_ui()
		defer sk.destroy(ui)
		sk.set_touchpad_momentum(ui, false)
		scroll(ui, 20)
		testing.expect_value(t, rest(ui, s), 0)
	}
}

// A flick that reaches the end of the content stops there.
@(test)
fling_stops_at_the_end :: proc(t: ^testing.T) {
	ui := new_ui(`#s { width: 200px; height: 100px; overflow: auto } .tall { height: 300px; flex-shrink: 0 }`, {300, 300})
	defer sk.destroy(ui)
	s := sk.mount(ui, sk.col(id = "s", children = {sk.col(class = "tall")}))
	sk.update(ui)
	sk.touch_down(ui, {50, 90})
	for k in 1 ..= 3 {
		sk.step_clock(ui, 16)
		sk.touch_move(ui, {50, 90 - 30 * f32(k)})
	}
	sk.step_clock(ui, 10)
	sk.touch_up(ui, {50, 0})
	for _ in 0 ..< 10 {
		sk.step_clock(ui, 16)
		sk.update(ui)
	}
	testing.expect_value(t, sk.scroll_offset(ui, s).y, 200)
	sk.step_clock(ui, 2000) // the bar's waiting out
	sk.update(ui)
	testing.expect(t, !wants_frames(ui))
}

// Holding the mouse on the track goes on paging, 400 ms after the first
// page and then every 90 ms, until the thumb reaches the pointer or the
// button is let go.
@(test)
track_press_repeats_while_held :: proc(t: ^testing.T) {
	ui := new_ui(`#s { width: 200px; height: 100px; overflow: auto } .tall { height: 300px; flex-shrink: 0 }`, {300, 200})
	defer sk.destroy(ui)
	s := sk.mount(ui, sk.col(id = "s", children = {sk.col(class = "tall")}))
	sk.update(ui)
	sk.pointer_move(ui, {100, 50})
	sk.pointer_down(ui, {196, 95})
	testing.expect_value(t, sk.scroll_offset(ui, s).y, 90)
	sk.step_clock(ui, 399)
	sk.update(ui)
	testing.expect_value(t, sk.scroll_offset(ui, s).y, 90) // not yet
	sk.step_clock(ui, 1)
	sk.update(ui)
	testing.expect_value(t, sk.scroll_offset(ui, s).y, 180)
	sk.step_clock(ui, 90)
	sk.update(ui)
	testing.expect_value(t, sk.scroll_offset(ui, s).y, 200) // the end: the thumb is at the pointer
	sk.pointer_up(ui, {196, 95})

	// Let go before the repeat: one page only.
	sk.scroll_to(ui, s, {0, 0})
	sk.update(ui)
	sk.pointer_down(ui, {196, 95})
	sk.step_clock(ui, 300)
	sk.pointer_up(ui, {196, 95})
	sk.step_clock(ui, 2000)
	sk.update(ui)
	testing.expect_value(t, sk.scroll_offset(ui, s).y, 90)

	// Holding on a stepped clock that jumped far owes every page.
	sk.scroll_to(ui, s, {0, 0})
	sk.update(ui)
	sk.pointer_down(ui, {196, 95})
	sk.step_clock(ui, 2000)
	sk.update(ui)
	testing.expect_value(t, sk.scroll_offset(ui, s).y, 200)
	sk.pointer_up(ui, {196, 95})
}

// The bar shows while the box is hovered, stays for 700 ms after the pointer
// left and fades out over 250 ms; scrolling without the pointer there shows
// it too.
@(test)
scrollbar_lingers_and_fades_after_hover_and_scrolling :: proc(t: ^testing.T) {
	ui := bar_ui_fade()
	defer sk.destroy(ui)
	s := sk.find(ui, "list")
	pixel :: proc(ui: ^sk.UI, y: f32 = 10) -> [4]u8 {
		sk.update(ui)
		return thumb_pixel_fade(ui, y)
	}
	testing.expect_value(t, pixel(ui), WHITE) // overflow auto: hidden until hovered
	sk.pointer_move(ui, {100, 50})
	full := pixel(ui)
	testing.expect(t, full != WHITE)
	sk.pointer_move(ui, {250, 150}) // away
	testing.expect_value(t, pixel(ui), full)
	sk.step_clock(ui, 600)
	testing.expect_value(t, pixel(ui), full)
	sk.step_clock(ui, 225) // 700 + 125: half way out
	half := pixel(ui)
	testing.expect(t, half != WHITE && half != full, "half faded")
	testing.expect(t, half[0] > full[0], "lighter than the thumb")
	sk.step_clock(ui, 200)
	testing.expect_value(t, pixel(ui), WHITE)

	// A scroll shows it again, without the pointer in the box.
	sk.scroll_to(ui, s, {0, 50}) // the thumb moved to y 18-51
	testing.expect(t, pixel(ui, 40) != WHITE)
	sk.step_clock(ui, 1000)
	testing.expect_value(t, pixel(ui, 40), WHITE)
}

@(private = "file")
bar_ui_fade :: proc() -> ^sk.UI {
	ui := new_ui(`
:root { background: #ffffff }
#root { align-items: flex-start }
#list { width: 200px; height: 100px; overflow: auto; background: #ffffff }
.row { height: 30px; flex-shrink: 0; background: #ffffff; border-width: 0 }
#list.thin { scrollbar-width: thin }`, {300, 200})
	rows := make([]sk.Desc, 10, context.temp_allocator)
	for &r, k in rows do r = sk.button(fmt.tprintf("row %d", k), Msg.Inc, id = fmt.tprintf("row-%d", k), class = "row")
	sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "list", children = rows)}))
	sk.update(ui)
	return ui
}

@(private = "file")
thumb_pixel_fade :: proc(ui: ^sk.UI, y: f32) -> [4]u8 {
	canvas := sk.render(ui, context.temp_allocator)
	return raster.pixel(&canvas, 200 - 2 - 4, int(y))
}

// A thin bar (5px) is grabbed from further in: up to 12px from the box's
// edge, so it is not a needle; content further in keeps its clicks.
@(test)
thin_scrollbar_has_a_wider_grab :: proc(t: ^testing.T) {
	ui := bar_ui_fade()
	defer sk.destroy(ui)
	sk.set_class(ui, sk.find(ui, "list"), "thin", true)
	sk.update(ui)
	sk.pointer_move(ui, {100, 50})
	// The thumb is at x 193-198; x 190 is 3px away from it.
	row0 := sk.rect(ui, sk.find(ui, "row-0")).y
	sk.pointer_down(ui, {190, 10})
	sk.pointer_move(ui, {190, 42})
	sk.pointer_up(ui, {190, 42})
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "row-0")).y, row0 - 100) // dragged, not clicked
	testing.expect_value(t, len(without_focus(ui)), 0)
	// Further in is content.
	sk.pointer_down(ui, {170, 50})
	sk.pointer_up(ui, {170, 50})
	testing.expect_value(t, len(without_focus(ui)), 1)
}

// While the pointer rests below a container a selection is dragged out of,
// it goes on scrolling with the clock, 40 px per 16 ms at most.
@(test)
selection_autoscroll_goes_on_while_the_pointer_rests :: proc(t: ^testing.T) {
	ui := new_ui(`#s { width: 200px; height: 100px; overflow: auto } .tall { height: 2000px; flex-shrink: 0 }`, {300, 300})
	defer sk.destroy(ui)
	s := sk.mount(ui, sk.col(id = "s", children = {sk.text("selectable text", id = "t"), sk.col(class = "tall")}))
	sk.update(ui)
	text := sk.find(ui, "t")
	r := sk.rect(ui, text)
	sk.pointer_down(ui, {r.x + 2, r.y + 2})
	testing.expect_value(t, ui.selecting, text)
	sk.pointer_move(ui, {r.x + 5, 150}) // 50px below: the full 40 px a frame
	testing.expect_value(t, sk.scroll_offset(ui, s).y, 40) // (a paused clock: one frame's worth)
	// No more pointer events: the clock alone scrolls.
	for _ in 0 ..< 5 {
		sk.step_clock(ui, 16)
		sk.update(ui)
	}
	testing.expect_value(t, sk.scroll_offset(ui, s).y, 40 + 5 * 40)
	// Nearer the edge it is slower: 10px below is a quarter.
	sk.pointer_move(ui, {r.x + 5, 110})
	at := sk.scroll_offset(ui, s).y
	sk.step_clock(ui, 32)
	sk.update(ui)
	testing.expect_value(t, sk.scroll_offset(ui, s).y - at, 20)
	testing.expect(t, wants_frames(ui), "the drag needs frames to go on")
	sk.pointer_up(ui, {r.x + 5, 110})
	at = sk.scroll_offset(ui, s).y
	sk.step_clock(ui, 200)
	sk.update(ui)
	testing.expect_value(t, sk.scroll_offset(ui, s).y, at) // let go: it stops
}

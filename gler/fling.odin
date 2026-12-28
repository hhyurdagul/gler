package gler

import "core:math"

// Scrolling that is more than a wheel notch: a finger dragging the content
// and flicking it (`touch_down`, `touch_move`, `touch_up`), a touchpad's
// two-finger scroll carrying on after the fingers lift, and the clock-driven
// parts of scrollbars (the track's press repeating, bars fading out after
// the pointer or the scrolling stopped, the selection's autoscroll going on
// while the pointer rests outside the box). Everything here moves with the
// UI's clock (`clock_ms`), so a paused clock stepped by `step_clock` replays
// it exactly; a window or page asks for a frame while anything moves
// (`scroll_next_ms`).

// How far a finger may move (logical px) before a touch is a scroll, not a tap.
@(private)
TOUCH_SLOP :: 8
// A flick slows down as e^(-t/FLING_TAU_MS): the distance it still covers is
// its speed (px/ms) times this.
@(private)
FLING_TAU_MS :: 325
// A finger that lifts slower than this (px/ms), or rested this long (ms)
// before it lifts, does not flick; a fling ends below FLING_STOP px/ms.
@(private)
FLING_MIN :: 0.1
@(private)
FLING_LIFT_MS :: 100
@(private)
FLING_STOP :: 0.02
// Taps closer than this (ms and px) in a row count as a double click.
@(private)
TAP_MULTI_MS :: 500
@(private)
TAP_MULTI_PX :: 4
// A touchpad scroll (wheel events with fractional steps) has ended when no
// event came for this long (ms); it then flicks on when it was at least this
// fast (px/ms) at its last event. Events more than PAD_STREAM_MS apart are
// not one scroll.
@(private)
PAD_LIFT_MS :: 45
@(private)
PAD_STREAM_MS :: 100
@(private)
PAD_MIN :: 0.4
// The wheel's own animation (a container with `scroll-behavior: smooth`).
@(private)
WHEEL_SMOOTH_MS :: 140
// The scrollbar track repeats its page every HOLD_REPEAT_MS after HOLD_DELAY_MS.
@(private)
HOLD_DELAY_MS :: 400
@(private)
HOLD_REPEAT_MS :: 90
// An auto scrollbar shows for BAR_LINGER_MS after the pointer left its box or
// it last scrolled, then fades out over BAR_FADE_MS.
@(private)
BAR_LINGER_MS :: 700
@(private)
BAR_FADE_MS :: 250

// A flick: the content under `at` keeps moving, `v` px/ms at first, slowing
// down; `done` is how far it moved so far.
@(private)
Fling :: struct {
	on:    bool,
	at:    [2]f32,
	v:     [2]f32,
	done:  [2]f32,
	start: i64, // clock ms
	ends:  f32, // ms after the start when it is too slow to go on
}

// A touchpad scroll as wheel events show it.
@(private)
Pad_Stream :: struct {
	on: bool,
	at: [2]f32,
	v:  [2]f32, // px/ms, in wheel delta terms
	ms: i64,    // the last event
}

// The scrollbar track pressed and held.
@(private)
Track_Hold :: struct {
	node:    Node,
	axis:    int,
	on:      bool,
	next_ms: i64, // the next page
}

// An auto scrollbar that shows: while its box is hovered or its thumb
// dragged (`active`), then from `since` (when that stopped, or the last
// scroll) for a while and fading out (bar_level).
@(private)
Bar_Fade :: struct {
	node:   Node,
	active: bool,
	since:  i64,
}

@(private)
Scroll_Input :: struct {
	// One finger on a touch screen.
	by_finger:       bool,   // what happens now is a finger's doing: it presses no scrollbar
	finger:          bool,   // the pointer is where a finger left it: no scrollbar shows for it (bar_hovered)
	touching:        bool,
	scrolling:       bool,   // it moved past the slop: it scrolls, it is no tap
	held:            Hold,   // it stayed where it went down (touch_hold.odin)
	down_ms:         i64,
	edit_menu:       Node,   // the menu a held finger on text or a right press on a field opens, while it is open
	edit_target:     Edit_Target, // what it is about
	edit_ask:        Edit_Ask, // the Context_Menu event that opens it unless the app answers it
	pressing:        bool,   // it went down on a node that tracks the pointer: it presses it (no scroll, no tap)
	start:           [2]f32, // where it went down
	at:              [2]f32, // where it is
	last:            [2]f32, // ...when it last scrolled
	last_ms:         i64,
	v:               [2]f32, // px/ms in wheel delta terms (what the content should move by)
	tap_ms:          i64,    // the last tap, for counting double taps
	tap_at:          [2]f32,
	taps:            int,
	fling:           Fling,
	pinch:           Pinch,  // two fingers (zoom.odin)
	// A touchpad.
	pad:             Pad_Stream,
	no_pad_momentum: bool, // a touchpad's scroll does not flick on (the system does it, or the app does not want it)
	hold:            Track_Hold,
	// Dragging a selection past the edge of a scroll container.
	auto_ms:         i64,  // the last autoscroll step (clock ms), 0 = none yet this drag
	auto_live:       bool, // the pointer is past the edge: it keeps scrolling
	reselect:        bool, // the selection follows the content again on the next tick
	bars:            [dynamic]Bar_Fade,
}

@(private)
scroll_input_init :: proc(ui: ^UI) {
	// Linux has no kinetic touchpad scrolling below the toolkit (libinput
	// reports the fingers, SDL the steps); macOS and Windows send their own
	// momentum as wheel events, and a browser takes its page's.
	ui.scroll_input.no_pad_momentum = ODIN_OS != .Linux
}

@(private)
scroll_input_destroy :: proc(ui: ^UI) {
	delete(ui.scroll_input.bars)
}

// Whether a touchpad's scroll flicks on after the fingers lift (on by
// default on Linux: nothing below the app does it there).
touchpad_momentum :: proc(ui: ^UI) -> bool {
	return !ui.scroll_input.no_pad_momentum
}

set_touchpad_momentum :: proc(ui: ^UI, on: bool) {
	ui.scroll_input.no_pad_momentum = !on
	if !on do ui.scroll_input.pad = {}
}

// ---- A finger on a touch screen

// A finger went down at window point `pos`. One finger scrolls or taps at a
// time; a second may pinch (`touch_second_down`), others are ignored by the
// callers. A tap (a finger that lifts where
// it went down) presses and releases the left button there; a finger that
// moves past TOUCH_SLOP scrolls what is under where it went down, by the
// precise (never eased) steps of its motion, and flicks on when it lifts
// still moving (`touch_up`). On a node that tracks the pointer
// (set_track_pointer) it is the left button instead: pressed at once, it
// moves, lifts or is taken away as the pointer; so it is on a slider once it
// moves along it.
touch_down :: proc(ui: ^UI, pos: [2]f32) {
	stop_scrolling_input(ui)
	t := &ui.scroll_input
	t.at = pos
	t.by_finger = true
	defer t.by_finger = false
	update(ui)
	if p := tracker_of(ui, hit_test(ui, pos)); p != 0 && .Disabled not_in ui.nodes[p].flags && .Finger_Scrolls not_in ui.nodes[p].bits {
		t.touching, t.pressing, t.last = true, true, pos
		pointer_down(ui, pos)
		return
	}
	t.touching, t.scrolling, t.pressing, t.held, t.down_ms = true, false, false, .No, clock_ms(ui)
	t.start, t.last, t.last_ms, t.v = pos, pos, clock_ms(ui), {}
}

// The finger moved to `pos`.
touch_move :: proc(ui: ^UI, pos: [2]f32) {
	t := &ui.scroll_input
	t.at = pos
	if t.pinch.on do pinch_move(ui, 0, pos)
	if !t.touching do return
	t.by_finger = true
	defer t.by_finger = false
	if t.pressing {
		t.last = pos
		pointer_move(ui, pos)
		return
	}
	if t.held != .No {
		if t.held == .Text do pointer_move(ui, pos)
		return
	}
	d := pos - t.start
	if !t.scrolling && d.x * d.x + d.y * d.y < TOUCH_SLOP * TOUCH_SLOP do return
	if !t.scrolling {
		// Along a slider it is its thumb's drag; across, it scrolls.
		if s := hit_test(ui, t.start); s != 0 && ui.nodes[s].kind == .Slider && .Disabled not_in ui.nodes[s].flags {
			if axis, _, _ := slider_track(ui, s); abs(d[axis]) > abs(d[1 - axis]) {
				t.pressing = true
				pointer_down(ui, t.start)
				pointer_move(ui, pos)
				return
			}
		}
	}
	t.scrolling = true
	now := clock_ms(ui)
	delta := t.last - pos // the content follows the finger: a finger moving up scrolls down
	if dt := now - t.last_ms; dt > 0 {
		t.v = 0.8 * delta / f32(dt) + 0.2 * t.v
		t.last_ms = now
	}
	t.last = pos
	wheel_input(ui, t.start, delta, true, false)
}

// The finger lifted at `pos`.
touch_up :: proc(ui: ^UI, pos: [2]f32) {
	t := &ui.scroll_input
	t.pinch = {}
	if !t.touching do return
	t.by_finger = true
	defer t.by_finger = false
	t.touching = false
	if t.pressing {
		t.pressing = false
		pointer_up(ui, pos)
		return
	}
	if t.held != .No {
		hold_up(ui, pos)
		t.held = .No
		return
	}
	now := clock_ms(ui)
	if t.scrolling {
		if now - t.last_ms < FLING_LIFT_MS && math.hypot(t.v.x, t.v.y) > FLING_MIN do fling_start(ui, t.start, t.v)
		return
	}
	// A tap.
	at := t.start
	if t.taps > 0 && now - t.tap_ms < TAP_MULTI_MS && abs(at.x - t.tap_at.x) < TAP_MULTI_PX && abs(at.y - t.tap_at.y) < TAP_MULTI_PX {
		t.taps += 1
	} else {
		t.taps = 1
	}
	t.tap_ms, t.tap_at = now, at
	pointer_down(ui, at, clicks = t.taps)
	pointer_up(ui, at)
	when MOBILE || ODIN_OS == .JS do window_keyboard_again(ui)
}

// The system took the finger (a call, a gesture): no tap, no flick.
touch_cancel :: proc(ui: ^UI) {
	ui.scroll_input.pinch = {}
	ui.scroll_input.touching = false
	ui.scroll_input.scrolling = false
	if ui.scroll_input.pressing || ui.scroll_input.held == .Text {
		ui.scroll_input.pressing, ui.scroll_input.held = false, .No
		pointer_cancel(ui)
	}
}

// ---- Flicks

@(private)
fling_start :: proc(ui: ^UI, at, v: [2]f32) {
	speed := math.hypot(v.x, v.y)
	if speed <= FLING_STOP do return
	ui.scroll_input.fling = {on = true, at = at, v = v, start = clock_ms(ui), ends = FLING_TAU_MS * math.ln(speed / FLING_STOP)}
}

// Whatever input takes over from a flick: a press, a finger, a wheel turn
// (`stop_fling`), and for a touchpad's scroll not its own steps.
@(private)
stop_fling :: proc(ui: ^UI) {
	ui.scroll_input.fling.on = false
}

@(private)
stop_scrolling_input :: proc(ui: ^UI) {
	ui.scroll_input.fling.on = false
	ui.scroll_input.pad.on = false
}

// Called by `update`: moves flicks along the clock, and starts the one a
// touchpad scroll that ended leaves.
@(private)
fling_tick :: proc(ui: ^UI) {
	s := &ui.scroll_input
	if s.pad.on && clock_ms(ui) - s.pad.ms >= PAD_LIFT_MS {
		s.pad.on = false
		if math.hypot(s.pad.v.x, s.pad.v.y) >= PAD_MIN do fling_start(ui, s.pad.at, s.pad.v)
	}
	f := &s.fling
	if !f.on do return
	t := min(f32(clock_ms(ui) - f.start), f.ends)
	// Its distance so far: the integral of v e^(-t/tau).
	want := f.v * (FLING_TAU_MS * (1 - math.exp(-t / FLING_TAU_MS)))
	d := want - f.done
	f.done = want
	if t >= f.ends do f.on = false
	if d != {} && !wheel_chain(ui, f.at, d, true) do f.on = false // nothing moves any more: it hit an end
}

// Clock ms until the flick has run out.
@(private)
fling_left_ms :: proc(ui: ^UI) -> i64 {
	f := &ui.scroll_input.fling
	if !f.on do return 0
	return max(f.start + i64(math.ceil(f.ends)) - clock_ms(ui), 0)
}

// A touchpad's wheel events at `pos` by `delta`: the velocity they show.
@(private)
pad_note :: proc(ui: ^UI, pos, delta: [2]f32) {
	if ui.scroll_input.no_pad_momentum do return
	s := &ui.scroll_input.pad
	now := clock_ms(ui)
	if !s.on || now - s.ms > PAD_STREAM_MS {
		s^ = {on = true, at = pos, ms = now}
		return
	}
	if dt := now - s.ms; dt > 0 do s.v = 0.7 * delta / f32(max(dt, 4)) + 0.3 * s.v
	s.at, s.ms = pos, now
}

// ---- The clock's frames

// Called by `update`, once per call, before anything is recomputed.
@(private)
scroll_tick :: proc(ui: ^UI) {
	s := &ui.scroll_input
	if s.fling.on || s.pad.on do fling_tick(ui)
	if s.hold.on do track_hold_tick(ui)
	if s.touching || s.edit_menu != {} do hold_tick(ui)
	if s.auto_live || s.reselect do autoscroll_tick(ui)
	if len(ui.state_chains[0]) > 0 || len(s.bars) > 0 do bars_tick(ui)
}

// Real ms until scrolling wants a frame again (-1: not before the next
// input); `frame` while something moves, else when a bar starts to fade.
@(private)
scroll_next_ms :: proc(ui: ^UI, frame: i64) -> i64 {
	s := &ui.scroll_input
	if s.fling.on || s.pad.on || s.hold.on || s.auto_live || s.reselect do return frame
	next := hold_left_ms(ui)
	now := clock_ms(ui)
	for &b in s.bars {
		if b.active do continue
		left := b.since + BAR_LINGER_MS - now
		ms := frame if left <= 0 else left
		if next < 0 || ms < next do next = ms
	}
	return next
}

// ---- Scrollbars that show for a while

// How visible node `i`'s auto scrollbars are: 1 while its box is hovered or
// a thumb dragged, or for BAR_LINGER_MS after, then fading out; 0 when it
// has not been (the hover flag and a drag show a bar by themselves).
@(private)
bar_level :: proc(ui: ^UI, i: u32) -> f32 {
	now := clock_ms(ui)
	for &b in ui.scroll_input.bars {
		if b.node.index != i || live(ui, b.node) != i do continue
		if b.active do return 1
		t := now - b.since - BAR_LINGER_MS
		return 1 if t <= 0 else max(0, 1 - f32(t) / BAR_FADE_MS)
	}
	return 0
}

// Whether the pointer is over node `i`, for its auto scrollbars: where a finger
// tapped nothing is.
@(private)
bar_hovered :: proc(ui: ^UI, i: u32) -> bool {
	return .Hover in ui.nodes[i].flags && !ui.scroll_input.finger
}

// Node `i` scrolled: its bars show for a while (`scroll_moved`).
@(private)
bar_poke :: proc(ui: ^UI, i: u32) {
	o := ui.nodes[i].style.overflow
	if o[0] != .Auto && o[1] != .Auto do return
	s := &ui.scroll_input
	now := clock_ms(ui)
	for &b in s.bars {
		if b.node.index == i && live(ui, b.node) == i {
			if !b.active do b.since = now
			return
		}
	}
	if s.bars == nil do s.bars = make([dynamic]Bar_Fade, ui.allocator)
	append(&s.bars, Bar_Fade{node = handle(ui, i), since = now})
}

@(private)
bars_tick :: proc(ui: ^UI) {
	s := &ui.scroll_input
	now := clock_ms(ui)
	// What the pointer is over now.
	for h in ui.state_chains[0] {
		n := live(ui, h)
		if n == 0 || !bar_hovered(ui, n) || !clips(ui, n) do continue
		o := ui.nodes[n].style.overflow
		if o[0] != .Auto && o[1] != .Auto do continue
		found := false
		for &b in s.bars do found ||= b.node.index == n && live(ui, b.node) == n
		if !found {
			if s.bars == nil do s.bars = make([dynamic]Bar_Fade, ui.allocator)
			append(&s.bars, Bar_Fade{node = handle(ui, n), active = true, since = now})
			ui.dirty += {.Paint}
		}
	}
	for k := len(s.bars) - 1; k >= 0; k -= 1 {
		b := &s.bars[k]
		n := live(ui, b.node)
		if n == 0 {
			unordered_remove(&s.bars, k)
			continue
		}
		held := bar_hovered(ui, n) || live(ui, ui.scroll_drag.node) == n
		if held {
			b.active = true
			continue
		}
		if b.active {
			b.active, b.since = false, now // it starts to wait out
			continue
		}
		t := now - b.since - BAR_LINGER_MS
		if t >= BAR_FADE_MS {
			unordered_remove(&s.bars, k)
			ui.dirty += {.Paint}
		} else if t > 0 {
			ui.dirty += {.Paint} // fading: each frame draws it
		}
	}
}

// Called by `update` while the track is held: the page repeats.
@(private)
track_hold_tick :: proc(ui: ^UI) {
	h := &ui.scroll_input.hold
	node := live(ui, h.node)
	if node == 0 {
		h.on = false
		return
	}
	now := clock_ms(ui)
	for _ in 0 ..< 50 { // a stepped clock may owe several
		if now < h.next_ms do break
		h.next_ms += HOLD_REPEAT_MS
		_, thumb, ok := scrollbar_rects(ui, node, h.axis)
		if !ok {
			h.on = false
			return
		}
		pos := to_local(ui, node, ui.pointer)[h.axis]
		start := thumb.y if h.axis == 1 else thumb.x
		size := thumb.h if h.axis == 1 else thumb.w
		if pos >= start && pos < start + size do continue // the thumb reached the pointer
		scrollbar_page(ui, node, h.axis, pos < start)
	}
}

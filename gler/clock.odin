package gler

import "base:intrinsics"
import "core:time"

// The app's clock, which all its windows share: what caret blinking and
// animation read. With a
// window it follows real time; without one (headless, `run FILE`, tests) it
// starts paused at 0, so screenshots are deterministic. `clock step MS`
// moves a paused clock; `clock run` lets it follow real time from there.

@(private)
CARET_BLINK_MS :: 500     // on, then off, for this long each
@(private)
CARET_BLINK_STOP_MS :: 10_000 // idle this long: the caret stays on (no wake-ups)

@(private)
Clock :: struct {
	paused:  bool,
	ms:      i64,       // the time when paused; the time at `started` when running
	started: time.Tick,
}

@(private)
clock_init :: proc(ui: ^UI, running: bool) {
	ui.clock = Clock{paused = !running, started = time.tick_now()}
}

// Milliseconds on the UI's clock.
clock_ms :: proc(ui: ^UI) -> i64 {
	c := &ui.main.clock
	if c.paused do return c.ms
	return intrinsics.saturating_add(c.ms, i64(time.duration_milliseconds(time.tick_since(c.started))))
}

// Stops the clock: time moves only with `step_clock`.
pause_clock :: proc(ui: ^UI) {
	c := &ui.main.clock
	if c.paused do return
	c.ms = clock_ms(ui)
	c.paused = true
}

// Lets the clock follow real time again, from where it stands.
run_clock :: proc(ui: ^UI) {
	c := &ui.main.clock
	if !c.paused do return
	c.started = time.tick_now()
	c.paused = false
}

// Pauses the clock and moves it forward by `ms` (the clock stops at the
// largest time it can hold instead of wrapping). A caret change since the
// last frame counts as happening before the step.
step_clock :: proc(ui: ^UI, ms: i64) {
	for w in ui.main.windows {
		caret_tick(w)
		leave_tick(w) // (so does what went since)
	}
	pause_clock(ui)
	ui.main.clock.ms = intrinsics.saturating_add(ui.main.clock.ms, max(ms, 0))
}

// Pauses the clock and moves it to the end of every running transition and
// finite animation (endless animations do not hold it back).
settle_clock :: proc(ui: ^UI) {
	left: i64
	for w in ui.main.windows do left = max(left, transitions_left_ms(w), animations_left_ms(w))
	step_clock(ui, left)
}

// Caret blink state: restarts when the focused input, its caret, selection
// or text change. Returns true when the caret's visibility changed.
@(private)
caret_tick :: proc(ui: ^UI) -> bool {
	now := clock_ms(ui)
	f := focused_input(ui)
	if f != 0 && !is_editable(ui, f) do f = 0 // shows no caret
	key := Caret_Key{}
	if f != 0 do key = {handle(ui, f), ui.nodes[f].caret, ui.nodes[f].anchor, len(ui.nodes[f].text), len(ui.preedit), ui.preedit_cursor, 0}
	if key != ui.caret_key {
		ui.caret_key = key
		ui.caret_since = now
	}
	on := f == 0 || !ui.window.blurred
	if idle := now - ui.caret_since; f != 0 && on && idle < CARET_BLINK_STOP_MS do on = (idle / CARET_BLINK_MS) % 2 == 0
	changed := on != ui.caret_on
	ui.caret_on = on
	return changed
}

@(private)
Caret_Key :: struct {
	node:           Node,
	caret, anchor:  i32,
	text_len:       int,
	preedit_len:    int,
	preedit_cursor: i32, // the IME's cursor moving in its composition shows the caret too
	line:           i32, // the line the caret is on (a textarea's scroll follows it: a same-length edit or a reflow can move it)
}

// Milliseconds of real time until the caret blinks next, -1 for never (no
// focused input, the caret stopped blinking, or the clock is paused).
@(private)
caret_next_blink :: proc(ui: ^UI) -> i64 {
	if ui.main.clock.paused || focused_input(ui) == 0 || ui.window.blurred do return -1
	idle := clock_ms(ui) - ui.caret_since
	if idle >= CARET_BLINK_STOP_MS do return -1
	return CARET_BLINK_MS - idle % CARET_BLINK_MS
}

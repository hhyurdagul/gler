package gler

import "base:intrinsics"

// Timers on the UI clock (clock.odin): each firing is an Action event
// carrying the timer's enum value, its integer `data` (`ev.action.data`, as
// a button's) and its `Timer` (`ev.timer`), about its `owner` when it was
// given one (else `ev.node` is the zero Node), handed to the app like a
// button's. `update` fires the ones that are due, so `wait` wakes for them,
// the browser's frame loop fires them, and on a paused clock (no window: run
// FILE, tests) they fire only when the clock is stepped (`clock step MS`,
// `step_clock`), keeping runs deterministic. A timer fires at most once per
// `update`: after a long step or a late wake-up it delivers one event, never
// a burst of missed ones, and a repeating timer then counts its next
// interval from now.

// A timer started with `every` or `after`; 0 = none.
Timer :: distinct u32

@(private)
Running_Timer :: struct {
	id:       Timer,
	due:      i64, // clock ms of the next firing
	interval: i64, // 0: fires once
	action:   Action,
	owner:    Node, // {} = none
}

// Reports `on_tick` every `interval_ms` ms of UI clock time (> 0), until
// `stop_timer`, with `data` as `ev.action.data` (which of several things
// the timer is for: one enum value serves them all). With an `owner` its
// events are about that node (a widget gets its own timers so) and it stops
// when the node is removed.
every :: proc(ui: ^UI, interval_ms: int, on_tick: $T, data := 0, owner := Node{}, loc := #caller_location) -> Timer where intrinsics.type_is_enum(T) {
	assert(interval_ms > 0, "gler: every needs an interval above 0 ms", loc)
	return start_timer(ui, i64(interval_ms), i64(interval_ms), make_action(on_tick, data), owner)
}

// Reports `on_fire` once, `delay_ms` ms of UI clock time from now (0: at
// the next `update`), with `data` as `ev.action.data` and `owner` as for
// `every`. `stop_timer` cancels it.
after :: proc(ui: ^UI, delay_ms: int, on_fire: $T, data := 0, owner := Node{}, loc := #caller_location) -> Timer where intrinsics.type_is_enum(T) {
	assert(delay_ms >= 0, "gler: after needs a delay of 0 ms or more", loc)
	return start_timer(ui, i64(delay_ms), 0, make_action(on_fire, data), owner)
}

// Whether timer `t` will fire again: started and not stopped, and for an
// `after` not fired yet. False for 0.
is_timer_active :: proc(ui: ^UI, t: Timer) -> bool {
	if t == 0 do return false
	for r in ui.timers do if r.id == t do return r.owner == {} || is_valid(ui, r.owner)
	return false
}

// Stops a timer: it fires no more, and a firing already made but not yet
// handled (the app is working through a batch whose later event is this
// timer's) is cancelled too, as a browser's clearTimeout cancels a callback
// that is due but has not run. (An app that drives the UI without `wait` and
// is iterating `poll` while it stops one finds the cancelled firing in place
// as an empty Action event, which nothing decodes: the slice it iterates
// does not move.) Does nothing for 0 or a timer that has finished (a fired
// `after`) or was stopped.
stop_timer :: proc(ui: ^UI, t: Timer) {
	if t == 0 do return
	// The batch the app is handling must not move or shrink under its loop:
	// a cancelled event stays in place as an empty Action (no node, no
	// timer, `action` decodes as nothing). Events not handed out yet go.
	// Without a `wait` (empty batch) `poll` shows `ui.events`, so those stay
	// in place as well.
	for &ev in ui.batch do if ev.timer == t do ev = {}
	if len(ui.batch) == 0 {
		for &ev in ui.events do if ev.timer == t do ev = {}
	} else {
		for k := 0; k < len(ui.events); {
			if ui.events[k].timer == t {
				ordered_remove(&ui.events, k)
			} else {
				k += 1
			}
		}
	}
	for r, k in ui.timers {
		if r.id != t do continue
		ordered_remove(&ui.timers, k)
		return
	}
}

// `a + b` for non-negative `b`, held at the largest i64: a timer started
// with a huge delay is due at the end of time, not at a wrapped moment.
@(private)
saturating_add :: proc(a, b: i64) -> i64 {
	if a > max(i64) - b do return max(i64)
	return a + b
}

@(private)
start_timer :: proc(ui: ^UI, delay, interval: i64, action: Action, owner: Node) -> Timer {
	if ui.timers == nil do ui.timers = make([dynamic]Running_Timer, ui.allocator)
	ui.main.last_timer += 1 // of all windows: one's id is no other's
	append(&ui.timers, Running_Timer{id = ui.main.last_timer, due = saturating_add(clock_ms(ui), delay), interval = interval, action = action, owner = owner})
	return ui.main.last_timer
}

// Called by `update`: an Action event for every timer that is due, in the
// order they were started. A repeating timer keeps its phase when on time
// and counts from now when late.
@(private)
timers_tick :: proc(ui: ^UI) {
	if len(ui.timers) == 0 do return
	now := clock_ms(ui)
	kept := 0
	for &r in ui.timers {
		if r.owner != {} && !is_valid(ui, r.owner) do continue // due or not: it never fires
		if r.due <= now {
			append(&ui.events, Event{kind = .Action, node = r.owner, action = r.action, timer = r.id})
			if r.interval == 0 do continue
			r.due = saturating_add(r.due, r.interval)
			if r.due <= now do r.due = saturating_add(now, r.interval)
		}
		ui.timers[kept] = r
		kept += 1
	}
	resize(&ui.timers, kept)
}

// Whether `events` are all timer firings and posts: `wait` holds such a
// batch back for a turn of the loop when the batch before it was made the
// same way.
@(private)
background_events_only :: proc(events: []Event) -> bool {
	for ev in events do if ev.timer == 0 && ev.source != .Post do return false
	return true
}

// Real-time ms until the next timer fires, -1 for none (or when the clock
// is paused: then only `clock step` fires them). At most max(i32): the wait
// calls that sleep this long (SDL, poll) take a 32-bit count of ms, and
// waking early for a timer further away than ~24 days only re-waits.
@(private)
timer_next_ms :: proc(ui: ^UI) -> i64 {
	if len(ui.timers) == 0 || ui.main.clock.paused do return -1
	now := clock_ms(ui)
	next := ui.timers[0].due
	for r in ui.timers[1:] do next = min(next, r.due)
	return clamp(next - now, 0, i64(max(i32)))
}

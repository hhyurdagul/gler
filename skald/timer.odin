package skald

import "base:intrinsics"

// Timers on the UI clock (clock.odin): each firing is an Action event
// carrying the timer's enum value, with no node (`ev.node` is the zero
// Node), handed to the app like a button's. `update` fires the ones that
// are due, so `wait` wakes for them, the browser's frame loop fires them,
// and on a paused clock (no window: run FILE, tests) they fire only when the
// clock is stepped (`clock step MS`, `step_clock`), keeping runs
// deterministic. A timer fires at most once per `update`: after a long step
// or a late wake-up it delivers one event, never a burst of missed ones, and
// a repeating timer then counts its next interval from now.

// A timer started with `every` or `after`; 0 = none.
Timer :: distinct u32

@(private)
Running_Timer :: struct {
	id:       Timer,
	due:      i64, // clock ms of the next firing
	interval: i64, // 0: fires once
	action:   Action,
}

// Reports `on_tick` every `interval_ms` ms of UI clock time (> 0), until
// `stop_timer`.
every :: proc(ui: ^UI, interval_ms: int, on_tick: $T, loc := #caller_location) -> Timer where intrinsics.type_is_enum(T) {
	assert(interval_ms > 0, "skald: every needs an interval above 0 ms", loc)
	return start_timer(ui, i64(interval_ms), i64(interval_ms), make_action(on_tick))
}

// Reports `on_fire` once, `delay_ms` ms of UI clock time from now (0: at
// the next `update`). `stop_timer` cancels it.
after :: proc(ui: ^UI, delay_ms: int, on_fire: $T, loc := #caller_location) -> Timer where intrinsics.type_is_enum(T) {
	assert(delay_ms >= 0, "skald: after needs a delay of 0 ms or more", loc)
	return start_timer(ui, i64(delay_ms), 0, make_action(on_fire))
}

// Stops a timer: it fires no more. Does nothing for 0 or a timer that has
// finished (a fired `after`) or was stopped.
stop_timer :: proc(ui: ^UI, t: Timer) {
	if t == 0 do return
	for r, k in ui.timers {
		if r.id != t do continue
		ordered_remove(&ui.timers, k)
		return
	}
}

@(private)
start_timer :: proc(ui: ^UI, delay, interval: i64, action: Action) -> Timer {
	if ui.timers == nil do ui.timers = make([dynamic]Running_Timer, ui.allocator)
	ui.last_timer += 1
	append(&ui.timers, Running_Timer{id = ui.last_timer, due = clock_ms(ui) + delay, interval = interval, action = action})
	return ui.last_timer
}

// Called by `update`: an Action event for every timer that is due, in the
// order they were started. A repeating timer keeps its phase when on time
// and counts from now when late.
@(private)
timers_tick :: proc(ui: ^UI) {
	if len(ui.timers) == 0 do return
	now := clock_ms(ui)
	for k := 0; k < len(ui.timers); {
		r := &ui.timers[k]
		if r.due > now {
			k += 1
			continue
		}
		append(&ui.events, Event{kind = .Action, action = r.action})
		if r.interval == 0 {
			ordered_remove(&ui.timers, k)
			continue
		}
		r.due += r.interval
		if r.due <= now do r.due = now + r.interval
		k += 1
	}
}

// Whether `events` are all timer firings (Action events without a node):
// `wait` holds such a batch back for a turn of the loop when the batch
// before it was made the same way.
@(private)
timer_events_only :: proc(events: []Event) -> bool {
	for ev in events do if ev.kind != .Action || ev.node != {} do return false
	return true
}

// Real-time ms until the next timer fires, -1 for none (or when the clock
// is paused: then only `clock step` fires them).
@(private)
timer_next_ms :: proc(ui: ^UI) -> i64 {
	if len(ui.timers) == 0 || ui.clock.paused do return -1
	now := clock_ms(ui)
	next := ui.timers[0].due
	for r in ui.timers[1:] do next = min(next, r.due)
	return max(0, next - now)
}

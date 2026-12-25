package gler_tests

import "core:fmt"
import "core:testing"
import "../gler"

@(private = "file")
Tick :: enum {Fast, Slow, Once}

// How many Action events for `want` the last update produced; clears them,
// as the next `wait` would.
@(private = "file")
fired :: proc(ui: ^gler.UI, want: Tick) -> int {
	n := 0
	for ev in gler.poll(ui) {
		msg := gler.action(ev, Tick) or_continue
		if msg == want do n += 1
	}
	clear(&ui.events)
	return n
}

@(private = "file")
step :: proc(ui: ^gler.UI, ms: i64) {
	gler.step_clock(ui, ms)
	gler.update(ui)
}

@(test)
timer_after_fires_once :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.col())
	timer := gler.after(ui, 300, Tick.Once)
	testing.expect(t, timer != 0)
	step(ui, 299)
	testing.expect_value(t, fired(ui, .Once), 0)
	step(ui, 1)
	events := gler.poll(ui)
	testing.expect_value(t, len(events), 1)
	testing.expect_value(t, events[0].kind, gler.Event_Kind.Action)
	testing.expect_value(t, events[0].node, gler.Node{}) // a timer's event has no node
	testing.expect_value(t, fired(ui, .Once), 1)
	step(ui, 1000)
	testing.expect_value(t, fired(ui, .Once), 0)
	gler.stop_timer(ui, timer) // finished: nothing to stop
	gler.stop_timer(ui, 0)
	// A zero delay fires at the next update.
	gler.after(ui, 0, Tick.Once)
	gler.update(ui)
	testing.expect_value(t, fired(ui, .Once), 1)
}

@(test)
timer_every_repeats_until_stopped :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.col())
	fast := gler.every(ui, 100, Tick.Fast)
	slow := gler.every(ui, 250, Tick.Slow)
	testing.expect(t, fast != slow)
	step(ui, 100)
	testing.expect_value(t, fired(ui, .Fast), 1)
	step(ui, 100)
	testing.expect_value(t, fired(ui, .Fast), 1)
	step(ui, 50)
	events := gler.poll(ui)
	testing.expect_value(t, len(events), 1)
	slow_msg, is_tick := gler.action(events[0], Tick)
	testing.expect(t, is_tick && slow_msg == .Slow, "the slow timer fires at 250")
	clear(&ui.events)
	step(ui, 50) // 300: the fast one keeps its phase
	testing.expect_value(t, fired(ui, .Fast), 1)

	gler.stop_timer(ui, fast)
	step(ui, 200) // 500
	testing.expect_value(t, len(gler.poll(ui)), 1) // only the slow one
	testing.expect_value(t, fired(ui, .Slow), 1)
	gler.stop_timer(ui, fast) // stopped twice: nothing happens
	gler.stop_timer(ui, slow)
	step(ui, 1000)
	testing.expect_value(t, len(gler.poll(ui)), 0)
}

// A long step (or a late wake-up) delivers one event, not the ones it
// missed, and the next comes a full interval later.
@(test)
timer_coalesces_after_a_long_step :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.col())
	gler.every(ui, 100, Tick.Fast)
	step(ui, 1050)
	testing.expect_value(t, fired(ui, .Fast), 1)
	step(ui, 99)
	testing.expect_value(t, fired(ui, .Fast), 0)
	step(ui, 1)
	testing.expect_value(t, fired(ui, .Fast), 1)
}

// `clock step` in a commands file fires due timers, and the app handles
// their events before the next command runs, so it sees what the app did.
@(test)
timer_fires_on_clock_step_commands :: proc(t: ^testing.T) {
	ui := gler.create({quiet = true, ignore_args = true, no_window = true, commands_name = "timers.txt", commands = `expect #n 0
clock step 999
expect #n 0
clock step 1
expect #n 1
clock step 5000
expect #n 2
expect #done "no"
clock step 500
expect #done "yes"
`})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.text("0", id = "n"), gler.text("no", id = "done")}))
	gler.every(ui, 1000, Tick.Fast)
	gler.after(ui, 6500, Tick.Once)
	n := 0
	for gler.wait(ui) {
		for ev in gler.poll(ui) {
			msg := gler.action(ev, Tick) or_continue
			switch msg {
			case .Fast:
				n += 1
				gler.set_text(ui, gler.find(ui, "n"), fmt.tprint(n))
			case .Once:
				gler.set_text(ui, gler.find(ui, "done"), "yes")
			case .Slow:
			}
		}
	}
	testing.expect_value(t, gler.run_failure(ui), "")
	testing.expect_value(t, n, 2)
}

// A handler that stops a timer whose firing is later in the same batch:
// that firing is cancelled, as a browser's clearTimeout cancels a due
// callback.
@(test)
timer_stop_cancels_a_firing_in_the_same_batch :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.col())
	_ = gler.after(ui, 10, Tick.Fast)
	slow := gler.after(ui, 10, Tick.Slow)
	gler.step_clock(ui, 10)
	testing.expect(t, gler.wait(ui)) // makes the batch of both firings
	fast, slow_seen := 0, 0
	for ev in gler.poll(ui) {
		msg := gler.action(ev, Tick) or_continue
		if msg == .Fast {
			fast += 1
			gler.stop_timer(ui, slow)
		} else if msg == .Slow {
			slow_seen += 1
		}
	}
	testing.expect_value(t, fast, 1)
	testing.expect_value(t, slow_seen, 0)
}

// Events carry their timer, so two timers of one enum value are told apart
// and stopping one leaves the other's firing alone; a firing not yet in a
// batch (raised by the app's own calls) is dropped too.
@(test)
timer_events_carry_their_timer :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.col())
	a := gler.after(ui, 10, Tick.Once)
	b := gler.after(ui, 10, Tick.Once)
	c := gler.after(ui, 20, Tick.Once)
	gler.step_clock(ui, 10)
	testing.expect(t, gler.wait(ui))
	got: [dynamic]gler.Timer
	defer delete(got)
	for ev in gler.poll(ui) {
		_ = gler.action(ev, Tick) or_continue
		append(&got, ev.timer)
		if ev.timer == a {
			gler.step_clock(ui, 10)
			gler.update(ui) // c fires into the next batch
			gler.stop_timer(ui, c)
			gler.stop_timer(ui, b)
		}
	}
	testing.expect_value(t, len(got), 1)
	testing.expect_value(t, got[0], a)
	testing.expect_value(t, len(ui.events), 0) // the next batch holds nothing of c
}

// A delay or interval too large for the clock is due at the end of time, not
// at a wrapped moment (which made `every(max(int))` fire at every update).
@(test)
timer_huge_values_do_not_wrap :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.col())
	step(ui, 5)
	gler.every(ui, max(int), Tick.Fast)
	gler.after(ui, max(int), Tick.Slow)
	gler.after(ui, 30 * 24 * 3600 * 1000, Tick.Once)
	step(ui, 1000)
	testing.expect_value(t, len(ui.events), 0)
	step(ui, 30 * 24 * 3600 * 1000)
	testing.expect_value(t, len(ui.events), 1)
	testing.expect_value(t, fired(ui, .Once), 1)
}

// A timer's `data` comes with each firing (one enum value serves several
// timers), and `is_timer_active` tells which still fire.
@(test)
timer_data_and_active :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.col())
	once := gler.after(ui, 100, Tick.Once, data = 7)
	fast := gler.every(ui, 50, Tick.Fast, data = -2)
	testing.expect(t, gler.is_timer_active(ui, once) && gler.is_timer_active(ui, fast), "both started")
	testing.expect(t, !gler.is_timer_active(ui, 0), "0 is no timer")
	step(ui, 100)
	datas: [Tick]int
	for ev in gler.poll(ui) {
		msg := gler.action(ev, Tick) or_continue
		datas[msg] = ev.action.data
	}
	clear(&ui.events)
	testing.expect_value(t, datas[.Once], 7)
	testing.expect_value(t, datas[.Fast], -2)
	testing.expect(t, !gler.is_timer_active(ui, once), "an after that fired is done")
	testing.expect(t, gler.is_timer_active(ui, fast), "a repeating timer goes on")
	gler.stop_timer(ui, fast)
	testing.expect(t, !gler.is_timer_active(ui, fast), "stopped")
}

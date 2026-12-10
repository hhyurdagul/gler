package skald_tests

import "core:fmt"
import "core:testing"
import sk "../skald"

@(private = "file")
Tick :: enum {Fast, Slow, Once}

// How many Action events for `want` the last update produced; clears them,
// as the next `wait` would.
@(private = "file")
fired :: proc(ui: ^sk.UI, want: Tick) -> int {
	n := 0
	for ev in sk.poll(ui) {
		msg := sk.action(ev, Tick) or_continue
		if msg == want do n += 1
	}
	clear(&ui.events)
	return n
}

@(private = "file")
step :: proc(ui: ^sk.UI, ms: i64) {
	sk.step_clock(ui, ms)
	sk.update(ui)
}

@(test)
timer_after_fires_once :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col())
	timer := sk.after(ui, 300, Tick.Once)
	testing.expect(t, timer != 0)
	step(ui, 299)
	testing.expect_value(t, fired(ui, .Once), 0)
	step(ui, 1)
	events := sk.poll(ui)
	testing.expect_value(t, len(events), 1)
	testing.expect_value(t, events[0].kind, sk.Event_Kind.Action)
	testing.expect_value(t, events[0].node, sk.Node{}) // a timer's event has no node
	testing.expect_value(t, fired(ui, .Once), 1)
	step(ui, 1000)
	testing.expect_value(t, fired(ui, .Once), 0)
	sk.stop_timer(ui, timer) // finished: nothing to stop
	sk.stop_timer(ui, 0)
	// A zero delay fires at the next update.
	sk.after(ui, 0, Tick.Once)
	sk.update(ui)
	testing.expect_value(t, fired(ui, .Once), 1)
}

@(test)
timer_every_repeats_until_stopped :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col())
	fast := sk.every(ui, 100, Tick.Fast)
	slow := sk.every(ui, 250, Tick.Slow)
	testing.expect(t, fast != slow)
	step(ui, 100)
	testing.expect_value(t, fired(ui, .Fast), 1)
	step(ui, 100)
	testing.expect_value(t, fired(ui, .Fast), 1)
	step(ui, 50)
	events := sk.poll(ui)
	testing.expect_value(t, len(events), 1)
	slow_msg, is_tick := sk.action(events[0], Tick)
	testing.expect(t, is_tick && slow_msg == .Slow, "the slow timer fires at 250")
	clear(&ui.events)
	step(ui, 50) // 300: the fast one keeps its phase
	testing.expect_value(t, fired(ui, .Fast), 1)

	sk.stop_timer(ui, fast)
	step(ui, 200) // 500
	testing.expect_value(t, len(sk.poll(ui)), 1) // only the slow one
	testing.expect_value(t, fired(ui, .Slow), 1)
	sk.stop_timer(ui, fast) // stopped twice: nothing happens
	sk.stop_timer(ui, slow)
	step(ui, 1000)
	testing.expect_value(t, len(sk.poll(ui)), 0)
}

// A long step (or a late wake-up) delivers one event, not the ones it
// missed, and the next comes a full interval later.
@(test)
timer_coalesces_after_a_long_step :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.mount(ui, sk.col())
	sk.every(ui, 100, Tick.Fast)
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
	ui := sk.create({quiet = true, ignore_args = true, no_window = true, commands_name = "timers.txt", commands = `expect #n 0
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.text("0", id = "n"), sk.text("no", id = "done")}))
	sk.every(ui, 1000, Tick.Fast)
	sk.after(ui, 6500, Tick.Once)
	n := 0
	for sk.wait(ui) {
		for ev in sk.poll(ui) {
			msg := sk.action(ev, Tick) or_continue
			switch msg {
			case .Fast:
				n += 1
				sk.set_text(ui, sk.find(ui, "n"), fmt.tprint(n))
			case .Once:
				sk.set_text(ui, sk.find(ui, "done"), "yes")
			case .Slow:
			}
		}
	}
	testing.expect_value(t, sk.run_failure(ui), "")
	testing.expect_value(t, n, 2)
}

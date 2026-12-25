package gler_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import "../gler"
import SDL "vendor:sdl3"

@(private = "file")
Loop_Tick :: enum {A}

@(private = "file")
tick_count :: proc(events: []gler.Event) -> int {
	n := 0
	for ev in events do if _, ok := gler.action(ev, Loop_Tick); ok do n += 1
	return n
}

// A repeating timer whose handler is slower than its interval used to hand
// `wait` a timer batch every call: the commands never ran and the loop never
// ended. The commands (and the end of the run) get their turn between
// batches, and the timer's events still arrive.
@(test)
loop_slow_repeating_timer_does_not_starve_commands :: proc(t: ^testing.T) {
	ui := gler.create({quiet = true, ignore_args = true, no_window = true, commands_name = "starve.txt", commands = "clock run\nclock\nclock\n"})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col())
	gler.run_clock(ui)
	gler.every(ui, 1, Loop_Tick.A)
	time.sleep(3 * time.Millisecond) // the first firing is due when the loop starts
	waits, ticks := 0, 0
	for gler.wait(ui) {
		waits += 1
		if waits >= 500 do break
		ticks += tick_count(gler.poll(ui))
		time.sleep(3 * time.Millisecond) // the handler takes three intervals
	}
	testing.expect(t, waits < 500, "the commands ran and the loop ended")
	testing.expect(t, ticks >= 1, "the timer's events arrived")
	testing.expect_value(t, gler.run_failure(ui), "")
}

// Held-back timer events are not lost: with something else to do every
// other call (here: a command that needs the app to answer first), both
// the commands and the timer make progress.
@(test)
loop_timer_and_commands_both_progress :: proc(t: ^testing.T) {
	ui := gler.create({size = {200, 100}, quiet = true, ignore_args = true, no_window = true, commands_name = "both.txt", commands = "clock run\nclick #go\nclick #go\nclick #go\nclick #go\nclick #go\n"})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.button("Go", Msg.Inc, id = "go")}))
	gler.run_clock(ui)
	gler.every(ui, 1, Loop_Tick.A)
	time.sleep(3 * time.Millisecond)
	waits, ticks, clicks := 0, 0, 0
	for gler.wait(ui) {
		waits += 1
		if waits >= 500 do break
		for ev in gler.poll(ui) {
			if _, ok := gler.action(ev, Loop_Tick); ok {
				ticks += 1
				time.sleep(3 * time.Millisecond)
			} else if msg, is_msg := gler.action(ev, Msg); is_msg && msg == .Inc {
				clicks += 1
			}
		}
	}
	testing.expect(t, waits < 500, "the commands ran and the loop ended")
	testing.expect_value(t, clicks, 5)
	testing.expect(t, ticks >= 1, "the timer's events arrived")
}

// A repeating timer that is late by many intervals fires once, then keeps
// counting from there.
@(test)
loop_timer_late_by_ten_intervals_fires_once :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.col())
	gler.every(ui, 100, Loop_Tick.A)
	gler.step_clock(ui, 1000)
	gler.update(ui)
	testing.expect_value(t, tick_count(gler.poll(ui)), 1)
	clear(&ui.events)
	gler.update(ui)
	testing.expect_value(t, tick_count(gler.poll(ui)), 0) // no catch-up burst
	gler.step_clock(ui, 99)
	gler.update(ui)
	testing.expect_value(t, tick_count(gler.poll(ui)), 0)
	gler.step_clock(ui, 1)
	gler.update(ui)
	testing.expect_value(t, tick_count(gler.poll(ui)), 1)
}

@(private = "file")
HIDE_CSS :: `
.gone { display: none }
.ghost { visibility: hidden }
#outer:focus-within { opacity: 0.5 }
`

@(test)
focus_hidden_by_css_is_dropped_button :: proc(t: ^testing.T) {
	ui := new_ui(HIDE_CSS)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "outer", children = {gler.col(id = "panel", children = {gler.button("B", Msg.Inc, id = "b")})}))
	b := gler.find(ui, "b")
	panel := gler.find(ui, "panel")
	testing.expect(t, gler.focus(ui, b))
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "outer")).opacity, 0.5)

	gler.set_class(ui, panel, "gone", true) // the focused button's parent disappears
	gler.key_down(ui, .Enter)
	for ev in gler.poll(ui) do testing.expect(t, ev.kind != .Action, "a hidden button reports no action")
	_, has_focus := gler.focused(ui)
	testing.expect(t, !has_focus, "focus left the hidden button")
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "outer")).opacity, 1) // :focus-within follows

	// Shown again, it can take focus again.
	gler.set_class(ui, panel, "gone", false)
	testing.expect(t, gler.focus(ui, b))
	// visibility: hidden on an ancestor drops it too.
	gler.set_class(ui, panel, "ghost", true)
	gler.update(ui)
	_, has_focus = gler.focused(ui)
	testing.expect(t, !has_focus)
}

@(test)
focus_hidden_by_css_is_dropped_input :: proc(t: ^testing.T) {
	ui := new_ui(HIDE_CSS)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.input(id = "in"), gler.button("B", Msg.Inc, id = "b")}))
	in_ := gler.find(ui, "in")
	testing.expect(t, gler.focus(ui, in_))
	gler.set_class(ui, in_, "gone", true)
	testing.expect(t, !gler.text_input(ui, "typed"), "typing goes nowhere")
	testing.expect_value(t, gler.get_text(ui, in_), "")
	for ev in gler.poll(ui) do testing.expect(t, ev.kind != .Change, "no change event")
}

// A focused node under an ancestor that gets `display: none` loses focus
// whichever way the class arrives, and closing a dialog still gives focus
// back to the node that had it.
@(test)
focus_dialog_close_restores_after_fixup :: proc(t: ^testing.T) {
	ui := new_ui(HIDE_CSS)
	defer gler.destroy(ui)
	gler.mount(ui, gler.dialog(id = "dlg", children = {gler.input(id = "reason"), gler.button("Ok", Msg.Inc, id = "ok")}))
	gler.mount(ui, gler.col(children = {gler.input(id = "name")}))
	name := gler.find(ui, "name")
	testing.expect(t, gler.focus(ui, name))
	gler.open_dialog(ui, gler.find(ui, "dlg"))
	f, _ := gler.focused(ui)
	testing.expect_value(t, f, gler.find(ui, "reason"))
	gler.close_dialog(ui, gler.find(ui, "dlg"))
	f, _ = gler.focused(ui)
	testing.expect_value(t, f, name)
}

@(private = "file")
Quit_Msg :: enum {Inc}

@(private = "file")
Quit_App :: struct {
	count: gler.Node,
	n:     int,
	saved: ^string, // the test's: what on_quit read
	quits: ^int,
}

// `on_quit` runs once when the loop ends (here: its commands did), before
// the UI goes, so it reads the nodes and the app's state as they are last.
@(test)
loop_on_quit_runs_once_before_destroy :: proc(t: ^testing.T) {
	ui := gler.create({quiet = true, ignore_args = true, no_window = true, commands_name = "quit.txt", commands = "click #inc\nclick #inc\n"})
	app: Quit_App
	gler.mount(ui, gler.col(children = {gler.button("+", Quit_Msg.Inc, id = "inc"), gler.text("0", ref = &app.count)}))
	saved: string
	quits: int
	app.saved, app.quits = &saved, &quits
	gler.loop(ui, app, proc(ui: ^gler.UI, app: ^Quit_App, events: []gler.Event) {
		for ev in events {
			if _, ok := gler.action(ev, Quit_Msg); ok {
				app.n += 1
				gler.set_text(ui, app.count, fmt.tprint(app.n))
			}
		}
	}, proc(ui: ^gler.UI, app: ^Quit_App) {
		app.quits^ += 1
		app.saved^ = fmt.aprintf("%s/%d", gler.get_text(ui, app.count), app.n)
	})
	defer delete(saved)
	testing.expect_value(t, quits, 1)
	testing.expect_value(t, saved, "2/2")
}

// `try_create` reports what `create` would exit for, with no UI left over:
// a headless app without its socket, a window that cannot open.
@(test)
try_create_reports_instead_of_exiting :: proc(t: ^testing.T) {
	ui, err := gler.try_create({quiet = true, ignore_args = true, headless = true, no_control = true})
	testing.expect(t, ui == nil && strings.contains(err, "headless needs the control socket"), err)

	// No video driver SDL can start: the window cannot open.
	_ = SDL.SetHintWithPriority(SDL.HINT_VIDEO_DRIVER, "gler-test-no-such-driver", .OVERRIDE)
	defer _ = SDL.ResetHint(SDL.HINT_VIDEO_DRIVER)
	ui, err = gler.try_create({quiet = true, ignore_args = true, no_system_fonts = true, titlebar = .System})
	testing.expect(t, ui == nil && strings.has_prefix(err, "cannot open a window: "), err)
}

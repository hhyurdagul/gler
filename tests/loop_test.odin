package skald_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import sk "../skald"
import SDL "vendor:sdl3"

@(private = "file")
Loop_Tick :: enum {A}

@(private = "file")
tick_count :: proc(events: []sk.Event) -> int {
	n := 0
	for ev in events do if _, ok := sk.action(ev, Loop_Tick); ok do n += 1
	return n
}

// A repeating timer whose handler is slower than its interval used to hand
// `wait` a timer batch every call: the commands never ran and the loop never
// ended. The commands (and the end of the run) get their turn between
// batches, and the timer's events still arrive.
@(test)
loop_slow_repeating_timer_does_not_starve_commands :: proc(t: ^testing.T) {
	ui := sk.create({quiet = true, ignore_args = true, no_window = true, commands_name = "starve.txt", commands = "clock run\nclock\nclock\n"})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col())
	sk.run_clock(ui)
	sk.every(ui, 1, Loop_Tick.A)
	time.sleep(3 * time.Millisecond) // the first firing is due when the loop starts
	waits, ticks := 0, 0
	for sk.wait(ui) {
		waits += 1
		if waits >= 500 do break
		ticks += tick_count(sk.poll(ui))
		time.sleep(3 * time.Millisecond) // the handler takes three intervals
	}
	testing.expect(t, waits < 500, "the commands ran and the loop ended")
	testing.expect(t, ticks >= 1, "the timer's events arrived")
	testing.expect_value(t, sk.run_failure(ui), "")
}

// Held-back timer events are not lost: with something else to do every
// other call (here: a command that needs the app to answer first), both
// the commands and the timer make progress.
@(test)
loop_timer_and_commands_both_progress :: proc(t: ^testing.T) {
	ui := sk.create({size = {200, 100}, quiet = true, ignore_args = true, no_window = true, commands_name = "both.txt", commands = "clock run\nclick #go\nclick #go\nclick #go\nclick #go\nclick #go\n"})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.button("Go", Msg.Inc, id = "go")}))
	sk.run_clock(ui)
	sk.every(ui, 1, Loop_Tick.A)
	time.sleep(3 * time.Millisecond)
	waits, ticks, clicks := 0, 0, 0
	for sk.wait(ui) {
		waits += 1
		if waits >= 500 do break
		for ev in sk.poll(ui) {
			if _, ok := sk.action(ev, Loop_Tick); ok {
				ticks += 1
				time.sleep(3 * time.Millisecond)
			} else if msg, is_msg := sk.action(ev, Msg); is_msg && msg == .Inc {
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col())
	sk.every(ui, 100, Loop_Tick.A)
	sk.step_clock(ui, 1000)
	sk.update(ui)
	testing.expect_value(t, tick_count(sk.poll(ui)), 1)
	clear(&ui.events)
	sk.update(ui)
	testing.expect_value(t, tick_count(sk.poll(ui)), 0) // no catch-up burst
	sk.step_clock(ui, 99)
	sk.update(ui)
	testing.expect_value(t, tick_count(sk.poll(ui)), 0)
	sk.step_clock(ui, 1)
	sk.update(ui)
	testing.expect_value(t, tick_count(sk.poll(ui)), 1)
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "outer", children = {sk.col(id = "panel", children = {sk.button("B", Msg.Inc, id = "b")})}))
	b := sk.find(ui, "b")
	panel := sk.find(ui, "panel")
	testing.expect(t, sk.focus(ui, b))
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "outer")).opacity, 0.5)

	sk.set_class(ui, panel, "gone", true) // the focused button's parent disappears
	sk.key_down(ui, .Enter)
	for ev in sk.poll(ui) do testing.expect(t, ev.kind != .Action, "a hidden button reports no action")
	_, has_focus := sk.focused(ui)
	testing.expect(t, !has_focus, "focus left the hidden button")
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "outer")).opacity, 1) // :focus-within follows

	// Shown again, it can take focus again.
	sk.set_class(ui, panel, "gone", false)
	testing.expect(t, sk.focus(ui, b))
	// visibility: hidden on an ancestor drops it too.
	sk.set_class(ui, panel, "ghost", true)
	sk.update(ui)
	_, has_focus = sk.focused(ui)
	testing.expect(t, !has_focus)
}

@(test)
focus_hidden_by_css_is_dropped_input :: proc(t: ^testing.T) {
	ui := new_ui(HIDE_CSS)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.input(id = "in"), sk.button("B", Msg.Inc, id = "b")}))
	in_ := sk.find(ui, "in")
	testing.expect(t, sk.focus(ui, in_))
	sk.set_class(ui, in_, "gone", true)
	testing.expect(t, !sk.text_input(ui, "typed"), "typing goes nowhere")
	testing.expect_value(t, sk.get_text(ui, in_), "")
	for ev in sk.poll(ui) do testing.expect(t, ev.kind != .Change, "no change event")
}

// A focused node under an ancestor that gets `display: none` loses focus
// whichever way the class arrives, and closing a dialog still gives focus
// back to the node that had it.
@(test)
focus_dialog_close_restores_after_fixup :: proc(t: ^testing.T) {
	ui := new_ui(HIDE_CSS)
	defer sk.destroy(ui)
	sk.mount(ui, sk.dialog(id = "dlg", children = {sk.input(id = "reason"), sk.button("Ok", Msg.Inc, id = "ok")}))
	sk.mount(ui, sk.col(children = {sk.input(id = "name")}))
	name := sk.find(ui, "name")
	testing.expect(t, sk.focus(ui, name))
	sk.open_dialog(ui, sk.find(ui, "dlg"))
	f, _ := sk.focused(ui)
	testing.expect_value(t, f, sk.find(ui, "reason"))
	sk.close_dialog(ui, sk.find(ui, "dlg"))
	f, _ = sk.focused(ui)
	testing.expect_value(t, f, name)
}

@(private = "file")
Quit_Msg :: enum {Inc}

@(private = "file")
Quit_App :: struct {
	count: sk.Node,
	n:     int,
	saved: ^string, // the test's: what on_quit read
	quits: ^int,
}

// `on_quit` runs once when the loop ends (here: its commands did), before
// the UI goes, so it reads the nodes and the app's state as they are last.
@(test)
loop_on_quit_runs_once_before_destroy :: proc(t: ^testing.T) {
	ui := sk.create({quiet = true, ignore_args = true, no_window = true, commands_name = "quit.txt", commands = "click #inc\nclick #inc\n"})
	app: Quit_App
	sk.mount(ui, sk.col(children = {sk.button("+", Quit_Msg.Inc, id = "inc"), sk.text("0", ref = &app.count)}))
	saved: string
	quits: int
	app.saved, app.quits = &saved, &quits
	sk.loop(ui, app, proc(ui: ^sk.UI, app: ^Quit_App, events: []sk.Event) {
		for ev in events {
			if _, ok := sk.action(ev, Quit_Msg); ok {
				app.n += 1
				sk.set_text(ui, app.count, fmt.tprint(app.n))
			}
		}
	}, proc(ui: ^sk.UI, app: ^Quit_App) {
		app.quits^ += 1
		app.saved^ = fmt.aprintf("%s/%d", sk.get_text(ui, app.count), app.n)
	})
	defer delete(saved)
	testing.expect_value(t, quits, 1)
	testing.expect_value(t, saved, "2/2")
}

// `try_create` reports what `create` would exit for, with no UI left over:
// a headless app without its socket, a window that cannot open.
@(test)
try_create_reports_instead_of_exiting :: proc(t: ^testing.T) {
	ui, err := sk.try_create({quiet = true, ignore_args = true, headless = true, no_control = true})
	testing.expect(t, ui == nil && strings.contains(err, "headless needs the control socket"), err)

	// No video driver SDL can start: the window cannot open.
	_ = SDL.SetHintWithPriority(SDL.HINT_VIDEO_DRIVER, "skald-test-no-such-driver", .OVERRIDE)
	defer _ = SDL.ResetHint(SDL.HINT_VIDEO_DRIVER)
	ui, err = sk.try_create({quiet = true, ignore_args = true, no_system_fonts = true, titlebar = .System})
	testing.expect(t, ui == nil && strings.has_prefix(err, "cannot open a window: "), err)
}

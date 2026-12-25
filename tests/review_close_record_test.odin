#+build !js
package skald_tests

import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import SDL "vendor:sdl3"
import sk "../skald"

// Recordings of windows that close, and their replays.

@(private = "file")
Msg :: enum {
	Open,
	Close,
	Go,
	Leave,
}

// A main window that opens "side", whose button closes it as its close button
// does; the main one asks before it goes.
@(private = "file")
build :: proc(ui: ^sk.UI) {
	sk.mount(ui, sk.col(children = {
		sk.button("Open", Msg.Open, id = "open"),
		sk.button("Go", Msg.Go, id = "go"),
		sk.dialog(id = "sure", children = {sk.button("Leave", Msg.Leave, id = "leave")}),
	}))
}

@(private = "file")
handle :: proc(ui: ^sk.UI) {
	for w in sk.windows(ui) do for ev in sk.poll(w) {
		if ev.kind == .Close_Request && w == ui {
			sk.refuse_close(ui)
			sk.open_dialog(ui, sk.find(ui, "sure"))
		}
		msg := sk.action(ev, Msg) or_continue
		switch msg {
		case .Open:
			side, err := sk.open_window(ui, {name = "side", size = {200, 100}})
			if err == "" do sk.mount(side, sk.button("Close", Msg.Close, id = "close"))
		case .Close: sk.ask_to_close(w)
		case .Leave: sk.quit(ui)
		case .Go:
		}
	}
}

@(private = "file")
turns :: proc(ui: ^sk.UI) {
	for _ in 0 ..< 12 {
		sk.post(ui, Msg.Go)
		if !sk.wait(ui) do return
		handle(ui)
	}
}

@(private = "file")
press :: proc(ui: ^sk.UI, id: string) {
	sk.update(ui)
	r := sk.rect(ui, sk.find(ui, id))
	at := [2]f32{r.x + r.w / 2, r.y + r.h / 2}
	sk.pointer_move(ui, at)
	sk.pointer_down(ui, at)
	sk.pointer_up(ui, at)
}

@(private = "file")
close_by_user :: proc(ui: ^sk.UI) {
	e: SDL.Event
	e.window = {type = .WINDOW_CLOSE_REQUESTED, windowID = SDL.GetWindowID(ui.window.os.handle)}
	_ = SDL.PushEvent(&e)
}

// What `act` does in the app, recorded, then replayed: the recording and the
// replay's failure.
@(private = "file")
replayed :: proc(t: ^testing.T, act: proc(ui: ^sk.UI, path: string)) -> (recorded, failure: string) {
	ui := review_render_try_window(t)
	if ui == nil do return
	@(static) made: int
	path := tmp_path("skald-review-close-%d-%d.txt", os.get_pid(), sync.atomic_add(&made, 1)) // (tests run side by side)
	defer os.remove(path)
	build(ui)
	turns(ui)
	act(ui, path)
	_, _, err := sk.stop_recording(ui)
	testing.expect_value(t, err, "")
	review_render_done(ui)
	data, _ := os.read_entire_file(path, context.temp_allocator)
	again := sk.create({size = {200, 150}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands_name = "rec.txt", commands = string(data)})
	defer sk.destroy(again)
	build(again)
	for sk.wait(again) do handle(again)
	text := string(data)
	return text[strings.index_byte(text, '\n') + 1:], strings.clone(sk.run_failure(again), context.temp_allocator)
}

// The app's own "Close" (ask_to_close) is what the click before it does, not
// input of its own: the replay closed the window twice, and failed.
@(test)
review_close_recording_leaves_out_ask_to_close :: proc(t: ^testing.T) {
	recorded, failure := replayed(t, proc(ui: ^sk.UI, path: string) {
		_ = sk.start_recording(ui, path)
		press(ui, "open")
		turns(ui)
		side, _ := sk.find_window(ui, "side")
		press(side, "close")
		turns(ui)
		press(ui, "go")
	})
	testing.expect_value(t, recorded, "size 200 150\nclick \"#open\"\n@side click \"#close\"\nclick \"#go\"\n")
	testing.expect_value(t, failure, "")
}

// A window open since before the recording that is only closed in it: the
// replay does not have it.
@(test)
review_close_recording_leaves_out_a_window_not_used :: proc(t: ^testing.T) {
	recorded, failure := replayed(t, proc(ui: ^sk.UI, path: string) {
		press(ui, "open")
		turns(ui)
		_ = sk.start_recording(ui, path)
		side, _ := sk.find_window(ui, "side")
		close_by_user(side)
		turns(ui)
		press(ui, "go")
	})
	testing.expect_value(t, recorded, "size 200 150\nclick \"#go\"\n")
	testing.expect_value(t, failure, "")
}

// The user closes the main window and the app refuses, with a question: the
// recording goes on, and the replay needs the question to answer it.
@(test)
review_close_recording_has_the_main_window_asked :: proc(t: ^testing.T) {
	recorded, failure := replayed(t, proc(ui: ^sk.UI, path: string) {
		_ = sk.start_recording(ui, path)
		close_by_user(ui)
		turns(ui)
		press(ui, "leave")
	})
	testing.expect_value(t, recorded, "size 200 150\nwindow close\nclick \"#leave\"\n")
	testing.expect_value(t, failure, "")
}

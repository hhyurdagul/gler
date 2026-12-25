#+build !js
package gler_tests

import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import SDL "vendor:sdl3"
import "../gler"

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
build :: proc(ui: ^gler.UI) {
	gler.mount(ui, gler.col(children = {
		gler.button("Open", Msg.Open, id = "open"),
		gler.button("Go", Msg.Go, id = "go"),
		gler.dialog(id = "sure", children = {gler.button("Leave", Msg.Leave, id = "leave")}),
	}))
}

@(private = "file")
handle :: proc(ui: ^gler.UI) {
	for w in gler.windows(ui) do for ev in gler.poll(w) {
		if ev.kind == .Close_Request && w == ui {
			gler.refuse_close(ui)
			gler.open_dialog(ui, gler.find(ui, "sure"))
		}
		msg := gler.action(ev, Msg) or_continue
		switch msg {
		case .Open:
			side, err := gler.open_window(ui, {name = "side", size = {200, 100}})
			if err == "" do gler.mount(side, gler.button("Close", Msg.Close, id = "close"))
		case .Close: gler.ask_to_close(w)
		case .Leave: gler.quit(ui)
		case .Go:
		}
	}
}

@(private = "file")
turns :: proc(ui: ^gler.UI) {
	for _ in 0 ..< 12 {
		gler.post(ui, Msg.Go)
		if !gler.wait(ui) do return
		handle(ui)
	}
}

@(private = "file")
press :: proc(ui: ^gler.UI, id: string) {
	gler.update(ui)
	r := gler.rect(ui, gler.find(ui, id))
	at := [2]f32{r.x + r.w / 2, r.y + r.h / 2}
	gler.pointer_move(ui, at)
	gler.pointer_down(ui, at)
	gler.pointer_up(ui, at)
}

@(private = "file")
close_by_user :: proc(ui: ^gler.UI) {
	e: SDL.Event
	e.window = {type = .WINDOW_CLOSE_REQUESTED, windowID = SDL.GetWindowID(ui.window.os.handle)}
	_ = SDL.PushEvent(&e)
}

// What `act` does in the app, recorded, then replayed: the recording and the
// replay's failure.
@(private = "file")
replayed :: proc(t: ^testing.T, act: proc(ui: ^gler.UI, path: string)) -> (recorded, failure: string) {
	ui := review_render_try_window(t)
	if ui == nil do return
	@(static) made: int
	path := tmp_path("gler-review-close-%d-%d.txt", os.get_pid(), sync.atomic_add(&made, 1)) // (tests run side by side)
	defer os.remove(path)
	build(ui)
	turns(ui)
	act(ui, path)
	_, _, err := gler.stop_recording(ui)
	testing.expect_value(t, err, "")
	review_render_done(ui)
	data, _ := os.read_entire_file(path, context.temp_allocator)
	again := gler.create({size = {200, 150}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands_name = "rec.txt", commands = string(data)})
	defer gler.destroy(again)
	build(again)
	for gler.wait(again) do handle(again)
	text := string(data)
	return text[strings.index_byte(text, '\n') + 1:], strings.clone(gler.run_failure(again), context.temp_allocator)
}

// The app's own "Close" (ask_to_close) is what the click before it does, not
// input of its own: the replay closed the window twice, and failed.
@(test)
review_close_recording_leaves_out_ask_to_close :: proc(t: ^testing.T) {
	recorded, failure := replayed(t, proc(ui: ^gler.UI, path: string) {
		_ = gler.start_recording(ui, path)
		press(ui, "open")
		turns(ui)
		side, _ := gler.find_window(ui, "side")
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
	recorded, failure := replayed(t, proc(ui: ^gler.UI, path: string) {
		press(ui, "open")
		turns(ui)
		_ = gler.start_recording(ui, path)
		side, _ := gler.find_window(ui, "side")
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
	recorded, failure := replayed(t, proc(ui: ^gler.UI, path: string) {
		_ = gler.start_recording(ui, path)
		close_by_user(ui)
		turns(ui)
		press(ui, "leave")
	})
	testing.expect_value(t, recorded, "size 200 150\nwindow close\nclick \"#leave\"\n")
	testing.expect_value(t, failure, "")
}

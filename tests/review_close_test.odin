#+build !js
package gler_tests

import "core:strings"
import "core:testing"
import "../gler"

// Closings that overlap (gler/platform.odin: close_request, close_settle).

@(private = "file")
Step :: struct {
	log:  [dynamic]string,
	each: proc(s: ^Step, w: ^gler.UI, ev: gler.Event, nth: int),
}

// Hands every Close_Request to `each` (`nth` that one, from 1) until nothing is left to do.
@(private = "file")
settle :: proc(ui: ^gler.UI, each: proc(s: ^Step, w: ^gler.UI, ev: gler.Event, nth: int)) -> string {
	s := Step{log = make([dynamic]string, context.temp_allocator), each = each}
	for gler.wait(ui) {
		for w in gler.windows(ui) do for ev in gler.poll(w) do if ev.kind == .Close_Request {
			append(&s.log, gler.window_name(w))
			s.each(&s, w, ev, len(s.log))
		}
	}
	return strings.join(s.log[:], " ", context.temp_allocator)
}

@(private = "file")
names :: proc(ui: ^gler.UI) -> string {
	list := make([dynamic]string, context.temp_allocator)
	for w in gler.windows(ui) do append(&list, gler.window_name(w))
	return strings.join(list[:], " ", context.temp_allocator)
}

@(private = "file")
ask :: proc(ui: ^gler.UI, name: string) {
	if w, open := gler.find_window(ui, name); open do gler.ask_to_close(w)
}

// main; doc, with tools attached to it; other.
@(private = "file")
app :: proc() -> ^gler.UI {
	ui := new_ui()
	doc, _ := gler.open_window(ui, {name = "doc"})
	_, _ = gler.open_window(doc, {name = "tools", attached = true})
	_, _ = gler.open_window(ui, {name = "other"})
	return ui
}

// The document's handler asks its tool window to close as well: the document
// closed at once, and the tool window with it, before it heard of anything.
@(test)
review_close_opener_asks_its_tool :: proc(t: ^testing.T) {
	ui := app()
	defer gler.destroy(ui)
	ask(ui, "doc")
	log := settle(ui, proc(s: ^Step, w: ^gler.UI, ev: gler.Event, nth: int) {
		if gler.window_name(w) == "doc" do ask(w, "tools")
		if gler.window_name(w) == "tools" do gler.refuse_close(w)
	})
	testing.expect_value(t, log, "doc tools tools") // for itself, then as its opener goes
	testing.expect_value(t, names(ui), "main doc tools other")
}

// The main window's handler asks the others itself ("close all, then me").
@(test)
review_close_main_asks_the_others :: proc(t: ^testing.T) {
	ui := app()
	defer gler.destroy(ui)
	gler.ask_to_close(ui)
	log := settle(ui, proc(s: ^Step, w: ^gler.UI, ev: gler.Event, nth: int) {
		if w == gler.main_window(w) do for o in gler.windows(w)[1:] do gler.ask_to_close(o)
		if gler.window_name(w) == "other" do gler.refuse_close(w)
	})
	testing.expect(t, strings.contains(log, "other"), log)
	testing.expect(t, !ui.quit, "the app ends though a window refused, or was not asked")
}

// "Close all": every window is asked for itself, in one handler.
@(test)
review_close_all_and_one_refuses :: proc(t: ^testing.T) {
	ui := app()
	defer gler.destroy(ui)
	for w in gler.windows(ui) do gler.ask_to_close(w)
	settle(ui, proc(s: ^Step, w: ^gler.UI, ev: gler.Event, nth: int) {
		if gler.window_name(w) == "tools" do gler.refuse_close(w)
	})
	testing.expect_value(t, names(ui), "main doc tools")
	testing.expect(t, !ui.quit)
}

// A quit during which the app closes a document itself: its tool window had
// been asked and went before it could answer, and nothing ended the app.
@(test)
review_close_quit_goes_on_without_a_window_that_went :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	doc, _ := gler.open_window(ui, {name = "doc"})
	_, _ = gler.open_window(doc, {name = "tools", attached = true})
	gler.ask_to_quit(ui)
	settle(ui, proc(s: ^Step, w: ^gler.UI, ev: gler.Event, nth: int) {
		if doc, open := gler.find_window(w, "doc"); open do gler.close_window(doc)
	})
	testing.expect_value(t, names(ui), "main")
	testing.expect(t, ui.quit, "the quit was lost")
}

// Refused, then asked again in the same batch (a "Save and close" that came
// with it): the first event was taken for the second one's answer.
@(test)
review_close_refused_then_asked_again_in_a_batch :: proc(t: ^testing.T) {
	ui := app()
	defer gler.destroy(ui)
	ask(ui, "doc")
	settle(ui, proc(s: ^Step, w: ^gler.UI, ev: gler.Event, nth: int) {
		if gler.window_name(w) != "doc" do return
		gler.refuse_close(w)
		if nth == 1 do gler.ask_to_close(w)
	})
	testing.expect_value(t, names(ui), "main doc tools other")
}

// A document and the app are asked at once; the document's own closing
// finished first and took along the event the app's waited for.
@(test)
review_close_document_and_app_at_once :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	doc, _ := gler.open_window(ui, {name = "doc"})
	_, _ = gler.open_window(doc, {name = "tools", attached = true})
	gler.ask_to_close(doc)
	log := settle(ui, proc(s: ^Step, w: ^gler.UI, ev: gler.Event, nth: int) {
		if gler.window_name(w) == "doc" && nth == 1 do gler.ask_to_quit(w)
	})
	testing.expect(t, strings.contains(log, "tools"), log)
	testing.expect(t, ui.quit, "the quit was lost")
}

// A window opened while the others are asked is asked too.
@(test)
review_close_asks_a_window_opened_meanwhile :: proc(t: ^testing.T) {
	ui := app()
	defer gler.destroy(ui)
	ask(ui, "doc")
	log := settle(ui, proc(s: ^Step, w: ^gler.UI, ev: gler.Event, nth: int) {
		if gler.window_name(w) == "tools" do _, _ = gler.open_window(w, {name = "draft", attached = true})
		if gler.window_name(w) == "draft" do gler.refuse_close(w)
	})
	testing.expect_value(t, log, "doc tools draft")
	testing.expect_value(t, names(ui), "main doc tools other draft")
}

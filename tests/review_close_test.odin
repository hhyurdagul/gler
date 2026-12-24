#+build !js
package skald_tests

import "core:strings"
import "core:testing"
import sk "../skald"

// Closings that overlap (skald/platform.odin: close_request, close_settle).

@(private = "file")
Step :: struct {
	log:  [dynamic]string,
	each: proc(s: ^Step, w: ^sk.UI, ev: sk.Event, nth: int),
}

// Hands every Close_Request to `each` (`nth` that one, from 1) until nothing is left to do.
@(private = "file")
settle :: proc(ui: ^sk.UI, each: proc(s: ^Step, w: ^sk.UI, ev: sk.Event, nth: int)) -> string {
	s := Step{log = make([dynamic]string, context.temp_allocator), each = each}
	for sk.wait(ui) {
		for w in sk.windows(ui) do for ev in sk.poll(w) do if ev.kind == .Close_Request {
			append(&s.log, sk.window_name(w))
			s.each(&s, w, ev, len(s.log))
		}
	}
	return strings.join(s.log[:], " ", context.temp_allocator)
}

@(private = "file")
names :: proc(ui: ^sk.UI) -> string {
	list := make([dynamic]string, context.temp_allocator)
	for w in sk.windows(ui) do append(&list, sk.window_name(w))
	return strings.join(list[:], " ", context.temp_allocator)
}

@(private = "file")
ask :: proc(ui: ^sk.UI, name: string) {
	if w, open := sk.find_window(ui, name); open do sk.ask_to_close(w)
}

// main; doc, with tools attached to it; other.
@(private = "file")
app :: proc() -> ^sk.UI {
	ui := new_ui()
	doc, _ := sk.open_window(ui, {name = "doc"})
	_, _ = sk.open_window(doc, {name = "tools", attached = true})
	_, _ = sk.open_window(ui, {name = "other"})
	return ui
}

// The document's handler asks its tool window to close as well: the document
// closed at once, and the tool window with it, before it heard of anything.
@(test)
review_close_opener_asks_its_tool :: proc(t: ^testing.T) {
	ui := app()
	defer sk.destroy(ui)
	ask(ui, "doc")
	log := settle(ui, proc(s: ^Step, w: ^sk.UI, ev: sk.Event, nth: int) {
		if sk.window_name(w) == "doc" do ask(w, "tools")
		if sk.window_name(w) == "tools" do sk.refuse_close(w)
	})
	testing.expect_value(t, log, "doc tools tools") // for itself, then as its opener goes
	testing.expect_value(t, names(ui), "main doc tools other")
}

// The main window's handler asks the others itself ("close all, then me").
@(test)
review_close_main_asks_the_others :: proc(t: ^testing.T) {
	ui := app()
	defer sk.destroy(ui)
	sk.ask_to_close(ui)
	log := settle(ui, proc(s: ^Step, w: ^sk.UI, ev: sk.Event, nth: int) {
		if w == sk.main_window(w) do for o in sk.windows(w)[1:] do sk.ask_to_close(o)
		if sk.window_name(w) == "other" do sk.refuse_close(w)
	})
	testing.expect(t, strings.contains(log, "other"), log)
	testing.expect(t, !ui.quit, "the app ends though a window refused, or was not asked")
}

// "Close all": every window is asked for itself, in one handler.
@(test)
review_close_all_and_one_refuses :: proc(t: ^testing.T) {
	ui := app()
	defer sk.destroy(ui)
	for w in sk.windows(ui) do sk.ask_to_close(w)
	settle(ui, proc(s: ^Step, w: ^sk.UI, ev: sk.Event, nth: int) {
		if sk.window_name(w) == "tools" do sk.refuse_close(w)
	})
	testing.expect_value(t, names(ui), "main doc tools")
	testing.expect(t, !ui.quit)
}

// A quit during which the app closes a document itself: its tool window had
// been asked and went before it could answer, and nothing ended the app.
@(test)
review_close_quit_goes_on_without_a_window_that_went :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	doc, _ := sk.open_window(ui, {name = "doc"})
	_, _ = sk.open_window(doc, {name = "tools", attached = true})
	sk.ask_to_quit(ui)
	settle(ui, proc(s: ^Step, w: ^sk.UI, ev: sk.Event, nth: int) {
		if doc, open := sk.find_window(w, "doc"); open do sk.close_window(doc)
	})
	testing.expect_value(t, names(ui), "main")
	testing.expect(t, ui.quit, "the quit was lost")
}

// Refused, then asked again in the same batch (a "Save and close" that came
// with it): the first event was taken for the second one's answer.
@(test)
review_close_refused_then_asked_again_in_a_batch :: proc(t: ^testing.T) {
	ui := app()
	defer sk.destroy(ui)
	ask(ui, "doc")
	settle(ui, proc(s: ^Step, w: ^sk.UI, ev: sk.Event, nth: int) {
		if sk.window_name(w) != "doc" do return
		sk.refuse_close(w)
		if nth == 1 do sk.ask_to_close(w)
	})
	testing.expect_value(t, names(ui), "main doc tools other")
}

// A document and the app are asked at once; the document's own closing
// finished first and took along the event the app's waited for.
@(test)
review_close_document_and_app_at_once :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	doc, _ := sk.open_window(ui, {name = "doc"})
	_, _ = sk.open_window(doc, {name = "tools", attached = true})
	sk.ask_to_close(doc)
	log := settle(ui, proc(s: ^Step, w: ^sk.UI, ev: sk.Event, nth: int) {
		if sk.window_name(w) == "doc" && nth == 1 do sk.ask_to_quit(w)
	})
	testing.expect(t, strings.contains(log, "tools"), log)
	testing.expect(t, ui.quit, "the quit was lost")
}

// A window opened while the others are asked is asked too.
@(test)
review_close_asks_a_window_opened_meanwhile :: proc(t: ^testing.T) {
	ui := app()
	defer sk.destroy(ui)
	ask(ui, "doc")
	log := settle(ui, proc(s: ^Step, w: ^sk.UI, ev: sk.Event, nth: int) {
		if sk.window_name(w) == "tools" do _, _ = sk.open_window(w, {name = "draft", attached = true})
		if sk.window_name(w) == "draft" do sk.refuse_close(w)
	})
	testing.expect_value(t, log, "doc tools draft")
	testing.expect_value(t, names(ui), "main doc tools other draft")
}

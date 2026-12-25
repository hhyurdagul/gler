#+build !js
package gler_tests

import "base:runtime"
import "core:fmt"
import "core:math/rand"
import "core:testing"
import "../gler"

// Random closings of random windows, from handlers of the app and of widgets:
// what the closing rules promise is checked against a record kept beside the
// windows. Worth running under AddressSanitizer too (the UIs are on libc's heap):
//
//	odin test tests -sanitize:address -debug -define:ODIN_TEST_NAMES=gler_tests.random_closings -define:CLOSE_FUZZ_ROUNDS=2000

@(private = "file")
ROUNDS :: #config(CLOSE_FUZZ_ROUNDS, 60)
@(private = "file")
BURSTS :: 12 // times an app is left alone until nothing is going on
@(private = "file")
MOST :: 9 // windows

@(private = "file")
Msg :: enum {
	Tick,
	Widget,
}

// A window, as the test knows it; it outlives the window.
@(private = "file")
Rec :: struct {
	id:       int,
	ui:       ^gler.UI,
	opener:   ^Rec, // nil once that window is gone
	attached: bool,
	gone:     bool,
	forced:   bool, // close_window, destroy: not asked
	// Since nothing was going on:
	asked:    int,  // Close_Requests it got
	wanted:   int, // times it was asked to close for itself
	refused:  bool, // refuse_close kept it open, after the last request it got
	refusals: int,
	agreed:   bool, // it got a Close_Request and did not refuse
}

@(private = "file")
Fuzz :: struct {
	t:       ^testing.T,
	main:    ^gler.UI,
	recs:    [dynamic]^Rec,
	left:    int, // things to do before the app is quiet
	ended:   bool, // quit
	log:     [dynamic]string,
	failed:  bool,
}

@(private = "file")
fuzz: ^Fuzz // (widgets' handlers find it here: one such test runs at a time)

@(private = "file")
say :: proc(f: ^Fuzz, format: string, args: ..any) {
	append(&f.log, fmt.aprintf(format, ..args))
}

@(private = "file")
fail :: proc(f: ^Fuzz, format: string, args: ..any) {
	if f.failed do return
	f.failed = true
	testing.expectf(f.t, false, format, ..args)
	for l in f.log do fmt.eprintln("   ", l)
}

@(private = "file")
rec_of :: proc(ui: ^gler.UI) -> ^Rec {
	return (^Rec)(gler.window_data(ui))
}

// Whether `r` closes along with `g`.
@(private = "file")
along :: proc(r, g: ^Rec) -> bool {
	if g.id == 0 do return true
	for o := r; o != nil; o = o.opener {
		if o == g do return true
		if !o.attached do break
	}
	return false
}

@(private = "file")
open :: proc(f: ^Fuzz, from: ^gler.UI, attached: bool) {
	r := new(Rec)
	r.id, r.opener, r.attached = len(f.recs), rec_of(from), attached
	win, err := gler.open_window(from, {name = fmt.tprintf("n%d", r.id), attached = attached, data = r})
	if err != "" {
		free(r)
		say(f, "open from %d: %s", rec_of(from).id, err)
		return
	}
	r.ui = win
	append(&f.recs, r)
	furnish(win)
	say(f, "open %d from %d%s", r.id, rec_of(from).id, " attached" if attached else "")
}

@(private = "file")
Widget :: struct {ui: ^gler.UI}

// Two widgets: one keeps its events, the other hands them on.
@(private = "file")
furnish :: proc(ui: ^gler.UI) {
	st := Widget{ui}
	gler.mount(ui, gler.col(children = {
		gler.widget(gler.col(id = "keeps"), &st, proc(ui: ^gler.UI, node: gler.Node, s: ^Widget, ev: gler.Event) -> bool {
			if _, ok := gler.action(ev, Msg); ok do act(fuzz, ui)
			return true
		}),
		gler.widget(gler.col(id = "hands"), &st, proc(ui: ^gler.UI, node: gler.Node, s: ^Widget, ev: gler.Event) -> bool {return false}, on_remove = proc(s: ^Widget) {
			gler.post(s.ui, Msg.Tick) // (as its thread may, to the last)
		}),
	}))
}

@(private = "file")
refuse :: proc(f: ^Fuzz, r: ^Rec) {
	// (Once it agreed, its batch over, a refusal does nothing: refuse_close.)
	told := false
	for ev in r.ui.batch do if ev.kind == .Close_Request do told = true
	for ev in r.ui.events do if ev.kind == .Close_Request do told = true
	say(f, "refuse %d (told %v, for %d)", r.id, told, rec_of(r.ui.closing).id if r.ui.closing != nil else -1)
	if r.ui.closing != nil && told {
		r.refused = true
		r.refusals += 1
		r.agreed = false
	}
	gler.refuse_close(r.ui)
}

@(private = "file")
want :: proc(f: ^Fuzz, r: ^Rec) {
	if r.ui.closing == nil && !r.ui.quit && !f.main.quit do r.wanted += 1
}

// One random thing an app does.
@(private = "file")
act :: proc(f: ^Fuzz, ui: ^gler.UI) {
	if f.left <= 0 do return
	f.left -= 1
	list := gler.windows(ui)
	win := rand.choice(list)
	r := rec_of(win)
	me := rec_of(ui)
	switch rand.int_max(100) {
	case 0 ..< 28:
		want(f, r)
		say(f, "[%d] ask_to_close %d", me.id, r.id)
		gler.ask_to_close(win)
	case 28 ..< 36:
		want(f, f.recs[0])
		say(f, "[%d] ask_to_quit", me.id)
		gler.ask_to_quit(win)
	case 36 ..< 46:
		if r.id == 0 do break
		r.forced = true
		say(f, "[%d] close_window %d", me.id, r.id)
		if rand.int_max(2) == 0 do gler.close_window(win)
		else do gler.destroy(win)
	case 46 ..< 64:
		if len(list) < MOST do open(f, win, rand.int_max(3) > 0)
	case 64 ..< 72:
		refuse(f, r)
	case 72 ..< 84:
		gler.post(win, Msg.Tick)
	case 84 ..< 98:
		say(f, "[%d] widget events for %d", me.id, r.id)
		gler.post(win, Msg.Tick)
		gler.post(win, Msg.Widget, owner = gler.find(win, "keeps"))
		gler.post(win, Msg.Tick, owner = gler.find(win, "hands"))
		gler.post(win, Msg.Widget, owner = gler.find(win, "keeps"))
	case:
		if rand.int_max(6) != 0 do break
		say(f, "[%d] quit", me.id)
		gler.quit(win)
		f.ended = true
	}
}

@(private = "file")
handle :: proc(f: ^Fuzz, ui: ^gler.UI, events: []gler.Event) {
	r := rec_of(ui)
	before := r.refusals
	told := false
	for ev in events {
		if ev.kind == .Close_Request {
			told = true
			r.asked += 1
			say(f, "[%d] Close_Request %v", r.id, ev.source)
			if ev.source == .Quit && f.recs[0].wanted == 0 do fail(f, "window %d hears of a quit nobody asked for", r.id)
			if rand.int_max(4) == 0 do refuse(f, r)
			if rand.int_max(8) == 0 do refuse(f, r)
		}
		for _ in 0 ..< rand.int_max(3) do act(f, ui)
	}
	if told && r.refusals == before do r.agreed, r.refused = true, false
}

// What went since: only what agreed to it, or was closed without asking.
@(private = "file")
check_gone :: proc(f: ^Fuzz) {
	open :: proc(f: ^Fuzz, r: ^Rec) -> bool {
		if f.main.quit && !f.ended do return false // the app ends: all of them go
		for w in gler.windows(f.main) do if rec_of(w) == r do return true
		return false
	}
	forced :: proc(r: ^Rec) -> bool {
		for o := r; o != nil; o = o.opener {
			if o.forced do return true
			if !o.attached do break
		}
		return false
	}
	for r in f.recs {
		if r.gone || open(f, r) do continue
		r.gone = true
		if forced(r) || f.ended do continue
		if r.refused do fail(f, "window %d closed, which refused", r.id)
		else if !r.agreed do fail(f, "window %d closed without being asked", r.id)
	}
	for r in f.recs do if r.opener != nil && r.opener.gone && !r.gone do r.opener = nil
}

@(private = "file")
check_quiet :: proc(f: ^Fuzz) {
	for g in f.recs {
		if g.gone || g.wanted == 0 || f.main.quit do continue
		kept := false
		for r in f.recs do if r.refusals > 0 && (along(r, g) || g.id == 0) do kept = true
		if !kept do fail(f, "window %d was asked to close, nobody refused, and it is open", g.id)
	}
	for w in gler.windows(f.main) do if w.closing != nil && !f.main.quit do fail(f, "window %d is still closing", rec_of(w).id)
	if len(f.main.posts.queue) > 0 && !f.main.quit do fail(f, "a post to a window that went is still there")
	closings := 0
	for g in f.recs do closings += g.wanted
	for r in f.recs {
		if r.asked > closings do fail(f, "window %d was asked %d times in %d closings", r.id, r.asked, closings)
		r.asked, r.wanted, r.refused, r.refusals, r.agreed = 0, 0, false, 0, false
	}
}

@(private = "file")
round :: proc(t: ^testing.T, seed: u64) -> (ok: bool) {
	context.allocator = runtime.heap_allocator()
	rand.reset(seed)
	f := Fuzz{t = t}
	fuzz = &f
	defer fuzz = nil
	main := new(Rec)
	append(&f.recs, main)
	f.main = gler.create({size = {200, 100}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, data = main})
	main.ui = f.main
	furnish(f.main)
	for _ in 0 ..< 3 do open(&f, rand.choice(gler.windows(f.main)), rand.int_max(3) > 0)
	bursts: for b in 0 ..< BURSTS {
		f.left = 10
		say(&f, "-- burst %d", b)
		for w in gler.windows(f.main) do if rand.int_max(2) == 0 do gler.post(w, Msg.Tick)
		for turns := 0; gler.wait(f.main); turns += 1 {
			check_gone(&f)
			if turns > 300 do fail(&f, "the windows never come to rest")
			if f.failed do break bursts
			say(&f, "batch")
			for w in gler.windows(f.main) do handle(&f, w, gler.poll(w))
			if rand.int_max(400) == 0 do break bursts // the app ends in the middle of it
			free_all(context.temp_allocator)
		}
		check_gone(&f)
		check_quiet(&f)
		if f.failed || f.main.quit do break
	}
	if f.failed do fmt.eprintfln("(round %d)", seed)
	gler.destroy(f.main)
	for r in f.recs do free(r)
	for l in f.log do delete(l)
	delete(f.recs)
	delete(f.log)
	return !f.failed
}

@(test)
random_closings :: proc(t: ^testing.T) {
	failures := 0
	for k in 0 ..< ROUNDS do if !round(t, u64(k) + #config(CLOSE_FUZZ_SEED, 1)) {
		failures += 1
		if failures >= 3 do break
	}
}

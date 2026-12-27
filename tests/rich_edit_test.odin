package gler_tests

import "core:strings"
import raster "../gler/raster"
import "core:testing"
import "../gler"

// Editable paragraphs (rich text): a para whose spans the user edits.

@(private = "file")
Rich_Msg :: enum {Open, Other}

// An editable paragraph's spans written out: plain text as it is, a span
// with classes as {classes|text}, a link as <classes|text>.
@(private = "file")
spans_of :: proc(ui: ^gler.UI, p: gler.Node) -> string {
	b := strings.builder_make(context.temp_allocator)
	for s in gler.rich_spans(ui, p) {
		switch {
		case s.link.type != nil: strings.write_string(&b, "<")
		case s.class != "":      strings.write_string(&b, "{")
		}
		if s.class != "" {
			strings.write_string(&b, s.class)
			strings.write_string(&b, "|")
		}
		strings.write_string(&b, s.text)
		switch {
		case s.link.type != nil: strings.write_string(&b, ">")
		case s.class != "":      strings.write_string(&b, "}")
		}
	}
	return strings.to_string(b)
}

@(private = "file")
rich_ui :: proc(children: []gler.Desc) -> (^gler.UI, gler.Node) {
	ui := new_ui(`#root { align-items: start } #ed { width: 300px; font-size: 16px } .b { font-weight: 700 } .i { font-style: italic }`)
	p: gler.Node
	gler.mount(ui, gler.col(id = "root", children = {gler.para(id = "ed", editable = true, children = children, ref = &p)}))
	gler.update(ui)
	gler.focus(ui, p)
	clear(&ui.events)
	return ui, p
}

@(private = "file")
caret_at :: proc(ui: ^gler.UI, p: gler.Node, at: int) {
	gler.set_selection(ui, p, at, at)
}

// Typed text takes the style of the character before the caret (a span's
// inside, at its end the one it ends), at the start the first one's; a
// link is not extended at either edge: typing there goes into the plain
// span beside it, or a new span with the link's classes. Each edit is a
// Change event.
@(test)
rich_typing_takes_the_style_at_the_caret :: proc(t: ^testing.T) {
	ui, p := rich_ui({gler.span("Hello "), gler.span("bold", class = "b"), gler.span(" world")})
	defer gler.destroy(ui)
	caret_at(ui, p, 10) // after "bold"
	gler.text_input(ui, "er")
	testing.expect_value(t, spans_of(ui, p), "Hello {b|bolder} world")
	caret_at(ui, p, 6) // after "Hello ", before "bolder"
	gler.text_input(ui, "x")
	testing.expect_value(t, spans_of(ui, p), "Hello x{b|bolder} world")
	caret_at(ui, p, 0)
	gler.text_input(ui, ">")
	testing.expect_value(t, spans_of(ui, p), ">Hello x{b|bolder} world")
	changes := 0
	for ev in gler.poll(ui) do if ev.kind == .Change do changes += 1
	testing.expect_value(t, changes, 3)
	anchor, caret := gler.selection(ui, p)
	testing.expect_value(t, [2]int{caret, anchor}, [2]int{1, 1})

	ui2, q := rich_ui({gler.span("see "), gler.link("docs", Rich_Msg.Open, class = "u"), gler.span(" now"), gler.link("end", Rich_Msg.Other)})
	defer gler.destroy(ui2)
	caret_at(ui2, q, 8) // after "docs"
	gler.text_input(ui2, "!")
	testing.expect_value(t, spans_of(ui2, q), "see <u|docs>! now<end>")
	caret_at(ui2, q, len("see docs! nowend"))
	gler.text_input(ui2, ".")
	testing.expect_value(t, spans_of(ui2, q), "see <u|docs>! now<end>.")
	caret_at(ui2, q, 4) // before "docs": the plain span before it
	gler.text_input(ui2, "the ")
	testing.expect_value(t, spans_of(ui2, q), "see the <u|docs>! now<end>.")
}

// Deleting across spans cuts each, drops the spans left empty and merges
// neighbours of one style; typing over a selection takes its first
// character's style. The first part of a cut span keeps its node.
@(test)
rich_deleting_across_spans_merges :: proc(t: ^testing.T) {
	ui, p := rich_ui({gler.span("Hello "), gler.span("bold", class = "b"), gler.span(" world")})
	defer gler.destroy(ui)
	first, _ := gler.first_child(ui, p)
	gler.set_selection(ui, p, 3, 12) // "lo bold w"
	gler.text_input(ui, "Z")
	testing.expect_value(t, spans_of(ui, p), "HelZorld")
	testing.expect_value(t, gler.child_count(ui, p), 1)
	still, _ := gler.first_child(ui, p)
	testing.expect_value(t, still, first)

	ui2, q := rich_ui({gler.span("x"), gler.span("y", class = "b"), gler.span("z")})
	defer gler.destroy(ui2)
	caret_at(ui2, q, 2)
	gler.key_down(ui2, .Backspace)
	testing.expect_value(t, spans_of(ui2, q), "xz")
	gler.set_selection(ui2, q, 0, 2)
	gler.key_down(ui2, .Delete)
	testing.expect_value(t, spans_of(ui2, q), "")
	testing.expect_value(t, gler.child_count(ui2, q), 0)
	// An empty paragraph takes typing as a plain span.
	gler.text_input(ui2, "again")
	testing.expect_value(t, spans_of(ui2, q), "again")
}

// rich_set_class styles a range, splitting spans at its ends (the part
// before keeps the span's node) and merging what becomes one style again;
// rich_has_class tells whether all of a range has a class. At a collapsed
// caret it sets what typing takes next, until the caret moves.
@(test)
rich_styling_a_range :: proc(t: ^testing.T) {
	ui, p := rich_ui({gler.span("Hello world")})
	defer gler.destroy(ui)
	first, _ := gler.first_child(ui, p)
	gler.rich_set_class(ui, p, 6, 11, "b", true)
	testing.expect_value(t, spans_of(ui, p), "Hello {b|world}")
	still, _ := gler.first_child(ui, p)
	testing.expect_value(t, still, first)
	testing.expect(t, gler.rich_has_class(ui, p, 6, 11, "b"), "world is bold")
	testing.expect(t, !gler.rich_has_class(ui, p, 4, 11, "b"), "o world is not all bold")
	gler.rich_set_class(ui, p, 3, 8, "i", true)
	testing.expect_value(t, spans_of(ui, p), "Hel{i|lo }{b i|wo}{b|rld}")
	gler.rich_set_class(ui, p, 0, 11, "i", false)
	gler.rich_set_class(ui, p, 0, 11, "b", false)
	testing.expect_value(t, spans_of(ui, p), "Hello world")
	testing.expect_value(t, gler.child_count(ui, p), 1)
	// Formatting is the app's: no Change event.
	for ev in gler.poll(ui) do testing.expect(t, ev.kind != .Change, "formatting raised a Change event")

	// A collapsed caret: what typing takes next.
	caret_at(ui, p, 5)
	gler.rich_set_class(ui, p, 5, 5, "b", true)
	testing.expect(t, gler.rich_has_class(ui, p, 5, 5, "b"), "typing at 5 is bold")
	gler.text_input(ui, "!")
	testing.expect_value(t, spans_of(ui, p), "Hello{b|!} world")
	gler.text_input(ui, "?") // goes on in the style before it
	testing.expect_value(t, spans_of(ui, p), "Hello{b|!?} world")
	caret_at(ui, p, 0)
	gler.rich_set_class(ui, p, 0, 0, "i", true)
	caret_at(ui, p, 3)
	caret_at(ui, p, 0) // the caret moved: the pending style went
	gler.text_input(ui, "_")
	testing.expect_value(t, spans_of(ui, p), "_Hello{b|!?} world")
}

// Links on a range: made and cleared, keeping classes. A click on a link in
// an editable paragraph places the caret and reports its action, for the app to
// follow it or not; one that selects does not. It is no tab stop.
@(test)
rich_links_on_a_range :: proc(t: ^testing.T) {
	ui, p := rich_ui({gler.span("read the docs", class = "i")})
	defer gler.destroy(ui)
	gler.rich_set_link(ui, p, 9, 13, Rich_Msg.Open, data = 7)
	testing.expect_value(t, spans_of(ui, p), "{i|read the }<i|docs>")
	spans := gler.rich_spans(ui, p)
	testing.expect(t, len(spans) == 2 && spans[1].link.type == Rich_Msg && spans[1].link.value == i64(Rich_Msg.Open) && spans[1].link.data == 7, "the link's action")
	link, _ := gler.last_child(ui, p)
	gler.update(ui)
	r := gler.rect(ui, link)
	clear(&ui.events)
	gler.pointer_down(ui, {r.x + r.w - 1, r.y + r.h / 2})
	gler.pointer_up(ui, {r.x + r.w - 1, r.y + r.h / 2})
	acted :: proc(ui: ^gler.UI) -> (n: int) {
		for ev in gler.poll(ui) do if ev.kind == .Action && ev.action.type == Rich_Msg && ev.action.data == 7 do n += 1
		clear(&ui.events)
		return
	}
	testing.expect_value(t, acted(ui), 1)
	f, _ := gler.focused(ui)
	testing.expect_value(t, f, p)
	_, caret := gler.selection(ui, p)
	testing.expect_value(t, caret, 13)
	gler.step_clock(ui, 1000)
	gler.pointer_down(ui, {r.x + r.w - 1, r.y + r.h / 2})
	gler.pointer_move(ui, {r.x + 1, r.y + r.h / 2})
	gler.pointer_up(ui, {r.x + 1, r.y + r.h / 2})
	testing.expect_value(t, acted(ui), 0) // it selected
	gler.rich_clear_link(ui, p, 0, 13)
	testing.expect_value(t, spans_of(ui, p), "{i|read the docs}")
}

// Undo and redo take back and redo typing, deleting and formatting, spans
// and all; consecutive typing is one step.
@(test)
rich_undo_and_redo :: proc(t: ^testing.T) {
	ui, p := rich_ui({gler.span("one "), gler.span("two", class = "b")})
	defer gler.destroy(ui)
	caret_at(ui, p, 7)
	gler.text_input(ui, "!")
	gler.text_input(ui, "!")
	gler.rich_set_class(ui, p, 0, 3, "i", true)
	caret_at(ui, p, 2)
	gler.key_down(ui, .Delete)
	testing.expect_value(t, spans_of(ui, p), "{i|on} {b|two!!}")
	z :: proc(ui: ^gler.UI, redo := false) {gler.key_down(ui, .Z, {gler.PRIMARY_MOD, .Shift} if redo else {gler.PRIMARY_MOD})}
	z(ui)
	testing.expect_value(t, spans_of(ui, p), "{i|one} {b|two!!}")
	z(ui)
	testing.expect_value(t, spans_of(ui, p), "one {b|two!!}")
	z(ui)
	testing.expect_value(t, spans_of(ui, p), "one {b|two}")
	_, caret := gler.selection(ui, p)
	testing.expect_value(t, caret, 7)
	z(ui, true)
	z(ui, true)
	testing.expect_value(t, spans_of(ui, p), "{i|one} {b|two!!}")
	z(ui, true)
	testing.expect_value(t, spans_of(ui, p), "{i|on} {b|two!!}")
}

// Copy puts the plain text on the clipboard; a paste in the app brings its
// styles along while the clipboard still holds that text, other text
// pastes in the style at the caret. Copying from a static paragraph's
// selection keeps the styles too.
@(test)
rich_copy_and_paste :: proc(t: ^testing.T) {
	ui, p := rich_ui({gler.span("a "), gler.span("bold", class = "b"), gler.span(" c")})
	defer gler.destroy(ui)
	gler.set_selection(ui, p, 1, 6)
	gler.key_down(ui, .C, {gler.PRIMARY_MOD})
	testing.expect_value(t, ui.clipboard, " bold")
	caret_at(ui, p, 8)
	gler.key_down(ui, .V, {gler.PRIMARY_MOD})
	testing.expect_value(t, spans_of(ui, p), "a {b|bold} c {b|bold}")
	// Cut, then other text.
	gler.set_selection(ui, p, 0, 2)
	gler.key_down(ui, .X, {gler.PRIMARY_MOD})
	testing.expect_value(t, spans_of(ui, p), "{b|bold} c {b|bold}")
	// Text copied from an input: no styles.
	in_ := gler.add(ui, gler.find(ui, "root"), gler.input("plain"))
	gler.update(ui)
	gler.focus(ui, in_)
	gler.key_down(ui, .A, {gler.PRIMARY_MOD})
	gler.key_down(ui, .C, {gler.PRIMARY_MOD})
	gler.focus(ui, p)
	caret_at(ui, p, 2) // inside "bold": typing there is bold
	gler.key_down(ui, .V, {gler.PRIMARY_MOD})
	testing.expect_value(t, spans_of(ui, p), "{b|boplainld} c {b|bold}")
}

// Enter is the app's Submit and Shift+Enter a line break; Backspace at the
// start, Delete at the end and Up and Down past the first and last line
// reach the app as Key events, to join, split or leave paragraphs.
@(test)
rich_keys_at_the_edges_are_the_apps :: proc(t: ^testing.T) {
	ui, p := rich_ui({gler.span("ab")})
	defer gler.destroy(ui)
	caret_at(ui, p, 1)
	gler.key_down(ui, .Enter, {.Shift})
	testing.expect_value(t, spans_of(ui, p), "a\nb")
	clear(&ui.events)
	gler.key_down(ui, .Enter)
	evs := gler.poll(ui)
	testing.expect(t, len(evs) == 1 && evs[0].kind == .Submit && evs[0].node == p, "Enter submits")
	clear(&ui.events)
	gler.key_down(ui, .Up) // to the first line
	_, caret := gler.selection(ui, p)
	testing.expect_value(t, caret, 0)
	testing.expect_value(t, len(gler.poll(ui)), 0)
	for key in ([]gler.Key{.Up, .Backspace}) {
		clear(&ui.events)
		gler.key_down(ui, key)
		evs = gler.poll(ui)
		testing.expectf(t, len(evs) == 1 && evs[0].kind == .Key && evs[0].key == key, "%v at the start is the app's", key)
	}
	caret_at(ui, p, 4)
	for key in ([]gler.Key{.Down, .Delete}) {
		clear(&ui.events)
		gler.key_down(ui, key)
		evs = gler.poll(ui)
		testing.expectf(t, len(evs) == 1 && evs[0].kind == .Key && evs[0].key == key, "%v at the end is the app's", key)
	}
	testing.expect_value(t, spans_of(ui, p), "a\nb")
}

// The caret moves across span boundaries and shows on the line: arrow
// keys pass from span to span one grapheme at a time, the caret's x grows
// through a bold span, and Home and End go to the line's ends.
@(test)
rich_caret_moves_across_spans :: proc(t: ^testing.T) {
	ui, p := rich_ui({gler.span("ab"), gler.span("cd", class = "b"), gler.span("ef")})
	defer gler.destroy(ui)
	caret_at(ui, p, 0)
	xs: [7]i32
	for k in 0 ..< 7 {
		_, caret := gler.selection(ui, p)
		testing.expect_value(t, caret, k)
		gler.update(ui)
		area, _ := gler.ime_area(ui)
		xs[k] = area[0] + area[4]
		gler.key_down(ui, .Right)
	}
	for k in 1 ..< 7 do testing.expectf(t, xs[k] > xs[k - 1], "caret x grows: %v", xs)
	gler.key_down(ui, .Home, {.Shift})
	anchor, caret := gler.selection(ui, p)
	testing.expect_value(t, [2]int{caret, anchor}, [2]int{0, 6})
	gler.key_down(ui, .End)
	anchor, caret = gler.selection(ui, p)
	testing.expect_value(t, [2]int{caret, anchor}, [2]int{6, 6})
}

// An IME composition shows inside the span the caret is in (the paragraph
// grows by it) and commits there; the app's set_text makes the content
// plain text in one span.
@(test)
rich_ime_and_set_text :: proc(t: ^testing.T) {
	ui := new_ui(`#root { align-items: start } .b { font-weight: 700 }`)
	defer gler.destroy(ui)
	p: gler.Node
	gler.mount(ui, gler.col(id = "root", children = {gler.row(children = {gler.para(id = "ed", editable = true, children = {gler.span("ab"), gler.span("cd", class = "b")}, ref = &p)})}))
	gler.update(ui)
	gler.focus(ui, p)
	caret_at(ui, p, 3) // inside "cd"
	w0 := gler.rect(ui, p).w
	gler.set_preedit(ui, "xyz")
	gler.update(ui)
	testing.expectf(t, gler.rect(ui, p).w > w0, "the composition shows: %v -> %v", w0, gler.rect(ui, p).w)
	testing.expect_value(t, spans_of(ui, p), "ab{b|cd}") // not in the value yet
	gler.commit_composition(ui, "xyz")
	testing.expect_value(t, spans_of(ui, p), "ab{b|cxyzd}")
	gler.set_text(ui, p, "plain")
	testing.expect_value(t, spans_of(ui, p), "plain")
	_, caret := gler.selection(ui, p)
	testing.expect_value(t, caret, 5)
}

// Making a paragraph editable moves its own text into a first span; text
// dropped on it goes in at the drop point; CSS matches it as :read-write.
@(test)
rich_editable_paragraph_basics :: proc(t: ^testing.T) {
	ui := new_ui(`#root { align-items: start } #ed { width: 300px } #ed:read-write { color: #ff0000 }`)
	defer gler.destroy(ui)
	p := gler.mount(ui, gler.col(id = "root", children = {gler.text("Own text", id = "ed")}))
	p = gler.find(ui, "ed")
	gler.update(ui)
	testing.expect(t, gler.computed_style(ui, p).color != {255, 0, 0, 255}, "a static paragraph is :read-only")
	gler.set_editable(ui, p, true)
	gler.update(ui)
	testing.expect_value(t, spans_of(ui, p), "Own text")
	testing.expect_value(t, gler.get_text(ui, p), "Own text")
	testing.expect_value(t, gler.rich_text(ui, p), "Own text")
	testing.expect_value(t, gler.computed_style(ui, p).color, gler.Color{255, 0, 0, 255})
	r := gler.rect(ui, p)
	gler.pointer_drop(ui, {r.x + r.w - 2, r.y + r.h / 2}, nil, "!")
	testing.expect_value(t, spans_of(ui, p), "Own text!")
	f, _ := gler.focused(ui)
	testing.expect_value(t, f, p)
	gler.set_editable(ui, p, false)
	_, still := gler.focused(ui)
	testing.expect(t, !still, "a static paragraph keeps no focus")
}

// The focused editable paragraph paints its caret (in caret-color) where
// the IME is told it is, and its selection highlight (in ::selection's
// background) over the spans it covers.
@(test)
rich_paints_its_caret_and_selection :: proc(t: ^testing.T) {
	ui := new_ui(`#root { align-items: start; background: #ffffff } #ed { width: 300px; font-size: 16px; color: #000000; caret-color: #ff0000 } #ed::selection { background-color: #00ff00 } .b { font-weight: 700 }`)
	defer gler.destroy(ui)
	p: gler.Node
	gler.mount(ui, gler.col(id = "root", children = {gler.para(id = "ed", editable = true, children = {gler.span("ab "), gler.span("cd", class = "b")}, ref = &p)}))
	gler.update(ui)
	gler.focus(ui, p)
	caret_at(ui, p, 4) // inside "cd"
	gler.update(ui)
	area, _ := gler.ime_area(ui)
	x := int(area[0] + area[4])
	r := gler.rect(ui, p)
	count :: proc(c: ^raster.Canvas, x0, x1, y0, y1: int, want: [3]u8) -> int {
		n := 0
		for y in y0 ..< y1 do for x in x0 ..< x1 {
			px := raster.pixel(c, x, y)
			if px.r == want[0] && px.g == want[1] && px.b == want[2] do n += 1
		}
		return n
	}
	c := gler.render(ui)
	testing.expectf(t, count(&c, x - 1, x + 2, int(r.y), int(r.y + r.h), {255, 0, 0}) >= int(r.h) / 2, "a red caret at x %d", x)
	testing.expect_value(t, count(&c, int(r.x), int(r.x + r.w), int(r.y), int(r.y + r.h), {0, 255, 0}), 0)
	raster.destroy_canvas(&c)
	gler.set_selection(ui, p, 1, 5) // "b cd": across the spans
	gler.update(ui)
	c = gler.render(ui)
	defer raster.destroy_canvas(&c)
	testing.expect(t, count(&c, int(r.x), int(r.x + r.w), int(r.y), int(r.y + r.h), {0, 255, 0}) > 50, "the selection highlight shows")
	testing.expect_value(t, count(&c, int(r.x), int(r.x + r.w), int(r.y), int(r.y + r.h), {255, 0, 0}), 0) // no caret over a selection
	gler.blur(ui)
	gler.update(ui)
	c2 := gler.render(ui)
	defer raster.destroy_canvas(&c2)
	testing.expect_value(t, count(&c2, int(r.x), int(r.x + r.w), int(r.y), int(r.y + r.h), {0, 255, 0}), 0) // not focused: none
}

// Typing in an editable paragraph inside a scrolling box keeps the caret
// in view, as a browser scrolls a contenteditable's caret into view.
@(test)
rich_caret_scrolls_into_view :: proc(t: ^testing.T) {
	ui := new_ui(`#root { align-items: start } #box { width: 200px; height: 60px; overflow: auto } #ed { font-size: 16px; line-height: 20px }`)
	defer gler.destroy(ui)
	p: gler.Node
	gler.mount(ui, gler.col(id = "root", children = {gler.col(id = "box", children = {gler.para(id = "ed", editable = true, children = {gler.span("one\ntwo\nthree\nfour\nfive")}, ref = &p)})}))
	gler.update(ui)
	gler.focus(ui, p)
	box := gler.find(ui, "box")
	testing.expect_value(t, gler.scroll_offset(ui, box), [2]f32{0, 0})
	gler.key_down(ui, .End, {gler.PRIMARY_MOD})
	gler.text_input(ui, "!")
	gler.update(ui)
	testing.expectf(t, gler.scroll_offset(ui, box).y >= 40, "scrolled to the last line: %v", gler.scroll_offset(ui, box))
	gler.key_down(ui, .Home, {gler.PRIMARY_MOD})
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, box), [2]f32{0, 0})
}

// A toolbar button taking focus keeps the paragraph's undo history: its
// styling is an undo step there, and a style set at a collapsed caret
// waits for focus to come back.
@(test)
rich_toolbar_keeps_history_and_style :: proc(t: ^testing.T) {
	ui := new_ui(`#root { align-items: start } #ed { width: 300px }`)
	defer gler.destroy(ui)
	p, b: gler.Node
	gler.mount(ui, gler.col(id = "root", children = {
		gler.button("B", Rich_Msg.Other, ref = &b),
		gler.para(id = "ed", editable = true, children = {gler.span("one two")}, ref = &p),
	}))
	gler.update(ui)
	gler.focus(ui, p)
	gler.set_selection(ui, p, 0, 3)
	gler.focus(ui, b)
	gler.rich_set_class(ui, p, 0, 3, "b", true)
	gler.focus(ui, p)
	testing.expect_value(t, spans_of(ui, p), "{b|one} two")
	gler.key_down(ui, .Z, {gler.PRIMARY_MOD})
	testing.expect_value(t, spans_of(ui, p), "one two")
	caret_at(ui, p, 7)
	gler.focus(ui, b)
	gler.rich_set_class(ui, p, 7, 7, "i", true)
	gler.focus(ui, p)
	gler.text_input(ui, "!")
	testing.expect_value(t, spans_of(ui, p), "one two{i|!}")
}

// A composition at a caret with a pending style shows in that style (a
// bold composition is wider than a regular one) and commits in it; one
// that is cancelled leaves the spans as they were.
@(test)
rich_ime_takes_a_pending_style :: proc(t: ^testing.T) {
	ui := new_ui(`#root { align-items: start } .b { font-weight: 700; letter-spacing: 6px }`)
	defer gler.destroy(ui)
	p: gler.Node
	gler.mount(ui, gler.col(id = "root", children = {gler.row(children = {gler.para(id = "ed", editable = true, children = {gler.span("ab")}, ref = &p)})}))
	gler.update(ui)
	gler.focus(ui, p)
	caret_at(ui, p, 1)
	w0 := gler.rect(ui, p).w
	gler.set_preedit(ui, "xyz")
	gler.update(ui)
	plain := gler.rect(ui, p).w - w0
	gler.set_preedit(ui, "")
	gler.update(ui)
	testing.expect_value(t, spans_of(ui, p), "ab")
	gler.rich_set_class(ui, p, 1, 1, "b", true)
	gler.set_preedit(ui, "xyz")
	gler.update(ui)
	bold := gler.rect(ui, p).w - w0
	testing.expectf(t, bold > plain + 12, "the composition in the pending bold style: %v, plain %v", bold, plain)
	testing.expect_value(t, gler.child_count(ui, p), 3) // "a", the empty span it shows in, "b"
	gler.set_preedit(ui, "")
	gler.update(ui)
	testing.expect_value(t, spans_of(ui, p), "ab")
	testing.expect_value(t, gler.child_count(ui, p), 1)
	gler.set_preedit(ui, "xyz")
	gler.commit_composition(ui, "xyz")
	testing.expect_value(t, spans_of(ui, p), "a{b|xyz}b")
	gler.key_down(ui, .Z, {gler.PRIMARY_MOD})
	testing.expect_value(t, spans_of(ui, p), "ab")
	testing.expect_value(t, gler.child_count(ui, p), 1)
}

// In vertical writing the caret is kept in view along the block axis too:
// a vertical-rl box's lines run right to left, so typing on the last line
// scrolls the box to its left end, and going back to the start scrolls it
// back. The IME is told the caret's own line.
@(test)
rich_caret_scrolls_into_view_in_vertical_text :: proc(t: ^testing.T) {
	ui := new_ui(`#root { align-items: start } #box { writing-mode: vertical-rl; height: 200px; width: 60px; overflow: auto } #ed { font-size: 16px; line-height: 20px }`)
	defer gler.destroy(ui)
	p: gler.Node
	gler.mount(ui, gler.col(id = "root", children = {gler.col(id = "box", children = {gler.para(id = "ed", editable = true, children = {gler.span("one\ntwo\nthree\nfour\nfive\nsix")}, ref = &p)})}))
	gler.update(ui)
	gler.focus(ui, p)
	box := gler.find(ui, "box")
	testing.expect_value(t, gler.scroll_offset(ui, box), [2]f32{0, 0})
	area0, _ := gler.ime_area(ui)
	gler.key_down(ui, .End, {gler.PRIMARY_MOD})
	gler.text_input(ui, "!")
	gler.update(ui)
	testing.expectf(t, abs(gler.scroll_offset(ui, box).x) >= 60, "scrolled to the last line: %v", gler.scroll_offset(ui, box))
	// The caret's line shows inside the box.
	area, _ := gler.ime_area(ui)
	b := gler.rect(ui, box)
	testing.expectf(t, f32(area[0]) >= b.x && f32(area[0] + area[2]) <= b.x + b.w, "the caret's line %v inside the box %v", area, b)
	testing.expect(t, area[0] != area0[0], "the IME has the caret's line")
	gler.key_down(ui, .Home, {gler.PRIMARY_MOD})
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, box), [2]f32{0, 0})
}

// A paragraph that is a part of a document leaves the app what goes over its edge:
// undo, Tab, select all once all is, pasting several lines.
@(test)
rich_document_part :: proc(t: ^testing.T) {
	ui, p := rich_ui({gler.span("one")})
	defer gler.destroy(ui)
	gler.set_document_part(ui, p, gler.root(ui))
	caret_at(ui, p, 3)
	gler.text_input(ui, "!")
	keys :: proc(ui: ^gler.UI, p: gler.Node, key: gler.Key, mods: gler.Mods) -> (n: int) {
		clear(&ui.events)
		gler.key_down(ui, key, mods)
		for ev in gler.poll(ui) do if ev.kind == .Key && ev.key == key && ev.mods == mods && ev.node == p do n += 1
		return
	}
	P :: gler.PRIMARY_MOD
	testing.expect_value(t, keys(ui, p, .Z, {P}), 1)
	testing.expect_value(t, keys(ui, p, .Z, {P, .Shift}), 1)
	testing.expect_value(t, keys(ui, p, .Tab, {}), 1)
	testing.expect_value(t, keys(ui, p, .Tab, {.Shift}), 1)
	testing.expect_value(t, spans_of(ui, p), "one!")
	f, _ := gler.focused(ui)
	testing.expect_value(t, f, p)
	testing.expect_value(t, keys(ui, p, .A, {P}), 0) // all of it first
	testing.expect_value(t, keys(ui, p, .A, {P}), 1)
	gler.set_clipboard(ui, "two")
	testing.expect_value(t, keys(ui, p, .V, {P}), 0)
	testing.expect_value(t, spans_of(ui, p), "two")
	gler.set_clipboard(ui, "a\nb")
	testing.expect_value(t, keys(ui, p, .V, {P}), 1)
	testing.expect_value(t, spans_of(ui, p), "two")
	testing.expect_value(t, keys(ui, p, .Right, {}), 1)
	testing.expect_value(t, keys(ui, p, .Left, {}), 0)
	gler.set_document_part(ui, p, {})
	testing.expect_value(t, keys(ui, p, .Tab, {}), 0)

	// A textarea's ends too.
	area := gler.mount(ui, gler.textarea("one\ntwo"))
	gler.set_document_part(ui, area, gler.root(ui))
	gler.focus(ui, area)
	gler.update(ui)
	gler.set_selection(ui, area, 0, 0)
	for key in ([]gler.Key{.Up, .Left, .Backspace}) do testing.expect_value(t, keys(ui, area, key, {}), 1)
	testing.expect_value(t, keys(ui, area, .Down, {}), 0)
	for key in ([]gler.Key{.Down}) do testing.expect_value(t, keys(ui, area, key, {}), 1)
	gler.set_selection(ui, area, 7, 7)
	for key in ([]gler.Key{.Right, .Delete}) do testing.expect_value(t, keys(ui, area, key, {}), 1)
	testing.expect_value(t, gler.get_text(ui, area), "one\ntwo")
}

// Up and Down go by where the caret is once something was typed, in a part of a document too.
@(test)
rich_document_part_goes_on_from_the_caret :: proc(t: ^testing.T) {
	ui := new_ui("text { width: 300px; line-height: 20px; }")
	defer gler.destroy(ui)
	p: gler.Node
	gler.mount(ui, gler.col(children = {gler.para(editable = true, ref = &p, children = {gler.span("0000000000\n\n0000000000")})}))
	gler.set_document_part(ui, p, gler.root(ui))
	gler.focus(ui, p)
	gler.set_selection(ui, p, 0, 0)
	gler.key_down(ui, .Down)
	gler.text_input(ui, "00000")
	gler.key_down(ui, .Up)
	_, caret := gler.selection(ui, p)
	testing.expect_value(t, caret, 5)
	clear(&ui.events)
}

@(test)
rich_link_of_a_disabled_paragraph :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	p, l: gler.Node
	gler.mount(ui, gler.col(children = {gler.para(editable = true, ref = &p, children = {gler.link("a link", Msg.Inc, ref = &l)})}))
	gler.update(ui)
	for off in ([]bool{false, true}) {
		gler.set_disabled(ui, p, off)
		gler.update(ui)
		r := gler.rect(ui, l)
		gler.pointer_down(ui, {r.x + 5, r.y + 5})
		gler.pointer_up(ui, {r.x + 5, r.y + 5})
		n := 0
		for ev in gler.poll(ui) do if ev.kind == .Action do n += 1
		testing.expect_value(t, n, 0 if off else 1)
		clear(&ui.events)
	}
}

// Enter is the app's: the line it puts there comes into view as one typed does.
@(test)
rich_enter_answered_by_the_app_shows_the_caret :: proc(t: ^testing.T) {
	ui := new_ui(`#root { align-items: start } #box { height: 60px; width: 200px; overflow: auto } #ed { font-size: 16px; line-height: 20px }`)
	defer gler.destroy(ui)
	p: gler.Node
	gler.mount(ui, gler.col(id = "root", children = {gler.col(id = "box", children = {gler.para(id = "ed", editable = true, children = {gler.span("1\n2\n3\n4\n5")}, ref = &p)})}))
	gler.update(ui)
	gler.focus(ui, p)
	gler.key_down(ui, .End, {gler.PRIMARY_MOD})
	gler.update(ui)
	box := gler.find(ui, "box")
	testing.expect_value(t, gler.scroll_offset(ui, box).y, 40)
	gler.key_down(ui, .Enter)
	at := len(gler.rich_text(ui, p))
	gler.rich_replace(ui, p, at, at, {{text = "\n"}})
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, box).y, 60)
}

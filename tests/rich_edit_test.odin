package skald_tests

import "core:strings"
import raster "../skald/raster"
import "core:testing"
import sk "../skald"

// Editable paragraphs (rich text): a para whose spans the user edits.

@(private = "file")
Rich_Msg :: enum {Open, Other}

// An editable paragraph's spans written out: plain text as it is, a span
// with classes as {classes|text}, a link as <classes|text>.
@(private = "file")
spans_of :: proc(ui: ^sk.UI, p: sk.Node) -> string {
	b := strings.builder_make(context.temp_allocator)
	for s in sk.rich_spans(ui, p) {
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
rich_ui :: proc(children: []sk.Desc) -> (^sk.UI, sk.Node) {
	ui := new_ui(`#root { align-items: start } #ed { width: 300px; font-size: 16px } .b { font-weight: 700 } .i { font-style: italic }`)
	p: sk.Node
	sk.mount(ui, sk.col(id = "root", children = {sk.para(id = "ed", editable = true, children = children, ref = &p)}))
	sk.update(ui)
	sk.focus(ui, p)
	clear(&ui.events)
	return ui, p
}

@(private = "file")
caret_at :: proc(ui: ^sk.UI, p: sk.Node, at: int) {
	sk.set_selection(ui, p, at, at)
}

// Typed text takes the style of the character before the caret (a span's
// inside, at its end the one it ends), at the start the first one's; a
// link is not extended at either edge: typing there goes into the plain
// span beside it, or a new span with the link's classes. Each edit is a
// Change event.
@(test)
rich_typing_takes_the_style_at_the_caret :: proc(t: ^testing.T) {
	ui, p := rich_ui({sk.span("Hello "), sk.span("bold", class = "b"), sk.span(" world")})
	defer sk.destroy(ui)
	caret_at(ui, p, 10) // after "bold"
	sk.text_input(ui, "er")
	testing.expect_value(t, spans_of(ui, p), "Hello {b|bolder} world")
	caret_at(ui, p, 6) // after "Hello ", before "bolder"
	sk.text_input(ui, "x")
	testing.expect_value(t, spans_of(ui, p), "Hello x{b|bolder} world")
	caret_at(ui, p, 0)
	sk.text_input(ui, ">")
	testing.expect_value(t, spans_of(ui, p), ">Hello x{b|bolder} world")
	changes := 0
	for ev in sk.poll(ui) do if ev.kind == .Change do changes += 1
	testing.expect_value(t, changes, 3)
	caret, anchor := sk.selection(ui, p)
	testing.expect_value(t, [2]int{caret, anchor}, [2]int{1, 1})

	ui2, q := rich_ui({sk.span("see "), sk.link("docs", Rich_Msg.Open, class = "u"), sk.span(" now"), sk.link("end", Rich_Msg.Other)})
	defer sk.destroy(ui2)
	caret_at(ui2, q, 8) // after "docs"
	sk.text_input(ui2, "!")
	testing.expect_value(t, spans_of(ui2, q), "see <u|docs>! now<end>")
	caret_at(ui2, q, len("see docs! nowend"))
	sk.text_input(ui2, ".")
	testing.expect_value(t, spans_of(ui2, q), "see <u|docs>! now<end>.")
	caret_at(ui2, q, 4) // before "docs": the plain span before it
	sk.text_input(ui2, "the ")
	testing.expect_value(t, spans_of(ui2, q), "see the <u|docs>! now<end>.")
}

// Deleting across spans cuts each, drops the spans left empty and merges
// neighbours of one style; typing over a selection takes its first
// character's style. The first part of a cut span keeps its node.
@(test)
rich_deleting_across_spans_merges :: proc(t: ^testing.T) {
	ui, p := rich_ui({sk.span("Hello "), sk.span("bold", class = "b"), sk.span(" world")})
	defer sk.destroy(ui)
	first, _ := sk.first_child(ui, p)
	sk.set_selection(ui, p, 3, 12) // "lo bold w"
	sk.text_input(ui, "Z")
	testing.expect_value(t, spans_of(ui, p), "HelZorld")
	testing.expect_value(t, sk.child_count(ui, p), 1)
	still, _ := sk.first_child(ui, p)
	testing.expect_value(t, still, first)

	ui2, q := rich_ui({sk.span("x"), sk.span("y", class = "b"), sk.span("z")})
	defer sk.destroy(ui2)
	caret_at(ui2, q, 2)
	sk.key_down(ui2, .Backspace)
	testing.expect_value(t, spans_of(ui2, q), "xz")
	sk.set_selection(ui2, q, 0, 2)
	sk.key_down(ui2, .Delete)
	testing.expect_value(t, spans_of(ui2, q), "")
	testing.expect_value(t, sk.child_count(ui2, q), 0)
	// An empty paragraph takes typing as a plain span.
	sk.text_input(ui2, "again")
	testing.expect_value(t, spans_of(ui2, q), "again")
}

// rich_set_class styles a range, splitting spans at its ends (the part
// before keeps the span's node) and merging what becomes one style again;
// rich_has_class tells whether all of a range has a class. At a collapsed
// caret it sets what typing takes next, until the caret moves.
@(test)
rich_styling_a_range :: proc(t: ^testing.T) {
	ui, p := rich_ui({sk.span("Hello world")})
	defer sk.destroy(ui)
	first, _ := sk.first_child(ui, p)
	sk.rich_set_class(ui, p, 6, 11, "b", true)
	testing.expect_value(t, spans_of(ui, p), "Hello {b|world}")
	still, _ := sk.first_child(ui, p)
	testing.expect_value(t, still, first)
	testing.expect(t, sk.rich_has_class(ui, p, 6, 11, "b"), "world is bold")
	testing.expect(t, !sk.rich_has_class(ui, p, 4, 11, "b"), "o world is not all bold")
	sk.rich_set_class(ui, p, 3, 8, "i", true)
	testing.expect_value(t, spans_of(ui, p), "Hel{i|lo }{b i|wo}{b|rld}")
	sk.rich_set_class(ui, p, 0, 11, "i", false)
	sk.rich_set_class(ui, p, 0, 11, "b", false)
	testing.expect_value(t, spans_of(ui, p), "Hello world")
	testing.expect_value(t, sk.child_count(ui, p), 1)
	// Formatting is the app's: no Change event.
	for ev in sk.poll(ui) do testing.expect(t, ev.kind != .Change, "formatting raised a Change event")

	// A collapsed caret: what typing takes next.
	caret_at(ui, p, 5)
	sk.rich_set_class(ui, p, 5, 5, "b", true)
	testing.expect(t, sk.rich_has_class(ui, p, 5, 5, "b"), "typing at 5 is bold")
	sk.text_input(ui, "!")
	testing.expect_value(t, spans_of(ui, p), "Hello{b|!} world")
	sk.text_input(ui, "?") // goes on in the style before it
	testing.expect_value(t, spans_of(ui, p), "Hello{b|!?} world")
	caret_at(ui, p, 0)
	sk.rich_set_class(ui, p, 0, 0, "i", true)
	caret_at(ui, p, 3)
	caret_at(ui, p, 0) // the caret moved: the pending style went
	sk.text_input(ui, "_")
	testing.expect_value(t, spans_of(ui, p), "_Hello{b|!?} world")
}

// Links on a range: made and cleared, keeping classes. A click on a link in
// an editable paragraph places the caret (no Action); it is no tab stop.
@(test)
rich_links_on_a_range :: proc(t: ^testing.T) {
	ui, p := rich_ui({sk.span("read the docs", class = "i")})
	defer sk.destroy(ui)
	sk.rich_set_link(ui, p, 9, 13, Rich_Msg.Open, data = 7)
	testing.expect_value(t, spans_of(ui, p), "{i|read the }<i|docs>")
	spans := sk.rich_spans(ui, p)
	testing.expect(t, len(spans) == 2 && spans[1].link.type == Rich_Msg && spans[1].link.value == i64(Rich_Msg.Open) && spans[1].link.data == 7, "the link's action")
	link, _ := sk.last_child(ui, p)
	sk.update(ui)
	r := sk.rect(ui, link)
	clear(&ui.events)
	sk.pointer_down(ui, {r.x + r.w - 1, r.y + r.h / 2})
	sk.pointer_up(ui, {r.x + r.w - 1, r.y + r.h / 2})
	for ev in sk.poll(ui) do testing.expect(t, ev.kind != .Action, "a link in an editable paragraph acted")
	f, _ := sk.focused(ui)
	testing.expect_value(t, f, p)
	caret, _ := sk.selection(ui, p)
	testing.expect_value(t, caret, 13)
	sk.rich_clear_link(ui, p, 0, 13)
	testing.expect_value(t, spans_of(ui, p), "{i|read the docs}")
}

// Undo and redo take back and redo typing, deleting and formatting, spans
// and all; consecutive typing is one step.
@(test)
rich_undo_and_redo :: proc(t: ^testing.T) {
	ui, p := rich_ui({sk.span("one "), sk.span("two", class = "b")})
	defer sk.destroy(ui)
	caret_at(ui, p, 7)
	sk.text_input(ui, "!")
	sk.text_input(ui, "!")
	sk.rich_set_class(ui, p, 0, 3, "i", true)
	caret_at(ui, p, 2)
	sk.key_down(ui, .Delete)
	testing.expect_value(t, spans_of(ui, p), "{i|on} {b|two!!}")
	z :: proc(ui: ^sk.UI, redo := false) {sk.key_down(ui, .Z, {sk.PRIMARY_MOD, .Shift} if redo else {sk.PRIMARY_MOD})}
	z(ui)
	testing.expect_value(t, spans_of(ui, p), "{i|one} {b|two!!}")
	z(ui)
	testing.expect_value(t, spans_of(ui, p), "one {b|two!!}")
	z(ui)
	testing.expect_value(t, spans_of(ui, p), "one {b|two}")
	caret, _ := sk.selection(ui, p)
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
	ui, p := rich_ui({sk.span("a "), sk.span("bold", class = "b"), sk.span(" c")})
	defer sk.destroy(ui)
	sk.set_selection(ui, p, 1, 6)
	sk.key_down(ui, .C, {sk.PRIMARY_MOD})
	testing.expect_value(t, ui.clipboard, " bold")
	caret_at(ui, p, 8)
	sk.key_down(ui, .V, {sk.PRIMARY_MOD})
	testing.expect_value(t, spans_of(ui, p), "a {b|bold} c {b|bold}")
	// Cut, then other text.
	sk.set_selection(ui, p, 0, 2)
	sk.key_down(ui, .X, {sk.PRIMARY_MOD})
	testing.expect_value(t, spans_of(ui, p), "{b|bold} c {b|bold}")
	// Text copied from an input: no styles.
	in_ := sk.add(ui, sk.find(ui, "root"), sk.input("plain"))
	sk.update(ui)
	sk.focus(ui, in_)
	sk.key_down(ui, .A, {sk.PRIMARY_MOD})
	sk.key_down(ui, .C, {sk.PRIMARY_MOD})
	sk.focus(ui, p)
	caret_at(ui, p, 2) // inside "bold": typing there is bold
	sk.key_down(ui, .V, {sk.PRIMARY_MOD})
	testing.expect_value(t, spans_of(ui, p), "{b|boplainld} c {b|bold}")
}

// Enter is the app's Submit and Shift+Enter a line break; Backspace at the
// start, Delete at the end and Up and Down past the first and last line
// reach the app as Key events, to join, split or leave paragraphs.
@(test)
rich_keys_at_the_edges_are_the_apps :: proc(t: ^testing.T) {
	ui, p := rich_ui({sk.span("ab")})
	defer sk.destroy(ui)
	caret_at(ui, p, 1)
	sk.key_down(ui, .Enter, {.Shift})
	testing.expect_value(t, spans_of(ui, p), "a\nb")
	clear(&ui.events)
	sk.key_down(ui, .Enter)
	evs := sk.poll(ui)
	testing.expect(t, len(evs) == 1 && evs[0].kind == .Submit && evs[0].node == p, "Enter submits")
	clear(&ui.events)
	sk.key_down(ui, .Up) // to the first line
	caret, _ := sk.selection(ui, p)
	testing.expect_value(t, caret, 0)
	testing.expect_value(t, len(sk.poll(ui)), 0)
	for key in ([]sk.Key{.Up, .Backspace}) {
		clear(&ui.events)
		sk.key_down(ui, key)
		evs = sk.poll(ui)
		testing.expectf(t, len(evs) == 1 && evs[0].kind == .Key && evs[0].key == key, "%v at the start is the app's", key)
	}
	caret_at(ui, p, 4)
	for key in ([]sk.Key{.Down, .Delete}) {
		clear(&ui.events)
		sk.key_down(ui, key)
		evs = sk.poll(ui)
		testing.expectf(t, len(evs) == 1 && evs[0].kind == .Key && evs[0].key == key, "%v at the end is the app's", key)
	}
	testing.expect_value(t, spans_of(ui, p), "a\nb")
}

// The caret moves across span boundaries and shows on the line: arrow
// keys pass from span to span one grapheme at a time, the caret's x grows
// through a bold span, and Home and End go to the line's ends.
@(test)
rich_caret_moves_across_spans :: proc(t: ^testing.T) {
	ui, p := rich_ui({sk.span("ab"), sk.span("cd", class = "b"), sk.span("ef")})
	defer sk.destroy(ui)
	caret_at(ui, p, 0)
	xs: [7]i32
	for k in 0 ..< 7 {
		caret, _ := sk.selection(ui, p)
		testing.expect_value(t, caret, k)
		sk.update(ui)
		area, _ := sk.ime_area(ui)
		xs[k] = area[0] + area[4]
		sk.key_down(ui, .Right)
	}
	for k in 1 ..< 7 do testing.expectf(t, xs[k] > xs[k - 1], "caret x grows: %v", xs)
	sk.key_down(ui, .Home, {.Shift})
	caret, anchor := sk.selection(ui, p)
	testing.expect_value(t, [2]int{caret, anchor}, [2]int{0, 6})
	sk.key_down(ui, .End)
	caret, anchor = sk.selection(ui, p)
	testing.expect_value(t, [2]int{caret, anchor}, [2]int{6, 6})
}

// An IME composition shows inside the span the caret is in (the paragraph
// grows by it) and commits there; the app's set_text makes the content
// plain text in one span.
@(test)
rich_ime_and_set_text :: proc(t: ^testing.T) {
	ui := new_ui(`#root { align-items: start } .b { font-weight: 700 }`)
	defer sk.destroy(ui)
	p: sk.Node
	sk.mount(ui, sk.col(id = "root", children = {sk.row(children = {sk.para(id = "ed", editable = true, children = {sk.span("ab"), sk.span("cd", class = "b")}, ref = &p)})}))
	sk.update(ui)
	sk.focus(ui, p)
	caret_at(ui, p, 3) // inside "cd"
	w0 := sk.rect(ui, p).w
	sk.set_preedit(ui, "xyz")
	sk.update(ui)
	testing.expectf(t, sk.rect(ui, p).w > w0, "the composition shows: %v -> %v", w0, sk.rect(ui, p).w)
	testing.expect_value(t, spans_of(ui, p), "ab{b|cd}") // not in the value yet
	sk.commit_composition(ui, "xyz")
	testing.expect_value(t, spans_of(ui, p), "ab{b|cxyzd}")
	sk.set_text(ui, p, "plain")
	testing.expect_value(t, spans_of(ui, p), "plain")
	caret, _ := sk.selection(ui, p)
	testing.expect_value(t, caret, 5)
}

// Making a paragraph editable moves its own text into a first span; text
// dropped on it goes in at the drop point; CSS matches it as :read-write.
@(test)
rich_editable_paragraph_basics :: proc(t: ^testing.T) {
	ui := new_ui(`#root { align-items: start } #ed { width: 300px } #ed:read-write { color: #ff0000 }`)
	defer sk.destroy(ui)
	p := sk.mount(ui, sk.col(id = "root", children = {sk.text("Own text", id = "ed")}))
	p = sk.find(ui, "ed")
	sk.update(ui)
	testing.expect(t, sk.computed_style(ui, p).color != {255, 0, 0, 255}, "a static paragraph is :read-only")
	sk.set_editable(ui, p, true)
	sk.update(ui)
	testing.expect_value(t, spans_of(ui, p), "Own text")
	testing.expect_value(t, sk.get_text(ui, p), "")
	testing.expect_value(t, sk.rich_text(ui, p), "Own text")
	testing.expect_value(t, sk.computed_style(ui, p).color, sk.Color{255, 0, 0, 255})
	r := sk.rect(ui, p)
	sk.pointer_drop(ui, {r.x + r.w - 2, r.y + r.h / 2}, nil, "!")
	testing.expect_value(t, spans_of(ui, p), "Own text!")
	f, _ := sk.focused(ui)
	testing.expect_value(t, f, p)
	sk.set_editable(ui, p, false)
	_, still := sk.focused(ui)
	testing.expect(t, !still, "a static paragraph keeps no focus")
}

// The focused editable paragraph paints its caret (in caret-color) where
// the IME is told it is, and its selection highlight (in ::selection's
// background) over the spans it covers.
@(test)
rich_paints_its_caret_and_selection :: proc(t: ^testing.T) {
	ui := new_ui(`#root { align-items: start; background: #ffffff } #ed { width: 300px; font-size: 16px; color: #000000; caret-color: #ff0000 } #ed::selection { background-color: #00ff00 } .b { font-weight: 700 }`)
	defer sk.destroy(ui)
	p: sk.Node
	sk.mount(ui, sk.col(id = "root", children = {sk.para(id = "ed", editable = true, children = {sk.span("ab "), sk.span("cd", class = "b")}, ref = &p)}))
	sk.update(ui)
	sk.focus(ui, p)
	caret_at(ui, p, 4) // inside "cd"
	sk.update(ui)
	area, _ := sk.ime_area(ui)
	x := int(area[0] + area[4])
	r := sk.rect(ui, p)
	count :: proc(c: ^raster.Canvas, x0, x1, y0, y1: int, want: [3]u8) -> int {
		n := 0
		for y in y0 ..< y1 do for x in x0 ..< x1 {
			px := raster.pixel(c, x, y)
			if px.r == want[0] && px.g == want[1] && px.b == want[2] do n += 1
		}
		return n
	}
	c := sk.render(ui)
	testing.expectf(t, count(&c, x - 1, x + 2, int(r.y), int(r.y + r.h), {255, 0, 0}) >= int(r.h) / 2, "a red caret at x %d", x)
	testing.expect_value(t, count(&c, int(r.x), int(r.x + r.w), int(r.y), int(r.y + r.h), {0, 255, 0}), 0)
	raster.destroy_canvas(&c)
	sk.set_selection(ui, p, 1, 5) // "b cd": across the spans
	sk.update(ui)
	c = sk.render(ui)
	defer raster.destroy_canvas(&c)
	testing.expect(t, count(&c, int(r.x), int(r.x + r.w), int(r.y), int(r.y + r.h), {0, 255, 0}) > 50, "the selection highlight shows")
	testing.expect_value(t, count(&c, int(r.x), int(r.x + r.w), int(r.y), int(r.y + r.h), {255, 0, 0}), 0) // no caret over a selection
	sk.blur(ui)
	sk.update(ui)
	c2 := sk.render(ui)
	defer raster.destroy_canvas(&c2)
	testing.expect_value(t, count(&c2, int(r.x), int(r.x + r.w), int(r.y), int(r.y + r.h), {0, 255, 0}), 0) // not focused: none
}

// Typing in an editable paragraph inside a scrolling box keeps the caret
// in view, as a browser scrolls a contenteditable's caret into view.
@(test)
rich_caret_scrolls_into_view :: proc(t: ^testing.T) {
	ui := new_ui(`#root { align-items: start } #box { width: 200px; height: 60px; overflow: auto } #ed { font-size: 16px; line-height: 20px }`)
	defer sk.destroy(ui)
	p: sk.Node
	sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "box", children = {sk.para(id = "ed", editable = true, children = {sk.span("one\ntwo\nthree\nfour\nfive")}, ref = &p)})}))
	sk.update(ui)
	sk.focus(ui, p)
	box := sk.find(ui, "box")
	testing.expect_value(t, sk.scroll_offset(ui, box), [2]f32{0, 0})
	sk.key_down(ui, .End, {sk.PRIMARY_MOD})
	sk.text_input(ui, "!")
	sk.update(ui)
	testing.expectf(t, sk.scroll_offset(ui, box).y >= 40, "scrolled to the last line: %v", sk.scroll_offset(ui, box))
	sk.key_down(ui, .Home, {sk.PRIMARY_MOD})
	sk.update(ui)
	testing.expect_value(t, sk.scroll_offset(ui, box), [2]f32{0, 0})
}

// A toolbar button taking focus keeps the paragraph's undo history: its
// styling is an undo step there, and a style set at a collapsed caret
// waits for focus to come back.
@(test)
rich_toolbar_keeps_history_and_style :: proc(t: ^testing.T) {
	ui := new_ui(`#root { align-items: start } #ed { width: 300px }`)
	defer sk.destroy(ui)
	p, b: sk.Node
	sk.mount(ui, sk.col(id = "root", children = {
		sk.button("B", Rich_Msg.Other, ref = &b),
		sk.para(id = "ed", editable = true, children = {sk.span("one two")}, ref = &p),
	}))
	sk.update(ui)
	sk.focus(ui, p)
	sk.set_selection(ui, p, 0, 3)
	sk.focus(ui, b)
	sk.rich_set_class(ui, p, 0, 3, "b", true)
	sk.focus(ui, p)
	testing.expect_value(t, spans_of(ui, p), "{b|one} two")
	sk.key_down(ui, .Z, {sk.PRIMARY_MOD})
	testing.expect_value(t, spans_of(ui, p), "one two")
	caret_at(ui, p, 7)
	sk.focus(ui, b)
	sk.rich_set_class(ui, p, 7, 7, "i", true)
	sk.focus(ui, p)
	sk.text_input(ui, "!")
	testing.expect_value(t, spans_of(ui, p), "one two{i|!}")
}

// A composition at a caret with a pending style shows in that style (a
// bold composition is wider than a regular one) and commits in it; one
// that is cancelled leaves the spans as they were.
@(test)
rich_ime_takes_a_pending_style :: proc(t: ^testing.T) {
	ui := new_ui(`#root { align-items: start } .b { font-weight: 700; letter-spacing: 6px }`)
	defer sk.destroy(ui)
	p: sk.Node
	sk.mount(ui, sk.col(id = "root", children = {sk.row(children = {sk.para(id = "ed", editable = true, children = {sk.span("ab")}, ref = &p)})}))
	sk.update(ui)
	sk.focus(ui, p)
	caret_at(ui, p, 1)
	w0 := sk.rect(ui, p).w
	sk.set_preedit(ui, "xyz")
	sk.update(ui)
	plain := sk.rect(ui, p).w - w0
	sk.set_preedit(ui, "")
	sk.update(ui)
	testing.expect_value(t, spans_of(ui, p), "ab")
	sk.rich_set_class(ui, p, 1, 1, "b", true)
	sk.set_preedit(ui, "xyz")
	sk.update(ui)
	bold := sk.rect(ui, p).w - w0
	testing.expectf(t, bold > plain + 12, "the composition in the pending bold style: %v, plain %v", bold, plain)
	testing.expect_value(t, sk.child_count(ui, p), 3) // "a", the empty span it shows in, "b"
	sk.set_preedit(ui, "")
	sk.update(ui)
	testing.expect_value(t, spans_of(ui, p), "ab")
	testing.expect_value(t, sk.child_count(ui, p), 1)
	sk.set_preedit(ui, "xyz")
	sk.commit_composition(ui, "xyz")
	testing.expect_value(t, spans_of(ui, p), "a{b|xyz}b")
	sk.key_down(ui, .Z, {sk.PRIMARY_MOD})
	testing.expect_value(t, spans_of(ui, p), "ab")
	testing.expect_value(t, sk.child_count(ui, p), 1)
}

// In vertical writing the caret is kept in view along the block axis too:
// a vertical-rl box's lines run right to left, so typing on the last line
// scrolls the box to its left end, and going back to the start scrolls it
// back. The IME is told the caret's own line.
@(test)
rich_caret_scrolls_into_view_in_vertical_text :: proc(t: ^testing.T) {
	ui := new_ui(`#root { align-items: start } #box { writing-mode: vertical-rl; height: 200px; width: 60px; overflow: auto } #ed { font-size: 16px; line-height: 20px }`)
	defer sk.destroy(ui)
	p: sk.Node
	sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "box", children = {sk.para(id = "ed", editable = true, children = {sk.span("one\ntwo\nthree\nfour\nfive\nsix")}, ref = &p)})}))
	sk.update(ui)
	sk.focus(ui, p)
	box := sk.find(ui, "box")
	testing.expect_value(t, sk.scroll_offset(ui, box), [2]f32{0, 0})
	area0, _ := sk.ime_area(ui)
	sk.key_down(ui, .End, {sk.PRIMARY_MOD})
	sk.text_input(ui, "!")
	sk.update(ui)
	testing.expectf(t, abs(sk.scroll_offset(ui, box).x) >= 60, "scrolled to the last line: %v", sk.scroll_offset(ui, box))
	// The caret's line shows inside the box.
	area, _ := sk.ime_area(ui)
	b := sk.rect(ui, box)
	testing.expectf(t, f32(area[0]) >= b.x && f32(area[0] + area[2]) <= b.x + b.w, "the caret's line %v inside the box %v", area, b)
	testing.expect(t, area[0] != area0[0], "the IME has the caret's line")
	sk.key_down(ui, .Home, {sk.PRIMARY_MOD})
	sk.update(ui)
	testing.expect_value(t, sk.scroll_offset(ui, box), [2]f32{0, 0})
}

package gler_tests

import "core:testing"
import "../gler"
import raster "../gler/raster"

@(private = "file")
w :: proc(ui: ^gler.UI, id: string) -> f32 {return gler.rect(ui, gler.find(ui, id)).w}

// Counters, quotes and attr() resolve as browsers do: each generated text
// measures as the literal text it stands for.
@(test)
generated_content_resolves_counters_and_quotes :: proc(t: ^testing.T) {
	ui := new_ui(`
col { align-items: start }
.ol { counter-reset: item }
.ol > text::before { counter-increment: item; content: counter(item) ". " }
.roman { counter-reset: r 3 }
.roman > text::before { counter-increment: r; content: counter(r, upper-roman) ") " }
.outer, .outer col { counter-reset: s }
.outer text::before { counter-increment: s; content: counters(s, ".") " " }
#q { quotes: "«" "»" "‹" "›" }
#q::before, #inner::before { content: open-quote }
#q::after, #inner::after { content: close-quote }
#attr::before { content: attr(id) ": " }
#lower::before { content: counter(x, lower-alpha) counter(y, lower-greek) }
#lower { counter-reset: x 28 y 2 }
`, {600, 600})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.col(class = "ol", children = {gler.text("A", id = "o1"), gler.text("B", id = "o2"), gler.text("C", id = "o3")}),
		gler.text("1. A", id = "r1"), gler.text("2. B", id = "r2"), gler.text("3. C", id = "r3"),
		gler.col(class = "roman", children = {gler.text("x", id = "x4"), gler.text("x", id = "x5")}),
		gler.text("IV) x", id = "r4"), gler.text("V) x", id = "r5"),
		gler.col(class = "outer", children = {
			gler.text("a", id = "n1"),
			gler.col(children = {gler.text("b", id = "n11"), gler.text("c", id = "n12")}),
		}),
		gler.text("1 a", id = "m1"), gler.text("1.1 b", id = "m11"), gler.text("1.2 c", id = "m12"),
		gler.col(id = "q", children = {gler.text("quoted", id = "inner")}),
		gler.text("‹quoted›", id = "rq"),
		gler.text("hi", id = "attr"),
		gler.text("attr: hi", id = "rattr"),
		gler.text("", id = "lower"),
		gler.text("abβ", id = "rlower"),
	}))
	gler.update(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	pairs := [][2]string{{"o1", "r1"}, {"o2", "r2"}, {"o3", "r3"}, {"x4", "r4"}, {"x5", "r5"}, {"n1", "m1"}, {"n11", "m11"}, {"n12", "m12"}, {"inner", "rq"}, {"attr", "rattr"}, {"lower", "rlower"}}
	for p in pairs do testing.expectf(t, abs(w(ui, p[0]) - w(ui, p[1])) < 0.01, "%s is %v wide, %q %v", p[0], w(ui, p[0]), p[1], w(ui, p[1]))
	// The outer quotes are boxes of #q (a column) around its child.
	q := gler.rect(ui, gler.find(ui, "q"))
	inner := gler.rect(ui, gler.find(ui, "inner"))
	testing.expectf(t, inner.y > q.y && inner.y + inner.h < q.y + q.h, "column quotes are blocks above and below: %v in %v", inner, q)
}

// A container's ::before and ::after are flex items, invisible to the
// node API and selectors; positioned ones overlay, and hit as their element.
@(test)
generated_boxes_are_items_of_their_element :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start }
#row { gap: 10px; position: relative }
#row::before { content: ""; width: 30px; height: 20px; background: #ff0000 }
#row::after { content: ""; position: absolute; left: 0; top: 0; right: 0; bottom: 0 }
#row.off::before { content: none }
text:first-child { color: #00ff00 }
`, {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.row(id = "row", children = {gler.text("one", id = "one"), gler.text("two", id = "two")})}))
	gler.update(ui)
	row := gler.find(ui, "row")
	testing.expect_value(t, len(gler.children(ui, row)), 2)
	one := gler.rect(ui, gler.find(ui, "one"))
	testing.expectf(t, one.x == 40, "the ::before box comes first: %v", one)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "one")).color, gler.Color{0, 255, 0, 255})
	testing.expect(t, gler.computed_style(ui, gler.find(ui, "two")).color != gler.Color{0, 255, 0, 255})
	// The overlay covers the row and hits as it.
	hit, ok := gler.node_at(ui, {one.x + 2, one.y + 2})
	testing.expect(t, ok && hit == row, "the ::after overlay hits as its element")
	// A child added later goes before ::after; content: none removes ::before.
	gler.add(ui, row, gler.text("three", id = "three"))
	gler.set_class(ui, row, "off", true)
	gler.update(ui)
	testing.expect_value(t, len(gler.children(ui, row)), 3)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "one")).x, 0)
	three := gler.rect(ui, gler.find(ui, "three"))
	testing.expectf(t, three.x > gler.rect(ui, gler.find(ui, "two")).x, "three after two: %v", three)
}

// Inline runs: a text node's ::before text wraps with its own text, and
// selecting from it selects in the node's own text.
@(test)
generated_runs_flow_and_select :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start; font-size: 16px; line-height: 20px }
#p { width: 150px; user-select: text }
#p::before { content: "Note: "; font-weight: 700; padding-right: 10px }
#ref { width: 150px }
`, {400, 300})
	defer gler.destroy(ui)
	TEXT :: "generated content flows with the paragraph text"
	gler.mount(ui, gler.col(id = "root", children = {gler.text(TEXT, id = "p"), gler.text("Note: " + TEXT, id = "ref")}))
	gler.update(ui)
	p, ref := gler.rect(ui, gler.find(ui, "p")), gler.rect(ui, gler.find(ui, "ref"))
	testing.expectf(t, p.h >= ref.h && p.h > 20, "the prefix wraps with the text: %v (plain %v)", p.h, ref.h)
	// Drag across the first line from the prefix: the selection starts at
	// the node's own text.
	node := gler.find(ui, "p")
	gler.pointer_down(ui, {p.x + 2, p.y + 10})
	gler.pointer_move(ui, {p.x + 140, p.y + 10})
	gler.pointer_up(ui, {p.x + 140, p.y + 10})
	anchor, caret := gler.selection(ui, node)
	testing.expectf(t, anchor == 0 && caret > 3 && caret < len(TEXT), "selection %d..%d", anchor, caret)
}

// content, counters and quotes with var() parse again on every restyle;
// they keep showing however many restyles there are.
@(test)
generated_var_values_survive_restyles :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start; --label: "Item "; --n: n; --q: "<" ">" }
#root.alt { color: #010101 }
.it { counter-increment: var(--n); quotes: var(--q) }
.it::before { content: open-quote var(--label) counter(n) ": " close-quote }
`, {400, 1200})
	defer gler.destroy(ui)
	N :: 32
	kids: [N + 1]gler.Desc
	for &k in kids[:N] do k = gler.text("a", class = "it")
	kids[N] = gler.text("<Item 1: >a", id = "ref")
	gler.mount(ui, gler.col(id = "root", children = kids[:]))
	gler.update(ui)
	root := gler.find(ui, "root")
	first := gler.children(ui, root)[0]
	want := w(ui, "ref")
	testing.expect_value(t, gler.rect(ui, first).w, want)
	// Each restyle reparses the 32 values: past 65536 parses in all.
	for k in 0 ..< 2100 {
		gler.set_class(ui, root, "alt", k % 2 == 0)
		gler.update(ui)
	}
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	testing.expect_value(t, gler.rect(ui, first).w, want)
}

// A style change on an inline ::before lays its line out again.
@(test)
generated_run_style_change_relayouts :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start }
#t::before { content: "AB"; font-size: 10px }
#t.big::before { font-size: 40px; padding-left: 30px }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.text("x", id = "t")}))
	gler.update(ui)
	before := w(ui, "t")
	gler.set_class(ui, gler.find(ui, "t"), "big", true)
	gler.update(ui)
	testing.expectf(t, w(ui, "t") > before + 30, "%v wide, was %v", w(ui, "t"), before)
}

// A box ::before with text does not lay the tree out again when a restyle
// changes nothing layout reads.
@(test)
generated_box_text_keeps_layout :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start }
#c::before { content: "label" }
#c.red { color: #ff0000 }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.col(id = "c", children = {gler.text("body")})}))
	gler.update(ui)
	testing.expect_value(t, w(ui, "root"), 400)
	// Only a layout reads the window size: shrink it behind Gler's back.
	ui.size.x = 200
	gler.set_class(ui, gler.find(ui, "c"), "red", true)
	gler.update(ui)
	testing.expect_value(t, w(ui, "root"), 400)
}

// A ::before box's content: url() shows the image it names now.
@(test)
generated_url_content_changes_image :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start }
#c { align-items: start }
#c::before { content: url(a) }
#c.b::before { content: url(b) }
`)
	defer gler.destroy(ui)
	png :: proc(pw, ph: int) -> []byte {
		c := raster.make_canvas(pw, ph, {255, 0, 0, 255}, context.temp_allocator)
		data, ok := raster.encode_png(&c, context.temp_allocator)
		assert(ok)
		return data
	}
	testing.expect_value(t, gler.add_image(ui, "a", png(10, 10)), "")
	testing.expect_value(t, gler.add_image(ui, "b", png(50, 30)), "")
	gler.mount(ui, gler.col(id = "root", children = {gler.col(id = "c")}))
	gler.update(ui)
	testing.expect_value(t, w(ui, "c"), 10)
	gler.set_class(ui, gler.find(ui, "c"), "b", true)
	gler.update(ui)
	testing.expect_value(t, w(ui, "c"), 50)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "c")).h, 30)
}

// attr(title) follows set_tooltip.
@(test)
generated_attr_title_follows_tooltip :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start }
#tip::before { content: "[" attr(title) "]" }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.text("x", id = "tip", tooltip = "one"), gler.text("[two]x", id = "ref")}))
	gler.update(ui)
	gler.set_tooltip(ui, gler.find(ui, "tip"), "two")
	gler.update(ui)
	testing.expect_value(t, w(ui, "tip"), w(ui, "ref"))
}

// attr(class) follows set_class, also for a class no selector tests; a
// class change elsewhere makes no update without it.
@(test)
generated_attr_class_follows_set_class :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start }
#tip::before { content: "[" attr(class) "]" }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.text("x", id = "tip", class = "one"), gler.text("[one two]x", id = "ref")}))
	gler.update(ui)
	gler.set_class(ui, gler.find(ui, "tip"), "two", true)
	gler.update(ui)
	testing.expect_value(t, w(ui, "tip"), w(ui, "ref"))

	plain := new_ui("#root { align-items: start }")
	defer gler.destroy(plain)
	gler.mount(plain, gler.col(id = "root", children = {gler.text("x", id = "tip")}))
	gler.update(plain)
	gler.set_class(plain, gler.find(plain, "tip"), "untested", true)
	testing.expect(t, !gler.update(plain), "a class no selector or content reads changes nothing")
}

// A generated box shows its own cursor.
@(test)
generated_box_cursor :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start }
#c::before { content: "click me"; cursor: pointer }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.col(id = "c", children = {gler.text("body", id = "body")})}))
	gler.update(ui)
	c, body := gler.rect(ui, gler.find(ui, "c")), gler.rect(ui, gler.find(ui, "body"))
	testing.expectf(t, body.y > c.y + 5, "the ::before box comes first: %v in %v", body, c)
	testing.expect_value(t, gler.cursor_at(ui, {c.x + 2, c.y + 2}), gler.Cursor.Pointer)
	testing.expect(t, gler.cursor_at(ui, {body.x + 2, body.y + 2}) != gler.Cursor.Pointer)
}

// Generated content inside a subtree that stops displaying goes with it:
// when its rule is gone by the time the subtree shows again, nothing of it
// is left (it used to stay, since nothing walks a hidden subtree and no
// sheet styled ::before any more).
@(test)
generated_content_leaves_a_hidden_subtree :: proc(t: ^testing.T) {
	ui := new_ui(`
#root, #page { align-items: start }
.hidden { display: none }
`)
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "marks.css", `#c::before { content: "box" } #label::before { content: ">> " }`)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.col(id = "page", children = {gler.col(id = "c", children = {gler.text("body", id = "body")}), gler.text("label", id = "label")}),
		gler.text("label", id = "plain"),
	}))
	gler.update(ui)
	c, body := gler.rect(ui, gler.find(ui, "c")), gler.rect(ui, gler.find(ui, "body"))
	testing.expect(t, body.y > c.y + 5, "the ::before box comes first")
	testing.expect(t, w(ui, "label") > w(ui, "plain"), "the ::before run widens its text")

	page := gler.find(ui, "page")
	gler.set_class(ui, page, "hidden", true)
	gler.update(ui)
	testing.expect(t, gler.remove_stylesheet(ui, "marks.css"))
	gler.update(ui)
	gler.set_class(ui, page, "hidden", false)
	gler.update(ui)
	c, body = gler.rect(ui, gler.find(ui, "c")), gler.rect(ui, gler.find(ui, "body"))
	testing.expect_value(t, body.y, c.y)
	testing.expect_value(t, w(ui, "label"), w(ui, "plain"))

	// Hidden and shown with the rule still there, the content comes back.
	gler.add_stylesheet(ui, "marks.css", `#c::before { content: "box" } #label::before { content: ">> " }`)
	gler.update(ui)
	gler.set_class(ui, page, "hidden", true)
	gler.update(ui)
	gler.set_class(ui, page, "hidden", false)
	gler.update(ui)
	c, body = gler.rect(ui, gler.find(ui, "c")), gler.rect(ui, gler.find(ui, "body"))
	testing.expect(t, body.y > c.y + 5, "the ::before box is back")
	testing.expect(t, w(ui, "label") > w(ui, "plain"), "the ::before run is back")
}

package skald_tests

import "core:testing"
import sk "../skald"

@(private = "file")
w :: proc(ui: ^sk.UI, id: string) -> f32 {return sk.rect(ui, sk.find(ui, id)).w}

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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.col(class = "ol", children = {sk.text("A", id = "o1"), sk.text("B", id = "o2"), sk.text("C", id = "o3")}),
		sk.text("1. A", id = "r1"), sk.text("2. B", id = "r2"), sk.text("3. C", id = "r3"),
		sk.col(class = "roman", children = {sk.text("x", id = "x4"), sk.text("x", id = "x5")}),
		sk.text("IV) x", id = "r4"), sk.text("V) x", id = "r5"),
		sk.col(class = "outer", children = {
			sk.text("a", id = "n1"),
			sk.col(children = {sk.text("b", id = "n11"), sk.text("c", id = "n12")}),
		}),
		sk.text("1 a", id = "m1"), sk.text("1.1 b", id = "m11"), sk.text("1.2 c", id = "m12"),
		sk.col(id = "q", children = {sk.text("quoted", id = "inner")}),
		sk.text("‹quoted›", id = "rq"),
		sk.text("hi", id = "attr"),
		sk.text("attr: hi", id = "rattr"),
		sk.text("", id = "lower"),
		sk.text("abβ", id = "rlower"),
	}))
	sk.update(ui)
	testing.expect_value(t, len(sk.style_errors(ui)), 0)
	pairs := [][2]string{{"o1", "r1"}, {"o2", "r2"}, {"o3", "r3"}, {"x4", "r4"}, {"x5", "r5"}, {"n1", "m1"}, {"n11", "m11"}, {"n12", "m12"}, {"inner", "rq"}, {"attr", "rattr"}, {"lower", "rlower"}}
	for p in pairs do testing.expectf(t, abs(w(ui, p[0]) - w(ui, p[1])) < 0.01, "%s is %v wide, %q %v", p[0], w(ui, p[0]), p[1], w(ui, p[1]))
	// The outer quotes are boxes of #q (a column) around its child.
	q := sk.rect(ui, sk.find(ui, "q"))
	inner := sk.rect(ui, sk.find(ui, "inner"))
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.row(id = "row", children = {sk.text("one", id = "one"), sk.text("two", id = "two")})}))
	sk.update(ui)
	row := sk.find(ui, "row")
	testing.expect_value(t, len(sk.children(ui, row)), 2)
	one := sk.rect(ui, sk.find(ui, "one"))
	testing.expectf(t, one.x == 40, "the ::before box comes first: %v", one)
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "one")).color, sk.Color{0, 255, 0, 255})
	testing.expect(t, sk.computed_style(ui, sk.find(ui, "two")).color != sk.Color{0, 255, 0, 255})
	// The overlay covers the row and hits as it.
	hit, ok := sk.node_at(ui, {one.x + 2, one.y + 2})
	testing.expect(t, ok && hit == row, "the ::after overlay hits as its element")
	// A child added later goes before ::after; content: none removes ::before.
	sk.add(ui, row, sk.text("three", id = "three"))
	sk.set_class(ui, row, "off", true)
	sk.update(ui)
	testing.expect_value(t, len(sk.children(ui, row)), 3)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "one")).x, 0)
	three := sk.rect(ui, sk.find(ui, "three"))
	testing.expectf(t, three.x > sk.rect(ui, sk.find(ui, "two")).x, "three after two: %v", three)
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
	defer sk.destroy(ui)
	TEXT :: "generated content flows with the paragraph text"
	sk.mount(ui, sk.col(id = "root", children = {sk.text(TEXT, id = "p"), sk.text("Note: " + TEXT, id = "ref")}))
	sk.update(ui)
	p, ref := sk.rect(ui, sk.find(ui, "p")), sk.rect(ui, sk.find(ui, "ref"))
	testing.expectf(t, p.h >= ref.h && p.h > 20, "the prefix wraps with the text: %v (plain %v)", p.h, ref.h)
	// Drag across the first line from the prefix: the selection starts at
	// the node's own text.
	node := sk.find(ui, "p")
	sk.pointer_down(ui, {p.x + 2, p.y + 10})
	sk.pointer_move(ui, {p.x + 140, p.y + 10})
	sk.pointer_up(ui, {p.x + 140, p.y + 10})
	caret, anchor := sk.selection(ui, node)
	testing.expectf(t, anchor == 0 && caret > 3 && caret < len(TEXT), "selection %d..%d", anchor, caret)
}

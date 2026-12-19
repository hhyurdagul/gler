package skald_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

// Paragraphs of spans (`para`, `span`, `link`; skald/runs.odin): one inline
// text across its spans, each a node for selectors, hit testing, focus,
// accessibility and incremental layout.

@(private = "file")
Msg :: enum {
	Open,
}

@(private = "file")
CSS :: `
#root { align-items: start; font-size: 16px; line-height: 20px; color: #000000; background: #ffffff }
.b { font-weight: 700 }
.code { background: #ff0000; padding: 0 4px; border: 1px solid #00ff00 }
.big { font-size: 32px; line-height: 40px }
#p { width: 120px }
`

@(private = "file")
para_ui :: proc(css := CSS) -> ^sk.UI {
	ui := new_ui(css, {400, 300})
	sk.mount(ui, sk.col(id = "root", children = {
		sk.para(id = "p", children = {
			sk.span("Some ", id = "s1"),
			sk.span("bold text", id = "s2", class = "b"),
			sk.span(" and ", id = "s3"),
			sk.link("a link here", Msg.Open, data = 7, id = "l"),
			sk.span(" end.", id = "s4"),
		}),
	}))
	sk.update(ui)
	return ui
}

@(private = "file")
r_of :: proc(ui: ^sk.UI, id: string) -> sk.Rect {return sk.rect(ui, sk.find(ui, id))}

@(private = "file")
center :: proc(r: sk.Rect) -> [2]f32 {return {r.x + r.w / 2, r.y + r.h / 2}}

// One text wraps across span boundaries: the spans sit on its lines in
// order, a span that wraps spans two lines, and the paragraph is as tall as
// its lines.
@(test)
spans_wrap_as_one_text :: proc(t: ^testing.T) {
	ui := para_ui(CSS + "#p { width: 90px }")
	defer sk.destroy(ui)
	p := r_of(ui, "p")
	testing.expectf(t, p.h >= 60 && p.h <= 100, "several lines of 20px: %v", p.h)
	s1, s2, s4 := r_of(ui, "s1"), r_of(ui, "s2"), r_of(ui, "s4")
	testing.expectf(t, s1.y < p.y + 20 && abs(s1.x - p.x) < 0.5, "the first span starts the first line: %v in %v", s1, p)
	// "Some bold" fits 90px, "text" wraps: a break inside the span, so it
	// covers two lines, from the first line's end to the next one's start.
	testing.expectf(t, s2.h > 30 && abs(s2.x - p.x) < 0.5, "the wrapped span covers two lines: %v", s2)
	testing.expectf(t, s4.y + s4.h > p.y + p.h - 20, "the last span ends on the last line: %v in %v", s4, p)
	for id in ([]string{"s1", "s2", "s3", "l", "s4"}) {
		r := r_of(ui, id)
		// (A space at a wrap hangs past the line's end.)
		testing.expectf(t, r.x >= p.x - 0.5 && r.x + r.w <= p.x + p.w + 6 && r.y >= p.y && r.y + r.h <= p.y + p.h, "%s inside the paragraph: %v in %v", id, r, p)
	}
}

// Spans of different sizes share a baseline: the line grows to the tallest
// run's line box, and the glyphs of each sit on the same row of pixels.
@(test)
spans_share_a_baseline :: proc(t: ^testing.T) {
	ui := new_ui(CSS, {400, 200})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.para(id = "q", children = {sk.span("xx ", id = "small"), sk.span("XX", id = "large", class = "big"), sk.span(" xx", id = "after")}),
	}))
	sk.update(ui)
	q := r_of(ui, "q")
	testing.expectf(t, abs(q.h - 40) < 0.5, "one line as tall as the large span's: %v", q.h)
	c := sk.render(ui)
	defer raster.destroy_canvas(&c)
	bottom :: proc(c: ^raster.Canvas, r: sk.Rect) -> int {
		b := -1
		for y in max(int(r.y), 0) ..< min(int(r.y + r.h), c.h) do for x in max(int(r.x), 0) ..< min(int(r.x + r.w), c.w) {
			if raster.pixel(c, x, y).r < 128 do b = y
		}
		return b
	}
	band := sk.Rect{0, q.y, 0, q.h}
	small, large, after := r_of(ui, "small"), r_of(ui, "large"), r_of(ui, "after")
	bs := bottom(&c, {small.x, band.y, small.w, band.h})
	bl := bottom(&c, {large.x, band.y, large.w, band.h})
	ba := bottom(&c, {after.x, band.y, after.w, band.h})
	testing.expectf(t, bs > 0 && abs(bs - bl) <= 1 && abs(ba - bl) <= 1, "glyph bottoms on one baseline: %d, %d, %d", bs, bl, ba)
	testing.expectf(t, large.h > small.h, "the large span's box is taller: %v vs %v", large, small)
}

// In a right-to-left paragraph the spans show right to left, each whole.
@(test)
spans_right_to_left_order :: proc(t: ^testing.T) {
	ui := new_ui(CSS + "#r { direction: rtl; width: 300px }", {400, 200})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.para(id = "r", children = {sk.span("one ", id = "a"), sk.span("two ", id = "b", class = "b"), sk.span("three", id = "c")}),
	}))
	sk.update(ui)
	a, b, c, r := r_of(ui, "a"), r_of(ui, "b"), r_of(ui, "c"), r_of(ui, "r")
	testing.expectf(t, a.x > b.x && b.x > c.x, "reading order right to left: %v %v %v", a.x, b.x, c.x)
	testing.expectf(t, abs(a.x + a.w - (r.x + r.w)) < 1, "the first span at the right edge: %v in %v", a, r)
}

// Hit testing finds the span under a point (a point past the line's text
// is the paragraph's); a click on a link reports its action and data.
@(test)
spans_hit_and_links :: proc(t: ^testing.T) {
	ui := para_ui()
	defer sk.destroy(ui)
	pn, l := sk.find(ui, "p"), sk.find(ui, "l")
	s1 := r_of(ui, "s1")
	hit, ok := sk.node_at(ui, center(s1))
	testing.expect(t, ok && hit == sk.find(ui, "s1"), "the span under its center")
	hit, ok = sk.node_at(ui, center(r_of(ui, "l")))
	testing.expect(t, ok && hit == l, "the link under its center")
	p := r_of(ui, "p")
	hit, ok = sk.node_at(ui, {p.x + p.w - 1, p.y + p.h - 2})
	testing.expectf(t, ok && hit == pn, "past the last line's text: the paragraph, got %v", hit)
	n := len(without_focus(ui))
	testing.expect_value(t, sk.click(ui, l), sk.Click_Result.Clicked)
	evs := without_focus(ui)
	testing.expect_value(t, len(evs), n + 1)
	if len(evs) > n {
		msg, is := sk.action(evs[n], Msg)
		testing.expect(t, is && msg == .Open && evs[n].action.data == 7 && evs[n].node == l, "the link's action")
	}
	f, has := sk.focused(ui)
	testing.expect(t, has && f == l, "a click focuses the link")
	testing.expect_value(t, sk.cursor_at(ui, center(r_of(ui, "l"))), sk.Cursor.Pointer)
	testing.expect_value(t, sk.cursor_at(ui, center(s1)), sk.Cursor.Text)
}

// Tab reaches a link (:focus-visible), Enter activates it; a disabled link
// takes no focus.
@(test)
spans_link_keyboard :: proc(t: ^testing.T) {
	ui := new_ui(CSS + "link:focus-visible { color: #ff0000 }", {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.para(children = {sk.span("see "), sk.link("off", Msg.Open, id = "off", disabled = true), sk.span(" and "), sk.link("here", Msg.Open, data = 2, id = "on")}),
	}))
	sk.update(ui)
	on := sk.find(ui, "on")
	sk.key_down(ui, .Tab)
	f, has := sk.focused(ui)
	testing.expect(t, has && f == on, "Tab skips the disabled link, reaches the other")
	sk.update(ui)
	testing.expect_value(t, sk.computed_style(ui, on).color, sk.Color{255, 0, 0, 255})
	n := len(sk.poll(ui))
	sk.key_down(ui, .Enter)
	evs := sk.poll(ui)
	testing.expect(t, len(evs) == n + 1 && evs[n].kind == .Action && evs[n].action.data == 2 && evs[n].key == .Enter, "Enter activates the link")
	testing.expect(t, !sk.focus(ui, sk.find(ui, "off")), "a disabled link takes no focus")
}

// Selectors match spans: type, class, :hover on the span under the pointer
// (and its paragraph), structure among its siblings.
@(test)
spans_match_selectors :: proc(t: ^testing.T) {
	ui := para_ui(CSS + `
span:first-child { color: #0000ff }
#p > span.b { letter-spacing: 1px }
span:hover { color: #ff0000 }
text:hover { background: #eeeeee }
link:hover { text-decoration-color: #00ff00 }
`)
	defer sk.destroy(ui)
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "s1")).color, sk.Color{0, 0, 255, 255})
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "s2")).letter_spacing, 1)
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "s2")).font_weight, 700)
	sk.pointer_move(ui, center(r_of(ui, "s3")))
	sk.update(ui)
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "s3")).color, sk.Color{255, 0, 0, 255})
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "s4")).color, sk.Color{0, 0, 0, 255})
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "p")).background, sk.Color{0xee, 0xee, 0xee, 255})
	sel, err := sk.select(ui, "#p span")
	testing.expect_value(t, err, "")
	testing.expect_value(t, len(sel), 4)
}

// A span's text or style change lays out its paragraph again and nothing
// else: the paragraph alone is marked (its ancestors only to reach it);
// CHECKED compares each such layout with a whole one. A color change lays
// out nothing.
@(test)
spans_edit_lays_out_the_paragraph :: proc(t: ^testing.T) {
	ui := new_ui(CSS + ".red { color: #ff0000 }", {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.text("before", id = "t0"),
		sk.para(id = "q", children = {sk.span("one ", id = "a"), sk.span("two", id = "b")}),
		sk.text("after", id = "t1"),
	}))
	sk.update(ui)
	// What the next layout lays out again (layout.odin, mark_layout).
	marked :: proc(ui: ^sk.UI, id: string) -> bool {
		n := sk.find(ui, id).index
		return ui.nodes[n].lay_epoch == ui.lay_epoch && ui.nodes[n].lay & {.Self, .Style} != {}
	}
	b0 := r_of(ui, "b")
	sk.set_text(ui, sk.find(ui, "a"), "one longer ")
	testing.expect(t, marked(ui, "q") && !marked(ui, "t0") && !marked(ui, "t1") && !marked(ui, "root") && !marked(ui, "b"), "only the paragraph (and the span itself) is laid out again")
	sk.update(ui)
	testing.expectf(t, r_of(ui, "b").x > b0.x, "the next span moved along: %v -> %v", b0, r_of(ui, "b"))
	// A style change of a span (its font size) relays the paragraph out.
	sk.set_class(ui, sk.find(ui, "b"), "big", true)
	sk.update(ui)
	testing.expectf(t, abs(r_of(ui, "q").h - 40) < 0.5, "the line grew to the large span: %v", r_of(ui, "q"))
	// A color is no layout.
	layouts := ui.perf.stages[.Layout].calls
	sk.set_class(ui, sk.find(ui, "a"), "red", true)
	sk.update(ui)
	testing.expect_value(t, ui.perf.stages[.Layout].calls, layouts)
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "a")).color, sk.Color{255, 0, 0, 255})
	// Spans added and removed.
	sk.add(ui, sk.find(ui, "q"), sk.span(" three", id = "c"))
	testing.expect(t, marked(ui, "q") && !marked(ui, "t0") && !marked(ui, "t1"), "an added span lays out its paragraph")
	sk.update(ui)
	testing.expect(t, r_of(ui, "c").x > r_of(ui, "b").x, "an added span follows")
	sk.remove(ui, sk.find(ui, "a"))
	testing.expect(t, marked(ui, "q") && !marked(ui, "t0") && !marked(ui, "t1"), "a removed span lays out its paragraph")
	sk.update(ui)
	testing.expectf(t, abs(r_of(ui, "b").x - r_of(ui, "q").x) < 0.5, "the next span takes the removed one's place: %v", r_of(ui, "b"))
}

// Accessibility: the paragraph is a label named by all its text; its links
// are link children (plain spans are part of its text).
@(test)
spans_accessibility :: proc(t: ^testing.T) {
	ui := para_ui()
	defer sk.destroy(ui)
	tree := sk.accessibility_tree(ui)
	p, l := sk.find(ui, "p"), sk.find(ui, "l")
	pk, lk := -1, -1
	for a, k in tree {
		if a.node == p do pk = k
		if a.node == l do lk = k
		testing.expectf(t, sk.node_kind(ui, a.node) != .Span, "a plain span is part of its paragraph")
	}
	testing.expect(t, pk >= 0 && lk >= 0)
	if pk < 0 || lk < 0 do return
	testing.expect_value(t, tree[pk].role, sk.Role.Label)
	testing.expect_value(t, tree[pk].name, "Some bold text and a link here end.")
	testing.expect_value(t, tree[lk].role, sk.Role.Link)
	testing.expect_value(t, tree[lk].name, "a link here")
	testing.expect_value(t, tree[lk].parent, i32(pk))
	testing.expect(t, .Focusable in tree[lk].states && .Activate in sk.a11y_actions_of(ui, l))
	n := len(without_focus(ui))
	testing.expect(t, sk.a11y_do(ui, l, .Activate))
	testing.expect_value(t, len(without_focus(ui)), n + 1)
}

// A selection runs across spans: dragging from one span into another
// selects the text between, copied whole; a double click selects a word
// that spans join.
@(test)
spans_select_across :: proc(t: ^testing.T) {
	ui := para_ui()
	defer sk.destroy(ui)
	sk.add(ui, sk.find(ui, "root"), sk.para(id = "w", children = {sk.span("half", id = "w1"), sk.span("way", id = "w2", class = "b"), sk.span(" there")}))
	sk.update(ui)
	s1, s2 := r_of(ui, "s1"), r_of(ui, "s2")
	sk.pointer_down(ui, {s1.x + 1, s1.y + s1.h / 2})
	sk.pointer_move(ui, {s2.x + s2.w - 0.5, s2.y + s2.h / 2})
	sk.pointer_up(ui, {s2.x + s2.w - 0.5, s2.y + s2.h / 2})
	sk.key_down(ui, .C, {sk.PRIMARY_MOD})
	testing.expect_value(t, ui.clipboard, "Some bold text")
	w1 := r_of(ui, "w1")
	sk.pointer_down(ui, center(w1), 2)
	sk.pointer_up(ui, center(w1))
	sk.key_down(ui, .C, {sk.PRIMARY_MOD})
	testing.expect_value(t, ui.clipboard, "halfway")
	// Editing a span drops the selection (its offsets moved): nothing to copy.
	sk.set_text(ui, sk.find(ui, "w1"), "mid")
	sk.key_down(ui, .C, {sk.PRIMARY_MOD})
	testing.expect_value(t, ui.clipboard, "halfway")
}

// Span backgrounds, borders and decorations paint where the span is, and
// under :hover they repaint without a layout.
@(test)
spans_paint_boxes :: proc(t: ^testing.T) {
	ui := new_ui(CSS, {400, 120})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.para(children = {sk.span("call "), sk.span("f(x)", id = "code", class = "code"), sk.span(" now")}),
	}))
	sk.update(ui)
	c := sk.render(ui)
	defer raster.destroy_canvas(&c)
	code := r_of(ui, "code")
	reds, greens := 0, 0
	for y in 0 ..< c.h do for x in 0 ..< c.w {
		px := raster.pixel(&c, x, y)
		inside := f32(x) >= code.x - 1 && f32(x) < code.x + code.w + 1 && f32(y) >= code.y - 1 && f32(y) < code.y + code.h + 1
		if px.r > 200 && px.g < 60 && px.b < 60 {
			reds += 1
			testing.expectf(t, inside, "red at %d,%d outside the span's box %v", x, y, code)
		}
		if px.g > 200 && px.r < 60 && px.b < 60 do greens += 1
	}
	testing.expectf(t, reds > 50 && greens > 20, "the span's background and border painted: %d, %d", reds, greens)
}

// Changing only a paragraph's text-align (or text-align-last) moves its
// spans and links: their boxes follow, as in a UI built with that alignment.
@(test)
alignment_alone_moves_span_boxes :: proc(t: ^testing.T) {
	for prop in ([]string{"text-align: right", "text-align-last: center"}) {
		css := strings.concatenate({CSS, "#p { width: 300px } #p.moved { ", prop, " }"}, context.temp_allocator)
		ui := para_ui(css)
		sk.set_class(ui, sk.find(ui, "p"), "moved", true)
		sk.update(ui)
		// A fresh UI with the class from the start.
		twin := new_ui(css, {400, 300})
		sk.mount(twin, sk.col(id = "root", children = {
			sk.para(id = "p", class = "moved", children = {
				sk.span("Some ", id = "s1"),
				sk.span("bold text", id = "s2", class = "b"),
				sk.span(" and ", id = "s3"),
				sk.link("a link here", Msg.Open, data = 7, id = "l"),
				sk.span(" end.", id = "s4"),
			}),
		}))
		sk.update(twin)
		for id in ([]string{"s1", "s2", "l", "s4"}) {
			got, want := r_of(ui, id), r_of(twin, id)
			testing.expectf(t, got == want, "%s: #%s is at %v, %v in a fresh UI", prop, id, got, want)
		}
		l := r_of(twin, "l")
		hit, ok := sk.node_at(ui, center(l))
		testing.expectf(t, ok && hit == sk.find(ui, "l"), "%s: the link is not hit where it shows", prop)
		sk.destroy(ui)
		sk.destroy(twin)
	}
}

// Hiding (or showing) a span takes its text out of its paragraph's: a
// selection over that text goes, so nothing half-a-character is copied.
@(test)
hiding_a_span_drops_the_selection :: proc(t: ^testing.T) {
	ui := new_ui(`.gone { display: none }`, {300, 100})
	defer sk.destroy(ui)
	p := sk.mount(ui, sk.para(id = "p", children = {sk.span("a", id = "a"), sk.span("é", id = "e")}))
	sk.update(ui)
	r := sk.rect(ui, p)
	sk.pointer_down(ui, {r.x + 1, r.y + r.h / 2}, 3) // select all
	sk.pointer_up(ui, {r.x + 1, r.y + r.h / 2})
	ui.nodes[p.index].anchor, ui.nodes[p.index].caret = 0, 1 // just "a"
	sk.key_down(ui, .C, {sk.PRIMARY_MOD})
	testing.expect_value(t, ui.clipboard, "a")
	for hide in ([]bool{true, false}) {
		sk.set_class(ui, sk.find(ui, "a"), "gone", hide)
		sk.update(ui)
		sk.key_down(ui, .C, {sk.PRIMARY_MOD}) // nothing selected: the clipboard keeps "a"
		testing.expectf(t, ui.clipboard == "a", "hidden %v: copied %q", hide, ui.clipboard)
	}
}

// A selection across many spans repaints its text in ::selection's color
// in every span, once per stretch of the line (not once per span).
@(test)
selection_recolors_every_span :: proc(t: ^testing.T) {
	ui := new_ui(`:root { background: #ffffff } #p { white-space: nowrap; color: #000000; font-size: 20px } .s:nth-child(odd) { font-weight: 700 } #p::selection { color: #ff0000; background-color: transparent }`, {600, 100})
	defer sk.destroy(ui)
	kids := make([dynamic]sk.Desc, context.temp_allocator)
	for k in 0 ..< 12 do append(&kids, sk.span(fmt.tprintf("w%d ", k), class = "s", id = fmt.tprintf("s%d", k)))
	p := sk.mount(ui, sk.para(id = "p", children = kids[:]))
	sk.update(ui)
	r := sk.rect(ui, p)
	sk.pointer_down(ui, {r.x + 1, r.y + r.h / 2}, 3)
	sk.pointer_up(ui, {r.x + 1, r.y + r.h / 2})
	canvas := sk.render(ui)
	defer raster.destroy_canvas(&canvas)
	for k in 0 ..< 12 {
		b := sk.rect(ui, sk.find(ui, fmt.tprintf("s%d", k)))
		red, black := 0, 0
		for y in int(b.y) ..< int(b.y + b.h) do for x in int(b.x) ..< int(b.x + b.w) {
			px := canvas.pixels[y * canvas.w + x]
			if px.r > 200 && px.g < 80 do red += 1
			if px.r < 60 && px.g < 60 && px.b < 60 do black += 1
		}
		testing.expectf(t, red > 5 && black == 0, "span %d: %d red, %d black px", k, red, black)
	}
}

// A span's box edges are not lost at a '\n' (browsers keep a box's edge with
// the forced break next to it): one ending right after the '\n' ends on its
// line, its padding after its text there; one starting at the '\n' starts
// there, an empty box with its padding at the line's end. A box edge after
// spaces at a wrap takes room though the spaces hang: the line breaks
// before the word it would not fit with, and min-content counts it.
@(test)
spans_box_edges_at_breaks :: proc(t: ^testing.T) {
	ui := new_ui(CSS + `
.end { background: #ff0000; padding-right: 30px }
.start { background: #ff0000; padding-left: 30px }
#w { width: 70px }
.min { display: grid; grid-template-columns: min-content }
`, {400, 400})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.para(id = "p", children = {sk.span("ab\n", id = "e", class = "end"), sk.span("cd", id = "after")}),
		sk.para(id = "q", children = {sk.span("ab", id = "before"), sk.span("\ncd", id = "s", class = "start")}),
		sk.para(id = "w", children = {sk.span("x aaaa ", id = "pad", class = "end"), sk.span("bbbb", id = "next")}),
		sk.col(class = "min", children = {sk.para(id = "m", children = {sk.span("x aaaa ", class = "end"), sk.span("bbbb")})}),
	}))
	sk.update(ui)
	c := sk.render(ui)
	defer raster.destroy_canvas(&c)
	red_to :: proc(c: ^raster.Canvas, r: sk.Rect) -> int {
		x1 := -1
		for y in int(r.y) ..< int(r.y + r.h) do for x in int(r.x) ..< int(r.x + r.w) {
			p := raster.pixel(c, x, y)
			if p.r > 200 && p.g < 80 && p.b < 80 do x1 = max(x1, x)
		}
		return x1
	}
	// "ab" then its padding on the first line; "cd" starts the second.
	e, after, p := r_of(ui, "e"), r_of(ui, "after"), r_of(ui, "p")
	ab := r_of(ui, "before").w
	testing.expectf(t, abs(e.w - (ab + 30)) < 0.5 && e.h <= 20, "the box ends on the first line: %v (ab %v)", e, ab)
	testing.expectf(t, abs(red_to(&c, {p.x, p.y, 200, 20}) - int(p.x + ab + 29)) <= 1, "its padding painted after ab")
	testing.expectf(t, abs(after.x - p.x) < 0.5 && after.y >= p.y + 19, "cd starts the second line: %v", after)
	// An empty box with its padding after "ab"; "cd" from the line's start.
	q, s := r_of(ui, "q"), r_of(ui, "s")
	testing.expectf(t, abs(red_to(&c, {q.x, q.y, 200, 20}) - int(q.x + ab + 29)) <= 1, "the box's start after ab: red to %d", red_to(&c, {q.x, q.y, 200, 20}))
	testing.expectf(t, s.y < q.y + 1 && s.h > 30, "the box on both lines: %v", s)
	// "x aaaa" fits 70px, not with the 30px after "aaaa ": "x " | "aaaa " | "bbbb".
	w, pad := r_of(ui, "w"), r_of(ui, "pad")
	testing.expectf(t, abs(w.h - 60) < 0.5, "three lines: %v", w.h)
	testing.expectf(t, pad.x + pad.w <= w.x + w.w + 0.5, "the padding within the paragraph: %v in %v", pad, w)
	testing.expectf(t, r_of(ui, "m").w >= r_of(ui, "next").w + 25, "min-content counts the padding: %v", r_of(ui, "m").w)
}

// A paragraph's spans paint a line at a time, as browsers paint line
// boxes: its boxes, then its text shadows, then its text. With line-height
// under the font's height, the second line's box covers the first line's
// descenders (the first line has fewer black pixels than alone); within a
// line, the second span's shadow (drawn over the first span) stays under
// the first span's text (its black pixels as without shadows).
@(test)
spans_paint_line_by_line :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start; background: #ffffff; color: #000000; font-size: 20px; line-height: 14px; gap: 20px }
.p { width: 60px }
.bg { background: #ff0000 }
.sh { text-shadow: -16px 0 #00ff00 }
`, {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.para(id = "two", class = "p", children = {sk.span("gggg gggg", class = "bg")}),
		sk.para(id = "one", class = "p", children = {sk.span("gggg", class = "bg")}),
		sk.para(children = {sk.span("gg", id = "first"), sk.span("gg", class = "sh")}),
		sk.para(children = {sk.span("gg", id = "plain"), sk.span("gg")}),
	}))
	c := sk.render(ui)
	defer raster.destroy_canvas(&c)
	// Black pixels (glyphs' insides: their edges blend with what is under
	// them) in the first 14 px rows of `r`.
	black :: proc(c: ^raster.Canvas, r: sk.Rect) -> int {
		n := 0
		for y in int(r.y) ..< int(r.y + 14) do for x in int(r.x) ..< int(r.x + r.w) {
			p := raster.pixel(c, x, y)
			if p.r < 10 && p.g < 10 && p.b < 10 do n += 1
		}
		return n
	}
	two, one := r_of(ui, "two"), r_of(ui, "one")
	testing.expectf(t, abs(two.h - 28) < 0.5 && abs(one.h - 14) < 0.5, "two lines, one line: %v %v", two.h, one.h)
	n2, n1 := black(&c, two), black(&c, one)
	testing.expectf(t, n1 > 0 && n2 * 10 < n1 * 9, "the second line's box over the first line's descenders: %d vs %d black pixels", n2, n1)
	first, plain := r_of(ui, "first"), r_of(ui, "plain")
	nf, np := black(&c, first), black(&c, plain)
	testing.expectf(t, np > 0 && abs(nf - np) * 50 <= np, "the first span's text over the second's shadow: %d vs %d black pixels", nf, np)
}

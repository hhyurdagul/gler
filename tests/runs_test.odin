package gler_tests

import "core:testing"
import "../gler"
import raster "../gler/raster"

// Inline runs (a text node's ::before/::after): box edges, clamp, ellipsis,
// hyphens, right-to-left order, vertical sides and culling.

@(private = "file")
Pixel_Test :: proc(p: [4]u8) -> bool

@(private = "file")
dark :: proc(p: [4]u8) -> bool {return p.r < 128 && p.g < 128 && p.b < 128}
@(private = "file")
red :: proc(p: [4]u8) -> bool {return p.r > 200 && p.g < 80 && p.b < 80}
@(private = "file")
green :: proc(p: [4]u8) -> bool {return p.g > 200 && p.r < 80 && p.b < 80}
@(private = "file")
yellow :: proc(p: [4]u8) -> bool {return p.r > 200 && p.g > 200 && p.b < 80}

// The bounds of the pixels within `r` that pass `want` (x1, y1 inclusive;
// x0 = -1 when none).
@(private = "file")
pixel_box :: proc(c: ^raster.Canvas, r: gler.Rect, want: Pixel_Test) -> (x0, y0, x1, y1: int) {
	x0, y0, x1, y1 = -1, -1, -1, -1
	for y in max(int(r.y), 0) ..< min(int(r.y + r.h), c.h) do for x in max(int(r.x), 0) ..< min(int(r.x + r.w), c.w) {
		if !want(raster.pixel(c, x, y)) do continue
		if x0 < 0 || x < x0 do x0 = x
		if y0 < 0 do y0 = y
		x1, y1 = max(x1, x), y
	}
	return
}

@(private = "file")
node_rect :: proc(ui: ^gler.UI, id: string) -> gler.Rect {return gler.rect(ui, gler.find(ui, id))}

// A box's inline-start edge takes room on the line it starts (wrapping and
// alignment count it), and an empty box paints where its edges put it.
@(test)
runs_box_edges_take_room :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start; font-size: 16px; line-height: 20px; color: #000000; background: #ffffff }
.max { display: grid; grid-template-columns: max-content }
#lead::before { content: ""; padding-left: 40px }
#trail::after { content: ""; padding-right: 40px }
#right { width: 120px; text-align: right }
#right::before { content: "X"; padding-left: 40px }
#empty::before { content: ""; padding: 0 20px; background: #ff0000 }
`, {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.col(class = "max", children = {gler.text("hello", id = "lead")}),
		gler.col(class = "max", children = {gler.text("hello", id = "trail")}),
		gler.text("hello world", id = "right"),
		gler.text("hello", id = "empty"),
	}))
	gler.update(ui)
	lead, trail := node_rect(ui, "lead"), node_rect(ui, "trail")
	testing.expectf(t, abs(lead.w - trail.w) < 0.01, "a leading edge counts as a trailing one: %v vs %v", lead.w, trail.w)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	right := node_rect(ui, "right")
	_, _, ink_end, _ := pixel_box(&c, {right.x, right.y, 200, right.h}, dark)
	testing.expectf(t, ink_end >= 0 && ink_end < int(right.x + right.w), "right-aligned line within its box: ink to %d, box to %v", ink_end, right.x + right.w)
	// The empty box's background covers its padding from the line's start;
	// the text starts after it.
	empty := node_rect(ui, "empty")
	rx0, _, rx1, _ := pixel_box(&c, empty, red)
	testing.expectf(t, rx0 == int(empty.x) && abs(rx1 - int(empty.x) - 39) <= 1, "empty box at %d..%d of %v", rx0, rx1, empty.x)
	tx0, _, _, _ := pixel_box(&c, empty, dark)
	testing.expectf(t, tx0 >= int(empty.x) + 40, "text after the box: %d", tx0)
}

// line-clamp's "…", text-overflow's "…" and the hyphen of a hyphenated line
// show with runs as without.
@(test)
runs_clamp_ellipsis_and_hyphen :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start; font-size: 16px; line-height: 20px; color: #000000; background: #ffffff }
.n { width: 60px }
.clamp { line-clamp: 1 }
.cut { overflow: hidden; text-overflow: ellipsis; white-space: pre }
.g::before { content: "" }
`, {400, 400})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.text("abc def ghi", id = "clamp", class = "n clamp"),
		gler.text("abc def ghi", id = "clamp_g", class = "n clamp g"),
		gler.text("abcdefghijkl", id = "cut", class = "n cut"),
		gler.text("abcdefghijkl", id = "cut_g", class = "n cut g"),
		gler.text("extra\u00ADordinary", id = "hyph", class = "n"),
		gler.text("extra\u00ADordinary", id = "hyph_g", class = "n g"),
	}))
	gler.update(ui)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	// The first line's ink, column by column: equal with and without.
	same_ink :: proc(c: ^raster.Canvas, a, b: gler.Rect) -> bool {
		for y in 0 ..< 20 do for x in 0 ..< 100 {
			if dark(raster.pixel(c, int(a.x) + x, int(a.y) + y)) != dark(raster.pixel(c, int(b.x) + x, int(b.y) + y)) do return false
		}
		return true
	}
	for id in ([][2]string{{"clamp", "clamp_g"}, {"cut", "cut_g"}, {"hyph", "hyph_g"}}) {
		testing.expectf(t, same_ink(&c, node_rect(ui, id[0]), node_rect(ui, id[1])), "%s: the first line shows as without ::before", id[0])
	}
}

// In a right-to-left paragraph the ::before box shows at the right (its
// inline start); the highlight covers the node's own text where it shows
// and hit testing agrees with both.
@(test)
runs_right_to_left :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start; font-size: 20px; line-height: 24px; color: #000000; background: #ffffff }
#t { width: 300px; direction: rtl; user-select: text }
#t::before { content: "XX"; color: #ff0000 }
#t::selection { background-color: #00ff00 }
`, {400, 300})
	defer gler.destroy(ui)
	HEBREW :: "\u05D0\u05D1\u05D2\u05D3\u05D4"
	gler.mount(ui, gler.col(id = "root", children = {gler.text(HEBREW, id = "t")}))
	node := gler.find(ui, "t")
	gler.update(ui)
	// A click makes the node the selection's, then select all of it.
	gler.pointer_down(ui, {node_rect(ui, "t").x + 5, node_rect(ui, "t").y + 5})
	gler.pointer_up(ui, {node_rect(ui, "t").x + 5, node_rect(ui, "t").y + 5})
	gler.set_selection(ui, node, 0, len(HEBREW))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	r := node_rect(ui, "t")
	rx0, _, rx1, _ := pixel_box(&c, r, red)
	hx0, _, hx1, _ := pixel_box(&c, r, green)
	testing.expectf(t, rx0 >= 0 && hx0 >= 0, "red %d..%d, highlight %d..%d", rx0, rx1, hx0, hx1)
	testing.expectf(t, rx1 >= int(r.x + r.w) - 2, "::before at the right end: %d..%d of %v", rx0, rx1, r.x + r.w)
	testing.expectf(t, hx1 < rx0, "own text left of ::before: highlight %d..%d, red %d..%d", hx0, hx1, rx0, rx1)
	click :: proc(ui: ^gler.UI, node: gler.Node, x, y: f32) -> int {
		gler.pointer_down(ui, {x, y})
		gler.pointer_up(ui, {x, y})
		_, caret := gler.selection(ui, node)
		return caret
	}
	// The Hebrew starts at its right end, next to the ::before.
	y := r.y + r.h / 2
	testing.expect_value(t, click(ui, node, f32(hx1) - 1, y), 0)
	testing.expect_value(t, click(ui, node, f32(hx0) + 1, y), len(HEBREW))
	testing.expect_value(t, click(ui, node, f32(rx1), y), 0)
}

// In vertical text a run's inline sides are its top and bottom: its
// border-top caps the box across the line, its padding-left (a block side
// in vertical-rl) widens the box to the left.
@(test)
runs_vertical_sides :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start; background: #ffffff; padding-left: 100px }
#v { writing-mode: vertical-rl; height: 200px; font-size: 16px; line-height: 20px; color: #000000 }
#t::before { content: "AB"; border-top: 4px solid #ff0000; padding-left: 30px; background: #ffff00 }
`, {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.col(id = "v", children = {gler.text("cd", id = "t")})}))
	gler.update(ui)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	rx0, ry0, rx1, ry1 := pixel_box(&c, {0, 0, 400, 300}, red)
	yx0, yy0, yx1, yy1 := pixel_box(&c, {0, 0, 400, 300}, yellow)
	testing.expectf(t, rx0 >= 0 && ry1 - ry0 <= 4 && rx1 - rx0 >= 40, "border-top across the box: %d,%d..%d,%d", rx0, ry0, rx1, ry1)
	testing.expectf(t, yx0 >= 0 && yy0 > ry1 - 2 && yx1 - yx0 >= 40, "the box below its border, padding-left widening it: %d,%d..%d,%d", yx0, yy0, yx1, yy1)
	// "AB" sits at the box's right: the padding is on its left.
	dx0, _, _, _ := pixel_box(&c, {f32(yx0), f32(yy0), f32(yx1 - yx0 + 1), f32(yy1 - yy0 + 1)}, dark)
	testing.expectf(t, dx0 >= yx0 + 25, "glyphs from %d, box from %d", dx0, yx0)
}

// A run's text shadow counts in the node's ink: a node above the window
// whose ::before shadow falls inside it still paints that shadow.
@(test)
runs_shadow_is_ink :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { background: #ffffff }
#s { position: absolute; left: 10px; top: -40px; font-size: 16px; line-height: 20px; color: #000000 }
#s::before { content: "XX"; text-shadow: 0 60px #ff0000 }
`, {200, 100})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.text("ab", id = "s")}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	x0, _, _, _ := pixel_box(&c, {0, 0, 200, 100}, red)
	testing.expectf(t, x0 >= 0, "the shadow paints")
}

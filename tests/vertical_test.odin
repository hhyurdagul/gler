package skald_tests

import "core:testing"
import sk "../skald"
import raster "../skald/raster"

@(private = "file")
VERTICAL_CSS :: `
#root { width: 720px; height: 300px; background: #ffffff }
.t { position: absolute; font-size: 15px; line-height: 20px; color: #000000; background: #e8eef8 }
#lr { left: 120px; top: 10px; height: 120px; writing-mode: vertical-lr }
#rl { left: 10px; top: 10px; height: 120px; writing-mode: vertical-rl }
#srl { left: 230px; top: 10px; height: 150px; writing-mode: sideways-rl }
#slr { left: 280px; top: 10px; height: 150px; writing-mode: sideways-lr }
#up { left: 330px; top: 10px; height: 200px; writing-mode: vertical-rl; text-orientation: upright }
#blk { position: absolute; left: 400px; top: 10px; height: 150px; writing-mode: vertical-rl; background: #f0e0e0; display: flex; flex-direction: column; gap: 6px; padding: 4px }
.b1 { width: 40px; height: 30px; background: #c03030 }
.b2 { width: 20px; height: 60px; background: #3030c0 }
.b3 { height: 50px; background: #30a030; font-size: 15px; line-height: 20px }
`

@(private = "file")
mount_vertical :: proc(ui: ^sk.UI) {
	sk.mount(ui, sk.col(id = "root", children = {
		sk.text("Vertical left to right lines wrap here", id = "lr", class = "t"),
		sk.text("Vertical left to right lines wrap here", id = "rl", class = "t"),
		sk.text("Sideways right", id = "srl", class = "t"),
		sk.text("Sideways left", id = "slr", class = "t"),
		sk.text("ABC 123", id = "up", class = "t"),
		sk.col(id = "blk", children = {
			sk.col(class = "b1", id = "b1"),
			sk.col(class = "b2", id = "b2"),
			sk.text("Block", class = "b3", id = "b3"),
		}),
	}))
	sk.update(ui)
}

// Boxes in vertical writing modes, against Chromium's for the same page:
// lines stack across (a column of three wrapped lines is 60px wide), a
// vertical-rl column's blocks run right to left, inline sizes run down.
@(test)
vertical_writing_lays_out_like_chromium :: proc(t: ^testing.T) {
	ui := new_ui(VERTICAL_CSS, {720, 300})
	defer sk.destroy(ui)
	mount_vertical(ui)
	testing.expect_value(t, len(sk.style_errors(ui)), 0)
	want := []struct {
		id:   string,
		rect: sk.Rect,
	} {
		{"lr", {120, 10, 60, 120}},
		{"rl", {10, 10, 60, 120}},
		{"srl", {230, 10, 20, 150}},
		{"slr", {280, 10, 20, 150}},
		{"up", {330, 10, 20, 200}},
		{"blk", {400, 10, 100, 150}}, // Chromium: 158 (content-box; Skald sizes are border-box)
		{"b1", {456, 14, 40, 30}},
		{"b2", {430, 14, 20, 60}},
		{"b3", {404, 14, 20, 50}},
	}
	for w in want do testing.expectf(t, sk.rect(ui, sk.find(ui, w.id)) == w.rect, "%s: %v, want %v", w.id, sk.rect(ui, sk.find(ui, w.id)), w.rect)
}

// Turned and upright glyphs, and selection in vertical text: dragging down
// the first (rightmost, vertical-rl) line selects its start, highlighted
// there.
@(test)
vertical_text_paints_and_selects :: proc(t: ^testing.T) {
	ui := new_ui(VERTICAL_CSS, {720, 300})
	defer sk.destroy(ui)
	mount_vertical(ui)
	c := sk.render(ui)
	ink :: proc(c: ^raster.Canvas, r: sk.Rect) -> (w, h: int) {
		x0, y0, x1, y1 := 1 << 20, 1 << 20, -1, -1
		for y in int(r.y) ..< int(r.y + r.h) do for x in int(r.x) ..< int(r.x + r.w) do if raster.pixel(c, x, y).r < 128 {
			x0, y0, x1, y1 = min(x0, x), min(y0, y), max(x1, x), max(y1, y)
		}
		return x1 - x0 + 1, y1 - y0 + 1
	}
	// A turned line is tall and thin; upright letters stack 19px apart
	// (Inter's ascent and descent at 15px, rounded), their ink spanning
	// what Chromium's does.
	w, h := ink(&c, sk.rect(ui, sk.find(ui, "srl")))
	testing.expectf(t, h > 80 && w <= 16, "sideways ink %dx%d", w, h)
	w, h = ink(&c, sk.rect(ui, sk.find(ui, "up")))
	testing.expectf(t, w <= 12 && h == 125, "upright ink %dx%d", w, h) // Chromium: ink rows 14..138
	raster.destroy_canvas(&c)

	rl := sk.find(ui, "rl")
	sk.pointer_down(ui, {62, 12})
	sk.pointer_move(ui, {62, 70})
	sk.pointer_up(ui, {62, 70})
	caret, anchor := sk.selection(ui, rl)
	testing.expectf(t, anchor == 0 && caret > 2 && caret < 15, "selection %d..%d", anchor, caret)
	c = sk.render(ui)
	defer raster.destroy_canvas(&c)
	tinted :: proc(c: ^raster.Canvas, x0, x1, y0, y1: int) -> bool {
		for y in y0 ..< y1 do for x in x0 ..< x1 {
			p := raster.pixel(c, x, y)
			if int(p.b) - int(p.r) > 30 && p.r > 128 do return true
		}
		return false
	}
	testing.expect(t, tinted(&c, 50, 70, 15, 60), "highlight in the first (rightmost) line")
	testing.expect(t, !tinted(&c, 10, 50, 15, 60), "no highlight in the other lines")
}

// A vertical box filling the window's width: its blocks stack from the
// right; with height auto its inline size fits its content (CSS orthogonal
// flows, as Chromium).
@(test)
vertical_box_stacks_blocks_from_the_right :: proc(t: ^testing.T) {
	ui := new_ui(`#root { writing-mode: vertical-rl; align-items: start; font-size: 15px; line-height: 20px }`, {300, 200})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.text("One", id = "a"), sk.text("Two", id = "b")}))
	sk.update(ui)
	a, b := sk.rect(ui, sk.find(ui, "a")), sk.rect(ui, sk.find(ui, "b"))
	testing.expectf(t, a.x == 280 && a.y == 0 && a.w == 20 && a.h > 20 && a.h < 40, "a %v", a)
	testing.expectf(t, b.x == 260 && b.y == 0 && b.w == 20, "b %v", b)
	r := sk.rect(ui, sk.find(ui, "root"))
	testing.expectf(t, r.w == 300 && r.h == max(a.h, b.h), "root %v", r)
}

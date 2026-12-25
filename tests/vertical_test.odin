package gler_tests

import "core:strings"
import "core:testing"
import "../gler"
import raster "../gler/raster"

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
mount_vertical :: proc(ui: ^gler.UI) {
	gler.mount(ui, gler.col(id = "root", children = {
		gler.text("Vertical left to right lines wrap here", id = "lr", class = "t"),
		gler.text("Vertical left to right lines wrap here", id = "rl", class = "t"),
		gler.text("Sideways right", id = "srl", class = "t"),
		gler.text("Sideways left", id = "slr", class = "t"),
		gler.text("ABC 123", id = "up", class = "t"),
		gler.col(id = "blk", children = {
			gler.col(class = "b1", id = "b1"),
			gler.col(class = "b2", id = "b2"),
			gler.text("Block", class = "b3", id = "b3"),
		}),
	}))
	gler.update(ui)
}

// Boxes in vertical writing modes, against Chromium's for the same page:
// lines stack across (a column of three wrapped lines is 60px wide), a
// vertical-rl column's blocks run right to left, inline sizes run down.
@(test)
vertical_writing_lays_out_like_chromium :: proc(t: ^testing.T) {
	ui := new_ui(VERTICAL_CSS, {720, 300})
	defer gler.destroy(ui)
	mount_vertical(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	want := []struct {
		id:   string,
		rect: gler.Rect,
	} {
		{"lr", {120, 10, 60, 120}},
		{"rl", {10, 10, 60, 120}},
		{"srl", {230, 10, 20, 150}},
		{"slr", {280, 10, 20, 150}},
		{"up", {330, 10, 20, 200}},
		{"blk", {400, 10, 100, 150}}, // Chromium: 158 (content-box; Gler sizes are border-box)
		{"b1", {456, 14, 40, 30}},
		{"b2", {430, 14, 20, 60}},
		{"b3", {404, 14, 20, 50}},
	}
	for w in want do testing.expectf(t, gler.rect(ui, gler.find(ui, w.id)) == w.rect, "%s: %v, want %v", w.id, gler.rect(ui, gler.find(ui, w.id)), w.rect)
}

// Turned and upright glyphs, and selection in vertical text: dragging down
// the first (rightmost, vertical-rl) line selects its start, highlighted
// there.
@(test)
vertical_text_paints_and_selects :: proc(t: ^testing.T) {
	ui := new_ui(VERTICAL_CSS, {720, 300})
	defer gler.destroy(ui)
	mount_vertical(ui)
	c := gler.render(ui)
	ink :: proc(c: ^raster.Canvas, r: gler.Rect) -> (w, h: int) {
		x0, y0, x1, y1 := 1 << 20, 1 << 20, -1, -1
		for y in int(r.y) ..< int(r.y + r.h) do for x in int(r.x) ..< int(r.x + r.w) do if raster.pixel(c, x, y).r < 128 {
			x0, y0, x1, y1 = min(x0, x), min(y0, y), max(x1, x), max(y1, y)
		}
		return x1 - x0 + 1, y1 - y0 + 1
	}
	// A turned line is tall and thin; upright letters stack 19px apart
	// (Inter's ascent and descent at 15px, rounded), their ink spanning
	// what Chromium's does.
	w, h := ink(&c, gler.rect(ui, gler.find(ui, "srl")))
	testing.expectf(t, h > 80 && w <= 16, "sideways ink %dx%d", w, h)
	w, h = ink(&c, gler.rect(ui, gler.find(ui, "up")))
	testing.expectf(t, w <= 12 && h == 125, "upright ink %dx%d", w, h) // Chromium: ink rows 14..138
	raster.destroy_canvas(&c)

	rl := gler.find(ui, "rl")
	gler.pointer_down(ui, {62, 12})
	gler.pointer_move(ui, {62, 70})
	gler.pointer_up(ui, {62, 70})
	anchor, caret := gler.selection(ui, rl)
	testing.expectf(t, anchor == 0 && caret > 2 && caret < 15, "selection %d..%d", anchor, caret)
	c = gler.render(ui)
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
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.text("One", id = "a"), gler.text("Two", id = "b")}))
	gler.update(ui)
	a, b := gler.rect(ui, gler.find(ui, "a")), gler.rect(ui, gler.find(ui, "b"))
	testing.expectf(t, a.x == 280 && a.y == 0 && a.w == 20 && a.h > 20 && a.h < 40, "a %v", a)
	testing.expectf(t, b.x == 260 && b.y == 0 && b.w == 20, "b %v", b)
	r := gler.rect(ui, gler.find(ui, "root"))
	testing.expectf(t, r.w == 300 && r.h == max(a.h, b.h), "root %v", r)
}

// A w x h PNG, one color.
@(private = "file")
solid_png :: proc(w, h: int) -> []byte {
	c := raster.make_canvas(w, h, {0, 0, 255, 255}, context.temp_allocator)
	data, ok := raster.encode_png(&c, context.temp_allocator)
	assert(ok)
	return data
}

// Bounds of the pixels in `r` that `match` picks.
@(private = "file")
ink_bounds :: proc(c: ^raster.Canvas, r: gler.Rect, match: proc(p: [4]u8) -> bool) -> (x0, y0, x1, y1: int) {
	x0, y0, x1, y1 = 1 << 20, 1 << 20, -1, -1
	for y in max(int(r.y), 0) ..< min(int(r.y + r.h), c.h) do for x in max(int(r.x), 0) ..< min(int(r.x + r.w), c.w) do if match(raster.pixel(c, x, y)) {
		x0, y0, x1, y1 = min(x0, x), min(y0, y), max(x1, x), max(y1, y)
	}
	return
}

@(private = "file")
dark :: proc(p: [4]u8) -> bool {return p.r < 100 && p.g < 100 && p.b < 100}

@(private = "file")
reddish :: proc(p: [4]u8) -> bool {return p.r > 160 && p.g < 120 && p.b < 120}

// An image keeps its natural width and height in a vertical box.
@(test)
vertical_image_keeps_its_natural_size :: proc(t: ^testing.T) {
	ui := new_ui(`
#v { writing-mode: vertical-rl; align-items: start }
#scaled { width: 80px }
`, {400, 300})
	defer gler.destroy(ui)
	testing.expect_value(t, gler.add_image(ui, "pic", solid_png(40, 20)), "")
	gler.mount(ui, gler.col(id = "v", children = {gler.image("pic", id = "natural"), gler.image("pic", id = "scaled")}))
	gler.update(ui)
	n, s := gler.rect(ui, gler.find(ui, "natural")), gler.rect(ui, gler.find(ui, "scaled"))
	testing.expectf(t, n.w == 40 && n.h == 20, "natural %v", n)
	testing.expectf(t, s.w == 80 && s.h == 40, "scaled %v", s)
}

// A vertical box's inline size follows its containing block's definite
// height (a % height, a stretching row) and its min-height, so its text
// stays inside it (CSS orthogonal flows).
@(test)
vertical_box_sizes_at_its_containing_blocks_height :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { flex-direction: row; align-items: start; height: 300px; font-size: 15px; line-height: 20px }
.v { writing-mode: vertical-rl; background: #e0e0e0 }
#half { height: 50% }
#row { height: 100px; flex-direction: row }
#tall { min-height: 500px }
`, {600, 300})
	defer gler.destroy(ui)
	TEXT :: "Some words that wrap into a few vertical lines here"
	gler.mount(ui, gler.row(id = "root", children = {
		gler.col(id = "half", class = "v", children = {gler.text(TEXT, id = "half-t")}),
		gler.row(id = "row", children = {gler.col(id = "in-row", class = "v", children = {gler.text(TEXT, id = "row-t")})}),
		gler.col(id = "tall", class = "v", children = {gler.text(TEXT, id = "tall-t")}),
	}))
	gler.update(ui)
	for id in ([]string{"half", "in-row", "tall"}) {
		box := gler.rect(ui, gler.find(ui, id))
		txt := gler.rect(ui, gler.find(ui, gler.node_id(ui, gler.children(ui, gler.find(ui, id))[0])))
		testing.expectf(t, txt.x == box.x && txt.w == box.w && txt.y == box.y && txt.h <= box.h, "%s: box %v, text %v", id, box, txt)
	}
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "half")).h, 150)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "in-row")).h, 100)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "tall")).h, 500)
}

// Percentage paddings of a vertical box are of its parent's width, as
// fixed ones.
@(test)
vertical_box_keeps_its_percent_padding :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { width: 400px; align-items: start; font-size: 15px; line-height: 20px }
.v { writing-mode: vertical-rl; width: 200px; height: 150px }
#pct { padding: 10% }
#px { padding: 40px }
`, {400, 400})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.col(id = "pct", class = "v", children = {gler.text("Text", id = "a")}),
		gler.col(id = "px", class = "v", children = {gler.text("Text", id = "b")}),
	}))
	gler.update(ui)
	a, b := gler.rect(ui, gler.find(ui, "a")), gler.rect(ui, gler.find(ui, "b"))
	pa, pb := gler.rect(ui, gler.find(ui, "pct")), gler.rect(ui, gler.find(ui, "px"))
	testing.expectf(t, a.x - pa.x == b.x - pb.x && a.y - pa.y == b.y - pb.y && a.w == b.w && a.h == b.h, "10%%: %v in %v; 40px: %v in %v", a, pa, b, pb)
	testing.expect_value(t, a.y - pa.y, 40)
}

// A vertical box sizes alike in every layout: the room it fits its inline
// size in leaves its percentage margins out (as intrinsic sizes do), rather
// than taking them as the layout before resolved them.
@(test)
vertical_box_sizes_alike_in_every_layout :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { width: 400px; height: 300px; align-items: start; font-size: 15px; line-height: 20px }
#v { writing-mode: vertical-rl; margin-top: 40% }
`, {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.col(id = "v", children = {gler.text("Some words that wrap into a few vertical lines here")}),
		gler.text("a", id = "other"),
	}))
	gler.update(ui)
	first := gler.rect(ui, gler.find(ui, "v"))
	testing.expect_value(t, first.y, 160)
	gler.set_text(ui, gler.find(ui, "other"), "b") // lays the tree out again
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "v")), first)
}

// A text shadow's offset is the window's in every vertical mode: a shadow
// 12px to the left of vertical-lr text lands there.
@(test)
vertical_lr_text_shadow_lands_at_its_offset :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { background: #ffffff }
.t { position: absolute; top: 20px; height: 120px; font-size: 15px; line-height: 20px; color: #000000; text-shadow: -12px 0 0 #ff0000 }
#lr { left: 100px; writing-mode: vertical-lr }
#rl { left: 200px; writing-mode: vertical-rl }
`, {300, 200})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.text("Shadow", id = "lr", class = "t"), gler.text("Shadow", id = "rl", class = "t")}))
	gler.update(ui)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	for id in ([]string{"lr", "rl"}) {
		r := gler.rect(ui, gler.find(ui, id))
		area := gler.Rect{r.x - 40, r.y, r.w + 80, r.h}
		tx0, _, tx1, _ := ink_bounds(&c, area, dark)
		sx0, _, _, _ := ink_bounds(&c, area, reddish)
		testing.expectf(t, tx1 >= 0 && abs(sx0 - (tx0 - 12)) <= 1, "%s: text ink x %d..%d, shadow from %d", id, tx0, tx1, sx0)
	}
}

// A vertical input's line is centered across it in both directions.
@(test)
vertical_input_text_is_centered :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { background: #ffffff }
input { position: absolute; top: 20px; width: 80px; height: 200px; padding: 0; border: 0; font-size: 15px; line-height: 20px; color: #000000 }
#lr { left: 20px; writing-mode: vertical-lr }
#rl { left: 120px; writing-mode: vertical-rl }
`, {300, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.input(id = "lr", value = "Hello"), gler.input(id = "rl", value = "Hello")}))
	gler.update(ui)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	for id in ([]string{"lr", "rl"}) {
		r := gler.rect(ui, gler.find(ui, id))
		x0, _, x1, _ := ink_bounds(&c, {r.x + 2, r.y + 2, r.w - 4, r.h - 4}, dark)
		mid := f32(x0 + x1 + 1) / 2
		testing.expectf(t, x1 >= 0 && abs(mid - (r.x + r.w / 2)) <= 4, "%s: ink x %d..%d in %v", id, x0, x1, r)
	}
}

// Arrow keys move a vertical field's caret as they point: up and down
// along the line, left and right across lines (vertical-rl: left is the
// next line).
@(test)
vertical_field_arrow_keys :: proc(t: ^testing.T) {
	ui := new_ui(`
textarea, input { writing-mode: vertical-rl; font-size: 15px; line-height: 20px }
textarea { width: 100px; height: 200px }
input { width: 40px; height: 200px }
#lr { writing-mode: vertical-lr }
`, {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.row(id = "root", children = {
		gler.textarea(id = "rl", value = "abc\ndef\nghi"),
		gler.textarea(id = "lr", value = "abc\ndef\nghi"),
		gler.input(id = "in", value = "abc"),
	}))
	gler.update(ui)
	steps := []struct {
		key:  gler.Key,
		want: int,
	}{{.Down, 2}, {.Up, 1}, {.Left, 5}, {.Right, 1}}
	rl := gler.find(ui, "rl")
	testing.expect(t, gler.focus(ui, rl))
	gler.set_selection(ui, rl, 1, 1)
	for s in steps {
		gler.key_down(ui, s.key)
		_, caret := gler.selection(ui, rl)
		testing.expectf(t, caret == s.want, "vertical-rl %v: caret %d, want %d", s.key, caret, s.want)
	}
	lr := gler.find(ui, "lr")
	testing.expect(t, gler.focus(ui, lr))
	gler.set_selection(ui, lr, 0, 0)
	gler.key_down(ui, .Down)
	gler.key_down(ui, .Right)
	_, caret := gler.selection(ui, lr)
	testing.expectf(t, caret == 5, "vertical-lr Down, Right: caret %d, want 5", caret)
	in_ := gler.find(ui, "in")
	testing.expect(t, gler.focus(ui, in_))
	gler.set_selection(ui, in_, 0, 0)
	gler.key_down(ui, .Down)
	_, caret = gler.selection(ui, in_)
	testing.expectf(t, caret == 1, "input Down: caret %d, want 1", caret)
}

// A virtual list in a vertical-rl box stacks its rows leftward and
// scrolls (and builds rows) along that axis.
@(test)
vertical_list_scrolls_along_its_rows :: proc(t: ^testing.T) {
	ui := new_ui(`#root { writing-mode: vertical-rl; height: 100% } #log { flex: 1 }`, {300, 300})
	defer gler.destroy(ui)
	log := gler.mount(ui, gler.col(id = "root", children = {gler.list(10_000, 30, id = "log")}))
	log = gler.find(ui, "log")
	gler.update(ui)
	for ev in gler.poll(ui) do if ev.kind == .Fill do gler.add(ui, ev.node, gler.text("Item"))
	clear(&ui.events)
	gler.update(ui)
	first := gler.children(ui, log)[0]
	testing.expect_value(t, gler.rect(ui, first).x, 270)
	// The wheel to the left shows later rows.
	testing.expect(t, gler.pointer_wheel(ui, {150, 150}, {-3000, 0}))
	tree := gler.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, "rows=97-112 scroll=3000,0/299700,0"), "tree:\n%s", tree)
	first = gler.children(ui, log)[0]
	idx, _ := gler.list_row(ui, first)
	testing.expect_value(t, idx, 97)
	testing.expect_value(t, gler.rect(ui, first).x, 270 - 97 * 30 + 3000)
	testing.expect(t, gler.scroll_to_row(ui, log, 0))
	testing.expect_value(t, gler.rect(ui, gler.children(ui, log)[0]).x, 270)
}

// A vertical textarea's text scrolls across, so does its bar: at its
// bottom, starting at the right (vertical-rl), short of the resize grip.
@(test)
vertical_textarea_scrolls_across :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { background: #ffffff }
textarea { position: absolute; left: 50px; top: 20px; writing-mode: vertical-rl; width: 100px; height: 100px; font-size: 15px; line-height: 20px; color: #ffffff; scrollbar-color: #ff0000 #ffffff }
`, {300, 200})
	defer gler.destroy(ui)
	ta := gler.mount(ui, gler.col(id = "root", children = {gler.textarea(id = "ta", value = "1\n2\n3\n4\n5\n6\n7\n8\n9\n10")}))
	ta = gler.find(ui, "ta")
	gler.update(ui)
	r := gler.rect(ui, ta)
	gler.pointer_move(ui, {r.x + 50, r.y + 50})
	thumb :: proc(ui: ^gler.UI, r: gler.Rect) -> (x0, y0, x1, y1: int) {
		c := gler.render(ui)
		defer raster.destroy_canvas(&c)
		return ink_bounds(&c, r, reddish)
	}
	x0, y0, x1, y1 := thumb(ui, r)
	testing.expectf(t, y0 > int(r.y + r.h) - 15 && x1 - x0 > y1 - y0 && x1 > int(r.x + r.w) - 20, "thumb %d,%d..%d,%d in %v", x0, y0, x1, y1, r)
	testing.expect(t, gler.pointer_wheel(ui, {r.x + 50, r.y + 50}, {-40, 0}))
	nx0, _, _, _ := thumb(ui, r)
	testing.expectf(t, nx0 < x0, "thumb moved from x %d to %d", x0, nx0)
}

// aspect-ratio round-trips through a vertical box's layout unchanged.
@(test)
vertical_box_keeps_its_aspect_ratio :: proc(t: ^testing.T) {
	ui := new_ui(`#v { writing-mode: vertical-rl } #b { width: 30px; aspect-ratio: 3 / 13 }`, {300, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "v", children = {gler.col(id = "b")}))
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "b")).aspect_ratio, f32(3) / 13)
}

// resize: block and inline follow the writing mode: block is horizontal
// in a vertical box.
@(test)
vertical_resize_block_is_horizontal :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start }
#box { writing-mode: vertical-rl; width: 100px; height: 60px; overflow: auto; resize: block }
`, {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.col(id = "box")}))
	gler.update(ui)
	box := gler.find(ui, "box")
	testing.expect_value(t, gler.cursor_at(ui, {95, 55}), gler.Cursor.Ew_Resize)
	gler.pointer_down(ui, {95, 55})
	gler.pointer_move(ui, {125, 75})
	gler.pointer_up(ui, {125, 75})
	r := gler.rect(ui, box)
	testing.expect_value(t, [2]f32{r.w, r.h}, [2]f32{130, 60})
}

// An inline box's rounded corner in vertical text lands on the corner the
// box turns it to: the logical top-left one is the window's top-right.
@(test)
vertical_inline_box_radii_turn_with_the_text :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
#t { writing-mode: vertical-rl; width: 100px; height: 100px; font-size: 16px; line-height: 20px; color: #ffffff }
#t::before { content: ""; padding: 20px; background: #ff0000; border-radius: 20px 0 0 0 }
`, {200, 200})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.text("abc", id = "t")}))
	gler.update(ui)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	x0, y0, x1, y1 := ink_bounds(&c, {0, 0, 200, 200}, reddish)
	testing.expect(t, x1 > x0 && y1 > y0, "the box is drawn")
	testing.expect(t, reddish(raster.pixel(&c, x0, y0)), "top-left corner square")
	testing.expect(t, !reddish(raster.pixel(&c, x1, y0)), "top-right corner rounded")
	testing.expect(t, reddish(raster.pixel(&c, x1, y1)), "bottom-right corner square")
}

// A variable list in vertical-rl: rows are as wide as their content, stack
// leftward, and the scroll stays on the first row in view as they are measured.
@(test)
vertical_variable_list_sizes_rows_along_x :: proc(t: ^testing.T) {
	ui := new_ui(`#root { writing-mode: vertical-rl; height: 100% } #log { flex: 1 } .w { width: 40px }`, {300, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.list(1000, 20, id = "log", options = {.Variable})}))
	log := gler.find(ui, "log")
	fill :: proc(ui: ^gler.UI) {
		for ev in gler.poll(ui) do if ev.kind == .Fill do gler.add(ui, ev.node, gler.col(class = "w"))
		clear(&ui.events)
	}
	for _ in 0 ..< 6 {
		gler.update(ui)
		fill(ui)
	}
	gler.update(ui)
	rows := gler.children(ui, log)
	testing.expect(t, len(rows) > 6)
	// Row k's right edge is 40 * k px left of the first row's (the content starts at the right edge).
	first := gler.rect(ui, rows[0])
	testing.expect_value(t, first.w, 40)
	for row, k in rows {
		testing.expect_value(t, gler.rect(ui, row).w, 40)
		testing.expect_value(t, gler.rect(ui, row).x, first.x - 40 * f32(k))
	}
	// Scrolled left, rows farther along come: the first row in view keeps its place.
	testing.expect(t, gler.pointer_wheel(ui, {150, 150}, {-2000, 0}))
	view := gler.rect(ui, log)
	at := func_first_visible_x(ui, log, view)
	for _ in 0 ..< 6 {
		gler.update(ui)
		fill(ui)
	}
	gler.update(ui)
	after := func_first_visible_x(ui, log, view)
	testing.expect_value(t, after.index, at.index)
	testing.expect(t, abs(after.x - at.x) < 0.01, "the row moved")
}

@(private = "file")
First_Visible_X :: struct {
	index: int,
	x:     f32,
}

// The row whose right edge is first at or left of the view's right edge.
@(private = "file")
func_first_visible_x :: proc(ui: ^gler.UI, log: gler.Node, view: gler.Rect) -> First_Visible_X {
	for row in gler.children(ui, log) {
		r := gler.rect(ui, row)
		if r.x + r.w <= view.x + view.w + 0.01 && r.x + r.w > view.x {
			idx, _ := gler.list_row(ui, row)
			return {idx, r.x + r.w - (view.x + view.w)}
		}
	}
	return {-1, 0}
}

// A horizontal-tb box inside a vertical-rl one (an orthogonal flow) is laid
// out, painted, hit tested, scrolled and edited as horizontal writing, at
// its place in the vertical box: its text runs across, a click in its field
// puts the caret where it shows, typing goes in, its scroll container
// scrolls down; the vertical text beside it stays vertical.
@(test)
horizontal_box_inside_a_vertical_one :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
#v { writing-mode: vertical-rl; width: 400px; height: 300px; font-size: 15px; line-height: 20px; color: #000000 }
#h { writing-mode: horizontal-tb; width: 200px }
#in { width: 150px; height: 24px; padding: 2px; border: 0; color: #000000 }
#s { height: 60px; overflow: auto; scrollbar-width: none }
#s > * { flex-shrink: 0; height: 40px }
`, {500, 400})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.col(id = "v", children = {
			gler.col(id = "h", children = {
				gler.text("Words that run across", id = "label"),
				gler.input("Hello", id = "in"),
				gler.col(id = "s", children = {gler.col(id = "a"), gler.col(id = "b"), gler.col(id = "c")}),
			}),
			gler.text("Down", id = "down"),
		}),
	}))
	gler.update(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	r :: proc(ui: ^gler.UI, id: string) -> gler.Rect {return gler.rect(ui, gler.find(ui, id))}
	// Blocks run right to left: the horizontal box first, at the right.
	testing.expect_value(t, r(ui, "h"), gler.Rect{200, 0, 200, 300})
	testing.expect_value(t, r(ui, "label"), gler.Rect{200, 0, 200, 20})
	testing.expect_value(t, r(ui, "in"), gler.Rect{200, 20, 150, 24})
	testing.expect_value(t, r(ui, "s"), gler.Rect{200, 44, 200, 60})
	testing.expect_value(t, r(ui, "a"), gler.Rect{200, 44, 200, 40})
	down := r(ui, "down")
	testing.expectf(t, down.x == 180 && down.w == 20 && down.y == 0 && down.h > 20, "down %v", down)

	c := gler.render(ui)
	lx0, ly0, lx1, ly1 := ink_bounds(&c, r(ui, "label"), dark)
	testing.expectf(t, lx1 - lx0 > 100 && ly1 - ly0 < 16, "label ink %d,%d..%d,%d runs across", lx0, ly0, lx1, ly1)
	dx0, dy0, dx1, dy1 := ink_bounds(&c, down, dark)
	testing.expectf(t, dy1 - dy0 > 25 && dx1 - dx0 < 16, "vertical text ink %d,%d..%d,%d runs down", dx0, dy0, dx1, dy1)
	raster.destroy_canvas(&c)

	label := gler.find(ui, "label")
	at, ok := gler.node_at(ui, {250, 10})
	testing.expect(t, ok && at == label, "the label is under its text")
	in_ := gler.find(ui, "in")
	box := r(ui, "in")
	gler.pointer_down(ui, {box.x + box.w - 3, box.y + box.h / 2})
	gler.pointer_up(ui, {box.x + box.w - 3, box.y + box.h / 2})
	gler.update(ui)
	_, caret := gler.selection(ui, in_)
	testing.expect_value(t, caret, 5)
	testing.expect(t, gler.text_input(ui, "!"))
	gler.update(ui)
	testing.expect_value(t, gler.get_text(ui, in_), "Hello!")
	area, active := gler.ime_area(ui)
	testing.expect(t, active)
	// A horizontal field's area: its content box, the caret's x in it.
	testing.expectf(t, area[0] == 202 && area[1] == 22 && area[2] == 146 && area[4] > 30 && area[4] < 60, "ime area %v", area)

	s := gler.find(ui, "s")
	testing.expect(t, gler.pointer_wheel(ui, {300, 70}, {0, 50}))
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, s), [2]f32{0, 50})
	testing.expect_value(t, r(ui, "a").y, 44 - 50)
	testing.expect_value(t, r(ui, "c").y, 44 + 80 - 50)
}

// A vertical-lr box inside a horizontal-tb box inside a vertical-rl one: its
// text runs down again and selects where it shows.
@(test)
vertical_box_inside_a_horizontal_one_inside_a_vertical_one :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
#v { writing-mode: vertical-rl; width: 400px; height: 300px; font-size: 15px; line-height: 20px; color: #000000 }
#h { writing-mode: horizontal-tb; width: 200px; padding: 10px }
#w { writing-mode: vertical-lr; height: 150px }
`, {500, 400})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.col(id = "v", children = {gler.col(id = "h", children = {gler.text("Top", id = "top"), gler.col(id = "w", children = {gler.text("Down words wrap here", id = "deep")})})}),
	}))
	gler.update(ui)
	h, top, w, deep := gler.rect(ui, gler.find(ui, "h")), gler.rect(ui, gler.find(ui, "top")), gler.rect(ui, gler.find(ui, "w")), gler.rect(ui, gler.find(ui, "deep"))
	testing.expect_value(t, h, gler.Rect{200, 0, 200, 300})
	testing.expect_value(t, top, gler.Rect{210, 10, 180, 20})
	testing.expect_value(t, w, gler.Rect{210, 30, 180, 150})
	// Two lines stacked left to right, from the left edge.
	testing.expectf(t, deep.x == 210 && deep.y == 30 && deep.w == 40 && deep.h == 150, "deep %v", deep)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	x0, y0, x1, y1 := ink_bounds(&c, deep, dark)
	testing.expectf(t, x1 >= 0 && y1 - y0 > 60 && x1 < 250, "deep ink %d,%d..%d,%d", x0, y0, x1, y1)
	// Dragging down its first (left) line selects its start.
	gler.pointer_down(ui, {deep.x + 10, deep.y + 2})
	gler.pointer_move(ui, {deep.x + 10, deep.y + 40})
	gler.pointer_up(ui, {deep.x + 10, deep.y + 40})
	anchor, caret := gler.selection(ui, gler.find(ui, "deep"))
	testing.expectf(t, anchor == 0 && caret > 1 && caret < 8, "selection %d..%d", anchor, caret)
}

// A vertical-lr text inside a vertical-rl box stacks its lines left to
// right, from its own left edge, and selects where they show; the box's
// other blocks still run right to left.
@(test)
vertical_lr_text_inside_a_vertical_rl_box :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
#v { writing-mode: vertical-rl; width: 300px; height: 150px; font-size: 15px; line-height: 20px; color: #000000 }
#lr { writing-mode: vertical-lr }
`, {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.col(id = "v", children = {gler.text("First", id = "first"), gler.text("Down words wrap here", id = "lr"), gler.text("Last", id = "last")}),
	}))
	gler.update(ui)
	first, lr, last := gler.rect(ui, gler.find(ui, "first")), gler.rect(ui, gler.find(ui, "lr")), gler.rect(ui, gler.find(ui, "last"))
	testing.expect_value(t, first, gler.Rect{280, 0, 20, 150})
	testing.expect_value(t, lr, gler.Rect{240, 0, 40, 150})
	testing.expect_value(t, last, gler.Rect{220, 0, 20, 150})
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	// Its first line is its left one: dragging down it selects the start.
	gler.pointer_down(ui, {lr.x + 10, lr.y + 2})
	gler.pointer_move(ui, {lr.x + 10, lr.y + 40})
	gler.pointer_up(ui, {lr.x + 10, lr.y + 40})
	anchor, caret := gler.selection(ui, gler.find(ui, "lr"))
	testing.expectf(t, anchor == 0 && caret > 1 && caret < 8, "selection %d..%d", anchor, caret)
	x0, _, x1, _ := ink_bounds(&c, {lr.x, lr.y, lr.w, lr.h}, dark)
	testing.expectf(t, x0 >= 240 && x1 < 280 && x1 - x0 > 20, "two lines of ink %d..%d", x0, x1)
}

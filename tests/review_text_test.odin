#+build !js
package gler_tests

import "core:fmt"
import "core:math"
import "core:os"
import "core:testing"
import raster "../gler/raster"
import "core:encoding/endian"
import SDL "vendor:sdl3"
import "../gler"

// What a reviewer found in the selection over several texts, highlights, text in
// canvases and images on the clipboard.

// canvas_text's own font is the window's, also before the first frame.
@(test)
canvas_text_in_the_windows_font :: proc(t: ^testing.T) {
	ui := new_ui("", {200, 80})
	defer gler.destroy(ui)
	testing.expect_value(t, gler.add_font(ui, "Heavy", #load("../assets/fonts/Inter-Bold.ttf")), "")
	gler.add_stylesheet(ui, "a.css", ":root { font-family: Heavy; }")
	first := gler.canvas_text_size(gler.Canvas{ui = ui}, "Wave", 20)
	gler.update(ui)
	testing.expect_value(t, first, gler.canvas_text_size(gler.Canvas{ui = ui}, "Wave", 20))
}

// canvas_text takes any size: none crashes, and a huge one costs what shows.
@(test)
canvas_text_of_any_size :: proc(t: ^testing.T) {
	ui := new_ui("#c { width: 900px; height: 300px; overflow: hidden; background: white; } text { position: absolute; left: 0; top: -600px; font-size: 2600px; line-height: normal; color: black; }", {900, 300})
	defer gler.destroy(ui)
	node := gler.mount(ui, gler.col(id = "c", children = {gler.text("W", id = "t")}))
	c, _ := gler.add_canvas(ui, "c", 900, 300)
	for size in ([]f32{0, -5, math.nan_f32(), 1e30, math.inf_f32(1)}) {
		box := gler.canvas_text_size(gler.Canvas{ui = ui}, "Wave", size)
		testing.expect(t, box.x >= 0 && box.x < 1e6)
		gler.canvas_text(c, "Wave", {10, 10}, {0, 0, 0, 255}, size)
	}
	gler.canvas_text(c, "Wave", {10, 10}, {0, 0, 0, 255}, 8000)
	testing.expectf(t, len(ui.fonts.glyphs) < 200, "%d glyph tiles made for a 900x300 canvas", len(ui.fonts.glyphs))

	// As a text node of that size shows.
	want := gler.render(ui, context.temp_allocator)
	r := gler.rect(ui, gler.find(ui, "t"))
	gler.canvas_clear(c, {255, 255, 255, 255})
	gler.canvas_text(c, "W", {0, r.y + math.floor((r.h - gler.canvas_text_size(gler.Canvas{ui = ui}, "W", 2600).y) / 2)}, {0, 0, 0, 255}, 2600)
	px, _, _ := gler.canvas_pixels(c)
	n := 0
	for p, k in px do if p != want.pixels[k] do n += 1
	testing.expect_value(t, n, 0)
	_ = node
}

// set_clipboard_image of a file takes it as it is now: one that was not there
// yet, or was written again since.
@(test)
clipboard_image_of_a_file_written_again :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	path := tmp_path("gler-clip-again-%d.png", os.get_pid())
	defer os.remove(path)
	testing.expect_value(t, gler.set_clipboard_image(ui, path), "no such image")
	for w in 2 ..< 4 {
		c := raster.Canvas{w = w, h = 2, pixels = make([][4]u8, w * 2, context.temp_allocator)}
		png, _ := raster.encode_png(&c, context.temp_allocator)
		testing.expect(t, os.write_entire_file(path, png) == nil)
		testing.expect_value(t, gler.set_clipboard_image(ui, path), "")
		got, err := gler.clipboard_image(ui, context.temp_allocator)
		testing.expect_value(t, err, "")
		if err == "" do testing.expect_value(t, int(got[19]), w)
	}
}

// "é" replaced by "è" (which begins with the same byte) is gone, highlight and
// all: no range keeps half a character.
@(test)
highlights_end_on_characters :: proc(t: ^testing.T) {
	ui := new_ui("::highlight(m) { color: rgb(200,0,0); }", {200, 60})
	defer gler.destroy(ui)
	n := gler.mount(ui, gler.textarea("éa"))
	gler.set_highlights(ui, n, {{0, 2, "m"}})
	gler.replace_text(ui, n, 0, 3, "èb")
	c := gler.render(ui, context.temp_allocator)
	red := 0
	for p in c.pixels do if p == {200, 0, 0, 255} do red += 1
	testing.expect_value(t, red, 0)
	// One before the edit stays as it is.
	gler.set_text(ui, n, "xéé")
	gler.set_highlights(ui, n, {{1, 3, "m"}})
	gler.replace_text(ui, n, 3, 5, "è")
	testing.expect(t, len(ui.highlights[n.index].list) == 1 && ui.highlights[n.index].list[0].to == 3)
}

@(private = "file")
extent :: proc(ui: ^gler.UI, px: [4]u8) -> [2]int {
	c := gler.render(ui, context.temp_allocator)
	out := [2]int{max(int), -1}
	for p, k in c.pixels do if p == px do out = {min(out[0], k % c.w), max(out[1], k % c.w)}
	return out
}

// On a line cut with "…" a highlight's background is where its underline and
// its glyphs are, whatever the alignment, and neither runs past the "…".
@(test)
highlights_on_cut_lines :: proc(t: ^testing.T) {
	TEXT :: "aaa bbb ccc dddd eeeeeee fffffffff ggggg hhhhhh"
	for wrap in ([]string{"white-space: pre; overflow: hidden; text-overflow: ellipsis;", "line-clamp: 1; overflow: hidden;"}) do for align in ([]string{"left", "center", "right"}) {
		ui := new_ui(fmt.tprintf("#t {{ font-size: 15px; width: 147px; margin: 10px; color: black; text-align: %s; %s }} ::highlight(m) {{ background-color: rgb(255,220,0); text-decoration: underline 2px rgb(0,150,0); }}", align, wrap), {260, 100})
		defer gler.destroy(ui)
		n := gler.mount(ui, gler.text(TEXT, id = "t"))
		gler.set_highlights(ui, n, {{4, 7, "m"}})
		back, line := extent(ui, {255, 220, 0, 255}), extent(ui, {0, 150, 0, 255})
		testing.expectf(t, abs(back[0] - line[0]) <= 1 && abs(back[1] - line[1]) <= 1, "%s %s: background %v, underline %v", align, wrap, back, line)
		gler.set_highlights(ui, n, {{0, len(TEXT), "m"}})
		back = extent(ui, {255, 220, 0, 255})
		gler.set_highlights(ui, n, nil)
		c := gler.render(ui, context.temp_allocator)
		ink := 0 // the last column with ink: the "…"'s
		for p, k in c.pixels do if p[0] < 200 do ink = max(ink, k % c.w)
		testing.expectf(t, abs(back[1] - ink) <= 3, "%s %s: background to %d, the \"…\" to %d", align, wrap, back[1], ink)
	}
}

// A highlighted word broken over two lines has its hyphen in its color too, as
// a span's.
@(test)
highlights_on_a_hyphen :: proc(t: ^testing.T) {
	ui := new_ui("#t { font-size: 15px; width: 90px; hyphens: auto; } .m, ::highlight(m) { color: rgb(200,0,0); text-decoration: underline; }", {120, 160})
	defer gler.destroy(ui)
	WORD :: "internationalization"
	n := gler.mount(ui, gler.para(id = "t", children = {gler.span(WORD, class = "m")}))
	want := gler.render(ui, context.temp_allocator)
	gler.remove(ui, n)
	for d in ([]gler.Desc{gler.text(WORD, id = "t"), gler.para(id = "t", children = {gler.span(WORD)})}) {
		n = gler.mount(ui, d)
		gler.set_highlights(ui, n, {{0, len(WORD), "m"}})
		got := gler.render(ui, context.temp_allocator)
		diff := 0
		for p, k in got.pixels do if p != want.pixels[k] do diff += 1
		testing.expect_value(t, diff, 0)
		gler.remove(ui, n)
	}
}

// Text without a color of its own shows its highlights' (paragraphs did).
@(test)
highlights_of_transparent_text :: proc(t: ^testing.T) {
	ui := new_ui("#t { color: transparent; } ::highlight(m) { color: rgb(200,0,0); text-decoration: underline 2px; }", {200, 60})
	defer gler.destroy(ui)
	for d in ([]gler.Desc{gler.text("hello", id = "t"), gler.input("hello", id = "t")}) {
		n := gler.mount(ui, d)
		gler.set_highlights(ui, n, {{0, 5, "m"}})
		testing.expect(t, extent(ui, {200, 0, 0, 255})[1] > 0)
		gler.remove(ui, n)
	}
}

// Spans that come, go, hide or move change what a paragraph's highlights'
// offsets mean: they go, as with set_text on a span, not onto other words.
@(test)
highlights_when_spans_change :: proc(t: ^testing.T) {
	for how in 0 ..< 4 {
		ui := new_ui("::highlight(m) { background-color: rgb(255,220,0); } .gone { display: none; }", {300, 60})
		defer gler.destroy(ui)
		p := gler.mount(ui, gler.para(children = {gler.span("aaaa ", id = "x"), gler.span("bbbb "), gler.span("cccc")}))
		gler.set_highlights(ui, p, {{5, 9, "m"}}) // bbbb
		gler.update(ui)
		x := gler.find(ui, "x")
		switch how {
		case 0: gler.remove(ui, x)
		case 1: gler.set_class(ui, x, "gone", true)
		case 2: gler.insert_before(ui, x, gler.span("new "))
		case 3: gler.move_node(ui, x, p, -1)
		}
		gler.update(ui)
		c := gler.render(ui, context.temp_allocator)
		n := 0
		for px in c.pixels do if px == {255, 220, 0, 255} do n += 1
		testing.expectf(t, n == 0, "how %d: %d px are highlighted, on another word", how, n)
	}
}

@(private = "file")
texts :: proc(css: string) -> ^gler.UI {
	ui := new_ui(css, {400, 400})
	gler.mount(ui, gler.col(id = "c", children = {gler.text("one", id = "a"), gler.col(children = {gler.text("two", id = "b")}), gler.text("three", id = "d"), gler.text("four", id = "e"), gler.text("five", id = "f")}))
	gler.update(ui)
	return ui
}

@(private = "file")
at :: proc(ui: ^gler.UI, id: string, right := false) -> [2]f32 {
	r := gler.rect(ui, gler.find(ui, id))
	return {r.x + r.w - 1 if right else r.x + 1, r.y + r.h / 2}
}

// A `user-select: all` text a drag began in stays selected whole, upwards too.
@(test)
selection_up_from_a_text_selected_whole :: proc(t: ^testing.T) {
	ui := texts("#d { user-select: all; }")
	defer gler.destroy(ui)
	gler.pointer_down(ui, at(ui, "d"))
	gler.pointer_move(ui, at(ui, "e", true))
	testing.expect_value(t, gler.selected_text(ui), "three\nfour")
	gler.pointer_move(ui, at(ui, "b"))
	testing.expect_value(t, gler.selected_text(ui), "two\nthree")
	gler.pointer_move(ui, at(ui, "d"))
	testing.expect_value(t, gler.selected_text(ui), "three")
	gler.pointer_up(ui, at(ui, "d"))
}

// The text a drag began in changes under it: the drag is over, and nothing
// shows as selected that a copy would not take.
@(test)
selection_drag_from_a_text_that_changes :: proc(t: ^testing.T) {
	ui := texts("")
	defer gler.destroy(ui)
	gler.pointer_down(ui, at(ui, "a"))
	gler.pointer_move(ui, at(ui, "d", true))
	gler.set_text(ui, gler.find(ui, "a"), "one more")
	gler.pointer_move(ui, at(ui, "e", true))
	gler.update(ui)
	testing.expect_value(t, gler.selected_text(ui), "")
	for id in ([]string{"a", "b", "d", "e"}) {
		anchor, caret := gler.selection(ui, gler.find(ui, id))
		testing.expectf(t, anchor == caret, "%s shows %d-%d selected", id, anchor, caret)
	}
	gler.pointer_up(ui, at(ui, "e", true))
}

// An end that is hidden drops the selection: it does not run on to the end of
// the document. One between the ends leaves it.
@(test)
selection_with_a_hidden_end :: proc(t: ^testing.T) {
	ui := texts(".h { display: none; } .n { user-select: none; }")
	defer gler.destroy(ui)
	gler.pointer_down(ui, at(ui, "a"))
	gler.pointer_move(ui, at(ui, "e", true))
	gler.pointer_up(ui, at(ui, "e", true))
	gler.set_class(ui, gler.find(ui, "b"), "h", true)
	gler.set_class(ui, gler.find(ui, "d"), "n", true)
	gler.update(ui)
	testing.expect_value(t, gler.selected_text(ui), "one\nfour")
	gler.set_class(ui, gler.find(ui, "e"), "h", true)
	gler.set_text(ui, gler.find(ui, "b"), "changed") // (between the ends: they are looked for again)
	gler.update(ui)
	testing.expect_value(t, gler.selected_text(ui), "")
}

// A Shift press in an editable paragraph takes the focus there: the selection
// of another text goes, as with any press elsewhere.
@(test)
shift_press_in_an_editable_paragraph :: proc(t: ^testing.T) {
	ui := new_ui("", {300, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.text("one", id = "a"), gler.para(id = "p", editable = true, children = {gler.span("edit me")})}))
	gler.update(ui)
	r, p := gler.rect(ui, gler.find(ui, "a")), gler.rect(ui, gler.find(ui, "p"))
	gler.pointer_down(ui, {r.x + 1, r.y + 5}, clicks = 3)
	gler.pointer_up(ui, {r.x + 1, r.y + 5})
	testing.expect_value(t, gler.selected_text(ui), "one")
	gler.pointer_down(ui, {p.x + 3, p.y + 5}, mods = {.Shift})
	gler.pointer_up(ui, {p.x + 3, p.y + 5})
	anchor, caret := gler.selection(ui, gler.find(ui, "a"))
	testing.expect_value(t, anchor, caret)
}

// Between two texts in a transformed box, the nearest is by where they show.
@(test)
selection_in_a_transformed_box :: proc(t: ^testing.T) {
	ui := texts("#c { gap: 14px; width: 120px; transform: translate(100px, 120px); }")
	defer gler.destroy(ui)
	off := [2]f32{100, 120}
	gler.pointer_down(ui, at(ui, "a") + off)
	gler.pointer_move(ui, at(ui, "b", true) + off + {0, 12}) // in the gap under it
	testing.expect_value(t, gler.selected_text(ui), "one\ntwo")
	gler.pointer_move(ui, at(ui, "d") + off + {0, 12})
	testing.expect_value(t, gler.selected_text(ui), "one\ntwo\nthree")
	gler.pointer_up(ui, at(ui, "d") + off)
}

// Vertical text's last line is its leftmost (vertical-rl): past it, all of the
// text; under its first line, up to that line's end.
@(test)
selection_past_vertical_text :: proc(t: ^testing.T) {
	ui := new_ui("#c { padding: 100px; } #v { writing-mode: vertical-rl; height: 60px; width: 90px; line-height: 30px; }", {400, 400})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "c", children = {gler.text("above", id = "a"), gler.text("first\nsecond\nthird", id = "v")}))
	gler.update(ui)
	r := gler.rect(ui, gler.find(ui, "v"))
	gler.pointer_down(ui, at(ui, "a"))
	gler.pointer_move(ui, {r.x + r.w - 10, r.y + r.h + 20})
	testing.expect_value(t, gler.selected_text(ui), "above\nfirst")
	gler.pointer_move(ui, {r.x - 20, r.y + 2})
	testing.expect_value(t, gler.selected_text(ui), "above\nfirst\nsecond\nthird")
	gler.pointer_up(ui, {r.x - 20, r.y + 2})
}

// A bitmap whose pixels have no alpha at all is opaque (a screenshot), but for
// one that says it has alpha and is empty.
@(test)
empty_bitmaps_on_the_clipboard :: proc(t: ^testing.T) {
	ui := review_render_try_window(t)
	if ui == nil do return
	defer review_render_done(ui)
	HEADER :: 14 + 124
	// 2 x 1 px, all `px` (blue, green, red, alpha), as BITMAPV5.
	bitmap :: proc(px: [4]u8, alpha: bool) -> []u8 {
		b := make([]u8, HEADER + 8, context.temp_allocator)
		b[0], b[1] = 'B', 'M'
		for v in ([][2]u32{{2, HEADER + 8}, {10, HEADER}, {14, 124}, {18, 2}, {22, 1}, {26, 1 | 32 << 16}, {30, 3}, {34, 8}, {54, 0xff0000}, {58, 0xff00}, {62, 0xff}, {66, 0xff000000 if alpha else 0}}) do endian.put_u32(b[v[0]:], .Little, v[1])
		for k in 0 ..< 8 do b[HEADER + k] = px[k % 4]
		return b
	}
	for c in ([]struct {px: [4]u8, alpha: bool, want: [4]u8}{
		{{0, 0, 0, 0}, true, {0, 0, 0, 0}},
		{{0, 0, 0, 0}, false, {0, 0, 0, 255}},
		{{1, 2, 3, 0}, true, {3, 2, 1, 255}},
		{{1, 2, 3, 255}, true, {3, 2, 1, 255}},
	}) {
		held := bitmap(c.px, c.alpha)
		types := [1]cstring{"image/bmp"}
		if !SDL.SetClipboardData(proc "c" (user: rawptr, type: cstring, size: ^uint) -> rawptr {
			b := (^[]u8)(user)
			size^ = len(b)
			return raw_data(b^)
		}, nil, &held, raw_data(&types), 1) {
			testing.expect(t, false, string(SDL.GetError()))
			return
		}
		png, err := gler.clipboard_image(ui, context.temp_allocator)
		testing.expect_value(t, err, "")
		testing.expect_value(t, gler.add_image(ui, "pasted", png), "")
		pasted, _ := gler.find_canvas(ui, "pasted")
		pixels, w, h := gler.canvas_pixels(pasted)
		testing.expect(t, w == 2 && h == 1)
		testing.expect_value(t, pixels[1], c.want)
		_ = SDL.ClearClipboardData()
	}
}

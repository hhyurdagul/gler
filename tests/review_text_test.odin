#+build !js
package skald_tests

import "core:fmt"
import "core:math"
import "core:os"
import "core:testing"
import raster "../skald/raster"
import "core:encoding/endian"
import SDL "vendor:sdl3"
import sk "../skald"

// What a reviewer found in the selection over several texts, highlights, text in
// canvases and images on the clipboard.

// canvas_text's own font is the window's, also before the first frame.
@(test)
canvas_text_in_the_windows_font :: proc(t: ^testing.T) {
	ui := new_ui("", {200, 80})
	defer sk.destroy(ui)
	testing.expect_value(t, sk.add_font(ui, "Heavy", #load("../assets/fonts/Inter-Bold.ttf")), "")
	sk.add_stylesheet(ui, "a.css", ":root { font-family: Heavy; }")
	first := sk.canvas_text_size(sk.Canvas{ui = ui}, "Wave", 20)
	sk.update(ui)
	testing.expect_value(t, first, sk.canvas_text_size(sk.Canvas{ui = ui}, "Wave", 20))
}

// canvas_text takes any size: none crashes, and a huge one costs what shows.
@(test)
canvas_text_of_any_size :: proc(t: ^testing.T) {
	ui := new_ui("#c { width: 900px; height: 300px; overflow: hidden; background: white; } text { position: absolute; left: 0; top: -600px; font-size: 2600px; line-height: normal; color: black; }", {900, 300})
	defer sk.destroy(ui)
	node := sk.mount(ui, sk.col(id = "c", children = {sk.text("W", id = "t")}))
	c, _ := sk.add_canvas(ui, "c", 900, 300)
	for size in ([]f32{0, -5, math.nan_f32(), 1e30, math.inf_f32(1)}) {
		box := sk.canvas_text_size(sk.Canvas{ui = ui}, "Wave", size)
		testing.expect(t, box.x >= 0 && box.x < 1e6)
		sk.canvas_text(c, "Wave", {10, 10}, {0, 0, 0, 255}, size)
	}
	sk.canvas_text(c, "Wave", {10, 10}, {0, 0, 0, 255}, 8000)
	testing.expectf(t, len(ui.fonts.glyphs) < 200, "%d glyph tiles made for a 900x300 canvas", len(ui.fonts.glyphs))

	// As a text node of that size shows.
	want := sk.render(ui, context.temp_allocator)
	r := sk.rect(ui, sk.find(ui, "t"))
	sk.canvas_clear(c, {255, 255, 255, 255})
	sk.canvas_text(c, "W", {0, r.y + math.floor((r.h - sk.canvas_text_size(sk.Canvas{ui = ui}, "W", 2600).y) / 2)}, {0, 0, 0, 255}, 2600)
	px, _, _ := sk.canvas_pixels(c)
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
	defer sk.destroy(ui)
	path := tmp_path("skald-clip-again-%d.png", os.get_pid())
	defer os.remove(path)
	testing.expect_value(t, sk.set_clipboard_image(ui, path), "no such image")
	for w in 2 ..< 4 {
		c := raster.Canvas{w = w, h = 2, pixels = make([][4]u8, w * 2, context.temp_allocator)}
		png, _ := raster.encode_png(&c, context.temp_allocator)
		testing.expect(t, os.write_entire_file(path, png) == nil)
		testing.expect_value(t, sk.set_clipboard_image(ui, path), "")
		got, err := sk.clipboard_image(ui, context.temp_allocator)
		testing.expect_value(t, err, "")
		if err == "" do testing.expect_value(t, int(got[19]), w)
	}
}

// "é" replaced by "è" (which begins with the same byte) is gone, highlight and
// all: no range keeps half a character.
@(test)
highlights_end_on_characters :: proc(t: ^testing.T) {
	ui := new_ui("::highlight(m) { color: rgb(200,0,0); }", {200, 60})
	defer sk.destroy(ui)
	n := sk.mount(ui, sk.textarea("éa"))
	sk.set_highlights(ui, n, {{0, 2, "m"}})
	sk.replace_text(ui, n, 0, 3, "èb")
	c := sk.render(ui, context.temp_allocator)
	red := 0
	for p in c.pixels do if p == {200, 0, 0, 255} do red += 1
	testing.expect_value(t, red, 0)
	// One before the edit stays as it is.
	sk.set_text(ui, n, "xéé")
	sk.set_highlights(ui, n, {{1, 3, "m"}})
	sk.replace_text(ui, n, 3, 5, "è")
	testing.expect(t, len(ui.highlights[n.index].list) == 1 && ui.highlights[n.index].list[0].to == 3)
}

@(private = "file")
extent :: proc(ui: ^sk.UI, px: [4]u8) -> [2]int {
	c := sk.render(ui, context.temp_allocator)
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
		defer sk.destroy(ui)
		n := sk.mount(ui, sk.text(TEXT, id = "t"))
		sk.set_highlights(ui, n, {{4, 7, "m"}})
		back, line := extent(ui, {255, 220, 0, 255}), extent(ui, {0, 150, 0, 255})
		testing.expectf(t, abs(back[0] - line[0]) <= 1 && abs(back[1] - line[1]) <= 1, "%s %s: background %v, underline %v", align, wrap, back, line)
		sk.set_highlights(ui, n, {{0, len(TEXT), "m"}})
		back = extent(ui, {255, 220, 0, 255})
		sk.set_highlights(ui, n, nil)
		c := sk.render(ui, context.temp_allocator)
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
	defer sk.destroy(ui)
	WORD :: "internationalization"
	n := sk.mount(ui, sk.para(id = "t", children = {sk.span(WORD, class = "m")}))
	want := sk.render(ui, context.temp_allocator)
	sk.remove(ui, n)
	for d in ([]sk.Desc{sk.text(WORD, id = "t"), sk.para(id = "t", children = {sk.span(WORD)})}) {
		n = sk.mount(ui, d)
		sk.set_highlights(ui, n, {{0, len(WORD), "m"}})
		got := sk.render(ui, context.temp_allocator)
		diff := 0
		for p, k in got.pixels do if p != want.pixels[k] do diff += 1
		testing.expect_value(t, diff, 0)
		sk.remove(ui, n)
	}
}

// Text without a color of its own shows its highlights' (paragraphs did).
@(test)
highlights_of_transparent_text :: proc(t: ^testing.T) {
	ui := new_ui("#t { color: transparent; } ::highlight(m) { color: rgb(200,0,0); text-decoration: underline 2px; }", {200, 60})
	defer sk.destroy(ui)
	for d in ([]sk.Desc{sk.text("hello", id = "t"), sk.input("hello", id = "t")}) {
		n := sk.mount(ui, d)
		sk.set_highlights(ui, n, {{0, 5, "m"}})
		testing.expect(t, extent(ui, {200, 0, 0, 255})[1] > 0)
		sk.remove(ui, n)
	}
}

// Spans that come, go, hide or move change what a paragraph's highlights'
// offsets mean: they go, as with set_text on a span, not onto other words.
@(test)
highlights_when_spans_change :: proc(t: ^testing.T) {
	for how in 0 ..< 4 {
		ui := new_ui("::highlight(m) { background-color: rgb(255,220,0); } .gone { display: none; }", {300, 60})
		defer sk.destroy(ui)
		p := sk.mount(ui, sk.para(children = {sk.span("aaaa ", id = "x"), sk.span("bbbb "), sk.span("cccc")}))
		sk.set_highlights(ui, p, {{5, 9, "m"}}) // bbbb
		sk.update(ui)
		x := sk.find(ui, "x")
		switch how {
		case 0: sk.remove(ui, x)
		case 1: sk.set_class(ui, x, "gone", true)
		case 2: sk.insert_before(ui, x, sk.span("new "))
		case 3: sk.move_node(ui, x, p, -1)
		}
		sk.update(ui)
		c := sk.render(ui, context.temp_allocator)
		n := 0
		for px in c.pixels do if px == {255, 220, 0, 255} do n += 1
		testing.expectf(t, n == 0, "how %d: %d px are highlighted, on another word", how, n)
	}
}

@(private = "file")
texts :: proc(css: string) -> ^sk.UI {
	ui := new_ui(css, {400, 400})
	sk.mount(ui, sk.col(id = "c", children = {sk.text("one", id = "a"), sk.col(children = {sk.text("two", id = "b")}), sk.text("three", id = "d"), sk.text("four", id = "e"), sk.text("five", id = "f")}))
	sk.update(ui)
	return ui
}

@(private = "file")
at :: proc(ui: ^sk.UI, id: string, right := false) -> [2]f32 {
	r := sk.rect(ui, sk.find(ui, id))
	return {r.x + r.w - 1 if right else r.x + 1, r.y + r.h / 2}
}

// A `user-select: all` text a drag began in stays selected whole, upwards too.
@(test)
selection_up_from_a_text_selected_whole :: proc(t: ^testing.T) {
	ui := texts("#d { user-select: all; }")
	defer sk.destroy(ui)
	sk.pointer_down(ui, at(ui, "d"))
	sk.pointer_move(ui, at(ui, "e", true))
	testing.expect_value(t, sk.selected_text(ui), "three\nfour")
	sk.pointer_move(ui, at(ui, "b"))
	testing.expect_value(t, sk.selected_text(ui), "two\nthree")
	sk.pointer_move(ui, at(ui, "d"))
	testing.expect_value(t, sk.selected_text(ui), "three")
	sk.pointer_up(ui, at(ui, "d"))
}

// The text a drag began in changes under it: the drag is over, and nothing
// shows as selected that a copy would not take.
@(test)
selection_drag_from_a_text_that_changes :: proc(t: ^testing.T) {
	ui := texts("")
	defer sk.destroy(ui)
	sk.pointer_down(ui, at(ui, "a"))
	sk.pointer_move(ui, at(ui, "d", true))
	sk.set_text(ui, sk.find(ui, "a"), "one more")
	sk.pointer_move(ui, at(ui, "e", true))
	sk.update(ui)
	testing.expect_value(t, sk.selected_text(ui), "")
	for id in ([]string{"a", "b", "d", "e"}) {
		anchor, caret := sk.selection(ui, sk.find(ui, id))
		testing.expectf(t, anchor == caret, "%s shows %d-%d selected", id, anchor, caret)
	}
	sk.pointer_up(ui, at(ui, "e", true))
}

// An end that is hidden drops the selection: it does not run on to the end of
// the document. One between the ends leaves it.
@(test)
selection_with_a_hidden_end :: proc(t: ^testing.T) {
	ui := texts(".h { display: none; } .n { user-select: none; }")
	defer sk.destroy(ui)
	sk.pointer_down(ui, at(ui, "a"))
	sk.pointer_move(ui, at(ui, "e", true))
	sk.pointer_up(ui, at(ui, "e", true))
	sk.set_class(ui, sk.find(ui, "b"), "h", true)
	sk.set_class(ui, sk.find(ui, "d"), "n", true)
	sk.update(ui)
	testing.expect_value(t, sk.selected_text(ui), "one\nfour")
	sk.set_class(ui, sk.find(ui, "e"), "h", true)
	sk.set_text(ui, sk.find(ui, "b"), "changed") // (between the ends: they are looked for again)
	sk.update(ui)
	testing.expect_value(t, sk.selected_text(ui), "")
}

// A Shift press in an editable paragraph takes the focus there: the selection
// of another text goes, as with any press elsewhere.
@(test)
shift_press_in_an_editable_paragraph :: proc(t: ^testing.T) {
	ui := new_ui("", {300, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.text("one", id = "a"), sk.para(id = "p", editable = true, children = {sk.span("edit me")})}))
	sk.update(ui)
	r, p := sk.rect(ui, sk.find(ui, "a")), sk.rect(ui, sk.find(ui, "p"))
	sk.pointer_down(ui, {r.x + 1, r.y + 5}, 3)
	sk.pointer_up(ui, {r.x + 1, r.y + 5})
	testing.expect_value(t, sk.selected_text(ui), "one")
	sk.pointer_down(ui, {p.x + 3, p.y + 5}, mods = {.Shift})
	sk.pointer_up(ui, {p.x + 3, p.y + 5})
	anchor, caret := sk.selection(ui, sk.find(ui, "a"))
	testing.expect_value(t, anchor, caret)
}

// Between two texts in a transformed box, the nearest is by where they show.
@(test)
selection_in_a_transformed_box :: proc(t: ^testing.T) {
	ui := texts("#c { gap: 14px; width: 120px; transform: translate(100px, 120px); }")
	defer sk.destroy(ui)
	off := [2]f32{100, 120}
	sk.pointer_down(ui, at(ui, "a") + off)
	sk.pointer_move(ui, at(ui, "b", true) + off + {0, 12}) // in the gap under it
	testing.expect_value(t, sk.selected_text(ui), "one\ntwo")
	sk.pointer_move(ui, at(ui, "d") + off + {0, 12})
	testing.expect_value(t, sk.selected_text(ui), "one\ntwo\nthree")
	sk.pointer_up(ui, at(ui, "d") + off)
}

// Vertical text's last line is its leftmost (vertical-rl): past it, all of the
// text; under its first line, up to that line's end.
@(test)
selection_past_vertical_text :: proc(t: ^testing.T) {
	ui := new_ui("#c { padding: 100px; } #v { writing-mode: vertical-rl; height: 60px; width: 90px; line-height: 30px; }", {400, 400})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "c", children = {sk.text("above", id = "a"), sk.text("first\nsecond\nthird", id = "v")}))
	sk.update(ui)
	r := sk.rect(ui, sk.find(ui, "v"))
	sk.pointer_down(ui, at(ui, "a"))
	sk.pointer_move(ui, {r.x + r.w - 10, r.y + r.h + 20})
	testing.expect_value(t, sk.selected_text(ui), "above\nfirst")
	sk.pointer_move(ui, {r.x - 20, r.y + 2})
	testing.expect_value(t, sk.selected_text(ui), "above\nfirst\nsecond\nthird")
	sk.pointer_up(ui, {r.x - 20, r.y + 2})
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
		png, err := sk.clipboard_image(ui, context.temp_allocator)
		testing.expect_value(t, err, "")
		testing.expect_value(t, sk.add_image(ui, "pasted", png), "")
		pasted, _ := sk.find_canvas(ui, "pasted")
		pixels, w, h := sk.canvas_pixels(pasted)
		testing.expect(t, w == 2 && h == 1)
		testing.expect_value(t, pixels[1], c.want)
		_ = SDL.ClearClipboardData()
	}
}

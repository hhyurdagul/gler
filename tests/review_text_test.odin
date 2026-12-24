package skald_tests

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

// Bugs a review of the text code found: fonts, shaping, editing.

// --- An allocator that shows use after free ---

// `backing`, but freed memory is filled with 0xDD first and a resize always
// moves: what still reads it (a freed string, a pointer into a dynamic array
// that grew) shows, in any build.
poison_allocator :: proc(backing: ^mem.Allocator) -> mem.Allocator {
	return {poison_proc, backing}
}

@(private = "file")
Poison_Head :: struct {
	base: rawptr,
	size: int,
}

@(private = "file")
poison_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	backing := (^mem.Allocator)(data)^
	drop :: proc(backing: mem.Allocator, p: rawptr, loc: runtime.Source_Code_Location) {
		if p == nil do return
		h := (^Poison_Head)(uintptr(p) - 16)^
		mem.set(p, 0xDD, h.size)
		mem.free(h.base, backing, loc)
	}
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if size == 0 {
			if mode == .Resize || mode == .Resize_Non_Zeroed do drop(backing, old_memory, loc)
			return nil, nil
		}
		align := max(alignment, 16)
		raw, err := mem.alloc_bytes(size + align + 16, 16, backing, loc)
		if err != nil do return nil, err
		p := rawptr((uintptr(raw_data(raw)) + 16 + uintptr(align) - 1) &~ (uintptr(align) - 1))
		(^Poison_Head)(uintptr(p) - 16)^ = {raw_data(raw), size}
		if (mode == .Resize || mode == .Resize_Non_Zeroed) && old_memory != nil {
			h := (^Poison_Head)(uintptr(old_memory) - 16)^
			mem.copy(p, old_memory, min(size, h.size))
			drop(backing, old_memory, loc)
		}
		return ([^]byte)(p)[:size], nil
	case .Free:
		drop(backing, old_memory, loc)
		return nil, nil
	case .Free_All, .Query_Features, .Query_Info:
		return nil, .Mode_Not_Implemented
	}
	return nil, nil
}

// new_ui on a poison allocator.
@(private = "file")
poison_ui :: proc(backing: ^mem.Allocator, css: string) -> ^sk.UI {
	context.allocator = poison_allocator(backing)
	return new_ui(css)
}

@(private = "file")
RICH_CSS :: `#root { align-items: start } #ed { width: 300px; font-size: 16px } .b { font-weight: 700 } .hide { display: none }`

// "text" in span "|" separated: each span's class and text.
@(private = "file")
rich_shape :: proc(ui: ^sk.UI, p: sk.Node) -> string {
	b := strings.builder_make(context.temp_allocator)
	for s, k in sk.rich_spans(ui, p) {
		if k > 0 do strings.write_byte(&b, '|')
		strings.write_string(&b, s.class)
		strings.write_byte(&b, ':')
		strings.write_string(&b, s.text)
	}
	return strings.to_string(b)
}

@(private = "file")
rich_para :: proc(ui: ^sk.UI, children: []sk.Desc) -> (p: sk.Node) {
	sk.mount(ui, sk.col(id = "root", children = {sk.para(id = "ed", editable = true, children = children, ref = &p)}))
	sk.update(ui)
	sk.focus(ui, p)
	return
}

// A style set at the caret is freed when the typing takes it: the new span
// must have a copy of it by then.
@(test)
review_text_pending_style_outlives_the_edit :: proc(t: ^testing.T) {
	backing := context.allocator
	ui := poison_ui(&backing, RICH_CSS)
	defer sk.destroy(ui)
	p := rich_para(ui, {sk.span("Hello world")})
	sk.set_selection(ui, p, 5, 5)
	sk.rich_set_class(ui, p, 5, 5, "b", true)
	sk.text_input(ui, "!")
	testing.expect_value(t, rich_shape(ui, p), ":Hello|b:!|: world")
}

// A composition in a pending style splits the span at the caret for a while:
// an edit during it (the app's, or a key's) ends it, which joins the parts
// again and frees their texts, before it reads the spans.
@(test)
review_text_edit_during_a_styled_composition :: proc(t: ^testing.T) {
	backing := context.allocator
	ui := poison_ui(&backing, RICH_CSS)
	defer sk.destroy(ui)
	p := rich_para(ui, {sk.span("Hello world")})
	compose :: proc(ui: ^sk.UI, p: sk.Node) {
		sk.set_text(ui, p, "Hello world")
		sk.set_selection(ui, p, 5, 5)
		sk.rich_set_class(ui, p, 5, 5, "b", true)
		sk.set_preedit(ui, "xyz")
		sk.update(ui)
	}
	compose(ui, p)
	sk.key_down(ui, .Backspace)
	testing.expect_value(t, rich_shape(ui, p), ":Hell world")
	compose(ui, p)
	sk.rich_replace(ui, p, 0, 5, {{text = "Bye"}})
	testing.expect_value(t, rich_shape(ui, p), ":Bye world")
	compose(ui, p)
	sk.rich_set_class(ui, p, 0, 5, "b", true)
	testing.expect_value(t, rich_shape(ui, p), "b:Hello|: world")
	compose(ui, p)
	sk.set_text(ui, p, "new")
	testing.expect_value(t, rich_shape(ui, p), ":new")
}

// The caret of an editable paragraph stays within its content when the app
// changes the spans under it: a span's text set, a span removed, a class or
// a stylesheet hiding one.
@(test)
review_text_rich_caret_stays_in_the_content :: proc(t: ^testing.T) {
	Change :: enum {Set_Text, Remove, Hide_Class, Hide_Sheet, Static}
	for change in Change {
		ui := new_ui(RICH_CSS)
		defer sk.destroy(ui)
		a, b: sk.Node
		p := rich_para(ui, {sk.span("one "), sk.span("twelve", class = "x", ref = &b), sk.span("!", ref = &a)})
		n := len(sk.rich_text(ui, p))
		sk.set_selection(ui, p, 0, n)
		switch change {
		case .Set_Text:   sk.set_text(ui, b, "")
		case .Remove:     sk.remove(ui, b)
		case .Hide_Class: sk.set_classes(ui, b, "x hide")
		case .Hide_Sheet: sk.add_stylesheet(ui, "h.css", ".x { display: none }")
		case .Static:
			sk.set_editable(ui, p, false)
			sk.remove(ui, b)
			sk.set_editable(ui, p, true)
			sk.update(ui)
			sk.focus(ui, p)
		}
		sk.update(ui)
		text := sk.rich_text(ui, p)
		testing.expect_value(t, text, "one !")
		anchor, caret := sk.selection(ui, p)
		testing.expectf(t, caret <= len(text) && anchor <= len(text), "%v: caret %d, anchor %d in %d bytes", change, caret, anchor, len(text))
		if caret > len(text) do continue // what follows reads past the text
		sk.key_down(ui, .C, {sk.PRIMARY_MOD})
		sk.set_preedit(ui, "ab")
		sk.update(ui)
		sk.key_down(ui, .Left)
		sk.text_input(ui, "?")
		sk.update(ui)
	}
}

// The undo steps of a paragraph go with the text the app gives it, while it
// is not editable too: undo must not bring back what was there before.
@(test)
review_text_set_text_ends_the_history_of_a_static_paragraph :: proc(t: ^testing.T) {
	ui := new_ui(RICH_CSS)
	defer sk.destroy(ui)
	p := rich_para(ui, {sk.span("secret")})
	sk.text_input(ui, "s")
	sk.set_editable(ui, p, false)
	for c in sk.children(ui, p) do sk.remove(ui, c)
	sk.set_text(ui, p, "another")
	sk.set_editable(ui, p, true)
	sk.update(ui)
	sk.focus(ui, p)
	sk.key_down(ui, .Z, {sk.PRIMARY_MOD})
	testing.expect_value(t, sk.rich_text(ui, p), "another")
}

// --- Editing during a composition ---

@(private = "file")
area_ui :: proc(css, value: string) -> (^sk.UI, sk.Node) {
	ui := new_ui(css)
	n: sk.Node
	sk.mount(ui, sk.col(id = "root", children = {sk.textarea(value, id = "a", ref = &n), sk.input("", id = "other")}))
	sk.update(ui)
	sk.focus(ui, n)
	sk.update(ui)
	return ui, n
}

@(private = "file")
AREA_CSS :: `#root { align-items: start } #a { width: 120px; height: 200px; font-size: 16px }`

// A composition over several lines leaves lines without any of the value:
// arrow keys pass them by (they put the caret at -1).
@(test)
review_text_arrow_keys_pass_a_long_composition :: proc(t: ^testing.T) {
	for text in ([?]string{"abcd", "\u05d0\u05d1\u05d2\u05d3", "ab\u05d2\u05d3"}) {
		for key in ([?]sk.Key{.Left, .Right, .Up, .Down, .Home, .End}) do for at in ([?]int{0, 2, 4, 6, 8}) do for mods in ([?]sk.Mods{{}, {.Ctrl}, {.Shift}}) {
			ui, a := area_ui(AREA_CSS, text)
			defer sk.destroy(ui)
			sk.set_selection(ui, a, at, at)
			sk.set_preedit(ui, "one two three four five six seven eight nine ten")
			sk.update(ui)
			for _ in 0 ..< 4 {
				sk.key_down(ui, key, mods)
				anchor, caret := sk.selection(ui, a)
				ok := caret >= 0 && caret <= len(text) && anchor >= 0 && anchor <= len(text)
				testing.expectf(t, ok, "%q from %d, %v %v: caret %d, anchor %d", text, at, mods, key, caret, anchor)
				if !ok do return
				sk.update(ui)
			}
		}
	}
}

// Moving the caret with set_selection moves the composition shown at it: the
// lines are laid out again.
@(test)
review_text_set_selection_moves_the_composition :: proc(t: ^testing.T) {
	WORDS :: "aaaa bbbb cccc dddd eeee ffff"
	draw :: proc(first: int, move: bool) -> raster.Canvas {
		ui, a := area_ui(AREA_CSS, WORDS)
		defer sk.destroy(ui)
		sk.set_selection(ui, a, first, first)
		sk.set_preedit(ui, "iiiiii mmmmmmmm")
		sk.update(ui)
		if move do sk.set_selection(ui, a, 0, 0)
		return sk.render(ui)
	}
	moved, fresh := draw(len(WORDS), true), draw(0, false)
	defer raster.destroy_canvas(&moved)
	defer raster.destroy_canvas(&fresh)
	differ := 0
	for p, k in moved.pixels do if p != fresh.pixels[k] do differ += 1
	testing.expect_value(t, differ, 0)
}

// So does a drop that a full field (its max length) takes nothing of.
@(test)
review_text_drop_on_a_full_field_moves_the_composition :: proc(t: ^testing.T) {
	WORDS :: "aaaa bbbb cccc dddd eeee ffff"
	draw :: proc(drop: bool) -> raster.Canvas {
		ui, a := area_ui(AREA_CSS, WORDS)
		defer sk.destroy(ui)
		sk.set_max_length(ui, a, 5)
		if drop do sk.set_preedit(ui, "iiiiii mmmmmmmm")
		sk.update(ui)
		r := sk.rect(ui, a)
		sk.pointer_drop(ui, {r.x + 1, r.y + 1}, nil, "zz")
		if !drop do sk.set_preedit(ui, "iiiiii mmmmmmmm")
		return sk.render(ui)
	}
	moved, fresh := draw(true), draw(false)
	defer raster.destroy_canvas(&moved)
	defer raster.destroy_canvas(&fresh)
	differ := 0
	for p, k in moved.pixels do if p != fresh.pixels[k] do differ += 1
	testing.expect_value(t, differ, 0)
}

// An unfocused field's big edit pushes the typing field's undo steps out of
// the shared budget: what is typed next is a step of its own again.
@(test)
review_text_typing_after_its_history_was_dropped_can_be_undone :: proc(t: ^testing.T) {
	ui := new_ui("#b { display: none }") // (not laid out: only its history counts)
	defer sk.destroy(ui)
	a, b: sk.Node
	sk.mount(ui, sk.col(children = {sk.input("", ref = &a), sk.textarea("", id = "b", ref = &b)}))
	sk.update(ui)
	sk.focus(ui, a)
	sk.text_input(ui, "one")
	for c in ([?]string{"x", "y", "z"}) { // the last two steps hold the 5 MB they replace
		big := strings.repeat(c, 5 << 20)
		defer delete(big)
		sk.replace_text(ui, b, 0, len(big), big)
	}
	sk.text_input(ui, " two")
	sk.key_down(ui, .Z, {sk.PRIMARY_MOD})
	testing.expect_value(t, sk.get_text(ui, a), "one")
}

// --- Invalid UTF-8 ---

// The caret stands where the characters show after bytes that are no UTF-8
// too (a lone surrogate, an overlong form, a code past U+10FFFF: one
// character to the shaper, one per byte to the core library).
@(test)
review_text_carets_after_invalid_utf8 :: proc(t: ^testing.T) {
	ui := new_ui(`#root { align-items: start } #i { width: 300px; font-size: 16px }`)
	defer sk.destroy(ui)
	n: sk.Node
	sk.mount(ui, sk.col(id = "root", children = {sk.input("", id = "i", ref = &n)}))
	sk.update(ui)
	sk.focus(ui, n)
	caret_x :: proc(ui: ^sk.UI, n: sk.Node, at: int) -> i32 {
		sk.set_selection(ui, n, at, at)
		sk.update(ui)
		area, _ := sk.ime_area(ui)
		return area[4]
	}
	sk.set_text(ui, n, "wwwwww")
	w := caret_x(ui, n, 6) / 6
	for bad in ([?]string{"\xed\xa0\x80", "\xc0\x80", "\xf4\x90\x80\x80", "\xf8\x88\x80\x80\x80", "\xff", "\xe4\xb8", "\x80"}) {
		text := strings.concatenate({bad, "wwwwww"}, context.temp_allocator)
		sk.set_text(ui, n, text)
		end := caret_x(ui, n, len(text))
		for k in 1 ..= 5 {
			x := caret_x(ui, n, len(text) - k)
			testing.expectf(t, abs(end - x - i32(k) * w) <= i32(k) + 1, "%x: %d letters before the end the caret is %d px from it, a letter is %d wide", bad, k, end - x, w)
		}
	}
}

// text-transform keeps every byte's offset, those that are no UTF-8 too (a
// caret after one was as many bytes off as U+FFFD is longer).
@(test)
review_text_transform_keeps_invalid_utf8 :: proc(t: ^testing.T) {
	for bad in ([?]string{"\xff", "\xef\xbf", "\uFFFD"}) {
		ui := new_ui(RICH_CSS + `#ed { text-transform: uppercase }`)
		defer sk.destroy(ui)
		p := rich_para(ui, {sk.span(strings.concatenate({bad, "ww"}, context.temp_allocator))})
		x: [3]i32
		n := len(sk.rich_text(ui, p))
		for &v, k in x {
			sk.set_selection(ui, p, n - 2 + k, n - 2 + k)
			sk.update(ui)
			area, _ := sk.ime_area(ui)
			v = area[4]
		}
		testing.expectf(t, x[1] - x[0] >= 14 && abs((x[2] - x[1]) - (x[1] - x[0])) <= 1, "%x: carets at %v around two letters", bad, x)
	}
}

// --- Caches ---

// Every keystroke shapes the text anew: what the shape cache keeps of a long
// one is bounded in bytes, not only in entries (300 letters typed into 20 KB
// kept 170 MB).
@(test)
review_text_typing_in_a_long_input_keeps_memory_bounded :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	ui := new_ui(`#i { width: 200px }`)
	defer sk.destroy(ui)
	n: sk.Node
	sk.mount(ui, sk.col(children = {sk.input(strings.repeat("words and ", 2000, context.temp_allocator), id = "i", ref = &n)}))
	sk.update(ui)
	sk.focus(ui, n)
	for _ in 0 ..< 300 {
		sk.text_input(ui, "x")
		sk.update(ui)
		free_all(context.temp_allocator)
	}
	held := track.current_memory_allocated
	testing.expectf(t, held < 48 << 20, "%d bytes held", held)
	// What the cache counts is what it holds.
	sk.set_text(ui, n, "")
	sk.add_stylesheet(ui, "f.css", ".none { color: red }")
	for _ in 0 ..< 3 {
		ui.dirty += {.Layout}
		sk.update(ui)
	}
	total := 0
	for key, &s in ui.fonts.shaped {
		total += len(key.text) + 1 + len(s.edges) * size_of(f32) + len(s.glyphs) * size_of(s.glyphs[0]) + len(s.rtl)
		if raw_data(s.carets) != raw_data(s.edges) do total += len(s.carets) * size_of(f32)
		if s.masks != nil do total += size_of(s.masks^)
		if s.masks != nil do for m in s.masks do total += len(m.glyphs) * size_of(m.glyphs[0])
	}
	testing.expect_value(t, ui.fonts.shape_bytes, total)
}

// The caret moves over bytes that are no UTF-8 one at a time, and a layout
// leaves it where it went.
@(test)
review_text_caret_stops_at_each_invalid_byte :: proc(t: ^testing.T) {
	ui := new_ui(RICH_CSS)
	defer sk.destroy(ui)
	p := rich_para(ui, {sk.span("a\x80\x80\xed\xa0\x80\u00e9b")})
	sk.set_selection(ui, p, 0, 0)
	for want in ([?]int{1, 2, 3, 4, 5, 6, 8, 9}) {
		sk.key_down(ui, .Right)
		ui.dirty += {.Layout, .Paint}
		sk.update(ui)
		_, caret := sk.selection(ui, p)
		testing.expect_value(t, caret, want)
	}
	sk.set_selection(ui, p, 7, 5) // inside é: at its start
	anchor, caret := sk.selection(ui, p)
	testing.expect_value(t, [2]int{caret, anchor}, [2]int{5, 6})
}

// A drop on a full field moves the caret all the same: it shows there.
@(test)
review_text_drop_on_a_full_field_shows_the_caret :: proc(t: ^testing.T) {
	ui := new_ui(`#root { align-items: start } #i { width: 60px; font-size: 16px }`)
	defer sk.destroy(ui)
	n: sk.Node
	sk.mount(ui, sk.col(id = "root", children = {sk.input("wwwwwwwwww", id = "i", ref = &n)}))
	sk.set_max_length(ui, n, 5)
	sk.focus(ui, n)
	sk.key_down(ui, .End)
	sk.update(ui)
	r := sk.rect(ui, n)
	sk.pointer_move(ui, {r.x + 1, r.y + r.h / 2})
	sk.update(ui)
	sk.pointer_drop(ui, {r.x + 1, r.y + r.h / 2}, nil, "zz")
	_, caret := sk.selection(ui, n)
	testing.expect(t, caret < 10)
	testing.expect(t, sk.update(ui), "the caret moved, and nothing is drawn")
}

// A style waiting at the caret of one paragraph stays while the app changes
// another.
@(test)
review_text_pending_style_survives_another_paragraph :: proc(t: ^testing.T) {
	for change in 0 ..< 3 {
		ui := new_ui(RICH_CSS)
		defer sk.destroy(ui)
		a, b: sk.Node
		sk.mount(ui, sk.col(id = "root", children = {
			sk.para(editable = true, children = {sk.span("one")}, ref = &a),
			sk.para(editable = true, children = {sk.span("two")}, ref = &b),
		}))
		sk.update(ui)
		sk.focus(ui, a)
		sk.set_selection(ui, a, 3, 3)
		sk.rich_set_class(ui, a, 3, 3, "b", true)
		switch change {
		case 0: sk.set_text(ui, b, "new")
		case 1: sk.set_selection(ui, b, 1, 1)
		case 2: sk.rich_set_class(ui, b, 0, 3, "b", true)
		}
		sk.text_input(ui, "x")
		testing.expectf(t, sk.rich_has_class(ui, a, 3, 4, "b"), "change %d", change)
	}
}

// An editable paragraph whose spans are all hidden (what shows was deleted) is
// as an empty one: a line high, so that it keeps focus and takes a
// composition. It was 0 px high.
@(test)
review_text_composition_among_hidden_spans :: proc(t: ^testing.T) {
	draw :: proc(spans: []sk.Desc) -> (dark: int, area: [5]i32) {
		ui := new_ui(RICH_CSS + `.hide { display: none } #root { background: #ffffff } #ed { color: #000000 }`)
		defer sk.destroy(ui)
		rich_para(ui, spans)
		sk.set_preedit(ui, "wwwwww")
		c := sk.render(ui)
		defer raster.destroy_canvas(&c)
		for p in c.pixels do if p.r < 100 do dark += 1
		area, _ = sk.ime_area(ui)
		return
	}
	want, want_area := draw({})
	got, area := draw({sk.span("gone", class = "hide")})
	testing.expect(t, want > 200, "an empty paragraph's composition is drawn") // its underline alone is under 100
	testing.expect_value(t, got, want)
	testing.expect_value(t, area, want_area)
}

// Plain prose finds its line breaks by a shortcut (prose_breaks): the lines
// are those of the same text ending in a character the shortcut leaves to
// the Unicode rules.
@(test)
review_text_prose_wraps_as_other_text :: proc(t: ^testing.T) {
	for text in ([?]string{"It's a word, then 2 more. And  spaces   kept 3.", "a b c d e f", "word", " lead, don't stop.  "}) {
		for width in ([?]int{1, 30, 64, 120}) {
			starts: [2][dynamic]i32
			for &list, k in starts {
				list = make([dynamic]i32, context.temp_allocator)
				ui := new_ui(fmt.tprintf("#a {{ width: %dpx; white-space: pre-wrap; overflow-wrap: anywhere }}", width))
				defer sk.destroy(ui)
				n: sk.Node
				sk.mount(ui, sk.col(children = {sk.text(text if k == 0 else strings.concatenate({text, "\n("}, context.temp_allocator), id = "a", ref = &n)}))
				sk.update(ui)
				node := ui.nodes[n.index]
				for l in ui.lines[node.line_first:][:node.line_count] do append(&list, l.start)
			}
			testing.expectf(t, slice.equal(starts[0][:], starts[1][:len(starts[1]) - 1]), "%q at %d px: %v, %v", text, width, starts[0], starts[1])
		}
	}
}

// An undo step holds what its edit changed, not the whole text: hundreds of
// edits of a long text can be undone within the bytes kept (8 MB; 256
// steps of 200 KB would be 50), and each step gives its text back exactly.
@(test)
review_text_undo_steps_of_a_long_text :: proc(t: ^testing.T) {
	ui := new_ui(`#a { width: 200px; height: 40px }`)
	defer sk.destroy(ui)
	n: sk.Node
	sk.mount(ui, sk.col(children = {sk.textarea(strings.repeat("some words\n", 20000, context.temp_allocator), id = "a", ref = &n)}))
	texts := make([dynamic]string)
	defer {
		for s in texts do delete(s)
		delete(texts)
	}
	append(&texts, strings.clone(sk.get_text(ui, n)))
	for k in 0 ..< 100 {
		at := k * 7919 % len(sk.get_text(ui, n))
		switch k % 4 {
		case 0: sk.replace_text(ui, n, at, at, "aé")
		case 1: sk.replace_text(ui, n, at, at + 30, "")
		case 2: sk.replace_text(ui, n, at, at + 5, "other")
		case 3: // one step of several edits
			sk.focus(ui, n)
			sk.set_selection(ui, n, at, at)
			for _ in 0 ..< 3 do sk.text_input(ui, "q")
		}
		append(&texts, strings.clone(sk.get_text(ui, n)))
	}
	sk.focus(ui, n)
	for round in 0 ..< 2 {
		#reverse for s, k in texts[:len(texts) - 1] {
			sk.key_down(ui, .Z, {sk.PRIMARY_MOD})
			if !testing.expectf(t, sk.get_text(ui, n) == s, "undo to step %d, round %d", k, round) do return
		}
		for s, k in texts[1:] {
			sk.key_down(ui, .Z, {sk.PRIMARY_MOD, .Shift})
			if !testing.expectf(t, sk.get_text(ui, n) == s, "redo of step %d, round %d", k, round) do return
		}
	}
}

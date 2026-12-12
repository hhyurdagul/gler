package skald_tests

import "core:fmt"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

// Soft hyphens: invisible and zero-width unless a line breaks there
// (hyphens: manual, the initial value), when the line ends in a hyphen;
// hyphens: none never breaks there; auto adds the patterns' points.
@(test)
hyphens_break_words_with_a_hyphen :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start; font-size: 16px; line-height: 20px; color: #000000 }
.max { display: grid; grid-template-columns: max-content }
.min { display: grid; grid-template-columns: min-content }
.narrow { width: 70px }
#none { hyphens: none }
#auto_min, #auto_narrow { hyphens: auto }
`, {500, 400})
	defer sk.destroy(ui)
	SHY :: "extra\u00ADordinary"
	sk.mount(ui, sk.col(id = "root", children = {
		sk.col(class = "max", children = {sk.text(SHY, id = "shy_w")}),
		sk.col(class = "max", children = {sk.text("extraordinary", id = "plain_w")}),
		sk.text(SHY, id = "manual", class = "narrow"),
		sk.text(SHY, id = "none", class = "narrow"),
		sk.col(class = "max", children = {sk.text("extra\u2010", id = "head")}),
		sk.col(class = "min", children = {sk.text("hyphenation", id = "auto_min")}),
		sk.col(class = "min", children = {sk.text("hyphenation", id = "manual_min")}),
		sk.text("Characteristically", id = "auto_narrow", class = "narrow"),
	}))
	sk.update(ui)
	r :: proc(ui: ^sk.UI, id: string) -> sk.Rect {return sk.rect(ui, sk.find(ui, id))}
	testing.expect_value(t, r(ui, "shy_w").w, r(ui, "plain_w").w)
	testing.expect_value(t, r(ui, "manual").h, 40)
	testing.expect_value(t, r(ui, "none").h, 20)
	testing.expectf(t, r(ui, "auto_min").w < r(ui, "manual_min").w / 2, "auto hyphenation shrinks min-content: %v of %v", r(ui, "auto_min").w, r(ui, "manual_min").w)
	testing.expectf(t, r(ui, "auto_narrow").h >= 40, "a long word hyphenates over lines: %v", r(ui, "auto_narrow").h)

	c := sk.render(ui)
	defer raster.destroy_canvas(&c)
	// The first line of #manual shows "extra" and a hyphen: its ink ends
	// where "extra‐" (U+2010) ends, its second line starts "ordinary".
	ink_end :: proc(c: ^raster.Canvas, x0, y0, w: int) -> int {
		last := -1
		for x in x0 ..< x0 + w do for y in y0 ..< y0 + 20 do if raster.pixel(c, x, y).r < 128 {
			last = x
			break
		}
		return last
	}
	manual, head := r(ui, "manual"), r(ui, "head")
	testing.expect_value(t, ink_end(&c, int(manual.x), int(manual.y), 70) - int(manual.x), ink_end(&c, int(head.x), int(head.y), 70) - int(head.x))
	// A hyphenated line fits its box.
	narrow := r(ui, "auto_narrow")
	testing.expectf(t, ink_end(&c, int(narrow.x), int(narrow.y), 120) < int(narrow.x) + 70, "hyphenated line within 70px")
}

// A right-to-left line broken at a hyphen shows the hyphen at its left:
// the selection highlight and hit testing follow the glyphs as painted.
@(test)
hyphens_right_to_left_selection :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start; background: #ffffff }
#t { width: 60px; direction: rtl; font-size: 16px; line-height: 20px; color: #000000; user-select: text }
#t::selection { background-color: #00ff00 }
`, {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.text("extra\u00ADordinary", id = "t")}))
	node := sk.find(ui, "t")
	sk.update(ui)
	r := sk.rect(ui, node)
	// A click makes the node the selection's, then select "extra".
	sk.pointer_down(ui, {r.x + 5, r.y + 5})
	sk.pointer_up(ui, {r.x + 5, r.y + 5})
	sk.set_selection(ui, node, 0, 5)
	c := sk.render(ui)
	defer raster.destroy_canvas(&c)
	ink0, ink1, hl0, hl1 := -1, -1, -1, -1
	for x in int(r.x) ..< int(r.x + r.w) + 10 do for y in int(r.y) ..< int(r.y) + 20 {
		p := raster.pixel(&c, x, y)
		if p.r < 100 && p.b < 100 && p.g < 100 {
			if ink0 < 0 do ink0 = x
			ink1 = x
		}
		if p.g > 200 && p.r < 100 {
			if hl0 < 0 do hl0 = x
			hl1 = x
		}
	}
	// "extra" ends at the right of the line; the hyphen (left) is not selected.
	testing.expectf(t, hl1 >= ink1 - 1 && hl0 > ink0 + 3, "highlight %d..%d, ink %d..%d", hl0, hl1, ink0, ink1)
	// A click just right of "e" (about 9 px wide) lands after it.
	sk.pointer_down(ui, {f32(hl0) + 10, r.y + 10})
	sk.pointer_up(ui, {f32(hl0) + 10, r.y + 10})
	caret, _ := sk.selection(ui, node)
	testing.expect_value(t, caret, 1)
}

// A word beside punctuation that is not a letter (curly quotes, an ellipsis)
// or a no-break space is still a word of ASCII letters: it hyphenates. One
// beside an accented letter is left alone.
@(test)
hyphens_auto_works_beside_curly_punctuation :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start; font-size: 16px; line-height: 20px; color: #000000 }
.min { display: grid; grid-template-columns: min-content }
.auto { hyphens: auto }
`, {500, 400})
	defer sk.destroy(ui)
	words := [?]string{"hyphenation", "\u201Chyphenation\u201D", "hyphenation\u2026", "\u00A0hyphenation", "hyphenation\u00E9"}
	kids := make([dynamic]sk.Desc, context.temp_allocator)
	for w, k in words {
		append(&kids, sk.col(class = "min", children = {sk.text(w, id = fmt.tprintf("m%d", k))}))
		append(&kids, sk.col(class = "min auto", children = {sk.text(w, id = fmt.tprintf("a%d", k))}))
	}
	sk.mount(ui, sk.col(id = "root", children = kids[:]))
	sk.update(ui)
	for w, k in words {
		manual := sk.rect(ui, sk.find(ui, fmt.tprintf("m%d", k))).w
		auto := sk.rect(ui, sk.find(ui, fmt.tprintf("a%d", k))).w
		if k == 4 {
			testing.expectf(t, auto == manual, "%q beside an accented letter is left alone: %v of %v", w, auto, manual)
		} else {
			testing.expectf(t, auto < manual * 0.6, "%q hyphenates: min-content %v of %v", w, auto, manual)
		}
	}
}

package skald_tests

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

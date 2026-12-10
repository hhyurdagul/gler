package skald_tests

import "core:testing"
import sk "../skald"
import raster "../skald/raster"

// text-transform, word-spacing, tab-size and word-break measured through
// intrinsic widths (a one-column grid sized min- or max-content).
@(test)
text_basics_change_widths :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start }
.max { display: grid; grid-template-columns: max-content }
.min { display: grid; grid-template-columns: min-content }
#up { text-transform: uppercase }
#ws { word-spacing: 10px }
#tab4 { white-space: pre; tab-size: 4 }
#tab8 { white-space: pre }
#spaces { white-space: pre }
#ba { word-break: break-all }
#ka { word-break: keep-all }
`, {800, 600})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.col(class = "max", children = {sk.text("abc", id = "low")}),
		sk.col(class = "max", children = {sk.text("abc", id = "up")}),
		sk.col(class = "max", children = {sk.text("a b c", id = "plain")}),
		sk.col(class = "max", children = {sk.text("a b c", id = "ws")}),
		sk.col(class = "max", children = {sk.text("a\tb", id = "tab4")}),
		sk.col(class = "max", children = {sk.text("a\tb", id = "tab8")}),
		sk.col(class = "max", children = {sk.text("    ", id = "spaces")}),
		sk.col(class = "min", children = {sk.text("abcdefgh", id = "ba")}),
		sk.col(class = "max", children = {sk.text("abcdefgh", id = "ba_max")}),
		sk.col(class = "min", children = {sk.text("日本語", id = "ka")}),
		sk.col(class = "max", children = {sk.text("日本語", id = "ka_max")}),
	}))
	sk.update(ui)
	w :: proc(ui: ^sk.UI, id: string) -> f32 {return sk.rect(ui, sk.find(ui, id)).w}
	testing.expectf(t, w(ui, "up") > w(ui, "low"), "uppercase is wider: %v vs %v", w(ui, "up"), w(ui, "low"))
	testing.expectf(t, abs(w(ui, "ws") - w(ui, "plain") - 20) < 0.01, "two spaces 10px wider each: %v vs %v", w(ui, "ws"), w(ui, "plain"))
	// The tab reaches the next stop: 4 spaces sooner with tab-size 4 than 8.
	testing.expectf(t, abs(w(ui, "tab8") - w(ui, "tab4") - w(ui, "spaces")) < 0.01, "tab stops: %v %v (4 spaces %v)", w(ui, "tab8"), w(ui, "tab4"), w(ui, "spaces"))
	testing.expectf(t, w(ui, "ba") < w(ui, "ba_max") / 4, "break-all breaks between letters: %v of %v", w(ui, "ba"), w(ui, "ba_max"))
	testing.expectf(t, w(ui, "ka") == w(ui, "ka_max"), "keep-all keeps ideographs together: %v of %v", w(ui, "ka"), w(ui, "ka_max"))
}

// text-indent, line-clamp and text-align: justify, on wrapped lines.
@(test)
text_basics_place_lines :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start }
.p { width: 200px; font-size: 16px; line-height: 20px; color: #000000 }
#ind { text-indent: 40px }
#clamp { line-clamp: 2 }
#just { text-align: justify }
`, {400, 400})
	defer sk.destroy(ui)
	TEXT :: "Words wrap onto several lines in this paragraph of plain text here."
	sk.mount(ui, sk.col(id = "root", children = {
		sk.text(TEXT, id = "ind", class = "p"),
		sk.text(TEXT, id = "clamp", class = "p"),
		sk.text(TEXT, id = "just", class = "p"),
		sk.text(TEXT, id = "plain", class = "p"),
	}))
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "clamp")).h, 40)
	c := sk.render(ui)
	defer raster.destroy_canvas(&c)
	// The first ink column and the last on a node's first line.
	extent :: proc(c: ^raster.Canvas, r: sk.Rect) -> (first, last: int) {
		first, last = -1, -1
		for x in int(r.x) ..< int(r.x + r.w) {
			for y in int(r.y) ..< int(r.y) + 20 do if raster.pixel(c, x, y).r < 128 {
				if first < 0 do first = x
				last = x
				break
			}
		}
		return
	}
	ind, plain := sk.rect(ui, sk.find(ui, "ind")), sk.rect(ui, sk.find(ui, "plain"))
	ind_first, _ := extent(&c, ind)
	plain_first, plain_last := extent(&c, plain)
	testing.expectf(t, ind_first - int(ind.x) >= 40 && plain_first - int(plain.x) < 5, "indent: first ink at %d vs %d", ind_first - int(ind.x), plain_first - int(plain.x))
	just := sk.rect(ui, sk.find(ui, "just"))
	_, just_last := extent(&c, just)
	testing.expectf(t, just_last >= int(just.x + just.w) - 3 && plain_last < int(plain.x + plain.w) - 6, "justified line ends at %d of %v (plain %d)", just_last - int(just.x), just.w, plain_last - int(plain.x))
}

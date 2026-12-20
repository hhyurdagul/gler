package skald_tests

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

// The text caches belong to the UI's allocator, not to whatever allocator is
// current when they first fill (a UI on an arena, its first update under a
// scratch allocator).
@(test)
text_caches_use_the_ui_allocator :: proc(t: ^testing.T) {
	backing := make([]byte, 64 * mem.Megabyte)
	defer delete(backing)
	arena: mem.Arena
	mem.arena_init(&arena, backing)
	ui := sk.create({size = {300, 100}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true}, mem.arena_allocator(&arena))
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.text("Hello caches \u65e5\u672c")}))
	scratch: mem.Scratch
	testing.expect_value(t, mem.scratch_init(&scratch, 4 * mem.Megabyte), nil)
	defer mem.scratch_destroy(&scratch)
	{
		context.allocator = mem.scratch_allocator(&scratch)
		sk.update(ui)
		c := sk.render(ui)
		raster.destroy_canvas(&c)
	}
	testing.expect(t, len(ui.fonts.breaks) > 0 && len(ui.fonts.shaped) > 0)
	testing.expect_value(t, ui.fonts.breaks.allocator.data, ui.allocator.data)
	testing.expect_value(t, ui.fonts.shaped.allocator.data, ui.allocator.data)
	testing.expect_value(t, ui.fonts.color_glyphs.allocator.data, ui.allocator.data)
	testing.expect_value(t, ui.fonts.fallback.allocator.data, ui.allocator.data)
}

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

// line-clamp's last line ends in "…" within the box, placed as the line
// was: right-aligned and right-to-left lines too.
@(test)
text_basics_clamped_line_fits :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start; background: #ffffff }
.c { width: 50px; font-size: 16px; line-height: 20px; color: #000000; line-clamp: 1 }
#rtl { direction: rtl }
#right { text-align: right }
#center { text-align: center }
`, {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.text("abc def", id = "rtl", class = "c"),
		sk.text("abc def", id = "right", class = "c"),
		sk.text("abc def", id = "center", class = "c"),
	}))
	sk.update(ui)
	c := sk.render(ui)
	defer raster.destroy_canvas(&c)
	for id in ([]string{"rtl", "right", "center"}) {
		r := sk.rect(ui, sk.find(ui, id))
		first, last := ink_columns(&c, r, 120)
		testing.expectf(t, first >= int(r.x) && last >= 0 && last < int(r.x + r.w), "%s: ink %d..%d in a box %v..%v", id, first, last, r.x, r.x + r.w)
	}
	// The right-aligned one ends at the box's end.
	r := sk.rect(ui, sk.find(ui, "right"))
	_, last := ink_columns(&c, r, 120)
	testing.expectf(t, last >= int(r.x + r.w) - 3, "right-aligned \"…\" ends at %d of %v", last, r.x + r.w)
}

// The first and last columns with dark ink on a node's first line (20px),
// scanning `w` px from its left (-1 when none).
@(private = "file")
ink_columns :: proc(c: ^raster.Canvas, r: sk.Rect, w: int, line := 0) -> (first, last: int) {
	first, last = -1, -1
	for x in max(int(r.x) - w / 2, 0) ..< min(int(r.x) + w, c.w) {
		for y in int(r.y) + 20 * line ..< int(r.y) + 20 * (line + 1) do if raster.pixel(c, x, y).r < 128 {
			if first < 0 do first = x
			last = x
			break
		}
	}
	return
}

// Justified lines widen no-break spaces too, and still fill the line
// exactly; tab stops count from each line's start, so a wrapped line
// measures as it paints.
@(test)
text_basics_justify_and_tabs_fit :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start; background: #ffffff }
.p { font-size: 16px; line-height: 20px; color: #000000 }
#nbsp { width: 150px; text-align: justify }
#tabs { width: 70px; tab-size: 4; text-align: right }
`, {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.text("aa\u00A0bb cc dd ee ff gg hh ii jj kk", id = "nbsp", class = "p"),
		sk.text("abcdefg hij\tk", id = "tabs", class = "p"),
	}))
	sk.update(ui)
	c := sk.render(ui)
	defer raster.destroy_canvas(&c)
	nbsp := sk.rect(ui, sk.find(ui, "nbsp"))
	_, last := ink_columns(&c, nbsp, 200)
	testing.expectf(t, last < int(nbsp.x + nbsp.w) && last >= int(nbsp.x + nbsp.w) - 3, "justified line ends at %d of %v", last, nbsp.x + nbsp.w)
	tabs := sk.rect(ui, sk.find(ui, "tabs"))
	lines := int(tabs.h) / 20
	testing.expectf(t, lines >= 2, "the tab text wraps: %v", tabs.h)
	for k in 0 ..< lines {
		_, end := ink_columns(&c, tabs, 140, k)
		testing.expectf(t, end < int(tabs.x + tabs.w) && end >= int(tabs.x + tabs.w) - 3, "line %d ends at %d of %v", k, end, tabs.x + tabs.w)
	}
}

// word-break: break-all breaks between letters only: not around no-break
// spaces or before punctuation.
@(test)
text_basics_break_all_keeps_glue :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start }
.max { display: grid; grid-template-columns: max-content }
.min { display: grid; grid-template-columns: min-content }
.ba { word-break: break-all }
`, {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.col(class = "min", children = {sk.text("x\u00A0x", id = "nb_min", class = "ba")}),
		sk.col(class = "max", children = {sk.text("x\u00A0x", id = "nb_max", class = "ba")}),
		sk.col(class = "min", children = {sk.text("aa!", id = "p_min", class = "ba")}),
		sk.col(class = "max", children = {sk.text("a!", id = "p_max", class = "ba")}),
	}))
	sk.update(ui)
	w :: proc(ui: ^sk.UI, id: string) -> f32 {return sk.rect(ui, sk.find(ui, id)).w}
	testing.expectf(t, w(ui, "nb_min") == w(ui, "nb_max"), "no-break space glues: min %v, max %v", w(ui, "nb_min"), w(ui, "nb_max"))
	testing.expectf(t, w(ui, "p_min") == w(ui, "p_max"), "no break before '!': min %v, \"a!\" %v", w(ui, "p_min"), w(ui, "p_max"))
}

// A line drawn again where it was takes the masks it took before without
// asking the glyph cache for each: they still count as drawn, so a cache
// trimmed by text at other sizes frees those first and keeps the line's
// (it does not rasterize them again every few frames).
@(test)
text_line_masks_stay_cached_while_drawn :: proc(t: ^testing.T) {
	ui := new_ui("", {1800, 400})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.text("Kept", id = "keep"), sk.text("Hamburg", id = "t")}))
	set_size :: proc(ui: ^sk.UI, k: int) {
		sk.add_stylesheet(ui, "size.css", fmt.tprintf("#root {{ align-items: start }} #keep {{ font-size: 40px; line-height: 1; color: #000000 }} #t {{ font-size: %vpx; line-height: 1; color: #000000 }}", 300 + f32(k)))
	}
	masks :: proc(ui: ^sk.UI, out: ^map[rawptr]bool) {
		for key, g in ui.fonts.glyphs do if key.size == 40 * 64 && len(g.alpha) > 0 do out[raw_data(g.alpha)] = true
	}
	set_size(ui, 0)
	c := sk.render(ui)
	raster.destroy_canvas(&c)
	before := make(map[rawptr]bool, context.temp_allocator)
	masks(ui, &before)
	testing.expect(t, len(before) > 0, "the line's masks are cached")
	epoch := ui.fonts.atlas_epoch
	for k in 1 ..< 30 { // a size of #t is about 0.5 MB of masks: the budget is crossed within ten
		set_size(ui, k)
		c = sk.render(ui)
		raster.destroy_canvas(&c)
	}
	testing.expect(t, ui.fonts.atlas_epoch != epoch, "the glyph cache was trimmed")
	after := make(map[rawptr]bool, context.temp_allocator)
	masks(ui, &after)
	for p in before do testing.expectf(t, p in after, "a mask of the line drawn in every frame was freed")
}

// Rendering the same text at many font sizes (a transition does) keeps the
// rasterized glyph cache within its budget: the least recently drawn masks
// are freed, the atlases are told, and a freed size renders the same again.
@(test)
text_glyph_cache_stays_within_budget :: proc(t: ^testing.T) {
	ui := new_ui("", {1800, 100})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.text("Hamburg", id = "t")}))
	set_size :: proc(ui: ^sk.UI, k: int) {
		sk.add_stylesheet(ui, "size.css", fmt.tprintf("#root {{ align-items: start }} #t {{ font-size: %vpx; line-height: 1; color: #000000 }}", 300 + f32(k)))
	}
	set_size(ui, 0)
	first := sk.render(ui)
	defer raster.destroy_canvas(&first)
	epoch := ui.fonts.atlas_epoch
	evicted := false
	for k in 1 ..< 30 { // a size is about 0.5 MB of masks: the budget is crossed within ten
		set_size(ui, k)
		sk.update(ui)
		testing.expectf(t, ui.fonts.glyph_bytes <= sk.GLYPH_CACHE_BYTES, "size %d: %d bytes cached of %d", k, ui.fonts.glyph_bytes, sk.GLYPH_CACHE_BYTES)
		evicted ||= ui.fonts.atlas_epoch != epoch
		c := sk.render(ui)
		raster.destroy_canvas(&c)
	}
	testing.expect(t, evicted, "freed masks reach the atlases (atlas_epoch)")
	// The count tracks what the map holds.
	bytes := 0
	for key, g in ui.fonts.glyphs do bytes += size_of(key) + size_of(g) + len(g.alpha)
	testing.expect_value(t, ui.fonts.glyph_bytes, bytes)
	// The first size, long freed, rasterizes again to the same pixels.
	set_size(ui, 0)
	again := sk.render(ui)
	defer raster.destroy_canvas(&again)
	testing.expect(t, slice.equal(first.pixels, again.pixels), "a re-rendered size shows the same pixels")
}

// Over its limit a text cache frees the entries no recent frame asked for,
// least recently used first, and keeps the last layout's working set: a
// layout bigger than the limit still hits its caches (clearing everything
// made every update past the limit start from nothing).
@(test)
text_caches_trim_only_stale_entries :: proc(t: ^testing.T) {
	ui := new_ui(`#root { width: 300px }`)
	defer sk.destroy(ui)
	ui.fonts.shape_limit = 40
	ui.fonts.break_limit = 1500
	many := make([]sk.Desc, 120, context.temp_allocator)
	for &d, i in many do d = sk.text(fmt.tprintf("distinct line %d of the working set", i))
	sk.mount(ui, sk.col(id = "root", children = many))
	sk.update(ui)
	shapes, bytes := len(ui.fonts.shaped), ui.fonts.break_bytes
	testing.expect(t, shapes > ui.fonts.shape_limit && bytes > ui.fonts.break_limit)
	sk.update(ui) // idle: the working set of the last layout stays
	testing.expect_value(t, len(ui.fonts.shaped), shapes)
	testing.expect_value(t, ui.fonts.break_bytes, bytes)

	// A small tree replaces it; two frames on, the old entries are stale and
	// go down to half the limit, the new tree's stay.
	for _ in 0 ..< 3 {
		sk.remove(ui, sk.find(ui, "root"))
		sk.mount(ui, sk.col(id = "root", children = {sk.text("small text")}))
		sk.update(ui)
	}
	testing.expectf(t, len(ui.fonts.shaped) <= ui.fonts.shape_limit / 2, "shapes %d", len(ui.fonts.shaped))
	testing.expectf(t, ui.fonts.break_bytes <= ui.fonts.break_limit / 2, "break bytes %d", ui.fonts.break_bytes)
	kept := false
	for k in ui.fonts.shaped do kept ||= k.text == "small text"
	testing.expect(t, kept)
	kept = "small text" in ui.fonts.breaks
	testing.expect(t, kept)
}

// Glyph masks blend through Skia's text contrast and gamma (raster.text_table),
// as Chromium on Linux draws text: the same text in white on black, black
// on white, grey and red on white and blue on black. Where white text
// blends to w, the others blend to what Chromium 158 draws there (its
// masks, whatever their coverage, take the same tables).
@(test)
text_blends_through_the_text_contrast :: proc(t: ^testing.T) {
	Case :: struct {
		color, background: string,
		channel:           int,
		want:              [7]u8, // where white text blends to 32, 64 ... 224
	}
	cases := []Case {
		{"#000000", "#ffffff", 0, {233, 206, 176, 145, 112, 78, 42}},
		{"#808080", "#ffffff", 0, {243, 229, 212, 196, 179, 162, 144}},
		{"#ff0000", "#ffffff", 1, {232, 205, 173, 142, 107, 73, 36}},
		{"#4080ff", "#000000", 2, {24, 53, 86, 118, 153, 187, 222}},
	}
	draw :: proc(color, background: string) -> raster.Canvas {
		ui := new_ui(fmt.tprintf(":root {{ background: %s; color: %s }} #root {{ padding: 4px; align-items: flex-start }} .s {{ font-size: 9px }} .m {{ font-size: 12px }} .l {{ font-size: 16px }}", background, color), {720, 80})
		defer sk.destroy(ui)
		sk.mount(ui, sk.col(id = "root", children = {
			sk.text("The quick brown fox jumps over the lazy dog 0123456789 ABCDEFGHIJKLMNOPQRSTUVWXYZ", class = "s"),
			sk.text("The quick brown fox jumps over the lazy dog 0123456789 abcdefghijklmnopqrstuvwxyz", class = "m"),
			sk.text("The quick brown fox jumps over the lazy dog 0123456789", class = "l"),
		}))
		return sk.render(ui, context.temp_allocator)
	}
	white := draw("#ffffff", "#000000")
	for c in cases {
		other := draw(c.color, c.background)
		seen: [7]int
		for p, k in white.pixels {
			level := int(p.r)
			if level % 32 != 0 || level == 0 do continue
			i := level / 32 - 1
			seen[i] += 1
			got := other.pixels[k][c.channel]
			testing.expectf(t, abs(int(got) - int(c.want[i])) <= 2, "%s on %s: where white text is %d, got %d, want %d", c.color, c.background, level, got, c.want[i])
		}
		for n, i in seen do testing.expectf(t, n > 0, "no pixel of white text blends to %d", (i + 1) * 32)
	}
}

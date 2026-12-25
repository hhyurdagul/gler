package gler_tests

import "core:fmt"
import "core:testing"
import "../gler"
import raster "../gler/raster"

// An unblurred shadow under transparent text is the text itself, moved.
@(test)
text_shadow_offsets_the_glyphs :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { background: #ffffff }
.t { position: absolute; top: 10px; font-size: 30px; line-height: 40px }
#shadow { left: 10px; color: transparent; text-shadow: 7px 5px 0 #ff0000 }
#solid { left: 217px; top: 15px; color: #ff0000 }
`)
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	gler.add(ui, root, gler.text("Hag", id = "shadow", class = "t"))
	gler.add(ui, root, gler.text("Hag", id = "solid", class = "t"))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	ink := 0
	for y in 0 ..< 80 do for x in 0 ..< 150 {
		a, b := raster.pixel(&c, x, y), raster.pixel(&c, x + 200, y)
		if a != b {
			testing.expectf(t, false, "%d,%d: shadow %v, text %v", x, y, a.rgb, b.rgb)
			return
		}
		if a.g < 128 do ink += 1
	}
	testing.expect(t, ink > 100)
}

// A blur radius spreads the shadow (sigma = half of it) past the glyphs and
// lowers its peak; the ink stays about the same.
@(test)
text_shadow_blurs :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { background: #ffffff }
.t { position: absolute; top: 20px; font-size: 30px; line-height: 40px; color: transparent }
#sharp { left: 10px; text-shadow: 0 0 0 #000000 }
#soft { left: 210px; text-shadow: 0 0 8px #000000 }
`)
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	gler.add(ui, root, gler.text("Hag", id = "sharp", class = "t"))
	gler.add(ui, root, gler.text("Hag", id = "soft", class = "t"))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	Stats :: struct {
		ink:      f32,
		darkest:  u8,
		top, bot: int,
	}
	measure :: proc(c: ^raster.Canvas, x0: int) -> (s: Stats) {
		s.darkest, s.top, s.bot = 255, 1000, -1
		for y in 0 ..< 100 do for x in x0 ..< x0 + 180 {
			v := raster.pixel(c, x, y).r
			s.ink += f32(255 - v)
			s.darkest = min(s.darkest, v)
			if v < 250 do s.top, s.bot = min(s.top, y), max(s.bot, y)
		}
		return
	}
	sharp, soft := measure(&c, 0), measure(&c, 200)
	testing.expectf(t, abs(soft.ink - sharp.ink) / sharp.ink < 0.03, "ink %v vs %v", soft.ink, sharp.ink)
	testing.expectf(t, soft.darkest > 60, "a blurred peak of %d", soft.darkest)
	testing.expect_value(t, sharp.darkest, 0)
	// Sigma 4px: thin strokes' blur stays visible ~5px past the glyphs.
	testing.expectf(t, sharp.top - soft.top >= 4 && soft.bot - sharp.bot >= 4, "rows %v..%v vs %v..%v", soft.top, soft.bot, sharp.top, sharp.bot)
}

@(test)
text_shadow_inherits_currentcolor :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { background: #ffffff; color: #ff0000; text-shadow: 30px 0 }
#child { position: absolute; left: 10px; top: 10px; font-size: 30px; color: #0000ff }
`)
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	child := gler.add(ui, root, gler.text("I", id = "child"))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	// The shadow takes the child's color (CSS keeps currentcolor), not red.
	blue := 0
	for y in 0 ..< 60 do for x in 35 ..< 60 {
		p := raster.pixel(&c, x, y)
		testing.expectf(t, p.b >= p.r, "%d,%d: %v", x, y, p.rgb)
		if p.b == 255 && p.r < 64 do blue += 1
	}
	testing.expect(t, blue > 20)
	testing.expect_value(t, gler.computed_records(ui, child).text_shadows.items[0].color, gler.Color{0, 0, 255, 255})
}

@(test)
text_shadow_parse_errors :: proc(t: ^testing.T) {
	ui := new_ui("")
	defer gler.destroy(ui)
	for css in ([]string{
		"text { text-shadow: inset 1px 1px red }",
		"text { text-shadow: 1px 1px 1px 1px red }",
		"text { text-shadow: 1px 1px -2px red }",
		"text { text-shadow: 1px }",
		"text { text-shadow: 1px 1px, }",
	}) {
		testing.expectf(t, len(gler.add_stylesheet(ui, "bad.css", css)) == 1, "%s", css)
	}
	testing.expect_value(t, len(gler.add_stylesheet(ui, "ok.css", "text { text-shadow: none } col { text-shadow: red 1px 2px 3px, 0 0 1em }")), 0)
}

// Decoration rows Chromium paints for Inter (the column through the spaces
// of "x     x"; tops at 20 + 90 per row of five).
@(test)
decorations_match_chromium :: proc(t: ^testing.T) {
	Case :: struct {
		font_size: int,
		deco:      string,
		rows:      []int,
	}
	cases := []Case {
		{16, "underline", {19}},
		{16, "line-through", {12}},
		{16, "overline", {1}},
		{16, "underline; text-decoration-thickness: from-font", {19}},
		{40, "underline", {46, 47, 48, 49}},
		{40, "line-through", {29, 30, 31, 32}},
		{40, "overline", {1, 2, 3, 4}},
		{40, "underline; text-decoration-thickness: from-font", {46, 47}},
		{40, "line-through; text-decoration-thickness: from-font", {30, 31}},
		{23, "underline", {27, 28}},
		{23, "line-through", {17, 18}},
		{23, "overline", {1, 2}},
		{23, "underline; text-decoration-thickness: from-font", {26}},
		{23, "line-through; text-decoration-thickness: from-font", {17}},
	}
	for cs in cases {
		lh := cs.font_size * 3 / 2
		ui := new_ui(fmt.tprintf("#root {{ background: #ffffff }} #d {{ position: absolute; left: 20px; top: 20px; white-space: pre; color: #000000; font-size: %dpx; line-height: %dpx; text-decoration: %s }}", cs.font_size, lh, cs.deco))
		root := gler.mount(ui, gler.col(id = "root"))
		gler.add(ui, root, gler.text("x\u00a0\u00a0\u00a0\u00a0\u00a0x", id = "d"))
		c := gler.render(ui)
		rows: [dynamic]int
		defer delete(rows)
		for y in 0 ..< lh do if raster.pixel(&c, 20 + cs.font_size, 20 + y).r < 250 do append(&rows, y)
		testing.expectf(t, slice_equal(rows[:], cs.rows), "%dpx %s: rows %v, want %v", cs.font_size, cs.deco, rows[:], cs.rows)
		raster.destroy_canvas(&c)
		gler.destroy(ui)
	}
}

@(private = "file")
slice_equal :: proc(a, b: []int) -> bool {
	if len(a) != len(b) do return false
	for v, k in a do if v != b[k] do return false
	return true
}

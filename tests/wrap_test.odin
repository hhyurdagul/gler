package gler_tests

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "../gler"
import raster "../gler/raster"

@(private = "file")
line_height :: proc(ui: ^gler.UI, id: string) -> f32 {
	// One line of the node's text: the height of a single-word text in its style.
	return gler.rect(ui, gler.find(ui, id)).h
}

@(test)
text_wraps_to_its_width :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { width: 120px; align-items: stretch }
#one { }
#para { }
#breaks { }
#long { }
#anywhere { overflow-wrap: anywhere }
#breakword { overflow-wrap: break-word }
`, {400, 400})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.text("Word", id = "one"),
		gler.text("The quick brown fox jumps over the lazy dog", id = "para"),
		gler.text("a\n\nb", id = "breaks"),
		gler.text("Supercalifragilisticexpialidocious", id = "long"),
		gler.text("Supercalifragilisticexpialidocious", id = "anywhere"),
		gler.text("Supercalifragilisticexpialidocious", id = "breakword"),
	}))
	gler.update(ui)
	lh := line_height(ui, "one")
	lines :: proc(ui: ^gler.UI, id: string, lh: f32) -> int {
		return int(gler.rect(ui, gler.find(ui, id)).h / lh + 0.5)
	}
	// Stretched to 120px: the paragraph wraps at spaces onto several lines.
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "para")).w, 120)
	testing.expectf(t, lines(ui, "para", lh) >= 3, "para lines %d", lines(ui, "para", lh))
	// '\n' always breaks, empty lines included.
	testing.expect_value(t, lines(ui, "breaks", lh), 3)
	// A word longer than the line overflows (normal) or breaks between characters.
	testing.expect_value(t, lines(ui, "long", lh), 1)
	testing.expectf(t, lines(ui, "anywhere", lh) >= 2, "anywhere lines %d", lines(ui, "anywhere", lh))
	testing.expectf(t, lines(ui, "breakword", lh) >= 2, "break-word lines %d", lines(ui, "breakword", lh))

	// A click on the second line lands in the second line's text.
	para := gler.rect(ui, gler.find(ui, "para"))
	gler.pointer_down(ui, {para.x + 1, para.y + lh * 1.5})
	gler.pointer_up(ui, {para.x + 1, para.y + lh * 1.5})
	gler.key_down(ui, .Right) // nothing: text nodes have no caret; the press placed the selection anchor
	tree := gler.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, !strings.contains(tree, `#para "The quick brown fox jumps over the lazy dog" selection`), "a click selects nothing:\n%s", tree)

	// Collapsing values are refused with a pointer to the supported ones.
	errs := gler.add_stylesheet(ui, "bad.css", `#one { white-space: nowrap }`)
	testing.expect_value(t, len(errs), 1)
	if len(errs) == 1 do testing.expect(t, strings.contains(errs[0].message, "use pre-wrap"))
}

@(test)
min_content_follows_overflow_wrap :: proc(t: ^testing.T) {
	// In a row too narrow for them, wrapping text shrinks to its longest word;
	// with overflow-wrap: anywhere, down to the space it gets.
	ui := new_ui(`
#row { flex-direction: row; width: 40px; align-items: flex-start }
#a { }
#b { overflow-wrap: anywhere }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.row(id = "row", children = {gler.text("Wide words", id = "a"), gler.text("Wide words", id = "b")}))
	gler.update(ui)
	a := gler.rect(ui, gler.find(ui, "a"))
	b := gler.rect(ui, gler.find(ui, "b"))
	testing.expectf(t, a.w > 30, "a keeps its longest word: %v", a.w)
	testing.expectf(t, b.w < a.w, "b (%v) shrinks below a's longest word (%v)", b.w, a.w)
}

@(test)
textarea_edits_multiple_lines :: proc(t: ^testing.T) {
	commands := `
fill #notes "one\ntwo"
expect #notes "one\ntwo"
key enter
type "three"
expect #notes "one\ntwo\nthree"
key home right right up
type "!"
expect #notes "one\ntw!o\nthree"
key down end
type "?"
expect #notes "one\ntw!o\nthree?"
key primary+home
type ">"
expect #notes ">one\ntw!o\nthree?"
key primary+enter
expect #status "submitted"
`
	ui := gler.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, commands_name = "notes.txt", commands = commands})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.textarea(id = "notes", placeholder = "Notes"), gler.text("", id = "status")}))
	status := gler.find(ui, "status")
	for gler.wait(ui) {
		for ev in gler.poll(ui) do if ev.kind == .Submit do gler.set_text(ui, status, "submitted")
	}
	testing.expect_value(t, gler.run_failure(ui), "")
}

@(test)
textarea_wraps_scrolls_and_clips :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
#notes { width: 120px; height: 60px; color: #000000; border: none; padding: 0; background: #ffffff }
`, {200, 200})
	defer gler.destroy(ui)
	long := "The quick brown fox jumps over the lazy dog and keeps running far away"
	gler.mount(ui, gler.col(children = {gler.textarea(long, id = "notes")}))
	notes := gler.find(ui, "notes")
	gler.update(ui)
	r := gler.rect(ui, notes)
	testing.expect_value(t, r.h, 60) // the box keeps its size; the text scrolls inside

	// Wheel over it scrolls the text until its end.
	testing.expect(t, gler.pointer_wheel(ui, {r.x + 10, r.y + 10}, {0, 40}))
	for _ in 0 ..< 20 do gler.pointer_wheel(ui, {r.x + 10, r.y + 10}, {0, 40})
	testing.expect(t, !gler.pointer_wheel(ui, {r.x + 10, r.y + 10}, {0, 40}))

	// Nothing is drawn outside the box.
	canvas := gler.render(ui)
	defer raster.destroy_canvas(&canvas)
	for y in int(r.y + r.h) ..< 200 {
		for x in 0 ..< 200 {
			if raster.pixel(&canvas, x, y) != {255, 255, 255, 255} {
				testing.expectf(t, false, "ink at (%d,%d) below the textarea", x, y)
				return
			}
		}
	}

	// Paste keeps line breaks in a textarea, makes them spaces in an input.
	gler.add(ui, gler.root(ui), gler.input(id = "line"))
	gler.focus(ui, notes)
	gler.set_selection(ui, notes, 0, 3)
	gler.key_down(ui, .C, {gler.PRIMARY_MOD})
	gler.set_text(ui, notes, "a\nb")
	gler.set_selection(ui, notes, 0, 3)
	gler.key_down(ui, .C, {gler.PRIMARY_MOD})
	gler.focus(ui, gler.find(ui, "line"))
	gler.key_down(ui, .V, {gler.PRIMARY_MOD})
	testing.expect_value(t, gler.get_text(ui, gler.find(ui, "line")), "a b")
	gler.focus(ui, notes)
	gler.set_selection(ui, notes, 3, 3)
	gler.key_down(ui, .V, {gler.PRIMARY_MOD})
	testing.expect_value(t, gler.get_text(ui, notes), "a\nba\nb")
}

// Unicode line breaking (UAX #14, as Chromium): after hyphens and spaces,
// between ideographs but not before a closing 。, never after a slash
// before a letter. A grid track sized min-content measures the widest
// unbreakable run.
@(test)
text_breaks_at_unicode_opportunities :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start }
.min { display: grid; grid-template-columns: min-content }
.max { display: grid; grid-template-columns: max-content }
#wrapped { width: 130px; font-size: 16px; line-height: 22px }
`, {800, 600})
	defer gler.destroy(ui)
	TEXTS :: [?]string{"state-of-the-art", "path/to/file.txt", "日本語", "語。", "Hello, world!"}
	gler.mount(ui, gler.col(id = "root", children = {
		gler.col(class = "min", children = {gler.text(TEXTS[0], id = "min0")}),
		gler.col(class = "max", children = {gler.text(TEXTS[0], id = "max0")}),
		gler.col(class = "min", children = {gler.text(TEXTS[1], id = "min1")}),
		gler.col(class = "max", children = {gler.text(TEXTS[1], id = "max1")}),
		gler.col(class = "min", children = {gler.text(TEXTS[2], id = "min2")}),
		gler.col(class = "max", children = {gler.text(TEXTS[2], id = "max2")}),
		gler.col(class = "min", children = {gler.text(TEXTS[3], id = "min3")}),
		gler.col(class = "max", children = {gler.text(TEXTS[3], id = "max3")}),
		gler.col(class = "min", children = {gler.text(TEXTS[4], id = "min4")}),
		gler.col(class = "max", children = {gler.text(TEXTS[4], id = "max4")}),
		gler.text("A well-known state-of-the-art long-term solution", id = "wrapped"),
	}))
	gler.update(ui)
	w :: proc(ui: ^gler.UI, id: string) -> f32 {return gler.rect(ui, gler.find(ui, id)).w}
	testing.expectf(t, w(ui, "min0") < w(ui, "max0") / 2, "hyphens break: min %v max %v", w(ui, "min0"), w(ui, "max0"))
	testing.expectf(t, w(ui, "min1") == w(ui, "max1"), "slashes before letters do not break: min %v max %v", w(ui, "min1"), w(ui, "max1"))
	testing.expectf(t, w(ui, "min2") < w(ui, "max2") / 2, "ideographs break: min %v max %v", w(ui, "min2"), w(ui, "max2"))
	testing.expectf(t, w(ui, "min3") == w(ui, "max3"), "no break before 。: min %v max %v", w(ui, "min3"), w(ui, "max3"))
	testing.expectf(t, w(ui, "min4") < w(ui, "max4"), "spaces break: min %v max %v", w(ui, "min4"), w(ui, "max4"))
	// Chromium: "A well-known" / "state-of-the-art" / "long-term" / "solution".
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "wrapped")).h, 4 * 22)
}

// The bytes of text the shape cache holds: what was shaped since the UI
// started, each text once (the cache trims only at the next update).
@(private = "file")
shaped_bytes :: proc(ui: ^gler.UI) -> (n: int) {
	for k in ui.fonts.shaped do n += len(k.text)
	return
}

// A wrapping paragraph with tabs shapes once: tab stops count from each
// line's start, and the cost stays linear in the text (it once reshaped
// the whole remaining paragraph for every line: about 250 times the
// text for these 500 lines, where shaping it with and without tab stops is
// twice).
@(test)
wrap_tabs_are_linear :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start }
#small { width: 100px; tab-size: 4; font-size: 16px; line-height: 20px }
#big { width: 300px; font-size: 16px; line-height: 20px }
`, {400, 400})
	defer gler.destroy(ui)
	big := strings.builder_make()
	defer strings.builder_destroy(&big)
	for k in 0 ..< 4000 do fmt.sbprintf(&big, "w%d\t", k % 97)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.text("abc\tdef ghi\tjk lmnop\tq rstuv wx\tyz", id = "small"),
		gler.text(strings.to_string(big), id = "big"),
	}))
	gler.update(ui)
	shaped := shaped_bytes(ui)
	testing.expectf(t, shaped <= 4 * len(big.buf), "a 16 KB tab paragraph had %d bytes of text shaped", shaped)
	small := gler.rect(ui, gler.find(ui, "small"))
	// Heights as measured before the change (reshaping each suffix).
	testing.expect_value(t, small.h, 60)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "big")).h, 10000)
	// The line breaker's work grows with the text, not with its square
	// (shaped bytes would not show a scan that reshapes nothing).
	a := tab_paragraph_steps(2000, false)
	b := tab_paragraph_steps(4000, false)
	testing.expectf(t, b <= 2 * a + 2 * a / 10, "doubling a tab paragraph took %d steps for %d", b, a)
}

// The line breaker's steps (UI.fonts.wrap_steps) for a paragraph of `tabs`
// tabbed words, wrapped in 300px, with ::before and ::after runs or not.
@(private = "file")
tab_paragraph_steps :: proc(tabs: int, runs: bool) -> int {
	css := "#root { align-items: start }\n#big { width: 300px; font-size: 16px; line-height: 20px }\n"
	if runs do css = "#root { align-items: start }\n#big { width: 300px; font-size: 16px; line-height: 20px }\n#big::before { content: \"Name:\t\"; font-weight: bold }\n#big::after { content: \"\tend\"; font-style: italic }\n"
	ui := new_ui(css, {400, 400})
	defer gler.destroy(ui)
	big := strings.builder_make()
	defer strings.builder_destroy(&big)
	for k in 0 ..< tabs do fmt.sbprintf(&big, "w%d\t", k % 97)
	gler.mount(ui, gler.col(id = "root", children = {gler.text(strings.to_string(big), id = "big")}))
	gler.update(ui)
	return ui.fonts.wrap_steps
}

@(private = "file")
dark_px :: proc(p: [4]u8) -> bool {return p.r < 128 && p.g < 128 && p.b < 128}

// Tab stops count from a line's start across the runs of a node (its
// ::before and ::after text) too: the own text after a ::before shows as if
// the ::before text were part of it, in layout and in paint.
@(test)
wrap_runs_tabs_count_from_the_line_start :: proc(t: ^testing.T) {
	// (CSS strings take no escapes here: the tabs are real ones.)
	ui := new_ui(
		"#root { align-items: start; font-size: 16px; line-height: 20px; color: #000000; background: #ffffff; tab-size: 4 }\n" +
		".w { width: 110px }\n" +
		".nw { white-space: pre }\n" +
		"#a::before { content: \"ab\tcd \" }\n" +
		"#b::before { content: \"x\" }\n" +
		"#b::after { content: \"\t y\" }\n",
		{500, 400},
	)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.text("ef\tgh ij\tkl mn\topq rs\ttu", id = "a", class = "w"),
		gler.text("ab\tcd ef\tgh ij\tkl mn\topq rs\ttu", id = "a_plain", class = "w"),
		gler.text("\tX", id = "b", class = "nw"),
		gler.text("x\tX\t y", id = "b_plain", class = "nw"),
	}))
	gler.update(ui)
	a, a_plain := gler.rect(ui, gler.find(ui, "a")), gler.rect(ui, gler.find(ui, "a_plain"))
	testing.expectf(t, a.h > 20 && a.h == a_plain.h, "same line breaks as the plain text: %v vs %v", a.h, a_plain.h)
	b, b_plain := gler.rect(ui, gler.find(ui, "b")), gler.rect(ui, gler.find(ui, "b_plain"))
	testing.expectf(t, b.w == b_plain.w, "tab-separated runs measure as one text: %v vs %v", b.w, b_plain.w)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	for y in 0 ..< 20 do for x in 0 ..< int(b_plain.w) + 4 {
		got, want := dark_px(raster.pixel(&c, int(b.x) + x, int(b.y) + y)), dark_px(raster.pixel(&c, int(b_plain.x) + x, int(b_plain.y) + y))
		if got != want {
			testing.expectf(t, false, "ink differs at (%d,%d): runs %v, plain %v", x, y, got, want)
			return
		}
	}
}

// The same with runs: shaped once per run, each line adding its stops over
// its own span (the cost once grew with the paragraph times its lines; the
// runs and their ::before and ::after shape about three times the text, and
// the long run's pieces, kept on their own, once more).
@(test)
wrap_runs_tabs_are_linear :: proc(t: ^testing.T) {
	ui := new_ui(
		"#root { align-items: start }\n" +
		"#big { width: 300px; font-size: 16px; line-height: 20px }\n" +
		"#big::before { content: \"Name:\t\"; font-weight: bold }\n" +
		"#big::after { content: \"\tend\"; font-style: italic }\n",
		{400, 400},
	)
	defer gler.destroy(ui)
	big := strings.builder_make()
	defer strings.builder_destroy(&big)
	for k in 0 ..< 4000 do fmt.sbprintf(&big, "w%d\t", k % 97)
	gler.mount(ui, gler.col(id = "root", children = {gler.text(strings.to_string(big), id = "big")}))
	gler.update(ui)
	shaped := shaped_bytes(ui)
	testing.expectf(t, shaped <= 5 * len(big.buf), "a 16 KB paragraph of runs with tabs had %d bytes of text shaped", shaped)
	testing.expectf(t, gler.rect(ui, gler.find(ui, "big")).h >= 5000, "it wrapped: %v", gler.rect(ui, gler.find(ui, "big")).h)
	a := tab_paragraph_steps(2000, true)
	b := tab_paragraph_steps(4000, true)
	testing.expectf(t, b <= 2 * a + 2 * a / 10, "doubling a paragraph of runs with tabs took %d steps for %d", b, a)
}

// What a paragraph's shape came to, copied out of a UI that is gone (laid
// out unwrapped: a paragraph that wraps keeps no glyphs, its lines do).
@(private = "file")
Shaped_Copy :: struct {
	glyphs: [][5]f32, // id, x, offset x, offset y, cluster
	edges:  []f32,
	cuts:   int,
}

@(private = "file")
shape_paragraph :: proc(text: string, segment_bytes: int) -> (out: Shaped_Copy) {
	ui := new_ui(`#root { width: 300px } #t { white-space: pre }`)
	defer gler.destroy(ui)
	ui.fonts.segment_bytes = segment_bytes
	gler.mount(ui, gler.col(id = "root", children = {gler.text(text, id = "t")}))
	gler.update(ui)
	for k, s in ui.fonts.shaped do if k.text == text {
		out.glyphs = make([][5]f32, len(s.glyphs), context.temp_allocator)
		for g, i in s.glyphs do out.glyphs[i] = {f32(g.id), g.x, g.offset.x, g.offset.y, f32(g.cluster)}
		out.edges = make([]f32, len(s.edges), context.temp_allocator)
		copy(out.edges, s.edges)
	}
	out.cuts = ui.fonts.shape_cuts
	return
}

// kb_text_shape takes time quadratic in the length of a run, so a long run is
// shaped in pieces cut after spaces, where the glyphs come out the same
// shaped apart as together: kerning against a space or contextual forms that
// reach over one (Inter's hyphens between capitals) forbid a cut.
@(test)
long_runs_shape_in_pieces_with_the_glyphs_of_the_whole :: proc(t: ^testing.T) {
	prose := strings.repeat("The quick Brown fox jumped over AVA, Tokyo WAVE Type fi ffl 10 x 20 ", 80, context.temp_allocator)
	caps := strings.repeat("A - B C-D (E) 1 - 2 x 3 -> F = G ", 160, context.temp_allocator)
	for text, name in ([]string{prose, caps}) {
		whole := shape_paragraph(text, max(int))
		testing.expect_value(t, whole.cuts, 0)
		testing.expect(t, len(whole.glyphs) > 1000)
		for segment in ([]int{1024, 64}) {
			cut := shape_paragraph(text, segment)
			testing.expectf(t, slice.equal(cut.glyphs, whole.glyphs), "text %d, pieces of %d bytes: glyphs differ", name, segment)
			testing.expectf(t, slice.equal(cut.edges, whole.edges), "text %d, pieces of %d bytes: edges differ", name, segment)
			if name == 0 do testing.expectf(t, cut.cuts > 0, "prose, pieces of %d bytes: no cut was taken", segment)
		}
	}
}

// Control characters paint nothing and take no room; a tab (or any control)
// next to letters measures as if it were not there when tab-size is 0.
@(test)
text_controls_and_tab_size_zero_take_no_room :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start; font-size: 24px; line-height: 30px }
#zero { tab-size: 0 }
#four { tab-size: 4 }
`, {600, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.text("ab", id = "plain"),
		gler.text("a\x01b", id = "ctl"),
		gler.text("a\rb", id = "cr"),
		gler.text("a\tb", id = "zero"),
		gler.text("a\tb", id = "four"),
	}))
	gler.update(ui)
	w :: proc(ui: ^gler.UI, id: string) -> f32 {return gler.rect(ui, gler.find(ui, id)).w}
	plain := w(ui, "plain")
	testing.expect_value(t, w(ui, "ctl"), plain)
	testing.expect_value(t, w(ui, "cr"), plain)
	testing.expect_value(t, w(ui, "zero"), plain)
	testing.expectf(t, w(ui, "four") > plain + 8, "tab-size 4 reaches a stop: %v", w(ui, "four"))
}

// A tab in a line with right-to-left text reaches its tab stop as painted, as
// wrapping measured it: the line's ink ends at its box's right edge.
@(test)
wrap_tabs_in_bidi_text_paint_where_they_measure :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start; font-size: 20px; line-height: 24px; color: #000000; background: #ffffff; tab-size: 8 }
`, {600, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.text("\u05D0\tb", id = "ltr_after"),
		gler.text("\u05D0\t\u05D1", id = "inside"),
		gler.text("b\t\u05D0", id = "rtl_last"),
	}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	for id in ([?]string{"ltr_after", "inside", "rtl_last"}) {
		r := gler.rect(ui, gler.find(ui, id))
		right := -1
		for x in int(r.x) ..< int(r.x + r.w) + 20 do for y in int(r.y) ..< int(r.y + r.h) {
			if raster.pixel(&c, x, y).r < 128 {
				right = x
				break
			}
		}
		testing.expectf(t, right >= int(r.x + r.w) - 6 && right <= int(r.x + r.w), "%s: ink ends at %d, box ends at %v", id, right, r.x + r.w)
	}
}

// Runs without spaces (an identifier, CJK) and right-to-left runs cut too,
// still to the glyphs of the whole; 48 KB without a space shapes in pieces
// shorter than two segments.
@(test)
long_runs_without_spaces_or_right_to_left_shape_in_pieces :: proc(t: ^testing.T) {
	nospace := strings.repeat("AVAWAToTyfiffl12345WAVEkerningAVoid_x", 60, context.temp_allocator)
	hebrew := strings.repeat("\u05e9\u05dc\u05d5\u05dd \u05e2\u05d5\u05dc\u05dd \u05d6\u05d4 \u05de\u05d1\u05d7\u05df, ", 90, context.temp_allocator)
	cjk := strings.repeat("\u65e5\u672c\u8a9e\u306e\u6587\u7ae0\u3067\u3059\u3002", 120, context.temp_allocator)
	for text, name in ([]string{nospace, hebrew, cjk}) {
		whole := shape_paragraph(text, max(int))
		for segment in ([]int{1024, 64}) {
			cut := shape_paragraph(text, segment)
			testing.expectf(t, slice.equal(cut.glyphs, whole.glyphs), "text %d, pieces of %d bytes: glyphs differ", name, segment)
			testing.expectf(t, slice.equal(cut.edges, whole.edges), "text %d, pieces of %d bytes: edges differ", name, segment)
			testing.expectf(t, cut.cuts > 0, "text %d, pieces of %d bytes: no cut was taken", name, segment)
		}
	}
	// 48 KB without a space: shaped whole it takes over half a second
	// (quadratic in a piece's length), in pieces about a tenth of that.
	// Every piece but the last is at least a segment long, so with n cuts
	// none is longer than the text less n - 1 segments: that under two
	// segments bounds each shaping call, whatever the machine's load.
	SEGMENT :: 1024
	long := strings.repeat("abcdefghijklmnopqrstuvwxyz0123456789", 1350, context.temp_allocator)
	got := shape_paragraph(long, SEGMENT)
	longest := len(long) - (got.cuts - 1) * SEGMENT
	testing.expectf(t, longest < 2 * SEGMENT, "48 KB without a space: %d cuts, pieces of up to %d bytes", got.cuts, longest)
}

// A space a mark combines with is one grapheme, a symbol showing the mark
// (CSS Text): it does not hang at a wrap but takes room, and a line breaks
// before it (after the plain space ahead of it), never between the space
// and its mark (where UAX #14 alone would, LB10). "aaa", a space, " ̈", a
// space, "bbb" in 40px: "aaa " | " ̈ " | "bbb".
@(test)
wrap_space_with_a_mark_is_a_symbol :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start; font-size: 20px; line-height: 24px }
#t { width: 40px; user-select: text }
`, {400, 300})
	defer gler.destroy(ui)
	TEXT :: "aaa  \u0308 bbb" // aaa 0..3, space 3, space 4 and its mark 5..7, space 7, bbb 8..11
	gler.mount(ui, gler.col(id = "root", children = {gler.text(TEXT, id = "t")}))
	gler.update(ui)
	n := gler.find(ui, "t")
	r := gler.rect(ui, n)
	testing.expectf(t, abs(r.h - 72) < 0.5, "three lines: %v", r.h)
	click :: proc(ui: ^gler.UI, n: gler.Node, p: [2]f32) -> int {
		gler.pointer_down(ui, p)
		gler.pointer_up(ui, p)
		_, caret := gler.selection(ui, n)
		return caret
	}
	testing.expect_value(t, click(ui, n, {r.x + 1, r.y + 36}), 4) // the second line starts with the space and its mark
	testing.expect_value(t, click(ui, n, {r.x + 1, r.y + 60}), 8)
}

// line-clamp's last line, justified, is justified with its "…" (CSS
// Overflow 4: alignment and justification measure the ellipsis with the
// line's content): it keeps the words the unjustified line shows, and its
// ink reaches the right edge.
@(test)
wrap_clamped_justified_line_keeps_its_words :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start; background: #ffffff; color: #000000; font-size: 20px; line-height: 24px }
.c { width: 130px; line-clamp: 2 }
#j { text-align: justify }
`, {400, 300})
	defer gler.destroy(ui)
	TEXT :: "aaa bbb cc dd ee ff gg hh ii jj"
	gler.mount(ui, gler.col(id = "root", children = {gler.text(TEXT, id = "j", class = "c"), gler.text(TEXT, id = "s", class = "c")}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	// The second line's ink: how much, and where it ends.
	line2 :: proc(c: ^raster.Canvas, r: gler.Rect) -> (n, x1: int) {
		x1 = -1
		for y in int(r.y) + 24 ..< int(r.y) + 48 do for x in int(r.x) ..< int(r.x + r.w) {
			if !dark_px(raster.pixel(c, x, y)) do continue
			n += 1
			x1 = max(x1, x)
		}
		return
	}
	j, s := gler.rect(ui, gler.find(ui, "j")), gler.rect(ui, gler.find(ui, "s"))
	testing.expectf(t, abs(j.h - 48) < 0.5 && abs(s.h - 48) < 0.5, "two lines each: %v %v", j.h, s.h)
	jn, jx1 := line2(&c, j)
	sn, sx1 := line2(&c, s)
	testing.expectf(t, abs(jn - sn) * 20 <= sn, "the same words and …: %d vs %d dark pixels", jn, sn)
	testing.expectf(t, jx1 >= int(j.x + j.w) - 4 && sx1 < jx1 - 2, "justified to the edge: ink to %d (unjustified %d) of %v", jx1, sx1, j.x + j.w)
}

// A wrapped paragraph keeps only its measurements (its lines paint): when
// it fits one line again it paints whole, as it would have from the start;
// one wider than the window in a box wider still paints as the same text
// that never wraps.
@(test)
wrap_paragraph_paints_whole_once_it_fits :: proc(t: ^testing.T) {
	CSS :: `
:root { background: #ffffff }
#root { align-items: start }
#p { width: 60px; color: #000000 }
#p.wide { width: 380px }
`
	TEXT :: "Wrapped first, then whole"
	ink :: proc(c: ^raster.Canvas) -> int {
		n := 0
		for p in c.pixels do if p != {255, 255, 255, 255} do n += 1
		return n
	}
	ui := new_ui(CSS, {400, 100})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.text(TEXT, id = "p")}))
	narrow := gler.render(ui)
	raster.destroy_canvas(&narrow)
	gler.set_class(ui, gler.find(ui, "p"), "wide", true)
	widened := gler.render(ui)
	defer raster.destroy_canvas(&widened)
	fresh_ui := new_ui(CSS, {400, 100})
	defer gler.destroy(fresh_ui)
	gler.mount(fresh_ui, gler.col(id = "root", children = {gler.text(TEXT, id = "p", class = "wide")}))
	fresh := gler.render(fresh_ui)
	defer raster.destroy_canvas(&fresh)
	testing.expect(t, ink(&fresh) > 0)
	testing.expect(t, slice.equal(widened.pixels, fresh.pixels), "a paragraph widened to one line paints as one laid out so")

	// Wider than the 200px window, in a 600px box: one line, as `pre`.
	LONG :: "A paragraph wider than the window, in a box wider still"
	wide_css :: proc(ws: string) -> string {
		return fmt.tprintf(`:root {{ background: #ffffff }} #root {{ align-items: start }} #q {{ width: 600px; color: #000000; white-space: %s }}`, ws)
	}
	render_long :: proc(ws: string) -> raster.Canvas {
		u := new_ui(wide_css(ws), {200, 60})
		defer gler.destroy(u)
		gler.mount(u, gler.col(id = "root", children = {gler.text(LONG, id = "q")}))
		return gler.render(u)
	}
	wrapping, pre := render_long("pre-wrap"), render_long("pre")
	defer raster.destroy_canvas(&wrapping)
	defer raster.destroy_canvas(&pre)
	testing.expect(t, ink(&pre) > 0)
	testing.expect(t, slice.equal(wrapping.pixels, pre.pixels), "a one-line paragraph wider than the window paints as unwrapped text")
}

// A long letter-spaced run keeps its letters apart in pieces too: the font
// makes one glyph of "aa", which letter-spacing turns off.
@(test)
long_spaced_runs_have_no_ligatures :: proc(t: ^testing.T) {
	shaped :: proc(segment: int, spacing: string) -> (glyphs: int) {
		ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
		defer gler.destroy(ui)
		if gler.add_font(ui, "Lig", pair_ligature_font()) != "" do return -1
		gler.add_stylesheet(ui, "test.css", fmt.tprintf("#t {{ white-space: pre; letter-spacing: %s; font-family: Lig }}", spacing))
		ui.fonts.segment_bytes = segment
		text := strings.repeat("aaaaaaa ", 400, context.temp_allocator)
		gler.mount(ui, gler.col(children = {gler.text(text, id = "t")}))
		gler.update(ui)
		for k, s in ui.fonts.shaped do if len(k.text) == len(text) do glyphs = len(s.glyphs)
		return
	}
	testing.expect(t, shaped(max(int), "0") < 8 * 400, "the font has its ligature")
	testing.expect_value(t, shaped(max(int), "1px"), 8 * 400)
	testing.expect_value(t, shaped(1024, "1px"), 8 * 400)
}

// synthetic_glyf_font's square for "a", and a 'liga' that makes "aa" one.
@(private = "file")
pair_ligature_font :: proc() -> []byte {
	b16 :: proc(b: ^[dynamic]byte, values: ..int) {
		for v in values do synthetic_put16(b, v)
	}
	g := synthetic_buf(80)
	b16(&g, 1, 0, 10, 30, 44) // version 1.0; scripts, features and lookups at 10, 30, 44
	b16(&g, 1)
	append(&g, 'D', 'F', 'L', 'T')
	b16(&g, 8, 4, 0) // Script: default LangSys 4 on
	b16(&g, 0, 0xFFFF, 1, 0) // LangSys: feature 0
	b16(&g, 1)
	append(&g, 'l', 'i', 'g', 'a')
	b16(&g, 8, 0, 1, 0) // Feature: lookup 0
	b16(&g, 1, 4) // LookupList: lookup at 4
	b16(&g, 4, 0, 1, 8) // Lookup: ligature substitution, subtable 8 on
	b16(&g, 1, 8, 1, 14) // LigatureSubstFormat1: coverage at 8, one set at 14
	b16(&g, 1, 1, 1) // Coverage: glyph 1
	b16(&g, 1, 4) // LigatureSet: one ligature at 4
	b16(&g, 1, 2, 1) // Ligature: glyph 1 from 1 + 1
	return synthetic_glyf_font_with('a', {"GSUB"}, {g[:]})
}

// A piece of neutrals alone in a long right-to-left run is right to left.
@(test)
long_rtl_runs_hold_pieces_of_neutrals :: proc(t: ^testing.T) {
	text := strings.concatenate({"\u05D0 ", strings.repeat("( - ", 600, context.temp_allocator), "\u05D0"}, context.temp_allocator)
	whole, cut := shape_paragraph(text, max(int)), shape_paragraph(text, 1024)
	testing.expect(t, cut.cuts > 0)
	testing.expect(t, slice.equal(cut.glyphs, whole.glyphs))
	testing.expectf(t, slice.equal(cut.edges, whole.edges), "%v wide in pieces, %v whole", cut.edges[len(cut.edges) - 1], whole.edges[len(whole.edges) - 1])
}

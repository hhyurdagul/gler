package skald_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

TEXT_BASE :: `
:root { background: #ffffff; color: #000000 }
#root { align-items: flex-start; gap: 10px; padding: 10px; font-size: 16px }
#spaced { letter-spacing: 2px }
#em { letter-spacing: 0.25em; font-size: 8px }
#tab1, #tab8 { font-variant-numeric: tabular-nums }
#it { font-style: italic }
`

@(private = "file")
width_of :: proc(ui: ^sk.UI, id: string) -> f32 {
	return sk.rect(ui, sk.find(ui, id)).w
}

@(test)
letter_spacing_and_numeric_variants_change_widths :: proc(t: ^testing.T) {
	ui := new_ui(TEXT_BASE, {400, 400})
	defer sk.destroy(ui)
	root := sk.mount(ui, sk.col(id = "root"))
	sk.add(ui, root, sk.text("abcd", id = "plain"))
	sk.add(ui, root, sk.text("abcd", id = "spaced"))
	sk.add(ui, root, sk.text("abcd", id = "em"))
	sk.add(ui, root, sk.text("1111", id = "prop1"))
	sk.add(ui, root, sk.text("1111", id = "tab1"))
	sk.add(ui, root, sk.text("8888", id = "tab8"))
	sk.update(ui)
	testing.expect_value(t, len(sk.style_errors(ui)), 0)
	// Spacing follows every character, the last one too (as browsers).
	testing.expect(t, abs(width_of(ui, "spaced") - width_of(ui, "plain") - 8) < 0.01)
	// em resolves against the element's own font size: 0.25 × 8px per letter.
	testing.expect(t, abs(width_of(ui, "em") - width_of(ui, "plain") / 2 - 8) < 0.01)
	// Tabular figures share one advance; Inter's proportional 1 is narrower.
	testing.expect(t, abs(width_of(ui, "tab1") - width_of(ui, "tab8")) < 0.01)
	testing.expect(t, width_of(ui, "tab1") > width_of(ui, "prop1") + 1)
}

@(test)
font_style_italic_is_synthesized_without_moving_layout :: proc(t: ^testing.T) {
	ui := new_ui(TEXT_BASE, {400, 200})
	defer sk.destroy(ui)
	root := sk.mount(ui, sk.col(id = "root"))
	sk.add(ui, root, sk.text("Lean", id = "up"))
	sk.add(ui, root, sk.text("Lean", id = "it"))
	sk.update(ui)
	testing.expect_value(t, width_of(ui, "it"), width_of(ui, "up"))
	canvas := sk.render(ui)
	defer raster.destroy_canvas(&canvas)
	// The slanted copy differs from the upright one.
	up, it := sk.rect(ui, sk.find(ui, "up")), sk.rect(ui, sk.find(ui, "it"))
	diff := 0
	for y in 0 ..< int(up.h) do for x in 0 ..< int(up.w) {
		if raster.pixel(&canvas, int(up.x) + x, int(up.y) + y) != raster.pixel(&canvas, int(it.x) + x, int(it.y) + y) do diff += 1
	}
	testing.expect(t, diff > 20)
}

@(test)
text_decorations_propagate_in_flow :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff; color: #000000 }
#root { align-items: flex-start; padding: 10px; font-size: 16px }
#outer { text-decoration: underline #ff0000 }
#strike { text-decoration: line-through #0000ff }
#away { position: absolute; top: 100px; left: 10px }
`, {300, 200})
	defer sk.destroy(ui)
	root := sk.mount(ui, sk.col(id = "root"))
	outer := sk.add(ui, root, sk.col(id = "outer"))
	sk.add(ui, outer, sk.text("Inherits", id = "in"))
	sk.add(ui, outer, sk.text("Both", id = "strike"))
	sk.add(ui, outer, sk.text("Away", id = "away"))
	sk.update(ui)
	testing.expect_value(t, len(sk.style_errors(ui)), 0)
	testing.expect_value(t, sk.computed_records(ui, sk.find(ui, "in")).decorations.count, 1)
	testing.expect_value(t, sk.computed_records(ui, sk.find(ui, "strike")).decorations.count, 2)
	testing.expect_value(t, sk.computed_records(ui, sk.find(ui, "away")).decorations.count, 0) // out of flow
	canvas := sk.render(ui)
	defer raster.destroy_canvas(&canvas)
	// Rows of a node's box holding a long run of one color.
	rows :: proc(c: ^raster.Canvas, r: sk.Rect, want: [3]u8) -> int {
		n := 0
		for y in int(r.y) ..= int(r.y + r.h) {
			run := 0
			for x in int(r.x) ..< int(r.x + r.w) {
				p := raster.pixel(c, x, y)
				if p.r == want.r && p.g == want.g && p.b == want.b do run += 1
			}
			if run > 20 do n += 1
		}
		return n
	}
	strike := sk.rect(ui, sk.find(ui, "strike"))
	testing.expect(t, rows(&canvas, sk.rect(ui, sk.find(ui, "in")), {255, 0, 0}) >= 1)
	testing.expect(t, rows(&canvas, strike, {255, 0, 0}) >= 1)
	testing.expect(t, rows(&canvas, strike, {0, 0, 255}) >= 1)
	testing.expect_value(t, rows(&canvas, sk.rect(ui, sk.find(ui, "away")), {255, 0, 0}), 0)
}

@(test)
text_style_values_are_validated :: proc(t: ^testing.T) {
	good := []string {
		"font-style: oblique -10deg",
		"font-style: oblique 0.1turn",
		"font-variant-numeric: tabular-nums slashed-zero oldstyle-nums",
		"text-decoration: wavy underline overline 3px rgb(0 0 0)",
		"text-decoration: none",
		"text-decoration-thickness: 10%",
		"letter-spacing: -0.5px",
		"letter-spacing: normal",
	}
	bad := []string {
		"font-style: oblique 100deg",
		"font-style: italic 10deg",
		"font-variant-numeric: tabular-nums proportional-nums",
		"font-variant-numeric: normal ordinal",
		"text-decoration: underline none",
		"text-decoration: underline underline",
		"text-decoration: underline 2px 3px",
		"text-decoration-line: blink",
		"letter-spacing: 10%",
	}
	for decl in good {
		ui := new_ui(sk_rule(decl), {100, 100})
		testing.expectf(t, len(sk.style_errors(ui)) == 0, "%s: %v", decl, sk.style_errors(ui))
		sk.destroy(ui)
	}
	for decl in bad {
		ui := new_ui(sk_rule(decl), {100, 100})
		testing.expectf(t, len(sk.style_errors(ui)) == 1, "%s should fail", decl)
		sk.destroy(ui)
	}
}

@(private = "file")
sk_rule :: proc(decl: string) -> string {
	return fmt.tprintf("#x {{ %s }}", decl)
}

// A wavy underline under a line far wider than the window draws only the
// columns that show (each is a rect): not one per pixel of the whole line.
@(test)
wavy_underline_draws_what_shows :: proc(t: ^testing.T) {
	ui := sk.create({size = {300, 100}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = "perf frames on 1\n", commands_name = "w"})
	defer sk.destroy(ui)
	sk.add_stylesheet(ui, "t.css", `#t { white-space: pre; text-decoration: underline wavy #ff0000; font-size: 20px } #d { white-space: pre; text-decoration: underline dotted; font-size: 20px }`)
	long := strings.repeat("a long line of text ", 200, context.temp_allocator) // about 30,000 px
	sk.mount(ui, sk.col(children = {sk.text(long, id = "t"), sk.text(long, id = "d")}))
	for sk.wait(ui) do clear(&ui.batch)
	sk.update(ui)
	testing.expectf(t, ui.perf.draw_cmds < 2000, "%d draw commands for two lines in a 300 px window", ui.perf.draw_cmds)
}

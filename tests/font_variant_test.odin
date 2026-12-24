package skald_tests

import "core:testing"
import sk "../skald"
import raster "../skald/raster"

// Whether two nodes' boxes paint the same pixels (compared over the larger
// box, from each one's top left).
@(private = "file")
same_paint :: proc(ui: ^sk.UI, c: ^raster.Canvas, a, b: string) -> bool {
	ra, rb := sk.rect(ui, sk.find(ui, a)), sk.rect(ui, sk.find(ui, b))
	for y in 0 ..< int(max(ra.h, rb.h)) do for x in 0 ..< int(max(ra.w, rb.w)) {
		if raster.pixel(c, int(ra.x) + x, int(ra.y) + y) != raster.pixel(c, int(rb.x) + x, int(rb.y) + y) do return false
	}
	return true
}

// font-variant-* and font-feature-settings reach the shaper (Inter has
// sups, zero and tnum), and feature settings override the variants.
@(test)
font_variant_features_shape_glyphs :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start; font-size: 24px; color: #000000 }
#super { font-variant-position: super }
#sups { font-feature-settings: "sups" }
#zero { font-variant: slashed-zero }
#zero_off { font-variant-numeric: slashed-zero; font-feature-settings: "zero" off, "tnum" 0 }
#tab_short { font-variant: tabular-nums }
#tab_long { font-variant-numeric: tabular-nums }
`, {400, 400})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.text("x2", id = "plain2"),
		sk.text("x2", id = "super"),
		sk.text("x2", id = "sups"),
		sk.text("101", id = "plain0"),
		sk.text("101", id = "zero"),
		sk.text("101", id = "zero_off"),
		sk.text("101", id = "tab_short"),
		sk.text("101", id = "tab_long"),
	}))
	sk.update(ui)
	testing.expect_value(t, len(sk.style_errors(ui)), 0)
	c := sk.render(ui)
	defer raster.destroy_canvas(&c)
	testing.expect(t, same_paint(ui, &c, "super", "sups"), "font-variant-position: super is the sups feature")
	testing.expect(t, !same_paint(ui, &c, "super", "plain2"), "superscript glyphs differ from plain ones")
	testing.expect(t, !same_paint(ui, &c, "zero", "plain0"), "slashed-zero changes the zero")
	testing.expect(t, same_paint(ui, &c, "zero_off", "plain0"), "font-feature-settings turns the variants' features back off")
	w :: proc(ui: ^sk.UI, id: string) -> f32 {return sk.rect(ui, sk.find(ui, id)).w}
	testing.expect_value(t, w(ui, "tab_short"), w(ui, "tab_long"))
	testing.expect(t, w(ui, "tab_long") != w(ui, "plain0"), "tabular figures are wider than Inter's proportional 1s")
}

// font-stretch picks the face registered nearest its width, before weight;
// the font shorthand sets it, and resets it.
@(test)
font_stretch_matches_faces :: proc(t: ^testing.T) {
	ui := sk.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true})
	defer sk.destroy(ui)
	// One family: a "condensed" regular and a normal-width bold.
	testing.expect(t, sk.add_font(ui, "Duo", #load("../assets/fonts/Inter-Regular.ttf"), 700, false, 75) == "")
	testing.expect(t, sk.add_font(ui, "Duo", #load("../assets/fonts/Inter-Bold.ttf"), 700, false, 100) == "")
	sk.add_stylesheet(ui, "test.css", `
#root { align-items: start; font-size: 20px }
.duo { font-family: Duo; font-weight: 700 }
#cond { font-stretch: condensed }
#pct { font-stretch: 80% }
#short { font: bold condensed 20px Duo }
#reset { font-stretch: condensed; font: bold 20px Duo }
#regular { font-weight: 400 }
#bold { font-weight: 700 }
`)
	TEXT :: "Hello there"
	sk.mount(ui, sk.col(id = "root", children = {
		sk.text(TEXT, id = "cond", class = "duo"),
		sk.text(TEXT, id = "pct", class = "duo"),
		sk.text(TEXT, id = "normal", class = "duo"),
		sk.text(TEXT, id = "short"),
		sk.text(TEXT, id = "reset"),
		sk.text(TEXT, id = "regular"),
		sk.text(TEXT, id = "bold"),
	}))
	sk.update(ui)
	testing.expect_value(t, len(sk.style_errors(ui)), 0)
	w :: proc(ui: ^sk.UI, id: string) -> f32 {return sk.rect(ui, sk.find(ui, id)).w}
	regular, bold := w(ui, "regular"), w(ui, "bold")
	testing.expect(t, regular != bold, "the two faces differ in width")
	testing.expect_value(t, w(ui, "cond"), regular)
	testing.expect_value(t, w(ui, "pct"), regular)
	testing.expect_value(t, w(ui, "normal"), bold)
	testing.expect_value(t, w(ui, "short"), regular)
	testing.expect_value(t, w(ui, "reset"), bold)
}

@(test)
font_variant_rejects_bad_values :: proc(t: ^testing.T) {
	ui := new_ui(`
.a { font-variant: small-caps tabular-nums jp90 full-width ruby super no-contextual discretionary-ligatures }
.b { font-variant-ligatures: none; font-variant-east-asian: traditional; font-feature-settings: "ss01", "cv05" 2 }
.c { font-stretch: ultra-expanded; font: small-caps semi-condensed 12px Inter }
.x1 { font-feature-settings: "toolong" }
.x2 { font-variant: sub super }
.x3 { font-variant-caps: small-caps unicase }
.x4 { font: small-caps small-caps 12px Inter }
.x5 { font-stretch: wide }
.x6 { font-variant-position: none }
.x7 { font-variant-east-asian: jp78 jp83 }
.x8 { font-feature-settings: "liga" maybe }
`)
	defer sk.destroy(ui)
	errs := sk.style_errors(ui)
	testing.expect_value(t, len(errs), 8)
	for e in errs do testing.expectf(t, e.line >= 5, "unexpected error %d: %s", e.line, e.message)
}

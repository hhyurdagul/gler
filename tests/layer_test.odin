package gler_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "../gler"

// Cascade layers. The expected colors are what Chromium 158 computes for
// the same sheet and elements (one <div> per text node, same ids and
// classes).

@(private = "file")
gray :: proc(n: u8) -> gler.Color {
	return {n, n, n, 255}
}

@(test)
layers_order_the_cascade_as_in_chromium :: proc(t: ^testing.T) {
	ui := new_ui(`
#a { color: rgb(1,1,1); }
@layer x { #b { color: rgb(2,2,2); } }
@media (max-width: 1px) { @layer late; }
@layer early, late;
@layer late { text.c { color: rgb(3,3,3) } }
@layer early { text.c { color: rgb(4,4,4) } }
@layer imp1 { .d { color: rgb(5,5,5) !important } }
@layer imp2 { .d { color: rgb(6,6,6) !important } }
.d { color: rgb(7,7,7) !important }
@layer n { .e { color: rgb(8,8,8) } @layer m { .e.e { color: rgb(9,9,9) } } }
@layer n { .f { color: rgb(8,8,8) !important } @layer m { .f { color: rgb(9,9,9) !important } } }
@layer { .g { color: rgb(10,10,10) } }
@layer { .g { color: rgb(11,11,11) } }
@layer q { .h { color: rgb(12,12,12) } }
.h0 .h { color: rgb(13,13,13) }
@layer z.y { .i { color: rgb(14,14,14) } }
@layer z { .i { color: rgb(15,15,15) } }
@media (max-width: 1px) { @layer mm { } }
@layer mm2, mm;
@layer mm { .j { color: rgb(16,16,16) } }
@layer mm2 { .j { color: rgb(17,17,17) } }
.k { @layer kk { color: rgb(18,18,18) } }
@layer imp3 { #l { color: rgb(19,19,19) !important } }
#l.l { color: rgb(20,20,20) }
@layer sp { #m { color: rgb(21,21,21) } .m { color: rgb(22,22,22) } }
`, {800, 600})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {
		gler.text("b", id = "b"), gler.text("c", class = "c", id = "c"), gler.text("d", class = "d", id = "d"),
		gler.text("e", class = "e", id = "e"), gler.text("f", class = "f", id = "f"), gler.text("g", class = "g", id = "g"),
		gler.col(class = "h0", children = {gler.text("h", class = "h", id = "h")}), gler.text("i", class = "i", id = "i"),
		gler.text("j", class = "j", id = "j"), gler.text("k", class = "k", id = "k"), gler.text("l", class = "l", id = "l"),
		gler.text("m", class = "m", id = "m"),
	}))
	gler.update(ui)
	Case :: struct {
		id:   string,
		want: u8,
		why:  string,
	}
	cases := []Case {
		{"b", 2, "a layer's rule applies"},
		{"c", 3, "a statement orders layers; one in a false @media block does not"},
		{"d", 5, "!important: the first layer wins, rules in no layer lose"},
		{"e", 8, "a layer's own rules beat its sublayer's, whatever their specificity"},
		{"f", 9, "!important: a sublayer beats its parent"},
		{"g", 11, "each anonymous layer is a layer of its own"},
		{"h", 13, "rules in no layer beat layered ones"},
		{"i", 15, "z.y comes before z's own rules"},
		{"j", 16, "a layer named in a false @media block is ordered where it is next named"},
		{"k", 18, "a layer nested in a style rule"},
		{"l", 19, "an important layered declaration beats a normal one in no layer"},
		{"m", 21, "within a layer, specificity"},
	}
	for c in cases {
		got := gler.computed_style(ui, gler.find(ui, c.id)).color
		testing.expectf(t, got == gray(c.want), "#%s: got %v, want rgb(%d) (%s)", c.id, got, c.want, c.why)
	}
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
}

// Layers are shared by every sheet and ordered by their first mention in
// sheet order; replacing or removing a sheet orders them again, and so does
// an @media block around a mention turning on or off.
@(test)
layers_span_sheets_and_follow_media :: proc(t: ^testing.T) {
	ui := new_ui("")
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "order.css", "@layer base, theme;")
	gler.add_stylesheet(ui, "rules.css", `
@layer base { #x { color: rgb(1,1,1) } }
@layer theme { #x { color: rgb(2,2,2) } }
`)
	gler.mount(ui, gler.text("x", id = "x"))
	gler.update(ui)
	color :: proc(ui: ^gler.UI) -> gler.Color {
		return gler.computed_style(ui, gler.find(ui, "x")).color
	}
	testing.expect_value(t, color(ui), gray(2))
	gler.add_stylesheet(ui, "order.css", "@layer theme, base;")
	gler.update(ui)
	testing.expect_value(t, color(ui), gray(1))
	gler.remove_stylesheet(ui, "order.css")
	gler.update(ui)
	testing.expect_value(t, color(ui), gray(2)) // base, then theme, as rules.css names them

	// Named first by a sheet before rules.css, in an @media block.
	rules := `
@layer base { #x { color: rgb(1,1,1) } }
@layer theme { #x { color: rgb(2,2,2) } }
`
	gler.remove_stylesheet(ui, "rules.css")
	gler.add_stylesheet(ui, "order.css", "@media (prefers-color-scheme: dark) { @layer theme; } @layer base;")
	gler.add_stylesheet(ui, "rules.css", rules)
	gler.update(ui)
	testing.expect_value(t, color(ui), gray(2))
	_ = gler.emulate_media(ui, "prefers-color-scheme", "dark")
	gler.update(ui)
	testing.expect_value(t, color(ui), gray(1))
	_ = gler.emulate_media(ui, "prefers-color-scheme", "light")
	gler.update(ui)
	testing.expect_value(t, color(ui), gray(2))
}

// The UA sheet's rules are in the first layer: any app rule beats them,
// as author styles beat a browser's.
@(test)
layers_app_rules_beat_the_ua_sheet :: proc(t: ^testing.T) {
	ui := new_ui(`
#plain { background-color: rgb(1,1,1) }
@layer theme { button { background-color: rgb(2,2,2) } }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.row(children = {gler.button("a", Msg.Inc, id = "plain"), gler.button("b", Msg.Inc, id = "layered")}))
	gler.update(ui)
	r := gler.rect(ui, gler.find(ui, "plain"))
	gler.pointer_move(ui, {r.x + r.w / 2, r.y + r.h / 2})
	gler.update(ui)
	// UA `button:hover` is more specific, but in a lower layer.
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "plain")).background, gray(1))
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "layered")).background, gray(2))
	// What the app leaves alone keeps the UA sheet's value.
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "layered")).border_width, [4]f32{1, 1, 1, 1})
}

@(test)
layers_report_bad_layer_rules :: proc(t: ^testing.T) {
	bad := []string {
		"@layer;",
		"@layer a b { #x { color: red } }",
		"@layer a, b { #x { color: red } }",
		"@layer a . b { #x { color: red } }",
		"@layer a. { #x { color: red } }",
		"@layer initial { #x { color: red } }",
		"@layer a, revert-layer;",
		"@layer 1a;",
	}
	for src in bad {
		ui := new_ui(src)
		gler.mount(ui, gler.text("x", id = "x"))
		gler.update(ui)
		errs := gler.style_errors(ui)
		testing.expectf(t, len(errs) == 1, "%s: want one error, got %v", src, errs)
		// The invalid block is skipped whole.
		testing.expectf(t, gler.computed_style(ui, gler.find(ui, "x")).color != gler.Color{255, 0, 0, 255}, "%s applied", src)
		gler.destroy(ui)
	}
	// A rule after a bad statement still applies.
	ui := new_ui("@layer a b; #x { color: rgb(1,1,1) }")
	defer gler.destroy(ui)
	gler.mount(ui, gler.text("x", id = "x"))
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "x")).color, gray(1))
}

// Ranks fit 7 bits of the cascade key: 127 layers order as written; past
// them the rest share the last rank, which is reported.
@(test)
layers_past_the_limit_are_reported :: proc(t: ^testing.T) {
	b := strings.builder_make(context.temp_allocator)
	for k in 0 ..< 126 do fmt.sbprintf(&b, "@layer l%d;\n", k) // with the UA sheet's: 127
	strings.write_string(&b, "@layer l125 { #x { color: rgb(1,1,1) } }\n@layer l124 { #x { color: rgb(2,2,2) } }\n")
	ui := new_ui(strings.to_string(b))
	gler.mount(ui, gler.text("x", id = "x"))
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "x")).color, gray(1))
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
	gler.destroy(ui)

	strings.write_string(&b, "@layer one-more;\n")
	ui = new_ui(strings.to_string(b))
	defer gler.destroy(ui)
	errs := gler.style_errors(ui)
	testing.expectf(t, len(errs) == 1 && strings.contains(errs[0].message, "'one-more'"), "%v", errs)
	gler.remove_stylesheet(ui, "test.css")
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
}

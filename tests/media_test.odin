package gler_tests

import "core:fmt"
import "core:testing"
import "../gler"

@(test)
media_queries_match_the_window_and_preferences :: proc(t: ^testing.T) {
	ui := new_ui("", {800, 600})
	defer gler.destroy(ui)
	Case :: struct {
		query: string,
		want:  bool,
	}
	cases := []Case {
		{"all", true},
		{"screen", true},
		{"print", false},
		{"not print", true},
		{"only screen and (min-width: 600px)", true},
		{"(min-width: 801px)", false},
		{"(max-width: 50em)", true},
		{"(width = 800px)", true},
		{"(400px <= width < 800px)", false},
		{"(400px <= width <= 800px)", true},
		{"(height > 599px) and (orientation: landscape)", true},
		{"(orientation: portrait)", false},
		{"(aspect-ratio: 4/3)", true},
		{"(min-aspect-ratio: 16/9)", false},
		{"(resolution: 1dppx)", true},
		{"(min-resolution: 2x)", false},
		{"(prefers-color-scheme: light)", true},
		{"(prefers-reduced-motion)", false},
		{"(hover) and (pointer: fine)", true},
		{"(color)", true},
		{"(monochrome)", false},
		{"(color-gamut: p3)", false},
		{"not (hover: none)", true},
		{"(max-width: 100px), (orientation: landscape)", true},
		{"(min-width: 1000px) or (min-height: 500px)", true},
		{"tv, (min-width: 10px)", true},
		{"((min-width: 10px) and (not (hover: none)))", true},
	}
	for c in cases {
		got, err := gler.media_matches(ui, c.query)
		testing.expectf(t, err == "" && got == c.want, "%s: got %v (%s), want %v", c.query, got, err, c.want)
	}
	// Emulated preferences.
	testing.expect_value(t, gler.emulate_media(ui, "prefers-color-scheme", "dark"), "")
	got, _ := gler.media_matches(ui, "(prefers-color-scheme: dark)")
	testing.expect(t, got)
	testing.expect_value(t, gler.emulate_media(ui, "prefers-color-scheme", "auto"), "")
	got, _ = gler.media_matches(ui, "(prefers-color-scheme: dark)")
	testing.expect(t, !got)
	testing.expect(t, gler.emulate_media(ui, "width", "10px") != "")
	testing.expect(t, gler.emulate_media(ui, "hover", "maybe") != "")

	bad := []string{"(min-orientation: landscape)", "(colour)", "(width: red)", "(width < 1px < 2px)", "(hover: yes)", "screen and", "(a) and (b) or (c)"}
	for q in bad {
		_, err := gler.media_matches(ui, q)
		testing.expectf(t, err != "", "%s should be invalid", q)
	}
}

@(test)
media_rules_follow_resizes_and_preferences :: proc(t: ^testing.T) {
	ui := new_ui(`
#a { width: 10px; color: #000000 }
@media (min-width: 500px) {
  #a { width: 50px }
}
@media (prefers-color-scheme: dark) { #a { color: #ffffff } }
@media screen, (bogus-feature) { #a { height: 7px } }
`, {400, 300})
	defer gler.destroy(ui)
	// The bad query in the list is reported; the list still matches by `screen`.
	testing.expect_value(t, len(gler.style_errors(ui)), 1)
	a := gler.mount(ui, gler.col(id = "a"))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, a).w, 10)
	testing.expect_value(t, gler.rect(ui, a).h, 7)
	gler.set_window_size(ui, {600, 300})
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, a).w, 50)
	gler.set_window_size(ui, {499, 300})
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, a).w, 10)
	_ = gler.emulate_media(ui, "prefers-color-scheme", "dark")
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, a).color, gler.Color{255, 255, 255, 255})
}

@(test)
supports_and_font_face :: proc(t: ^testing.T) {
	ui := new_ui(`
@font-face { font-family: "Face Test"; src: url(missing.woff2) format("woff2"), url("assets/fonts/Inter-Bold.ttf"); font-weight: 700; font-display: swap }
#a { width: 1px }
@supports (display: flex) { #a { width: 2px } }
@supports (display: contents) { #a { width: 99px; bogus: 1 } }
@supports (not (display: contents)) and (selector(col:has(> text))) { #a { height: 3px } }
@supports (cursor: zoom-in) or (nonsense: 1) { #a { font-family: "Face Test" } }
@supports selector(madeup > b) { #a { height: 99px } }
`, {100, 100})
	defer gler.destroy(ui)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
	a := gler.mount(ui, gler.col(id = "a"))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, a).w, 2)
	testing.expect_value(t, gler.rect(ui, a).h, 3)

	bad := []string {
		`@font-face { font-family: X; src: url(nowhere.ttf) }`,
		`@font-face { src: url(a.ttf) }`,
		`@font-face { font-family: X; src: url(a.ttf); unicode-range: U+0-7F }`,
		`#a { @font-face { font-family: X } }`,
		`@supports { #a { color: red } }`,
		`@supports display: flex { #a { color: red } }`,
	}
	for src in bad {
		u := new_ui(src, {100, 100})
		testing.expectf(t, len(gler.style_errors(u)) == 1, "%s should fail once, got %v", src, gler.style_errors(u))
		gler.destroy(u)
	}
}

@(test)
nested_rules_resolve_like_css_nesting :: proc(t: ^testing.T) {
	ui := new_ui(`
.card {
  color: #ff0000;
  &.hot { color: #00ff00 }
  > text { color: #0000ff }
  .deep & { opacity: 0.5 }
  @media (min-width: 300px) {
    width: 77px;
    & text.t2 { color: #ffff00 }
  }
  .later { color: #00ffff }
  height: 33px;
}
#c1 text { color: #010101 }
.card > text.t3 { color: #020202 }
`, {400, 300})
	defer gler.destroy(ui)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
	root := gler.mount(ui, gler.col(id = "root"))
	deep := gler.add(ui, root, gler.col(class = "deep"))
	c1 := gler.add(ui, deep, gler.col(id = "c1", class = "card"))
	gler.add(ui, c1, gler.text("a", id = "t1"))
	gler.add(ui, c1, gler.text("b", id = "t2", class = "t2"))
	gler.add(ui, c1, gler.text("c", id = "t3", class = "t3"))
	c2 := gler.add(ui, root, gler.col(id = "c2", class = "card hot"))
	gler.update(ui)
	color :: proc(ui: ^gler.UI, id: string) -> gler.Color {return gler.computed_style(ui, gler.find(ui, id)).color}
	testing.expect_value(t, color(ui, "c1"), gler.Color{255, 0, 0, 255})
	testing.expect_value(t, color(ui, "c2"), gler.Color{0, 255, 0, 255})
	// `#c1 text` (1,0,1) beats `.card > text` (0,1,1) from nesting.
	testing.expect_value(t, color(ui, "t1"), gler.Color{1, 1, 1, 255})
	// `& text.t2` in @media: (0,2,1) beats `#c1 text`? No: ids first.
	testing.expect_value(t, color(ui, "t2"), gler.Color{1, 1, 1, 255})
	testing.expect_value(t, color(ui, "t3"), gler.Color{1, 1, 1, 255})
	testing.expect_value(t, gler.computed_style(ui, c1).opacity, 0.5)
	testing.expect_value(t, gler.computed_style(ui, c2).opacity, 1)
	testing.expect_value(t, gler.rect(ui, c1).w, 77)
	// Declarations after nested rules still apply to the parent.
	testing.expect_value(t, gler.rect(ui, c1).h, 33)

	bad := []string {
		"& { color: red }",
		"input::placeholder { &:hover { color: red } }",
		".a { > { color: red } }",
		".a { color: red; .b { width: } }",
	}
	for src in bad {
		u := new_ui(src, {100, 100})
		testing.expectf(t, len(gler.style_errors(u)) == 1, "%s should fail once, got %v", src, gler.style_errors(u))
		gler.destroy(u)
	}
	_ = fmt.tprint
}

// A feature Gler does not know is "unknown", not false: `or` with a true
// part holds, `and` with a false part is false and so `not` of that is true.
// The unknown feature is still reported.
@(test)
media_unknown_features_use_three_valued_logic :: proc(t: ^testing.T) {
	ui := new_ui(`
@media ((unknown-thing) or (min-width: 100px)) { #a { width: 11px } }
@media not ((unknown-thing) and (min-width: 99999px)) { #a { height: 12px } }
@media ((unknown-thing) and (min-width: 100px)) { #a { opacity: 0.5 } }
@media not ((unknown-thing) or (min-width: 100px)) { #a { color: #ff0000 } }
@media not (unknown-thing) { #a { background: #00ff00 } }
`, {400, 300})
	defer gler.destroy(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 5)
	a := gler.mount(ui, gler.col(id = "a"))
	gler.update(ui)
	s := gler.computed_style(ui, a)
	testing.expect_value(t, gler.rect(ui, a).w, 11)
	testing.expect_value(t, gler.rect(ui, a).h, 12)
	testing.expect_value(t, s.opacity, 1)
	testing.expect_value(t, s.color == gler.Color{255, 0, 0, 255}, false)
	testing.expect_value(t, s.background, gler.Color{})
}

// The window's density is an f32: 1.8 must equal `1.8dppx`, and only one of
// <, = and > can hold.
@(test)
media_resolution_compares_at_f32_precision :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer gler.destroy(ui)
	ui.window.scale = 1.8
	Case :: struct {
		query: string,
		want:  bool,
	}
	cases := []Case {
		{"(resolution: 1.8dppx)", true},
		{"(min-resolution: 1.8dppx)", true},
		{"(max-resolution: 1.8dppx)", true},
		{"(resolution <= 1.8dppx)", true},
		{"(resolution >= 1.8x)", true},
		{"(resolution < 1.8dppx)", false},
		{"(resolution > 1.8dppx)", false},
		{"(resolution: 172.8dpi)", true},
		{"(resolution > 1.79dppx)", true},
		{"(resolution < 1.81dppx)", true},
		{"(resolution: 1.7dppx)", false},
	}
	for c in cases {
		got, err := gler.media_matches(ui, c.query)
		testing.expectf(t, err == "" && got == c.want, "%s: got %v (%s), want %v", c.query, got, err, c.want)
	}
}

@(test)
media_rejects_negative_ratios_and_resolutions :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer gler.destroy(ui)
	for q in ([]string{"(min-resolution: -1dppx)", "(aspect-ratio: -1/2)", "(min-aspect-ratio: -2)"}) {
		_, err := gler.media_matches(ui, q)
		testing.expectf(t, err != "", "%s should be invalid", q)
	}
	// An integer far past i64 neither traps nor matches.
	for q in ([]string{"(color: 1e300)", "(color: 1e999)", "(min-color: 1e30)"}) {
		got, err := gler.media_matches(ui, q)
		testing.expectf(t, err == "" && !got, "%s: got %v (%s)", q, got, err)
	}
}

@(test)
emulate_media_bad_value_keeps_the_override :: proc(t: ^testing.T) {
	ui := new_ui("", {400, 300})
	defer gler.destroy(ui)
	for feature in ([]string{"prefers-reduced-motion", "prefers-reduced-transparency"}) {
		testing.expect_value(t, gler.emulate_media(ui, feature, "reduce"), "")
		testing.expect(t, gler.emulate_media(ui, feature, "bogus") != "")
		got, _ := gler.media_matches(ui, fmt.tprintf("(%s: reduce)", feature))
		testing.expectf(t, got, "%s: a rejected value cleared the override", feature)
		testing.expect_value(t, gler.emulate_media(ui, feature, "auto"), "")
		got, _ = gler.media_matches(ui, fmt.tprintf("(%s: reduce)", feature))
		testing.expectf(t, !got, "%s: auto did not clear it", feature)
	}
}

// An @supports selector() Gler cannot parse is false, not an error; the
// block is dropped silently, `not` flips it.
@(test)
supports_unsupported_selector_is_false :: proc(t: ^testing.T) {
	ui := new_ui(`
@supports selector(:bogus) { #a { width: 90px } }
@supports not selector(a[x]) { #a { height: 4px } }
@supports selector(> >) or (display: flex) { #a { opacity: 0.5 } }
@supports not selector(:is(row, col)) { #a { width: 91px } }
`, {400, 300})
	defer gler.destroy(ui)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
	a := gler.mount(ui, gler.col(id = "a"))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, a).w, 400) // neither 90 nor 91
	testing.expect_value(t, gler.rect(ui, a).h, 4)
	testing.expect_value(t, gler.computed_style(ui, a).opacity, 0.5)
}

// A false @supports block is skipped whole: its syntax errors (a selector
// or declaration that does not parse) are not reported; a true one's are.
@(test)
supports_false_block_reports_no_syntax_errors :: proc(t: ^testing.T) {
	ui := new_ui(`
@supports (nonsense-prop: 1) {
  row:bogus { color: red }
  row { color red; width: 1px }
  @media (min-width) { @supports (nonsense: 1) { text:other { color: red } } }
}
@supports (display: flex) { row:bogus { color: red } }
row:bogus { color: red }
`)
	defer gler.destroy(ui)
	errs := gler.style_errors(ui)
	testing.expectf(t, len(errs) == 2, "%v", errs)
	if len(errs) == 2 {
		testing.expect_value(t, errs[0].line, 7)
		testing.expect_value(t, errs[1].line, 8)
	}
}

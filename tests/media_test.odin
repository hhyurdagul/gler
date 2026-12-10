package skald_tests

import "core:fmt"
import "core:testing"
import sk "../skald"

@(test)
media_queries_match_the_window_and_preferences :: proc(t: ^testing.T) {
	ui := new_ui("", {800, 600})
	defer sk.destroy(ui)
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
		got, err := sk.media_matches(ui, c.query)
		testing.expectf(t, err == "" && got == c.want, "%s: got %v (%s), want %v", c.query, got, err, c.want)
	}
	// Emulated preferences.
	testing.expect_value(t, sk.emulate_media(ui, "prefers-color-scheme", "dark"), "")
	got, _ := sk.media_matches(ui, "(prefers-color-scheme: dark)")
	testing.expect(t, got)
	testing.expect_value(t, sk.emulate_media(ui, "prefers-color-scheme", "auto"), "")
	got, _ = sk.media_matches(ui, "(prefers-color-scheme: dark)")
	testing.expect(t, !got)
	testing.expect(t, sk.emulate_media(ui, "width", "10px") != "")
	testing.expect(t, sk.emulate_media(ui, "hover", "maybe") != "")

	bad := []string{"(min-orientation: landscape)", "(colour)", "(width: red)", "(width < 1px < 2px)", "(hover: yes)", "screen and", "(a) and (b) or (c)"}
	for q in bad {
		_, err := sk.media_matches(ui, q)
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
	defer sk.destroy(ui)
	// The bad query in the list is reported; the list still matches by `screen`.
	testing.expect_value(t, len(sk.style_errors(ui)), 1)
	a := sk.mount(ui, sk.col(id = "a"))
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, a).w, 10)
	testing.expect_value(t, sk.rect(ui, a).h, 7)
	sk.set_window_size(ui, {600, 300})
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, a).w, 50)
	sk.set_window_size(ui, {499, 300})
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, a).w, 10)
	sk.emulate_media(ui, "prefers-color-scheme", "dark")
	sk.update(ui)
	testing.expect_value(t, sk.computed_style(ui, a).color, sk.Color{255, 255, 255, 255})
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
	defer sk.destroy(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	a := sk.mount(ui, sk.col(id = "a"))
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, a).w, 2)
	testing.expect_value(t, sk.rect(ui, a).h, 3)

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
		testing.expectf(t, len(sk.style_errors(u)) == 1, "%s should fail once, got %v", src, sk.style_errors(u))
		sk.destroy(u)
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
	defer sk.destroy(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	root := sk.mount(ui, sk.col(id = "root"))
	deep := sk.add(ui, root, sk.col(class = "deep"))
	c1 := sk.add(ui, deep, sk.col(id = "c1", class = "card"))
	sk.add(ui, c1, sk.text("a", id = "t1"))
	sk.add(ui, c1, sk.text("b", id = "t2", class = "t2"))
	sk.add(ui, c1, sk.text("c", id = "t3", class = "t3"))
	c2 := sk.add(ui, root, sk.col(id = "c2", class = "card hot"))
	sk.update(ui)
	color :: proc(ui: ^sk.UI, id: string) -> sk.Color {return sk.computed_style(ui, sk.find(ui, id)).color}
	testing.expect_value(t, color(ui, "c1"), sk.Color{255, 0, 0, 255})
	testing.expect_value(t, color(ui, "c2"), sk.Color{0, 255, 0, 255})
	// `#c1 text` (1,0,1) beats `.card > text` (0,1,1) from nesting.
	testing.expect_value(t, color(ui, "t1"), sk.Color{1, 1, 1, 255})
	// `& text.t2` in @media: (0,2,1) beats `#c1 text`? No: ids first.
	testing.expect_value(t, color(ui, "t2"), sk.Color{1, 1, 1, 255})
	testing.expect_value(t, color(ui, "t3"), sk.Color{1, 1, 1, 255})
	testing.expect_value(t, sk.computed_style(ui, c1).opacity, 0.5)
	testing.expect_value(t, sk.computed_style(ui, c2).opacity, 1)
	testing.expect_value(t, sk.rect(ui, c1).w, 77)
	// Declarations after nested rules still apply to the parent.
	testing.expect_value(t, sk.rect(ui, c1).h, 33)

	bad := []string {
		"& { color: red }",
		"input::placeholder { &:hover { color: red } }",
		".a { > { color: red } }",
		".a { color: red; .b { width: } }",
	}
	for src in bad {
		u := new_ui(src, {100, 100})
		testing.expectf(t, len(sk.style_errors(u)) == 1, "%s should fail once, got %v", src, sk.style_errors(u))
		sk.destroy(u)
	}
	_ = fmt.tprint
}

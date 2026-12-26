package gler_tests

import "core:strings"
import "core:testing"

import "../gler"

@(private = "file")
background :: proc(ui: ^gler.UI, id: string) -> gler.Color {
	return gler.computed_style(ui, gler.find(ui, id)).background
}

// light-dark() follows each element's own `color-scheme`, and that the
// system's preference where it allows both.
@(test)
light_dark_follows_color_scheme :: proc(t: ^testing.T) {
	ui := new_ui(
		`:root { --bg: light-dark(red, blue); --scheme: dark }
		 col { background-color: light-dark(red, blue) }
		 #both { color-scheme: light dark }
		 #dark { color-scheme: dark }
		 #light { color-scheme: only light }
		 #var { color-scheme: var(--scheme); background-color: var(--bg) }
		 #mix { background-color: color-mix(in srgb, light-dark(red, light-dark(white, blue)), light-dark(red, blue)) }
		 #reset { color-scheme: initial }`,
	)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "none", children = {
		gler.col(id = "both", children = {gler.col(id = "inherits"), gler.col(id = "light"), gler.col(id = "mix"), gler.col(id = "reset")}),
		gler.col(id = "dark"),
		gler.col(id = "var"),
	}))
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
	for dark in ([]bool{false, true, false}) {
		testing.expect_value(t, gler.emulate_media(ui, "prefers-color-scheme", "dark" if dark else "light"), "")
		gler.update(ui)
		follows := BLUE if dark else RED
		Case :: struct {
			id:   string,
			want: gler.Color,
		}
		for c in ([]Case{{"none", RED}, {"both", follows}, {"inherits", follows}, {"light", RED}, {"mix", follows}, {"reset", RED}, {"dark", BLUE}, {"var", BLUE}}) {
			testing.expectf(t, background(ui, c.id) == c.want, "dark %v: #%s is %v, not %v", dark, c.id, background(ui, c.id), c.want)
		}
	}
}

// A class that changes `color-scheme` recolors what is inside, and the
// built-in styles are readable in both.
@(test)
built_in_styles_have_a_dark_side :: proc(t: ^testing.T) {
	ui := new_ui(`.night { color-scheme: dark }`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "box", children = {gler.input(id = "field"), gler.dropdown({"a"}, id = "drop")}))
	gler.update(ui)
	light := [2]gler.Color{background(ui, "field"), background(ui, "drop")}
	gler.set_class(ui, gler.find(ui, "box"), "night", true)
	gler.update(ui)
	for id, k in ([]string{"field", "drop"}) {
		testing.expect(t, light[k][0] > 200)
		testing.expectf(t, background(ui, id)[0] < 80, "#%s is %v", id, background(ui, id))
	}
}

@(test)
color_scheme_errors :: proc(t: ^testing.T) {
	Case :: struct {
		css, want: string,
	}
	for c in ([]Case{
		{"col { color-scheme: sepia }", "'color-scheme' is"},
		{"col { color-scheme: light light }", "'color-scheme' is"},
		{"col { color-scheme: only }", "'color-scheme' is"},
		{"col { color: light-dark(red) }", "takes two colors"},
		{"col { color: light-dark(red, blue, green) }", "takes two colors"},
		{"col { color: light-dark(red, blu) }", "blu"},
		{"@keyframes k { to { color: light-dark(red, blue) } }", "@keyframes"},
	}) {
		ui := new_ui(c.css)
		defer gler.destroy(ui)
		errors := gler.style_errors(ui)
		testing.expectf(t, len(errors) == 1 && strings.contains(errors[0].message, c.want), "%s: %v", c.css, errors)
	}
}

// `h1` to `h6` are headings by their level, `:invalid` what set_invalid says,
// and both look different without any CSS.
@(test)
headings_and_invalid_fields_show :: proc(t: ^testing.T) {
	ui := new_ui(`h3 { color: red } input:invalid { color: blue }`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.heading("One", id = "one"), gler.heading("Three", 3, id = "three"), gler.text("Text", id = "text"), gler.input(id = "field")}))
	gler.update(ui)
	style :: proc(ui: ^gler.UI, id: string) -> gler.Style {
		return gler.computed_style(ui, gler.find(ui, id))
	}
	testing.expect(t, style(ui, "one").font_size > style(ui, "three").font_size && style(ui, "three").font_size > style(ui, "text").font_size)
	testing.expect_value(t, style(ui, "three").color, RED)
	border := style(ui, "field").border_colors
	gler.set_role(ui, gler.find(ui, "three"), .Heading, 1)
	gler.set_role(ui, gler.find(ui, "text"), .Heading, 3)
	gler.set_invalid(ui, gler.find(ui, "field"), true)
	gler.update(ui)
	testing.expect_value(t, style(ui, "three").font_size, style(ui, "one").font_size)
	testing.expect_value(t, style(ui, "text").color, RED)
	testing.expect_value(t, style(ui, "field").color, BLUE)
	testing.expect(t, style(ui, "field").border_colors != border)
	gler.set_invalid(ui, gler.find(ui, "field"), false)
	gler.update(ui)
	testing.expect_value(t, style(ui, "field").border_colors, border)
}

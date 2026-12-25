package gler_tests

import "core:fmt"
import "core:testing"
import "../gler"

// Expected values are what Chromium paints for the same CSS.
@(test)
color_functions_match_chromium :: proc(t: ^testing.T) {
	Case :: struct {
		css:  string,
		want: gler.Color,
	}
	cases := []Case {
		{"hsl(120, 50%, 50%)", {64, 191, 64, 255}},
		{"hsla(200 80% 40% / 0.5)", {20, 129, 183, 128}},
		{"hsl(30deg 100 50)", {255, 128, 0, 255}},
		{"hsl(0.5turn 60% 70%)", {133, 224, 224, 255}},
		{"hwb(90 20% 30%)", {115, 179, 51, 255}},
		{"hwb(200 60% 60%)", {128, 128, 128, 255}},
		{"lab(50% 40 -20)", {171, 90, 154, 255}},
		{"lab(80 -30 30 / 50%)", {153, 213, 139, 128}},
		{"lch(60 40 120)", {125, 154, 81, 255}},
		{"lch(40% 30 300deg)", {102, 87, 137, 255}},
		{"oklab(0.6 0.1 -0.05)", {168, 102, 156, 255}},
		{"oklab(70% -0.1 0.08)", {111, 178, 101, 255}},
		{"oklch(0.7 0.12 150)", {99, 179, 118, 255}},
		{"oklch(50% 0.1 30 / .8)", {148, 75, 64, 204}},
		{"color(srgb 0.2 0.4 0.6)", {51, 102, 153, 255}},
		{"color(srgb-linear 0.2 0.4 0.6)", {124, 170, 203, 255}},
		{"color(display-p3 0.3 0.5 0.4)", {57, 129, 100, 255}},
		{"color(xyz 0.2 0.25 0.3)", {95, 146, 144, 255}},
		{"color(xyz-d50 0.2 0.25 0.3)", {78, 147, 165, 255}},
		{"color-mix(in srgb, red, blue)", {128, 0, 128, 255}},
		{"color-mix(in srgb, red 30%, blue)", {77, 0, 179, 255}},
		{"color-mix(in oklab, #ff0000, #0000ff)", {140, 83, 162, 255}},
		{"color-mix(in oklch, #ff8000, #0080ff)", {220, 93, 199, 255}},
		{"color-mix(in hsl, red, lime)", {255, 255, 0, 255}},
		{"color-mix(in lab, white 25%, #336699)", {106, 138, 178, 255}},
		{"color-mix(in srgb-linear, #000, #fff)", {188, 188, 188, 255}},
		{"color-mix(in srgb, red 20%, blue 20%)", {128, 0, 128, 102}},
		{"color-mix(in srgb, rgba(255,0,0,.5), blue)", {85, 0, 170, 191}},
		{"color-mix(in oklch longer hue, #ff0000, #00ff00)", {89, 153, 255, 255}},
		{"color-mix(in hwb, #c06, #3c9)", {40, 26, 204, 255}},
		{"color-mix(in lch, #f80, #08f)", {255, 75, 185, 255}},
		{"color-mix(in xyz, red, lime)", {188, 188, 0, 255}},
		{"rgb(none 128 255)", {0, 128, 255, 255}},
		{"lab(100 0 0)", {255, 255, 255, 255}},
		{"RGB(10 20 30)", {10, 20, 30, 255}},
	}
	for c in cases {
		ui := new_ui(fmt.tprintf("#x {{ color: %s }}", c.css))
		root := gler.mount(ui, gler.col(id = "x"))
		gler.update(ui)
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%s: %v", c.css, gler.style_errors(ui))
		got := gler.computed_style(ui, root).color
		tol := 2 if c.want[3] == 255 else 3
		ok := true
		for k in 0 ..< 4 do if abs(int(got[k]) - int(c.want[k])) > tol do ok = false
		testing.expectf(t, ok, "%s: got %v, want %v", c.css, got, c.want)
		gler.destroy(ui)
	}
	bad := []string {
		"hsl(120 50% 50%, 1)",
		"hwb(90, 20%, 30%)",
		"lab(50 40)",
		"oklch(0.5 0.1 30 0.5)",
		"oklch(0.5 0.1 10%)",
		"hsl(from red h s)",
		"color(rec2100 0 0 0)",
		"color-mix(red, blue)",
		"color-mix(in srgb, red)",
		"color-mix(in srgb, currentcolor, nocolor)",
		"color-mix(in srgb, red 0%, blue 0%)",
		"color-mix(in cmyk, red, blue)",
		"device-cmyk(0 0 0 1)",
	}
	for decl in bad {
		ui := new_ui(fmt.tprintf("#x {{ color: %s }}", decl))
		testing.expectf(t, len(gler.style_errors(ui)) == 1, "%s should fail once, got %v", decl, gler.style_errors(ui))
		gler.destroy(ui)
	}
}

// A hue is powerless where a color is achromatic (transparent, gray, white):
// the mix takes the other color's instead of sweeping around the wheel.
@(test)
color_mix_powerless_hues_follow_the_other_color :: proc(t: ^testing.T) {
	Case :: struct {
		mix, want: string,
	}
	cases := []Case {
		{"color-mix(in hsl, transparent, blue)", "rgb(0 0 255 / 50%)"},
		{"color-mix(in hsl, blue, transparent)", "rgb(0 0 255 / 50%)"},
		{"color-mix(in hwb, transparent, blue)", "rgb(0 0 255 / 50%)"},
		// oklch(blue) = 0.452014 0.313214 264.052; white has L 1, C 0.
		{"color-mix(in oklch, white, blue)", "oklch(0.726007 0.156607 264.052)"},
		{"color-mix(in oklch, blue, white)", "oklch(0.726007 0.156607 264.052)"},
		{"color-mix(in lch, gray, red 0%)", "gray"},
	}
	for c in cases {
		ui := new_ui(fmt.tprintf("#x {{ color: %s }} #y {{ color: %s }}", c.mix, c.want))
		root := gler.mount(ui, gler.col(id = "x", children = {gler.col(id = "y")}))
		gler.update(ui)
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%s: %v", c.mix, gler.style_errors(ui))
		got := gler.computed_style(ui, root).color
		want := gler.computed_style(ui, gler.find(ui, "y")).color
		ok := true
		for k in 0 ..< 4 do if abs(int(got[k]) - int(want[k])) > 2 do ok = false
		testing.expectf(t, ok, "%s: got %v, want %v (%s)", c.mix, got, want, c.want)
		gler.destroy(ui)
	}
}

// A hue method means nothing in a rectangular space; display-p3 mixes.
@(test)
color_mix_spaces_and_hue_methods :: proc(t: ^testing.T) {
	for decl in ([]string{"color-mix(in srgb shorter hue, red, blue)", "color-mix(in oklab longer hue, red, blue)"}) {
		ui := new_ui(fmt.tprintf("#x {{ color: %s }}", decl))
		testing.expectf(t, len(gler.style_errors(ui)) == 1, "%s should fail once, got %v", decl, gler.style_errors(ui))
		gler.destroy(ui)
	}
	Case :: struct {
		css:  string,
		want: gler.Color,
	}
	for c in ([]Case{
		{"color-mix(in display-p3, #336699, #336699)", {0x33, 0x66, 0x99, 255}},
		{"color-mix(in display-p3, black, white)", {128, 128, 128, 255}},
	}) {
		ui := new_ui(fmt.tprintf("#x {{ color: %s }}", c.css))
		root := gler.mount(ui, gler.col(id = "x"))
		gler.update(ui)
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%s: %v", c.css, gler.style_errors(ui))
		got := gler.computed_style(ui, root).color
		ok := true
		for k in 0 ..< 4 do if abs(int(got[k]) - int(c.want[k])) > 1 do ok = false
		testing.expectf(t, ok, "%s: got %v, want %v", c.css, got, c.want)
		gler.destroy(ui)
	}
}

// Huge components clip instead of becoming NaN; a negative chroma is 0, not
// a hue turned half way round; a lightness past 100% is 100%.
@(test)
color_extremes_are_finite_and_chroma_is_not_negative :: proc(t: ^testing.T) {
	pairs := [][2]string {
		{"lch(50 -40 120)", "lch(50 0 120)"},
		{"oklch(0.6 -0.2 30)", "oklch(0.6 0 30)"},
		{"hsl(1e309 50% 50%)", "hsl(1e12 50% 50%)"},
		{"oklab(1e309 1e309 -1e309)", "oklab(1e12 1e12 -1e12)"},
		{"color(srgb 1e309 -1e309 0.5)", "color(srgb 1 0 0.5)"},
		// Lightness is clamped as the color is parsed, not its sRGB result.
		{"lab(150 40 0)", "lab(100 40 0)"},
	}
	for p in pairs {
		ui := new_ui(fmt.tprintf("#x {{ color: %s }} #y {{ color: %s }}", p[0], p[1]))
		root := gler.mount(ui, gler.col(id = "x", children = {gler.col(id = "y")}))
		gler.update(ui)
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%s: %v", p[0], gler.style_errors(ui))
		got, want := gler.computed_style(ui, root).color, gler.computed_style(ui, gler.find(ui, "y")).color
		testing.expectf(t, got == want, "%s: got %v, want %v (%s)", p[0], got, want, p[1])
		gler.destroy(ui)
	}
}

// A component given as `none` takes the other color's in a mix, also from
// an analogous component of another space (CSS Color 4 §12.4); a hue is
// powerless in an authored gray too. Expected values: ColorAide's mix with
// carryforward and powerless hues.
@(test)
color_mix_carries_missing_components_forward :: proc(t: ^testing.T) {
	Case :: struct {
		css:  string,
		want: gler.Color,
	}
	for c in ([]Case{
		{"color-mix(in srgb, rgb(none 0 0), red)", {255, 0, 0, 255}},
		{"color-mix(in srgb, rgb(0 0 255 / none), rgb(255 0 0 / 0.5))", {128, 0, 128, 128}},
		{"color-mix(in oklch, hsl(none 100% 50%), oklch(0.6 0.15 200))", {0, 164, 180, 255}},
		{"color-mix(in lch, oklch(none 0.1 30), lch(60 40 120))", {146, 147, 109, 255}},
		{"color-mix(in hsl, hsl(0 0% 50%), hsl(240 100% 50%))", {64, 64, 191, 255}},
		{"color-mix(in oklch, oklch(0.6 0 0), oklch(0.6 0.2 200))", {13, 146, 152, 255}},
	}) {
		ui := new_ui(fmt.tprintf("#x {{ color: %s }}", c.css))
		root := gler.mount(ui, gler.col(id = "x"))
		gler.update(ui)
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%s: %v", c.css, gler.style_errors(ui))
		got := gler.computed_style(ui, root).color
		ok := true
		for k in 0 ..< 4 do if abs(int(got[k]) - int(c.want[k])) > 1 do ok = false
		testing.expectf(t, ok, "%s: got %v, want %v", c.css, got, c.want)
		gler.destroy(ui)
	}
}

// color-mix() mixes its colors as given, not rounded to 8-bit sRGB first:
// colors past sRGB's gamut (lab, display-p3), fractional channels and a mix
// inside a mix lose nothing until the result is clipped. Rounding first gave
// rgb(170 119 119), rgb(0 99 0), rgb(102 0 0), rgb(135 123 118) and
// rgb(108 127 158).
@(test)
color_mix_mixes_exact_colors :: proc(t: ^testing.T) {
	Case :: struct {
		css:  string,
		want: gler.Color,
	}
	for c in ([]Case{
		{"color-mix(in lab, lab(50 100 0), lab(50 -100 0))", {119, 119, 119, 255}},
		{"color-mix(in oklab, color(display-p3 0 1 0), black)", {0, 101, 0, 255}},
		{"color-mix(in srgb, rgb(100.6 0 0), rgb(101.6 0 0))", {101, 0, 0, 255}},
		{"color-mix(in lab, color-mix(in lab, lab(50 100 0) 75%, lab(50 -100 0)), lab(50 -100 0))", {63, 131, 118, 255}},
		{"color-mix(in oklab, color-mix(in oklab, #3b82f6 40%, white), black 30%)", {108, 128, 158, 255}},
	}) {
		ui := new_ui(fmt.tprintf("#x {{ color: %s }}", c.css))
		root := gler.mount(ui, gler.col(id = "x"))
		gler.update(ui)
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%s: %v", c.css, gler.style_errors(ui))
		got := gler.computed_style(ui, root).color
		testing.expectf(t, got == c.want, "%s: got %v, want %v", c.css, got, c.want)
		gler.destroy(ui)
	}
}

// Relative colors (CSS Color 5): `fn(from <origin> ...)`. Expected values
// are what Chromium 158 paints for the same CSS (a canvas fill, read back);
// with an alpha the channels may differ by one, as its premultiplied
// storage rounds.
@(test)
relative_colors_match_chromium :: proc(t: ^testing.T) {
	Case :: struct {
		css:  string,
		want: gler.Color,
	}
	cases := []Case {
		{"rgb(from #336699 r g b)", {51, 102, 153, 255}},
		{"rgb(from #336699 r g b / 50%)", {51, 102, 153, 128}},
		{"rgb(from #336699 calc(r * 0.5) g b)", {26, 102, 153, 255}},
		{"rgb(from #336699 255 g b)", {255, 102, 153, 255}},
		{"rgb(from #336699 b g r)", {153, 102, 51, 255}},
		{"rgb(from #336699 calc(r + 10) calc(g + 10) calc(b + 10) / alpha)", {61, 112, 163, 255}},
		{"rgb(from rgb(10 20 30 / 0.5) r g b / calc(alpha * 2))", {10, 20, 30, 255}},
		{"rgb(from rgb(10 20 30 / 0.5) r g b)", {10, 20, 30, 128}},
		{"rgb(from #336699 r g b / 20%)", {51, 102, 153, 51}},
		{"rgb(from #336699 r g 50%)", {51, 102, 128, 255}},
		{"rgb(from #336699 none g b)", {0, 102, 153, 255}},
		{"rgb(from #336699 r g b / none)", {51, 102, 153, 0}}, // (Chromium's canvas reads transparent black back)
		{"rgb(from #336699 clamp(0, r * 2, 255) g b)", {102, 102, 153, 255}},
		{"rgb(from #336699 min(r, 20) max(g, 100) b)", {20, 102, 153, 255}},
		{"hsl(from #336699 h s l)", {51, 102, 153, 255}},
		{"hsl(from #336699 calc(h + 60) s l)", {102, 51, 153, 255}},
		{"hsl(from #336699 h calc(s - 20) l)", {71, 102, 133, 255}},
		{"hsl(from #336699 h s calc(l + 20))", {102, 153, 204, 255}},
		{"hsl(from #336699 120 s l)", {51, 153, 51, 255}},
		{"hsl(from #336699 h 50% 50%)", {64, 128, 191, 255}},
		{"hwb(from #336699 h calc(w + 20) b)", {102, 128, 153, 255}},
		{"lab(from #336699 calc(l + 20) a b)", {107, 153, 208, 255}},
		{"lab(from #336699 l calc(a * -1) b)", {77, 97, 153, 255}},
		{"lch(from #336699 l c calc(h + 90))", {145, 74, 107, 255}},
		{"lch(from #336699 calc(l + 10) c h)", {79, 127, 180, 255}},
		{"oklab(from #336699 calc(l + 0.2) a b)", {110, 163, 218, 255}},
		{"oklab(from #336699 l calc(a * 0.5) calc(b * 0.5))", {78, 101, 127, 255}},
		{"oklch(from #336699 calc(l + 0.2) c h)", {110, 163, 218, 255}},
		{"oklch(from #336699 l c calc(h + 180))", {134, 88, 21, 255}},
		{"oklch(from #336699 l calc(c * 0.5) h)", {78, 101, 127, 255}},
		{"oklch(from #336699 0.7 0.1 h)", {109, 163, 219, 255}},
		{"oklch(from #336699 l c h / 50%)", {51, 102, 153, 128}},
		{"oklch(from #336699 l c h / calc(alpha / 2))", {51, 102, 153, 128}},
		{"oklch(from oklch(0.6 0.15 30) calc(l - 0.1) c h)", {168, 55, 42, 255}},
		{"oklch(from #336699 l c none)", {144, 73, 97, 255}},
		{"oklch(from #336699 50% c h)", {51, 102, 153, 255}},
		{"oklch(from rgb(from #336699 r g b) l c h)", {51, 102, 153, 255}},
		{"oklch(from red l c h)", {255, 0, 0, 255}},
		{"oklch(from gray l c h)", {128, 128, 128, 255}},
		{"oklch(from #fff l c h)", {255, 255, 255, 255}},
		{"color(from #336699 srgb calc(r * 0.5) g b)", {26, 102, 153, 255}},
		{"color(from #336699 display-p3 r g b)", {51, 102, 153, 255}},
		{"color(from #336699 xyz-d50 x y z)", {51, 102, 153, 255}},
		{"color(from #336699 srgb r g b / 0.5)", {51, 102, 153, 128}},
		{"hsl(from #336699 h s l / 10%)", {51, 102, 153, 26}}, // (its canvas reads 49 98 157: premultiplied storage)
		{"rgb(from hsl(120 100% 25%) r g b)", {0, 128, 0, 255}},
		{"oklch(from color(display-p3 1 0 0) l c h)", {255, 0, 0, 255}},
		// An out-of-gamut origin keeps its out-of-range hsl and hwb values (no clipping
		// before the components are read), as Chromium does.
		{"hsl(from lch(40 50 250) h s l)", {0, 105, 171, 255}},
		{"hsl(from lch(40 50 250) calc(h + 40) s l)", {0, 0, 171, 255}},
		{"hsl(from oklch(0.7 0.3 150) h s l)", {0, 203, 0, 255}},
		{"hsl(from oklch(0.7 0.3 150) h s calc(l - 10))", {0, 85, 0, 255}},
		{"hwb(from oklch(0.7 0.3 150) h w b)", {0, 203, 0, 255}},
		{"hwb(from color(display-p3 0 1 0) h w b)", {0, 255, 0, 255}},
		{"hsl(from color(display-p3 0 1 0) calc(h + 20) s l)", {0, 255, 51, 255}},
		{"hwb(from lch(40 50 250) h w b)", {0, 105, 171, 255}},
		{"hwb(from lch(40 50 250) 294.813 w b)", {151, 0, 171, 255}},
		{"hwb(from lch(40 50 250) h calc(w + 2.384) b)", {0, 106, 171, 255}},
		{"hwb(from lch(40 50 250) h w calc(b * 2))", {0, 44, 88, 255}},
	}
	for c in cases {
		ui := new_ui(fmt.tprintf("#x {{ color: %s }}", c.css))
		root := gler.mount(ui, gler.col(id = "x"))
		gler.update(ui)
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%s: %v", c.css, gler.style_errors(ui))
		got := gler.computed_style(ui, root).color
		tol := 2 if c.want[3] == 255 else 3
		ok := true
		for k in 0 ..< 4 do if abs(int(got[k]) - int(c.want[k])) > tol do ok = false
		testing.expectf(t, ok, "%s: got %v, want %v", c.css, got, c.want)
		gler.destroy(ui)
	}
}

// Invalid relative colors are style errors (Chromium rejects each), and the
// color stays what it was.
@(test)
relative_colors_report_errors :: proc(t: ^testing.T) {
	bad := []string {
		"rgb(from #336699 r, g, b)",
		"rgb(from #336699 r g b h)",
		"rgb(from #336699 r g)",
		"rgb(from #336699 x g b)",
		"rgb(from)",
		"rgb(from #336699)",
		"rgb(from #336699 calc(r * 1px) g b)",
		"rgb(from #336699 calc(r + 1px + 1%) g b)",
		"color-mix(from red, red, blue)",
		"rgb(from notacolor r g b)",
	}
	for css in bad {
		ui := new_ui(fmt.tprintf("#x {{ color: #123456; color: %s }}", css))
		root := gler.mount(ui, gler.col(id = "x"))
		gler.update(ui)
		testing.expectf(t, len(gler.style_errors(ui)) == 1, "%s: %v", css, gler.style_errors(ui))
		testing.expect_value(t, gler.computed_style(ui, root).color, gler.Color{0x12, 0x34, 0x56, 255})
		gler.destroy(ui)
	}
}

// A variable holds the origin of a relative color (or a part of one), the
// reason for the syntax: derived shades of one accent.
@(test)
relative_colors_derive_from_variables :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { --accent: #336699; --step: 0.1 }
#a { color: oklch(from var(--accent) calc(l + 0.2) c h) }
#b { --accent: #ff0000; color: oklch(from var(--accent) l c h); background: rgb(from var(--accent) r g b / 50%) }
#c { color: hsl(from var(--accent) h s calc(l + var(--step) * 100)) }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "a"), gler.col(id = "b"), gler.col(id = "c")}))
	gler.update(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	get := proc(ui: ^gler.UI, id: string) -> gler.Style {
		return gler.computed_style(ui, gler.find(ui, id))
	}
	near :: proc(a, b: gler.Color) -> bool {
		for k in 0 ..< 4 do if abs(int(a[k]) - int(b[k])) > 2 do return false
		return true
	}
	testing.expect(t, near(get(ui, "a").color, {110, 163, 218, 255}), fmt.tprint(get(ui, "a").color))
	testing.expect(t, near(get(ui, "b").color, {255, 0, 0, 255}), fmt.tprint(get(ui, "b").color))
	testing.expect(t, near(get(ui, "b").background, {255, 0, 0, 128}), fmt.tprint(get(ui, "b").background))
	// hsl(210 50% 40%) with the lightness raised by 10: hsl(210 50% 50%).
	testing.expect(t, near(get(ui, "c").color, {64, 128, 191, 255}), fmt.tprint(get(ui, "c").color))
}

// currentcolor inside color-mix() or as the origin of a relative color is
// the element's own `color` (Chromium resolves it when it computes the
// value): the color a child inherits changes what a derived border or
// background comes to.
@(test)
currentcolor_inside_color_functions :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { color: #000000 }
#a { color: #ff0000; background-color: color-mix(in srgb, currentcolor, blue); border: 1px solid oklch(from currentcolor calc(l + 0.2) c h) }
#b { background-color: rgb(from currentcolor r g b / 50%); outline: 2px solid color-mix(in srgb, currentcolor 25%, #ffffff) }
#c { color: #336699; caret-color: oklch(from currentcolor calc(l + 0.2) c h); accent-color: rgb(from currentcolor 255 g b) }
#d { color: color-mix(in srgb, currentcolor, #00ff00) }
#e { color: #336699; --c: rgb(from currentcolor b g r); background: var(--c); text-decoration: underline color-mix(in srgb, currentcolor, white) }
#in { background-color: color-mix(in srgb, currentcolor, #ffffff) }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "a"), gler.col(id = "b", class = "x"), gler.col(id = "c"), gler.col(id = "d"), gler.col(id = "e", children = {gler.col(id = "in")})}))
	gler.update(ui)
	for e in gler.style_errors(ui) do fmt.println(e)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	near :: proc(t: ^testing.T, got, want: gler.Color, what: string) {
		for k in 0 ..< 4 do if abs(int(got[k]) - int(want[k])) > 2 {
			testing.expectf(t, false, "%s: got %v, want %v", what, got, want)
			return
		}
	}
	get := proc(ui: ^gler.UI, id: string) -> gler.Style {
		return gler.computed_style(ui, gler.find(ui, id))
	}
	a := get(ui, "a")
	near(t, a.background, {128, 0, 128, 255}, "color-mix(currentcolor, blue) of red") // Chromium: rgb(128 0 128)
	near(t, a.border_colors[0], {255, 111, 89, 255}, "oklch(from currentcolor) of red")
	b := get(ui, "b")
	near(t, b.background, {0, 0, 0, 128}, "rgb(from currentcolor ...) of black")
	near(t, b.outline_color, {191, 191, 191, 255}, "mix 25% of black with white")
	c := get(ui, "c")
	near(t, c.caret_color, {110, 163, 218, 255}, "oklch(from currentcolor calc(l + 0.2) c h)")
	near(t, c.accent_color, {255, 102, 153, 255}, "rgb(from currentcolor 255 g b)")
	near(t, get(ui, "d").color, {0, 128, 0, 255}, "color: color-mix(currentcolor, lime) takes the inherited color") // black and lime
	e := get(ui, "e")
	near(t, e.background, {153, 102, 51, 255}, "a variable holding a relative color")
	near(t, e.decoration.color, {153, 178, 204, 255}, "text-decoration color")
	near(t, get(ui, "in").background, {153, 178, 204, 255}, "a child inherits #336699: its own currentcolor")
}

@(test)
currentcolor_color_functions_report_errors :: proc(t: ^testing.T) {
	bad := []string {
		"#x { box-shadow: 0 0 2px color-mix(in srgb, currentcolor, red) }",
		"#x { background: linear-gradient(color-mix(in srgb, currentcolor, red), blue) }",
		"#x { color: color-mix(in nope, currentcolor, red) }",
		"#x { color: rgb(from currentcolor r g) }",
	}
	for css in bad {
		ui := new_ui(css)
		testing.expectf(t, len(gler.style_errors(ui)) == 1, "%s: %v", css, gler.style_errors(ui))
		gler.destroy(ui)
	}
}

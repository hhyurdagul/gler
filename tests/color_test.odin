package skald_tests

import "core:fmt"
import "core:testing"
import sk "../skald"

// Expected values are what Chromium paints for the same CSS.
@(test)
color_functions_match_chromium :: proc(t: ^testing.T) {
	Case :: struct {
		css:  string,
		want: sk.Color,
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
		root := sk.mount(ui, sk.col(id = "x"))
		sk.update(ui)
		testing.expectf(t, len(sk.style_errors(ui)) == 0, "%s: %v", c.css, sk.style_errors(ui))
		got := sk.computed_style(ui, root).color
		tol := 2 if c.want[3] == 255 else 3
		ok := true
		for k in 0 ..< 4 do if abs(int(got[k]) - int(c.want[k])) > tol do ok = false
		testing.expectf(t, ok, "%s: got %v, want %v", c.css, got, c.want)
		sk.destroy(ui)
	}
	bad := []string {
		"hsl(120 50% 50%, 1)",
		"hwb(90, 20%, 30%)",
		"lab(50 40)",
		"oklch(0.5 0.1 30 0.5)",
		"oklch(0.5 0.1 10%)",
		"hsl(from red h s l)",
		"color(rec2100 0 0 0)",
		"color-mix(red, blue)",
		"color-mix(in srgb, red)",
		"color-mix(in srgb, currentcolor, blue)",
		"color-mix(in srgb, red 0%, blue 0%)",
		"color-mix(in cmyk, red, blue)",
		"device-cmyk(0 0 0 1)",
	}
	for decl in bad {
		ui := new_ui(fmt.tprintf("#x {{ color: %s }}", decl))
		testing.expectf(t, len(sk.style_errors(ui)) == 1, "%s should fail once, got %v", decl, sk.style_errors(ui))
		sk.destroy(ui)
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
		root := sk.mount(ui, sk.col(id = "x", children = {sk.col(id = "y")}))
		sk.update(ui)
		testing.expectf(t, len(sk.style_errors(ui)) == 0, "%s: %v", c.mix, sk.style_errors(ui))
		got := sk.computed_style(ui, root).color
		want := sk.computed_style(ui, sk.find(ui, "y")).color
		ok := true
		for k in 0 ..< 4 do if abs(int(got[k]) - int(want[k])) > 2 do ok = false
		testing.expectf(t, ok, "%s: got %v, want %v (%s)", c.mix, got, want, c.want)
		sk.destroy(ui)
	}
}

// A hue method means nothing in a rectangular space; display-p3 mixes.
@(test)
color_mix_spaces_and_hue_methods :: proc(t: ^testing.T) {
	for decl in ([]string{"color-mix(in srgb shorter hue, red, blue)", "color-mix(in oklab longer hue, red, blue)"}) {
		ui := new_ui(fmt.tprintf("#x {{ color: %s }}", decl))
		testing.expectf(t, len(sk.style_errors(ui)) == 1, "%s should fail once, got %v", decl, sk.style_errors(ui))
		sk.destroy(ui)
	}
	Case :: struct {
		css:  string,
		want: sk.Color,
	}
	for c in ([]Case{
		{"color-mix(in display-p3, #336699, #336699)", {0x33, 0x66, 0x99, 255}},
		{"color-mix(in display-p3, black, white)", {128, 128, 128, 255}},
	}) {
		ui := new_ui(fmt.tprintf("#x {{ color: %s }}", c.css))
		root := sk.mount(ui, sk.col(id = "x"))
		sk.update(ui)
		testing.expectf(t, len(sk.style_errors(ui)) == 0, "%s: %v", c.css, sk.style_errors(ui))
		got := sk.computed_style(ui, root).color
		ok := true
		for k in 0 ..< 4 do if abs(int(got[k]) - int(c.want[k])) > 1 do ok = false
		testing.expectf(t, ok, "%s: got %v, want %v", c.css, got, c.want)
		sk.destroy(ui)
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
		root := sk.mount(ui, sk.col(id = "x", children = {sk.col(id = "y")}))
		sk.update(ui)
		testing.expectf(t, len(sk.style_errors(ui)) == 0, "%s: %v", p[0], sk.style_errors(ui))
		got, want := sk.computed_style(ui, root).color, sk.computed_style(ui, sk.find(ui, "y")).color
		testing.expectf(t, got == want, "%s: got %v, want %v (%s)", p[0], got, want, p[1])
		sk.destroy(ui)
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
		want: sk.Color,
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
		root := sk.mount(ui, sk.col(id = "x"))
		sk.update(ui)
		testing.expectf(t, len(sk.style_errors(ui)) == 0, "%s: %v", c.css, sk.style_errors(ui))
		got := sk.computed_style(ui, root).color
		ok := true
		for k in 0 ..< 4 do if abs(int(got[k]) - int(c.want[k])) > 1 do ok = false
		testing.expectf(t, ok, "%s: got %v, want %v", c.css, got, c.want)
		sk.destroy(ui)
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
		want: sk.Color,
	}
	for c in ([]Case{
		{"color-mix(in lab, lab(50 100 0), lab(50 -100 0))", {119, 119, 119, 255}},
		{"color-mix(in oklab, color(display-p3 0 1 0), black)", {0, 101, 0, 255}},
		{"color-mix(in srgb, rgb(100.6 0 0), rgb(101.6 0 0))", {101, 0, 0, 255}},
		{"color-mix(in lab, color-mix(in lab, lab(50 100 0) 75%, lab(50 -100 0)), lab(50 -100 0))", {63, 131, 118, 255}},
		{"color-mix(in oklab, color-mix(in oklab, #3b82f6 40%, white), black 30%)", {108, 128, 158, 255}},
	}) {
		ui := new_ui(fmt.tprintf("#x {{ color: %s }}", c.css))
		root := sk.mount(ui, sk.col(id = "x"))
		sk.update(ui)
		testing.expectf(t, len(sk.style_errors(ui)) == 0, "%s: %v", c.css, sk.style_errors(ui))
		got := sk.computed_style(ui, root).color
		testing.expectf(t, got == c.want, "%s: got %v, want %v", c.css, got, c.want)
		sk.destroy(ui)
	}
}

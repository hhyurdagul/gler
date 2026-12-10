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

package gler_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "../gler"
import raster "../gler/raster"

// @font-face descriptors in font matching: unicode-range (a face used only
// for its characters, the others falling through to the next family; faces
// of one family and style sharing the characters between them) and CSS
// Fonts 4's order among faces of other weights and widths. The fonts are
// Inter's weights and fallback_test.odin's square fonts, written to the
// temp directory.

@(private = "file")
INTER_REGULAR := #load("../assets/fonts/Inter-Regular.ttf")
@(private = "file")
INTER_BOLD := #load("../assets/fonts/Inter-Bold.ttf")

// Writes `data` to the temp directory as `name` (prefixed by the process
// id), returning its path; the caller removes it.
@(private = "file")
temp_font :: proc(name: string, data: []byte) -> string {
	tmp, _ := os.temp_directory(context.temp_allocator)
	path := fmt.tprintf("%s/gler-%d-%s", tmp, os.get_pid(), name)
	assert(os.write_entire_file(path, data) == nil)
	return path
}

// A 400 × 300 UI with `css` added (it must have no errors).
@(private = "file")
face_ui :: proc(t: ^testing.T, css: string) -> ^gler.UI {
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	gler.add_stylesheet(ui, "t.css", css)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "style errors: %v", gler.style_errors(ui))
	return ui
}

// The dark pixels (black text on white) in text node `id`'s box.
@(private = "file")
dark_in :: proc(ui: ^gler.UI, c: ^raster.Canvas, id: string) -> int {
	r := gler.rect(ui, gler.find(ui, id))
	dark := 0
	for y in int(r.y) ..< int(r.y + r.h) do for x in int(r.x) ..< int(r.x + r.w) do if raster.pixel(c, x, y).r < 128 do dark += 1
	return dark
}

// A face is used only for the characters of its unicode-range: the square
// font, limited to another character, leaves U+E001 to the next family
// (Inter's missing glyph, not a 20 × 28 px solid square at 40px) or to a
// next family that has it; faces of one family and style split the
// characters between them, each drawing its own.
@(test)
font_face_unicode_range :: proc(t: ^testing.T) {
	a := temp_font("range-a.ttf", synthetic_glyf_font(0xE001))
	defer os.remove(a)
	b := temp_font("range-b.ttf", synthetic_glyf_font(0xE060))
	defer os.remove(b)
	ui := face_ui(t, fmt.tprintf(`
@font-face {{ font-family: Limited; src: url(%s); unicode-range: U+E060 }}
@font-face {{ font-family: Whole; src: url(%s) }}
@font-face {{ font-family: Split; src: url(%s); unicode-range: u+e000-e00f, U+E2?? }}
@font-face {{ font-family: Split; src: url(%s); unicode-range: U+E060 }}
#root {{ background: #ffffff }}
text {{ position: absolute; left: 20px; font-size: 40px; line-height: 50px; color: #000000 }}
#limited {{ top: 0; font-family: Limited, Inter }}
#whole {{ top: 50px; font-family: Whole, Inter }}
#split {{ top: 100px; font-family: Split, Whole }}
#through {{ top: 150px; font-family: Limited, Whole }}
`, a, a, a, b))
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.text("\uE001", id = "limited"),
		gler.text("\uE001", id = "whole"),
		gler.text("\uE001\uE060", id = "split"),
		gler.text("\uE001", id = "through"),
	}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	SQUARE :: 20 * 28
	testing.expect_value(t, dark_in(ui, &c, "whole"), SQUARE)
	limited := dark_in(ui, &c, "limited")
	testing.expectf(t, limited != SQUARE, "the square was drawn for a character outside the face's unicode-range")
	testing.expect_value(t, dark_in(ui, &c, "through"), SQUARE)
	testing.expect_value(t, dark_in(ui, &c, "split"), 2 * SQUARE)
}

// Malformed unicode-ranges are style errors; well-formed ones are not.
@(test)
font_face_unicode_range_syntax :: proc(t: ^testing.T) {
	path := temp_font("range-syntax.ttf", synthetic_glyf_font(0xE001))
	defer os.remove(path)
	for value in ([?]string{"U+0-7F", "u+0025-00ff", "U+4??", "U+10FFFF", "U+0-7F, U+100-17F,U+2000"}) {
		ui := face_ui(t, fmt.tprintf("@font-face {{ font-family: F; src: url(%s); unicode-range: %s }}", path, value))
		gler.destroy(ui)
	}
	for value in ([?]string{"U+110000", "U+12-11", "U+1??????", "U+12?3", "0-7F", "U+", "U+0 - 7F", "U+0-7F,", "U+1234567", "U+0-7F foo"}) {
		ui := gler.create({size = {100, 100}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
		gler.add_stylesheet(ui, "t.css", fmt.tprintf("@font-face {{ font-family: F; src: url(%s); unicode-range: %s }}", path, value))
		errs := gler.style_errors(ui)
		testing.expectf(t, len(errs) == 1 && strings.contains(errs[0].message, "unicode-range"), "unicode-range: %s gave %v", value, errs)
		gler.destroy(ui)
	}
}

// CSS Fonts 4 matching: for a weight from 400 to 500 a lighter face comes
// before a heavier one past 500 (500 takes the face registered as 300, not
// the nearer 600); for a stretch of 100% or less a narrower face comes
// before a wider one (100% takes 75%, though 125% is as near and first). The
// faces are Inter Regular and Bold, which differ in width.
@(test)
font_face_matching_order :: proc(t: ^testing.T) {
	ui := gler.create({size = {600, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	testing.expect(t, gler.add_font(ui, "W", INTER_REGULAR, 300) == "")
	testing.expect(t, gler.add_font(ui, "W", INTER_BOLD, 600) == "")
	testing.expect(t, gler.add_font(ui, "S", INTER_BOLD, 400, false, 125) == "")
	testing.expect(t, gler.add_font(ui, "S", INTER_REGULAR, 400, false, 75) == "")
	gler.add_stylesheet(ui, "t.css", `
#root { align-items: start }
text { font-size: 30px }
#regular { font-family: Inter }
#bold { font-family: Inter; font-weight: 700 }
#w500 { font-family: W; font-weight: 500 }
#w550 { font-family: W; font-weight: 550 }
#s100 { font-family: S; font-stretch: 100% }
#s110 { font-family: S; font-stretch: 110% }
`)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "style errors: %v", gler.style_errors(ui))
	TEXT :: "Matching weights"
	gler.mount(ui, gler.col(id = "root", children = {
		gler.text(TEXT, id = "regular"),
		gler.text(TEXT, id = "bold"),
		gler.text(TEXT, id = "w500"),
		gler.text(TEXT, id = "w550"),
		gler.text(TEXT, id = "s100"),
		gler.text(TEXT, id = "s110"),
	}))
	gler.update(ui)
	w :: proc(ui: ^gler.UI, id: string) -> f32 {return gler.rect(ui, gler.find(ui, id)).w}
	regular, bold := w(ui, "regular"), w(ui, "bold")
	testing.expect(t, bold > regular + 10)
	testing.expect_value(t, w(ui, "w500"), regular)
	testing.expect_value(t, w(ui, "w550"), bold)
	testing.expect_value(t, w(ui, "s100"), regular)
	testing.expect_value(t, w(ui, "s110"), bold)
}

// `font-weight: auto` and `font-stretch: auto` (CSS Fonts 4; the initial
// values): a static font serves as normal (Inter Bold, whatever its own
// weight, is the family's face for 400, not for 900, which another face
// gives), a variable font the ranges of its own 'wght' and 'wdth' axes,
// instanced at the asked values (variable_font_test.odin's font: 60 px at
// 100px, 62.5 at weight 650, 70 at 900, 80 at 125%).
@(test)
font_face_auto_descriptors :: proc(t: ^testing.T) {
	bold := temp_font("auto-bold.ttf", INTER_BOLD)
	defer os.remove(bold)
	regular := temp_font("auto-regular.ttf", INTER_REGULAR)
	defer os.remove(regular)
	ui := face_ui(t, fmt.tprintf(`
@font-face {{ font-family: A; src: url(%s) }}
@font-face {{ font-family: A; src: url(%s); font-weight: 900 }}
@font-face {{ font-family: B; src: url(%s); font-weight: auto; font-stretch: auto; font-style: auto }}
#root {{ align-items: start }}
text {{ font-size: 30px }}
.a {{ font-family: A }}
.ref {{ font-family: Inter }}
#a900 {{ font-weight: 900 }}
#bold {{ font-weight: 700 }}
`, bold, regular, bold))
	defer gler.destroy(ui)
	TEXT :: "Matching weights"
	gler.mount(ui, gler.col(id = "root", children = {
		gler.text(TEXT, id = "a400", class = "a"),
		gler.text(TEXT, id = "a900", class = "a"),
		gler.text(TEXT, id = "regular", class = "ref"),
		gler.text(TEXT, id = "bold", class = "ref"),
	}))
	gler.update(ui)
	w :: proc(ui: ^gler.UI, id: string) -> f32 {return gler.rect(ui, gler.find(ui, id)).w}
	testing.expect(t, w(ui, "bold") > w(ui, "regular") + 10)
	testing.expect_value(t, w(ui, "a400"), w(ui, "bold"))
	testing.expect_value(t, w(ui, "a900"), w(ui, "regular"))
}

// Oblique faces with angle ranges are matched by CSS Fonts 4's order
// (§5.2): for an angle of 11deg or more the angles from it up, then those
// below it down to 0, then italic faces, then upright ones and negative
// angles; under 11deg the angles below it down to 0, then those above;
// for italic, italic faces, then the angles from 11deg up, then those
// below; for a negative angle the same order mirrored. Faces: Inter
// Regular (R) and Bold (B), which differ in width.
@(test)
font_face_oblique_ranges_match_by_angle :: proc(t: ^testing.T) {
	bold := temp_font("oblique-bold.ttf", INTER_BOLD)
	defer os.remove(bold)
	regular := temp_font("oblique-regular.ttf", INTER_REGULAR)
	defer os.remove(regular)
	ui := face_ui(t, fmt.tprintf(`
@font-face {{ font-family: O; src: url(%s); font-style: normal }}
@font-face {{ font-family: O; src: url(%s); font-style: oblique 20deg 10deg }}
@font-face {{ font-family: P; src: url(%s); font-style: oblique 30deg }}
@font-face {{ font-family: P; src: url(%s); font-style: oblique 12deg 14deg }}
@font-face {{ font-family: I; src: url(%s); font-style: italic }}
@font-face {{ font-family: I; src: url(%s); font-style: oblique }}
#root {{ align-items: start }}
text {{ font-size: 30px }}
`, regular, bold, regular, bold, regular, bold))
	defer gler.destroy(ui)
	TEXT :: "Matching angles"
	Case :: struct {
		family, style: string,
		bold:          bool,
	}
	cases := [?]Case {
		{"O", "normal", false}, // oblique 0deg: the upright face
		{"O", "oblique 15deg", true}, // in 10..20
		{"O", "oblique 30deg", true}, // below it: 20
		{"O", "oblique 5deg", true}, // nothing in 0..5; above it: 10
		{"O", "oblique -10deg", false}, // mirrored: the upright face before positive angles
		{"O", "italic", true}, // no italic face: 11 in 10..20
		{"P", "oblique 20deg", false}, // above it (30) before below it (14)
		{"P", "oblique 8deg", true}, // nothing below it: above it, nearest first (12)
		{"P", "italic", true}, // from 11 up: 12 before 30
		{"I", "oblique 20deg", true}, // the oblique (14deg) face before the italic one
		{"I", "italic", false},
		{"I", "normal", true}, // oblique 0deg: positive angles before italic
	}
	kids := make([dynamic]gler.Desc, context.temp_allocator)
	sheet := strings.builder_make(context.temp_allocator)
	for c, k in cases {
		id := fmt.tprintf("c%d", k)
		append(&kids, gler.text(TEXT, id = id))
		fmt.sbprintf(&sheet, "#%s {{ font-family: %s; font-style: %s }}\n", id, c.family, c.style)
	}
	append(&kids, gler.text(TEXT, id = "regular"), gler.text(TEXT, id = "bold"))
	strings.write_string(&sheet, "#regular { font-family: Inter } #bold { font-family: Inter; font-weight: 700 }")
	gler.add_stylesheet(ui, "cases.css", strings.to_string(sheet))
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "style errors: %v", gler.style_errors(ui))
	gler.mount(ui, gler.col(id = "root", children = kids[:]))
	gler.update(ui)
	w :: proc(ui: ^gler.UI, id: string) -> f32 {return gler.rect(ui, gler.find(ui, id)).w}
	regular_w, bold_w := w(ui, "regular"), w(ui, "bold")
	testing.expectf(t, bold_w > regular_w + 5, "Inter: %v and %v px wide", regular_w, bold_w)
	for c, k in cases {
		got := w(ui, fmt.tprintf("c%d", k))
		want := bold_w if c.bold else regular_w
		testing.expectf(t, got == want, "%s, font-style: %s: the %s face", c.family, c.style, "regular" if c.bold else "bold")
	}
}

// Bad @font-face font-style, font-weight and font-stretch values are style
// errors that say why.
@(test)
font_face_style_descriptor_errors :: proc(t: ^testing.T) {
	path := temp_font("bad-style.ttf", INTER_REGULAR)
	defer os.remove(path)
	ui := gler.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer gler.destroy(ui)
	for c in ([?]struct {
		decl, error: string,
	} {
		{"font-style: oblique 100deg", "between -90deg and 90deg"},
		{"font-style: oblique 1deg 2deg 3deg", "an angle or a range of two"},
		{"font-style: oblique 10px", "font-style"},
		{"font-style: italic 10deg", "only after oblique"},
		{"font-style: slanted", "invalid @font-face font-style 'slanted'"},
		{"font-weight: auto 400", "invalid @font-face font-weight 'auto'"},
		{"font-stretch: auto 50%", "@font-face font-stretch"},
	}) {
		errs := gler.add_stylesheet(ui, "bad.css", fmt.tprintf("@font-face {{ font-family: X; src: url(%s); %s }}", path, c.decl))
		testing.expectf(t, len(errs) == 1 && strings.contains(errs[0].message, c.error), "%s: %v", c.decl, errs)
	}
}

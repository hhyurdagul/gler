package skald_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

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
	path := fmt.tprintf("%s/skald-%d-%s", tmp, posix.getpid(), name)
	assert(os.write_entire_file(path, data) == nil)
	return path
}

// A 400 × 300 UI with `css` added (it must have no errors).
@(private = "file")
face_ui :: proc(t: ^testing.T, css: string) -> ^sk.UI {
	ui := sk.create({size = {400, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	sk.add_stylesheet(ui, "t.css", css)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "style errors: %v", sk.style_errors(ui))
	return ui
}

// The dark pixels (black text on white) in text node `id`'s box.
@(private = "file")
dark_in :: proc(ui: ^sk.UI, c: ^raster.Canvas, id: string) -> int {
	r := sk.rect(ui, sk.find(ui, id))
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.text("\uE001", id = "limited"),
		sk.text("\uE001", id = "whole"),
		sk.text("\uE001\uE060", id = "split"),
		sk.text("\uE001", id = "through"),
	}))
	c := sk.render(ui)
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
		sk.destroy(ui)
	}
	for value in ([?]string{"U+110000", "U+12-11", "U+1??????", "U+12?3", "0-7F", "U+", "U+0 - 7F", "U+0-7F,", "U+1234567", "U+0-7F foo"}) {
		ui := sk.create({size = {100, 100}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
		sk.add_stylesheet(ui, "t.css", fmt.tprintf("@font-face {{ font-family: F; src: url(%s); unicode-range: %s }}", path, value))
		errs := sk.style_errors(ui)
		testing.expectf(t, len(errs) == 1 && strings.contains(errs[0].message, "unicode-range"), "unicode-range: %s gave %v", value, errs)
		sk.destroy(ui)
	}
}

// CSS Fonts 4 matching: for a weight from 400 to 500 a lighter face comes
// before a heavier one past 500 (500 takes the face registered as 300, not
// the nearer 600); for a stretch of 100% or less a narrower face comes
// before a wider one (100% takes 75%, though 125% is as near and first). The
// faces are Inter Regular and Bold, which differ in width.
@(test)
font_face_matching_order :: proc(t: ^testing.T) {
	ui := sk.create({size = {600, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	defer sk.destroy(ui)
	testing.expect(t, sk.add_font(ui, "W", INTER_REGULAR, 300))
	testing.expect(t, sk.add_font(ui, "W", INTER_BOLD, 600))
	testing.expect(t, sk.add_font(ui, "S", INTER_BOLD, 400, false, 125))
	testing.expect(t, sk.add_font(ui, "S", INTER_REGULAR, 400, false, 75))
	sk.add_stylesheet(ui, "t.css", `
#root { align-items: start }
text { font-size: 30px }
#regular { font-family: Inter }
#bold { font-family: Inter; font-weight: 700 }
#w500 { font-family: W; font-weight: 500 }
#w550 { font-family: W; font-weight: 550 }
#s100 { font-family: S; font-stretch: 100% }
#s110 { font-family: S; font-stretch: 110% }
`)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "style errors: %v", sk.style_errors(ui))
	TEXT :: "Matching weights"
	sk.mount(ui, sk.col(id = "root", children = {
		sk.text(TEXT, id = "regular"),
		sk.text(TEXT, id = "bold"),
		sk.text(TEXT, id = "w500"),
		sk.text(TEXT, id = "w550"),
		sk.text(TEXT, id = "s100"),
		sk.text(TEXT, id = "s110"),
	}))
	sk.update(ui)
	w :: proc(ui: ^sk.UI, id: string) -> f32 {return sk.rect(ui, sk.find(ui, id)).w}
	regular, bold := w(ui, "regular"), w(ui, "bold")
	testing.expect(t, bold > regular + 10)
	testing.expect_value(t, w(ui, "w500"), regular)
	testing.expect_value(t, w(ui, "w550"), bold)
	testing.expect_value(t, w(ui, "s100"), regular)
	testing.expect_value(t, w(ui, "s110"), bold)
}

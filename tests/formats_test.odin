package skald_tests

import "core:strings"
import "core:testing"
import sk "../skald"
import jpeg "../skald/formats/jpeg"
import raster "../skald/raster"

// The opt-in file formats (skald/formats), each registered by importing
// its package (as this one does), and what an app that did not import one
// is told.
//
// The fixtures in tests/data/formats: halves.jpg, 16 × 16, red then blue
// (cjpeg, baseline and progressive).

@(private = "file")
DATA :: "data/formats/"

// JPEG: the halves come out red and blue (JPEG decoders round differently:
// near those colors), baseline and progressive.
@(test)
jpeg_opt_in :: proc(t: ^testing.T) {
	for file in ([2][]u8{#load(DATA + "halves.jpg"), #load(DATA + "halves-progressive.jpg")}) {
		s, err := jpeg.decode(file, context.temp_allocator)
		if !testing.expectf(t, err == "", "%s", err) do continue
		testing.expect_value(t, [3]int{s.w, s.h, s.channels}, [3]int{16, 16, 3})
		near :: proc(p: []u8, want: [3]int) -> bool {
			for k in 0 ..< 3 do if abs(int(p[k]) - want[k]) > 8 do return false
			return true
		}
		left, right := s.pixels[(8 * 16 + 2) * 3:][:3], s.pixels[(8 * 16 + 13) * 3:][:3]
		testing.expectf(t, near(left, {255, 0, 0}) && near(right, {0, 0, 255}), "%v %v", left, right)
	}
	ui := new_ui()
	defer sk.destroy(ui)
	testing.expect_value(t, sk.add_image(ui, "j", #load(DATA + "halves.jpg")), "")
	cut := #load(DATA + "halves.jpg")
	testing.expect(t, strings.has_prefix(sk.add_image(ui, "k", cut[:100]), "damaged JPEG"))
}

// An image or font of a format whose package is not imported is refused
// as data, naming the package to import; bytes of no known format too.
@(test)
format_not_enabled :: proc(t: ^testing.T) {
	_, err := raster.decode_image_with(#load(DATA + "halves.jpg"), nil, 64, context.temp_allocator)
	testing.expect_value(t, err, "format not enabled: import skald/formats/jpeg")
	_, err = raster.decode_image_with(transmute([]u8)string("RIFF\x10\x00\x00\x00WEBPVP8L"), nil, 64, context.temp_allocator)
	testing.expect_value(t, err, "format not enabled: import skald/formats/webp")
	_, err = raster.decode_image_with({1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12}, nil, 64, context.temp_allocator)
	testing.expect(t, strings.has_prefix(err, "not an image of a format Skald reads"))
	// Registered formats are read.
	_, err = raster.decode_image_with(#load(DATA + "halves.jpg"), raster.registered_image_formats(), 64, context.temp_allocator)
	testing.expect_value(t, err, "")
	_, ferr := sk.decode_font_file_with(transmute([]u8)string("wOF2\x00\x01\x00\x00"), nil, context.temp_allocator)
	testing.expect_value(t, ferr, "format not enabled: import skald/formats/woff2")
	_, ferr = sk.decode_font_file_with(transmute([]u8)string("wOFF\x00\x01\x00\x00"), nil, context.temp_allocator)
	testing.expect_value(t, ferr, "format not enabled: import skald/formats/woff")
	ui := new_ui()
	defer sk.destroy(ui)
	testing.expect(t, !sk.add_font(ui, "W", transmute([]u8)string("wOF2\x00\x01\x00\x00")))
	// An sfnt is itself, not copied.
	ttf := #load("../assets/fonts/Inter-Regular.ttf")
	same, serr := sk.decode_font_file(ttf, context.temp_allocator)
	testing.expect(t, serr == "" && raw_data(same) == raw_data(ttf))
}

package skald_tests

import "core:strings"
import "core:testing"
import sk "../skald"
import jpeg "../skald/formats/jpeg"
import webp "../skald/formats/webp"
import raster "../skald/raster"

// The opt-in file formats (skald/formats): JPEG and WebP images, each
// registered by importing its package (as this one does), and what an app
// that did not import one is told.
//
// The fixtures in tests/data/formats: WebP files made by cwebp (libwebp
// 1.6) from small generated images, each with the pixels dwebp decodes
// from it (`dwebp -nodither -pam`, the header cut: what Chromium shows,
// libwebp being its decoder); halves.jpg, 16 × 16, red then blue (cjpeg,
// baseline and progressive).

@(private = "file")
DATA :: "data/formats/"

@(private = "file")
WEBP_CASES := [?]struct {
	name:   string,
	file:   []u8,
	pixels: []u8,
	w, h:   int,
}{
	{"lossy", #load(DATA + "lossy.webp"), #load(DATA + "lossy.webp.rgba"), 40, 24},
	{"lossy, simple filter", #load(DATA + "lossy-simple.webp"), #load(DATA + "lossy-simple.webp.rgba"), 40, 24},
	{"lossy, lossless alpha", #load(DATA + "lossy-alpha.webp"), #load(DATA + "lossy-alpha.webp.rgba"), 33, 17},
	{"lossy, raw alpha", #load(DATA + "lossy-alpha-raw.webp"), #load(DATA + "lossy-alpha-raw.webp.rgba"), 33, 17},
	{"lossless", #load(DATA + "lossless.webp"), #load(DATA + "lossless.webp.rgba"), 33, 17},
}

// Lossy and lossless WebP files, with alpha raw or compressed and
// filtered, decode to the pixels libwebp gives, to the byte.
@(test)
webp_decodes_as_libwebp :: proc(t: ^testing.T) {
	for c in WEBP_CASES {
		s, err := webp.decode(c.file, context.temp_allocator)
		if !testing.expectf(t, err == "", "%s: %s", c.name, err) do continue
		testing.expectf(t, s.w == c.w && s.h == c.h && s.channels == 4 && s.depth == 8, "%s: %dx%d, %d channels", c.name, s.w, s.h, s.channels)
		if len(s.pixels) != len(c.pixels) {
			testing.expectf(t, false, "%s: %d bytes of pixels, %d expected", c.name, len(s.pixels), len(c.pixels))
			continue
		}
		diff := 0
		for b, k in s.pixels do if b != c.pixels[k] do diff += 1
		testing.expectf(t, diff == 0, "%s: %d of %d bytes differ from libwebp's", c.name, diff, len(c.pixels))
	}
}

// Of an animated WebP the first frame shows, at its offset on a
// transparent canvas of the animation's size.
@(test)
webp_animation_first_frame :: proc(t: ^testing.T) {
	s, err := webp.decode(#load(DATA + "animated.webp"), context.temp_allocator)
	if !testing.expectf(t, err == "", "%s", err) do return
	testing.expect_value(t, [2]int{s.w, s.h}, [2]int{40, 24})
	frame := #load(DATA + "animated-frame1.rgba") // 9 × 7 at (4, 2)
	ok := true
	for y in 0 ..< 24 do for x in 0 ..< 40 {
		want := [4]u8{}
		if x >= 4 && x < 13 && y >= 2 && y < 9 do want = ([^][4]u8)(raw_data(frame))[(y - 2) * 9 + x - 4]
		if ([^][4]u8)(raw_data(s.pixels))[y * 40 + x] != want do ok = false
	}
	testing.expect(t, ok, "the first frame at (4, 2) on a transparent 40 × 24 canvas")
}

// A WebP image through add_image: premultiplied, its natural size.
@(test)
webp_through_add_image :: proc(t: ^testing.T) {
	ui := new_ui(`#root { align-items: flex-start }`)
	defer sk.destroy(ui)
	testing.expect_value(t, sk.add_image(ui, "pic", #load(DATA + "lossy-alpha.webp")), "")
	sk.mount(ui, sk.col(id = "root", children = {sk.image("pic", id = "pic")}))
	sk.update(ui)
	testing.expect_value(t, sk.image_size(ui, sk.find(ui, "pic")), [2]int{33, 17})
	img, err := raster.decode_image(#load(DATA + "lossy-alpha.webp"), sk.MAX_IMAGE_SIDE, context.temp_allocator)
	if !testing.expectf(t, err == "", "%s", err) do return
	want := #load(DATA + "lossy-alpha.webp.rgba")
	ok := true
	for p, k in img.pixels {
		s := want[4 * k:][:4]
		a := u32(s[3])
		if p != {u8((u32(s[0]) * a + 127) / 255), u8((u32(s[1]) * a + 127) / 255), u8((u32(s[2]) * a + 127) / 255), s[3]} do ok = false
	}
	testing.expect(t, ok, "the pixels premultiplied")
}

// Damaged WebP files (cut short anywhere, bytes changed) are refused with a
// message or decode to something; they never crash.
@(test)
webp_damaged :: proc(t: ^testing.T) {
	for c in WEBP_CASES {
		for n in 0 ..< len(c.file) {
			_, err := webp.decode(c.file[:n], context.temp_allocator)
			testing.expectf(t, err != "", "%s cut to %d bytes decoded", c.name, n)
			free_all(context.temp_allocator)
		}
		// Each byte past the RIFF header changed: refused, or the image
		// still the size the header says (VP8X's, VP8's or VP8L's).
		buf := make([]u8, len(c.file))
		defer delete(buf)
		for k in 12 ..< len(c.file) {
			for v in ([3]u8{0, 0xff, c.file[k] ~ 0x10}) {
				copy(buf, c.file)
				buf[k] = v
				s, err := webp.decode(buf, context.temp_allocator)
				testing.expectf(t, err != "" || len(s.pixels) == 4 * s.w * s.h, "%s: byte %d set to %d", c.name, k, v)
				free_all(context.temp_allocator)
			}
		}
	}
}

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
	_, err = raster.decode_image_with(#load(DATA + "lossless.webp"), nil, 64, context.temp_allocator)
	testing.expect_value(t, err, "format not enabled: import skald/formats/webp")
	_, err = raster.decode_image_with({1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12}, nil, 64, context.temp_allocator)
	testing.expect(t, strings.has_prefix(err, "not an image of a format Skald reads"))
	// Registered formats are read.
	_, err = raster.decode_image_with(#load(DATA + "lossless.webp"), raster.registered_image_formats(), 64, context.temp_allocator)
	testing.expect_value(t, err, "")
	_, ferr := sk.decode_font_file_with(transmute([]u8)string("wOF2\x00\x01\x00\x00"), nil, context.temp_allocator)
	testing.expect_value(t, ferr, "format not enabled: import skald/formats/woff2")
	_, ferr = sk.decode_font_file_with(transmute([]u8)string("wOFF\x00\x01\x00\x00"), nil, context.temp_allocator)
	testing.expect_value(t, ferr, "format not enabled: import skald/formats/woff")
	// An sfnt is itself, not copied.
	ttf := #load("../assets/fonts/Inter-Regular.ttf")
	same, serr := sk.decode_font_file(ttf, context.temp_allocator)
	testing.expect(t, serr == "" && raw_data(same) == raw_data(ttf))
}

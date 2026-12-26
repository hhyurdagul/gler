package gler_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "../gler"
import jpeg "../gler/formats/jpeg"
import webp "../gler/formats/webp"
import _ "../gler/formats/woff"
import woff2 "../gler/formats/woff2"
import raster "../gler/raster"

// The opt-in file formats (gler/formats): JPEG and WebP images, WOFF and
// WOFF2 fonts, each registered by importing its package (as this one
// does), and what an app that did not import one is told.
//
// The fixtures in tests/data/formats: WebP files made by cwebp (libwebp
// 1.6) from small generated images, each with the pixels dwebp decodes
// from it (`dwebp -nodither -pam`, the header cut: what Chromium shows,
// libwebp being its decoder); halves.jpg, 16 × 16, red then blue (cjpeg);
// a subset of Inter (inter.ttf) and a small CFF font (cff.otf) made
// canonical by fontTools (`woff2.decompress(woff2.compress(font))`), with
// fontTools' WOFF2 (glyf and loca transformed; hmtx too; none) and WOFF
// conversions; a collection of three Inter subsets (two sharing most
// tables) as fontTools writes it, and its WOFF2 encodings
// (woff2_collection.py says how they were made); and Inter's license
// compressed by Brotli (Python's brotli: quality 11, window 22, text mode;
// quality 5, window 10).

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
	defer gler.destroy(ui)
	testing.expect_value(t, gler.add_image(ui, "pic", #load(DATA + "lossy-alpha.webp")), "")
	gler.mount(ui, gler.col(id = "root", children = {gler.image("pic", id = "pic")}))
	gler.update(ui)
	testing.expect_value(t, gler.image_size(ui, gler.find(ui, "pic")), [2]int{33, 17})
	img, err := raster.decode_image(#load(DATA + "lossy-alpha.webp"), gler.MAX_IMAGE_SIDE, context.temp_allocator)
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
	defer gler.destroy(ui)
	testing.expect_value(t, gler.add_image(ui, "j", #load(DATA + "halves.jpg")), "")
	cut := #load(DATA + "halves.jpg")
	testing.expect(t, strings.has_prefix(gler.add_image(ui, "k", cut[:100]), "damaged JPEG"))
	// Scans of ten bytes that each go over 8192 x 8192 px.
	many := make([dynamic]u8, context.temp_allocator)
	append(&many, 0xff, 0xd8, 0xff, 0xdb, 0, 67, 0)
	for _ in 0 ..< 64 do append(&many, 1)
	append(&many, 0xff, 0xc2, 0, 11, 8, 0x20, 0, 0x20, 0, 1, 1, 0x11, 0)
	for _ in 0 ..< 100_000 do append(&many, 0xff, 0xda, 0, 8, 1, 1, 0, 0, 0, 0x10)
	append(&many, 0xff, 0xd9)
	testing.expect_value(t, gler.add_image(ui, "many", many[:]), "JPEG image with too many scans")
}

// An image or font of a format whose package is not imported is refused
// as data, naming the package to import; bytes of no known format too.
@(test)
format_not_enabled :: proc(t: ^testing.T) {
	_, err := raster.decode_image_with(#load(DATA + "halves.jpg"), nil, 64, context.temp_allocator)
	testing.expect_value(t, err, "format not enabled: import gler/formats/jpeg")
	_, err = raster.decode_image_with(#load(DATA + "lossless.webp"), nil, 64, context.temp_allocator)
	testing.expect_value(t, err, "format not enabled: import gler/formats/webp")
	_, err = raster.decode_image_with({1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12}, nil, 64, context.temp_allocator)
	testing.expect(t, strings.has_prefix(err, "not an image of a format Gler reads"))
	// Registered formats are read.
	_, err = raster.decode_image_with(#load(DATA + "lossless.webp"), raster.registered_image_formats(), 64, context.temp_allocator)
	testing.expect_value(t, err, "")
	_, ferr := gler.decode_font_file_with(#load(DATA + "inter.woff2"), nil, context.temp_allocator)
	testing.expect_value(t, ferr, "format not enabled: import gler/formats/woff2")
	_, ferr = gler.decode_font_file_with(#load(DATA + "inter.woff"), nil, context.temp_allocator)
	testing.expect_value(t, ferr, "format not enabled: import gler/formats/woff")
	// An sfnt is itself, not copied.
	ttf := #load(DATA + "inter.ttf")
	same, serr := gler.decode_font_file(ttf, context.temp_allocator)
	testing.expect(t, serr == "" && raw_data(same) == raw_data(ttf))
}

@(private = "file")
FONT_CASES := [?]struct {
	name: string,
	file: []u8,
	sfnt: []u8,
}{
	{"inter.woff", #load(DATA + "inter.woff"), #load(DATA + "inter.ttf")},
	{"inter.woff2 (glyf, loca transformed)", #load(DATA + "inter.woff2"), #load(DATA + "inter.ttf")},
	{"inter-hmtx.woff2 (glyf, loca, hmtx transformed)", #load(DATA + "inter-hmtx.woff2"), #load(DATA + "inter.ttf")},
	{"inter-null.woff2 (nothing transformed)", #load(DATA + "inter-null.woff2"), #load(DATA + "inter.ttf")},
	{"cff.woff", #load(DATA + "cff.woff"), #load(DATA + "cff.otf")},
	{"cff.woff2", #load(DATA + "cff.woff2"), #load(DATA + "cff.otf")},
	{"collection.woff2 (glyf, loca transformed)", #load(DATA + "collection.woff2"), #load(DATA + "collection.ttc")},
	{"collection-hmtx.woff2 (glyf, loca, hmtx transformed)", #load(DATA + "collection-hmtx.woff2"), #load(DATA + "collection.ttc")},
}

// WOFF and WOFF2 files converted by fontTools decode to the font they were
// made from, byte for byte.
@(test)
woff_decodes_to_the_original :: proc(t: ^testing.T) {
	for c in FONT_CASES {
		out, err := gler.decode_font_file(c.file, context.temp_allocator)
		if !testing.expectf(t, err == "", "%s: %s", c.name, err) do continue
		if len(out) != len(c.sfnt) {
			testing.expectf(t, false, "%s: %d bytes, %d expected", c.name, len(out), len(c.sfnt))
			continue
		}
		first := -1
		for b, k in out do if b != c.sfnt[k] && first < 0 do first = k
		testing.expectf(t, first < 0, "%s: differs from the original from byte %d", c.name, first)
	}
}

// Every font of a collection whose fonts share tables shapes as the font
// it is, as fontTools wrote it (the twin's and the bold font's tables it
// shares with the first lie before their own directories, which the shaper
// once ignored: each glyph came out the missing one, half an em wide), and
// as its WOFF2 decodes: the twin as the Regular subset, the bold one as
// Inter Bold.
@(test)
collection_fonts_share_tables :: proc(t: ^testing.T) {
	for file in ([2][]u8{#load(DATA + "collection.ttc"), #load(DATA + "collection.woff2")}) {
		ui := new_ui()
		defer gler.destroy(ui)
		testing.expect(t, gler.add_font(ui, "Regular", #load(DATA + "inter.ttf")) == "")
		testing.expect(t, gler.add_font(ui, "Bold", #load("../assets/fonts/Inter-Bold.ttf"), 700) == "")
		testing.expect(t, gler.add_font(ui, "Gler Twin", file) == "")
		testing.expect(t, gler.add_font(ui, "Inter", file, 700) == "")
		gler.add_stylesheet(ui, "t.css", `
#root { align-items: flex-start }
text { font-size: 30px }
#regular { font-family: Regular }
#twin { font-family: "Gler Twin" }
#bold { font-family: Bold; font-weight: 700 }
#inter-bold { font-family: Inter; font-weight: 700 }
`)
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
		gler.mount(ui, gler.col(id = "root", children = {
			gler.text("Salad fi", id = "regular"),
			gler.text("Salad fi", id = "twin"),
			gler.text("Salad fi", id = "bold"),
			gler.text("Salad fi", id = "inter-bold"),
		}))
		gler.update(ui)
		for pair in ([2][2]string{{"twin", "regular"}, {"inter-bold", "bold"}}) {
			got, want := gler.rect(ui, gler.find(ui, pair[0])), gler.rect(ui, gler.find(ui, pair[1]))
			testing.expectf(t, got.w == want.w && got.h == want.h, "%s: %v, as %s: %v", pair[0], got, pair[1], want)
		}
		testing.expect(t, gler.rect(ui, gler.find(ui, "bold")).w > gler.rect(ui, gler.find(ui, "regular")).w)
	}
}

// Brotli streams (with static dictionary words, small and large windows)
// decompress to their text.
@(test)
brotli_decompresses :: proc(t: ^testing.T) {
	text := #load("../assets/fonts/LICENSE-Inter.txt")
	for stream in ([2][]u8{#load(DATA + "license-inter.txt.br"), #load(DATA + "license-inter-q5w10.txt.br")}) {
		out, ok := woff2.brotli_decompress(stream, len(text), context.temp_allocator)
		testing.expect(t, ok && string(out) == string(text))
		// Asked for another size, it fails.
		_, ok = woff2.brotli_decompress(stream, len(text) - 1, context.temp_allocator)
		testing.expect(t, !ok)
	}
}

// A WOFF2 font from @font-face and a WOFF one from add_font lay text out as
// the TrueType font they hold does.
@(test)
woff_fonts_load :: proc(t: ^testing.T) {
	tmp, _ := os.temp_directory(context.temp_allocator)
	path := fmt.tprintf("%s/gler-%d-inter.woff2", tmp, os.get_pid())
	testing.expect(t, os.write_entire_file(path, #load(DATA + "inter.woff2")) == nil)
	defer os.remove(path)
	ui := new_ui()
	defer gler.destroy(ui)
	testing.expect(t, gler.add_font(ui, "Ttf", #load(DATA + "inter.ttf")) == "")
	testing.expect(t, gler.add_font(ui, "Web1", #load(DATA + "inter.woff")) == "")
	// A collection: its first font, as no font of it names this family.
	testing.expect(t, gler.add_font(ui, "Web Collection", #load(DATA + "collection.woff2")) == "")
	gler.add_stylesheet(ui, "t.css", fmt.tprintf(`
@font-face {{ font-family: Web2; src: url(%s) format("woff2") }}
#root {{ align-items: flex-start }}
text {{ font-size: 30px }}
#ttf {{ font-family: Ttf }}
#w1 {{ font-family: Web1 }}
#w2 {{ font-family: Web2 }}
#coll {{ font-family: "Web Collection" }}
`, path))
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
	gler.mount(ui, gler.col(id = "root", children = {gler.text("Salad fi", id = "ttf"), gler.text("Salad fi", id = "w1"), gler.text("Salad fi", id = "w2"), gler.text("Salad fi", id = "coll")}))
	gler.update(ui)
	want := gler.rect(ui, gler.find(ui, "ttf"))
	testing.expect(t, want.w > 50)
	for id in ([3]string{"w1", "w2", "coll"}) {
		r := gler.rect(ui, gler.find(ui, id))
		testing.expectf(t, r.w == want.w && r.h == want.h, "%s: %v, %v expected", id, r, want)
	}
}

// Damaged WOFF and WOFF2 files (cut short, bytes changed) are refused with
// a message or decode to something add_font checks; they never crash.
@(test)
woff_damaged :: proc(t: ^testing.T) {
	for c in FONT_CASES {
		// Cut short of the last table (past the padding after it): refused.
		for n in 4 ..< len(c.file) - 3 {
			_, err := gler.decode_font_file(c.file[:n], context.temp_allocator)
			testing.expectf(t, err != "", "%s cut to %d bytes decoded", c.name, n)
			free_all(context.temp_allocator)
		}
		// Each byte changed: refused, or a font that add_font loads or
		// refuses.
		buf := make([]u8, len(c.file))
		defer delete(buf)
		ui := new_ui()
		defer gler.destroy(ui)
		for k in 0 ..< len(c.file) {
			copy(buf, c.file)
			buf[k] ~= 0x5a
			out, err := gler.decode_font_file(buf, context.temp_allocator)
			if k < 4 do testing.expectf(t, err == "" && raw_data(out) == raw_data(buf), "%s: its signature changed, still read as WOFF", c.name)
			if err == "" && k % 16 == 0 do _ = gler.add_font(ui, "Damaged", out)
			free_all(context.temp_allocator)
		}
	}
}

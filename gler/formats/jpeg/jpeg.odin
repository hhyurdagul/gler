// JPEG images, opted into: importing this package registers the format, so
// `image(src)`, `add_image` and a font's 'sbix' bitmaps read JPEG files too
// (core:image/jpeg's decoder: baseline and progressive, 8 bits). An app that
// does not import it carries no JPEG decoder, and its JPEG files are not
// loaded ("format not enabled: import gler/formats/jpeg").
//
//	import _ "gler/formats/jpeg"
package gler_jpeg

import "base:runtime"
import "core:fmt"
import "core:image/jpeg"
import "core:mem"
import raster "../../raster"

@(init, private)
register :: proc "contextless" () {
	raster.register_image_format({"jpeg", raster.jpeg_sniff, decode, nil})
}

// JPEG bytes to their samples (gray or RGB, 8 bits, or 16 for a deeper
// file), made with `allocator`, the way up the camera says (as browsers show
// them: `image-orientation: from-image`).
decode :: proc(data: []byte, allocator: runtime.Allocator) -> (raster.Image_Samples, string) {
	if scans(data) > MAX_SCANS do return {}, "JPEG image with too many scans"
	im, err := jpeg.load_from_bytes(data, {}, allocator)
	if err != nil do return {}, fmt.tprintf("damaged JPEG image (%v)", err)
	s := raster.Image_Samples{im.width, im.height, im.channels, im.depth, im.pixels[:]}
	im.pixels = {} // they stay; the rest (a CMYK image's metadata) goes
	context.allocator = allocator
	jpeg.destroy(im)
	if s.channels == 4 { // CMYK: no JPEG has alpha
		if s.depth == 8 do cmyk_to_rgb(s.pixels[:4 * s.w * s.h], 255)
		else do cmyk_to_rgb(mem.slice_data_cast([]u16, s.pixels)[:4 * s.w * s.h], 65535)
		s.channels = 3
	}
	if o := exif_orientation(data); o > 1 {
		turned, merr := make([]u8, len(s.pixels), allocator)
		if merr != nil {
			delete(s.pixels, allocator)
			return {}, "JPEG image too large"
		}
		turn(&s, turned, o)
		delete(s.pixels, allocator)
		s.pixels = turned
	}
	return s, ""
}

// The most scans a JPEG file may have. Each goes over the whole image, and may
// take ten bytes to say; encoders write about ten.
@(private)
MAX_SCANS :: 100

@(private)
scans :: proc(data: []byte) -> (n: int) {
	for at := 2; at + 4 <= len(data); {
		if data[at] != 0xff || data[at + 1] == 0xff { // a scan's data, or a fill byte
			at += 1
			continue
		}
		switch data[at + 1] {
		case 0x00, 0x01, 0xd0 ..= 0xd9: // in a scan's data, and the markers with nothing after them
			at += 2
		case:
			if data[at + 1] == 0xda do n += 1
			at += 2 + int(data[at + 2]) << 8 + int(data[at + 3])
		}
	}
	return
}

// The Exif orientation of a JPEG file: 1 (upright, or not said) to 8.
@(private)
exif_orientation :: proc(data: []byte) -> int {
	ORIENTATION :: 0x0112
	SHORT :: 3
	// The marker segments up to the image's own.
	for at := 2; at + 4 <= len(data) && data[at] == 0xff; {
		marker := data[at + 1]
		if marker == 0xff { // a fill byte
			at += 1
			continue
		}
		size := int(data[at + 2]) << 8 | int(data[at + 3])
		if marker == 0xda || size < 2 || size > len(data) - at - 2 do break
		segment := data[at + 4:][:size - 2]
		at += 2 + size
		if marker != 0xe1 || len(segment) < 14 || string(segment[:6]) != "Exif\x00\x00" do continue
		// A TIFF file: its byte order, then where its first directory is.
		tiff := segment[6:]
		big := string(tiff[:4]) == "MM\x00\x2a"
		if !big && string(tiff[:4]) != "II\x2a\x00" do continue
		u16_at :: proc(b: []byte, at: int, big: bool) -> int {
			return int(b[at]) << 8 | int(b[at + 1]) if big else int(b[at + 1]) << 8 | int(b[at])
		}
		hi, lo := u16_at(tiff, 4, big), u16_at(tiff, 6, big)
		if !big do hi, lo = lo, hi
		dir := hi << 16 | lo
		if dir < 0 || dir > len(tiff) - 2 do continue // (negative: past 2 GB on wasm32)
		for k in 0 ..< u16_at(tiff, dir, big) {
			e := dir + 2 + 12 * k
			if e + 12 > len(tiff) do break
			if u16_at(tiff, e, big) != ORIENTATION do continue
			o := u16_at(tiff, e + 8, big)
			return o if u16_at(tiff, e + 2, big) == SHORT && o >= 1 && o <= 8 else 1
		}
	}
	return 1
}

// Writes `s`'s pixels to `out` turned and mirrored by Exif orientation `o`
// (past 4 its sides swap).
@(private)
turn :: proc(s: ^raster.Image_Samples, out: []u8, o: int) {
	w, h, size := s.w, s.h, s.channels * s.depth / 8
	// The source pixel of the first one, and the step to the next in a row
	// and in a column.
	first, right, down: int
	switch o {
	case 2: first, right, down = w - 1, -1, w
	case 3: first, right, down = w * h - 1, -1, -w
	case 4: first, right, down = w * (h - 1), 1, -w
	case 5: first, right, down = 0, w, 1
	case 6: first, right, down = w * (h - 1), -w, 1
	case 7: first, right, down = w * h - 1, -w, -1
	case 8: first, right, down = w - 1, w, -1
	}
	if o > 4 do s.w, s.h = h, w
	for y in 0 ..< s.h {
		from := first + y * down
		row := out[y * s.w * size:][:s.w * size]
		for x in 0 ..< s.w {
			px := s.pixels[(from + x * right) * size:][:size]
			for v, k in px do row[x * size + k] = v
		}
	}
}

// CMYK samples in place to RGB ones, three to a pixel (what is past them is
// left over). They are inverted (`top`: no ink), as Adobe's programs write
// them and browsers take every CMYK JPEG; its ICC profile is not applied.
@(private)
cmyk_to_rgb :: proc(px: []$T, top: u32) {
	for p in 0 ..< len(px) / 4 {
		c := [4]T{px[4 * p], px[4 * p + 1], px[4 * p + 2], px[4 * p + 3]}
		for k in 0 ..< 3 do px[3 * p + k] = T((u64(c[k]) * u64(c[3]) + u64(top / 2)) / u64(top))
	}
}

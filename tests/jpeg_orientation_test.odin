package skald_tests

import "core:testing"
import jpeg "../skald/formats/jpeg"

// A JPEG shows the way up its Exif orientation says, as in browsers: the
// corners of a 32 × 16 image (red, green / blue, white) as ImageMagick's
// -auto-orient leaves them, in both byte orders.
@(test)
jpeg_exif_orientation :: proc(t: ^testing.T) {
	file := #load("data/formats/quarters.jpg", []u8)
	UPRIGHT :: "RGBW"
	want := [10]string{UPRIGHT, UPRIGHT, "GRWB", "WBGR", "BWRG", "RBGW", "BRWG", "WGBR", "GWRB", UPRIGHT}
	for corners, o in want do for big in ([2]bool{false, true}) {
		exif := oriented(file, u8(o), big)
		s, err := jpeg.decode(exif, context.temp_allocator)
		if !testing.expectf(t, err == "", "orientation %d: %s", o, err) do continue
		size := [2]int{16, 32} if o >= 5 && o <= 8 else {32, 16}
		if !testing.expect_value(t, [2]int{s.w, s.h}, size) do continue
		got: [4]u8
		for &c, k in got {
			p := s.pixels[3 * ((2 if k < 2 else s.h - 3) * s.w + (2 if k % 2 == 0 else s.w - 3)):][:3]
			c = 'W' if min(p[0], p[1], p[2]) > 128 else 'R' if p[0] > 128 else 'G' if p[1] > 128 else 'B'
		}
		testing.expectf(t, string(got[:]) == corners, "orientation %d (big endian: %v): %s, not %s", o, big, string(got[:]), corners)
	}
	// Exif data cut or damaged anywhere is passed over, never read past.
	whole := oriented(file, 6, false)
	for cut in 2 ..< 40 {
		_, _ = jpeg.decode(whole[:cut], context.temp_allocator)
		damaged := make([]u8, len(whole), context.temp_allocator)
		copy(damaged, whole)
		for v in ([3]u8{0, 0x7f, 0xff}) {
			damaged[cut] = v
			_, _ = jpeg.decode(damaged, context.temp_allocator)
		}
	}
}

// `file` with an Exif segment that says orientation `o`.
@(private = "file")
oriented :: proc(file: []u8, o: u8, big: bool) -> []u8 {
	little_exif := [?]u8{0xff, 0xe1, 0, 34, 'E', 'x', 'i', 'f', 0, 0, 'I', 'I', 0x2a, 0, 8, 0, 0, 0, 1, 0, 0x12, 0x01, 3, 0, 1, 0, 0, 0, o, 0, 0, 0, 0, 0, 0, 0}
	big_exif := [?]u8{0xff, 0xe1, 0, 34, 'E', 'x', 'i', 'f', 0, 0, 'M', 'M', 0, 0x2a, 0, 0, 0, 8, 0, 1, 0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, o, 0, 0, 0, 0, 0, 0}
	out := make([dynamic]u8, context.temp_allocator)
	append(&out, ..file[:2])
	append(&out, ..(big_exif[:] if big else little_exif[:]))
	append(&out, ..file[2:])
	return out[:]
}

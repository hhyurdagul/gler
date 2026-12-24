// JPEG images, opted into: importing this package registers the format, so
// `image(src)`, `add_image` and a font's 'sbix' bitmaps read JPEG files too
// (core:image/jpeg's decoder: baseline and progressive, 8 bits). An app that
// does not import it carries no JPEG decoder, and its JPEG files are not
// loaded ("format not enabled: import skald/formats/jpeg").
//
//	import _ "skald/formats/jpeg"
package skald_jpeg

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
// file), made with `allocator`.
decode :: proc(data: []byte, allocator: runtime.Allocator) -> (raster.Image_Samples, string) {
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
	return s, ""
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

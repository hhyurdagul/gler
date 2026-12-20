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
import raster "../../raster"

@(init, private)
register :: proc "contextless" () {
	raster.register_image_format({"jpeg", raster.jpeg_sniff, decode, nil})
}

// JPEG bytes to their samples (gray or RGB, 8 bits), made with `allocator`.
decode :: proc(data: []byte, allocator: runtime.Allocator) -> (raster.Image_Samples, string) {
	im, err := jpeg.load_from_bytes(data, {}, allocator)
	if err != nil do return {}, fmt.tprintf("damaged JPEG image (%v)", err)
	s := raster.Image_Samples{im.width, im.height, im.channels, im.depth, im.pixels[:]}
	im.pixels = {} // they stay; the rest (a CMYK image's metadata) goes
	context.allocator = allocator
	jpeg.destroy(im)
	return s, ""
}

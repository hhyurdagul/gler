package skald_raster

import "base:intrinsics"
import "core:fmt"
import "core:image"
import _ "core:image/jpeg"
import "core:math"
import "core:mem"

// Images as both renderers draw them: premultiplied RGBA8 pixels, decoded
// from PNG or JPEG bytes or scaled down from another image, each set of
// pixels made with a version of its own.

// Pixels are premultiplied RGBA8, row-major, top-left origin.
Image :: struct {
	w, h:    int,
	pixels:  [][4]u8,
	version: u32, // new whenever the pixels are (a renderer's cache of them is stale then): decode_image and downscale_image give each set of pixels its own
}

// A version no image had before (in this process): the GPU keeps images by
// their pixels' address and version, and freed pixels' address comes back
// for new ones (an evicted color glyph's for another glyph), so every set of
// pixels made gets a version of its own, whatever image (registered, from a
// file, a color glyph) it belongs to. Wraps after 2^32 images.
next_image_version :: proc "contextless" () -> u32 {
	@(static) versions: u32
	return intrinsics.atomic_add(&versions, 1) + 1
}

// PNG or JPEG bytes to premultiplied RGBA8, box-filtered down by a whole
// factor until its longest side is at most `max_side`. Returns an error
// message (temp-allocated), "" when decoded.
decode_image :: proc(data: []byte, max_side: int, allocator := context.allocator) -> (Image, string) {
	im, err := image.load_from_bytes(data, {.alpha_add_if_missing}, context.temp_allocator)
	if err != nil do return {}, fmt.tprintf("not a PNG or JPEG image (%v)", err)
	defer image.destroy(im, context.temp_allocator)
	w, h, ch := im.width, im.height, im.channels
	if w <= 0 || h <= 0 || ch < 1 || ch > 4 || (im.depth != 8 && im.depth != 16) {
		return {}, fmt.tprintf("unsupported image (%dx%d, %d channels, %d bits)", w, h, ch, im.depth)
	}
	bytes := im.pixels[:]
	if len(bytes) < w * h * ch * (im.depth / 8) {
		return {}, fmt.tprintf("damaged image (%d bytes of pixels for %dx%d, %d channels, %d bits)", len(bytes), w, h, ch, im.depth)
	}
	wide := mem.slice_data_cast([]u16, bytes) // 16-bit samples are native-endian
	// Source pixel `p`, premultiplied. Read straight into the result (no
	// full-size copy first: a large photo's peak memory is its decoded
	// samples and the result).
	Source :: struct {
		bytes: []u8,
		wide:  []u16,
		depth: int,
		ch:    int,
	}
	pixel :: proc(src: ^Source, p: int) -> [4]u8 {
		channel :: proc(src: ^Source, k: int) -> u32 {
			return u32(src.bytes[k]) if src.depth == 8 else u32(src.wide[k] >> 8)
		}
		base := p * src.ch
		r, g, b, a: u32
		switch src.ch {
		case 1, 2:
			r = channel(src, base)
			g, b = r, r
		case:
			r = channel(src, base)
			g = channel(src, base + 1)
			b = channel(src, base + 2)
		}
		a = 255
		if src.ch == 2 || src.ch == 4 do a = channel(src, base + src.ch - 1)
		return {u8((r * a + 127) / 255), u8((g * a + 127) / 255), u8((b * a + 127) / 255), u8(a)}
	}
	src := Source{bytes, wide, im.depth, ch}
	// Box-filter down by a whole factor until the longest side fits. The last
	// row and column of cells take what is left when the factor does not
	// divide a side (fewer pixels each), so every pixel counts.
	f := max((max(w, h) + max_side - 1) / max_side, 1)
	ow, oh := (w + f - 1) / f, (h + f - 1) / f
	out := make([][4]u8, ow * oh, allocator)
	if f == 1 {
		for p in 0 ..< w * h do out[p] = pixel(&src, p)
	} else {
		for y in 0 ..< oh {
			for x in 0 ..< ow {
				sum: [4]u32
				n: u32 // the pixels summed: fewer than f * f where the image's edge cuts the block
				for sy in y * f ..< min((y + 1) * f, h) {
					for sx in x * f ..< min((x + 1) * f, w) {
						q := pixel(&src, sy * w + sx)
						sum += {u32(q[0]), u32(q[1]), u32(q[2]), u32(q[3])}
						n += 1
					}
				}
				out[y * ow + x] = {u8(sum[0] / n), u8(sum[1] / n), u8(sum[2] / n), u8(sum[3] / n)}
			}
		}
	}
	return Image{w = ow, h = oh, pixels = out, version = next_image_version()}, ""
}

// `src` averaged down to w×h (each pixel the mean of the source area it
// covers).
downscale_image :: proc(src: ^Image, w, h: int, allocator := context.allocator) -> Image {
	out := Image{w = w, h = h, pixels = make([][4]u8, w * h, allocator), version = next_image_version()}
	sx, sy := f32(src.w) / f32(w), f32(src.h) / f32(h)
	for y in 0 ..< h do for x in 0 ..< w {
		u0, u1 := f32(x) * sx, f32(x + 1) * sx
		v0, v1 := f32(y) * sy, f32(y + 1) * sy
		sum: [4]f32
		area: f32
		for py in int(v0) ..< min(int(math.ceil(v1)), src.h) {
			wy := min(v1, f32(py + 1)) - max(v0, f32(py))
			for px in int(u0) ..< min(int(math.ceil(u1)), src.w) {
				wgt := (min(u1, f32(px + 1)) - max(u0, f32(px))) * wy
				p := src.pixels[py * src.w + px]
				sum += [4]f32{f32(p[0]), f32(p[1]), f32(p[2]), f32(p[3])} * wgt
				area += wgt
			}
		}
		if area > 0 do sum /= area
		out.pixels[y * w + x] = {u8(sum[0] + 0.5), u8(sum[1] + 0.5), u8(sum[2] + 0.5), u8(sum[3] + 0.5)}
	}
	return out
}

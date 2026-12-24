package skald_raster

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:image/png"
import "core:math"
import "core:mem"

// Images as both renderers draw them: premultiplied RGBA8 pixels, decoded
// from PNG bytes (or a format an imported package registers: Image_Format;
// a vector one drawn at each size it shows at: vector_raster) or scaled
// down from another image, each set of pixels made with a version of its
// own.

// Pixels are premultiplied RGBA8, row-major, top-left origin.
Image :: struct {
	w, h:          int,
	pixels:        [][4]u8,
	version:       u32, // new whenever the pixels are, or change (a renderer's copy of them is stale then): decode_image and downscale_image give each set of pixels its own, image_changed a changed one
	serial:        u32, // the pixels' own, kept while they change in place (image_changed): the version they were made with
	// Its mip chain past level 0 (mip_level), made with `mip_allocator`
	// the first time it is drawn smaller (image_mips): nil until then, and
	// for an image without that allocator (it is then sampled from its
	// pixels alone at any size).
	mips:          [][4]u8,
	mip_allocator: runtime.Allocator,
	changes:       ^Image_Changes, // what changed in place (image_changed), made with `mip_allocator`; nil until something did
	drawn:         rawptr, // not nil: drawn by the renderer (skald's Gpu_Canvas, gpu_canvas.odin); `pixels` is nil then, or a copy read back
	vector:        ^Vector_Image, // a vector format's image: its file, to draw it again at the size it shows at (vector_raster); nil for pixels
}

// What changed in an image's pixels lately, as up to IMAGE_CHANGES
// entries, oldest first: entry k holds the rect (x0, y0, x1, y1) that the
// changes from version `from` (the version before them) to version `to`
// touched. A copy of the pixels made at version v (a GPU texture) is
// brought up to date by the entries whose `to` is past v; one older than
// the first entry's `from` takes the pixels whole.
Image_Changes :: struct {
	count:   int,
	entries: [IMAGE_CHANGES]struct {
		from, to: u32,
		rect:     [4]int,
	},
}

IMAGE_CHANGES :: 8

// A version no image had before (in this process): the GPU keeps images by
// their pixels' address and version, and freed pixels' address comes back
// for new ones (an evicted color glyph's for another glyph), so every set of
// pixels made gets a version of its own, whatever image (registered, from a
// file, a color glyph) it belongs to. Wraps after 2^32 images.
next_image_version :: proc "contextless" () -> u32 {
	@(static) versions: u32
	return intrinsics.atomic_add(&versions, 1) + 1
}

// Image file formats. PNG is built in; any other is read once a package
// registers it (Image_Format): the app imports `skald/formats/<name>`
// (`import _ "skald/formats/jpeg"`), whose `@(init)` registers it, so an app
// that reads no JPEG, WebP or SVG carries no decoder for them. Bytes of a format
// Skald knows but nothing registered are reported as such ("format not
// enabled: import skald/formats/webp"), as any other decoding error.

// A decoded image as a format's decoder gives it: w × h pixels of
// `channels` samples each (1 gray, 2 gray and alpha, 3 RGB, 4 RGBA; alpha
// straight) of `depth` bits (8, or 16 native-endian), row-major from the top
// left, in `pixels`.
Image_Samples :: struct {
	w, h, channels, depth: int,
	pixels:                []u8,
}

// An image file format: `name` ("jpeg"; its package is
// skald/formats/<name>), whether bytes are of it (`sniff`, from their
// signature), and its decoder: samples made with `allocator`, or an error
// message (temp-allocated) for bytes it cannot read.
//
// A vector format (SVG) also has `render`: the image drawn at w × h px as
// premultiplied RGBA8 made with `allocator`, with `color` as the color it
// may paint with (SVG's currentColor), and whether it did; its `decode`
// gives only the natural size (`w`, `h`, no pixels). Such an image is drawn
// at that size when loaded and again at each size it shows at
// (vector_raster), so it stays sharp at any.
Image_Format :: struct {
	name:   string,
	sniff:  proc(data: []byte) -> bool,
	decode: proc(data: []byte, allocator: runtime.Allocator) -> (Image_Samples, string),
	render: Vector_Render,
}

Vector_Render :: #type proc(data: []byte, w, h: int, color: [4]u8, allocator: runtime.Allocator) -> (pixels: [][4]u8, uses_color: bool, err: string)

// PNG, the format every app reads.
PNG_FORMAT :: Image_Format{"png", png_sniff, png_decode, nil}

@(private)
png_sniff :: proc(data: []byte) -> bool {
	return len(data) >= 8 && string(data[:8]) == "\x89PNG\r\n\x1a\n"
}

@(private)
png_decode :: proc(data: []byte, allocator: runtime.Allocator) -> (Image_Samples, string) {
	im, err := png.load_from_bytes(data, {.alpha_add_if_missing}, allocator)
	if err != nil do return {}, fmt.tprintf("damaged PNG image (%v)", err)
	s := Image_Samples{im.width, im.height, im.channels, im.depth, im.pixels[:]}
	im.pixels = {} // they stay; the rest goes
	context.allocator = allocator
	png.destroy(im)
	return s, ""
}

// The formats Skald knows besides PNG, each read once its package is
// imported, and how to tell their bytes: the names that "format not
// enabled" points to.
@(private)
KNOWN_FORMATS := [?]struct {
	name:  string,
	sniff: proc(data: []byte) -> bool,
}{{"jpeg", jpeg_sniff}, {"webp", webp_sniff}, {"svg", svg_sniff}}

// A JPEG's start of image marker and a marker after it.
jpeg_sniff :: proc(data: []byte) -> bool {
	return len(data) >= 3 && data[0] == 0xff && data[1] == 0xd8 && data[2] == 0xff
}

// A RIFF container of WebP.
webp_sniff :: proc(data: []byte) -> bool {
	return len(data) >= 12 && string(data[:4]) == "RIFF" && string(data[8:12]) == "WEBP"
}

// XML text (after a byte order mark and white space) with an `<svg`
// element in its first 4 KB: an SVG file (its prolog, comments or a
// DOCTYPE may come first).
svg_sniff :: proc(data: []byte) -> bool {
	s := string(data)
	if len(s) >= 3 && s[:3] == "\xef\xbb\xbf" do s = s[3:]
	for len(s) > 0 && (s[0] == ' ' || s[0] == '\t' || s[0] == '\n' || s[0] == '\r') do s = s[1:]
	if len(s) == 0 || s[0] != '<' do return false
	s = s[:min(len(s), 4096)]
	for i in 0 ..< len(s) - 4 {
		if s[i:i + 4] != "<svg" do continue
		c := s[i + 4]
		if c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '>' || c == '/' do return true
	}
	return false
}

@(private)
image_formats: struct {
	count: int,
	items: [16]Image_Format,
}

// Registers image format `f` (a format's package does, from its
// `@(init)`): decode_image reads its bytes from then on. A format of the
// same name is replaced.
register_image_format :: proc "contextless" (f: Image_Format) {
	r := &image_formats
	for &g in r.items[:r.count] do if g.name == f.name {
		g = f
		return
	}
	assert_contextless(r.count < len(r.items), "too many image formats")
	r.items[r.count] = f
	r.count += 1
}

// The formats registered so far, PNG not among them.
registered_image_formats :: proc() -> []Image_Format {
	return image_formats.items[:image_formats.count]
}

// Image bytes of a registered format (or PNG) to premultiplied RGBA8,
// box-filtered down by a whole factor until its longest side is at most
// `max_side`. Returns an error message (temp-allocated), "" when decoded.
decode_image :: proc(data: []byte, max_side: int, allocator := context.allocator) -> (Image, string) {
	return decode_image_with(data, registered_image_formats(), max_side, allocator)
}

// decode_image reading PNG and the formats in `formats` only (bytes of
// another one are "not enabled").
decode_image_with :: proc(data: []byte, formats: []Image_Format, max_side: int, allocator := context.allocator) -> (Image, string) {
	format: Image_Format
	if png_sniff(data) do format = PNG_FORMAT
	for f in formats do if format.decode == nil && f.sniff(data) do format = f
	decode := format.decode
	if decode == nil {
		for f in KNOWN_FORMATS do if f.sniff(data) do return {}, fmt.tprintf("format not enabled: import skald/formats/%s", f.name)
		return {}, "not an image of a format Skald reads (PNG; JPEG, WebP and SVG once skald/formats/jpeg, skald/formats/webp or skald/formats/svg is imported)"
	}
	if format.render != nil do return decode_vector(data, format, max_side, allocator)
	im, err := decode(data, context.temp_allocator)
	if err != "" do return {}, err
	defer delete(im.pixels, context.temp_allocator)
	w, h, ch := im.w, im.h, im.channels
	if w <= 0 || h <= 0 || ch < 1 || ch > 4 || (im.depth != 8 && im.depth != 16) {
		return {}, fmt.tprintf("unsupported image (%dx%d, %d channels, %d bits)", w, h, ch, im.depth)
	}
	bytes := im.pixels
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
	v := next_image_version()
	return Image{w = ow, h = oh, pixels = out, version = v, serial = v}, ""
}

// A vector image (Image_Format.render): drawn at its natural size, or
// scaled down (keeping its aspect ratio) to `max_side`, with the color it
// paints with black (CSS's initial `color`), and kept with its file.
@(private)
decode_vector :: proc(data: []byte, format: Image_Format, max_side: int, allocator: runtime.Allocator) -> (Image, string) {
	s, err := format.decode(data, context.temp_allocator)
	if err != "" do return {}, err
	if s.w <= 0 || s.h <= 0 do return {}, fmt.tprintf("unsupported image (%dx%d)", s.w, s.h)
	w, h := vector_fit(s.w, s.h, max_side)
	pixels, uses_color, rerr := format.render(data, w, h, BLACK, allocator)
	if rerr != "" do return {}, rerr
	vec := new(Vector_Image, allocator)
	vec^ = {data = make([]u8, len(data), allocator), render = format.render, uses_color = uses_color, allocator = allocator}
	vec.rasters.allocator = allocator
	copy(vec.data, data)
	v := next_image_version()
	return Image{w = w, h = h, pixels = pixels, version = v, serial = v, vector = vec}, ""
}

@(private)
BLACK :: [4]u8{0, 0, 0, 255}

// w × h scaled down to fit `max_side` a side, its aspect ratio kept.
@(private)
vector_fit :: proc(w, h, max_side: int) -> (int, int) {
	if w <= max_side && h <= max_side do return w, h
	k := f64(max_side) / f64(max(w, h))
	return clamp(int(math.round(f64(w) * k)), 1, max_side), clamp(int(math.round(f64(h) * k)), 1, max_side)
}

// A vector image's file and what it was drawn at besides its natural size:
// each size (and color, for an image that paints with the color it is
// given) paints draw it at.
Vector_Image :: struct {
	data:       []u8, // the file
	render:     Vector_Render,
	uses_color: bool, // it paints with the color it is given: drawn per color too
	allocator:  runtime.Allocator, // what the file and the rasters are made with
	rasters:    [dynamic]^Vector_Raster, // (pointers: draw lists point to their images)
}

Vector_Raster :: struct {
	image: Image,
	color: [4]u8,
	used:  u64, // the paint that last drew it
}

// The rasters a vector image keeps that no recent paint drew.
VECTOR_RASTERS :: 4

// The image `img` as drawn over `size` device px in paint number `paint`
// (counting up), with `color` its currentColor: itself for an image of
// pixels, else a raster of its vector image at that size (made the first
// time, kept while paints draw it), so a vector image stays sharp at any
// size. The longer side is taken in buckets: exact up to 64 px, past that
// rounded up to 16 steps per doubling, the other in proportion (at most 1/16 larger, sampled down to the
// size; a size that animates draws again every 1/16), at most `max_side`
// (an image drawn larger is scaled up from that). Every raster this paint
// or the one before drew stays (a draw list holds it until the next one is
// made), however many; the one drawn longest ago of the others goes for a
// new one, and those past VECTOR_RASTERS with it.
vector_raster :: proc(img: ^Image, size: [2]f32, color: [4]u8, paint: u64, max_side: int) -> ^Image {
	vec := img.vector
	if vec == nil || !(size.x > 0) || !(size.y > 0) do return img
	bucket :: proc(x: f32) -> int {
		n := max(px_ceil(x - 0.01), 1)
		if n <= 64 do return n
		step := 1
		for m := n; m >= 32; m >>= 1 do step <<= 1
		return (n + step - 1) / step * step
	}
	// The longer side's; the other keeps the shape, which preserveAspectRatio
	// would fit a smaller drawing into.
	long := max(size.x, size.y)
	scale := f64(bucket(long)) / f64(long)
	w, h := max(int(math.round(f64(size.x) * scale)), 1), max(int(math.round(f64(size.y) * scale)), 1)
	if w > max_side || h > max_side do w, h = vector_fit(w, h, max_side)
	key := color if vec.uses_color else BLACK
	if w == img.w && h == img.h && key == BLACK do return img
	r: ^Vector_Raster // the one drawn longest ago that may go
	for x in vec.rasters {
		if x.image.w == w && x.image.h == h && x.color == key {
			x.used = paint
			return &x.image
		}
		if x.used + 1 < paint && (r == nil || x.used < r.used) do r = x
	}
	pixels, _, err := vec.render(vec.data, w, h, key, vec.allocator)
	if err != "" do return img
	if r == nil {
		r = new(Vector_Raster, vec.allocator)
		append(&vec.rasters, r)
	}
	delete_image(&r.image, vec.allocator)
	for k := len(vec.rasters) - 1; k >= 0 && len(vec.rasters) > VECTOR_RASTERS; k -= 1 {
		x := vec.rasters[k]
		if x == r || x.used + 1 >= paint do continue
		delete_image(&x.image, vec.allocator)
		free(x, vec.allocator)
		unordered_remove(&vec.rasters, k)
	}
	v := next_image_version()
	r.image = Image{w = w, h = h, pixels = pixels, version = v, serial = v, mip_allocator = vec.allocator}
	r.color, r.used = key, paint
	return &r.image
}

// `src` averaged down to w×h (each pixel the mean of the source area it
// covers).
downscale_image :: proc(src: ^Image, w, h: int, allocator := context.allocator) -> Image {
	v := next_image_version()
	out := Image{w = w, h = h, pixels = make([][4]u8, w * h, allocator), version = v, serial = v}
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

// Frees what `img` holds: its pixels (made with `allocator`), its mip
// chain, its record of changes and a vector image's file and rasters.
delete_image :: proc(img: ^Image, allocator := context.allocator) {
	delete(img.pixels, allocator)
	if img.mips != nil do delete(img.mips, img.mip_allocator)
	if img.changes != nil do free(img.changes, img.mip_allocator)
	if vec := img.vector; vec != nil {
		for r in vec.rasters {
			delete_image(&r.image, vec.allocator)
			free(r, vec.allocator)
		}
		delete(vec.rasters)
		delete(vec.data, vec.allocator)
		free(vec, vec.allocator)
	}
	img.pixels, img.mips, img.changes, img.vector = nil, nil, nil, nil
}

// Mip chains. Level 0 is the image; level l + 1 is level l halved, rounding
// up, each pixel the mean of the (up to) 2×2 pixels of level l it covers,
// premultiplied; the last level is 1×1. Level l + 1's px x spans level l's
// 2x ..< 2x + 2, so a point at level 0 px u is at u / 2^l on level l.
// Levels from 1 lie one under the other in `Image.mips`, a column as wide as
// level 1, level 1 at its top; on the GPU that column goes beside the image
// (at x = w) in its texture or atlas slot.

// The number of levels of a w×h image's chain, level 0 included.
mip_levels :: proc(w, h: int) -> int {
	n := 1
	lw, lh := w, h
	for lw > 1 || lh > 1 {
		lw, lh = (lw + 1) / 2, (lh + 1) / 2
		n += 1
	}
	return n
}

// Level l's size, and (l >= 1) the row of the mip column its first row is.
mip_level :: proc(w, h, l: int) -> (lw, lh, row: int) {
	lw, lh = w, h
	for j in 1 ..= l {
		if j > 1 do row += lh
		lw, lh = (lw + 1) / 2, (lh + 1) / 2
	}
	return
}

// The size of a w×h image's mip column: as wide as level 1, as tall as the
// levels from 1 together; 0×0 for a single pixel.
mip_column :: proc(w, h: int) -> (cw, ch: int) {
	n := mip_levels(w, h)
	if n == 1 do return 0, 0
	_, lh, row := mip_level(w, h, n - 1)
	return (w + 1) / 2, row + lh
}

// One level of an image's chain: its pixels, `stride` to a row, and size.
@(private)
Mip :: struct {
	pixels:       [][4]u8,
	stride, w, h: int,
}

@(private)
mip_of :: proc(img: ^Image, l: int) -> Mip {
	if l == 0 do return {img.pixels, img.w, img.w, img.h}
	lw, lh, row := mip_level(img.w, img.h, l)
	cw := (img.w + 1) / 2
	return {img.mips[row * cw:], cw, lw, lh}
}

// Makes `img`'s mip chain when it has none and can (it has a
// `mip_allocator` and more than one pixel). Returns whether it has one.
image_mips :: proc(img: ^Image) -> bool {
	if img.mips != nil do return true
	if img.mip_allocator.procedure == nil || img.w <= 0 || img.h <= 0 || (img.w == 1 && img.h == 1) || len(img.pixels) < img.w * img.h do return false
	cw, ch := mip_column(img.w, img.h)
	mips, err := make([][4]u8, cw * ch, img.mip_allocator)
	if err != nil do return false
	img.mips = mips
	mips_update(img, {0, 0, img.w, img.h})
	return true
}

// Makes the mip chain's pixels over `r` (x0, y0, x1, y1 of level 0) again.
@(private)
mips_update :: proc(img: ^Image, r: [4]int) {
	r := r
	for l in 1 ..< mip_levels(img.w, img.h) {
		src, dst := mip_of(img, l - 1), mip_of(img, l)
		r = {r[0] / 2, r[1] / 2, (r[2] + 1) / 2, (r[3] + 1) / 2}
		for y in r[1] ..< r[3] do for x in r[0] ..< r[2] {
			sum: [4]u32
			n: u32
			for sy in 2 * y ..< min(2 * y + 2, src.h) do for sx in 2 * x ..< min(2 * x + 2, src.w) {
				p := src.pixels[sy * src.stride + sx]
				sum += {u32(p[0]), u32(p[1]), u32(p[2]), u32(p[3])}
				n += 1
			}
			sum += n / 2
			dst.pixels[y * dst.stride + x] = {u8(sum[0] / n), u8(sum[1] / n), u8(sum[2] / n), u8(sum[3] / n)}
		}
	}
}

// The mip level is taken this much below log2 of the image px a canvas px
// spans: a bias toward the sharper level (bilinear sampling holds up to a
// 2×2 footprint). An image drawn at 1/√2 of its size or more is sampled from
// its pixels alone, as before mip chains, and makes none.
MIP_BIAS :: 0.5

// The mip level (fractional: filtered between the two around it) `img` is
// sampled at where its part `sub` (image px) is drawn over `dest` (local
// units) that `xf` maps to canvas px: log2 of the most image px one canvas
// px spans along either of its axes (as a GPU picks its level), less
// MIP_BIAS, at most the last level; 0 for an image drawn at 1/√2 of its
// size or larger, or one that can have no mip chain (image_mips makes it
// here). Both renderers sample at the level this gives.
image_lod :: proc(img: ^Image, dest, sub: Rect, xf: Affine) -> f32 {
	inv, ok := affine_invert(xf)
	if !ok || !(dest.w > 0) || !(dest.h > 0) do return 0
	sx, sy := sub.w / dest.w, sub.h / dest.h
	dx := [2]f32{inv.a * sx, inv.b * sy} // image px per canvas px along x
	dy := [2]f32{inv.c * sx, inv.d * sy} // ...and along y
	lod := 0.5 * math.log2(max(dx.x * dx.x + dx.y * dx.y, dy.x * dy.x + dy.y * dy.y)) - MIP_BIAS
	if !(lod > 0) || !image_mips(img) do return 0
	return min(lod, f32(mip_levels(img.w, img.h) - 1))
}

// Records that the pixels in `r` (x0, y0, x1, y1, cut to the image) were
// changed in place: the image gets a new version, its mip chain is made
// again there, and the change is kept (Image_Changes, with
// `mip_allocator`; without one, copies of the pixels take them whole).
image_changed :: proc(img: ^Image, rect: [4]int) {
	r := [4]int{clamp(rect[0], 0, img.w), clamp(rect[1], 0, img.h), clamp(rect[2], 0, img.w), clamp(rect[3], 0, img.h)}
	if r[2] <= r[0] || r[3] <= r[1] do return
	from := img.version
	img.version = next_image_version()
	if img.mips != nil do mips_update(img, r)
	if img.changes == nil {
		if img.mip_allocator.procedure == nil do return
		img.changes = new(Image_Changes, img.mip_allocator)
		if img.changes == nil do return
	}
	ch := img.changes
	if ch.count == IMAGE_CHANGES {
		// The two oldest become one.
		a, b := ch.entries[0], ch.entries[1]
		ch.entries[1] = {a.from, b.to, {min(a.rect[0], b.rect[0]), min(a.rect[1], b.rect[1]), max(a.rect[2], b.rect[2]), max(a.rect[3], b.rect[3])}}
		copy(ch.entries[:], ch.entries[1:])
		ch.count -= 1
	}
	ch.entries[ch.count] = {from, img.version, r}
	ch.count += 1
}

// What changed in `img` since version `v` (a copy of its pixels made then)
// as a rect (x0, y0, x1, y1; empty when nothing did), and true; false when
// the copy must take the pixels whole: its version is older than what the
// record of changes holds.
image_changed_since :: proc(img: ^Image, v: u32) -> (r: [4]int, ok: bool) {
	if v == img.version do return {}, true
	ch := img.changes
	if ch == nil || ch.count == 0 || v < ch.entries[0].from do return {}, false
	r = {img.w, img.h, 0, 0}
	for e in ch.entries[:ch.count] do if e.to > v {
		r = {min(r[0], e.rect[0]), min(r[1], e.rect[1]), max(r[2], e.rect[2]), max(r[3], e.rect[3])}
	}
	if r[2] <= r[0] do r = {}
	return r, true
}

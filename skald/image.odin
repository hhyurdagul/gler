package skald

import "base:intrinsics"
import "core:fmt"
import img "core:image"
import _ "core:image/jpeg"
import "core:mem"
import _ "core:image/png"
import raster "raster"

// Images: `image(src)` shows a PNG or JPEG. `src` is a name given to
// `add_image` (bytes the app has, e.g. `#load`ed), else a file path, loaded
// once. Pixels are kept premultiplied, the way both renderers draw them; one
// image pixel is one logical px. An image that cannot be loaded stays empty
// and shows as `broken` in the tree.

// Longest side kept: larger images are scaled down when loaded, so any image
// fits a texture of its own on the GPU (and a few photos cannot take all its
// memory).
MAX_IMAGE_SIDE :: ATLAS_SIZE

// Registers an image under `name` from encoded PNG or JPEG bytes, for
// `image(name)`; replaces an earlier one of that name (its nodes show the
// new one). Returns an error message, "" when loaded.
add_image :: proc(ui: ^UI, name: string, data: []byte) -> string {
	decoded, err := decode_image(data, ui.allocator)
	if err != "" do return err
	slot := image_slot(ui, name)
	delete(slot.pixels, ui.allocator)
	slot^ = decoded // a version of its own (decode_image)
	ui.dirty += {.Layout, .Paint}
	return ""
}

// Natural size of node's image in px ({0, 0} when broken).
image_size :: proc(ui: ^UI, node: Node, loc := #caller_location) -> [2]int {
	p := ui.nodes[index_of(ui, node, loc)].image
	return {p.w, p.h} if p != nil else {}
}

// The image named `src`, loaded from that file the first time.
@(private)
lookup_image :: proc(ui: ^UI, src: string) -> ^raster.Image {
	if p, ok := ui.images[src]; ok do return p
	slot := image_slot(ui, src)
	data, err := sys_read_file(src, context.temp_allocator)
	if err == "" do slot^, err = decode_image(data, ui.allocator)
	if err != "" && !ui.config.quiet do fmt.eprintfln("skald: image %q: %s", src, err)
	return slot
}

@(private)
image_slot :: proc(ui: ^UI, name: string) -> ^raster.Image {
	if p, ok := ui.images[name]; ok do return p
	if ui.images == nil do ui.images = make(map[string]^raster.Image, ui.allocator)
	p := new(raster.Image, ui.allocator)
	ui.images[clone(name, ui.allocator)] = p
	return p
}

@(private)
images_destroy :: proc(ui: ^UI) {
	for name, p in ui.images {
		delete(name, ui.allocator)
		delete(p.pixels, ui.allocator)
		free(p, ui.allocator)
	}
	delete(ui.images)
}

// PNG or JPEG bytes to premultiplied RGBA8, scaled down to MAX_IMAGE_SIDE.
@(private)
decode_image :: proc(data: []byte, allocator := context.allocator) -> (raster.Image, string) {
	im, err := img.load_from_bytes(data, {.alpha_add_if_missing}, context.temp_allocator)
	if err != nil do return {}, fmt.tprintf("not a PNG or JPEG image (%v)", err)
	defer img.destroy(im, context.temp_allocator)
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
	f := max((max(w, h) + MAX_IMAGE_SIDE - 1) / MAX_IMAGE_SIDE, 1)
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
	return raster.Image{w = ow, h = oh, pixels = out, version = next_image_version()}, ""
}

// A version no image had before (in this process): the GPU keeps images by
// their pixels' address and version, and freed pixels' address comes back
// for new ones, so every set of pixels made gets a version of its own,
// whatever image (registered, from a file, a color glyph) it belongs to.
// Wraps after 2^32 images.
@(private)
next_image_version :: proc "contextless" () -> u32 {
	@(static) versions: u32
	return intrinsics.atomic_add(&versions, 1) + 1
}

// Where an image of natural size `natural` goes in `box`: sized by
// object-fit, placed by object-position.
@(private)
fit_image :: proc(ui: ^UI, s: ^Style, box: Rect, natural: [2]f32) -> Rect {
	size := [2]f32{box.w, box.h}
	switch s.object_fit {
	case .Fill:
	case .Contain, .Cover, .Scale_Down:
		k := min(box.w / natural.x, box.h / natural.y)
		if s.object_fit == .Cover do k = max(box.w / natural.x, box.h / natural.y)
		if s.object_fit == .Scale_Down do k = min(k, 1)
		size = natural * k
	case .None:
		size = natural
	}
	free := [2]f32{box.w - size.x, box.h - size.y}
	at: [2]f32
	for o, a in ui.pools.positions.items[s.object_position] do at[a] = o.pct / 100 * free[a] + bg_px(ui, o.len, s.font_size, free[a])
	return {box.x + at.x, box.y + at.y, size.x, size.y}
}

// Content size of an image along `axis`: its natural width (or the width its
// definite height implies), then the height that keeps its aspect ratio at
// the width it got. An `aspect-ratio` without auto replaces the natural one.
@(private)
measure_image :: proc(ui: ^UI, i: u32, axis: int) -> f32 {
	p := ui.nodes[i].image
	if p == nil || p.w == 0 do return 0
	s := &ui.nodes[i].style
	edges := edge_sum(s)
	nat := [2]f32{f32(p.w), f32(p.h)}
	if ui.vertical_inner != 0 do nat = nat.yx // laid out in a vertical box's logical axes
	explicit := s.aspect_ratio > 0 && !s.aspect_auto
	if axis == 0 {
		if _, has_w := resolve(s.width, -1); !has_w {
			if h, ok := box_size(s, s.height, 1, -1); ok {
				if explicit do return max(ratio_size(s, 0, h) - edges.x, 0)
				return max(h - edges.y, 0) * nat.x / nat.y
			}
		}
		return nat.x
	}
	if explicit do return max(ratio_size(s, 1, ui.nodes[i].rect.w) - edges.y, 0)
	return max(ui.nodes[i].rect.w - edges.x, 0) * nat.y / nat.x
}

// The image in its content box, cut to the content box with its corners
// rounded (the border radii less the border and padding).
@(private)
paint_image :: proc(ui: ^UI, i: u32, s: ^Style, opacity, scale: f32, out: ^[dynamic]Draw_Cmd) {
	p := ui.nodes[i].image
	if p == nil || p.w == 0 do return
	r := ui.nodes[i].rect
	inset := s.border_width + s.padding // top, right, bottom, left
	box := Rect{r.x + inset[3], r.y + inset[0], r.w - inset[1] - inset[3], r.h - inset[0] - inset[2]}
	if box.w <= 0 || box.h <= 0 do return
	radii := raster.inset_radii(box_radii(ui, s, r.w, r.h), inset)
	dest := fit_image(ui, s, box, {f32(p.w), f32(p.h)})
	append(out, Draw_Image{image = p, dest = scaled(dest, scale), mask = scaled(box, scale), radii = radii * scale, opacity = opacity})
}

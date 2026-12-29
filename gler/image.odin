package gler

import "core:fmt"
import raster "raster"

// Images: `image(src)` shows a PNG, or an image of a format an imported
// gler/formats package registers (raster.Image_Format). `src` is a name given to
// `add_image` (bytes the app has, e.g. `#load`ed) or `add_rgba_image` (its
// pixels), else a file path, loaded once. Pixels are kept premultiplied, the
// way both renderers draw them; one image pixel is one logical px. An image
// that cannot be loaded stays empty and shows as `broken` in the tree. An
// image drawn smaller than its size is sampled from its mip chain (made the
// first time it is: raster.image_mips), so it does not alias. A vector
// image (SVG) is drawn again at the size it shows at (drawn_image).

// Longest side kept unless the app asks for more (`add_image`): larger images
// are scaled down when loaded, so any image fits a texture of its own on the GPU
// and a few photos cannot take all the memory.
MAX_IMAGE_SIDE :: ATLAS_SIZE

// Registers an image under `name` from encoded PNG bytes (or a registered
// format's), for
// `image(name)`; replaces an earlier one of that name (its nodes show the
// new one). One with a side longer than `max_side` px is scaled down by a whole
// factor until it fits; for a photo to zoom into, ask for as much as
// MAX_LARGE_IMAGE_SIDE: it then keeps its pixels in memory (4 bytes each, and a
// third more for smaller copies of it), and the GPU gets what shows of them
// (image_tiles.odin). Returns an error message, "" when loaded.
@(require_results)
add_image :: proc(ui: ^UI, name: string, data: []byte, max_side := MAX_IMAGE_SIDE) -> string {
	decoded, err := raster.decode_image(data, clamp(max_side, 1, MAX_LARGE_IMAGE_SIDE), ui.allocator)
	if err != "" do return err
	image_set(ui, image_slot(ui, name), decoded)
	ui.dirty += {.Layout, .Paint}
	return ""
}

// Registers an image under `name` from `w` × `h` RGBA8 pixels (straight
// alpha, row-major from the top left, 4 bytes each; nil: transparent), as
// `add_image` does: a canvas (canvas.odin), or pixels the app made or
// decoded itself. Returns an error message, "" when registered.
@(require_results)
add_rgba_image :: proc(ui: ^UI, name: string, w, h: int, pixels: []u8) -> string {
	if w <= 0 || h <= 0 || w > MAX_LARGE_IMAGE_SIDE || h > MAX_LARGE_IMAGE_SIDE do return fmt.tprintf("an RGBA image is 1 to %d px a side, not %dx%d", MAX_LARGE_IMAGE_SIDE, w, h)
	if pixels != nil && len(pixels) != w * h * 4 do return fmt.tprintf("%d bytes of pixels for a %dx%d RGBA image (%d expected)", len(pixels), w, h, w * h * 4)
	out := make([][4]u8, w * h, ui.allocator)
	if pixels != nil do premultiply_rgba(out, pixels)
	v := raster.next_image_version()
	image_set(ui, image_slot(ui, name), {w = w, h = h, pixels = out, version = v, serial = v})
	ui.dirty += {.Layout, .Paint}
	return ""
}

// Replaces the pixels of the `w` × `h` rect at x, y of the image `name`
// with `pixels` (RGBA8, straight alpha, as add_rgba_image takes them), in
// place: what shows it is drawn again, and the GPU uploads that rect alone.
// A vector image (SVG) is refused: it is drawn from its file at each size
// it shows at, which the pixels would not change (add_rgba_image replaces
// it with pixels). Returns an error message, "" when updated.
@(require_results)
update_rgba_image :: proc(ui: ^UI, name: string, x, y, w, h: int, pixels: []u8) -> string {
	p, ok := ui.images[name]
	if !ok || p.w == 0 do return fmt.tprintf("no image %q", name)
	if p.drawn != nil do return fmt.tprintf("the image %q is a GPU canvas: the app draws it (redraw_gpu_canvas)", name)
	if p.vector != nil do return fmt.tprintf("the image %q is a vector image (SVG), drawn from its file at each size: its pixels cannot be changed in place (add_rgba_image replaces it with pixels)", name)
	if x < 0 || y < 0 || w <= 0 || h <= 0 || x + w > p.w || y + h > p.h do return fmt.tprintf("the rect %dx%d at %d,%d is not within the %dx%d image %q", w, h, x, y, p.w, p.h, name)
	if len(pixels) != w * h * 4 do return fmt.tprintf("%d bytes of pixels for a %dx%d rect (%d expected)", len(pixels), w, h, w * h * 4)
	for row in 0 ..< h do premultiply_rgba(p.pixels[(y + row) * p.w + x:][:w], pixels[row * w * 4:][:w * 4])
	image_touched(ui, p, {x, y, x + w, y + h})
	return ""
}

// Straight-alpha RGBA8 bytes `src` into premultiplied pixels `dst`.
@(private)
premultiply_rgba :: proc(dst: [][4]u8, src: []u8) {
	for &d, k in dst {
		s := src[4 * k:][:4]
		a := u32(s[3])
		d = {u8((u32(s[0]) * a + 127) / 255), u8((u32(s[1]) * a + 127) / 255), u8((u32(s[2]) * a + 127) / 255), s[3]}
	}
}

// Puts the new image `img` (its pixels in ui.allocator) in `slot`, freeing
// what was there: the nodes showing the slot show it.
@(private)
image_set :: proc(ui: ^UI, slot: ^raster.Image, img: raster.Image) {
	assert(!ui.drawing, "an image was added or removed while a GPU canvas is drawn")
	if slot.drawn != nil do gpu_canvas_drop(ui, slot)
	leave_forget_image(ui, slot)
	raster.delete_image(slot, ui.allocator)
	slot^ = img
	slot.mip_allocator = ui.allocator
}

// Image `p`'s pixels in `r` (x0, y0, x1, y1) were changed in place.
@(private)
image_touched :: proc(ui: ^UI, p: ^raster.Image, r: [4]int) {
	raster.image_changed(p, r)
	ui.dirty += {.Paint}
}

// Natural size of node's image in px ({0, 0} when broken).
image_size :: proc(ui: ^UI, node: Node, loc := #caller_location) -> [2]int {
	p := ui.nodes[index_of(ui, node, loc)].image
	return image_natural(p) if p != nil else {}
}

// Frees the image `name`, a file's or one the app added (`add_image`,
// `add_rgba_image`): Gler keeps every image it was shown until then, as one shown
// again is there at once. What still shows it shows nothing. A file is loaded
// again when an `image` node of it is built or gets it as its source; a canvas
// takes no more drawing. False when there is no such image.
remove_image :: proc(ui: ^UI, name: string) -> bool {
	p, ok := ui.images[name]
	if !ok || p.w == 0 do return false
	image_set(ui, p, {})
	ui.dirty += {.Layout, .Paint}
	return true
}

// The image named `src`, loaded from that file the first time; with `retry`
// also when it is not there yet or was removed (a download that has come).
@(private)
lookup_image :: proc(ui: ^UI, src: string, retry := false) -> ^raster.Image {
	if p, ok := ui.images[src]; ok && (!retry || p.w > 0 || src == "") do return p
	slot := image_slot(ui, src)
	data, err := sys_read_file(src, context.temp_allocator)
	if err == "" {
		decoded: raster.Image
		decoded, err = raster.decode_image(data, MAX_IMAGE_SIDE, ui.allocator)
		if err == "" do image_set(ui, slot, decoded)
	}
	if err != "" && !ui.config.quiet do fmt.eprintfln("gler: image %q: %s", src, err)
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
		raster.delete_image(p, ui.allocator)
		free(p, ui.allocator)
	}
	delete(ui.images)
	for c in ui.gpu_canvases do free(c, ui.allocator)
	delete(ui.gpu_canvases)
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
// definite height, or its height's limits, imply), then the height that keeps its aspect ratio at
// the width it got. An `aspect-ratio` without auto replaces the natural one.
@(private)
measure_image :: proc(ui: ^UI, i: u32, axis: int) -> f32 {
	p := ui.nodes[i].image
	if p == nil || p.w == 0 do return 0
	s := ui.nodes[i].style
	b := lay_box(ui, i)
	edges := edge_sum(b)
	size := image_natural(p)
	nat := [2]f32{f32(size.x), f32(size.y)}
	if is_turned(b) do nat = nat.yx // laid out in a vertical box's logical axes
	explicit := aspect_of(b) > 0 && !s.aspect_auto
	if axis == 0 {
		if _, has_w := resolve(ui, size_prop(b, 0), -1); has_w do return nat.x
		// Its content width at border-box height `h`.
		width :: proc(b: Lay_Box, explicit: bool, edges, nat: [2]f32, h: f32) -> f32 {
			if explicit do return max(ratio_size(b, 0, h) - edges.x, 0)
			return max(h - edges.y, 0) * nat.x / nat.y
		}
		note_ratio(ui, i)
		if h, ok := ratio_basis(ui, i, 0); ok do return width(b, explicit, edges, nat, h)
		// Its height will follow its width: the limits of one limit the other
		// (CSS 2.1 10.4).
		w := nat.x
		ref: f32 = -1
		if !is_grid(ui, ui.nodes[i].parent) do if room, ok := cb_along(ui, i, 1); ok do ref = room
		if h, ok := box_size(b, max_prop(b, 1), 1, ref); ok do w = min(w, width(b, explicit, edges, nat, h))
		if h, ok := min_size(b, 1, ref); ok do w = max(w, width(b, explicit, edges, nat, h))
		return w
	}
	if explicit do return max(ratio_size(b, 1, ui.nodes[i].box.w) - edges.y, 0)
	return max(ui.nodes[i].box.w - edges.x, 0) * nat.y / nat.x
}

// The image in its content box, cut to the content box with its corners
// rounded (the border radii less the border and padding).
@(private)
paint_image :: proc(ui: ^UI, i: u32, s: ^Style, opacity, scale: f32, out: ^[dynamic]Draw_Cmd) {
	p := ui.nodes[i].image
	if p == nil || p.w == 0 do return
	r := ui.nodes[i].rect
	inset := s.border_width + ui.nodes[i].edges[PADDING] // top, right, bottom, left
	box := Rect{r.x + inset[3], r.y + inset[0], r.w - inset[1] - inset[3], r.h - inset[0] - inset[2]}
	if box.w <= 0 || box.h <= 0 do return
	radii := raster.inset_radii(box_radii(ui, s, r.w, r.h), inset)
	nat := image_natural(p)
	// On whole px, as boxes are: between them every texel would be spread over
	// two, and an icon centered in an odd height is blurred.
	dest := snap(scaled(fit_image(ui, s, box, {f32(nat.x), f32(nat.y)}), scale))
	append(out, Draw_Image{image = drawn_image(ui, p, dest, s), dest = dest, mask = snap(scaled(box, scale)), radii = radii * scale, opacity = opacity})
}

// The image `p` as drawn over `dest` (device px) by a node of style `s`:
// itself, or for a vector image (SVG) its raster at that size, with the
// node's `color` as its currentColor (raster.vector_raster).
@(private)
drawn_image :: proc(ui: ^UI, p: ^raster.Image, dest: Rect, s: ^Style) -> ^raster.Image {
	if p.drawn != nil do gpu_canvas_shows(p, dest, ui.paint_scale)
	if p.vector == nil do return p
	return raster.vector_raster(p, {dest.w, dest.h}, s.color, ui.paints, MAX_IMAGE_SIDE)
}

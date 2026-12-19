package skald

import "core:fmt"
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
	decoded, err := raster.decode_image(data, MAX_IMAGE_SIDE, ui.allocator)
	if err != "" do return err
	slot := image_slot(ui, name)
	delete(slot.pixels, ui.allocator)
	slot^ = decoded // a version of its own (raster.decode_image)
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
	if err == "" do slot^, err = raster.decode_image(data, MAX_IMAGE_SIDE, ui.allocator)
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
	edges := edge_sum(ui, i)
	nat := [2]f32{f32(p.w), f32(p.h)}
	if is_vertical(lay_mode(ui, i)) do nat = nat.yx // laid out in a vertical box's logical axes
	explicit := aspect_of(ui, i) > 0 && !s.aspect_auto
	if axis == 0 {
		if _, has_w := resolve(size_prop(ui, i, 0), -1); !has_w {
			if h, ok := box_size(ui, i, size_prop(ui, i, 1), 1, -1); ok {
				if explicit do return max(ratio_size(ui, i, 0, h) - edges.x, 0)
				return max(h - edges.y, 0) * nat.x / nat.y
			}
		}
		return nat.x
	}
	if explicit do return max(ratio_size(ui, i, 1, ui.nodes[i].rect.w) - edges.y, 0)
	return max(ui.nodes[i].rect.w - edges.x, 0) * nat.y / nat.x
}

// The image in its content box, cut to the content box with its corners
// rounded (the border radii less the border and padding).
@(private)
paint_image :: proc(ui: ^UI, i: u32, s: ^Style, opacity, scale: f32, out: ^[dynamic]Draw_Cmd) {
	p := ui.nodes[i].image
	if p == nil || p.w == 0 do return
	r := ui.nodes[i].rect
	inset := s.border_width + ui.nodes[i].edges.padding // top, right, bottom, left
	box := Rect{r.x + inset[3], r.y + inset[0], r.w - inset[1] - inset[3], r.h - inset[0] - inset[2]}
	if box.w <= 0 || box.h <= 0 do return
	radii := raster.inset_radii(box_radii(ui, s, r.w, r.h), inset)
	dest := fit_image(ui, s, box, {f32(p.w), f32(p.h)})
	append(out, Draw_Image{image = p, dest = scaled(dest, scale), mask = scaled(box, scale), radii = radii * scale, opacity = opacity})
}

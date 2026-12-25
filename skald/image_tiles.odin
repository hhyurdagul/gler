package skald

import "core:hash"
import "core:math"
import raster "raster"

// Large images on the GPU: one with a side past MAX_IMAGE_SIDE (add_image's
// `max_side`: a photo to zoom into, a map) does not go there whole. A frame
// needs it at the size it shows at, so it takes the two mip levels around that
// and of them only what shows: the level whole when that fits a texture of
// MAX_IMAGE_SIDE, else tiles of it, each a texture of its own (Gpu_Big_Texture)
// that lives while frames draw it. What the GPU holds of an image so goes by
// the window's px, not by the image's.

// The largest side of an image the app asks to keep whole. (A px of a mip level
// is still told from the next in the shader's f32.)
MAX_LARGE_IMAGE_SIDE :: 16384

@(private)
IMAGE_TILE :: 1024 // texels a side, of the level drawn

// Texels around a tile, for sampling at its edges: two of the level drawn, and
// one of the next.
@(private)
IMAGE_TILE_EDGE :: 2

@(private)
image_large :: proc(img: ^raster.Image) -> bool {
	return img.drawn == nil && max(img.w, img.h) > MAX_IMAGE_SIDE
}

// Adds the instances that draw large image `d.image` (`inst`: as one drawn
// whole, but for what says where its texels are) with a step of its own each:
// `view` is the window px it can show in. `lod`: raster.image_lod.
@(private)
image_tiles :: proc(fr: ^Gpu_Frame, d: ^Draw_Image, inst: Gpu_Instance, sub: Rect, lod: f32, xf: Affine, view: Rect, flush: proc(ops: ^[dynamic]Gpu_Op, out: ^[dynamic]Gpu_Instance, run: ^int, image: u32 = 0), run: ^int) {
	img := d.image
	inst := inst
	level := int(lod)
	lw, lh, _ := raster.mip_level(img.w, img.h, level)
	// A pattern's tile, or a part of the image, is drawn from a level that fits
	// whole (less sharp, where it would need more).
	if d.repeat != {} || d.src.w > 0 do for max(lw, lh) > MAX_IMAGE_SIDE {
		level += 1
		lw, lh = (lw + 1) / 2, (lh + 1) / 2
	}
	mix := clamp(lod - f32(level), 0, 1)
	if level + 1 >= raster.mip_levels(img.w, img.h) do mix = 0
	inst.fill.x = mix
	// (Px u of the image is at u / 2^level on the level, whose sides are rounded up.)
	k := 1 / f32(int(1) << uint(level))
	if max(lw, lh) <= MAX_IMAGE_SIDE {
		inst.stroke = {0, 0, f32(lw), f32(lh)}
		inst.params = float_bits({sub.x * k, sub.y * k, sub.w * k, sub.h * k})
		big := big_image_part(&fr.big, img, level, {0, 0, lw, lh})
		append(&fr.instances, inst)
		flush(&fr.ops, &fr.instances, run, big)
		return
	}
	inv, ok := raster.affine_invert(xf)
	if !ok do return
	// The part of the level that shows, by its tiles.
	seen := intersect(Rect(raster.affine_bounds(inv, raster.Rect(view))), {inst.rect[0], inst.rect[1], inst.rect[2], inst.rect[3]})
	if seen.w <= 0 || seen.h <= 0 do return
	px := [2]f32{d.dest.w / (f32(img.w) * k), d.dest.h / (f32(img.h) * k)} // local units a texel covers
	n := [2]int{(lw + IMAGE_TILE - 1) / IMAGE_TILE, (lh + IMAGE_TILE - 1) / IMAGE_TILE}
	first := [2]int{int((seen.x - d.dest.x) / px.x) / IMAGE_TILE, int((seen.y - d.dest.y) / px.y) / IMAGE_TILE}
	last := [2]int{int((seen.x + seen.w - d.dest.x) / px.x) / IMAGE_TILE, int((seen.y + seen.h - d.dest.y) / px.y) / IMAGE_TILE}
	first = {clamp(first.x, 0, n.x - 1), clamp(first.y, 0, n.y - 1)}
	last = {clamp(last.x, 0, n.x - 1), clamp(last.y, 0, n.y - 1)}
	// The quads share their edges to the bit and do not grow (GPU_IMAGE_TILE), so
	// no px is drawn twice; the outer ones reach as far as the whole image's.
	edge := raster.ramp_reach(raster.ramp_of(inv)) if xf != raster.IDENTITY else {}
	lo := [2]f32{inst.rect[0] - edge.x, inst.rect[1] - edge.y}
	hi := [2]f32{inst.rect[0] + inst.rect[2] + edge.x, inst.rect[1] + inst.rect[3] + edge.y}
	inst.has_border |= GPU_IMAGE_TILE
	for ty in first.y ..= last.y do for tx in first.x ..= last.x {
		a := [2]int{tx, ty} * IMAGE_TILE
		b := [2]int{min(a.x + IMAGE_TILE, lw), min(a.y + IMAGE_TILE, lh)}
		x0 := lo.x if tx == 0 else max(d.dest.x + f32(a.x) * px.x, lo.x)
		y0 := lo.y if ty == 0 else max(d.dest.y + f32(a.y) * px.y, lo.y)
		x1 := hi.x if tx == n.x - 1 else min(d.dest.x + f32(b.x) * px.x, hi.x)
		y1 := hi.y if ty == n.y - 1 else min(d.dest.y + f32(b.y) * px.y, hi.y)
		if x1 <= x0 || y1 <= y0 do continue
		r := [4]int{max(a.x - IMAGE_TILE_EDGE, 0), max(a.y - IMAGE_TILE_EDGE, 0), min(b.x + IMAGE_TILE_EDGE, lw), min(b.y + IMAGE_TILE_EDGE, lh)}
		big := big_image_part(&fr.big, img, level, r)
		t := inst
		t.rect = {x0, y0, x1 - x0, y1 - y0}
		t.stroke = {0, 0, f32(r[2] - r[0]), f32(r[3] - r[1])}
		t.params = float_bits({f32(-r[0]), f32(-r[1]), f32(img.w) * k, f32(img.h) * k}) // (sampled at its texel of the level, less the tile's corner)
		append(&fr.instances, t)
		flush(&fr.ops, &fr.instances, run, big)
	}
}

// The frame's texture for texels `r` (x0, y0, x1, y1) of `img`'s mip level
// `level` and those of the next level under them (big_image).
@(private)
big_image_part :: proc(big: ^[dynamic]Gpu_Big_Image, img: ^raster.Image, level: int, r: [4]int) -> u32 {
	id := [6]u64{image_key(img), u64(level), u64(r[0]), u64(r[1]), u64(r[2]), u64(r[3])}
	key := hash.fnv64a(([^]byte)(&id)[:size_of(id)]) &~ 3
	for b, k in big do if b.key == key do return u32(k + 1)
	append(big, Gpu_Big_Image{key = key, image = img, mipped = true, part = r, level = level})
	return u32(len(big))
}

// The size of a part's texture: its texels, those of the next level beside them
// (as image_texels has a mip column).
@(private)
image_part_texels :: proc(r: [4]int) -> [2]int {
	w, h := r[2] - r[0], r[3] - r[1]
	return {w + (w + 1) / 2, h}
}

// The writes that bring it up to date with what changed of the image (`changed`:
// x0, y0, x1, y1 in its px). (`r`'s corner is even: a texel of the next level
// covers two by two of this one.)
@(private)
image_part_writes :: proc(out: ^[dynamic]Image_Upload, img: ^raster.Image, level: int, r: [4]int, changed: [4]int) {
	level_writes(out, img, level, r, changed, 0)
	if level + 1 < raster.mip_levels(img.w, img.h) do level_writes(out, img, level + 1, {r[0] / 2, r[1] / 2, r[0] / 2 + (r[2] - r[0] + 1) / 2, r[1] / 2 + (r[3] - r[1] + 1) / 2}, changed, r[2] - r[0])

	level_writes :: proc(out: ^[dynamic]Image_Upload, img: ^raster.Image, level: int, r: [4]int, changed: [4]int, x: int) {
		c := level_rect(changed, level)
		x0, y0, x1, y1 := max(r[0], c[0]), max(r[1], c[1]), min(r[2], c[2]), min(r[3], c[3])
		if x1 <= x0 || y1 <= y0 do return
		pixels, stride := img.pixels, img.w
		if level > 0 {
			_, _, row := raster.mip_level(img.w, img.h, level)
			stride = (img.w + 1) / 2
			pixels = img.mips[row * stride:]
		}
		append(out, Image_Upload{i32(x + x0 - r[0]), i32(y0 - r[1]), i32(x1 - x0), i32(y1 - y0), pixels[y0 * stride + x0:], i32(stride)})
	}
}

// The texels of mip level `level` that `changed` (x0, y0, x1, y1 in the image's
// px) reaches; empty for none.
@(private = "file")
level_rect :: proc(changed: [4]int, level: int) -> [4]int {
	if changed[2] <= changed[0] do return {}
	k := f32(int(1) << uint(level))
	return {
		int(math.floor(f32(changed[0]) / k)) - 1, int(math.floor(f32(changed[1]) / k)) - 1,
		int(math.ceil(f32(changed[2]) / k)) + 1, int(math.ceil(f32(changed[3]) / k)) + 1,
	}
}

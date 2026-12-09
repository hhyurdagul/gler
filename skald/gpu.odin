package skald

import "core:math"
import raster "raster"

// Backend-independent GPU preparation: the draw list becomes one array of
// instances (boxes and glyphs in paint order, drawn in a single instanced
// call), and new glyph masks are packed into one atlas texture. Backends
// (gpu_wgpu.odin today) only upload these and issue the draw.

ATLAS_SIZE :: 2048

// Which GPU draws the window (`Config.gpu`, `--gpu low|high`).
Gpu_Preference :: enum u8 {
	Low_Power,        // integrated GPU: already awake, enough for a UI, saves battery
	High_Performance, // discrete GPU when there is one; waking it can take seconds
}

// Clip that never cuts anything.
@(private)
NO_CLIP :: [4]f32{-1e9, -1e9, 1e9, 1e9}

GPU_KIND_BOX :: u32(0)
GPU_KIND_GLYPH :: u32(1)

// One quad. Layout matches the vertex attributes in shaders/ui.wgsl.
Gpu_Instance :: struct {
	rect:        [4]f32, // x, y, w, h in physical px
	radii:       [4]f32, // outer corner radii (tl, tr, br, bl), clamped
	inner:       [4]f32, // box: inner (padding) edge; glyph: atlas x, y
	inner_radii: [4]f32,
	fill:        [4]f32, // premultiplied; glyph: text color
	stroke:      [4]f32, // premultiplied border color
	clip:        [4]f32, // x0, y0, x1, y1: pixels outside are discarded
	kind:        u32,
	has_border:  u32,
	_:           [2]u32,
}

// A glyph mask to copy into the atlas before drawing.
Atlas_Upload :: struct {
	x, y, w, h: i32,
	data:       []u8,
}

// Shelf packer for glyph masks; slots are keyed by the mask's address, which
// is stable for the life of the glyph cache.
Glyph_Atlas :: struct {
	x, y, row_h: i32,
	slots:       map[rawptr][2]i32,
}

@(private)
atlas_reset :: proc(a: ^Glyph_Atlas) {
	a.x, a.y, a.row_h = 0, 0, 0
	clear(&a.slots)
}

@(private)
atlas_place :: proc(a: ^Glyph_Atlas, w, h: i32) -> ([2]i32, bool) {
	if w > ATLAS_SIZE || h > ATLAS_SIZE do return {}, false
	if a.x + w > ATLAS_SIZE {
		a.x = 0
		a.y += a.row_h + 1
		a.row_h = 0
	}
	if a.y + h > ATLAS_SIZE do return {}, false
	pos := [2]i32{a.x, a.y}
	a.x += w + 1
	a.row_h = max(a.row_h, h)
	return pos, true
}

// Converts a draw list into instances and the atlas uploads they need. If the
// atlas fills up it is reset once and the whole frame is rebuilt.
@(private)
build_instances :: proc(draw: []Draw_Cmd, atlas: ^Glyph_Atlas, out: ^[dynamic]Gpu_Instance, uploads: ^[dynamic]Atlas_Upload) {
	for attempt in 0 ..< 2 {
		clear(out)
		clear(uploads)
		if attempt == 1 do atlas_reset(atlas)
		if build_pass(draw, atlas, out, uploads) do return
	}
}

@(private)
build_pass :: proc(draw: []Draw_Cmd, atlas: ^Glyph_Atlas, out: ^[dynamic]Gpu_Instance, uploads: ^[dynamic]Atlas_Upload) -> bool {
	clip := NO_CLIP
	for cmd in draw {
		switch d in cmd {
		case Draw_Clip:
			clip = NO_CLIP
			if d.on do clip = {math.floor(d.rect.x), math.floor(d.rect.y), math.ceil(d.rect.x + d.rect.w), math.ceil(d.rect.y + d.rect.h)}
		case Draw_Rect:
			if d.rect.w <= 0 || d.rect.h <= 0 || d.opacity <= 0 do continue
			box := raster.Box {
				rect = raster.Rect{d.rect.x, d.rect.y, d.rect.w, d.rect.h},
				radii = d.radii,
				border = d.border,
				fill = d.fill,
				border_color = d.border_color,
				opacity = d.opacity,
			}
			geo := raster.box_geometry(box)
			has_border := d.border != {} && d.border_color[3] > 0
			append(out, Gpu_Instance {
				rect = {d.rect.x, d.rect.y, d.rect.w, d.rect.h},
				radii = geo.outer_radii,
				inner = {geo.inner.x, geo.inner.y, geo.inner.w, geo.inner.h},
				inner_radii = geo.inner_radii,
				fill = raster.premultiply(d.fill, d.opacity),
				stroke = raster.premultiply(d.border_color, d.opacity),
				clip = clip,
				kind = GPU_KIND_BOX,
				has_border = 1 if has_border else 0,
			})
		case Draw_Glyph:
			key := raw_data(d.alpha)
			slot, placed := atlas.slots[key]
			if !placed {
				pos, ok := atlas_place(atlas, d.w, d.h)
				if !ok do return false
				atlas.slots[key] = pos
				slot = pos
				append(uploads, Atlas_Upload{pos.x, pos.y, d.w, d.h, d.alpha})
			}
			append(out, Gpu_Instance {
				rect = {f32(d.x), f32(d.y), f32(d.w), f32(d.h)},
				inner = {f32(slot.x), f32(slot.y), 0, 0},
				fill = raster.premultiply(d.color, d.opacity),
				clip = clip,
				kind = GPU_KIND_GLYPH,
			})
		}
	}
	return true
}

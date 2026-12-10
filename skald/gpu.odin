package skald

import "core:hash"
import "core:math"
import "core:mem"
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
GPU_KIND_IMAGE :: u32(2)
GPU_KIND_SHADOW :: u32(3)
GPU_KIND_GRADIENT :: u32(4) // + raster.Gradient_Kind: 4 linear, 5 radial, 6 conic
GPU_KIND_BORDER :: u32(7) // a box whose border sides differ in color or style
GPU_KIND_LAYER :: u32(8) // a group's texture composited (opacity in fill.x, blend mode in has_border)
GPU_KIND_FILTER :: u32(9) // one filter pass over a region (Filter_Pass in has_border)
GPU_KIND_MIX :: u32(10) // a filtered backdrop drawn inside the rounded box `inner`
GPU_KIND_POLYGON :: u32(11) // edges in the image atlas at stroke.xy (has_border: count << 1 | even-odd)

// A polygon's edges take four texels each, laid over rows of this many texels
// in the image atlas (the shader reads texel i at origin + (i % row, i / row)):
// a shape of up to ATLAS_SIZE * POLYGON_ROW / 4 edges fits, and one that
// is shorter than a row takes one row.
POLYGON_ROW :: 512

// A filter pass's work: a color matrix, a Gaussian along x or y (of the
// image, or of its alpha for a drop shadow, moved by the shadow's offset and
// then colored), the image over its shadow, luminance to alpha, or the
// image times a mask's alpha.
@(private)
Filter_Pass :: enum u32 {
	Color,
	Blur_X,
	Blur_Y,
	Shadow_X,
	Shadow_Y,
	Over,
	Luminance,
	Mask,
}

// A texture a step reads or draws into: the frame, the group (or mask)
// surface at nesting depth `index`, the backdrop copy, or scratch `index`.
@(private)
Gpu_Ref :: struct {
	kind:  enum u8 {
		Frame,
		Layer,
		Backdrop,
		Scratch,
	},
	index: u32,
}

// A step of a frame:
// - Draw: instances first ..< first+count into the open pass;
// - Open: a pass on surface `dst`, cleared (`clear`) or as it is;
// - Close: the open pass ends;
// - Filter: a pass of its own: instance `first` draws `src` (and `aux`)
//   into `dst`, cleared;
// - Copy: surface `src` within `bounds` is copied to the backdrop texture;
// - Composite: instance `first` draws `src` (with the backdrop) into the
//   open pass; a blend mode writes its result as is (it read the backdrop).
@(private)
Gpu_Op :: struct {
	kind:          enum u8 {
		Draw,
		Open,
		Close,
		Filter,
		Copy,
		Composite,
	},
	first:         int,
	count:         int,
	blend:         raster.Blend_Mode,
	bounds:        [4]u32, // x0, y0, x1, y1
	src, aux, dst: Gpu_Ref,
	clear:         bool,
}

// One quad. Layout matches the vertex attributes in shaders/ui.wgsl. Radii
// travel as f16 (x, y) pairs, one u32 per corner; u32 slots that hold floats
// for some kinds carry their bits.
Gpu_Instance :: struct {
	rect:        [4]f32, // x, y, w, h in local physical px (window px without a transform)
	radii:       [4]u32, // outer corner radii (tl, tr, br, bl), clamped
	inner:       [4]f32, // box: inner (padding) edge; glyph: atlas x, y
	inner_radii: [4]u32, // box: inner radii; image, gradient, shadow: a rect's bits
	fill:        [4]f32, // premultiplied; glyph: text color
	stroke:      [4]f32, // premultiplied border color; kind 7: side styles (base 16), opacity
	clip:        [4]f32, // x0, y0, x1, y1 in window px: pixels outside are discarded
	kind:        u32,
	has_border:  u32,
	params:      [4]u32, // kind 7: side colors (RGBA8); gradient: stop floats' bits; shadow: box radii
	xf:          [4]f32, // local → window: a, b, c, d (CSS transforms)
	clip_xf:     [4]f32, // the shaped clip's space → window: a, b, c, d
	xlate:       [4]f32, // e, f of xf, then of clip_xf
	clip_shape:  [4]f32, // rounded clip rect in its space; w < 0 = none
	clip_radii:  [4]u32, // clamped
}

// Radii as the shader reads them: f16 x in the low half, y in the high.
@(private)
pack_radii :: proc(r: raster.Radii) -> [4]u32 {
	out: [4]u32
	for c, k in r do out[k] = u32(transmute(u16)f16(c.x)) | u32(transmute(u16)f16(c.y)) << 16
	return out
}

@(private)
float_bits :: proc(v: [4]f32) -> [4]u32 {
	return transmute([4]u32)v
}

// A glyph mask to copy into the atlas before drawing.
Atlas_Upload :: struct {
	x, y, w, h: i32,
	data:       []u8,
}

// An image (premultiplied RGBA8) to copy into the image atlas.
Image_Upload :: struct {
	x, y, w, h: i32,
	data:       [][4]u8,
}

// Shelf packer for glyph masks and for images; slots are keyed by the
// pixels' address, stable while the glyph cache or the image lives (a
// replaced image has new pixels, so it is uploaded again).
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

// An image's slot in the image atlas: its pixels' address and version (the
// address alone can come back for new pixels once the old are freed).
@(private)
image_key :: proc(img: ^raster.Image) -> rawptr {
	id := [2]u64{u64(uintptr(raw_data(img.pixels))), u64(img.version)}
	return rawptr(uintptr(hash.fnv64a(mem.slice_to_bytes(id[:])) | 1))
}

// Converts a draw list into instances, the steps that draw them (`ops`) and
// the atlas uploads they need. If an atlas fills up both are reset once and
// the whole frame is rebuilt; glyphs, images and polygons that still do not
// fit are left out, so the steps are always whole: balanced passes ending
// with the composite of the frame (`validate_ops`).
// The last instance composites a whole `size` frame drawn offscreen.
@(private)
build_instances :: proc(draw: []Draw_Cmd, atlas, images: ^Glyph_Atlas, out: ^[dynamic]Gpu_Instance, ops: ^[dynamic]Gpu_Op, uploads: ^[dynamic]Atlas_Upload, image_uploads: ^[dynamic]Image_Upload, size: [2]u32) {
	for attempt in 0 ..< 2 {
		clear(out)
		clear(ops)
		clear(uploads)
		clear(image_uploads)
		if attempt == 1 {
			atlas_reset(atlas)
			atlas_reset(images)
		}
		if build_pass(draw, atlas, images, out, ops, uploads, image_uploads, size, attempt == 1) do return
	}
}

// Panics when `ops` is not a whole frame: every pass opened is closed before
// the next opens, draws and composites happen inside a pass, and the last
// instance (the frame's composite) is there. A backend that encodes anything
// else gets a validation error from the GPU driver, which aborts the app.
@(private)
validate_ops :: proc(ops: []Gpu_Op, instances: int) {
	open := false
	for op in ops {
		switch op.kind {
		case .Open:
			assert(!open, "gpu: pass opened inside a pass")
			open = true
		case .Close:
			assert(open, "gpu: pass closed that is not open")
			open = false
		case .Draw, .Composite:
			assert(open, "gpu: draw outside a pass")
		case .Filter, .Copy:
			assert(!open, "gpu: filter or copy inside a pass")
		}
	}
	assert(!open, "gpu: pass left open")
	assert(instances > 0, "gpu: frame without its composite")
}

// The quad compositing a group's texture within `r` (window px).
@(private)
layer_instance :: proc(r: Rect, opacity: f32, blend: raster.Blend_Mode) -> Gpu_Instance {
	return Gpu_Instance {
		rect = {r.x, r.y, r.w, r.h},
		fill = {opacity, 0, 0, 0},
		clip = NO_CLIP,
		kind = GPU_KIND_LAYER,
		has_border = u32(blend),
		xf = {1, 0, 0, 1},
		clip_xf = {1, 0, 0, 1},
		clip_shape = {0, 0, -1, -1},
	}
}

// Filter passes running `f` on `src` over the window pixels `box` (x0, y0,
// x1, y1): outside it the image is transparent, or (`mirror_edges`, a
// backdrop) its reflection. Returns the texture with the result.
@(private)
filter_chain :: proc(f: ^raster.Filters, src: Gpu_Ref, box: [4]u32, mirror_edges: bool, out: ^[dynamic]Gpu_Instance, ops: ^[dynamic]Gpu_Op) -> Gpu_Ref {
	cur := src
	for op in f.ops[:f.count] {
		taken := scratch_taken(cur)
		switch op.kind {
		case .Blur:
			tmp, dst := pick_scratch(&taken), pick_scratch(&taken)
			filter_pass(out, ops, box, mirror_edges, .Blur_X, cur, cur, tmp, {stroke = {op.amount, 0, 0, 0}})
			filter_pass(out, ops, box, mirror_edges, .Blur_Y, tmp, tmp, dst, {stroke = {op.amount, 0, 0, 0}})
			cur = dst
		case .Drop_Shadow:
			t1, t2, dst := pick_scratch(&taken), pick_scratch(&taken), pick_scratch(&taken)
			filter_pass(out, ops, box, mirror_edges, .Shadow_X, cur, cur, t1, {stroke = {op.amount, math.round(op.offset.x), math.round(op.offset.y), 0}})
			filter_pass(out, ops, box, mirror_edges, .Shadow_Y, t1, t1, t2, {stroke = {op.amount, 0, 0, 0}, fill = raster.premultiply(op.color, 1)})
			filter_pass(out, ops, box, mirror_edges, .Over, cur, t2, dst, {})
			cur = dst
		case .Brightness, .Contrast, .Grayscale, .Hue_Rotate, .Invert, .Opacity, .Saturate, .Sepia:
			m, alpha := raster.color_matrix(op)
			dst := pick_scratch(&taken)
			filter_pass(out, ops, box, mirror_edges, .Color, cur, cur, dst, {fill = m[0], stroke = m[1], inner = m[2], inner_radii = float_bits({alpha, 0, 0, 0})})
			cur = dst
		case .Luminance_To_Alpha:
			dst := pick_scratch(&taken)
			filter_pass(out, ops, box, mirror_edges, .Luminance, cur, cur, dst, {})
			cur = dst
		}
	}
	return cur
}

// The scratch textures `cur` occupies (none when it is not one).
@(private)
scratch_taken :: proc(cur: Gpu_Ref) -> bit_set[0 ..< 4] {
	if cur.kind == .Scratch do return {int(cur.index)}
	return {}
}

// A scratch texture not yet taken (four cover any pass's needs).
@(private)
pick_scratch :: proc(taken: ^bit_set[0 ..< 4]) -> Gpu_Ref {
	for i in 0 ..< 4 do if i not_in taken^ {
		taken^ += {i}
		return {kind = .Scratch, index = u32(i)}
	}
	return {kind = .Scratch}
}

// One filter pass over `box`: instance `inst` (its pass, box and identity
// transform filled in) draws `src` and `aux` into `dst`.
@(private)
filter_pass :: proc(out: ^[dynamic]Gpu_Instance, ops: ^[dynamic]Gpu_Op, box: [4]u32, mirror_edges: bool, p: Filter_Pass, src, aux, dst: Gpu_Ref, inst: Gpu_Instance) {
	i := inst
	i.rect = {f32(box[0]), f32(box[1]), f32(box[2] - box[0]), f32(box[3] - box[1])}
	i.clip = NO_CLIP
	i.kind = GPU_KIND_FILTER
	i.has_border = u32(p) | (256 if mirror_edges else 0)
	i.params = float_bits({f32(box[0]), f32(box[1]), f32(box[2]), f32(box[3])})
	i.xf, i.clip_xf, i.clip_shape = {1, 0, 0, 1}, {1, 0, 0, 1}, {0, 0, -1, -1}
	append(ops, Gpu_Op{kind = .Filter, first = len(out), src = src, aux = aux, dst = dst})
	append(out, i)
}

@(private)
build_pass :: proc(draw: []Draw_Cmd, atlas, images: ^Glyph_Atlas, out: ^[dynamic]Gpu_Instance, ops: ^[dynamic]Gpu_Op, uploads: ^[dynamic]Atlas_Upload, image_uploads: ^[dynamic]Image_Upload, size: [2]u32, last: bool) -> bool {
	clip := NO_CLIP
	xf := raster.IDENTITY
	shaped: Draw_Clip // the shaped clip in effect, when `shaped.shaped`
	// Every instance carries the transform and the shaped clip in effect
	// (a group's composite is in window space, unclipped).
	stamp :: proc(out: ^[dynamic]Gpu_Instance, from: int, xf: Affine, c: ^Draw_Clip) {
		for &inst in out[from:] {
			if inst.kind == GPU_KIND_LAYER || inst.kind == GPU_KIND_FILTER do continue
			inst.xf = {xf.a, xf.b, xf.c, xf.d}
			inst.xlate = {xf.e, xf.f, 0, 0}
			inst.clip_shape = {0, 0, -1, -1}
			inst.clip_xf = {1, 0, 0, 1}
			if c.shaped {
				inst.clip_shape = {c.shape.x, c.shape.y, c.shape.w, c.shape.h}
				inst.clip_radii = pack_radii(raster.clamp_radii(c.radii, c.shape.w, c.shape.h))
				inst.clip_xf = {c.xf.a, c.xf.b, c.xf.c, c.xf.d}
				inst.xlate.zw = {c.xf.e, c.xf.f}
			}
		}
	}
	// Instances since the last step become one draw.
	flush :: proc(ops: ^[dynamic]Gpu_Op, out: ^[dynamic]Gpu_Instance, run: ^int) {
		if len(out) > run^ do append(ops, Gpu_Op{kind = .Draw, first = run^, count = len(out) - run^})
		run^ = len(out)
	}
	Open_Group :: struct {
		group:       Draw_Group,
		bounds:      Rect, // what was drawn in it, window px
		content:     Gpu_Ref,
		mask:        Gpu_Ref,
		masked:      bool,
		mask_bounds: Rect, // what was drawn in its mask
	}
	groups := make([dynamic]Open_Group, context.temp_allocator)
	// What is drawn grows the open group's bounds (its mask's, once open).
	grow :: proc(groups: []Open_Group, r: Rect) {
		if len(groups) == 0 || r.w <= 0 || r.h <= 0 do return
		top := &groups[len(groups) - 1]
		b := &top.mask_bounds if top.masked else &top.bounds
		b^ = r if b.w <= 0 else union_rect(b^, r)
	}
	// Surfaces drawn into: the frame, then a group's (or mask's) per depth.
	surfaces := make([dynamic]Gpu_Ref, context.temp_allocator)
	append(&surfaces, Gpu_Ref{kind = .Frame})
	append(ops, Gpu_Op{kind = .Open, dst = {kind = .Frame}, clear = true})
	push_surface :: proc(surfaces: ^[dynamic]Gpu_Ref, ops: ^[dynamic]Gpu_Op) -> Gpu_Ref {
		r := Gpu_Ref{kind = .Layer, index = u32(len(surfaces))}
		append(surfaces, r)
		append(ops, Gpu_Op{kind = .Close}, Gpu_Op{kind = .Open, dst = r, clear = true})
		return r
	}
	frame := Rect{0, 0, f32(size.x), f32(size.y)}
	run := 0
	for cmd in draw {
		from := len(out)
		defer stamp(out, from, xf, &shaped)
		if len(groups) > 0 do grow(groups[:], cmd_bounds(cmd, xf, Rect{clip.x, clip.y, clip.z - clip.x, clip.w - clip.y}))
		switch d in cmd {
		case Draw_Group:
			flush(ops, out, &run)
			append(&groups, Open_Group{group = d, content = push_surface(&surfaces, ops)})
		case Draw_Mask:
			flush(ops, out, &run)
			top := &groups[len(groups) - 1]
			top.mask, top.masked = push_surface(&surfaces, ops), true
		case Draw_Group_End:
			flush(ops, out, &run)
			append(ops, Gpu_Op{kind = .Close})
			g := pop(&groups)
			if g.masked do pop(&surfaces)
			pop(&surfaces)
			under := surfaces[len(surfaces) - 1]
			b := g.bounds
			if g.group.filters != nil && b.w > 0 {
				r := raster.filter_reach(g.group.filters)
				b = Rect{b.x - r[0], b.y - r[1], b.w + r[0] + r[2], b.h + r[1] + r[3]}
			}
			if raster.is_mask_op(g.group.blend) && len(groups) > 0 {
				// It changes what is under it everywhere it was drawn.
				p := groups[len(groups) - 1]
				pb := p.mask_bounds if p.masked else p.bounds
				if pb.w > 0 do b = pb if b.w <= 0 else union_rect(b, pb)
			}
			b = intersect(b, frame)
			if b.w <= 0 || b.h <= 0 {
				append(ops, Gpu_Op{kind = .Open, dst = under})
				continue
			}
			x0, y0 := math.floor(b.x), math.floor(b.y)
			x1, y1 := math.ceil(b.x + b.w), math.ceil(b.y + b.h)
			box := [4]u32{u32(x0), u32(y0), u32(x1), u32(y1)}
			cur := g.content
			if g.group.filters != nil do cur = filter_chain(g.group.filters, cur, box, false, out, ops)
			if g.masked {
				taken := scratch_taken(cur)
				dst := pick_scratch(&taken)
				filter_pass(out, ops, box, false, .Mask, cur, g.mask, dst, {})
				cur = dst
			}
			if g.group.blend != .Normal do append(ops, Gpu_Op{kind = .Copy, src = under, bounds = box})
			append(ops, Gpu_Op{kind = .Open, dst = under}, Gpu_Op{kind = .Composite, first = len(out), src = cur, blend = g.group.blend})
			append(out, layer_instance({x0, y0, x1 - x0, y1 - y0}, g.group.opacity, g.group.blend))
			run = len(out)
			grow(groups[:], Rect{x0, y0, x1 - x0, y1 - y0})
		case Draw_Backdrop:
			b := intersect(cmd_bounds(cmd, xf, Rect{clip.x, clip.y, clip.z - clip.x, clip.w - clip.y}), frame)
			if b.w <= 0 || b.h <= 0 || d.filters == nil do continue
			flush(ops, out, &run)
			box := [4]u32{u32(math.floor(b.x)), u32(math.floor(b.y)), u32(math.ceil(b.x + b.w)), u32(math.ceil(b.y + b.h))}
			// What is under the box's group, filtered, drawn into the group.
			append(ops, Gpu_Op{kind = .Close}, Gpu_Op{kind = .Copy, src = surfaces[len(surfaces) - 2], bounds = box})
			src := filter_chain(d.filters, {kind = .Backdrop}, box, true, out, ops)
			append(ops, Gpu_Op{kind = .Open, dst = surfaces[len(surfaces) - 1]}, Gpu_Op{kind = .Composite, first = len(out), src = src})
			geo := raster.box_geometry(raster.Box{rect = raster.Rect{d.rect.x, d.rect.y, d.rect.w, d.rect.h}, radii = d.radii})
			append(out, Gpu_Instance {
				rect = {d.rect.x, d.rect.y, d.rect.w, d.rect.h},
				radii = pack_radii(geo.outer_radii),
				inner = {d.rect.x, d.rect.y, d.rect.w, d.rect.h},
				fill = {1, 0, 0, 0},
				clip = clip,
				kind = GPU_KIND_MIX,
			})
			run = len(out)
		case Draw_Polygon:
			n := len(d.edges)
			if n < 2 || d.opacity <= 0 || d.color[3] == 0 do continue
			// Its edges (x0 y0 x1 y1) as float bits, one per texel, an image
			// keyed by its contents, POLYGON_ROW texels to a row. They are
			// relative to the shape's bounds and rounded to 1/64 px, so a
			// shape that only moved (scrolled) keeps its place instead of
			// taking a new slot every frame. One too long for the atlas is
			// left out at once, instead of resetting both atlases to find that
			// out.
			rows := (4 * n + POLYGON_ROW - 1) / POLYGON_ROW
			if rows > ATLAS_SIZE do continue
			row_w := min(4 * n, POLYGON_ROW)
			b := raster.edges_bounds(d.edges)
			texels := make([][4]u8, row_w * rows, context.temp_allocator)
			for e, k in d.edges {
				rel := e - {b.x, b.y, b.x, b.y}
				for v, j in rel do texels[4 * k + j] = transmute([4]u8)(math.round(v * 64) / 64)
			}
			key := rawptr(uintptr(hash.fnv64a(mem.slice_to_bytes(texels)) | 1))
			slot, placed := images.slots[key]
			if !placed {
				pos, ok := atlas_place(images, i32(row_w), i32(rows))
				if !ok {
					if last do continue
					return false
				}
				images.slots[key] = pos
				slot = pos
				append(image_uploads, Image_Upload{pos.x, pos.y, i32(row_w), i32(rows), texels})
			}
			append(out, Gpu_Instance {
				rect = {b.x - 1, b.y - 1, b.w + 2, b.h + 2},
				fill = raster.premultiply(d.color, d.opacity),
				stroke = {f32(slot.x), f32(slot.y), b.x, b.y},
				clip = clip,
				kind = GPU_KIND_POLYGON,
				has_border = u32(n) << 1 | (1 if d.evenodd else 0),
			})
		case Draw_Transform:
			xf = d.m
		case Draw_Clip:
			clip = NO_CLIP
			shaped = {}
			if d.on {
				clip = {math.floor(d.rect.x), math.floor(d.rect.y), math.ceil(d.rect.x + d.rect.w), math.ceil(d.rect.y + d.rect.h)}
				if d.shaped do shaped = d
			}
		case Draw_Rect:
			if d.rect.w <= 0 || d.rect.h <= 0 || d.opacity <= 0 do continue
			box := raster.Box {
				rect = raster.Rect{d.rect.x, d.rect.y, d.rect.w, d.rect.h},
				radii = d.radii,
				border = d.border,
				fill = d.fill,
				border_colors = d.border_colors,
				border_styles = d.border_styles,
				opacity = d.opacity,
			}
			geo := raster.box_geometry(box)
			has_border := false
			for c, k in d.border_colors do has_border ||= d.border[k] > 0 && c[3] > 0
			inst := Gpu_Instance {
				rect = {d.rect.x, d.rect.y, d.rect.w, d.rect.h},
				radii = pack_radii(geo.outer_radii),
				inner = {geo.inner.x, geo.inner.y, geo.inner.w, geo.inner.h},
				inner_radii = pack_radii(geo.inner_radii),
				fill = raster.premultiply(d.fill, d.opacity),
				stroke = raster.premultiply(d.border_colors[0], d.opacity),
				clip = clip,
				kind = GPU_KIND_BOX,
				has_border = 1 if has_border else 0,
			}
			if has_border && !raster.uniform_border(box) {
				inst.kind = GPU_KIND_BORDER
				styles: f32
				for st, k in d.border_styles do styles += f32(u8(st)) * f32(u32(1) << (4 * u32(k)))
				inst.stroke = {styles, clamp(d.opacity, 0, 1), 0, 0}
				for c, k in d.border_colors do inst.params[k] = u32(c[0]) | u32(c[1]) << 8 | u32(c[2]) << 16 | u32(c[3]) << 24
			}
			append(out, inst)
		case Draw_Glyph:
			// A mask larger than the atlas never fits: skip it at once
			// instead of resetting both atlases to find that out.
			if d.w > ATLAS_SIZE || d.h > ATLAS_SIZE do continue
			key := raw_data(d.alpha)
			slot, placed := atlas.slots[key]
			if !placed {
				pos, ok := atlas_place(atlas, d.w, d.h)
				if !ok {
					if last do continue
					return false
				}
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
		case Draw_Image:
			img := d.image
			if img.w == 0 || d.opacity <= 0 do continue
			// The quad: dest within mask (the mask on repeated axes), out to
			// whole pixels for the edges' ramp.
			db := d.dest
			if d.repeat.x do db.x, db.w = d.mask.x, d.mask.w
			if d.repeat.y do db.y, db.h = d.mask.y, d.mask.h
			x0, y0 := math.floor(max(db.x, d.mask.x)), math.floor(max(db.y, d.mask.y))
			x1 := math.ceil(min(db.x + db.w, d.mask.x + d.mask.w))
			y1 := math.ceil(min(db.y + db.h, d.mask.y + d.mask.h))
			if x1 <= x0 || y1 <= y0 do continue
			key := image_key(img)
			slot, placed := images.slots[key]
			if !placed {
				pos, ok := atlas_place(images, i32(img.w), i32(img.h))
				if !ok {
					if last do continue
					return false
				}
				images.slots[key] = pos
				slot = pos
				append(image_uploads, Image_Upload{pos.x, pos.y, i32(img.w), i32(img.h), img.pixels})
			}
			geo := raster.box_geometry(raster.Box{rect = raster.Rect{d.mask.x, d.mask.y, d.mask.w, d.mask.h}, radii = d.radii})
			o := clamp(d.opacity, 0, 1)
			sub := d.src if d.src.w > 0 && d.src.h > 0 else Rect{0, 0, f32(img.w), f32(img.h)}
			append(out, Gpu_Instance {
				rect = {x0, y0, x1 - x0, y1 - y0},
				radii = pack_radii(geo.outer_radii),
				inner = {d.mask.x, d.mask.y, d.mask.w, d.mask.h},
				inner_radii = float_bits({d.dest.x, d.dest.y, d.dest.w, d.dest.h}),
				fill = {o, o, o, o},
				stroke = {f32(slot.x), f32(slot.y), f32(img.w), f32(img.h)},
				clip = clip,
				kind = GPU_KIND_IMAGE,
				has_border = (1 if d.repeat.x else 0) | (2 if d.repeat.y else 0),
				params = float_bits({sub.x, sub.y, sub.w, sub.h}),
			})
		case Draw_Gradient:
			// One instance per band between two stops: it keeps the pixels
			// whose t falls in its band (the end bands reach past the ends
			// unless the gradient repeats).
			n := len(d.stops)
			if n < 2 || d.opacity <= 0 || d.tile.w <= 0 || d.tile.h <= 0 do continue
			first, period := d.stops[0].pos, d.stops[n - 1].pos - d.stops[0].pos
			repeating := d.repeating && period > 1e-6
			flags := (u32(1) if d.repeat.x else 0) | (2 if d.repeat.y else 0) | (4 if repeating else 0)
			radii := raster.clamp_radii(d.radii, d.area.w, d.area.h)
			for k in 0 ..< n - 1 {
				a, b := d.stops[k], d.stops[k + 1]
				band := flags
				if k == 0 && !repeating do band |= 8
				if k == n - 2 && !repeating do band |= 16
				if b.pos <= a.pos && band & 24 == 0 do continue // a hard stop: no band
				append(out, Gpu_Instance {
					rect = {d.area.x, d.area.y, d.area.w, d.area.h},
					radii = pack_radii(radii),
					inner = d.geom,
					inner_radii = float_bits({d.tile.x, d.tile.y, d.tile.w, d.tile.h}),
					fill = a.color * d.opacity,
					stroke = b.color * d.opacity,
					clip = clip,
					kind = GPU_KIND_GRADIENT + u32(d.kind),
					has_border = band,
					params = float_bits({a.pos, b.pos, first, period}),
				})
			}
		case Draw_Shadow:
			if d.opacity <= 0 || d.color[3] == 0 do continue
			area := d.box
			if !d.inset {
				g := 3 * d.sigma + 1
				area = Rect{d.shape.x - g, d.shape.y - g, d.shape.w + 2 * g, d.shape.h + 2 * g}
			}
			x0, y0 := math.floor(area.x), math.floor(area.y)
			x1, y1 := math.ceil(area.x + area.w), math.ceil(area.y + area.h)
			if x1 <= x0 || y1 <= y0 do continue
			// inner = the shape (radii), inner_radii = the box (its radii in
			// params), stroke.x = sigma.
			append(out, Gpu_Instance {
				rect = {x0, y0, x1 - x0, y1 - y0},
				radii = pack_radii(raster.clamp_radii(d.radii, max(d.shape.w, 0), max(d.shape.h, 0))),
				inner = {d.shape.x, d.shape.y, d.shape.w, d.shape.h},
				inner_radii = float_bits({d.box.x, d.box.y, d.box.w, d.box.h}),
				fill = raster.premultiply(d.color, d.opacity),
				stroke = {d.sigma, 0, 0, 0},
				clip = clip,
				kind = GPU_KIND_SHADOW,
				has_border = 1 if d.inset else 0,
				params = pack_radii(raster.clamp_radii(d.box_radii, d.box.w, d.box.h)),
			})
		}
	}
	flush(ops, out, &run)
	append(ops, Gpu_Op{kind = .Close})
	append(out, layer_instance(frame, 1, .Normal))
	return true
}

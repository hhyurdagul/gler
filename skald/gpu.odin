package skald

import "core:fmt"
import "core:hash"
import "core:math"
import "core:mem"
import "core:strconv"
import "core:strings"
import raster "raster"

// Backend-independent GPU preparation: the draw list becomes one array of
// instances (boxes and glyphs in paint order, drawn in a single instanced
// call), and new glyph masks are packed into one atlas texture. Backends
// (gpu_wgpu.odin today) only upload these and issue the draw.

// The atlases are ATLAS_SIZE texels wide, and their textures only as tall as
// their shelves reach (atlas_rows): ATLAS_MIN_ROWS at first, twice as tall
// each time they fill, up to ATLAS_SIZE (a whole image atlas is 16 MiB).
ATLAS_SIZE :: 2048
@(private)
ATLAS_MIN_ROWS :: 64

// What draws the window (`Config.gpu`, `--gpu low|high|off`). A machine whose
// GPU cannot start draws on the CPU, as with Off.
Gpu_Preference :: enum u8 {
	Low_Power,        // integrated GPU: already awake, enough for a UI, saves battery
	High_Performance, // discrete GPU when there is one; waking it can take seconds
	Off,              // the CPU: the same pixels, no GPU memory, more work per frame (a large window that animates)
}

// Clip that never cuts anything.
@(private)
NO_CLIP :: [4]f32{-1e9, -1e9, 1e9, 1e9}

@(private)
GPU_KIND_BOX :: u32(0)
@(private)
GPU_KIND_GLYPH :: u32(1)
@(private)
GPU_KIND_IMAGE :: u32(2)
@(private)
GPU_KIND_SHADOW :: u32(3)
@(private)
GPU_KIND_GRADIENT :: u32(4) // + raster.Gradient_Kind: 4 linear, 5 radial, 6 conic
@(private)
GPU_KIND_BORDER :: u32(7) // a box whose border sides differ in color or style
@(private)
GPU_KIND_LAYER :: u32(8) // a group's texture composited (opacity in fill.x, blend mode in has_border)
@(private)
GPU_KIND_FILTER :: u32(9) // one filter pass over a region (Filter_Pass in has_border)
@(private)
GPU_KIND_MIX :: u32(10) // a filtered backdrop drawn inside the rounded box `inner`
@(private)
GPU_KIND_POLYGON :: u32(11) // edges in the image atlas at stroke.xy (has_border: count << GPU_POLYGON_COUNT_SHIFT | GPU_POLYGON_EVENODD)
// The shader's mark of a transformed instance, on its kind: kinds stay below
// it.
@(private)
GPU_KIND_MOVED :: u32(256)
// Above the mark, vs_main puts the texel of the instance's first outer
// shaped clip (Gpu_State's link: 0 for none) on the kind.
@(private)
GPU_CLIP_LINK_SHIFT :: u32(9)

// Flags in an instance's has_border, by its kind.
@(private)
GPU_BOX_BORDER :: u32(1) // box: it has a border (an inner edge of its own)
@(private)
GPU_REPEAT_X :: u32(1) // image, gradient: its tile repeats along x
@(private)
GPU_REPEAT_Y :: u32(2)
@(private)
GPU_IMAGE_TILE :: u32(4) // image: a tile of a large one (image_tiles): its quad does not grow for an edge ramp
@(private)
GPU_REPEATING :: u32(4) // gradient: a repeating one
@(private)
GPU_SPACE_SHIFT :: u32(3) // gradient: its raster.Gradient_Space from this bit
@(private)
GPU_GLYPH_CONTRAST :: u32(1) // glyph: through the text contrast in stroke (raster.Text_Gamma)
@(private)
GPU_GLYPH_DEVICE :: u32(2) // glyph: in window px already (Draw_Glyph.device), drawn without the transform
@(private)
GPU_SHADOW_INSET :: u32(1)
@(private)
GPU_POLYGON_EVENODD :: u32(1) // polygon: the even-odd rule; its edge count above
@(private)
GPU_POLYGON_COUNT_SHIFT :: u32(1)
@(private)
GPU_FILTER_MIRROR :: u32(256) // filter: mirror at the box's edges; the Filter_Pass below it
// Border (GPU_KIND_BORDER): side k's raster.Line_Style in stroke.x times
// 2^(GPU_SIDE_STYLE_BITS * k).
@(private)
GPU_SIDE_STYLE_BITS :: u32(4)

// shaders/ui.wgsl reads the kinds and flags by the same names (less GPU_)
// and the enums below as numbers: the encodings must fit how it takes them
// apart (gpu_check_shader holds its constants to these values).
#assert(GPU_KIND_BOX < GPU_KIND_IMAGE && GPU_KIND_GLYPH < GPU_KIND_IMAGE) // fs_simple's: kinds up to GPU_KIND_IMAGE (instance_shader)
#assert(GPU_KIND_IMAGE < GPU_KIND_SHADOW && GPU_KIND_IMAGE < GPU_KIND_GRADIENT && GPU_KIND_IMAGE < GPU_KIND_BORDER)
#assert(GPU_KIND_GRADIENT + u32(max(raster.Gradient_Kind)) < GPU_KIND_BORDER)
#assert(GPU_REPEATING < 1 << GPU_SPACE_SHIFT)
#assert(GPU_KIND_POLYGON < GPU_KIND_MOVED && GPU_KIND_LAYER < GPU_KIND_MOVED && GPU_KIND_FILTER < GPU_KIND_MOVED && GPU_KIND_MIX < GPU_KIND_MOVED)
#assert(u32(max(Filter_Pass)) < GPU_FILTER_MIRROR)
#assert(len(raster.Line_Style) <= 1 << GPU_SIDE_STYLE_BITS)
#assert(u32(raster.Blend_Mode.Normal) == 0) // a layer's has_border 0: composited as it is
#assert(GPU_KIND_MOVED << 1 == 1 << GPU_CLIP_LINK_SHIFT && GPU_DATA_MAX <= 1 << (32 - GPU_CLIP_LINK_SHIFT)) // a link fits above the kind

// A polygon's edges take four texels each, laid over rows of this many texels
// in the image atlas (the shader reads texel i at origin + (i % row, i / row)):
// a shape of up to ATLAS_SIZE * POLYGON_ROW / 4 edges fits, and one that
// is shorter than a row takes one row.
@(private)
POLYGON_ROW :: 512

// Panics unless every constant shaders/ui.wgsl declares (`const NAME: T =
// V;`) is one the Odin side writes, with the same value: the GPU_ constants
// above less their prefix, DATA_ROW and POLYGON_ROW, the gradient kinds
// (KIND_LINEAR...), FILTER_ for each Filter_Pass, STYLE_ for each
// raster.Line_Style and BLEND_ for each raster.Blend_Mode; and unless each
// of those is there. Run where the CPU side of a renderer starts
// (gpu_cpu_init) in CHECKED builds.
@(private)
gpu_check_shader :: proc() {
	want := make(map[string]i64, context.temp_allocator)
	want["KIND_BOX"] = i64(GPU_KIND_BOX)
	want["KIND_GLYPH"] = i64(GPU_KIND_GLYPH)
	want["KIND_IMAGE"] = i64(GPU_KIND_IMAGE)
	want["KIND_SHADOW"] = i64(GPU_KIND_SHADOW)
	want["KIND_BORDER"] = i64(GPU_KIND_BORDER)
	want["KIND_LAYER"] = i64(GPU_KIND_LAYER)
	want["KIND_FILTER"] = i64(GPU_KIND_FILTER)
	want["KIND_MIX"] = i64(GPU_KIND_MIX)
	want["KIND_POLYGON"] = i64(GPU_KIND_POLYGON)
	want["KIND_MOVED"] = i64(GPU_KIND_MOVED)
	want["CLIP_LINK_SHIFT"] = i64(GPU_CLIP_LINK_SHIFT)
	want["BOX_BORDER"] = i64(GPU_BOX_BORDER)
	want["REPEAT_X"] = i64(GPU_REPEAT_X)
	want["REPEAT_Y"] = i64(GPU_REPEAT_Y)
	want["IMAGE_TILE"] = i64(GPU_IMAGE_TILE)
	want["REPEATING"] = i64(GPU_REPEATING)
	want["SPACE_SHIFT"] = i64(GPU_SPACE_SHIFT)
	want["GLYPH_CONTRAST"] = i64(GPU_GLYPH_CONTRAST)
	want["GLYPH_DEVICE"] = i64(GPU_GLYPH_DEVICE)
	want["SHADOW_INSET"] = i64(GPU_SHADOW_INSET)
	want["POLYGON_EVENODD"] = i64(GPU_POLYGON_EVENODD)
	want["POLYGON_COUNT_SHIFT"] = i64(GPU_POLYGON_COUNT_SHIFT)
	want["POLYGON_ROW"] = POLYGON_ROW
	want["POLYGON_PROBE_ALONG"] = raster.POLYGON_PROBE_ALONG
	want["POLYGON_PROBE_ACROSS"] = raster.POLYGON_PROBE_ACROSS
	want["FILTER_MIRROR"] = i64(GPU_FILTER_MIRROR)
	want["SIDE_STYLE_BITS"] = i64(GPU_SIDE_STYLE_BITS)
	want["DATA_ROW"] = GPU_DATA_ROW
	name :: proc(prefix: string, value: any) -> string {
		return strings.to_upper(fmt.tprintf("%s%v", prefix, value), context.temp_allocator)
	}
	for k in raster.Gradient_Kind do want[name("KIND_", k)] = i64(GPU_KIND_GRADIENT + u32(k))
	for p in Filter_Pass do want[name("FILTER_", p)] = i64(p)
	for c in raster.Gradient_Space do want[name("SPACE_", c)] = i64(c)
	for s in raster.Line_Style do want[name("STYLE_", s)] = i64(s)
	for m in raster.Blend_Mode do want[name("BLEND_", m)] = i64(m)
	text := UI_SHADER
	for line in strings.split_lines_iterator(&text) {
		decl := strings.trim_prefix(line, "const ")
		if len(decl) == len(line) do continue
		colon := strings.index_byte(decl, ':')
		eq := strings.index_byte(decl, '=')
		semi := strings.index_byte(decl, ';')
		fmt.assertf(0 < colon && colon < eq && eq < semi, "skald: ui.wgsl: a constant not as `const NAME: T = V;`: %q", line)
		key := decl[:colon]
		digits := strings.trim_right(strings.trim_space(decl[eq + 1:semi]), "ui")
		value, ok := strconv.parse_i64(digits)
		fmt.assertf(ok, "skald: ui.wgsl: %s is not a number: %q", key, digits)
		expected, known := want[key]
		fmt.assertf(known, "skald: ui.wgsl: %s is no value gpu.odin writes (or declared twice)", key)
		fmt.assertf(value == expected, "skald: ui.wgsl: %s is %d, gpu.odin's %d", key, value, expected)
		delete_key(&want, key)
	}
	for key in want do fmt.panicf("skald: ui.wgsl does not declare %s", key)
}

// A filter pass's work: a color matrix, a Gaussian along x or y (of the
// image, or of its alpha for a drop shadow, moved by the shadow's offset and
// then colored), the image over its shadow, luminance to alpha, or the
// image times a mask's alpha; for a large blur (raster.Blur_Plan) the first
// level of its pyramid from the image (or a shadow's, from the alpha moved),
// a level from the one below and the top brought back to the px (or a
// shadow's, colored).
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
	Down_First,
	Shadow_Down,
	Down,
	Up,
	Shadow_Up,
}

// A texture a step reads or draws into: the frame, the group (or mask)
// surface at nesting depth `index`, the backdrop copy, or scratch `index`.
// Only the frame covers the whole window: every other texture covers a box
// of it, its `region` in the frame's `regions` (x0, y0, x1, y1 in window
// px), whose corner is the texture's texel (0, 0): what is drawn in a group,
// the box a filter chain or a backdrop copy works in.
@(private)
Gpu_Ref :: struct {
	kind:   enum u8 {
		Frame,
		Layer,
		Backdrop,
		Scratch,
	},
	index:  u32,
	region: u32,
}

// A texture of its own for an image too large for the image atlas (with its
// mip column beside it when `mipped`, as an atlas slot has it).
@(private)
Gpu_Big_Image :: struct {
	key:    u64, // image_key
	image:  ^raster.Image,
	mipped: bool,
	part:   [4]int, // of a large image: these texels (x0, y0, x1, y1) of its mip level `level`, with the next level's (image_tiles.odin); {}: the image
	level:  int,
}

// Everything the backend needs to draw one frame: the instances, the steps
// that draw them, the boxes of the group surfaces, the uploads for the
// atlases and the images that get textures of their own, and the part of
// the frame they draw again (passes on the frame draw only within it).
@(private)
Gpu_Frame :: struct {
	instances:     [dynamic]Gpu_Instance,
	data:          [dynamic][4]u32, // the instances' states and the gradients' stops (GPU_DATA_ROW texels to a row of the data texture)
	ops:           [dynamic]Gpu_Op,
	regions:       [dynamic][4]u32,
	uploads:       [dynamic]Atlas_Upload,
	image_uploads: [dynamic]Image_Upload,
	image_patches: [dynamic]Image_Upload, // parts of images in the atlas changed in place, each written alone
	big:           [dynamic]Gpu_Big_Image,
	damage:        Damage,
}

// What draws a step: a fragment shader of ui.wgsl and how its result goes
// into the target. The pipeline of each is made when a frame first needs it
// (gpu_use): a driver takes a while to compile one it has not cached.
@(private)
Gpu_Shader :: enum u8 {
	Simple,  // fs_simple: boxes with a uniform border, glyphs, images
	Paint,   // fs_paint: those, and gradients, shadows and other borders
	Polygon, // fs_polygon
	Layer,   // fs_layer: a group's texture, or a filtered backdrop's
	Blend,   // fs_layer in a blend mode: it read the backdrop, its result is written as is
	Filter,  // fs_filter: written as is
	Present, // fs_layer for a surface whose format is not GPU_FORMAT
}

// The shader (of a .Draw step) that draws an instance.
@(private)
instance_shader :: proc(kind: u32) -> Gpu_Shader {
	if kind <= GPU_KIND_IMAGE do return .Simple
	return .Polygon if kind == GPU_KIND_POLYGON else .Paint
}

// A step of a frame:
// - Draw: instances first ..< first+count into the open pass, with the
//   image atlas bound as the images (`image` 0) or the frame's `big` image
//   `image` - 1, by `shader` (.Simple, .Paint or .Polygon);
// - Open: a pass on surface `dst`, cleared (`clear`) or as it is;
// - Close: the open pass ends;
// - Filter: a pass of its own: instance `first` draws `src` (and `aux`)
//   into `dst`, cleared;
// - Copy: surface `src` within `bounds` is copied to `dst`, the backdrop;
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
	image:         u32,
	shader:        Gpu_Shader,
	blend:         raster.Blend_Mode,
	bounds:        [4]u32, // x0, y0, x1, y1
	src, aux, dst: Gpu_Ref,
	clear:         bool,
}

// One quad. Layout matches the vertex attributes in shaders/ui.wgsl. Radii
// travel as f16 (x, y) pairs, one u32 per corner; u32 slots that hold floats
// for some kinds carry their bits. The clip, transform and shaped clip it is
// drawn under are its `state` in the frame's data (gpu_state), shared by
// every instance drawn under the same ones.
@(private)
Gpu_Instance :: struct {
	rect:        [4]f32, // x, y, w, h in local physical px (window px without a transform)
	radii:       [4]u32, // outer corner radii (tl, tr, br, bl), clamped; kinds 8, 9 (layer, filter): the window px of the corner of the texture read (`src`: x, y) and of the second one (`aux`, kind 8's backdrop: z, w)
	inner:       [4]f32, // box: inner (padding) edge; glyph: atlas x, y
	inner_radii: [4]u32, // box: inner radii; image, gradient, shadow: a rect's bits; kind 10 (mix): the window px of the corner of the texture read (x, y)
	fill:        [4]f32, // premultiplied; glyph: text color; gradient: opacity (x)
	stroke:      [4]f32, // premultiplied border color; kind 7: side styles (base 16), opacity; glyph: its raster.Text_Gamma
	params:      [4]u32, // kind 7: side colors (RGBA8); gradient: its stops in the data, their count, the first one's position and their span (bits); shadow: box radii
	kind:        u32,
	has_border:  u32,
	state:       u32, // the texel of its Gpu_State in the frame's data
}

// The data texture (RGBA32Uint) is this many texels wide, as tall as the
// frame's data needs (gpu_data_rows), at most ATLAS_SIZE rows: a frame with
// more data than that leaves out what does not fit.
@(private)
GPU_DATA_ROW :: ATLAS_SIZE
@(private)
GPU_DATA_MAX :: GPU_DATA_ROW * ATLAS_SIZE

// What an instance is drawn under, as the shader reads it from the frame's
// data (GPU_STATE_TEXELS texels): the clip (x0, y0, x1, y1 window px), the
// transform (local → window: a, b, c, d, then e, f), the transform's
// inverse (a, b, c, d, then e, f and the shaped clip's e, f; its linear
// part also measures the anti-aliasing ramp, raster.Ramp), the shaped
// clip's inverse (a, b, c, d), its rounded rect in its space (w < 0: none)
// and radii (clamped, packed), and the texel of the first of the shaped
// clips around it (x; 0: none). Each of those is GPU_OUTER_TEXELS: its
// inverse (a, b, c, d), its e, f and the next one's texel (w; 0: none), its
// rect and its radii. Inverted once here rather than for every vertex.
@(private)
GPU_STATE_TEXELS :: 9
@(private)
GPU_OUTER_TEXELS :: 4

// The states every frame starts with: none (window px, nothing clipped:
// what group composites and filter passes are drawn under) and everything
// clipped (what an instance takes when the data is full: it draws nothing).
@(private)
GPU_STATE_NONE :: u32(0)
@(private)
GPU_STATE_HIDDEN :: u32(GPU_STATE_TEXELS)

// A state, by the values it is made from.
@(private)
Gpu_State_Key :: struct {
	clip:   [4]f32,
	xf:     Affine,
	shaped: b32,
	shape:  Rect,
	radii:  raster.Radii,
	cxf:    Affine,
	outer:  []raster.Round_Clip,
}

@(private)
same_state_key :: proc(a, b: ^Gpu_State_Key) -> bool {
	if a.clip != b.clip || a.xf != b.xf || a.shaped != b.shaped || a.shape != b.shape || a.radii != b.radii || a.cxf != b.cxf || len(a.outer) != len(b.outer) do return false
	for o, k in a.outer do if o != b.outer[k] do return false
	return true
}

// Adds the state for `key` to `data`, returning its first texel.
@(private)
gpu_state :: proc(data: ^[dynamic][4]u32, key: Gpu_State_Key) -> u32 {
	// A singular transform maps every pixel far away (nothing is covered)
	// with no px per unit, as on the CPU.
	invert :: proc(m: Affine) -> Affine {
		inv, ok := raster.affine_invert(m)
		return inv if ok else raster.SINGULAR_INVERSE
	}
	at := u32(len(data))
	xf := key.xf
	inv := invert(xf)
	cinv := raster.IDENTITY
	shape := [4]f32{0, 0, -1, -1}
	radii: [4]u32
	outer: []raster.Round_Clip
	if key.shaped {
		cinv = invert(key.cxf)
		shape = {key.shape.x, key.shape.y, key.shape.w, key.shape.h}
		radii = pack_radii(key.radii)
		outer = key.outer
	}
	link := at + GPU_STATE_TEXELS if len(outer) > 0 else 0
	append(
		data,
		float_bits(key.clip),
		float_bits({xf.a, xf.b, xf.c, xf.d}),
		float_bits({xf.e, xf.f, 0, 0}),
		float_bits({inv.a, inv.b, inv.c, inv.d}),
		float_bits({inv.e, inv.f, cinv.e, cinv.f}),
		float_bits({cinv.a, cinv.b, cinv.c, cinv.d}),
		float_bits(shape),
		radii,
		{link, 0, 0, 0},
	)
	for o, n in outer {
		oinv := invert(o.xf)
		next := u32(len(data)) + GPU_OUTER_TEXELS if n + 1 < len(outer) else 0
		ob := float_bits({oinv.e, oinv.f, 0, 0})
		ob.w = next
		append(data, float_bits({oinv.a, oinv.b, oinv.c, oinv.d}), ob, float_bits({o.rect.x, o.rect.y, o.rect.w, o.rect.h}), pack_radii(o.radii))
	}
	return at
}

// The states made last in a frame: the clips and transforms in effect come
// back as the boxes inside one another are painted (a transformed box, then
// its parent's again), so most changes find theirs among these.
@(private)
GPU_RECENT_STATES :: 8

@(private)
Gpu_Recent_States :: struct {
	keys:   [GPU_RECENT_STATES]Gpu_State_Key,
	states: [GPU_RECENT_STATES]u32,
	count:  int,
	next:   int,
}

// The state for the clip `clip`, transform `xf` and shaped clip `c` (when
// `c.shaped`): one made for them recently (`recent`), else a new one;
// GPU_STATE_HIDDEN when the data has no room.
@(private)
gpu_state_of :: proc(data: ^[dynamic][4]u32, recent: ^Gpu_Recent_States, clip: [4]f32, xf: Affine, c: ^Draw_Clip) -> u32 {
	key := Gpu_State_Key{clip = clip, xf = xf}
	if c.shaped do key.shaped, key.shape, key.radii, key.cxf, key.outer = true, c.shape, c.radii, c.xf, c.outer
	for k in 0 ..< recent.count do if same_state_key(&recent.keys[k], &key) do return recent.states[k]
	if len(data) + GPU_STATE_TEXELS + GPU_OUTER_TEXELS * len(key.outer) > GPU_DATA_MAX do return GPU_STATE_HIDDEN
	s := gpu_state(data, key)
	recent.keys[recent.next], recent.states[recent.next] = key, s
	recent.next = (recent.next + 1) % GPU_RECENT_STATES
	recent.count = min(recent.count + 1, GPU_RECENT_STATES)
	return s
}

// The rows of the data texture `n` texels take.
@(private)
gpu_data_rows :: proc(n: int) -> u32 {
	return u32((n + GPU_DATA_ROW - 1) / GPU_DATA_ROW)
}

// Radii as the shader reads them: f16 x in the low half, y in the high (a
// radius past the largest half float, 65504, stays that: not infinity).
@(private)
pack_radii :: proc(r: raster.Radii) -> [4]u32 {
	half :: proc(v: f32) -> u32 {
		if v <= 0 do return 0 // most are; the conversion is not one instruction
		return u32(transmute(u16)f16(clamp(v, 0, 65504)))
	}
	out: [4]u32
	for c, k in r do out[k] = half(c.x) | half(c.y) << 16
	return out
}

@(private)
float_bits :: proc(v: [4]f32) -> [4]u32 {
	return transmute([4]u32)v
}

// A glyph mask to copy into the atlas before drawing.
@(private)
Atlas_Upload :: struct {
	x, y, w, h: i32,
	data:       []u8,
}

// An image (premultiplied RGBA8) to copy into the image atlas: `w` × `h`
// texels from `data`, `stride` to a row (0: `w`).
@(private)
Image_Upload :: struct {
	x, y, w, h: i32,
	data:       [][4]u8,
	stride:     i32,
}

// Shelf packer for glyph masks and for images; slots are keyed by the
// pixels' address, stable while the glyph cache or the image lives (a
// replaced image has new pixels, so it is uploaded again). The image atlas
// keeps the version uploaded of each image changed in place
// (raster.image_changed: its slot is the same), by slot; an image not in
// `versions` is there as it was made.
@(private)
Glyph_Atlas :: struct {
	x, y, row_h: i32,
	slots:       map[u64][2]i32,
	versions:    map[u64]u32,
	was_reset:   bool, // emptied since its texture was last fitted: what it held is uploaded again, so the texture may shrink
}

@(private)
atlas_reset :: proc(a: ^Glyph_Atlas) {
	a.x, a.y, a.row_h = 0, 0, 0
	clear(&a.slots)
	clear(&a.versions)
	a.was_reset = true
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

// The rows an atlas's texture needs for the slots placed so far: a power of
// two from ATLAS_MIN_ROWS that reaches the bottom of the last shelf, at most
// ATLAS_SIZE; 0 while nothing is placed. The packer lays its shelves out the
// same whatever the texture's height, so a slot never moves when it grows.
@(private)
atlas_rows :: proc(a: ^Glyph_Atlas) -> u32 {
	if a.x == 0 && a.y == 0 do return 0
	rows := i32(ATLAS_MIN_ROWS)
	for rows < a.y + a.row_h && rows < ATLAS_SIZE do rows *= 2
	return u32(rows)
}

// A part of an atlas written at once: `w` × `h` texels at x, y.
@(private)
Atlas_Region :: struct($T: typeid) {
	x, y, w, h: i32,
	data:       []T,
}

// A frame's uploads to an atlas (masks or images, texels of type `T`) as one
// region per shelf they are in, each written to the texture at once: the
// packer fills a shelf left to right, so the new slots of a shelf lie side
// by side, and the rectangle over them (as tall as the tallest) holds no
// other slot in use. What they leave of it is written clear. Temp-allocated.
@(private)
atlas_regions :: proc(uploads: []$U, $T: typeid) -> []Atlas_Region(T) {
	out := make([dynamic]Atlas_Region(T), 0, 4, context.temp_allocator)
	for start := 0; start < len(uploads); {
		first := uploads[start]
		end := start + 1
		x0, x1, h := first.x, first.x + first.w, first.h
		for end < len(uploads) && uploads[end].y == first.y {
			u := uploads[end]
			x0, x1, h = min(x0, u.x), max(x1, u.x + u.w), max(h, u.h)
			end += 1
		}
		if end == start + 1 {
			append(&out, Atlas_Region(T){x = first.x, y = first.y, w = first.w, h = first.h, data = first.data})
		} else {
			w := int(x1 - x0)
			data := make([]T, w * int(h), context.temp_allocator)
			for u in uploads[start:end] {
				uw := int(u.w)
				for row in 0 ..< int(u.h) do copy(data[row * w + int(u.x - x0):][:uw], u.data[row * uw:][:uw])
			}
			append(&out, Atlas_Region(T){x = x0, y = first.y, w = x1 - x0, h = h, data = data})
		}
		start = end
	}
	return out[:]
}

// An image's slot in the image atlas: a 64-bit hash of its pixels' address
// and serial (the address alone can come back for new pixels once the old
// are freed; every set of pixels made has a serial of its own,
// raster.next_image_version, kept while they change in place). A polygon's
// slot there (polygon_key) is odd, an image's even, so an image never takes
// a polygon's slot, whose texels are read as edges; the slot of an image
// with its mip column (IMAGE_MIPPED) has bit 1 set.
@(private)
image_key :: proc(img: ^raster.Image) -> u64 {
	if img.drawn != nil do return gpu_canvas_key(img)
	id := [2]u64{u64(uintptr(raw_data(img.pixels))), u64(img.serial)}
	return hash.fnv64a(mem.slice_to_bytes(id[:])) &~ 3
}

@(private)
IMAGE_MIPPED :: u64(2)

// The size of image `img`'s texels on the GPU: its pixels, with `mipped`
// its mip column beside them (raster.mip_level).
@(private)
image_texels :: proc(img: ^raster.Image, mipped: bool) -> [2]int {
	if !mipped do return {img.w, img.h}
	cw, ch := raster.mip_column(img.w, img.h)
	return {img.w + cw, max(img.h, ch)}
}

// The writes putting rect `r` (x0, y0, x1, y1, image px) of image `img` at
// x, y of a texture (atlas slot or texture of its own), and with `mipped`
// what it changes of the mip column beside it, into `out`. The whole image
// is two writes of whole rows each (its pixels, its mip column), at the
// same y: the image atlas's uploads of a shelf go to the texture as one.
@(private)
image_writes :: proc(out: ^[dynamic]Image_Upload, img: ^raster.Image, at: [2]i32, mipped: bool, r: [4]int) {
	if r[2] <= r[0] || r[3] <= r[1] do return
	append(out, Image_Upload{at.x + i32(r[0]), at.y + i32(r[1]), i32(r[2] - r[0]), i32(r[3] - r[1]), img.pixels[r[1] * img.w + r[0]:], i32(img.w)})
	if !mipped do return
	cw := (img.w + 1) / 2
	if r == {0, 0, img.w, img.h} {
		_, ch := raster.mip_column(img.w, img.h)
		append(out, Image_Upload{at.x + i32(img.w), at.y, i32(cw), i32(ch), img.mips, i32(cw)})
		return
	}
	q := r
	for l in 1 ..< raster.mip_levels(img.w, img.h) {
		q = {q[0] / 2, q[1] / 2, (q[2] + 1) / 2, (q[3] + 1) / 2}
		_, _, row := raster.mip_level(img.w, img.h, l)
		append(out, Image_Upload{at.x + i32(img.w + q[0]), at.y + i32(row + q[1]), i32(q[2] - q[0]), i32(q[3] - q[1]), img.mips[(row + q[1]) * cw + q[0]:], i32(cw)})
	}
}

// What of image `img`, copied to the GPU at version `have`, must be written
// again (x0, y0, x1, y1): what changed in place since, or all of it when the
// image's record of changes does not reach that far back.
@(private)
image_stale :: proc(img: ^raster.Image, have: u32) -> [4]int {
	r, ok := raster.image_changed_since(img, have)
	return r if ok else {0, 0, img.w, img.h}
}

// A polygon's slot in the image atlas, by its edges' texels.
@(private)
polygon_key :: proc(texels: [][4]u8) -> u64 {
	return hash.fnv64a(mem.slice_to_bytes(texels)) | 1
}

// Images up to this many px a side are packed into the image atlas (a
// frame of many small icons and avatars stays one instanced draw); a larger
// one, or one the atlas has no room for, gets a texture of its own, so
// neither a few photos nor many pictures can fill the atlas and make the
// frame reset it (uploading everything again) every time.
@(private)
ATLAS_IMAGE_SIDE :: 256

// The frame's `big` image `key`, added when it is the first use: its number
// for `Gpu_Op.image` (one more than its place).
@(private)
big_image :: proc(big: ^[dynamic]Gpu_Big_Image, key: u64, img: ^raster.Image, mipped: bool) -> u32 {
	for b, k in big do if b.key == key do return u32(k + 1)
	append(big, Gpu_Big_Image{key = key, image = img, mipped = mipped})
	return u32(len(big))
}

// Converts a draw list into instances, the steps that draw them (`ops`) and
// the atlas uploads they need. If an atlas fills up both are reset once and
// the whole frame is rebuilt; glyphs and polygons that still do not fit are
// left out (images never are: see ATLAS_IMAGE_SIDE), so the steps are always
// whole: balanced passes ending with the composite of the frame
// (`validate_ops`).
// Unless `damage` is full, only the commands that reach into it (`info`,
// draw_info) are drawn, over the frame as the last one left it, and the
// damage is cleared to the background first; with no damage the frame stays.
// The last instance composites a whole `size` frame drawn offscreen.
@(private)
build_instances :: proc(draw: []Draw_Cmd, info: []Draw_Info, damage: Damage, atlas, images: ^Glyph_Atlas, f: ^Gpu_Frame, size: [2]u32) {
	f.damage = damage
	for attempt in 0 ..< 2 {
		clear(&f.instances)
		clear(&f.data)
		clear(&f.ops)
		clear(&f.regions)
		clear(&f.uploads)
		clear(&f.image_uploads)
		clear(&f.image_patches)
		clear(&f.big)
		if attempt == 1 {
			atlas_reset(atlas)
			atlas_reset(images)
		}
		if build_pass(draw, info, &f.damage, atlas, images, f, size, attempt == 1) do return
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

// The quad compositing a group's texture within `r` (window px), whose
// corner is at `origin` (window px); a blend mode reads the backdrop copy,
// whose corner is at `backdrop`.
@(private)
layer_instance :: proc(r: Rect, origin: [2]u32, opacity: f32, blend: raster.Blend_Mode, backdrop: [2]u32 = {}) -> Gpu_Instance {
	return Gpu_Instance {
		rect = {r.x, r.y, r.w, r.h},
		radii = {origin.x, origin.y, backdrop.x, backdrop.y},
		fill = {opacity, 0, 0, 0},
		kind = GPU_KIND_LAYER,
		has_border = u32(blend),
		state = GPU_STATE_NONE,
	}
}

// Where (window px) the texture `r` has its corner.
@(private)
origin_of :: proc(regions: [][4]u32, r: Gpu_Ref) -> [2]u32 {
	return {regions[r.region][0], regions[r.region][1]}
}

// Gives surface `region` the box of `bounds` (what was drawn in it) within
// the frame; it stays one px when nothing was.
@(private)
set_region :: proc(regions: [][4]u32, region: u32, bounds, frame: Rect) {
	b := intersect(bounds, frame)
	if b.w <= 0 || b.h <= 0 do return
	regions[region] = {u32(math.floor(b.x)), u32(math.floor(b.y)), u32(math.ceil(b.x + b.w)), u32(math.ceil(b.y + b.h))}
}

// A new region of the frame: `box` (x0, y0, x1, y1, window px).
@(private)
box_region :: proc(fr: ^Gpu_Frame, box: [4]u32) -> u32 {
	append(&fr.regions, box)
	return u32(len(fr.regions) - 1)
}

// Filter passes running `f` on `src` over the window pixels of `region`'s
// box: outside it the image is transparent, or (`mirror_edges`, a backdrop)
// its reflection. The scratch textures they draw into cover that box.
// Returns the texture with the result.
@(private)
filter_chain :: proc(f: ^raster.Filters, src: Gpu_Ref, region: u32, mirror_edges: bool, fr: ^Gpu_Frame) -> Gpu_Ref {
	box := fr.regions[region]
	cur := src
	for op in f.ops[:f.count] {
		taken := scratch_taken(cur)
		switch op.kind {
		case .Blur:
			w, h := int(box[2] - box[0]), int(box[3] - box[1])
			sigma := raster.mirrored_sigma(op.amount, w, h) if mirror_edges else op.amount
			plan := raster.blur_plan(sigma, w, h)
			if plan.levels > 0 {
				cur, _ = blur_pyramid(fr, box, region, mirror_edges, plan, cur, {}, &taken)
				break
			}
			tmp, dst := pick_scratch(&taken, region), pick_scratch(&taken, region)
			filter_pass(fr, box, mirror_edges, .Blur_X, cur, cur, tmp, {stroke = {sigma, 0, 0, 0}})
			filter_pass(fr, box, mirror_edges, .Blur_Y, tmp, tmp, dst, {stroke = {sigma, 0, 0, 0}})
			cur = dst
		case .Drop_Shadow:
			// The shadow of the image's alpha moved and blurred, with
			// transparency past the box (raster.filter_buffer), also in a
			// backdrop: only blurs mirror its edges.
			shift := [2]f32{math.round(op.offset.x), math.round(op.offset.y)}
			color := raster.premultiply(op.color, 1)
			plan := raster.blur_plan(op.amount, int(box[2] - box[0]), int(box[3] - box[1]))
			if plan.levels > 0 {
				shadow, spare := blur_pyramid(fr, box, region, false, plan, cur, {on = true, shift = shift, color = color}, &taken)
				filter_pass(fr, box, mirror_edges, .Over, cur, shadow, spare, {})
				cur = spare
				break
			}
			t1, t2, dst := pick_scratch(&taken, region), pick_scratch(&taken, region), pick_scratch(&taken, region)
			// Each pass moves along its axis: what the other moves out of the
			// box still blurs into it.
			filter_pass(fr, box, false, .Shadow_X, cur, cur, t1, {stroke = {op.amount, shift.x, 0, 0}})
			filter_pass(fr, box, false, .Shadow_Y, t1, t1, t2, {stroke = {op.amount, 0, shift.y, 0}, fill = color})
			filter_pass(fr, box, mirror_edges, .Over, cur, t2, dst, {})
			cur = dst
		case .Brightness, .Contrast, .Grayscale, .Hue_Rotate, .Invert, .Opacity, .Saturate, .Sepia:
			m, alpha := raster.color_matrix(op)
			dst := pick_scratch(&taken, region)
			filter_pass(fr, box, mirror_edges, .Color, cur, cur, dst, {fill = m[0], stroke = m[1], inner = m[2], inner_radii = float_bits({alpha, 0, 0, 0})})
			cur = dst
		case .Luminance_To_Alpha:
			dst := pick_scratch(&taken, region)
			filter_pass(fr, box, mirror_edges, .Luminance, cur, cur, dst, {})
			cur = dst
		}
	}
	return cur
}

// A drop shadow's blur: the alpha moved by `shift` (whole px) and colored.
@(private)
Pyramid_Shadow :: struct {
	on:    bool,
	shift: [2]f32,
	color: [4]f32,
}

// A large blur of `cur` over `box` (`region`'s) by plan `p`, as
// raster.blur_pyramid: level 1 from the image (read past the box as the
// blur reads it), each level from the one below in a texture of its own
// size (a region from 0, 0 in its texels), the top's Gaussian along x and
// y, then the top bilinearly back to the box's px; with `shadow.on`, a drop
// shadow's. Returns the result and a scratch texture that
// was used and is free again (for the shadow's composite). Takes three
// scratch textures besides `cur`.
@(private)
blur_pyramid :: proc(fr: ^Gpu_Frame, box: [4]u32, region: u32, mirror_edges: bool, p: raster.Blur_Plan, cur: Gpu_Ref, shadow: Pyramid_Shadow, taken: ^bit_set[0 ..< 4]) -> (result, spare: Gpu_Ref) {
	is_shadow := shadow.on
	a, b := pick_scratch(taken, region), pick_scratch(taken, region)
	level := box_region(fr, {0, 0, u32(p.size[1].x), u32(p.size[1].y)})
	a.region = level
	// inner.xy: the window px of the first one level 1 reads.
	first := [2]f32{f32(box[0]) + f32(p.first.x) - shadow.shift.x, f32(box[1]) + f32(p.first.y) - shadow.shift.y}
	filter_pass(fr, box, mirror_edges, .Shadow_Down if is_shadow else .Down_First, cur, cur, a, {inner = {first.x, first.y, 0, 0}}, area = fr.regions[level])
	for l in 2 ..= p.levels {
		level = box_region(fr, {0, 0, u32(p.size[l].x), u32(p.size[l].y)})
		b.region = level
		filter_pass(fr, fr.regions[level], false, .Down, a, a, b, {})
		a, b = b, a
	}
	top := fr.regions[level]
	b.region = level
	filter_pass(fr, top, false, .Blur_X, a, a, b, {stroke = {p.sigma, 0, 0, 0}})
	filter_pass(fr, top, false, .Blur_Y, b, b, a, {stroke = {p.sigma, 0, 0, 0}})
	// inner.zw: 2^levels and the offset of a px's position in the top's
	// texels (raster.blur_pyramid's `step` and `off`).
	step := f32(int(1) << uint(p.levels))
	result = pick_scratch(taken, region)
	filter_pass(fr, box, false, .Shadow_Up if is_shadow else .Up, a, a, result, {inner = {0, 0, step, step * (math.ceil(3 * p.sigma) + 1)}, fill = shadow.color})
	b.region = region
	return result, b
}

// The scratch textures `cur` occupies (none when it is not one).
@(private)
scratch_taken :: proc(cur: Gpu_Ref) -> bit_set[0 ..< 4] {
	if cur.kind == .Scratch do return {int(cur.index)}
	return {}
}

// A scratch texture not yet taken (four cover any pass's needs), covering
// `region`.
@(private)
pick_scratch :: proc(taken: ^bit_set[0 ..< 4], region: u32) -> Gpu_Ref {
	for i in 0 ..< 4 do if i not_in taken^ {
		taken^ += {i}
		return {kind = .Scratch, index = u32(i), region = region}
	}
	return {kind = .Scratch, region = region}
}

// One filter pass over `box` (or over `area` where it differs: a pyramid's
// first level, drawn in its own texels while it reads the box): instance
// `inst` (its pass and box filled in, drawn in window px) draws `src` and
// `aux` into `dst`.
@(private)
filter_pass :: proc(fr: ^Gpu_Frame, box: [4]u32, mirror_edges: bool, p: Filter_Pass, src, aux, dst: Gpu_Ref, inst: Gpu_Instance, area: Maybe([4]u32) = nil) {
	i := inst
	r := area.? or_else box
	i.rect = {f32(r[0]), f32(r[1]), f32(r[2] - r[0]), f32(r[3] - r[1])}
	i.kind = GPU_KIND_FILTER
	i.state = GPU_STATE_NONE
	so, ao := origin_of(fr.regions[:], src), origin_of(fr.regions[:], aux)
	i.radii = {so.x, so.y, ao.x, ao.y}
	i.has_border = u32(p) | (GPU_FILTER_MIRROR if mirror_edges else 0)
	i.params = float_bits({f32(box[0]), f32(box[1]), f32(box[2]), f32(box[3])})
	append(&fr.ops, Gpu_Op{kind = .Filter, first = len(fr.instances), src = src, aux = aux, dst = dst})
	append(&fr.instances, i)
}

@(private)
build_pass :: proc(draw: []Draw_Cmd, info: []Draw_Info, damage: ^Damage, atlas, images: ^Glyph_Atlas, fr: ^Gpu_Frame, size: [2]u32, last: bool) -> bool {
	out, ops := &fr.instances, &fr.ops
	uploads, image_uploads := &fr.uploads, &fr.image_uploads
	clip := NO_CLIP
	xf := raster.IDENTITY
	shaped: Draw_Clip // the shaped clip in effect, when `shaped.shaped`
	// Every instance is drawn under the clip, transform and shaped clip in
	// effect (`state`, looked up again once they change: `restate`); a
	// group's composite and a filter pass in window px, unclipped.
	none := Gpu_State_Key{clip = NO_CLIP, xf = raster.IDENTITY}
	gpu_state(&fr.data, none)
	gpu_state(&fr.data, {xf = raster.IDENTITY})
	recent := Gpu_Recent_States{count = 1, next = 1}
	recent.keys[0] = none
	state, restate := GPU_STATE_NONE, false
	stamp :: proc(out: []Gpu_Instance, state: u32) {
		for &inst in out do if inst.kind != GPU_KIND_LAYER && inst.kind != GPU_KIND_FILTER do inst.state = state
	}
	// Instances since the last step become one draw, or several: polygons
	// have a shader of their own, all others share one.
	flush :: proc(ops: ^[dynamic]Gpu_Op, out: ^[dynamic]Gpu_Instance, run: ^int, image: u32 = 0) {
		for run^ < len(out) {
			op := Gpu_Op{kind = .Draw, first = run^, image = image, shader = instance_shader(out[run^].kind)}
			for inst in out[run^:] {
				shader := instance_shader(inst.kind)
				if (shader == .Polygon) != (op.shader == .Polygon) do break
				op.shader = max(op.shader, shader)
				op.count += 1
			}
			append(ops, op)
			run^ += op.count
		}
	}
	Open_Group :: struct {
		group:       Draw_Group,
		bounds:      Rect, // what was drawn in it, window px
		content:     Gpu_Ref,
		mask:        Gpu_Ref,
		masked:      bool,
		mask_bounds: Rect, // what was drawn in its mask
		clip:        [4]f32, // the clip it began in (a filtered group's result is cut by it)...
		shaped:      Draw_Clip, // ...and its shape
	}
	groups := make([dynamic]Open_Group, context.temp_allocator)
	// What is drawn grows the open group's bounds (its mask's, once open).
	grow :: proc(groups: []Open_Group, r: Rect) {
		if len(groups) == 0 || r.w <= 0 || r.h <= 0 do return
		top := &groups[len(groups) - 1]
		b := &top.mask_bounds if top.masked else &top.bounds
		b^ = r if b.w <= 0 else union_rect(b^, r)
	}
	frame := Rect{0, 0, f32(size.x), f32(size.y)}
	partial := !damage.full
	if partial && damage.count == 0 {
		append(out, layer_instance(frame, {}, 1, .Normal))
		return true
	}
	// Surfaces drawn into: the frame, then a group's (or mask's) per depth.
	surfaces := make([dynamic]Gpu_Ref, context.temp_allocator)
	append(&surfaces, Gpu_Ref{kind = .Frame})
	append(&fr.regions, [4]u32{0, 0, size.x, size.y})
	append(ops, Gpu_Op{kind = .Open, dst = {kind = .Frame}, clear = !partial})
	// Damage starts again from the background (the frame's clear color).
	if partial do for r in damage.rects[:damage.count] {
		append(out, Gpu_Instance {
			rect = {r.x, r.y, r.w, r.h},
			inner = {r.x, r.y, r.w, r.h},
			fill = {1, 1, 1, 1},
			kind = GPU_KIND_BOX,
			state = GPU_STATE_NONE,
		})
	}
	push_surface :: proc(surfaces: ^[dynamic]Gpu_Ref, ops: ^[dynamic]Gpu_Op, regions: ^[dynamic][4]u32) -> Gpu_Ref {
		append(regions, [4]u32{0, 0, 1, 1})
		r := Gpu_Ref{kind = .Layer, index = u32(len(surfaces)), region = u32(len(regions) - 1)}
		append(surfaces, r)
		append(ops, Gpu_Op{kind = .Close}, Gpu_Op{kind = .Open, dst = r, clear = true})
		return r
	}
	run := 0
	for i := 0; i < len(draw); i += 1 {
		cmd := &draw[i]
		if partial {
			// What cannot reach the damage is left out: a group as a whole,
			// going on past its end with the clip and transform in effect there.
			#partial switch _ in cmd {
			case Draw_Clip, Draw_Transform, Draw_Mask, Draw_Group_End:
			case Draw_Group:
				if damage_hits(damage, info[i].bounds) do break
				i = int(info[i].end)
				clip, shaped = NO_CLIP, {}
				if at := info[i].clip; at >= 0 do clip, shaped = clip_of(draw[at].(Draw_Clip))
				xf = raster.IDENTITY
				if at := info[i].xf; at >= 0 do xf = draw[at].(Draw_Transform).m
				restate = true
				continue
			case:
				if !damage_hits(damage, info[i].bounds) do continue
			}
		}
		from := len(out)
		defer if len(out) > from {
			if restate do state = gpu_state_of(&fr.data, &recent, clip, xf, &shaped)
			restate = false
			stamp(out[from:], state)
		}
		if len(groups) > 0 do grow(groups[:], cmd_bounds(cmd^, xf, Rect{clip.x, clip.y, clip.z - clip.x, clip.w - clip.y}))
		switch &d in cmd {
		case Draw_Group:
			flush(ops, out, &run)
			append(&groups, Open_Group{group = d, content = push_surface(&surfaces, ops, &fr.regions), clip = clip, shaped = shaped})
			// A blur on a smaller copy is laid out from the group's box: from
			// the whole one when a partial frame draws less of it too.
			if d.filters != nil && raster.filters_resample(d.filters) > 0 do groups[len(groups) - 1].bounds = info[i].box
		case Draw_Mask:
			flush(ops, out, &run)
			top := &groups[len(groups) - 1]
			top.mask, top.masked = push_surface(&surfaces, ops, &fr.regions), true
		case Draw_Group_End:
			flush(ops, out, &run)
			append(ops, Gpu_Op{kind = .Close})
			g := pop(&groups)
			if g.masked do pop(&surfaces)
			pop(&surfaces)
			set_region(fr.regions[:], g.content.region, g.bounds, frame)
			if g.masked do set_region(fr.regions[:], g.mask.region, g.mask_bounds, frame)
			under := surfaces[len(surfaces) - 1]
			b := g.bounds
			if g.group.filters != nil && b.w > 0 {
				// What the filters spread past the clip the group was drawn
				// in is cut by it (raster.clip_region).
				cut := intersect(frame, Rect{g.clip.x, g.clip.y, g.clip.z - g.clip.x, g.clip.w - g.clip.y})
				b = reached(b, raster.filter_reach(g.group.filters), cut)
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
			// The box the filters, the mask and the backdrop copy work in.
			region := box_region(fr, box) if g.group.filters != nil || g.masked || g.group.blend != .Normal else 0
			if g.group.filters != nil do cur = filter_chain(g.group.filters, cur, region, false, fr)
			if g.masked {
				taken := scratch_taken(cur)
				dst := pick_scratch(&taken, region)
				filter_pass(fr, box, false, .Mask, cur, g.mask, dst, {})
				cur = dst
			}
			if g.group.blend != .Normal do append(ops, Gpu_Op{kind = .Copy, src = under, dst = {kind = .Backdrop, region = region}, bounds = box})
			append(ops, Gpu_Op{kind = .Open, dst = under}, Gpu_Op{kind = .Composite, first = len(out), src = cur, blend = g.group.blend})
			layer := layer_instance({x0, y0, x1 - x0, y1 - y0}, origin_of(fr.regions[:], cur), g.group.opacity, g.group.blend, {box[0], box[1]})
			if g.group.filters != nil && g.shaped.shaped {
				// ...and by the clip's shape (the content is cut by it
				// already: only a filtered result, which spreads, is cut again).
				layer.state = gpu_state_of(&fr.data, &recent, NO_CLIP, raster.IDENTITY, &g.shaped)
			}
			append(out, layer)
			run = len(out)
			grow(groups[:], Rect{x0, y0, x1 - x0, y1 - y0})
		case Draw_Backdrop:
			// The filters run over the box's bounds under the transform,
			// within the clip and the frame, exactly as
			// raster.filter_backdrop's (the blur mirrors its edges there).
			b := intersect(intersect(xf_bounds(xf, d.rect), Rect{clip.x, clip.y, clip.z - clip.x, clip.w - clip.y}), frame)
			if b.w <= 0 || b.h <= 0 || d.filters == nil do continue
			flush(ops, out, &run)
			box := [4]u32{u32(math.floor(b.x)), u32(math.floor(b.y)), u32(math.ceil(b.x + b.w)), u32(math.ceil(b.y + b.h))}
			// What is under the box's group, filtered, drawn into the group.
			region := box_region(fr, box)
			backdrop := Gpu_Ref{kind = .Backdrop, region = region}
			append(ops, Gpu_Op{kind = .Close}, Gpu_Op{kind = .Copy, src = surfaces[len(surfaces) - 2], dst = backdrop, bounds = box})
			src := filter_chain(d.filters, backdrop, region, true, fr)
			append(ops, Gpu_Op{kind = .Open, dst = surfaces[len(surfaces) - 1]}, Gpu_Op{kind = .Composite, first = len(out), src = src})
			so := origin_of(fr.regions[:], src)
			append(out, Gpu_Instance {
				rect = {d.rect.x, d.rect.y, d.rect.w, d.rect.h},
				radii = pack_radii(d.radii),
				inner = {d.rect.x, d.rect.y, d.rect.w, d.rect.h},
				inner_radii = {so.x, so.y, 0, 0},
				fill = {1, 0, 0, 0},
				kind = GPU_KIND_MIX,
			})
			run = len(out)
		case Draw_Polygon:
			n := len(d.edges)
			if n < 2 || d.opacity <= 0 || d.color[3] == 0 do continue
			// Its edges (x0 y0 x1 y1) as float bits, one per texel, an image
			// keyed by its contents, POLYGON_ROW texels to a row. They are
			// relative to the shape's bounds and rounded to 1/64 of a window
			// px or finer (a power of two over the transform's stretch: a
			// shape scaled up 5 times keeps its edges within 1/64 px, and one
			// whose scale animates keeps its texels until the scale doubles),
			// so a shape that only moved (scrolled) keeps its place instead of
			// taking a new slot every frame. One too long for the atlas is
			// left out at once, instead of resetting both atlases to find that
			// out.
			rows := (4 * n + POLYGON_ROW - 1) / POLYGON_ROW
			if rows > ATLAS_SIZE do continue
			row_w := min(4 * n, POLYGON_ROW)
			b := raster.edges_bounds(d.edges)
			texels := make([][4]u8, row_w * rows, context.temp_allocator)
			grid := f32(64)
			for s := raster.affine_stretch(xf); grid < 1 << 20 && grid < 64 * s; grid *= 2 {}
			for e, k in d.edges {
				rel := e - {b.x, b.y, b.x, b.y}
				for v, j in rel do texels[4 * k + j] = transmute([4]u8)(math.round(v * grid) / grid)
			}
			key := polygon_key(texels)
			slot, placed := images.slots[key]
			if !placed {
				pos, ok := atlas_place(images, i32(row_w), i32(rows))
				if !ok {
					if last do continue
					return false
				}
				images.slots[key] = pos
				slot = pos
				append(image_uploads, Image_Upload{pos.x, pos.y, i32(row_w), i32(rows), texels, 0})
			}
			append(out, Gpu_Instance {
				rect = {b.x - 1, b.y - 1, b.w + 2, b.h + 2},
				fill = raster.premultiply(d.color, d.opacity),
				stroke = {f32(slot.x), f32(slot.y), b.x, b.y},
				kind = GPU_KIND_POLYGON,
				has_border = u32(n) << GPU_POLYGON_COUNT_SHIFT | (GPU_POLYGON_EVENODD if d.evenodd else 0),
			})
		case Draw_Transform:
			xf = d.m
			restate = true
		case Draw_Clip:
			clip, shaped = clip_of(d)
			restate = true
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
				kind = GPU_KIND_BOX,
				has_border = GPU_BOX_BORDER if has_border else 0,
			}
			if has_border && !raster.uniform_border(box) {
				inst.kind = GPU_KIND_BORDER
				styles: f32
				for st, k in d.border_styles do styles += f32(u8(st)) * f32(u32(1) << (GPU_SIDE_STYLE_BITS * u32(k)))
				inst.stroke = {styles, clamp(d.opacity, 0, 1), 0, 0}
				for c, k in d.border_colors do inst.params[k] = u32(c[0]) | u32(c[1]) << 8 | u32(c[2]) << 16 | u32(c[3]) << 24
			}
			append(out, inst)
		case Draw_Glyph:
			// A mask larger than the atlas never fits: skip it at once
			// instead of resetting both atlases to find that out.
			if d.w > ATLAS_SIZE || d.h > ATLAS_SIZE do continue
			key := u64(uintptr(raw_data(d.alpha)))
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
			g: raster.Text_Gamma
			if !d.blurred do g = raster.text_gamma_of(raster.text_level(d.color))
			append(out, Gpu_Instance {
				rect = {f32(d.x), f32(d.y), f32(d.w), f32(d.h)},
				inner = {f32(slot.x), f32(slot.y), 0, 0},
				fill = raster.premultiply(d.color, d.opacity),
				stroke = {g.src, g.lin_src, g.lin_dst, g.contrast},
				kind = GPU_KIND_GLYPH,
				has_border = (0 if d.blurred else GPU_GLYPH_CONTRAST) | (GPU_GLYPH_DEVICE if d.device else 0),
			})
		case Draw_Image:
			img := d.image
			if img.w == 0 || d.opacity <= 0 do continue
			// The quad: dest within mask (the mask on repeated axes), out to
			// whole pixels for the edges' ramp.
			db := d.dest
			repeats := d.repeat
			defer d.repeat = repeats // (the next frame compares the command as it was painted)
			if image_large(img) { // (one tile that covers it all is no pattern, and may be drawn from its sharpest level)
				if d.dest.x <= d.mask.x + 0.01 && d.dest.x + d.dest.w >= d.mask.x + d.mask.w - 0.01 do d.repeat.x = false
				if d.dest.y <= d.mask.y + 0.01 && d.dest.y + d.dest.h >= d.mask.y + d.mask.h - 0.01 do d.repeat.y = false
			}
			if d.repeat.x do db.x, db.w = d.mask.x, d.mask.w
			if d.repeat.y do db.y, db.h = d.mask.y, d.mask.h
			x0, y0 := math.floor(max(db.x, d.mask.x)), math.floor(max(db.y, d.mask.y))
			x1 := math.ceil(min(db.x + db.w, d.mask.x + d.mask.w))
			y1 := math.ceil(min(db.y + db.h, d.mask.y + d.mask.h))
			if x1 <= x0 || y1 <= y0 do continue
			sub := d.src if d.src.w > 0 && d.src.h > 0 else Rect{0, 0, f32(img.w), f32(img.h)}
			// Drawn smaller, it is sampled from its mip chain too, beside it
			// in a slot (or texture) of its own (raster.image_lod, as the CPU).
			lod := raster.image_lod(img, raster.Rect(d.dest), raster.Rect(sub), xf)
			mipped := lod > 0
			if image_large(img) {
				if len(img.pixels) < img.w * img.h do continue
				flush(ops, out, &run)
				// (A filter reads what lies around: more of it than shows.)
				view := intersect(frame, {clip.x, clip.y, clip.z - clip.x, clip.w - clip.y})
				if len(groups) > 0 do view = {view.x - 512, view.y - 512, view.w + 1024, view.h + 1024}
				raster.image_mips(img)
				image_tiles(fr, &d, {
					rect = {x0, y0, x1 - x0, y1 - y0},
					radii = pack_radii(d.radii),
					inner = {d.mask.x, d.mask.y, d.mask.w, d.mask.h},
					inner_radii = float_bits({d.dest.x, d.dest.y, d.dest.w, d.dest.h}),
					fill = {0, 0, 0, clamp(d.opacity, 0, 1)},
					kind = GPU_KIND_IMAGE,
					has_border = (GPU_REPEAT_X if d.repeat.x else 0) | (GPU_REPEAT_Y if d.repeat.y else 0),
				}, sub, lod, xf, view, flush, &run)
				continue
			}
			key := image_key(img) | (IMAGE_MIPPED if mipped else 0)
			size := image_texels(img, mipped)
			slot, placed := images.slots[key]
			big := u32(0)
			if placed {
				// Changed in place since it was uploaded: what changed goes
				// to its slot again.
				have, known := images.versions[key]
				if !known do have = img.serial
				if have != img.version {
					image_writes(&fr.image_patches, img, slot, mipped, image_stale(img, have))
					images.versions[key] = img.version
				}
			} else {
				fits := max(size.x, size.y) <= ATLAS_IMAGE_SIDE && img.drawn == nil
				if fits {
					pos: [2]i32
					pos, fits = atlas_place(images, i32(size.x), i32(size.y))
					if fits {
						images.slots[key] = pos
						slot = pos
						image_writes(image_uploads, img, pos, mipped, {0, 0, img.w, img.h})
						if img.version != img.serial do images.versions[key] = img.version
					}
				}
				if !fits do big = big_image(&fr.big, key, img, mipped)
			}
			o := clamp(d.opacity, 0, 1)
			// An image with a texture of its own is drawn by itself, with that
			// texture bound as the images.
			if big != 0 do flush(ops, out, &run)
			append(out, Gpu_Instance {
				rect = {x0, y0, x1 - x0, y1 - y0},
				radii = pack_radii(d.radii),
				inner = {d.mask.x, d.mask.y, d.mask.w, d.mask.h},
				inner_radii = float_bits({d.dest.x, d.dest.y, d.dest.w, d.dest.h}),
				fill = {lod, 0, 0, o},
				stroke = {f32(slot.x), f32(slot.y), f32(img.w), f32(img.h)},
				kind = GPU_KIND_IMAGE,
				has_border = (GPU_REPEAT_X if d.repeat.x else 0) | (GPU_REPEAT_Y if d.repeat.y else 0),
				params = float_bits({sub.x, sub.y, sub.w, sub.h}),
			})
			if big != 0 do flush(ops, out, &run, big)
		case Draw_Gradient:
			// One instance; its stops go to the frame's data: their colors,
			// then their positions, four to a texel.
			n := len(d.stops)
			if n < 2 || d.opacity <= 0 || d.tile.w <= 0 || d.tile.h <= 0 do continue
			texels := n + (n + 3) / 4
			if len(fr.data) + texels > GPU_DATA_MAX do continue
			first, period := d.stops[0].pos, d.stops[n - 1].pos - d.stops[0].pos
			repeating := d.repeating && period > 1e-6
			at := len(fr.data)
			for s in d.stops do append(&fr.data, float_bits(s.color))
			resize(&fr.data, at + texels)
			for s, k in d.stops do fr.data[at + n + k / 4][k % 4] = transmute(u32)s.pos
			append(out, Gpu_Instance {
				rect = {d.area.x, d.area.y, d.area.w, d.area.h},
				radii = pack_radii(d.radii),
				inner = d.geom,
				inner_radii = float_bits({d.tile.x, d.tile.y, d.tile.w, d.tile.h}),
				fill = {d.opacity, 0, 0, 0},
				kind = GPU_KIND_GRADIENT + u32(d.kind),
				has_border = (GPU_REPEAT_X if d.repeat.x else 0) | (GPU_REPEAT_Y if d.repeat.y else 0) | (GPU_REPEATING if repeating else 0) | u32(d.space) << GPU_SPACE_SHIFT,
				params = {u32(at), u32(n), transmute(u32)first, transmute(u32)period},
			})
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
				radii = pack_radii(d.radii),
				inner = {d.shape.x, d.shape.y, d.shape.w, d.shape.h},
				inner_radii = float_bits({d.box.x, d.box.y, d.box.w, d.box.h}),
				fill = raster.premultiply(d.color, d.opacity),
				stroke = {d.sigma, 0, 0, 0},
				kind = GPU_KIND_SHADOW,
				has_border = GPU_SHADOW_INSET if d.inset else 0,
				params = pack_radii(d.box_radii),
			})
		}
	}
	flush(ops, out, &run)
	append(ops, Gpu_Op{kind = .Close})
	append(out, layer_instance(frame, {}, 1, .Normal))
	return true
}

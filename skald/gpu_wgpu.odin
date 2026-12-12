package skald

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:time"
import raster "raster"
import "vendor:wgpu"

// wgpu backend: draws the instances from gpu.odin with one pipeline, in one
// instanced draw per run between groups. A group draws into an offscreen
// texture of its nesting depth, as large as the part of the window it draws
// in, then one quad composites it onto the target under it. Targets a window
// surface or an offscreen texture.

@(private)
UI_SHADER :: #load("shaders/ui.wgsl", string)

// BGRA8Unorm (not sRGB): blending happens on gamma-encoded values, like the
// CPU rasterizer and browsers, so both renderers produce the same pixels. The
// frame texture and every group texture have it; a window surface that does
// not offer it gets the frame texture drawn onto it by a pipeline of its own
// (`Gpu.present`).
@(private)
GPU_FORMAT :: wgpu.TextureFormat.BGRA8Unorm

// The format to configure a surface that offers `formats` with: GPU_FORMAT,
// else RGBA8Unorm, else another one that does not encode (sRGB would
// brighten the already encoded colors), else the first offered (the colors
// are off but the window shows), GPU_FORMAT when none is listed.
surface_format :: proc(formats: []wgpu.TextureFormat) -> wgpu.TextureFormat {
	srgb :: proc(f: wgpu.TextureFormat) -> bool {
		#partial switch f {
		case .BGRA8UnormSrgb, .RGBA8UnormSrgb: return true
		}
		return false
	}
	for want in ([]wgpu.TextureFormat{GPU_FORMAT, .RGBA8Unorm}) do for f in formats do if f == want do return f
	for f in formats do if !srgb(f) do return f
	return formats[0] if len(formats) > 0 else GPU_FORMAT
}

// What the last frame did with textures: what it uploaded (glyph masks,
// images; a frame that draws what the one before drew uploads nothing), how
// much memory the group textures it left alive take, and how many px of the
// frame it drew again (all of them, those that changed, or none).
Gpu_Stats :: struct {
	uploads:     int,
	bytes:       int,
	layer_bytes: int,
	drawn_px:    int,
}

// A pass's globals (the target's size and corner) sit this many bytes apart
// in `Gpu.globals`: the uniform offset alignment every device supports.
@(private)
GLOBALS_STRIDE :: 256

Gpu :: struct {
	ready:         bool,
	instance:      wgpu.Instance,
	adapter:       wgpu.Adapter,
	device:        wgpu.Device,
	queue:         wgpu.Queue,
	surface:       wgpu.Surface,
	config:        wgpu.SurfaceConfiguration,
	module:        wgpu.ShaderModule,
	bind_layout:   wgpu.BindGroupLayout,
	layer_layout:  wgpu.BindGroupLayout, // group 1: a group's texture, the backdrop copy
	layout:        wgpu.PipelineLayout,
	pipeline:      wgpu.RenderPipeline,
	overwrite:     wgpu.RenderPipeline, // writes a blended composite's result as is
	present:       wgpu.RenderPipeline, // `pipeline` for a surface whose format is not GPU_FORMAT (nil otherwise)
	globals:       wgpu.Buffer, // one GLOBALS_STRIDE slot per pass of a frame
	globals_cap:   u32, // slots
	pass_globals:  u32, // the open pass's slot's byte offset
	instances:     wgpu.Buffer,
	instances_cap: int,
	atlas_texture: wgpu.Texture,
	atlas_view:    wgpu.TextureView,
	image_texture: wgpu.Texture, // 1x1 until the first image, then ATLAS_SIZE square
	image_view:    wgpu.TextureView,
	image_size:    u32,
	sampler:       wgpu.Sampler,
	bind_group:    wgpu.BindGroup,
	atlas:         Glyph_Atlas,
	images:        Glyph_Atlas,
	frame:         Gpu_Frame, // the frame being drawn
	stats:         Gpu_Stats,
	// Textures of images too large for the image atlas, kept while frames
	// draw them (`frame_no` counts frames).
	big_textures:  map[rawptr]Gpu_Big_Texture,
	frame_no:      u64,
	// Offscreen targets: one per group depth, as large as the biggest group
	// there, the frame itself (`main`, kept between frames: a frame draws
	// again only what changed, `history`, then goes to the target whole) and
	// the backdrop copy at the frame's size, four scratch textures for
	// filters; `empty` binds group 1 for everything else, `transient` bind
	// groups live for one frame.
	layers:        [dynamic]Gpu_Layer,
	main:          Gpu_Layer,
	backdrop:      Gpu_Layer,
	scratch:       [4]Gpu_Layer,
	empty:         Gpu_Layer,
	transient:     [dynamic]wgpu.BindGroup,
	layer_size:    [2]u32,
	allocator:     runtime.Allocator,
	history:       Draw_History,
	atlas_epoch:   u64, // the glyph cache's `atlas_epoch` the atlases hold masks of
	// The last window frame submitted (desktop): the next one waits for it.
	in_flight:     wgpu.SubmissionIndex,
	has_in_flight: bool,
	present_error: bool, // the last present failed with an error that was reported
	occluded:      bool, // the surface gave no texture because the window is not visible
}

// A texture and its view; `group` binds it (and the backdrop) as group 1.
@(private)
Gpu_Layer :: struct {
	texture: wgpu.Texture,
	view:    wgpu.TextureView,
	group:   wgpu.BindGroup,
	size:    [2]u32,
}

// An image's own texture, drawn in frame `used`.
@(private)
Gpu_Big_Texture :: struct {
	texture: wgpu.Texture,
	view:    wgpu.TextureView,
	size:    [2]int,
	used:    u64,
}

// Builds the pipeline and textures on `g.device`, which the platform's
// device request set (gpu_native.odin; web.odin asynchronously).
@(private)
gpu_setup :: proc(g: ^Gpu) -> string {
	g.queue = wgpu.DeviceGetQueue(g.device)

	g.module = wgpu.DeviceCreateShaderModule(g.device, &{
		nextInChain = &wgpu.ShaderSourceWGSL{chain = {sType = .ShaderSourceWGSL}, code = UI_SHADER},
	})

	entries := [4]wgpu.BindGroupLayoutEntry {
		{binding = 0, visibility = {.Vertex, .Fragment}, buffer = {type = .Uniform, hasDynamicOffset = true, minBindingSize = 16}},
		{binding = 1, visibility = {.Fragment}, texture = {sampleType = .Float, viewDimension = ._2D}},
		{binding = 2, visibility = {.Fragment}, texture = {sampleType = .Float, viewDimension = ._2D}},
		{binding = 3, visibility = {.Fragment}, sampler = {type = .Filtering}},
	}
	g.bind_layout = wgpu.DeviceCreateBindGroupLayout(g.device, &{entryCount = len(entries), entries = raw_data(entries[:])})
	layer_entries := [2]wgpu.BindGroupLayoutEntry {
		{binding = 0, visibility = {.Fragment}, texture = {sampleType = .Float, viewDimension = ._2D}},
		{binding = 1, visibility = {.Fragment}, texture = {sampleType = .Float, viewDimension = ._2D}},
	}
	g.layer_layout = wgpu.DeviceCreateBindGroupLayout(g.device, &{entryCount = len(layer_entries), entries = raw_data(layer_entries[:])})
	group_layouts := [2]wgpu.BindGroupLayout{g.bind_layout, g.layer_layout}
	g.layout = wgpu.DeviceCreatePipelineLayout(g.device, &{bindGroupLayoutCount = len(group_layouts), bindGroupLayouts = raw_data(group_layouts[:])})

	g.pipeline = gpu_pipeline(g, GPU_FORMAT, true)
	g.overwrite = gpu_pipeline(g, GPU_FORMAT, false)

	g.globals_cap = 8
	g.globals = wgpu.DeviceCreateBuffer(g.device, &{usage = {.Uniform, .CopyDst}, size = u64(g.globals_cap * GLOBALS_STRIDE)})
	g.atlas_texture = wgpu.DeviceCreateTexture(g.device, &{
		usage = {.TextureBinding, .CopyDst},
		dimension = ._2D,
		size = {ATLAS_SIZE, ATLAS_SIZE, 1},
		format = .R8Unorm,
		mipLevelCount = 1,
		sampleCount = 1,
	})
	g.atlas_view = wgpu.TextureCreateView(g.atlas_texture, nil)
	g.sampler = wgpu.DeviceCreateSampler(g.device, &{
		addressModeU = .ClampToEdge,
		addressModeV = .ClampToEdge,
		addressModeW = .ClampToEdge,
		magFilter = .Linear,
		minFilter = .Linear,
		mipmapFilter = .Nearest,
		lodMaxClamp = 32,
		maxAnisotropy = 1,
	})
	gpu_image_texture(g, 1)
	g.empty = gpu_layer(g, {1, 1}, {.TextureBinding})
	g.empty.group = gpu_layer_group(g, g.empty.view, g.empty.view)

	g.atlas.slots = make(map[rawptr][2]i32, g.allocator)
	g.images.slots = make(map[rawptr][2]i32, g.allocator)
	g.frame.instances = make([dynamic]Gpu_Instance, g.allocator)
	g.frame.ops = make([dynamic]Gpu_Op, g.allocator)
	g.frame.regions = make([dynamic][4]u32, g.allocator)
	g.frame.uploads = make([dynamic]Atlas_Upload, g.allocator)
	g.frame.image_uploads = make([dynamic]Image_Upload, g.allocator)
	g.frame.big = make([dynamic]Gpu_Big_Image, g.allocator)
	g.big_textures = make(map[rawptr]Gpu_Big_Texture, g.allocator)
	g.layers = make([dynamic]Gpu_Layer, g.allocator)
	g.transient = make([dynamic]wgpu.BindGroup, g.allocator)
	draw_history_init(&g.history, g.allocator)
	g.ready = true
	return ""
}

// A pipeline drawing instances into targets of `format`: blending them over
// what is there, or (`blended` false) writing what they give as is.
@(private)
gpu_pipeline :: proc(g: ^Gpu, format: wgpu.TextureFormat, blended: bool) -> wgpu.RenderPipeline {
	attributes := [15]wgpu.VertexAttribute {
		{format = .Float32x4, offset = u64(offset_of(Gpu_Instance, rect)), shaderLocation = 0},
		{format = .Uint32x4, offset = u64(offset_of(Gpu_Instance, radii)), shaderLocation = 1},
		{format = .Float32x4, offset = u64(offset_of(Gpu_Instance, inner)), shaderLocation = 2},
		{format = .Uint32x4, offset = u64(offset_of(Gpu_Instance, inner_radii)), shaderLocation = 3},
		{format = .Float32x4, offset = u64(offset_of(Gpu_Instance, fill)), shaderLocation = 4},
		{format = .Float32x4, offset = u64(offset_of(Gpu_Instance, stroke)), shaderLocation = 5},
		{format = .Uint32, offset = u64(offset_of(Gpu_Instance, kind)), shaderLocation = 6},
		{format = .Uint32, offset = u64(offset_of(Gpu_Instance, has_border)), shaderLocation = 7},
		{format = .Float32x4, offset = u64(offset_of(Gpu_Instance, clip)), shaderLocation = 8},
		{format = .Uint32x4, offset = u64(offset_of(Gpu_Instance, params)), shaderLocation = 9},
		{format = .Float32x4, offset = u64(offset_of(Gpu_Instance, xf)), shaderLocation = 10},
		{format = .Float32x4, offset = u64(offset_of(Gpu_Instance, clip_xf)), shaderLocation = 11},
		{format = .Float32x4, offset = u64(offset_of(Gpu_Instance, xlate)), shaderLocation = 12},
		{format = .Float32x4, offset = u64(offset_of(Gpu_Instance, clip_shape)), shaderLocation = 13},
		{format = .Uint32x4, offset = u64(offset_of(Gpu_Instance, clip_radii)), shaderLocation = 14},
	}
	vertex_buffer := wgpu.VertexBufferLayout {
		stepMode = .Instance,
		arrayStride = size_of(Gpu_Instance),
		attributeCount = len(attributes),
		attributes = raw_data(attributes[:]),
	}
	blend := wgpu.BlendState {
		color = {operation = .Add, srcFactor = .One, dstFactor = .OneMinusSrcAlpha},
		alpha = {operation = .Add, srcFactor = .One, dstFactor = .OneMinusSrcAlpha},
	}
	return wgpu.DeviceCreateRenderPipeline(g.device, &{
		layout = g.layout,
		vertex = {module = g.module, entryPoint = "vs_main", bufferCount = 1, buffers = &vertex_buffer},
		fragment = &{
			module = g.module,
			entryPoint = "fs_main",
			targetCount = 1,
			targets = &wgpu.ColorTargetState{format = format, blend = &blend if blended else nil, writeMask = wgpu.ColorWriteMaskFlags_All},
		},
		primitive = {topology = .TriangleList},
		multisample = {count = 1, mask = 0xFFFFFFFF},
	})
}

// A `size` texture in the frame's format.
@(private)
gpu_layer :: proc(g: ^Gpu, size: [2]u32, usage: wgpu.TextureUsageFlags) -> Gpu_Layer {
	l: Gpu_Layer
	l.texture = wgpu.DeviceCreateTexture(g.device, &{usage = usage, dimension = ._2D, size = {size.x, size.y, 1}, format = GPU_FORMAT, mipLevelCount = 1, sampleCount = 1})
	l.view = wgpu.TextureCreateView(l.texture, nil)
	l.size = size
	return l
}

@(private)
gpu_layer_group :: proc(g: ^Gpu, layer, backdrop: wgpu.TextureView) -> wgpu.BindGroup {
	entries := [2]wgpu.BindGroupEntry{{binding = 0, textureView = layer}, {binding = 1, textureView = backdrop}}
	return wgpu.DeviceCreateBindGroup(g.device, &{layout = g.layer_layout, entryCount = len(entries), entries = raw_data(entries[:])})
}

@(private)
gpu_release_layer :: proc(l: ^Gpu_Layer) {
	if l.group != nil do wgpu.BindGroupRelease(l.group)
	if l.view != nil do wgpu.TextureViewRelease(l.view)
	if l.texture != nil do wgpu.TextureRelease(l.texture)
	l^ = {}
}

// Group textures kept for later frames beyond the depth a frame needs; the
// deeper ones (a rare, deeply nested frame) go when the frame is done with
// them.
@(private)
GPU_IDLE_LAYERS :: 4

// A group texture is allocated in steps of this many px, so one that grows
// with an animation is not created again every frame.
@(private)
GPU_LAYER_GRAIN :: 128

// The size of the texture for a group that needs `need` px of a `frame`.
@(private)
layer_alloc :: proc(need, frame: [2]u32) -> [2]u32 {
	round :: proc(v, cap: u32) -> u32 {
		return min((v + GPU_LAYER_GRAIN - 1) / GPU_LAYER_GRAIN * GPU_LAYER_GRAIN, cap)
	}
	return {round(need.x, frame.x), round(need.y, frame.y)}
}

// Offscreen targets for a `size` frame: the frame texture, group textures
// holding `need[d]` px at depth d + 1 (what the biggest group there covers),
// the backdrop copy when `copies` or groups need it, the scratch textures
// when `scratch`. All go when the size changes; group textures past the
// depth and GPU_IDLE_LAYERS go too, and one is made again when it is too
// small or much larger than needed.
@(private)
gpu_layers :: proc(g: ^Gpu, size: [2]u32, need: [][2]u32, copies, scratch: bool) {
	if g.layer_size != size {
		for &l in g.layers do gpu_release_layer(&l)
		clear(&g.layers)
		gpu_release_layer(&g.main)
		gpu_release_layer(&g.backdrop)
		for &l in g.scratch do gpu_release_layer(&l)
		g.layer_size = size
	}
	for len(g.layers) > max(len(need), GPU_IDLE_LAYERS) {
		l := pop(&g.layers)
		gpu_release_layer(&l)
	}
	if (len(need) > 0 || copies || scratch) && g.backdrop.texture == nil do g.backdrop = gpu_layer(g, size, {.TextureBinding, .CopyDst})
	usage := wgpu.TextureUsageFlags{.RenderAttachment, .TextureBinding, .CopySrc}
	for len(g.layers) < len(need) do append(&g.layers, Gpu_Layer{})
	for n, d in need {
		l := &g.layers[d]
		want := layer_alloc(n, size)
		have, wanted := u64(l.size.x) * u64(l.size.y), u64(want.x) * u64(want.y)
		if l.texture != nil && l.size.x >= n.x && l.size.y >= n.y && have <= 4 * wanted do continue
		gpu_release_layer(l)
		l^ = gpu_layer(g, want, usage)
		l.group = gpu_layer_group(g, l.view, g.backdrop.view)
	}
	if g.main.texture == nil {
		g.main = gpu_layer(g, size, usage)
		g.main.group = gpu_layer_group(g, g.main.view, g.empty.view)
	}
	if scratch && g.scratch[0].texture == nil {
		for &l in g.scratch do l = gpu_layer(g, size, {.RenderAttachment, .TextureBinding})
	}
}

// A bind group 0: the globals, the atlases and `images` as the image texture.
@(private)
gpu_bind_group :: proc(g: ^Gpu, images: wgpu.TextureView) -> wgpu.BindGroup {
	bind_entries := [4]wgpu.BindGroupEntry {
		{binding = 0, buffer = g.globals, size = 16},
		{binding = 1, textureView = g.atlas_view},
		{binding = 2, textureView = images},
		{binding = 3, sampler = g.sampler},
	}
	return wgpu.DeviceCreateBindGroup(g.device, &{layout = g.bind_layout, entryCount = len(bind_entries), entries = raw_data(bind_entries[:])})
}

// (Re)creates the image atlas texture at `size` square and the bind group using it.
@(private)
gpu_image_texture :: proc(g: ^Gpu, size: u32) {
	if g.bind_group != nil do wgpu.BindGroupRelease(g.bind_group)
	if g.image_view != nil do wgpu.TextureViewRelease(g.image_view)
	if g.image_texture != nil do wgpu.TextureRelease(g.image_texture)
	g.image_size = size
	g.image_texture = wgpu.DeviceCreateTexture(g.device, &{
		usage = {.TextureBinding, .CopyDst},
		dimension = ._2D,
		size = {size, size, 1},
		format = .RGBA8Unorm,
		mipLevelCount = 1,
		sampleCount = 1,
	})
	g.image_view = wgpu.TextureCreateView(g.image_texture, nil)
	g.bind_group = gpu_bind_group(g, g.image_view)
}

// The texture of image `key`, uploaded when it has none or one of another
// size, marked as drawn in this frame.
@(private)
gpu_big_texture :: proc(g: ^Gpu, key: rawptr, img: ^raster.Image) {
	t, found := g.big_textures[key]
	size := [2]int{img.w, img.h}
	if !found || t.size != size {
		if found {
			wgpu.TextureViewRelease(t.view)
			wgpu.TextureRelease(t.texture)
		}
		t.size = size
		t.texture = wgpu.DeviceCreateTexture(g.device, &{
			usage = {.TextureBinding, .CopyDst},
			dimension = ._2D,
			size = {u32(img.w), u32(img.h), 1},
			format = .RGBA8Unorm,
			mipLevelCount = 1,
			sampleCount = 1,
		})
		t.view = wgpu.TextureCreateView(t.texture, nil)
		wgpu.QueueWriteTexture(
			g.queue,
			&{texture = t.texture, aspect = .All},
			raw_data(img.pixels),
			uint(len(img.pixels) * 4),
			&{bytesPerRow = u32(img.w) * 4, rowsPerImage = u32(img.h)},
			&{u32(img.w), u32(img.h), 1},
		)
		g.stats.uploads += 1
		g.stats.bytes += len(img.pixels) * 4
	}
	t.used = g.frame_no
	g.big_textures[key] = t
}

// Releases the image textures the frame did not draw.
@(private)
gpu_sweep_big_textures :: proc(g: ^Gpu) {
	gone := make([dynamic]rawptr, context.temp_allocator)
	for key, t in g.big_textures do if t.used != g.frame_no do append(&gone, key)
	for key in gone {
		t := g.big_textures[key]
		wgpu.TextureViewRelease(t.view)
		wgpu.TextureRelease(t.texture)
		delete_key(&g.big_textures, key)
	}
}

@(private)
gpu_destroy :: proc(g: ^Gpu) {
	if g.instance == nil do return
	if g.ready {
		wgpu.BindGroupRelease(g.bind_group)
		wgpu.TextureViewRelease(g.atlas_view)
		wgpu.TextureRelease(g.atlas_texture)
		wgpu.TextureViewRelease(g.image_view)
		wgpu.TextureRelease(g.image_texture)
		wgpu.SamplerRelease(g.sampler)
		for &l in g.layers do gpu_release_layer(&l)
		gpu_release_layer(&g.main)
		gpu_release_layer(&g.backdrop)
		for &l in g.scratch do gpu_release_layer(&l)
		gpu_release_layer(&g.empty)
		if g.instances != nil do wgpu.BufferRelease(g.instances)
		wgpu.BufferRelease(g.globals)
		wgpu.RenderPipelineRelease(g.pipeline)
		wgpu.RenderPipelineRelease(g.overwrite)
		if g.present != nil do wgpu.RenderPipelineRelease(g.present)
		wgpu.PipelineLayoutRelease(g.layout)
		wgpu.BindGroupLayoutRelease(g.bind_layout)
		wgpu.BindGroupLayoutRelease(g.layer_layout)
		wgpu.ShaderModuleRelease(g.module)
		wgpu.QueueRelease(g.queue)
		for _, t in g.big_textures {
			wgpu.TextureViewRelease(t.view)
			wgpu.TextureRelease(t.texture)
		}
		delete(g.atlas.slots)
		delete(g.images.slots)
		delete(g.big_textures)
		delete(g.frame.instances)
		delete(g.frame.ops)
		delete(g.frame.regions)
		delete(g.frame.uploads)
		delete(g.frame.image_uploads)
		delete(g.frame.big)
		delete(g.layers)
		delete(g.transient)
		draw_history_destroy(&g.history)
	}
	if g.device != nil do wgpu.DeviceRelease(g.device)
	if g.adapter != nil do wgpu.AdapterRelease(g.adapter)
	if g.surface != nil do wgpu.SurfaceRelease(g.surface)
	wgpu.InstanceRelease(g.instance)
	g^ = {}
}

// Mailbox when the surface supports it: each frame replaces the one waiting
// to be shown, so presenting never blocks and a window the compositor is not
// showing (another workspace, scrolled away) still shows the latest frame
// once visible. Skald draws only on change, so this costs nothing. FIFO
// (always available) otherwise. The next frame is drawn whole.
@(private)
gpu_configure :: proc(g: ^Gpu, size: [2]u32) {
	if g.surface == nil || size.x == 0 || size.y == 0 do return
	g.history.valid = false
	mode := wgpu.PresentMode.Fifo
	format := GPU_FORMAT
	if caps, status := wgpu.SurfaceGetCapabilities(g.surface, g.adapter); status == .Success {
		for m in caps.presentModes[:caps.presentModeCount] do if m == .Mailbox do mode = .Mailbox
		format = surface_format(caps.formats[:caps.formatCount])
		wgpu.SurfaceCapabilitiesFreeMembers(caps)
	}
	if format != g.config.format {
		if g.present != nil do wgpu.RenderPipelineRelease(g.present)
		g.present = gpu_pipeline(g, format, true) if format != GPU_FORMAT else nil
	}
	g.config = wgpu.SurfaceConfiguration {
		device      = g.device,
		usage       = {.RenderAttachment},
		format      = format,
		width       = size.x,
		height      = size.y,
		presentMode = mode,
		alphaMode   = .Opaque,
	}
	wgpu.SurfaceConfigure(g.surface, &g.config)
}

// A texture a step reads or draws into, with the size of the texture and the
// window px of its top-left texel.
@(private)
Gpu_Target :: struct {
	view:    wgpu.TextureView,
	texture: wgpu.Texture,
	layer:   ^Gpu_Layer,
	size:    [2]u32,
	origin:  [2]u32,
}

// Uploads what the frame needs and records its draws: the part of the frame
// texture `damage` covers (all of it when the texture is new), then the
// whole frame texture into `view`, a texture of `format`. The frame painted into `draw` (with
// `arena`) becomes the history the next one's damage is found by
// (draw_damage, run on it before), which hands back another list and arena
// to paint into.
@(private)
gpu_encode :: proc(g: ^Gpu, draw: ^[dynamic]Draw_Cmd, arena: ^mem.Dynamic_Arena, size: [2]u32, view: wgpu.TextureView, format: wgpu.TextureFormat, damage: Damage) -> wgpu.CommandBuffer {
	f := &g.frame
	dmg := damage
	if g.main.texture == nil || g.layer_size != size do dmg.full = true // a new frame texture holds nothing yet
	build_instances(draw[:], g.history.next[:], dmg, &g.atlas, &g.images, f, size)
	validate_ops(f.ops[:], len(f.instances))
	g.stats = {}
	g.frame_no += 1
	if f.damage.full {
		g.stats.drawn_px = int(size.x) * int(size.y)
	} else {
		for r in f.damage.rects[:f.damage.count] do g.stats.drawn_px += int(r.w) * int(r.h)
	}
	for r in atlas_regions(f.uploads[:], u8) {
		wgpu.QueueWriteTexture(
			g.queue,
			&{texture = g.atlas_texture, origin = {u32(r.x), u32(r.y), 0}, aspect = .All},
			raw_data(r.data),
			uint(len(r.data)),
			&{bytesPerRow = u32(r.w), rowsPerImage = u32(r.h)},
			&{u32(r.w), u32(r.h), 1},
		)
		g.stats.uploads += 1
		g.stats.bytes += len(r.data)
	}
	if len(f.image_uploads) > 0 && g.image_size < ATLAS_SIZE do gpu_image_texture(g, ATLAS_SIZE)
	for r in atlas_regions(f.image_uploads[:], [4]u8) {
		wgpu.QueueWriteTexture(
			g.queue,
			&{texture = g.image_texture, origin = {u32(r.x), u32(r.y), 0}, aspect = .All},
			raw_data(r.data),
			uint(len(r.data) * 4),
			&{bytesPerRow = u32(r.w) * 4, rowsPerImage = u32(r.h)},
			&{u32(r.w), u32(r.h), 1},
		)
		g.stats.uploads += 1
		g.stats.bytes += len(r.data) * 4
	}
	for b in f.big do gpu_big_texture(g, b.key, b.image)
	// Images left out of a partial frame are still on it: their textures stay.
	if !f.damage.full && len(g.big_textures) > 0 do for cmd in draw[:] {
		d, is_image := cmd.(Draw_Image)
		if !is_image do continue
		key := image_key(d.image)
		if t, found := g.big_textures[key]; found {
			t.used = g.frame_no
			g.big_textures[key] = t
		}
	}
	gpu_sweep_big_textures(g)

	count := len(f.instances)
	if count > g.instances_cap {
		if g.instances != nil do wgpu.BufferRelease(g.instances)
		g.instances_cap = max(g.instances_cap, 256)
		for g.instances_cap < count do g.instances_cap *= 2
		g.instances = wgpu.DeviceCreateBuffer(g.device, &{usage = {.Vertex, .CopyDst}, size = u64(g.instances_cap * size_of(Gpu_Instance))})
	}
	wgpu.QueueWriteBuffer(g.queue, g.instances, 0, raw_data(f.instances), uint(count * size_of(Gpu_Instance)))

	// How big the group textures at each depth must be (the biggest group's
	// box), how many passes there are (each has its own globals), and
	// whether filters run or a step copies a texture.
	need := make([dynamic][2]u32, context.temp_allocator)
	passes: u32 = 1 // the frame texture onto the target
	copies, filters := false, false
	for op in f.ops {
		#partial switch op.kind {
		case .Open:
			passes += 1
			if op.dst.kind == .Layer {
				for len(need) < int(op.dst.index) do append(&need, [2]u32{})
				r := f.regions[op.dst.region]
				n := &need[op.dst.index - 1]
				n^ = {max(n.x, r[2] - r[0]), max(n.y, r[3] - r[1])}
			}
		case .Copy:
			copies = true
		case .Filter:
			filters = true
			passes += 1
		}
	}
	if passes > g.globals_cap {
		wgpu.BindGroupRelease(g.bind_group)
		wgpu.BufferRelease(g.globals)
		for g.globals_cap < passes do g.globals_cap *= 2
		g.globals = wgpu.DeviceCreateBuffer(g.device, &{usage = {.Uniform, .CopyDst}, size = u64(g.globals_cap * GLOBALS_STRIDE)})
		g.bind_group = gpu_bind_group(g, g.image_view)
	}
	gpu_layers(g, size, need[:], copies, filters)

	encoder := wgpu.DeviceCreateCommandEncoder(g.device, nil)
	defer wgpu.CommandEncoderRelease(encoder)
	slot: u32
	// A pass on `t`: its size and corner go to its own slot of the globals.
	begin :: proc(g: ^Gpu, encoder: wgpu.CommandEncoder, t: Gpu_Target, load: wgpu.LoadOp, clear: wgpu.Color, count: int, slot: ^u32) -> wgpu.RenderPassEncoder {
		globals := [4]f32{f32(t.size.x), f32(t.size.y), f32(t.origin.x), f32(t.origin.y)}
		g.pass_globals = slot^ * GLOBALS_STRIDE
		slot^ += 1
		wgpu.QueueWriteBuffer(g.queue, g.globals, u64(g.pass_globals), &globals, size_of(globals))
		pass := wgpu.CommandEncoderBeginRenderPass(encoder, &{
			colorAttachmentCount = 1,
			colorAttachments = &wgpu.RenderPassColorAttachment {
				view = t.view,
				loadOp = load,
				storeOp = .Store,
				depthSlice = wgpu.DEPTH_SLICE_UNDEFINED,
				clearValue = clear,
			},
		})
		wgpu.RenderPassEncoderSetPipeline(pass, g.pipeline)
		wgpu.RenderPassEncoderSetBindGroup(pass, 0, g.bind_group, {g.pass_globals})
		wgpu.RenderPassEncoderSetBindGroup(pass, 1, g.empty.group)
		wgpu.RenderPassEncoderSetVertexBuffer(pass, 0, g.instances, 0, u64(count * size_of(Gpu_Instance)))
		return pass
	}
	end :: proc(pass: wgpu.RenderPassEncoder) {
		wgpu.RenderPassEncoderEnd(pass)
		wgpu.RenderPassEncoderRelease(pass)
	}
	// A step's texture.
	tex :: proc(g: ^Gpu, regions: [][4]u32, r: Gpu_Ref) -> Gpu_Target {
		whole :: proc(l: ^Gpu_Layer) -> Gpu_Target {
			return {view = l.view, texture = l.texture, layer = l, size = l.size}
		}
		switch r.kind {
		case .Frame:
			return whole(&g.main)
		case .Layer:
			t := whole(&g.layers[r.index - 1])
			t.origin = {regions[r.region][0], regions[r.region][1]}
			return t
		case .Backdrop:
			return whole(&g.backdrop)
		case .Scratch:
			return whole(&g.scratch[r.index])
		}
		return {}
	}
	// Instances first ..< first+count; on the frame, within the damage only.
	draw_in :: proc(pass: wgpu.RenderPassEncoder, d: ^Damage, on_frame: bool, first, count: int) {
		if d.full || !on_frame {
			wgpu.RenderPassEncoderDraw(pass, 6, u32(count), 0, u32(first))
			return
		}
		for r in d.rects[:d.count] {
			wgpu.RenderPassEncoderSetScissorRect(pass, u32(r.x), u32(r.y), u32(r.w), u32(r.h))
			wgpu.RenderPassEncoderDraw(pass, 6, u32(count), 0, u32(first))
		}
	}
	// Group 1 with `a` and `b` (a layer's prebuilt one with the backdrop).
	pair :: proc(g: ^Gpu, a, b: ^Gpu_Layer) -> wgpu.BindGroup {
		if b == &g.backdrop && a.group != nil do return a.group
		bg := gpu_layer_group(g, a.view, b.view)
		append(&g.transient, bg)
		return bg
	}
	pass: wgpu.RenderPassEncoder
	on_frame := false // the open pass draws on the frame
	for op in f.ops {
		switch op.kind {
		case .Draw:
			if op.image == 0 {
				draw_in(pass, &f.damage, on_frame, op.first, op.count)
				break
			}
			// An image with a texture of its own: group 0 with it as the images.
			bg := gpu_bind_group(g, g.big_textures[f.big[op.image - 1].key].view)
			append(&g.transient, bg)
			wgpu.RenderPassEncoderSetBindGroup(pass, 0, bg, {g.pass_globals})
			draw_in(pass, &f.damage, on_frame, op.first, op.count)
			wgpu.RenderPassEncoderSetBindGroup(pass, 0, g.bind_group, {g.pass_globals})
		case .Open:
			t := tex(g, f.regions[:], op.dst)
			on_frame = op.dst.kind == .Frame
			clear := wgpu.Color{1, 1, 1, 1} if on_frame else {0, 0, 0, 0}
			pass = begin(g, encoder, t, .Clear if op.clear else .Load, clear, count, &slot)
		case .Close:
			end(pass)
		case .Filter:
			dst := tex(g, f.regions[:], op.dst)
			src := tex(g, f.regions[:], op.src)
			aux := tex(g, f.regions[:], op.aux)
			p := begin(g, encoder, dst, .Clear, {0, 0, 0, 0}, count, &slot)
			wgpu.RenderPassEncoderSetPipeline(p, g.overwrite)
			wgpu.RenderPassEncoderSetBindGroup(p, 1, pair(g, src.layer, aux.layer))
			wgpu.RenderPassEncoderDraw(p, 6, 1, 0, u32(op.first))
			end(p)
		case .Copy:
			from := tex(g, f.regions[:], op.src)
			// The part of the box the source texture covers (all of it,
			// unless a group's box was drawn short).
			b := op.bounds
			x0, y0 := max(b[0], from.origin.x), max(b[1], from.origin.y)
			x1, y1 := min(b[2], from.origin.x + from.size.x), min(b[3], from.origin.y + from.size.y)
			if x1 > x0 && y1 > y0 {
				wgpu.CommandEncoderCopyTextureToTexture(
					encoder,
					&{texture = from.texture, origin = {x0 - from.origin.x, y0 - from.origin.y, 0}, aspect = .All},
					&{texture = g.backdrop.texture, origin = {x0, y0, 0}, aspect = .All},
					&{x1 - x0, y1 - y0, 1},
				)
			}
		case .Composite:
			src := tex(g, f.regions[:], op.src)
			if op.blend != .Normal do wgpu.RenderPassEncoderSetPipeline(pass, g.overwrite)
			wgpu.RenderPassEncoderSetBindGroup(pass, 1, pair(g, src.layer, &g.backdrop))
			draw_in(pass, &f.damage, on_frame, op.first, 1)
			wgpu.RenderPassEncoderSetPipeline(pass, g.pipeline)
			wgpu.RenderPassEncoderSetBindGroup(pass, 1, g.empty.group)
		}
	}
	// The frame texture onto the target.
	pass = begin(g, encoder, {view = view, size = size}, .Clear, {1, 1, 1, 1}, count, &slot)
	if format != GPU_FORMAT do wgpu.RenderPassEncoderSetPipeline(pass, g.present)
	wgpu.RenderPassEncoderSetBindGroup(pass, 1, g.main.group)
	wgpu.RenderPassEncoderDraw(pass, 6, 1, 0, u32(count - 1))
	end(pass)
	cmd := wgpu.CommandEncoderFinish(encoder, nil)
	for bg in g.transient do wgpu.BindGroupRelease(bg)
	clear(&g.transient)
	for l in g.layers do g.stats.layer_bytes += int(l.size.x * l.size.y) * 4
	draw_history_keep(&g.history, draw, arena)
	return cmd
}

// Draws the frame painted into `draw` (with `arena`, both handed to the
// history: gpu_encode) to the window surface, drawing again the part of the
// frame texture `damage` covers, and times it into `perf`. Returns false
// when the frame is not on the screen: the surface had to be configured
// again, or the window is not visible (`occluded`); the caller tries again
// (the frame texture and its history still hold the last frame drawn, so
// the next one is drawn over it as usual).
@(private)
gpu_present :: proc(g: ^Gpu, draw: ^[dynamic]Draw_Cmd, arena: ^mem.Dynamic_Arena, damage: Damage, perf: ^Perf) -> bool {
	// One frame in flight: Mailbox presents never block, so without this a
	// burst of input (a touchpad, a free-spinning wheel) queues frames faster
	// than the GPU draws them and the screen falls behind. Waiting here lets
	// the input that arrives meanwhile go into the next frame. Browsers pace
	// frames themselves.
	when ODIN_OS != .JS {
		if g.has_in_flight {
			waited := time.tick_now()
			wgpu.DevicePoll(g.device, true, &g.in_flight)
			perf_add(perf, .Wait, waited)
			g.has_in_flight = false
		}
	}
	st := wgpu.SurfaceGetCurrentTexture(g.surface)
	switch st.status {
	case .SuccessOptimal, .SuccessSuboptimal:
	case .Timeout, .Outdated, .Lost:
		// The surface is configured again; the window retries soon (window_wait).
		if st.texture != nil do wgpu.TextureRelease(st.texture)
		gpu_configure(g, {g.config.width, g.config.height})
		return false
	case .Occluded:
		g.occluded = true
		if st.texture != nil do wgpu.TextureRelease(st.texture)
		return false
	case .Error:
		if !g.present_error do fmt.eprintln("skald: cannot get the window's surface texture")
		g.present_error = true
		return false
	}
	g.present_error, g.occluded = false, false
	defer wgpu.TextureRelease(st.texture)
	view := wgpu.TextureCreateView(st.texture, nil)
	defer wgpu.TextureViewRelease(view)
	t := time.tick_now()
	cmd := gpu_encode(g, draw, arena, {g.config.width, g.config.height}, view, g.config.format, damage)
	perf_add(perf, .Encode, t)
	defer wgpu.CommandBufferRelease(cmd)
	t = time.tick_now()
	when ODIN_OS != .JS {
		g.in_flight = wgpu.QueueSubmitForIndex(g.queue, {cmd})
		g.has_in_flight = true
	} else {
		wgpu.QueueSubmit(g.queue, {cmd})
	}
	wgpu.SurfacePresent(g.surface)
	perf_add(perf, .Submit, t)
	perf_drawn(perf, &g.frame, {g.config.width, g.config.height})
	return true
}

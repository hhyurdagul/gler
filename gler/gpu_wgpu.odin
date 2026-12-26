package gler

import "base:intrinsics"
import "base:runtime"
import "core:slice"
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
UI_SHADER :: #load("shaders/ui.min.wgsl", string) // ui.wgsl without its comments

// BGRA8Unorm (not sRGB): blending happens on gamma-encoded values, like the
// CPU rasterizer and browsers, so both renderers produce the same pixels. The
// frame texture and every group texture have it; a window surface that does
// not offer it gets the frame texture drawn onto it by a pipeline of its own
// (`Gpu_Shader.Present`).
@(private)
GPU_FORMAT :: wgpu.TextureFormat.RGBA8Unorm when ODIN_PLATFORM_SUBTARGET == .Android else wgpu.TextureFormat.BGRA8Unorm

// The format to configure a surface that offers `formats` with: GPU_FORMAT,
// else RGBA8Unorm, else another one that does not encode (sRGB would
// brighten the already encoded colors), else the first offered (the colors
// are off but the window shows), GPU_FORMAT when none is listed.
// Internal: may change in any release.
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

@(private)
Gpu :: struct {
	ready:         bool,
	lose_at_submit: bool, // tests: the device goes just before the next submit (lose_gpu_device)
	instance:      wgpu.Instance,
	adapter:       wgpu.Adapter,
	device:        wgpu.Device,
	device_no:     u64, // the device's, no two alike in a process
	status:        ^Gpu_Status, // the device's, shared by the windows that draw with it (desktop; gpu_share)
	queue:         wgpu.Queue,
	surface:       wgpu.Surface,
	place:         [2]u32,   // px of the frame's corner on the surface
	frame_size:    [2]u32,
	margin:        [4]u8,    // the color around it
	config:        wgpu.SurfaceConfiguration,
	module:        wgpu.ShaderModule,
	bind_layout:   wgpu.BindGroupLayout,
	layer_layout:  wgpu.BindGroupLayout, // group 1: a group's texture, the backdrop copy
	layout:        wgpu.PipelineLayout,
	pipelines:     [Gpu_Shader]wgpu.RenderPipeline, // nil until a frame needs one (gpu_use)
	makers:        [Gpu_Shader]Gpu_Maker, // of those being made (gpu_make)
	limited:       bool, // its instance had one driver only (Gpu_First)
	globals:       wgpu.Buffer, // one GLOBALS_STRIDE slot per pass of a frame
	globals_cap:   u32, // slots
	pass_globals:  u32, // the open pass's slot's byte offset
	instances:     wgpu.Buffer,
	instances_cap: int,
	atlas_texture: Gpu_Atlas_Texture, // R8 glyph masks
	image_texture: Gpu_Atlas_Texture, // RGBA images and polygon edges
	data_texture:  Gpu_Atlas_Texture, // RGBA32Uint: the frame's data (GPU_DATA_ROW wide)
	sampler:       wgpu.Sampler,
	bind_group:    wgpu.BindGroup,
	atlas:         Glyph_Atlas,
	images:        Glyph_Atlas,
	frame:         Gpu_Frame, // the frame being drawn
	stats:         Gpu_Stats,
	// Textures of images too large for the image atlas, kept while frames
	// draw them (`frame_no` counts frames).
	big_textures:  map[u64]Gpu_Big_Texture,
	frame_no:      u64,
	// Offscreen targets: one per group depth, as large as the biggest group
	// there, the frame itself (`main`, kept between frames: a frame draws
	// again only what changed, `history`, then goes to the target whole),
	// the backdrop copy and four scratch textures for filters, as large as
	// the biggest box they work in; `empty` (bound twice by `empty_group`)
	// binds group 1 for everything else. The group 1 bind groups of the
	// pairs of textures read (`pairs`) are kept until one of them goes.
	layers:        [dynamic]Gpu_Layer,
	main:          Gpu_Layer,
	backdrop:      Gpu_Layer,
	scratch:       [4]Gpu_Layer,
	empty:         Gpu_Layer,
	empty_group:   wgpu.BindGroup,
	pairs:         [dynamic]Gpu_Pair,
	layer_size:    [2]u32,
	allocator:     runtime.Allocator,
	history:       Draw_History,
	atlas_epoch:   u64, // the glyph cache's `atlas_epoch` the atlases hold masks of
	// The last window frame submitted (desktop): the next one waits for it.
	in_flight:     wgpu.SubmissionIndex,
	has_in_flight: bool,
	waited:         time.Duration, // how long the last present waited for it (frame_next)
	present_error: bool, // the last present failed with an error that was reported
	occluded:      bool, // the surface gave no texture because the window is not visible
	// The device was lost (the platform's device-lost callback says so) or
	// the surface was (its texture's status): nothing is submitted to it
	// any more, and the owner starts the GPU again (window_gpu_recover,
	// render_gpu). wgpu-native reports a lost device synchronously, from the
	// call that found it (creating something, as each frame's command
	// encoder does first), and aborts on one that submitting, polling or
	// acquiring a surface texture finds; so each frame makes its encoder
	// before anything else and nothing is submitted once this is set.
	lost:          bool, // (gpu_lost: this or the device's status)
	max_side:      u32, // the largest texture side the device makes (0: not asked)
	unfit:         bool, // it cannot draw this window (larger than max_side, or on the web an error): from the next frame on the CPU does (present_frame)
}

// What the device's callbacks report (desktop: gpu_init, synchronously, from
// the call that caused it), for every `Gpu` that has the device.
@(private)
Gpu_Status :: struct {
	refs:         int,
	allocator:    runtime.Allocator,
	lost:         bool,
	up:           bool, // the device started (gpu_init)
	setup_failed: bool, // an error came while it was being set up, or while `making`
	making:       bool, // something is made after the start (gpu_use, gpu_share): an error sets setup_failed too
	probing:      bool, // an error now only answers a question (gpu_shader)
}

// Whether the device or the surface was lost (Gpu.lost).
@(private)
gpu_lost :: proc(g: ^Gpu) -> bool {
	return g.lost || (g.status != nil && g.status.lost)
}

// The device was lost, found otherwise than by its callback: every window
// that draws with it starts the GPU again.
@(private)
gpu_device_lost :: proc(g: ^Gpu) {
	g.lost = true
	if g.status != nil do g.status.lost = true
}

// An atlas's texture: ATLAS_SIZE wide and `rows` tall (atlas_rows), 1x1
// while the atlas holds nothing.
@(private)
Gpu_Atlas_Texture :: struct {
	texture: wgpu.Texture,
	view:    wgpu.TextureView,
	rows:    u32,
}

// A texture and its view; `idle` counts the frames in a row a backdrop or
// scratch texture was not needed (or needed much smaller).
@(private)
Gpu_Layer :: struct {
	texture: wgpu.Texture,
	view:    wgpu.TextureView,
	size:    [2]u32,
	idle:    u32,
}

// Group 1 binding textures `a` and `b`.
@(private)
Gpu_Pair :: struct {
	a, b:  wgpu.TextureView,
	group: wgpu.BindGroup,
}

// An image's own texture, drawn in frame `used`; `group` binds it as the
// images in group 0 (made at its first draw, again after `gpu_rebind`).
@(private)
Gpu_Big_Texture :: struct {
	texture: wgpu.Texture,
	view:    wgpu.TextureView,
	group:   wgpu.BindGroup,
	size:    [2]int,
	used:    u64,
	version: u32, // the image's version it holds (raster.Image.version)
	image:   ^raster.Image, // (not read through: which image's it is)
}

// Builds the pipeline and textures on `g.device`, which the platform's
// device request set (gpu_native.odin; web.odin asynchronously).
@(private)
gpu_setup :: proc(g: ^Gpu) -> string {
	gpu_setup_device(g)
	gpu_setup_window(g)
	return ""
}

// What every window drawing with the device has in common (gpu_share).
@(private)
gpu_setup_device :: proc(g: ^Gpu) {
	@(static) devices: u64
	g.device_no = intrinsics.atomic_add(&devices, 1) + 1
	g.queue = wgpu.DeviceGetQueue(g.device)

	g.module = gpu_shader(g)

	entries := [5]wgpu.BindGroupLayoutEntry {
		{binding = 0, visibility = {.Vertex, .Fragment}, buffer = {type = .Uniform, hasDynamicOffset = true, minBindingSize = 16}},
		{binding = 1, visibility = {.Fragment}, texture = {sampleType = .Float, viewDimension = ._2D}},
		{binding = 2, visibility = {.Fragment}, texture = {sampleType = .Float, viewDimension = ._2D}},
		{binding = 3, visibility = {.Fragment}, sampler = {type = .Filtering}},
		{binding = 4, visibility = {.Vertex, .Fragment}, texture = {sampleType = .Uint, viewDimension = ._2D}},
	}
	g.bind_layout = wgpu.DeviceCreateBindGroupLayout(g.device, &{entryCount = len(entries), entries = raw_data(entries[:])})
	layer_entries := [2]wgpu.BindGroupLayoutEntry {
		{binding = 0, visibility = {.Fragment}, texture = {sampleType = .Float, viewDimension = ._2D}},
		{binding = 1, visibility = {.Fragment}, texture = {sampleType = .Float, viewDimension = ._2D}},
	}
	g.layer_layout = wgpu.DeviceCreateBindGroupLayout(g.device, &{entryCount = len(layer_entries), entries = raw_data(layer_entries[:])})
	group_layouts := [2]wgpu.BindGroupLayout{g.bind_layout, g.layer_layout}
	g.layout = wgpu.DeviceCreatePipelineLayout(g.device, &{bindGroupLayoutCount = len(group_layouts), bindGroupLayouts = raw_data(group_layouts[:])})

	// Nearly every frame needs these two.
	gpu_make(g, .Simple)
	gpu_make(g, .Layer)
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
}

// What each window has of its own: buffers, atlases, the frame's textures.
@(private)
gpu_setup_window :: proc(g: ^Gpu) {
	g.globals_cap = 8
	g.globals = wgpu.DeviceCreateBuffer(g.device, &{usage = {.Uniform, .CopyDst}, size = u64(g.globals_cap * GLOBALS_STRIDE)})
	gpu_atlas_fit(g, &g.atlas_texture, .R8Unorm, 0)
	gpu_atlas_fit(g, &g.image_texture, .RGBA8Unorm, 0)
	gpu_data_fit(g, 1)
	g.bind_group = gpu_bind_group(g, g.image_texture.view)
	g.empty = gpu_layer(g, {1, 1}, {.TextureBinding})
	g.empty_group = gpu_layer_group(g, g.empty.view, g.empty.view)

	gpu_cpu_init(g)
	g.big_textures = make(map[u64]Gpu_Big_Texture, g.allocator)
	g.layers = make([dynamic]Gpu_Layer, g.allocator)
	g.pairs = make([dynamic]Gpu_Pair, g.allocator)
	g.ready = true
}

// The CPU side of `g`, in `g.allocator`: the atlases' slots, the frame
// build_instances fills and the history damage is found against. A device's
// (gpu_setup) and windowless frames' (perf_frames_on) alike.
@(private)
gpu_cpu_init :: proc(g: ^Gpu) {
	when CHECKED do gpu_check_shader()
	g.atlas.slots = make(map[u64][2]i32, g.allocator)
	g.images.slots = make(map[u64][2]i32, g.allocator)
	g.images.versions = make(map[u64]u32, g.allocator)
	g.frame.instances = make([dynamic]Gpu_Instance, g.allocator)
	g.frame.data = make([dynamic][4]u32, g.allocator)
	g.frame.ops = make([dynamic]Gpu_Op, g.allocator)
	g.frame.regions = make([dynamic][4]u32, g.allocator)
	g.frame.uploads = make([dynamic]Atlas_Upload, g.allocator)
	g.frame.image_uploads = make([dynamic]Image_Upload, g.allocator)
	g.frame.image_patches = make([dynamic]Image_Upload, g.allocator)
	g.frame.big = make([dynamic]Gpu_Big_Image, g.allocator)
	draw_history_init(&g.history, g.allocator)
}

// Frees what gpu_cpu_init made.
@(private)
gpu_cpu_destroy :: proc(g: ^Gpu) {
	delete(g.atlas.slots)
	delete(g.images.slots)
	delete(g.images.versions)
	delete(g.frame.instances)
	delete(g.frame.data)
	delete(g.frame.ops)
	delete(g.frame.regions)
	delete(g.frame.uploads)
	delete(g.frame.image_uploads)
	delete(g.frame.image_patches)
	delete(g.frame.big)
	draw_history_destroy(&g.history)
}

// Whether wgpu-native takes SPIR-V as it is (the flake's; the Makefile sets
// this from GLER_WGPU_SPIRV): then the shader's text is left out of the app.
@(private)
GLER_WGPU_SPIRV :: #config(GLER_WGPU_SPIRV, false)

#assert(#hash(#load("shaders/ui.wgsl", string), "fnv32a") == UI_SPIRV_SOURCE, "gler: ui.wgsl changed: run `make shaders`")

// The shader. On Linux ui.spv, compiled ahead from ui.wgsl (`make shaders`):
// compiling the text took a sixth of the time to a window's first frame. A
// wgpu-native that does not take SPIR-V as it is (the prebuilt ones, which
// the other platforms use) compiles the text.
@(private)
gpu_shader :: proc(g: ^Gpu) -> wgpu.ShaderModule {
	when ODIN_OS == .Linux {
		code := #load("shaders/ui.spv", []u32)
		g.status.probing = !GLER_WGPU_SPIRV
		module := wgpu.DeviceCreateShaderModuleSpirV(g.device, &{sourceSize = u32(len(code)), source = raw_data(code)})
		g.status.probing = false
		if GLER_WGPU_SPIRV || !g.status.setup_failed do return module
		g.status.setup_failed = false
		wgpu.ShaderModuleRelease(module)
	}
	when ODIN_OS == .Linux && GLER_WGPU_SPIRV {
		return nil
	} else {
		return wgpu.DeviceCreateShaderModule(g.device, &{
			nextInChain = &wgpu.ShaderSourceWGSL{chain = {sType = .ShaderSourceWGSL}, code = UI_SHADER},
		})
	}
}

// Sets `shader`'s pipeline in the pass, making it at its first use.
@(private)
gpu_use :: proc(g: ^Gpu, pass: wgpu.RenderPassEncoder, shader: Gpu_Shader) {
	gpu_made(g, shader)
	if g.pipelines[shader] == nil {
		when ODIN_OS == .JS {
			g.pipelines[shader] = gpu_pipeline(g, shader)
		} else {
			g.status.making = true
			g.pipelines[shader] = gpu_pipeline(g, shader)
			g.status.making = false
			// The device was lost, found out by making an encoder (the error
			// does not say it): it starts again. Else the pipeline cannot be
			// built: as if lost too, but not started again (gpu_start), and
			// the window draws on the CPU; one of the display GPU's driver alone
			// starts again with every driver.
			if g.status.setup_failed {
				g.status.setup_failed = false
				if !gpu_lost(g) do wgpu.CommandEncoderRelease(wgpu.DeviceCreateCommandEncoder(g.device, nil))
				if !gpu_lost(g) do intrinsics.atomic_store(&gpu_broken if !g.limited else &gpu_limit_failed, true)
				gpu_device_lost(g)
			}
		}
	}
	wgpu.RenderPassEncoderSetPipeline(pass, g.pipelines[shader])
}

// The pipeline drawing instances with `shader` into the frame's textures (the
// window surface: .Present), over what is there but for .Blend and .Filter.
@(private)
gpu_pipeline :: proc(g: ^Gpu, shader: Gpu_Shader) -> wgpu.RenderPipeline {
	fragment: string
	switch shader {
	case .Simple: fragment = "fs_simple"
	case .Paint: fragment = "fs_paint"
	case .Polygon: fragment = "fs_polygon"
	case .Layer, .Blend, .Present: fragment = "fs_layer"
	case .Filter: fragment = "fs_filter"
	}
	format := g.config.format if shader == .Present else GPU_FORMAT
	blended := shader != .Blend && shader != .Filter
	attributes := [10]wgpu.VertexAttribute {
		{format = .Float32x4, offset = u64(offset_of(Gpu_Instance, rect)), shaderLocation = 0},
		{format = .Uint32x4, offset = u64(offset_of(Gpu_Instance, radii)), shaderLocation = 1},
		{format = .Float32x4, offset = u64(offset_of(Gpu_Instance, inner)), shaderLocation = 2},
		{format = .Uint32x4, offset = u64(offset_of(Gpu_Instance, inner_radii)), shaderLocation = 3},
		{format = .Float32x4, offset = u64(offset_of(Gpu_Instance, fill)), shaderLocation = 4},
		{format = .Float32x4, offset = u64(offset_of(Gpu_Instance, stroke)), shaderLocation = 5},
		{format = .Uint32x4, offset = u64(offset_of(Gpu_Instance, params)), shaderLocation = 6},
		{format = .Uint32, offset = u64(offset_of(Gpu_Instance, kind)), shaderLocation = 7},
		{format = .Uint32, offset = u64(offset_of(Gpu_Instance, has_border)), shaderLocation = 8},
		{format = .Uint32, offset = u64(offset_of(Gpu_Instance, state)), shaderLocation = 9},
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
			entryPoint = fragment,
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

// Releases a texture, and the kept bind groups (any of which may bind it).
@(private)
gpu_release_layer :: proc(g: ^Gpu, l: ^Gpu_Layer) {
	if l.texture == nil do return
	gpu_drop_pairs(g)
	wgpu.TextureViewRelease(l.view)
	wgpu.TextureRelease(l.texture)
	l^ = {}
}

// Group 1 with `a` and `b`, made at the first frame that binds them and kept
// until a texture goes.
@(private)
gpu_pair :: proc(g: ^Gpu, a, b: ^Gpu_Layer) -> wgpu.BindGroup {
	for p in g.pairs do if p.a == a.view && p.b == b.view do return p.group
	group := gpu_layer_group(g, a.view, b.view)
	append(&g.pairs, Gpu_Pair{a = a.view, b = b.view, group = group})
	return group
}

@(private)
gpu_drop_pairs :: proc(g: ^Gpu) {
	for p in g.pairs do wgpu.BindGroupRelease(p.group)
	clear(&g.pairs)
}

// Group textures kept for later frames beyond the depth a frame needs; the
// deeper ones (a rare, deeply nested frame) go when the frame is done with
// them.
@(private)
GPU_IDLE_LAYERS :: 4

// Frames in a row a backdrop or scratch texture is kept while none needs it
// (or needs one much smaller): a frame drawn only where something else
// changed does not run the filters, and those that follow likely do again.
@(private)
GPU_IDLE_FRAMES :: 30

// A group texture is allocated in steps of this many px, so one that grows
// with an animation is not created again every frame.
@(private)
GPU_LAYER_GRAIN :: 128

// The size of the texture for a group that needs `need` px of a `frame`:
// no more than the frame, but for the levels of a large blur's pyramid
// (they reach past the box, and in a small window past the frame).
@(private)
layer_alloc :: proc(need, frame: [2]u32) -> [2]u32 {
	round :: proc(v, cap: u32) -> u32 {
		r := (v + GPU_LAYER_GRAIN - 1) / GPU_LAYER_GRAIN * GPU_LAYER_GRAIN
		return r if v > cap else min(r, cap)
	}
	return {round(need.x, frame.x), round(need.y, frame.y)}
}

// Whether texture `l` holds `n` px of a `frame` and is not much larger
// (four times the size it would be made at).
@(private)
layer_fits :: proc(l: ^Gpu_Layer, n, frame: [2]u32) -> bool {
	want := layer_alloc(n, frame)
	have, wanted := u64(l.size.x) * u64(l.size.y), u64(want.x) * u64(want.y)
	return l.texture != nil && l.size.x >= n.x && l.size.y >= n.y && have <= 4 * wanted
}

// Offscreen targets for a `size` frame: the frame texture, group textures
// holding `need[d]` px at depth d + 1 (what the biggest group there covers),
// the backdrop copy holding `backdrop` px and the first `scratches` scratch
// textures holding `scratch` px (the biggest box a backdrop copy or a filter
// chain works in; 0 when none does). All go when the size changes; group
// textures past the depth and GPU_IDLE_LAYERS go too, and one is made again
// when it is too small or much larger than needed. A backdrop or scratch
// texture the frame does not need, or needs much smaller, goes (or is made
// again) once it has been so for GPU_IDLE_FRAMES frames.
@(private)
gpu_layers :: proc(g: ^Gpu, size: [2]u32, need: [][2]u32, backdrop, scratch: [2]u32, scratches: int) {
	if g.layer_size != size {
		for &l in g.layers do gpu_release_layer(g, &l)
		clear(&g.layers)
		gpu_release_layer(g, &g.main)
		gpu_release_layer(g, &g.backdrop)
		for &l in g.scratch do gpu_release_layer(g, &l)
		g.layer_size = size
	}
	for len(g.layers) > max(len(need), GPU_IDLE_LAYERS) {
		l := pop(&g.layers)
		gpu_release_layer(g, &l)
	}
	usage := wgpu.TextureUsageFlags{.RenderAttachment, .TextureBinding, .CopySrc}
	for len(g.layers) < len(need) do append(&g.layers, Gpu_Layer{})
	for n, d in need {
		l := &g.layers[d]
		if layer_fits(l, n, size) do continue
		gpu_release_layer(g, l)
		l^ = gpu_layer(g, layer_alloc(n, size), usage)
	}
	if g.main.texture == nil do g.main = gpu_layer(g, size, usage)
	spare :: proc(g: ^Gpu, l: ^Gpu_Layer, n, frame: [2]u32, usage: wgpu.TextureUsageFlags) {
		if n.x > 0 && n.y > 0 && layer_fits(l, n, frame) {
			l.idle = 0
			return
		}
		big_enough := l.texture != nil && l.size.x >= n.x && l.size.y >= n.y
		if big_enough {
			l.idle += 1
			if l.idle <= GPU_IDLE_FRAMES do return
		}
		gpu_release_layer(g, l)
		if n.x > 0 && n.y > 0 do l^ = gpu_layer(g, layer_alloc(n, frame), usage)
	}
	spare(g, &g.backdrop, backdrop, size, {.TextureBinding, .CopyDst})
	for &l, i in g.scratch do spare(g, &l, scratch if i < scratches else {}, size, {.RenderAttachment, .TextureBinding})
}

// A bind group 0: the globals, the atlases, `images` as the image texture
// and the data texture.
@(private)
gpu_bind_group :: proc(g: ^Gpu, images: wgpu.TextureView) -> wgpu.BindGroup {
	bind_entries := [5]wgpu.BindGroupEntry {
		{binding = 0, buffer = g.globals, size = 16},
		{binding = 1, textureView = g.atlas_texture.view},
		{binding = 2, textureView = images},
		{binding = 3, sampler = g.sampler},
		{binding = 4, textureView = g.data_texture.view},
	}
	return wgpu.DeviceCreateBindGroup(g.device, &{layout = g.bind_layout, entryCount = len(bind_entries), entries = raw_data(bind_entries[:])})
}

// Makes the bind groups 0 again after the globals buffer or an atlas
// texture was replaced: the image atlas's now, a big image's at its next draw.
@(private)
gpu_rebind :: proc(g: ^Gpu) {
	wgpu.BindGroupRelease(g.bind_group)
	g.bind_group = gpu_bind_group(g, g.image_texture.view)
	for _, &t in g.big_textures {
		if t.group != nil do wgpu.BindGroupRelease(t.group)
		t.group = nil
	}
}

// Makes atlas texture `t` (texels of `format`) `rows` tall when it is
// shorter, with what it holds copied over before the frame's uploads go in
// (the slots stay where they are); `rows` 0 makes the 1x1 texture of an
// atlas holding nothing. Returns whether the texture was replaced (the bind
// groups 0 then need `gpu_rebind`).
@(private)
gpu_atlas_fit :: proc(g: ^Gpu, t: ^Gpu_Atlas_Texture, format: wgpu.TextureFormat, needed: u32, was_reset := false) -> bool {
	rows := needed
	// After a reset everything in the atlas is uploaded again: a texture
	// more than twice as tall as that needs is made again, smaller (no
	// copy), so a frame of big glyphs or images does not keep its memory.
	shrink := was_reset && t.texture != nil && max(rows, ATLAS_MIN_ROWS) * 2 < t.rows
	if t.texture != nil && rows <= t.rows && !shrink do return false
	old := t^
	if shrink {
		old.rows = 0 // nothing to copy
		rows = max(rows, ATLAS_MIN_ROWS)
	}
	size := wgpu.Extent3D{ATLAS_SIZE, rows, 1} if rows > 0 else {1, 1, 1}
	t.texture = wgpu.DeviceCreateTexture(g.device, &{
		usage = {.TextureBinding, .CopyDst, .CopySrc},
		dimension = ._2D,
		size = size,
		format = format,
		mipLevelCount = 1,
		sampleCount = 1,
	})
	t.view = wgpu.TextureCreateView(t.texture, nil)
	t.rows = rows
	if old.texture == nil do return true
	if old.rows > 0 && !gpu_lost(g) {
		// Submitted now, so it runs before the queue's writes of this frame.
		encoder := wgpu.DeviceCreateCommandEncoder(g.device, nil)
		wgpu.CommandEncoderCopyTextureToTexture(encoder, &{texture = old.texture, aspect = .All}, &{texture = t.texture, aspect = .All}, &{ATLAS_SIZE, old.rows, 1})
		cmd := wgpu.CommandEncoderFinish(encoder, nil)
		if !gpu_lost(g) do wgpu.QueueSubmit(g.queue, {cmd})
		wgpu.CommandBufferRelease(cmd)
		wgpu.CommandEncoderRelease(encoder)
	}
	wgpu.TextureViewRelease(old.view)
	wgpu.TextureRelease(old.texture)
	return true
}

// Makes the data texture `rows` tall (a power of two) when it is shorter;
// what it held is not kept (each frame writes its data again). Returns
// whether the texture was replaced (the bind groups 0 then need
// `gpu_rebind`).
@(private)
gpu_data_fit :: proc(g: ^Gpu, needed: u32) -> bool {
	t := &g.data_texture
	if t.texture != nil && needed <= t.rows do return false
	rows := max(t.rows, 1)
	for rows < needed do rows *= 2
	if t.texture != nil do gpu_release_atlas(t)
	t.texture = wgpu.DeviceCreateTexture(g.device, &{
		usage = {.TextureBinding, .CopyDst},
		dimension = ._2D,
		size = {GPU_DATA_ROW, rows, 1},
		format = .RGBA32Uint,
		mipLevelCount = 1,
		sampleCount = 1,
	})
	t.view = wgpu.TextureCreateView(t.texture, nil)
	t.rows = rows
	return true
}

@(private)
gpu_release_atlas :: proc(t: ^Gpu_Atlas_Texture) {
	wgpu.TextureViewRelease(t.view)
	wgpu.TextureRelease(t.texture)
	t^ = {}
}

// The texture of big image `b`, uploaded when it has none or one of another
// size, and what changed of it in place since (raster.image_changed) when
// it holds an older version; marked as drawn in this frame.
@(private)
gpu_big_texture :: proc(g: ^Gpu, b: Gpu_Big_Image) {
	img := b.image
	if img.drawn != nil {
		gpu_canvas_texture(g, b.key, img)
		return
	}
	t, found := g.big_textures[b.key]
	part := b.part != {}
	size := image_part_texels(b.part) if part else image_texels(img, b.mipped)
	stale := [4]int{0, 0, img.w, img.h}
	if !found || t.size != size {
		if found do gpu_release_big(&t)
		t.size = size
		t.texture = wgpu.DeviceCreateTexture(g.device, &{
			usage = {.TextureBinding, .CopyDst},
			dimension = ._2D,
			size = {u32(size.x), u32(size.y), 1},
			format = .RGBA8Unorm,
			mipLevelCount = 1,
			sampleCount = 1,
		})
		t.view = wgpu.TextureCreateView(t.texture, nil)
	} else {
		stale = image_stale(img, t.version)
	}
	writes := make([dynamic]Image_Upload, context.temp_allocator)
	if !part do image_writes(&writes, img, {}, b.mipped, stale)
	else do image_part_writes(&writes, img, b.level, b.part, stale)
	t.image = img
	for w in writes do gpu_write_image(g, t.texture, w)
	if len(writes) > 0 do g.stats.uploads += 1
	t.version = img.version
	t.used = g.frame_no
	g.big_textures[b.key] = t
}

// Writes `u` (texels `stride` to a row) into `texture` (counted in the
// stats' bytes; the caller counts the upload).
@(private)
gpu_write_image :: proc(g: ^Gpu, texture: wgpu.Texture, u: Image_Upload) {
	stride := u.stride if u.stride > 0 else u.w
	n := (int(u.h) - 1) * int(stride) + int(u.w)
	wgpu.QueueWriteTexture(
		g.queue,
		&{texture = texture, origin = {u32(u.x), u32(u.y), 0}, aspect = .All},
		raw_data(u.data),
		uint(n * 4),
		&{bytesPerRow = u32(stride) * 4, rowsPerImage = u32(u.h)},
		&{u32(u.w), u32(u.h), 1},
	)
	g.stats.bytes += int(u.w) * int(u.h) * 4
}

@(private)
gpu_release_big :: proc(t: ^Gpu_Big_Texture) {
	if t.group != nil do wgpu.BindGroupRelease(t.group)
	wgpu.TextureViewRelease(t.view)
	wgpu.TextureRelease(t.texture)
	t^ = {}
}

// Releases the image textures the frame did not draw.
@(private)
gpu_sweep_big_textures :: proc(g: ^Gpu) {
	gone := make([dynamic]u64, context.temp_allocator)
	for key, t in g.big_textures do if t.used != g.frame_no do append(&gone, key)
	for key in gone {
		t := g.big_textures[key]
		gpu_release_big(&t)
		delete_key(&g.big_textures, key)
	}
}

@(private)
gpu_destroy :: proc(g: ^Gpu) {
	if g.instance == nil do return
	for s in Gpu_Shader do gpu_made(g, s)
	if g.ready {
		wgpu.BindGroupRelease(g.bind_group)
		wgpu.BindGroupRelease(g.empty_group)
		gpu_release_atlas(&g.atlas_texture)
		gpu_release_atlas(&g.image_texture)
		gpu_release_atlas(&g.data_texture)
		wgpu.SamplerRelease(g.sampler)
		for &l in g.layers do gpu_release_layer(g, &l)
		gpu_release_layer(g, &g.main)
		gpu_release_layer(g, &g.backdrop)
		for &l in g.scratch do gpu_release_layer(g, &l)
		gpu_release_layer(g, &g.empty)
		if g.instances != nil do wgpu.BufferRelease(g.instances)
		wgpu.BufferRelease(g.globals)
		for p in g.pipelines do if p != nil do wgpu.RenderPipelineRelease(p)
		wgpu.PipelineLayoutRelease(g.layout)
		wgpu.BindGroupLayoutRelease(g.bind_layout)
		wgpu.BindGroupLayoutRelease(g.layer_layout)
		wgpu.ShaderModuleRelease(g.module)
		wgpu.QueueRelease(g.queue)
		for _, &t in g.big_textures do gpu_release_big(&t)
		delete(g.big_textures)
		delete(g.layers)
		gpu_drop_pairs(g)
		delete(g.pairs)
		gpu_cpu_destroy(g)
	}
	if g.device != nil do wgpu.DeviceRelease(g.device)
	if g.adapter != nil do wgpu.AdapterRelease(g.adapter)
	if g.surface != nil do wgpu.SurfaceRelease(g.surface)
	wgpu.InstanceRelease(g.instance)
	if s := g.status; s != nil { // (last: the calls above may still report to it)
		s.refs -= 1
		if s.refs == 0 do free(s, s.allocator)
	}
	g^ = {}
}

// Mailbox when the surface supports it: each frame replaces the one waiting
// to be shown, so presenting never blocks and a window the compositor is not
// showing (another workspace, scrolled away) still shows the latest frame
// once visible. Gler draws only on change, so this costs nothing. FIFO
// (always available) otherwise. The next frame is drawn whole.
@(private)
gpu_configure :: proc(g: ^Gpu, size: [2]u32) {
	if g.surface == nil || size.x == 0 || size.y == 0 do return
	if g.max_side != 0 && max(size.x, size.y) > g.max_side {
		g.unfit = true
		return
	}
	g.history.valid = false
	mode := wgpu.PresentMode.Fifo
	format := GPU_FORMAT
	alpha := wgpu.CompositeAlphaMode.Opaque
	if caps, status := wgpu.SurfaceGetCapabilities(g.surface, g.adapter); status == .Success {
		for m in caps.presentModes[:caps.presentModeCount] do if m == .Mailbox do mode = .Mailbox
		format = surface_format(caps.formats[:caps.formatCount])
		// (Android has only what the window is, which is opaque.)
		modes := caps.alphaModes[:caps.alphaModeCount]
		if len(modes) > 0 && !slice.contains(modes, alpha) do alpha = modes[0]
		wgpu.SurfaceCapabilitiesFreeMembers(caps)
	}
	if format != g.config.format && g.pipelines[.Present] != nil {
		wgpu.RenderPipelineRelease(g.pipelines[.Present])
		g.pipelines[.Present] = nil
	}
	g.config = wgpu.SurfaceConfiguration {
		device      = g.device,
		usage       = {.RenderAttachment},
		format      = format,
		width       = size.x,
		height      = size.y,
		presentMode = mode,
		alphaMode   = alpha,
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

// Uploads what the frame needs and records its draws into `encoder` (made
// by the caller before anything else: see `Gpu.lost`): the part of the frame
// texture `damage` covers (all of it when the texture is new), then the
// whole frame texture into `view`, a texture of `format`. The frame painted into `draw` (with
// `arena`) becomes the history the next one's damage is found by
// (draw_damage, run on it before), which hands back another list and arena
// to paint into.
@(private)
gpu_encode :: proc(g: ^Gpu, encoder: wgpu.CommandEncoder, draw: ^[dynamic]Draw_Cmd, arena: ^mem.Dynamic_Arena, size: [2]u32, view: wgpu.TextureView, format: wgpu.TextureFormat, damage: Damage) -> wgpu.CommandBuffer {
	f := &g.frame
	dmg := damage
	if g.main.texture == nil || g.layer_size != size do dmg.full = true // a new frame texture holds nothing yet
	build_instances(draw[:], g.history.next[:], dmg, &g.atlas, &g.images, f, size)
	validate_ops(f.ops[:], len(f.instances))
	// The pipelines it is the first to need: made together.
	for op in f.ops do #partial switch op.kind {
	case .Draw: gpu_make(g, op.shader)
	case .Filter: gpu_make(g, .Filter)
	case .Composite: gpu_make(g, .Layer if op.blend == .Normal else .Blend)
	}
	g.stats = {}
	g.frame_no += 1
	if f.damage.full {
		g.stats.drawn_px = int(size.x) * int(size.y)
	} else {
		for r in f.damage.rects[:f.damage.count] do g.stats.drawn_px += int(r.w) * int(r.h)
	}
	// The atlases' textures grow to hold the new slots (keeping the others).
	rebind := gpu_atlas_fit(g, &g.atlas_texture, .R8Unorm, atlas_rows(&g.atlas), g.atlas.was_reset)
	rebind |= gpu_atlas_fit(g, &g.image_texture, .RGBA8Unorm, atlas_rows(&g.images), g.images.was_reset)
	g.atlas.was_reset, g.images.was_reset = false, false
	// The frame's data: whole rows, then what is left of the last.
	rebind |= gpu_data_fit(g, gpu_data_rows(len(f.data)))
	if full := len(f.data) / GPU_DATA_ROW; full > 0 {
		wgpu.QueueWriteTexture(
			g.queue,
			&{texture = g.data_texture.texture, aspect = .All},
			raw_data(f.data),
			uint(full * GPU_DATA_ROW * 16),
			&{bytesPerRow = GPU_DATA_ROW * 16, rowsPerImage = u32(full)},
			&{GPU_DATA_ROW, u32(full), 1},
		)
	}
	if rest := len(f.data) % GPU_DATA_ROW; rest > 0 {
		row := len(f.data) / GPU_DATA_ROW
		wgpu.QueueWriteTexture(
			g.queue,
			&{texture = g.data_texture.texture, origin = {0, u32(row), 0}, aspect = .All},
			raw_data(f.data[row * GPU_DATA_ROW:]),
			uint(rest * 16),
			&{bytesPerRow = u32(rest) * 16, rowsPerImage = 1},
			&{u32(rest), 1, 1},
		)
	}
	for r in atlas_regions(f.uploads[:], u8) {
		wgpu.QueueWriteTexture(
			g.queue,
			&{texture = g.atlas_texture.texture, origin = {u32(r.x), u32(r.y), 0}, aspect = .All},
			raw_data(r.data),
			uint(len(r.data)),
			&{bytesPerRow = u32(r.w), rowsPerImage = u32(r.h)},
			&{u32(r.w), u32(r.h), 1},
		)
		g.stats.uploads += 1
		g.stats.bytes += len(r.data)
	}
	for r in atlas_regions(f.image_uploads[:], [4]u8) {
		wgpu.QueueWriteTexture(
			g.queue,
			&{texture = g.image_texture.texture, origin = {u32(r.x), u32(r.y), 0}, aspect = .All},
			raw_data(r.data),
			uint(len(r.data) * 4),
			&{bytesPerRow = u32(r.w) * 4, rowsPerImage = u32(r.h)},
			&{u32(r.w), u32(r.h), 1},
		)
		g.stats.uploads += 1
		g.stats.bytes += len(r.data) * 4
	}
	for p in f.image_patches {
		gpu_write_image(g, g.image_texture.texture, p)
		g.stats.uploads += 1
	}
	for b in f.big do gpu_big_texture(g, b)
	// Images left out of a partial frame are still on it: their textures
	// stay (with or without the mip column).
	if !f.damage.full && len(g.big_textures) > 0 do for cmd, k in draw[:] {
		d, is_image := cmd.(Draw_Image)
		if !is_image do continue
		if image_large(d.image) {
			// (One that was drawn again took the tiles it shows: gpu_big_texture.)
			if !damage_hits(&f.damage, g.history.next[k].bounds) do for _, &t in g.big_textures do if t.image == d.image do t.used = g.frame_no
			continue
		}
		for key in ([2]u64{image_key(d.image), image_key(d.image) | IMAGE_MIPPED}) {
			if t, found := g.big_textures[key]; found {
				t.used = g.frame_no
				g.big_textures[key] = t
			}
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
	// box), and the backdrop copy and the scratch textures (the biggest box
	// copied, the biggest a filter chain works in, and how many it takes),
	// and how many passes there are (each has its own globals).
	need := make([dynamic][2]u32, context.temp_allocator)
	passes: u32 = 1 // the frame texture onto the target
	backdrop, scratch: [2]u32
	scratches := 0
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
			b := op.bounds
			backdrop = {max(backdrop.x, b[2] - b[0]), max(backdrop.y, b[3] - b[1])}
		case .Filter:
			passes += 1
			r := f.regions[op.dst.region]
			scratch = {max(scratch.x, r[2] - r[0]), max(scratch.y, r[3] - r[1])}
			scratches = max(scratches, int(op.dst.index) + 1)
		}
	}
	if passes > g.globals_cap {
		wgpu.BufferRelease(g.globals)
		for g.globals_cap < passes do g.globals_cap *= 2
		g.globals = wgpu.DeviceCreateBuffer(g.device, &{usage = {.Uniform, .CopyDst}, size = u64(g.globals_cap * GLOBALS_STRIDE)})
		rebind = true
	}
	if rebind do gpu_rebind(g)
	gpu_layers(g, size, need[:], backdrop, scratch, scratches)

	// Each pass's globals (in the first 16 bytes of its slot), written to the
	// buffer at once when all are known.
	globals := make([][GLOBALS_STRIDE / 16][4]f32, passes, context.temp_allocator)
	slot: u32
	// A pass on `t`: its size and corner go to its own slot of the globals.
	begin :: proc(g: ^Gpu, encoder: wgpu.CommandEncoder, t: Gpu_Target, load: wgpu.LoadOp, clear: wgpu.Color, count: int, globals: [][GLOBALS_STRIDE / 16][4]f32, slot: ^u32) -> wgpu.RenderPassEncoder {
		globals[slot^][0] = {f32(t.size.x), f32(t.size.y), f32(t.origin.x), f32(t.origin.y)}
		g.pass_globals = slot^ * GLOBALS_STRIDE
		slot^ += 1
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
		wgpu.RenderPassEncoderSetBindGroup(pass, 0, g.bind_group, {g.pass_globals})
		wgpu.RenderPassEncoderSetBindGroup(pass, 1, g.empty_group)
		wgpu.RenderPassEncoderSetVertexBuffer(pass, 0, g.instances, 0, u64(count * size_of(Gpu_Instance)))
		return pass
	}
	end :: proc(pass: wgpu.RenderPassEncoder) {
		wgpu.RenderPassEncoderEnd(pass)
		wgpu.RenderPassEncoderRelease(pass)
	}
	// A step's texture, its texel (0, 0) at its region's corner.
	tex :: proc(g: ^Gpu, regions: [][4]u32, r: Gpu_Ref) -> Gpu_Target {
		l: ^Gpu_Layer
		switch r.kind {
		case .Frame:    l = &g.main
		case .Layer:    l = &g.layers[r.index - 1]
		case .Backdrop: l = &g.backdrop
		case .Scratch:  l = &g.scratch[r.index]
		}
		return {view = l.view, texture = l.texture, layer = l, size = l.size, origin = {regions[r.region][0], regions[r.region][1]}}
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
	pass: wgpu.RenderPassEncoder
	on_frame := false // the open pass draws on the frame
	shader: Maybe(Gpu_Shader) // what the open pass has set
	for op in f.ops {
		switch op.kind {
		case .Draw:
			if op.shader != shader do gpu_use(g, pass, op.shader)
			shader = op.shader
			if op.image == 0 {
				draw_in(pass, &f.damage, on_frame, op.first, op.count)
				break
			}
			// An image with a texture of its own: group 0 with it as the images.
			key := f.big[op.image - 1].key
			t := g.big_textures[key]
			if t.group == nil {
				t.group = gpu_bind_group(g, t.view)
				g.big_textures[key] = t
			}
			wgpu.RenderPassEncoderSetBindGroup(pass, 0, t.group, {g.pass_globals})
			draw_in(pass, &f.damage, on_frame, op.first, op.count)
			wgpu.RenderPassEncoderSetBindGroup(pass, 0, g.bind_group, {g.pass_globals})
		case .Open:
			t := tex(g, f.regions[:], op.dst)
			on_frame = op.dst.kind == .Frame
			clear := wgpu.Color{1, 1, 1, 1} if on_frame else {0, 0, 0, 0}
			pass = begin(g, encoder, t, .Clear if op.clear else .Load, clear, count, globals, &slot)
			shader = nil
		case .Close:
			end(pass)
		case .Filter:
			dst := tex(g, f.regions[:], op.dst)
			src := tex(g, f.regions[:], op.src)
			aux := tex(g, f.regions[:], op.aux)
			p := begin(g, encoder, dst, .Clear, {0, 0, 0, 0}, count, globals, &slot)
			gpu_use(g, p, .Filter)
			wgpu.RenderPassEncoderSetBindGroup(p, 1, gpu_pair(g, src.layer, aux.layer))
			wgpu.RenderPassEncoderDraw(p, 6, 1, 0, u32(op.first))
			end(p)
		case .Copy:
			from := tex(g, f.regions[:], op.src)
			to := tex(g, f.regions[:], op.dst)
			// The part of the box the source texture covers (all of it,
			// unless a group's box was drawn short).
			b := op.bounds
			x0, y0 := max(b[0], from.origin.x), max(b[1], from.origin.y)
			x1, y1 := min(b[2], from.origin.x + from.size.x), min(b[3], from.origin.y + from.size.y)
			if x1 > x0 && y1 > y0 {
				wgpu.CommandEncoderCopyTextureToTexture(
					encoder,
					&{texture = from.texture, origin = {x0 - from.origin.x, y0 - from.origin.y, 0}, aspect = .All},
					&{texture = to.texture, origin = {x0 - to.origin.x, y0 - to.origin.y, 0}, aspect = .All},
					&{x1 - x0, y1 - y0, 1},
				)
			}
		case .Composite:
			src := tex(g, f.regions[:], op.src)
			shader = .Layer if op.blend == .Normal else .Blend
			gpu_use(g, pass, shader.?)
			wgpu.RenderPassEncoderSetBindGroup(pass, 1, gpu_pair(g, src.layer, &g.backdrop if g.backdrop.texture != nil else &g.empty))
			draw_in(pass, &f.damage, on_frame, op.first, 1)
			wgpu.RenderPassEncoderSetBindGroup(pass, 1, g.empty_group)
		}
	}
	// The frame texture onto the target.
	pass = begin(g, encoder, {view = view, size = size}, .Clear, {f64(g.margin.r) / 255, f64(g.margin.g) / 255, f64(g.margin.b) / 255, 1}, count, globals, &slot)
	// (The surface's top-left is left and above the frame's.)
	if g.place != {} do globals[slot - 1][0] = {f32(g.config.width), f32(g.config.height), -f32(g.place.x), -f32(g.place.y)}
	gpu_use(g, pass, .Layer if format == GPU_FORMAT else .Present)
	wgpu.RenderPassEncoderSetBindGroup(pass, 1, gpu_pair(g, &g.main, &g.empty))
	wgpu.RenderPassEncoderDraw(pass, 6, 1, 0, u32(count - 1))
	end(pass)
	wgpu.QueueWriteBuffer(g.queue, g.globals, 0, raw_data(globals), uint(slot * GLOBALS_STRIDE))
	cmd := wgpu.CommandEncoderFinish(encoder, nil)
	for l in g.layers do g.stats.layer_bytes += int(l.size.x * l.size.y) * 4
	draw_history_keep(&g.history, draw, arena)
	return cmd
}

// Draws the frame painted into `draw` (with `arena`, both handed to the
// history: gpu_encode) to the window surface, drawing again the part of the
// frame texture `damage` covers, and times it into `perf`. Returns false
// when the frame is not on the screen: the surface had to be configured
// again, the window is not visible (`occluded`), or the device or surface
// was lost (`lost`: the owner starts the GPU again); the caller tries again
// (the frame texture and its history still hold the last frame drawn, so
// the next one is drawn over it as usual).
@(private)
gpu_present :: proc(g: ^Gpu, draw: ^[dynamic]Draw_Cmd, arena: ^mem.Dynamic_Arena, damage: Damage, perf: ^Perf) -> bool {
	if gpu_lost(g) || g.config.width == 0 do return false // (not configured: no pixels yet)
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
			g.waited = time.tick_since(waited)
			g.has_in_flight = false
		}
	}
	// The frame's encoder comes first: making it is what finds a lost device
	// (Gpu.lost) before the surface is asked for a texture.
	encoder := wgpu.DeviceCreateCommandEncoder(g.device, nil)
	defer wgpu.CommandEncoderRelease(encoder)
	if gpu_lost(g) do return false
	st := wgpu.SurfaceGetCurrentTexture(g.surface)
	switch st.status {
	case .SuccessOptimal, .SuccessSuboptimal:
	case .Timeout, .Outdated:
		// The surface is configured again; the window retries soon (window_wait).
		if st.texture != nil do wgpu.TextureRelease(st.texture)
		gpu_configure(g, {g.config.width, g.config.height})
		return false
	case .Lost:
		// The surface must be made again: the GPU starts again with a new
		// one (window_gpu_recover).
		if st.texture != nil do wgpu.TextureRelease(st.texture)
		g.lost = true
		return false
	case .Occluded:
		g.occluded = true
		if st.texture != nil do wgpu.TextureRelease(st.texture)
		return false
	case .Error:
		if !g.present_error do fmt.eprintln("gler: cannot get the window's surface texture")
		g.present_error = true
		return false
	}
	g.present_error, g.occluded = false, false
	defer wgpu.TextureRelease(st.texture)
	view := wgpu.TextureCreateView(st.texture, nil)
	defer wgpu.TextureViewRelease(view)
	t := time.tick_now()
	cmd := gpu_encode(g, encoder, draw, arena, g.frame_size, view, g.config.format, damage)
	perf_add(perf, .Encode, t)
	defer wgpu.CommandBufferRelease(cmd)
	if gpu_lost(g) do return false // found while encoding: nothing goes to the device
	t = time.tick_now()
	when ODIN_OS != .JS {
		g.in_flight = wgpu.QueueSubmitForIndex(g.queue, {cmd})
		g.has_in_flight = g.in_flight != 0
		// Nothing submitted: the device was lost (a library that reports it,
		// GLER_WGPU_REPORTS_LOSS; one that does not aborts in the call).
		if g.in_flight == 0 {
			gpu_device_lost(g)
			return false
		}
	} else {
		wgpu.QueueSubmit(g.queue, {cmd})
	}
	if shown := wgpu.SurfacePresent(g.surface); ODIN_OS != .JS && shown != .Success {
		g.lost = true
		return false
	}
	perf_add(perf, .Submit, t)
	perf_drawn(perf, &g.frame, g.frame_size)
	return true
}

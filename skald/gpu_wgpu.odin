package skald

import "base:runtime"
import "core:fmt"
import "vendor:wgpu"

// wgpu backend: draws the instances from gpu.odin with one pipeline, in one
// instanced draw per run between groups. A group draws into an offscreen
// texture of its nesting depth, then one quad composites it onto the target
// under it. Targets a window surface or an offscreen texture.

@(private)
UI_SHADER :: #load("shaders/ui.wgsl", string)

// BGRA8Unorm (not sRGB): blending happens on gamma-encoded values, like the
// CPU rasterizer and browsers, so both renderers produce the same pixels.
@(private)
GPU_FORMAT :: wgpu.TextureFormat.BGRA8Unorm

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
	globals:       wgpu.Buffer,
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
	batch:         [dynamic]Gpu_Instance,
	ops:           [dynamic]Gpu_Op,
	uploads:       [dynamic]Atlas_Upload,
	image_uploads: [dynamic]Image_Upload,
	// Offscreen targets at the frame's size: one per group depth, the frame
	// itself (when a blend mode or a backdrop reads it), the backdrop copy,
	// four scratch textures for filters; `empty` binds group 1 for
	// everything else, `transient` bind groups live for one frame.
	layers:        [dynamic]Gpu_Layer,
	main:          Gpu_Layer,
	backdrop:      Gpu_Layer,
	scratch:       [4]Gpu_Layer,
	empty:         Gpu_Layer,
	transient:     [dynamic]wgpu.BindGroup,
	layer_size:    [2]u32,
	allocator:     runtime.Allocator,
	// The last window frame submitted (desktop): the next one waits for it.
	in_flight:     wgpu.SubmissionIndex,
	has_in_flight: bool,
}

// A texture and its view; `group` binds it (and the backdrop) as group 1.
@(private)
Gpu_Layer :: struct {
	texture: wgpu.Texture,
	view:    wgpu.TextureView,
	group:   wgpu.BindGroup,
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
		{binding = 0, visibility = {.Vertex, .Fragment}, buffer = {type = .Uniform, minBindingSize = 16}},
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
	pipeline := wgpu.RenderPipelineDescriptor {
		layout = g.layout,
		vertex = {module = g.module, entryPoint = "vs_main", bufferCount = 1, buffers = &vertex_buffer},
		fragment = &{
			module = g.module,
			entryPoint = "fs_main",
			targetCount = 1,
			targets = &wgpu.ColorTargetState{format = GPU_FORMAT, blend = &blend, writeMask = wgpu.ColorWriteMaskFlags_All},
		},
		primitive = {topology = .TriangleList},
		multisample = {count = 1, mask = 0xFFFFFFFF},
	}
	g.pipeline = wgpu.DeviceCreateRenderPipeline(g.device, &pipeline)
	pipeline.fragment = &{
		module = g.module,
		entryPoint = "fs_main",
		targetCount = 1,
		targets = &wgpu.ColorTargetState{format = GPU_FORMAT, writeMask = wgpu.ColorWriteMaskFlags_All},
	}
	g.overwrite = wgpu.DeviceCreateRenderPipeline(g.device, &pipeline)

	g.globals = wgpu.DeviceCreateBuffer(g.device, &{usage = {.Uniform, .CopyDst}, size = 16})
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
	g.batch = make([dynamic]Gpu_Instance, g.allocator)
	g.ops = make([dynamic]Gpu_Op, g.allocator)
	g.layers = make([dynamic]Gpu_Layer, g.allocator)
	g.transient = make([dynamic]wgpu.BindGroup, g.allocator)
	g.uploads = make([dynamic]Atlas_Upload, g.allocator)
	g.image_uploads = make([dynamic]Image_Upload, g.allocator)
	g.ready = true
	return ""
}

// A `size` texture in the frame's format.
@(private)
gpu_layer :: proc(g: ^Gpu, size: [2]u32, usage: wgpu.TextureUsageFlags) -> Gpu_Layer {
	l: Gpu_Layer
	l.texture = wgpu.DeviceCreateTexture(g.device, &{usage = usage, dimension = ._2D, size = {size.x, size.y, 1}, format = GPU_FORMAT, mipLevelCount = 1, sampleCount = 1})
	l.view = wgpu.TextureCreateView(l.texture, nil)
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
// them, a full-window texture each.
@(private)
GPU_IDLE_LAYERS :: 4

// Offscreen targets for a `size` frame: `depth` group textures, the frame
// texture when `main`, the scratch textures when `scratch`. All go when the
// size changes; group textures past `depth` and GPU_IDLE_LAYERS go too.
@(private)
gpu_layers :: proc(g: ^Gpu, size: [2]u32, depth: int, main, scratch: bool) {
	if g.layer_size != size {
		for &l in g.layers do gpu_release_layer(&l)
		clear(&g.layers)
		gpu_release_layer(&g.main)
		gpu_release_layer(&g.backdrop)
		for &l in g.scratch do gpu_release_layer(&l)
		g.layer_size = size
	}
	for len(g.layers) > max(depth, GPU_IDLE_LAYERS) {
		l := pop(&g.layers)
		gpu_release_layer(&l)
	}
	if g.backdrop.texture == nil do g.backdrop = gpu_layer(g, size, {.TextureBinding, .CopyDst})
	usage := wgpu.TextureUsageFlags{.RenderAttachment, .TextureBinding, .CopySrc}
	for len(g.layers) < depth {
		l := gpu_layer(g, size, usage)
		l.group = gpu_layer_group(g, l.view, g.backdrop.view)
		append(&g.layers, l)
	}
	if main && g.main.texture == nil {
		g.main = gpu_layer(g, size, usage)
		g.main.group = gpu_layer_group(g, g.main.view, g.backdrop.view)
	}
	if scratch && g.scratch[0].texture == nil {
		for &l in g.scratch do l = gpu_layer(g, size, {.RenderAttachment, .TextureBinding})
	}
}

// (Re)creates the image texture at `size` square and the bind group using it.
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
	bind_entries := [4]wgpu.BindGroupEntry {
		{binding = 0, buffer = g.globals, size = 16},
		{binding = 1, textureView = g.atlas_view},
		{binding = 2, textureView = g.image_view},
		{binding = 3, sampler = g.sampler},
	}
	g.bind_group = wgpu.DeviceCreateBindGroup(g.device, &{layout = g.bind_layout, entryCount = len(bind_entries), entries = raw_data(bind_entries[:])})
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
		wgpu.PipelineLayoutRelease(g.layout)
		wgpu.BindGroupLayoutRelease(g.bind_layout)
		wgpu.BindGroupLayoutRelease(g.layer_layout)
		wgpu.ShaderModuleRelease(g.module)
		wgpu.QueueRelease(g.queue)
		delete(g.atlas.slots)
		delete(g.images.slots)
		delete(g.batch)
		delete(g.ops)
		delete(g.layers)
		delete(g.transient)
		delete(g.uploads)
		delete(g.image_uploads)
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
// (always available) otherwise.
@(private)
gpu_configure :: proc(g: ^Gpu, size: [2]u32) {
	if g.surface == nil || size.x == 0 || size.y == 0 do return
	mode := wgpu.PresentMode.Fifo
	if caps, status := wgpu.SurfaceGetCapabilities(g.surface, g.adapter); status == .Success {
		for m in caps.presentModes[:caps.presentModeCount] do if m == .Mailbox do mode = .Mailbox
		wgpu.SurfaceCapabilitiesFreeMembers(caps)
	}
	g.config = wgpu.SurfaceConfiguration {
		device      = g.device,
		usage       = {.RenderAttachment},
		format      = GPU_FORMAT,
		width       = size.x,
		height      = size.y,
		presentMode = mode,
		alphaMode   = .Opaque,
	}
	wgpu.SurfaceConfigure(g.surface, &g.config)
}

// Uploads what the frame needs and records its draws into `view`.
@(private)
gpu_encode :: proc(g: ^Gpu, draw: []Draw_Cmd, size: [2]u32, view: wgpu.TextureView) -> wgpu.CommandBuffer {
	build_instances(draw, &g.atlas, &g.images, &g.batch, &g.ops, &g.uploads, &g.image_uploads, size)
	validate_ops(g.ops[:], len(g.batch))
	for u in g.uploads {
		wgpu.QueueWriteTexture(
			g.queue,
			&{texture = g.atlas_texture, origin = {u32(u.x), u32(u.y), 0}, aspect = .All},
			raw_data(u.data),
			uint(len(u.data)),
			&{bytesPerRow = u32(u.w), rowsPerImage = u32(u.h)},
			&{u32(u.w), u32(u.h), 1},
		)
	}
	if len(g.image_uploads) > 0 && g.image_size < ATLAS_SIZE do gpu_image_texture(g, ATLAS_SIZE)
	for u in g.image_uploads {
		wgpu.QueueWriteTexture(
			g.queue,
			&{texture = g.image_texture, origin = {u32(u.x), u32(u.y), 0}, aspect = .All},
			raw_data(u.data),
			uint(len(u.data) * 4),
			&{bytesPerRow = u32(u.w) * 4, rowsPerImage = u32(u.h)},
			&{u32(u.w), u32(u.h), 1},
		)
	}
	globals := [4]f32{f32(size.x), f32(size.y), 0, 0}
	wgpu.QueueWriteBuffer(g.queue, g.globals, 0, &globals, size_of(globals))

	count := len(g.batch)
	if count > g.instances_cap {
		if g.instances != nil do wgpu.BufferRelease(g.instances)
		g.instances_cap = max(g.instances_cap, 256)
		for g.instances_cap < count do g.instances_cap *= 2
		g.instances = wgpu.DeviceCreateBuffer(g.device, &{usage = {.Vertex, .CopyDst}, size = u64(g.instances_cap * size_of(Gpu_Instance))})
	}
	wgpu.QueueWriteBuffer(g.queue, g.instances, 0, raw_data(g.batch), uint(count * size_of(Gpu_Instance)))

	// How deep surfaces nest, whether filters run, and whether a step reads
	// the frame itself: then the frame draws offscreen (a surface cannot be
	// copied from).
	deepest, reads_frame, filters := 0, false, false
	for op in g.ops {
		#partial switch op.kind {
		case .Open:
			if op.dst.kind == .Layer do deepest = max(deepest, int(op.dst.index))
		case .Copy:
			reads_frame ||= op.src.kind == .Frame
		case .Filter:
			filters = true
		}
	}
	if deepest > 0 || reads_frame || filters || len(g.layers) > GPU_IDLE_LAYERS do gpu_layers(g, size, deepest, reads_frame, filters)

	encoder := wgpu.DeviceCreateCommandEncoder(g.device, nil)
	defer wgpu.CommandEncoderRelease(encoder)
	begin :: proc(g: ^Gpu, encoder: wgpu.CommandEncoder, view: wgpu.TextureView, load: wgpu.LoadOp, clear: wgpu.Color, count: int) -> wgpu.RenderPassEncoder {
		pass := wgpu.CommandEncoderBeginRenderPass(encoder, &{
			colorAttachmentCount = 1,
			colorAttachments = &wgpu.RenderPassColorAttachment {
				view = view,
				loadOp = load,
				storeOp = .Store,
				depthSlice = wgpu.DEPTH_SLICE_UNDEFINED,
				clearValue = clear,
			},
		})
		wgpu.RenderPassEncoderSetPipeline(pass, g.pipeline)
		wgpu.RenderPassEncoderSetBindGroup(pass, 0, g.bind_group)
		wgpu.RenderPassEncoderSetBindGroup(pass, 1, g.empty.group)
		wgpu.RenderPassEncoderSetVertexBuffer(pass, 0, g.instances, 0, u64(count * size_of(Gpu_Instance)))
		return pass
	}
	end :: proc(pass: wgpu.RenderPassEncoder) {
		wgpu.RenderPassEncoderEnd(pass)
		wgpu.RenderPassEncoderRelease(pass)
	}
	// A step's texture (the frame: drawn offscreen when it is read).
	tex :: proc(g: ^Gpu, r: Gpu_Ref, view: wgpu.TextureView, reads_frame: bool) -> (wgpu.TextureView, wgpu.Texture, ^Gpu_Layer) {
		switch r.kind {
		case .Frame:
			if reads_frame do return g.main.view, g.main.texture, &g.main
			return view, nil, nil
		case .Layer:
			l := &g.layers[r.index - 1]
			return l.view, l.texture, l
		case .Backdrop:
			return g.backdrop.view, g.backdrop.texture, &g.backdrop
		case .Scratch:
			l := &g.scratch[r.index]
			return l.view, l.texture, l
		}
		return nil, nil, nil
	}
	// Group 1 with `a` and `b` (a layer's prebuilt one with the backdrop).
	pair :: proc(g: ^Gpu, a, b: ^Gpu_Layer) -> wgpu.BindGroup {
		if b == &g.backdrop && a.group != nil do return a.group
		bg := gpu_layer_group(g, a.view, b.view)
		append(&g.transient, bg)
		return bg
	}
	pass: wgpu.RenderPassEncoder
	for op in g.ops {
		switch op.kind {
		case .Draw:
			wgpu.RenderPassEncoderDraw(pass, 6, u32(op.count), 0, u32(op.first))
		case .Open:
			v, _, _ := tex(g, op.dst, view, reads_frame)
			clear := wgpu.Color{1, 1, 1, 1} if op.dst.kind == .Frame else {0, 0, 0, 0}
			pass = begin(g, encoder, v, .Clear if op.clear else .Load, clear, count)
		case .Close:
			end(pass)
		case .Filter:
			v, _, _ := tex(g, op.dst, view, reads_frame)
			_, _, src := tex(g, op.src, view, reads_frame)
			_, _, aux := tex(g, op.aux, view, reads_frame)
			p := begin(g, encoder, v, .Clear, {0, 0, 0, 0}, count)
			wgpu.RenderPassEncoderSetPipeline(p, g.overwrite)
			wgpu.RenderPassEncoderSetBindGroup(p, 1, pair(g, src, aux))
			wgpu.RenderPassEncoderDraw(p, 6, 1, 0, u32(op.first))
			end(p)
		case .Copy:
			_, from, _ := tex(g, op.src, view, reads_frame)
			b := op.bounds
			wgpu.CommandEncoderCopyTextureToTexture(
				encoder,
				&{texture = from, origin = {b[0], b[1], 0}, aspect = .All},
				&{texture = g.backdrop.texture, origin = {b[0], b[1], 0}, aspect = .All},
				&{b[2] - b[0], b[3] - b[1], 1},
			)
		case .Composite:
			_, _, src := tex(g, op.src, view, reads_frame)
			if op.blend != .Normal do wgpu.RenderPassEncoderSetPipeline(pass, g.overwrite)
			wgpu.RenderPassEncoderSetBindGroup(pass, 1, pair(g, src, &g.backdrop))
			wgpu.RenderPassEncoderDraw(pass, 6, 1, 0, u32(op.first))
			wgpu.RenderPassEncoderSetPipeline(pass, g.pipeline)
			wgpu.RenderPassEncoderSetBindGroup(pass, 1, g.empty.group)
		}
	}
	if reads_frame {
		// The frame, drawn offscreen, onto the target.
		pass = begin(g, encoder, view, .Clear, {1, 1, 1, 1}, count)
		wgpu.RenderPassEncoderSetBindGroup(pass, 1, g.main.group)
		wgpu.RenderPassEncoderDraw(pass, 6, 1, 0, u32(count - 1))
		end(pass)
	}
	cmd := wgpu.CommandEncoderFinish(encoder, nil)
	for bg in g.transient do wgpu.BindGroupRelease(bg)
	clear(&g.transient)
	return cmd
}

// Draws one frame to the window surface. Returns false when the surface must
// be reconfigured (the caller redraws next time).
@(private)
gpu_present :: proc(g: ^Gpu, draw: []Draw_Cmd) -> bool {
	// One frame in flight: Mailbox presents never block, so without this a
	// burst of input (a touchpad, a free-spinning wheel) queues frames faster
	// than the GPU draws them and the screen falls behind. Waiting here lets
	// the input that arrives meanwhile go into the next frame. Browsers pace
	// frames themselves.
	when ODIN_OS != .JS {
		if g.has_in_flight {
			wgpu.DevicePoll(g.device, true, &g.in_flight)
			g.has_in_flight = false
		}
	}
	st := wgpu.SurfaceGetCurrentTexture(g.surface)
	switch st.status {
	case .SuccessOptimal, .SuccessSuboptimal:
	case .Timeout, .Outdated, .Lost:
		if st.texture != nil do wgpu.TextureRelease(st.texture)
		gpu_configure(g, {g.config.width, g.config.height})
		return false
	case .Occluded:
		return true
	case .Error:
		fmt.eprintln("skald: cannot get the window's surface texture")
		return false
	}
	defer wgpu.TextureRelease(st.texture)
	view := wgpu.TextureCreateView(st.texture, nil)
	defer wgpu.TextureViewRelease(view)
	cmd := gpu_encode(g, draw, {g.config.width, g.config.height}, view)
	defer wgpu.CommandBufferRelease(cmd)
	when ODIN_OS != .JS {
		g.in_flight = wgpu.QueueSubmitForIndex(g.queue, {cmd})
		g.has_in_flight = true
	} else {
		wgpu.QueueSubmit(g.queue, {cmd})
	}
	wgpu.SurfacePresent(g.surface)
	return true
}

package skald

import "base:runtime"
import "core:fmt"
import raster "raster"
import "vendor:wgpu"

// wgpu backend: draws the instances from gpu.odin with one pipeline and one
// instanced draw per frame. Targets a window surface or an offscreen texture.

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
	layout:        wgpu.PipelineLayout,
	pipeline:      wgpu.RenderPipeline,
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
	uploads:       [dynamic]Atlas_Upload,
	image_uploads: [dynamic]Image_Upload,
	allocator:     runtime.Allocator,
}

@(private)
gpu_instance :: proc(backends: wgpu.InstanceBackendFlags) -> wgpu.Instance {
	extras := wgpu.InstanceExtras{chain = {sType = .InstanceExtras}, backends = backends}
	return wgpu.CreateInstance(&{nextInChain = &extras})
}

// Starts the GPU, trying in order:
//  1. Vulkan/Metal/D3D12; with Low_Power on Linux, only the display GPU's
//     Vulkan driver is loaded, so a sleeping discrete GPU stays asleep;
//  2. the same with every driver (only if 1 was limited and failed);
//  3. OpenGL alone, last: starting EGL wakes a sleeping discrete GPU (~2 s).
// `make_surface` is nil for offscreen use.
@(private)
gpu_start :: proc(g: ^Gpu, prefer: Gpu_Preference, make_surface: proc(instance: wgpu.Instance, data: rawptr) -> wgpu.Surface, data: rawptr, allocator: runtime.Allocator) -> string {
	err := "no GPU backend could start"
	limited := false
	for attempt in 0 ..< 3 {
		backends := wgpu.InstanceBackendFlags_Primary
		switch attempt {
		case 0: limited = prefer == .Low_Power && gpu_limit_drivers()
		case 1: if !limited do continue
		case 2: backends = {.GL}
		}
		instance := gpu_instance(backends)
		if attempt == 0 && limited do gpu_unlimit_drivers() // the loader read it already
		if instance == nil do continue
		surface := make_surface(instance, data) if make_surface != nil else nil
		err = gpu_init(g, instance, surface, prefer, allocator)
		if err == "" do return ""
		gpu_destroy(g)
	}
	return err
}

// Creates the device and pipeline on `instance` (owned by `g` from here on).
// `surface` may be nil for offscreen use. On error the caller calls `gpu_destroy`.
@(private)
gpu_init :: proc(g: ^Gpu, instance: wgpu.Instance, surface: wgpu.Surface, prefer: Gpu_Preference, allocator: runtime.Allocator) -> string {
	g.allocator = allocator
	g.instance = instance
	g.surface = surface

	Request :: struct {
		adapter: wgpu.Adapter,
		device:  wgpu.Device,
		message: string,
	}
	req: Request
	power: wgpu.PowerPreference = .LowPower if prefer == .Low_Power else .HighPerformance
	wgpu.InstanceRequestAdapter(instance, &{compatibleSurface = surface, powerPreference = power}, {
		mode = .AllowSpontaneos,
		callback = proc "c" (status: wgpu.RequestAdapterStatus, adapter: wgpu.Adapter, message: string, userdata1, userdata2: rawptr) {
			r := (^Request)(userdata1)
			if status == .Success do r.adapter = adapter
		},
		userdata1 = &req,
	})
	if req.adapter == nil do return "no suitable GPU adapter"
	g.adapter = req.adapter

	device_desc := wgpu.DeviceDescriptor {
		uncapturedErrorCallbackInfo = {
			callback = proc "c" (device: ^wgpu.Device, type: wgpu.ErrorType, message: string, userdata1, userdata2: rawptr) {
				context = runtime.default_context()
				fmt.eprintfln("skald: wgpu %v error: %s", type, message)
			},
		},
	}
	wgpu.AdapterRequestDevice(g.adapter, &device_desc, {
		mode = .AllowSpontaneos,
		callback = proc "c" (status: wgpu.RequestDeviceStatus, device: wgpu.Device, message: string, userdata1, userdata2: rawptr) {
			r := (^Request)(userdata1)
			if status == .Success do r.device = device
		},
		userdata1 = &req,
	})
	if req.device == nil do return "cannot create a GPU device"
	g.device = req.device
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
	g.layout = wgpu.DeviceCreatePipelineLayout(g.device, &{bindGroupLayoutCount = 1, bindGroupLayouts = &g.bind_layout})

	attributes := [9]wgpu.VertexAttribute {
		{format = .Float32x4, offset = u64(offset_of(Gpu_Instance, rect)), shaderLocation = 0},
		{format = .Float32x4, offset = u64(offset_of(Gpu_Instance, radii)), shaderLocation = 1},
		{format = .Float32x4, offset = u64(offset_of(Gpu_Instance, inner)), shaderLocation = 2},
		{format = .Float32x4, offset = u64(offset_of(Gpu_Instance, inner_radii)), shaderLocation = 3},
		{format = .Float32x4, offset = u64(offset_of(Gpu_Instance, fill)), shaderLocation = 4},
		{format = .Float32x4, offset = u64(offset_of(Gpu_Instance, stroke)), shaderLocation = 5},
		{format = .Uint32, offset = u64(offset_of(Gpu_Instance, kind)), shaderLocation = 6},
		{format = .Uint32, offset = u64(offset_of(Gpu_Instance, has_border)), shaderLocation = 7},
		{format = .Float32x4, offset = u64(offset_of(Gpu_Instance, clip)), shaderLocation = 8},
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
	g.pipeline = wgpu.DeviceCreateRenderPipeline(g.device, &{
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
	})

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

	g.atlas.slots = make(map[rawptr][2]i32, allocator)
	g.images.slots = make(map[rawptr][2]i32, allocator)
	g.batch = make([dynamic]Gpu_Instance, allocator)
	g.uploads = make([dynamic]Atlas_Upload, allocator)
	g.image_uploads = make([dynamic]Image_Upload, allocator)
	g.ready = true
	return ""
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
		if g.instances != nil do wgpu.BufferRelease(g.instances)
		wgpu.BufferRelease(g.globals)
		wgpu.RenderPipelineRelease(g.pipeline)
		wgpu.PipelineLayoutRelease(g.layout)
		wgpu.BindGroupLayoutRelease(g.bind_layout)
		wgpu.ShaderModuleRelease(g.module)
		wgpu.QueueRelease(g.queue)
		delete(g.atlas.slots)
		delete(g.images.slots)
		delete(g.batch)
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

// Uploads what the frame needs and records one instanced draw into `view`.
@(private)
gpu_encode :: proc(g: ^Gpu, draw: []Draw_Cmd, size: [2]u32, view: wgpu.TextureView) -> wgpu.CommandBuffer {
	build_instances(draw, &g.atlas, &g.images, &g.batch, &g.uploads, &g.image_uploads)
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
	if count > 0 do wgpu.QueueWriteBuffer(g.queue, g.instances, 0, raw_data(g.batch), uint(count * size_of(Gpu_Instance)))

	encoder := wgpu.DeviceCreateCommandEncoder(g.device, nil)
	defer wgpu.CommandEncoderRelease(encoder)
	pass := wgpu.CommandEncoderBeginRenderPass(encoder, &{
		colorAttachmentCount = 1,
		colorAttachments = &wgpu.RenderPassColorAttachment {
			view = view,
			loadOp = .Clear,
			storeOp = .Store,
			depthSlice = wgpu.DEPTH_SLICE_UNDEFINED,
			clearValue = {1, 1, 1, 1},
		},
	})
	if count > 0 {
		wgpu.RenderPassEncoderSetPipeline(pass, g.pipeline)
		wgpu.RenderPassEncoderSetBindGroup(pass, 0, g.bind_group)
		wgpu.RenderPassEncoderSetVertexBuffer(pass, 0, g.instances, 0, u64(count * size_of(Gpu_Instance)))
		wgpu.RenderPassEncoderDraw(pass, 6, u32(count), 0, 0)
	}
	wgpu.RenderPassEncoderEnd(pass)
	wgpu.RenderPassEncoderRelease(pass)
	return wgpu.CommandEncoderFinish(encoder, nil)
}

// Draws one frame to the window surface. Returns false when the surface must
// be reconfigured (the caller redraws next time).
@(private)
gpu_present :: proc(g: ^Gpu, draw: []Draw_Cmd) -> bool {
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
	wgpu.QueueSubmit(g.queue, {cmd})
	wgpu.SurfacePresent(g.surface)
	return true
}

// Renders `draw` into an offscreen texture and reads it back as a canvas
// (premultiplied RGBA). Used to check the GPU against the CPU rasterizer.
@(private)
gpu_read_pixels :: proc(g: ^Gpu, draw: []Draw_Cmd, size: [2]u32, allocator: runtime.Allocator) -> (raster.Canvas, bool) {
	target := wgpu.DeviceCreateTexture(g.device, &{
		usage = {.RenderAttachment, .CopySrc},
		dimension = ._2D,
		size = {size.x, size.y, 1},
		format = GPU_FORMAT,
		mipLevelCount = 1,
		sampleCount = 1,
	})
	defer wgpu.TextureRelease(target)
	view := wgpu.TextureCreateView(target, nil)
	defer wgpu.TextureViewRelease(view)

	row := (size.x * 4 + 255) &~ 255 // copies need 256-byte aligned rows
	readback := wgpu.DeviceCreateBuffer(g.device, &{usage = {.MapRead, .CopyDst}, size = u64(row * size.y)})
	defer wgpu.BufferRelease(readback)

	draw_cmd := gpu_encode(g, draw, size, view)
	defer wgpu.CommandBufferRelease(draw_cmd)
	encoder := wgpu.DeviceCreateCommandEncoder(g.device, nil)
	defer wgpu.CommandEncoderRelease(encoder)
	wgpu.CommandEncoderCopyTextureToBuffer(
		encoder,
		&{texture = target, aspect = .All},
		&{layout = {bytesPerRow = row, rowsPerImage = size.y}, buffer = readback},
		&{size.x, size.y, 1},
	)
	copy_cmd := wgpu.CommandEncoderFinish(encoder, nil)
	defer wgpu.CommandBufferRelease(copy_cmd)
	wgpu.QueueSubmit(g.queue, {draw_cmd, copy_cmd})

	mapped := false
	wgpu.BufferMapAsync(readback, {.Read}, 0, uint(row * size.y), {
		mode = .AllowSpontaneos,
		callback = proc "c" (status: wgpu.MapAsyncStatus, message: string, userdata1, userdata2: rawptr) {
			(^bool)(userdata1)^ = status == .Success
		},
		userdata1 = &mapped,
	})
	wgpu.DevicePoll(g.device, true)
	if !mapped do return {}, false
	defer wgpu.BufferUnmap(readback)

	data := wgpu.BufferGetConstMappedRange(readback, 0, uint(row * size.y))
	canvas := raster.Canvas{w = int(size.x), h = int(size.y), pixels = make([][4]u8, int(size.x * size.y), allocator)}
	for y in 0 ..< int(size.y) {
		src := data[y * int(row):]
		for x in 0 ..< int(size.x) {
			b := src[x * 4:]
			canvas.pixels[y * int(size.x) + x] = {b[2], b[1], b[0], b[3]} // BGRA -> RGBA
		}
	}
	return canvas, true
}

// Renders the current frame on the GPU without a window, for checks and
// tests. Returns false when no GPU is available.
render_gpu :: proc(ui: ^UI, allocator := context.allocator) -> (raster.Canvas, bool) {
	update(ui)
	caret_tick(ui)
	g: Gpu
	if gpu_start(&g, ui.config.gpu, nil, nil, context.temp_allocator) != "" do return {}, false
	defer gpu_destroy(&g)
	draw := make([dynamic]Draw_Cmd, context.temp_allocator)
	paint_tree(ui, 1, &draw)
	return gpu_read_pixels(&g, draw[:], {u32(ui.size.x), u32(ui.size.y)}, allocator)
}

#+build !js
package skald

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:thread"
import "core:slice"
import raster "raster"
import "vendor:wgpu"

// Native wgpu: the instance, a synchronous adapter and device request, and
// reading frames back for tests (render_gpu). The web requests its device
// asynchronously (web.odin).

// The GPU API each system has. Windows' own is Direct3D 12, but there
// wgpu's shader compiler takes some 20 s to make the pipelines, and drivers for
// every GPU a PC has bring Vulkan, which is what Skald is tested on.
@(private)
GPU_BACKENDS :: wgpu.InstanceBackendFlags{.Metal} when ODIN_OS == .Darwin else wgpu.InstanceBackendFlags{.Vulkan}

@(private)
gpu_instance :: proc() -> wgpu.Instance {
	extras := wgpu.InstanceExtras{chain = {sType = .InstanceExtras}, backends = GPU_BACKENDS}
	return wgpu.CreateInstance(&{nextInChain = &extras})
}

// The instance `gpu_start` tries first, and whether only the display GPU's
// Vulkan driver is in it (gpu_limit_drivers).
@(private)
Gpu_First :: struct {
	instance: wgpu.Instance,
	limited:  bool,
}

// Makes the instance `gpu_start` tries first (GPU_BACKENDS); with
// Low_Power on Linux only the display GPU's Vulkan driver, where it can be
// chosen (gpu_limit_drivers changes the environment, so only while the
// process has one thread: a window makes it before SDL starts, window_open).
@(private)
gpu_first_instance :: proc(prefer: Gpu_Preference) -> Gpu_First {
	limited := prefer == .Low_Power && !intrinsics.atomic_load(&gpu_limit_failed) && gpu_limit_drivers()
	instance := gpu_instance()
	if limited do gpu_unlimit_drivers() // the loader read it already
	return {instance, limited}
}

// Lets go of an instance `gpu_start` was never given.
@(private)
gpu_release_instance :: proc(first: Gpu_First) {
	if first.instance != nil do wgpu.InstanceRelease(first.instance)
}

// Set once a pipeline Skald needs could not be made after the start (gpu_use):
// starting again would only fail there again.
@(private)
gpu_broken: bool

// ...of an instance with one driver only: the next has them all.
@(private)
gpu_limit_failed: bool

// A pipeline being made by a thread of its own: a driver takes 10 ms to a
// second for one, and the app has its tree to build and lay out meanwhile.
@(private)
Gpu_Maker :: struct {
	thread:   ^thread.Thread, // nil: none
	shader:   Gpu_Shader,
	pipeline: wgpu.RenderPipeline,
	failed:   bool,
}

// Where an error on this thread goes (gpu_init's callback, which wgpu-native
// calls from the call that failed): a maker's, else the device's status.
@(private = "file", thread_local)
making: ^bool

// Begins to make `shader`'s pipeline, for the first frame that uses it.
@(private)
gpu_make :: proc(g: ^Gpu, shader: Gpu_Shader) {
	for &m in g.makers do if m.thread == nil && m.pipeline == nil {
		m.shader = shader
		context.allocator = g.allocator
		m.thread = thread.create_and_start_with_poly_data2(g, &m, proc(g: ^Gpu, m: ^Gpu_Maker) {
			making = &m.failed
			m.pipeline = gpu_pipeline(g, m.shader)
		})
		return
	}
}

// Takes `shader`'s pipeline from its maker, waiting for it. One that could not
// be made is left nil: gpu_use tries again, and says so.
@(private)
gpu_made :: proc(g: ^Gpu, shader: Gpu_Shader) {
	for &m in g.makers do if m.thread != nil && m.shader == shader {
		thread.destroy(m.thread) // (joins it)
		m.thread = nil
		if m.failed && m.pipeline != nil do wgpu.RenderPipelineRelease(m.pipeline)
		g.pipelines[shader] = m.pipeline if !m.failed else nil
		m = {}
	}
}

// Starts the GPU: on `first` (gpu_first_instance; made here when it has no
// instance), then, if that had one driver only, with every driver. When
// neither starts, a window draws on the CPU (window_use_cpu). `make_surface`
// is nil for offscreen use.
@(private)
gpu_start :: proc(g: ^Gpu, prefer: Gpu_Preference, make_surface: proc(instance: wgpu.Instance, data: rawptr) -> wgpu.Surface, data: rawptr, allocator: runtime.Allocator, first := Gpu_First{}) -> string {
	err := "no GPU backend could start"
	first := first
	if intrinsics.atomic_load(&gpu_broken) {
		gpu_release_instance(first)
		return "the GPU cannot build Skald's pipelines"
	}
	if first.instance == nil do first = gpu_first_instance(prefer)
	for attempt in 0 ..< (2 if first.limited else 1) {
		instance := first.instance if attempt == 0 else gpu_instance()
		if instance == nil do continue
		// wgpu-native aborts when asked for a surface of an instance without
		// adapters (no driver for its backends: a machine without Vulkan).
		if make_surface != nil && wgpu.RawInstanceEnumerateAdapters(instance, nil, nil) == 0 {
			wgpu.InstanceRelease(instance)
			err = "no suitable GPU adapter"
			continue
		}
		surface := make_surface(instance, data) if make_surface != nil else nil
		err = gpu_init(g, instance, surface, prefer, allocator)
		g.limited = first.limited && attempt == 0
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
	g.status = new(Gpu_Status, allocator)
	g.status.refs, g.status.allocator = 1, allocator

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
				s := (^Gpu_Status)(userdata1)
				if making != nil {
					making^ = true
					return // (said when it fails again: gpu_made)
				}
				if !s.up || s.making do s.setup_failed = true
				if s.probing do return
				context = runtime.default_context()
				fmt.eprintfln("skald: wgpu %v error: %s", type, message)
			},
			userdata1 = g.status,
		},
		// wgpu-native calls it from the call that found the device lost, on
		// the thread that made that call, while a `Gpu` with it is in use (see
		// Gpu.lost).
		deviceLostCallbackInfo = {
			callback = proc "c" (device: ^wgpu.Device, reason: wgpu.DeviceLostReason, message: string, userdata1, userdata2: rawptr) {
				(^Gpu_Status)(userdata1).lost = true
			},
			userdata1 = g.status,
		},
	}
	// Frames are textures: as large as the GPU can make them, where WebGPU's
	// default stops at 8192 px a side (a window across several screens is
	// wider). Every other limit stays the default (undefined: all ones).
	// A larger one is drawn on the CPU (Gpu.unfit).
	limits: wgpu.Limits
	g.max_side = 8192
	if has, status := wgpu.AdapterGetLimits(g.adapter); status == .Success && has.maxTextureDimension2D > 8192 {
		mem.set(&limits, 0xff, size_of(limits))
		limits.nextInChain = nil
		limits.maxTextureDimension2D = has.maxTextureDimension2D
		g.max_side = has.maxTextureDimension2D
		device_desc.requiredLimits = &limits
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
	err := gpu_setup(g)
	if err == "" && g.status.setup_failed do return "the GPU cannot make what Skald needs"
	g.status.up = true
	return err
}

// Starts `g` on the device `from` draws with, for another window of the app:
// it takes references of its own to the device and what was made for every
// window, so either may go first. Making a second device instead took over
// 100 ms and some 10 MB. False when that device cannot draw on this surface
// (`g` is empty then).
@(private)
gpu_share :: proc(g, from: ^Gpu, make_surface: proc(instance: wgpu.Instance, data: rawptr) -> wgpu.Surface, data: rawptr, allocator: runtime.Allocator) -> bool {
	surface := make_surface(from.instance, data)
	if surface == nil do return false
	for s in Gpu_Shader do gpu_made(from, s)
	caps, status := wgpu.SurfaceGetCapabilities(surface, from.adapter)
	fits := status == .Success && caps.formatCount > 0
	if status == .Success do wgpu.SurfaceCapabilitiesFreeMembers(caps)
	if !fits {
		wgpu.SurfaceRelease(surface)
		return false
	}
	g^ = {
		allocator = allocator,
		instance = from.instance,
		adapter = from.adapter,
		device = from.device,
		device_no = from.device_no,
		status = from.status,
		queue = from.queue,
		module = from.module,
		bind_layout = from.bind_layout,
		layer_layout = from.layer_layout,
		layout = from.layout,
		pipelines = from.pipelines,
		limited = from.limited,
		sampler = from.sampler,
		max_side = from.max_side,
		surface = surface,
	}
	g.pipelines[.Present] = nil // (for the format of a surface: gpu_configure)
	g.status.refs += 1
	wgpu.InstanceAddRef(g.instance)
	wgpu.AdapterAddRef(g.adapter)
	wgpu.DeviceAddRef(g.device)
	wgpu.QueueAddRef(g.queue)
	wgpu.ShaderModuleAddRef(g.module)
	wgpu.BindGroupLayoutAddRef(g.bind_layout)
	wgpu.BindGroupLayoutAddRef(g.layer_layout)
	wgpu.PipelineLayoutAddRef(g.layout)
	wgpu.SamplerAddRef(g.sampler)
	for p in g.pipelines do if p != nil do wgpu.RenderPipelineAddRef(p)
	g.status.making = true
	gpu_setup_window(g)
	g.status.making = false
	if !g.status.setup_failed do return true
	g.status.setup_failed = false
	gpu_destroy(g)
	return false
}

// Renders the frame painted into `draw` (with `arena`, both handed to the
// history: gpu_encode) into an offscreen texture and reads it back as a
// canvas (premultiplied RGBA): the frame texture drawn again within `damage`
// (draw_damage), as a window draws it. Used to check the GPU against the CPU
// rasterizer, and partial frames against whole ones.
@(private)
gpu_read_pixels :: proc(g: ^Gpu, draw: ^[dynamic]Draw_Cmd, arena: ^mem.Dynamic_Arena, size: [2]u32, damage: Damage, allocator: runtime.Allocator) -> (raster.Canvas, bool) {
	// The frame's encoder first: making it finds a lost device (Gpu.lost).
	encoder := wgpu.DeviceCreateCommandEncoder(g.device, nil)
	defer wgpu.CommandEncoderRelease(encoder)
	if gpu_lost(g) do return {}, false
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

	draw_cmd := gpu_encode(g, encoder, draw, arena, size, view, GPU_FORMAT, damage)
	defer wgpu.CommandBufferRelease(draw_cmd)
	if gpu_lost(g) do return {}, false
	pixels, ok := gpu_read_texture(g, target, size, draw_cmd, true, allocator)
	return raster.Canvas{w = int(size.x), h = int(size.y), pixels = pixels}, ok
}

// The pixels of `texture`, `size` px of 4 bytes, as RGBA (`bgra`: they are
// not), read back once `first` was drawn. False when the device was lost.
@(private)
gpu_read_texture :: proc(g: ^Gpu, texture: wgpu.Texture, size: [2]u32, first: wgpu.CommandBuffer, bgra: bool, allocator: runtime.Allocator) -> ([][4]u8, bool) {
	row := (size.x * 4 + 255) &~ 255 // copies need 256-byte aligned rows
	readback := wgpu.DeviceCreateBuffer(g.device, &{usage = {.MapRead, .CopyDst}, size = u64(row * size.y)})
	defer wgpu.BufferRelease(readback)
	copier := wgpu.DeviceCreateCommandEncoder(g.device, nil)
	defer wgpu.CommandEncoderRelease(copier)
	if gpu_lost(g) do return nil, false
	wgpu.CommandEncoderCopyTextureToBuffer(
		copier,
		&{texture = texture, aspect = .All},
		&{layout = {bytesPerRow = row, rowsPerImage = size.y}, buffer = readback},
		&{size.x, size.y, 1},
	)
	copy_cmd := wgpu.CommandEncoderFinish(copier, nil)
	defer wgpu.CommandBufferRelease(copy_cmd)
	if gpu_lost(g) do return nil, false
	if g.lose_at_submit {
		g.lose_at_submit = false
		wgpu.DeviceDestroy(g.device)
	}
	if first != nil do wgpu.QueueSubmit(g.queue, {first, copy_cmd})
	else do wgpu.QueueSubmit(g.queue, {copy_cmd})

	mapped := false
	wgpu.BufferMapAsync(readback, {.Read}, 0, uint(row * size.y), {
		mode = .AllowSpontaneos,
		callback = proc "c" (status: wgpu.MapAsyncStatus, message: string, userdata1, userdata2: rawptr) {
			(^bool)(userdata1)^ = status == .Success
		},
		userdata1 = &mapped,
	})
	wgpu.DevicePoll(g.device, true)
	if !mapped {
		// A device lost at the submit (a library that reports it rather than
		// aborting, SKALD_WGPU_REPORTS_LOSS) maps nothing: start it again.
		gpu_device_lost(g)
		return nil, false
	}
	defer wgpu.BufferUnmap(readback)

	data := wgpu.BufferGetConstMappedRange(readback, 0, uint(row * size.y))
	pixels := make([][4]u8, int(size.x * size.y), allocator)
	for y in 0 ..< int(size.y) {
		src := data[y * int(row):][:size.x * 4]
		dst := pixels[y * int(size.x):][:size.x]
		if bgra do for &p, x in dst do p = {src[x * 4 + 2], src[x * 4 + 1], src[x * 4], src[x * 4 + 3]}
		else do copy(slice.reinterpret([]u8, dst), src)
	}
	return pixels, true
}

// The app's GPU without a window, for GPU canvases drawn by the CPU: started
// when first needed, and again when it was lost. Nil when there is none.
@(private)
gpu_offscreen :: proc(ui: ^UI) -> ^Gpu {
	m := ui.main
	if ui.config.gpu == .Off do return nil
	if m.gpu_offscreen != nil && gpu_lost(m.gpu_offscreen) {
		gpu_destroy(m.gpu_offscreen)
		m.gpu_offscreen_tried = false
	}
	if !m.gpu_offscreen_tried {
		m.gpu_offscreen_tried = true
		if m.gpu_offscreen == nil do m.gpu_offscreen = new(Gpu, m.allocator)
		if err := gpu_start(m.gpu_offscreen, ui.config.gpu, nil, nil, m.allocator); err != "" && !ui.config.quiet do fmt.eprintfln("skald: GPU canvases stay empty: %s", err)
	}
	return m.gpu_offscreen if m.gpu_offscreen.ready else nil
}

// For tests of what a window draws frame after frame: a GPU kept between
// `render_gpu` calls, which draws each frame over the one before, again
// only where they differ, as a window does (`full`: the whole frame, the
// reference a partial frame must equal). Free it with `end_gpu_session`.
// `losses` counts the devices it found lost and started again.
Gpu_Session :: struct {
	gpu:    Gpu,
	full:   bool,
	losses: int,
}

// Internal: may change in any release.
end_gpu_session :: proc(s: ^Gpu_Session) {
	gpu_destroy(&s.gpu)
}

// For tests of device-lost recovery: destroys the session's device, as a GPU
// reset or a driver update takes one away. The next `render_gpu` finds it
// lost and starts the GPU again, as a window does (window_gpu_recover).
// `at_submit`: only once the next frame is encoded, just before it is
// submitted (a loss the driver reports there; with a wgpu-native that does
// not report it, SKALD_WGPU_REPORTS_LOSS false, the process aborts).
// Does nothing before the session's first frame.
// Internal: may change in any release.
lose_gpu_device :: proc(s: ^Gpu_Session, at_submit := false) {
	if at_submit {
		s.gpu.lose_at_submit = true
		return
	}
	if s.gpu.device != nil do wgpu.DeviceDestroy(s.gpu.device)
}

// Renders the current frame on the GPU without a window, for checks and
// tests. Returns false when no GPU is available. The pixels are allocated
// with `allocator` (`context.allocator` by default: the caller frees them).
// With `frames` > 1 it draws the frame that often on the same device (as a
// window repeating a frame would) and returns the last; `stats` gets what
// that last one uploaded and drew. Each call starts a GPU of its own, unless
// it draws in `session` (started by the first call that does). A device
// found lost is started again, once per call, and the frame drawn on the new
// one (whole, its atlases filled again), as a window does
// (window_gpu_recover).
// Internal: may change in any release.
render_gpu :: proc(ui: ^UI, allocator := context.allocator, frames := 1, stats: ^Gpu_Stats = nil, session: ^Gpu_Session = nil) -> (raster.Canvas, bool) {
	update(ui)
	caret_tick(ui)
	own: Gpu
	g := &own
	if session != nil do g = &session.gpu
	defer if session == nil do gpu_destroy(g)
	size := [2]u32{u32(math.ceil(ui.size.x)), u32(math.ceil(ui.size.y))} // (as render)
	canvas: raster.Canvas
	restarted := false
	for frame := 0; frame < max(frames, 1); frame += 1 {
		raster.destroy_canvas(&canvas, allocator)
		if gpu_lost(g) {
			if restarted do return {}, false
			restarted = true
			gpu_destroy(g)
			if session != nil do session.losses += 1
		}
		if !g.ready && gpu_start(g, ui.config.gpu, nil, nil, context.allocator if session != nil else context.temp_allocator) != "" do return {}, false
		if max(size.x, size.y) > g.max_side do return render(ui, allocator), true // as a window does (Gpu.unfit)
		gpu_sync_atlas(g, &ui.fonts)
		// Painted again each time, as a window repeating a frame does: the
		// last one drawn went to the history.
		paint_tree(ui, 1, &ui.draw)
		damage := draw_damage(&g.history, ui.draw[:], size, 1)
		if session != nil && session.full do damage.full = true
		ok: bool
		canvas, ok = gpu_read_pixels(g, &ui.draw, &ui.paint_arena, size, damage, allocator)
		if ok do continue
		if !gpu_lost(g) do return {}, false
		frame -= 1 // drawn again, on a new device
	}
	if stats != nil do stats^ = g.stats
	return canvas, true
}

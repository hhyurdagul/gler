#+build !js
package skald

import "base:runtime"
import "core:fmt"
import "core:mem"
import raster "raster"
import "vendor:wgpu"

// Native wgpu: the instance, a synchronous adapter and device request, and
// reading frames back for tests (render_gpu). The web requests its device
// asynchronously (web.odin).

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
	return gpu_setup(g)
}

// Renders the frame painted into `draw` (with `arena`, both handed to the
// history: gpu_encode) into an offscreen texture and reads it back as a
// canvas (premultiplied RGBA): the frame texture drawn again within `damage`
// (draw_damage), as a window draws it. Used to check the GPU against the CPU
// rasterizer, and partial frames against whole ones.
@(private)
gpu_read_pixels :: proc(g: ^Gpu, draw: ^[dynamic]Draw_Cmd, arena: ^mem.Dynamic_Arena, size: [2]u32, damage: Damage, allocator: runtime.Allocator) -> (raster.Canvas, bool) {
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

	draw_cmd := gpu_encode(g, draw, arena, size, view, GPU_FORMAT, damage)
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

// For tests of what a window draws frame after frame: a GPU kept between
// `render_gpu` calls, which draws each frame over the one before, again
// only where they differ, as a window does (`full`: the whole frame, the
// reference a partial frame must equal). Free it with `end_gpu_session`.
Gpu_Session :: struct {
	gpu:  Gpu,
	full: bool,
}

end_gpu_session :: proc(s: ^Gpu_Session) {
	gpu_destroy(&s.gpu)
}

// Renders the current frame on the GPU without a window, for checks and
// tests. Returns false when no GPU is available. The pixels are allocated
// with `allocator` (`context.allocator` by default: the caller frees them).
// With `frames` > 1 it draws the frame that often on the same device (as a
// window repeating a frame would) and returns the last; `stats` gets what
// that last one uploaded and drew. Each call starts a GPU of its own, unless
// it draws in `session` (started by the first call that does).
render_gpu :: proc(ui: ^UI, allocator := context.allocator, frames := 1, stats: ^Gpu_Stats = nil, session: ^Gpu_Session = nil) -> (raster.Canvas, bool) {
	update(ui)
	caret_tick(ui)
	own: Gpu
	g := &own
	if session != nil do g = &session.gpu
	if !g.ready && gpu_start(g, ui.config.gpu, nil, nil, context.allocator if session != nil else context.temp_allocator) != "" do return {}, false
	defer if session == nil do gpu_destroy(g)
	gpu_sync_atlas(g, &ui.fonts)
	size := [2]u32{u32(ui.size.x), u32(ui.size.y)}
	canvas: raster.Canvas
	ok: bool
	for _ in 0 ..< max(frames, 1) {
		raster.destroy_canvas(&canvas, allocator)
		// Painted again each time, as a window repeating a frame does: the
		// last one drawn went to the history.
		paint_tree(ui, 1, &ui.draw)
		damage := draw_damage(&g.history, ui.draw[:], size, 1)
		if session != nil && session.full do damage.full = true
		canvas, ok = gpu_read_pixels(g, &ui.draw, &ui.paint_arena, size, damage, allocator)
		if !ok do return {}, false
	}
	if stats != nil do stats^ = g.stats
	return canvas, true
}

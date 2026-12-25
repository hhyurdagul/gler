package gler

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:hash"
import "core:math"
import raster "raster"
import "vendor:wgpu"

// GPU canvases: images the app draws itself on the graphics card, with
// `vendor:wgpu`: a 3D view, a map, a video's frames, a shader. One is an image
// by its name, as a canvas is (canvas.odin): `canvas(name)` nodes show it, and
// backgrounds, with everything CSS does to an image (corners, filters, what
// lies over it). Gler gives it a texture of the size it shows at and calls the
// app to draw into it when it is first shown, when its size changes and when
// the app asks (`redraw_gpu_canvas`, `Gpu_Draw.again`); a frame that draws none
// of it again costs what an image costs.
//
// What does not draw on the GPU (a `screenshot`, a window on the CPU) has the
// app draw on a GPU all the same and reads the pixels back. Without one
// (`Config.gpu` .Off, no driver, a browser without WebGPU; a screenshot in any
// browser) the canvas stays transparent: what is behind the node shows, a CSS
// background say.

// What a GPU canvas's `draw` gets. The handles belong to Gler and are good for
// the call alone; what the app makes with them (buffers, pipelines) is its own
// to keep and release, and works on this `device` only.
Gpu_Draw :: struct {
	device:     wgpu.Device,
	queue:      wgpu.Queue,          // for writing buffers and textures; Gler submits
	encoder:    wgpu.CommandEncoder, // for the app's passes: finished and submitted after the call
	view:       wgpu.TextureView,    // to draw into, with what it held not kept: clear it. Its colors are premultiplied
	format:     wgpu.TextureFormat,  // ...its format (GPU_CANVAS_FORMAT), for pipelines
	size:       [2]u32,              // ...and px; it may differ from call to call
	scale:      f32,                 // px per logical px
	time_ms:    i64,                 // `clock_ms`: what moves goes by it, and stands still while the clock is paused
	new_device: bool,                // this canvas's first call with this device (two that share a `state` each get one): make buffers and pipelines now. Those made before were another's (one that was lost): release them
	again:      bool,                // set it to be called for the next frame too, for as long as the canvas shows
}

// What a GPU canvas's texture is (`Gpu_Draw.format`): 8 bits a channel, not
// sRGB, as the rest of the window blends.
GPU_CANVAS_FORMAT :: wgpu.TextureFormat.RGBA8Unorm

@(private)
Gpu_Canvas :: struct {
	ui:      ^UI,
	image:   ^raster.Image, // its w and h are the texture's; its pixels, when read back, those of version `read`
	name:    string,        // the image's (ui.images)
	draw:    proc(d: ^Gpu_Draw, state: rawptr),
	state:   rawptr,
	fixed:   bool,          // a size of its own, not the one it shows at
	asked:   [2]int,        // the largest it shows at in the frame painted last ({}: nowhere)
	scale:   f32,
	device:  u64,           // the one it was drawn on last (Gpu.device_no)
	read:    u32,
	again:   bool,
	time_ms: i64,           // when `draw` was called
}

// As large as an HTML canvas without a size.
@(private)
GPU_CANVAS_NATURAL :: [2]int{300, 150}

@(private)
GPU_CANVAS_MAX_SIDE :: 8192 // every device makes textures this large

// Registers the GPU canvas `name`, for `canvas(name)`: `draw` draws it, called
// with `state`, which must stay where it is while the UI lives. It is as sharp
// as the screen at the size layout gives it (a transform scales its picture); with `w` and `h` its texture has that
// size instead, and is scaled as an image. Replaces an earlier image of that
// name. Returns an error message, "" when registered.
//
// `draw` runs in the middle of a frame: it reads and writes the app's own
// state, and may ask for another drawing (`redraw_gpu_canvas`), but must not
// change the tree or the images (asserted).
//
//	draw_scene :: proc(d: ^gler.Gpu_Draw, scene: ^Scene) {
//		if d.new_device do scene_load(scene, d)
//		pass := wgpu.CommandEncoderBeginRenderPass(d.encoder, &{
//			colorAttachmentCount = 1,
//			colorAttachments = &wgpu.RenderPassColorAttachment{view = d.view, loadOp = .Clear, storeOp = .Store, depthSlice = wgpu.DEPTH_SLICE_UNDEFINED},
//		})
//		...
//		d.again = scene.spinning
//	}
//
//	err := gler.add_gpu_canvas(ui, "scene", draw_scene, &scene)
//	gler.mount(ui, gler.canvas("scene", id = "view", label = "The model"))
@(require_results)
add_gpu_canvas :: proc(ui: ^UI, name: string, draw: proc(d: ^Gpu_Draw, state: ^$T), state: ^T, w := 0, h := 0) -> string {
	return gpu_canvas_add(ui, name, auto_cast draw, state, w, h)
}

// Has the GPU canvas `name` drawn again for the next frame, after what it shows
// changed. Nothing is drawn while it does not show.
redraw_gpu_canvas :: proc(ui: ^UI, name: string) {
	p, ok := ui.images[name]
	if !ok || p.drawn == nil do return
	p.version = raster.next_image_version()
	ui.dirty += {.Paint}
}

@(private)
gpu_canvas_add :: proc(ui: ^UI, name: string, draw: proc(d: ^Gpu_Draw, state: rawptr), state: rawptr, w, h: int) -> string {
	if (w != 0 || h != 0) && (w <= 0 || h <= 0 || w > GPU_CANVAS_MAX_SIDE || h > GPU_CANVAS_MAX_SIDE) do return fmt.tprintf("a GPU canvas is 1 to %d px a side, not %dx%d", GPU_CANVAS_MAX_SIDE, w, h)
	c := new(Gpu_Canvas, ui.allocator)
	size := [2]int{w, h} if w > 0 else GPU_CANVAS_NATURAL
	v := raster.next_image_version()
	slot := image_slot(ui, name)
	image_set(ui, slot, {w = size.x, h = size.y, version = v, serial = v, drawn = c})
	slot.mip_allocator = {} // (no pixels to make smaller ones of)
	key, _, _, _ := map_entry(&ui.images, name)
	c^ = {ui = ui, image = slot, name = key^, draw = draw, state = state, fixed = w > 0, scale = 1}
	if ui.gpu_canvases == nil do ui.gpu_canvases = make([dynamic]^Gpu_Canvas, ui.allocator)
	append(&ui.gpu_canvases, c)
	ui.dirty += {.Layout, .Paint}
	return ""
}

// The canvas of `slot` goes: other pixels take its name, or the UI ends.
@(private)
gpu_canvas_drop :: proc(ui: ^UI, slot: ^raster.Image) {
	for c, k in ui.gpu_canvases do if c == slot.drawn {
		unordered_remove(&ui.gpu_canvases, k)
		free(c, ui.allocator)
		break
	}
	slot.drawn = nil
}

// An image's natural size in logical px: what layout and object-fit go by.
@(private)
image_natural :: proc(p: ^raster.Image) -> [2]int {
	if c := (^Gpu_Canvas)(p.drawn); c != nil && !c.fixed do return GPU_CANVAS_NATURAL
	return {p.w, p.h}
}

// Canvas image `p` shows over `dest` (device px) in the frame being painted:
// its texture is as large as the largest such.
@(private)
gpu_canvas_shows :: proc(p: ^raster.Image, dest: Rect, scale: f32) {
	c := (^Gpu_Canvas)(p.drawn)
	c.scale = scale
	c.asked.x = max(c.asked.x, clamp(int(math.round(dest.w)), 1, GPU_CANVAS_MAX_SIDE))
	c.asked.y = max(c.asked.y, clamp(int(math.round(dest.h)), 1, GPU_CANVAS_MAX_SIDE))
}

// A frame is painted from here on...
@(private)
gpu_canvases_paint :: proc(ui: ^UI) {
	for c in ui.gpu_canvases do c.asked = {}
}

// ...and was: canvases that show at another size than they were drawn at are
// drawn again.
@(private)
gpu_canvases_painted :: proc(ui: ^UI) {
	for c in ui.gpu_canvases do if !c.fixed && c.asked != {} && c.asked != {c.image.w, c.image.h} {
		c.image.w, c.image.h = c.asked.x, c.asked.y
		c.image.version = raster.next_image_version()
	}
}

// Draws the canvases again that asked for the next frame, once the clock moved.
@(private)
gpu_canvas_tick :: proc(ui: ^UI) {
	for c in ui.gpu_canvases do if gpu_canvas_runs(c) && clock_ms(ui) != c.time_ms {
		c.again = false
		c.image.version = raster.next_image_version()
		ui.dirty += {.Paint}
	}
}

// Whether canvas `c` moves and shows.
@(private)
gpu_canvas_runs :: proc(c: ^Gpu_Canvas) -> bool {
	return c.again && c.asked != {}
}

// A canvas's key among the images on the GPU, as image_key's: it has no pixels.
@(private)
gpu_canvas_key :: proc(img: ^raster.Image) -> u64 {
	id := [2]u64{u64(uintptr(img.drawn)), u64(img.serial)}
	return hash.fnv64a(([^]byte)(&id)[:size_of(id)]) &~ 3
}

// Has the app draw canvas `c` into `view`, a texture of the size of its image,
// on `g`'s device. Returns the version drawn, false when the device was lost.
@(private)
gpu_canvas_draw :: proc(g: ^Gpu, c: ^Gpu_Canvas, view: wgpu.TextureView) -> (version: u32, ok: bool) {
	// (Making the encoder finds a lost device: Gpu.lost.)
	encoder := wgpu.DeviceCreateCommandEncoder(g.device, nil)
	defer wgpu.CommandEncoderRelease(encoder)
	if gpu_lost(g) do return 0, false
	d := Gpu_Draw {
		device = g.device,
		queue = g.queue,
		encoder = encoder,
		view = view,
		format = GPU_CANVAS_FORMAT,
		size = {u32(c.image.w), u32(c.image.h)},
		scale = c.scale,
		time_ms = clock_ms(c.ui),
		new_device = c.device != g.device_no,
	}
	c.device, c.time_ms = g.device_no, d.time_ms
	// What the app does wrong is the app's: said once, and Gler's own frame
	// goes on. (The scope takes every thread's errors.)
	for s in Gpu_Shader do gpu_made(g, s)
	wgpu.DevicePushErrorScope(g.device, .Validation)
	version = c.image.version // (a redraw asked for meanwhile is another)
	c.ui.drawing = true
	c.draw(&d, c.state)
	c.ui.drawing = false
	c.again = d.again
	cmd := wgpu.CommandEncoderFinish(encoder, nil)
	failed := false
	when ODIN_OS != .JS {
		// Submitting a drawing that is wrong ends the app in the wgpu-native
		// others build (it answers here and now, a browser later).
		wgpu.DevicePopErrorScope(g.device, {mode = .AllowSpontaneos, callback = gpu_canvas_error, userdata1 = &failed})
		wgpu.DevicePushErrorScope(g.device, .Validation)
	}
	if cmd != nil {
		if !failed && !gpu_lost(g) do wgpu.QueueSubmit(g.queue, {cmd})
		wgpu.CommandBufferRelease(cmd)
	}
	wgpu.DevicePopErrorScope(g.device, {mode = .AllowSpontaneos, callback = gpu_canvas_error})
	return version, !gpu_lost(g)
}

@(private = "file")
gpu_canvas_error :: proc "c" (status: wgpu.PopErrorScopeStatus, type: wgpu.ErrorType, message: string, userdata1, userdata2: rawptr) {
	@(static) last: u64 // the message said last: a canvas that moves makes it every frame
	if status != .Success || type == .NoError do return
	if userdata1 != nil do (^bool)(userdata1)^ = true
	context = runtime.default_context()
	h := hash.fnv64a(transmute([]byte)message)
	if intrinsics.atomic_exchange(&last, h) == h do return
	fmt.eprintfln("gler: a GPU canvas's drawing failed: %s", message)
}

// The texture a window shows canvas `img` from, drawn when it is not the
// image's version (gpu_big_texture).
@(private)
gpu_canvas_texture :: proc(g: ^Gpu, key: u64, img: ^raster.Image) {
	t, found := g.big_textures[key]
	size := [2]int{img.w, img.h}
	if !found || t.size != size {
		if found do gpu_release_big(&t)
		t = {size = size, version = img.version - 1}
		t.texture = gpu_canvas_target(g, size)
		t.view = wgpu.TextureCreateView(t.texture, nil)
	}
	if t.version != img.version do if v, ok := gpu_canvas_draw(g, (^Gpu_Canvas)(img.drawn), t.view); ok do t.version = v
	t.used = g.frame_no
	g.big_textures[key] = t
}

@(private)
gpu_canvas_target :: proc(g: ^Gpu, size: [2]int) -> wgpu.Texture {
	return wgpu.DeviceCreateTexture(g.device, &{
		usage = {.RenderAttachment, .TextureBinding, .CopySrc},
		dimension = ._2D,
		size = {u32(size.x), u32(size.y), 1},
		format = GPU_CANVAS_FORMAT,
		mipLevelCount = 1,
		sampleCount = 1,
	})
}

// Gives the canvases in the frame just painted their pixels, for the CPU
// rasterizer to draw: drawn on the window's device, or without one on a device
// of the app's own for this. Those of a lost device, or without any, have none.
@(private)
gpu_canvases_read :: proc(ui: ^UI) {
	when ODIN_OS != .JS { // (a browser gives pixels back later, not now)
		for c in ui.gpu_canvases {
			img := c.image
			if c.asked == {} || (c.read == img.version && img.pixels != nil) do continue
			delete(img.pixels, ui.allocator)
			img.pixels = nil
			g := &ui.window.gpu
			if !g.ready || gpu_lost(g) do g = gpu_offscreen(ui)
			if g == nil do continue
			target := gpu_canvas_target(g, {img.w, img.h})
			defer wgpu.TextureRelease(target)
			view := wgpu.TextureCreateView(target, nil)
			defer wgpu.TextureViewRelease(view)
			version, drawn := gpu_canvas_draw(g, c, view)
			if !drawn do continue
			img.pixels, _ = gpu_read_texture(g, target, {u32(img.w), u32(img.h)}, nil, false, ui.allocator)
			c.read = version
		}
	}
}

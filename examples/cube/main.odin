package cube

import "core:fmt"
import "core:math/linalg"
import "vendor:wgpu"
import "../../gler"

// A GPU canvas: a 3D scene the app draws itself with wgpu, inside a window of
// Gler's. It turns by the clock or with a drag, and CSS rounds its corners and
// lays a label over it.

CSS :: #load("cube.css", string)

Msg :: enum {
	Spin,
	Reset,
}

Scene :: struct {
	spinning:    bool,
	turn:        [2]f32, // radians around y and x
	zoom:        f32,
	last_ms:     Maybe(i64), // when it was drawn last, while it spins
	pipeline:    wgpu.RenderPipeline,
	camera:      wgpu.Buffer,
	group:       wgpu.BindGroup,
	targets:     [Target]wgpu.Texture, // of the canvas's size
	views:       [Target]wgpu.TextureView,
	size:        [2]u32,
}

// What the cube is drawn into: four samples a px, for smooth edges, which end up
// as one each in the canvas.
Target :: enum {
	Color,
	Depth,
}

SAMPLES :: 4
DEPTH :: wgpu.TextureFormat.Depth24Plus

App :: struct {
	scene: ^Scene,
	from:  [2]f32, // where the pointer was
}

main :: proc() {
	ui := gler.create({title = "Cube", size = {520, 560}, app_id = "dev.gler.cube"})
	gler.add_stylesheet(ui, "examples/cube/cube.css", CSS)
	scene := new(Scene)
	scene.turn, scene.zoom, scene.spinning = {0.7, 0.5}, 1, true
	if err := gler.add_gpu_canvas(ui, "cube", draw, scene); err != "" do fmt.eprintln(err)
	gler.mount(ui, gler.col(id = "stage", children = {
		gler.canvas("cube", id = "view", label = "A cube with a color on each side"),
		gler.text("Drag to turn, pinch to zoom", id = "hint"),
	}))
	gler.mount(ui, gler.row(class = "bar", children = {
		gler.toggle("Spin", true, id = "spin"),
		gler.button("Reset", Msg.Reset, id = "reset"),
		gler.text("100%", id = "zoom"),
	}))
	gler.set_track_pointer(ui, gler.find(ui, "view"), true)
	gler.set_zoomable(ui, gler.find(ui, "view"), true)
	gler.loop(ui, App{scene = scene}, update, done)
}

update :: proc(ui: ^gler.UI, app: ^App, events: []gler.Event) {
	s := app.scene
	for ev in events {
		#partial switch ev.kind {
		case .Pointer_Down:
			app.from = ev.pos
		case .Pointer_Move:
			if ev.node != gler.find(ui, "view") do continue
			s.turn += (ev.pos - app.from) * 0.01
			app.from = ev.pos
		case .Zoom:
			s.zoom = clamp(s.zoom * ev.zoom, 0.3, 4)
		case .Change:
			s.spinning = gler.is_checked(ui, gler.find(ui, "spin"))
		}
		if msg, ok := gler.action(ev, Msg); ok && msg == .Reset do s.turn, s.zoom = {0.7, 0.5}, 1
	}
	gler.set_text(ui, gler.find(ui, "zoom"), fmt.tprintf("%.0f%%", s.zoom * 100))
	gler.redraw_gpu_canvas(ui, "cube")
}

done :: proc(ui: ^gler.UI, app: ^App) {
	release(app.scene)
	free(app.scene)
}

// Draws the cube: called by Gler when the canvas is to show something new.
draw :: proc(d: ^gler.Gpu_Draw, s: ^Scene) {
	if d.new_device {
		release(s)
		setup(s, d)
	}
	if s.size != d.size {
		release_targets(s)
		s.size = d.size
		for format, t in ([Target]wgpu.TextureFormat{.Color = d.format, .Depth = DEPTH}) {
			s.targets[t] = wgpu.DeviceCreateTexture(d.device, &{usage = {.RenderAttachment}, dimension = ._2D, size = {d.size.x, d.size.y, 1}, format = format, mipLevelCount = 1, sampleCount = SAMPLES})
			s.views[t] = wgpu.TextureCreateView(s.targets[t], nil)
		}
	}
	// Half a radian a second, however many frames that is.
	if last, ok := s.last_ms.?; ok && s.spinning do s.turn.x += f32(d.time_ms - last) * 0.0005
	s.last_ms = d.time_ms if s.spinning else nil
	d.again = s.spinning

	aspect := f32(d.size.x) / f32(d.size.y)
	fit := linalg.matrix4_scale_f32({min(1 / aspect, 1) * s.zoom, min(aspect, 1) * s.zoom, 0.4})
	turn := linalg.matrix4_rotate_f32(-s.turn.y, {1, 0, 0}) * linalg.matrix4_rotate_f32(s.turn.x, {0, 1, 0})
	camera := linalg.matrix4_translate_f32({0, 0, 0.5}) * fit * turn
	wgpu.QueueWriteBuffer(d.queue, s.camera, 0, &camera, size_of(camera))

	pass := wgpu.CommandEncoderBeginRenderPass(d.encoder, &{
		colorAttachmentCount = 1,
		colorAttachments = &wgpu.RenderPassColorAttachment{view = s.views[.Color], resolveTarget = d.view, loadOp = .Clear, storeOp = .Discard, depthSlice = wgpu.DEPTH_SLICE_UNDEFINED}, // (cleared to transparent: the CSS background shows)
		depthStencilAttachment = &wgpu.RenderPassDepthStencilAttachment{view = s.views[.Depth], depthLoadOp = .Clear, depthStoreOp = .Discard, depthClearValue = 1},
	})
	wgpu.RenderPassEncoderSetPipeline(pass, s.pipeline)
	wgpu.RenderPassEncoderSetBindGroup(pass, 0, s.group)
	wgpu.RenderPassEncoderDraw(pass, 36, 1, 0, 0)
	wgpu.RenderPassEncoderEnd(pass)
	wgpu.RenderPassEncoderRelease(pass)
}

setup :: proc(s: ^Scene, d: ^gler.Gpu_Draw) {
	module := wgpu.DeviceCreateShaderModule(d.device, &{nextInChain = &wgpu.ShaderSourceWGSL{chain = {sType = .ShaderSourceWGSL}, code = #load("cube.wgsl", string)}})
	defer wgpu.ShaderModuleRelease(module)
	s.camera = wgpu.DeviceCreateBuffer(d.device, &{usage = {.Uniform, .CopyDst}, size = size_of(matrix[4, 4]f32)})
	s.pipeline = wgpu.DeviceCreateRenderPipeline(d.device, &{
		vertex = {module = module, entryPoint = "vs"},
		fragment = &{module = module, entryPoint = "fs", targetCount = 1, targets = &wgpu.ColorTargetState{format = d.format, writeMask = wgpu.ColorWriteMaskFlags_All}},
		primitive = {topology = .TriangleList},
		depthStencil = &{format = DEPTH, depthWriteEnabled = .True, depthCompare = .Less, stencilFront = {compare = .Always}, stencilBack = {compare = .Always}},
		multisample = {count = SAMPLES, mask = 0xffffffff},
	})
	layout := wgpu.RenderPipelineGetBindGroupLayout(s.pipeline, 0)
	defer wgpu.BindGroupLayoutRelease(layout)
	s.group = wgpu.DeviceCreateBindGroup(d.device, &{layout = layout, entryCount = 1, entries = &wgpu.BindGroupEntry{binding = 0, buffer = s.camera, size = size_of(matrix[4, 4]f32)}})
}

release :: proc(s: ^Scene) {
	if s.pipeline == nil do return
	wgpu.BindGroupRelease(s.group)
	wgpu.RenderPipelineRelease(s.pipeline)
	wgpu.BufferRelease(s.camera)
	release_targets(s)
	s.pipeline, s.size = nil, {}
}

release_targets :: proc(s: ^Scene) {
	for t in Target do if s.targets[t] != nil {
		wgpu.TextureViewRelease(s.views[t])
		wgpu.TextureRelease(s.targets[t])
		s.targets[t] = nil
	}
}

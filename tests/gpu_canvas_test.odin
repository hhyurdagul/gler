#+build !js
package gler_tests

import "core:log"
import "core:os"
import "core:strings"
import "core:testing"
import "vendor:wgpu"
import "../gler"
import raster "../gler/raster"

// Images the app draws on the GPU (gler/gpu_canvas.odin).

@(private = "file")
SHADER :: `
@group(0) @binding(0) var<uniform> turn: vec4f;
@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
	let p = array(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0))[i];
	return vec4f(p, 0.0, 1.0);
}
@fragment fn fs(@builtin(position) at: vec4f) -> @location(0) vec4f {
	// Left half red, the other in the uniform's color.
	return select(turn, vec4f(1.0, 0.0, 0.0, 1.0), at.x < turn.w * 0.0 + 20.0);
}`

@(private = "file")
Scene :: struct {
	calls, devices: int,
	size:           [2]u32,
	scale:          f32,
	time:           i64,
	color:          [4]f32,
	again, broken:  bool,
	redraws:        ^gler.UI, // asks for another drawing while it draws
	uniform:        wgpu.Buffer,
	pipeline:       wgpu.RenderPipeline,
	group:          wgpu.BindGroup,
}

@(private = "file")
scene_free :: proc(s: ^Scene) {
	if s.uniform == nil do return
	wgpu.BindGroupRelease(s.group)
	wgpu.RenderPipelineRelease(s.pipeline)
	wgpu.BufferRelease(s.uniform)
	s.uniform = nil
}

@(private = "file")
scene_draw :: proc(d: ^gler.Gpu_Draw, s: ^Scene) {
	s.calls += 1
	s.size, s.scale, s.time = d.size, d.scale, d.time_ms
	if d.new_device {
		scene_free(s)
		s.devices += 1
		s.uniform = wgpu.DeviceCreateBuffer(d.device, &{usage = {.Uniform, .CopyDst}, size = 16})
		module := wgpu.DeviceCreateShaderModule(d.device, &{nextInChain = &wgpu.ShaderSourceWGSL{chain = {sType = .ShaderSourceWGSL}, code = SHADER}})
		defer wgpu.ShaderModuleRelease(module)
		s.pipeline = wgpu.DeviceCreateRenderPipeline(d.device, &{
			vertex = {module = module, entryPoint = "vs"},
			fragment = &{module = module, entryPoint = "fs", targetCount = 1, targets = &wgpu.ColorTargetState{format = d.format, writeMask = wgpu.ColorWriteMaskFlags_All}},
			primitive = {topology = .TriangleList},
			multisample = {count = 1, mask = 0xffffffff},
		})
		layout := wgpu.RenderPipelineGetBindGroupLayout(s.pipeline, 0)
		defer wgpu.BindGroupLayoutRelease(layout)
		s.group = wgpu.DeviceCreateBindGroup(d.device, &{layout = layout, entryCount = 1, entries = &wgpu.BindGroupEntry{binding = 0, buffer = s.uniform, size = 16}})
	}
	wgpu.QueueWriteBuffer(d.queue, s.uniform, 0, &s.color, 16)
	pass := wgpu.CommandEncoderBeginRenderPass(d.encoder, &{
		colorAttachmentCount = 1,
		colorAttachments = &wgpu.RenderPassColorAttachment{view = d.view, loadOp = .Clear, storeOp = .Store, depthSlice = wgpu.DEPTH_SLICE_UNDEFINED},
	})
	wgpu.RenderPassEncoderSetPipeline(pass, s.pipeline)
	if !s.broken do wgpu.RenderPassEncoderSetBindGroup(pass, 0, s.group) // (without it the draw is not valid)
	wgpu.RenderPassEncoderDraw(pass, 3, 1, 0, 0)
	wgpu.RenderPassEncoderEnd(pass)
	wgpu.RenderPassEncoderRelease(pass)
	d.again = s.again
	if s.redraws != nil do gler.redraw_gpu_canvas(s.redraws, "scene")
}

// Whether there is a GPU to test with.
@(private = "file")
gpu_there :: proc(t: ^testing.T) -> bool {
	ui := new_ui()
	defer gler.destroy(ui)
	if _, ok := gler.render_gpu(ui, context.temp_allocator); ok do return true
	testing.expect(t, os.get_env("GLER_REQUIRE_GPU", context.temp_allocator) != "1", "no GPU")
	log.warn("no GPU: not tested")
	return false
}

@(private = "file")
CSS :: "body, window { background: white; } #v { width: 60px; height: 40px; border-radius: 10px; } #w { width: 30px; height: 20px; opacity: 0.5; } col { align-items: flex-start; }"

@(private = "file")
px :: proc(c: raster.Canvas, x, y: int) -> [4]u8 {
	return c.pixels[y * c.w + x]
}

@(private = "file")
draws :: proc(ui: ^gler.UI) -> raster.Canvas {
	gler.update(ui)
	return gler.render(ui, context.temp_allocator)
}

@(test)
gpu_canvas_draws_in_both_renderers :: proc(t: ^testing.T) {
	if !gpu_there(t) do return
	s := Scene{color = {0, 0, 1, 1}}
	ui := new_ui(CSS, {200, 100})
	defer scene_free(&s)
	defer gler.destroy(ui)
	testing.expect_value(t, gler.add_gpu_canvas(ui, "scene", scene_draw, &s), "")
	gler.mount(ui, gler.col(children = {gler.canvas("scene", id = "v"), gler.text("under it")}))
	c := draws(ui)
	testing.expect_value(t, s.calls, 1)
	testing.expect_value(t, s.size, [2]u32{60, 40})
	testing.expect_value(t, px(c, 10, 20), [4]u8{255, 0, 0, 255})
	testing.expect_value(t, px(c, 30, 20), [4]u8{0, 0, 255, 255})
	testing.expect_value(t, px(c, 0, 0), [4]u8{255, 255, 255, 255}) // the corner
	// Not drawn again while nothing changed, then once when asked.
	c = draws(ui)
	testing.expect_value(t, s.calls, 1)
	s.color = {0, 1, 0, 1}
	gler.redraw_gpu_canvas(ui, "scene")
	c = draws(ui)
	testing.expect_value(t, s.calls, 2)
	testing.expect_value(t, px(c, 30, 20), [4]u8{0, 255, 0, 255})
	// It follows its node's size.
	gler.add_stylesheet(ui, "wide.css", "#v { width: 100px; }")
	c = draws(ui)
	testing.expect_value(t, s.size, [2]u32{100, 40})
	testing.expect_value(t, px(c, 90, 20), [4]u8{0, 255, 0, 255})

	// What a window shows is the same, on a device of its own.
	devices := s.devices
	g, ok := gler.render_gpu(ui, context.temp_allocator)
	testing.expect(t, ok)
	testing.expect_value(t, s.devices, devices + 1)
	most := 0
	for p, k in g.pixels do for ch in 0 ..< 4 do most = max(most, abs(int(p[ch]) - int(c.pixels[k][ch])))
	testing.expectf(t, most <= 2, "differs by %d", most)
}

@(test)
gpu_canvas_shows_in_several_places :: proc(t: ^testing.T) {
	if !gpu_there(t) do return
	s := Scene{color = {0, 0, 1, 1}}
	ui := new_ui(CSS + "#b { width: 80px; height: 30px; background: url(scene) 0 0 / 80px 30px; }", {200, 200})
	defer scene_free(&s)
	defer gler.destroy(ui)
	testing.expect_value(t, gler.add_gpu_canvas(ui, "scene", scene_draw, &s), "")
	testing.expect_value(t, gler.add_gpu_canvas(ui, "fixed", scene_draw, &s, 40, 20), "")
	gler.mount(ui, gler.col(children = {gler.canvas("scene", id = "v"), gler.canvas("scene", id = "w"), gler.col(id = "b")}))
	n := gler.mount(ui, gler.canvas("fixed", id = "f"))
	c := draws(ui)
	testing.expect_value(t, s.calls, 2) // once for each canvas, not for each place
	testing.expect_value(t, gler.image_size(ui, n), [2]int{40, 20})
	testing.expect_value(t, gler.rect(ui, n).w, 200) // (stretched by the window's column)
	testing.expect_value(t, px(c, 28, 48), [4]u8{128, 128, 255, 255}) // half opaque
	testing.expect_value(t, px(c, 70, 75), [4]u8{0, 0, 255, 255}) // the background
	// Another image takes its name.
	testing.expect_value(t, gler.add_rgba_image(ui, "scene", 1, 1, {9, 9, 9, 255}), "")
	calls := s.calls
	c = draws(ui)
	testing.expect_value(t, s.calls, calls)
	testing.expect_value(t, px(c, 30, 20), [4]u8{9, 9, 9, 255})
	testing.expect(t, strings.contains(gler.add_gpu_canvas(ui, "bad", scene_draw, &s, 9000, 10), "8192"))
	_, found := gler.find_canvas(ui, "fixed")
	testing.expect(t, !found)
}

@(test)
gpu_canvas_moves_by_the_clock :: proc(t: ^testing.T) {
	if !gpu_there(t) do return
	s := Scene{color = {0, 0, 1, 1}, again = true}
	ui := new_ui(CSS + ".gone { display: none; }", {200, 100})
	defer scene_free(&s)
	defer gler.destroy(ui)
	testing.expect_value(t, gler.add_gpu_canvas(ui, "scene", scene_draw, &s), "")
	n := gler.mount(ui, gler.canvas("scene", id = "v"))
	_ = draws(ui)
	_ = draws(ui) // the clock stands still
	testing.expect_value(t, s.calls, 1)
	at := s.time
	gler.step_clock(ui, 16)
	_ = draws(ui)
	testing.expect_value(t, s.calls, 2)
	testing.expect_value(t, s.time, at + 16)
	gler.set_class(ui, n, "gone", true)
	_ = draws(ui)
	gler.step_clock(ui, 16)
	_ = draws(ui)
	testing.expect_value(t, s.calls, 2) // not while it does not show
	testing.expect(t, gler.anim_next_ms(ui) < 0)
	gler.set_class(ui, n, "gone", false)
	_ = draws(ui)
	gler.step_clock(ui, 16)
	_ = draws(ui)
	testing.expect(t, s.calls >= 3)
	s.again = false
	gler.step_clock(ui, 16)
	_ = draws(ui)
	calls := s.calls
	gler.step_clock(ui, 16)
	_ = draws(ui)
	testing.expect_value(t, s.calls, calls)
}

@(test)
gpu_canvas_outlives_its_device :: proc(t: ^testing.T) {
	if !gpu_there(t) do return
	s := Scene{color = {0, 0, 1, 1}}
	ui := new_ui(CSS, {200, 100})
	defer scene_free(&s)
	defer gler.destroy(ui)
	testing.expect_value(t, gler.add_gpu_canvas(ui, "scene", scene_draw, &s), "")
	gler.mount(ui, gler.canvas("scene", id = "v"))
	session: gler.Gpu_Session
	defer gler.end_gpu_session(&session)
	c, ok := gler.render_gpu(ui, context.temp_allocator, session = &session)
	testing.expect(t, ok)
	c, ok = gler.render_gpu(ui, context.temp_allocator, session = &session)
	testing.expect_value(t, s.calls, 1)
	gler.lose_gpu_device(&session)
	c, ok = gler.render_gpu(ui, context.temp_allocator, session = &session)
	testing.expect(t, ok)
	testing.expect_value(t, s.devices, 2)
	testing.expect_value(t, px(c, 30, 20), [4]u8{0, 0, 255, 255})
}

// What the app draws wrong shows nothing, and the window around it is whole.
@(test)
gpu_canvas_errors_stay_in_it :: proc(t: ^testing.T) {
	if !gpu_there(t) do return
	s := Scene{color = {0, 0, 1, 1}, broken = true}
	ui := new_ui(CSS + "#k { width: 60px; height: 20px; background: rgb(1, 2, 3); }", {200, 100})
	defer scene_free(&s)
	defer gler.destroy(ui)
	testing.expect_value(t, gler.add_gpu_canvas(ui, "scene", scene_draw, &s), "")
	gler.mount(ui, gler.col(children = {gler.canvas("scene", id = "v"), gler.col(id = "k")}))
	session: gler.Gpu_Session
	defer gler.end_gpu_session(&session)
	for _ in 0 ..< 2 {
		c, ok := gler.render_gpu(ui, context.temp_allocator, session = &session)
		testing.expect(t, ok)
		testing.expect_value(t, px(c, 30, 50), [4]u8{1, 2, 3, 255})
		testing.expect_value(t, px(c, 30, 20), [4]u8{255, 255, 255, 255})
	}
	testing.expect_value(t, session.losses, 0)
	s.broken = false
	gler.redraw_gpu_canvas(ui, "scene")
	c, _ := gler.render_gpu(ui, context.temp_allocator, session = &session)
	testing.expect_value(t, px(c, 30, 20), [4]u8{0, 0, 255, 255})
}

@(test)
gpu_canvas_without_a_gpu_is_empty :: proc(t: ^testing.T) {
	s := Scene{color = {0, 0, 1, 1}}
	ui := gler.create({size = {200, 100}, no_window = true, no_system_fonts = true, quiet = true, ignore_args = true, gpu = .Off})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "a.css", CSS + "#v { background: rgb(7, 7, 7); }")
	testing.expect_value(t, gler.add_gpu_canvas(ui, "scene", scene_draw, &s), "")
	n := gler.mount(ui, gler.canvas("scene", id = "v"))
	testing.expect_value(t, gler.image_size(ui, n), [2]int{300, 150})
	testing.expect_value(t, px(draws(ui), 30, 20), [4]u8{7, 7, 7, 255})
	testing.expect_value(t, s.calls, 0)
}

// A canvas may ask for its next drawing in the middle of one; a border image it
// cannot be, so the border stays.
@(test)
gpu_canvas_asks_again_while_drawn :: proc(t: ^testing.T) {
	if !gpu_there(t) do return
	s := Scene{color = {0, 0, 1, 1}}
	ui := new_ui("#v { width: 60px; height: 40px; } #b { width: 60px; height: 40px; border: 10px solid #00ff00; border-image: url(scene) 10; }", {200, 100})
	defer scene_free(&s)
	defer gler.destroy(ui)
	testing.expect_value(t, gler.add_gpu_canvas(ui, "scene", scene_draw, &s), "")
	gler.mount(ui, gler.col(children = {gler.canvas("scene", id = "v"), gler.col(id = "b")}))
	s.redraws = ui
	for _ in 0 ..< 3 do _ = draws(ui)
	testing.expect_value(t, s.calls, 3)
	s.redraws = nil
	_ = draws(ui)
	c := draws(ui)
	testing.expect_value(t, s.calls, 4)
	testing.expect_value(t, px(c, 5, 60), [4]u8{0, 255, 0, 255})
}

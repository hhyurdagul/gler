package gler_tests

@(require) import "core:log"
import "core:testing"
import "../gler"
import raster "../gler/raster"

// The platform contract's GPU recovery (present.odin, window_gpu_recover):
// a device taken away between frames (a GPU reset, a driver update) is found
// lost at the next frame, the GPU starts again, its atlases are filled again
// from what the CPU side keeps (glyph masks, image pixels) and the frame is
// drawn whole, though only a little changed. Tested on a GPU session, which
// keeps its device and frame between frames as a window does; skipped
// without a GPU adapter.

@(private = "file")
LOSS_CSS :: `
:root { background: #f4f1ea; color: #202020 }
#root { padding: 10px; gap: 6px; align-items: flex-start }
#box { width: 90px; height: 24px; background: #3a6ea5; border-radius: 6px }
#box.on { background: #c04040 }
#pic { width: 24px; height: 24px }
`

// A 6x6 image of four colored quarters.
@(private = "file")
quarters_png :: proc() -> []byte {
	c := raster.make_canvas(6, 6, {255, 255, 255, 255}, context.temp_allocator)
	for y in 0 ..< 6 do for x in 0 ..< 6 {
		c.pixels[y * 6 + x] = {255, 0, 0, 255} if (x < 3) == (y < 3) else {0, 0, 255, 255}
	}
	data, ok := raster.encode_png(&c, context.temp_allocator)
	assert(ok)
	return data
}

@(test)
platform_gpu_device_lost_draws_again :: proc(t: ^testing.T) {
	ui := new_ui(LOSS_CSS, {240, 120})
	defer gler.destroy(ui)
	testing.expect_value(t, gler.add_image(ui, "quarters", quarters_png()), "")
	gler.mount(ui, gler.col(id = "root", children = {
		gler.text("Lost and found", id = "label"),
		gler.col(id = "box"),
		gler.image("quarters", id = "pic"),
	}))
	box := gler.find(ui, "box")
	s: gler.Gpu_Session
	defer gler.end_gpu_session(&s)
	if _, ok := gpu_matches_cpu(t, ui, "first frame", s = &s); !ok do return

	// Only the box changes, so a frame drawn over the one before draws only
	// it: after the loss the new device has no frame, glyphs or image yet.
	gler.set_class(ui, box, "on", true)
	gler.lose_gpu_device(&s)
	gpu_matches_cpu(t, ui, "frame after the loss", s = &s)
	testing.expect_value(t, s.losses, 1)

	// The new device goes on as the old one did: partial frames over it.
	gler.set_class(ui, box, "on", false)
	gpu_matches_cpu(t, ui, "frame after that", s = &s)
	testing.expect_value(t, s.losses, 1)

	// Lost again: started again again.
	gler.set_class(ui, box, "on", true)
	gler.lose_gpu_device(&s)
	gpu_matches_cpu(t, ui, "frame after the second loss", s = &s)
	testing.expect_value(t, s.losses, 2)

	// Lost when the encoded frame is submitted: found there (the library
	// reports it instead of aborting) and started again too.
	when gler.GLER_WGPU_REPORTS_LOSS {
		gler.set_class(ui, box, "on", false)
		gler.lose_gpu_device(&s, at_submit = true)
		gpu_matches_cpu(t, ui, "frame after a loss at the submit", s = &s)
		testing.expect_value(t, s.losses, 3)
	} else {
		log.warn("platform_gpu_device_lost_draws_again: this wgpu-native aborts on a loss at submit (not the flake's); that case did NOT run")
	}
}

// After the atlases start over (the glyph cache freed masks), a texture
// much taller than what is drawn now is made again smaller: a frame of big
// glyphs once does not keep its GPU memory.
@(test)
gpu_atlas_shrinks_after_a_reset :: proc(t: ^testing.T) {
	ui := new_ui(`#t { font-size: 160px } #t.small { font-size: 12px }`, {1200, 900})
	defer gler.destroy(ui)
	text := gler.mount(ui, gler.text("ABCDEFG HIJKLMN OPQRSTU VWXYZab cdefghi jklmnop qrstuvw xyz0123 456789", id = "t"))
	s: gler.Gpu_Session
	defer gler.end_gpu_session(&s)
	c, ok := gler.render_gpu(ui, session = &s)
	raster.destroy_canvas(&c)
	if !ok {
		no_gpu(t, "gpu_atlas_shrinks_after_a_reset")
		return
	}
	big := s.gpu.atlas_texture.rows
	testing.expectf(t, big >= 512, "big glyphs take %d rows", big)
	gler.set_class(ui, text, "small", true)
	ui.fonts.atlas_epoch += 1 // as when the glyph cache frees masks
	c, ok = gler.render_gpu(ui, session = &s)
	raster.destroy_canvas(&c)
	testing.expect(t, ok)
	testing.expectf(t, s.gpu.atlas_texture.rows < big / 2, "after the reset the atlas keeps %d rows (it had %d)", s.gpu.atlas_texture.rows, big)
	// And still draws what the CPU draws.
	gpu_matches_cpu(t, ui, "after the shrink", s = &s)
}

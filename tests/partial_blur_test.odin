package gler_tests

import "core:testing"
import "../gler"

// Blurs large enough to work on a smaller copy (raster.blur_plan), alone,
// nested and as a drop shadow, whose groups' boxes and contents change.
@(private)
PARTIAL_BLUR_CSS :: `
:root { background: #fff }
#root { width: 100%; height: 100% }
.g { position: absolute; width: 50px; height: 40px }
.c { position: absolute; width: 21px; height: 17px; background: #c43 }
.on { background: #35a; margin: 5px 0 0 7px }
.grow { width: 27px; height: 8px }
#g0 { left: 31px; top: 27px; filter: blur(9px) }
#g1 { left: 120px; top: 20px; filter: drop-shadow(5px 9px 13px #000) }
#g2 { left: 60px; top: 90px; filter: blur(17px) }
#g3 { left: 11px; top: 3px; filter: blur(7px) }
#c1, #c3, #c5 { left: 33px; top: 21px }
#plain { left: 160px; top: 110px }`

@(private)
PARTIAL_BLUR_STEPS := [?]string{"c0", "c1", "c2", "c3", "c4", "c5", "plain", "c1", "c0", "c5", "c3", "c4", "c2"}

@(private)
partial_blur_mount :: proc(ui: ^gler.UI) {
	c :: proc(id: string) -> gler.Desc {return gler.col(id = id, class = "c")}
	gler.mount(ui, gler.col(id = "root", children = {
		gler.col(id = "g0", class = "g", children = {c("c0"), c("c1")}),
		gler.col(id = "g1", class = "g", children = {c("c2"), c("c3")}),
		gler.col(id = "g2", class = "g", children = {c("c4"), gler.col(id = "g3", class = "g", children = {c("c5")})}),
		c("plain"),
	}))
}

@(private)
partial_blur_step :: proc(ui: ^gler.UI, id: string) {
	n := gler.find(ui, id)
	on := !gler.has_class(ui, n, "on")
	gler.set_class(ui, n, "on", on)
	gler.set_class(ui, n, "grow", on)
}

// As cpu_partial_frames_with_large_blurs, on the GPU.
@(test)
gpu_partial_frames_with_large_blurs :: proc(t: ^testing.T) {
	ui := new_ui(PARTIAL_BLUR_CSS, {200, 150})
	defer gler.destroy(ui)
	partial_blur_mount(ui)
	part, whole: gler.Gpu_Session
	whole.full = true
	defer gler.end_gpu_session(&part)
	defer gler.end_gpu_session(&whole)
	_, _ = gler.render_gpu(ui, context.temp_allocator, session = &part)
	for id in PARTIAL_BLUR_STEPS {
		partial_blur_step(ui, id)
		a, ok := gler.render_gpu(ui, context.temp_allocator, session = &part)
		if !ok {
			no_gpu(t, "gpu_partial_frames_with_large_blurs")
			return
		}
		b, _ := gler.render_gpu(ui, context.temp_allocator, session = &whole)
		n, worst := 0, 0
		for p, k in a.pixels {
			d := 0
			for c in 0 ..< 3 do d = max(d, abs(int(p[c]) - int(b.pixels[k][c])))
			if d > 0 do n += 1
			worst = max(worst, d)
		}
		testing.expectf(t, n == 0, "%s: %d px differ from a whole frame, by up to %d", id, n, worst)
	}
}

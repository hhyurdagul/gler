package gler_tests

import "core:testing"
import "../gler"
import raster "../gler/raster"

@(test)
shadow_outer_inset_and_cut_out :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
#root { padding: 40px; gap: 60px; align-items: flex-start }
#lifted { width: 100px; height: 40px; background: #ffffff; box-shadow: 0 10px 0 0 #000000 }
#soft { width: 100px; height: 40px; background: rgba(0, 0, 255, 0.5); box-shadow: 0 0 20px 4px #ff0000 }
#well { width: 100px; height: 40px; background: #ffffff; box-shadow: inset 0 0 0 6px #00ff00 }
`, {300, 400})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.col(id = "lifted"), gler.col(id = "soft"), gler.col(id = "well")}))
	gler.update(ui)
	canvas := gler.render(ui)
	defer raster.destroy_canvas(&canvas)
	px :: proc(c: ^raster.Canvas, x, y: f32) -> [4]u8 {return raster.pixel(c, int(x), int(y))}

	// A sharp shadow 10px below: black just under the box, white past it.
	a := gler.rect(ui, gler.find(ui, "lifted"))
	testing.expect_value(t, px(&canvas, a.x + 50, a.y + a.h + 5), [4]u8{0, 0, 0, 255})
	testing.expect_value(t, px(&canvas, a.x + 50, a.y + a.h + 12), [4]u8{255, 255, 255, 255})
	testing.expect_value(t, px(&canvas, a.x + 50, a.y + a.h / 2), [4]u8{255, 255, 255, 255})

	// A blurred shadow fades out; under the translucent box it is cut out
	// (the box shows blue on white, no red).
	b := gler.rect(ui, gler.find(ui, "soft"))
	near := px(&canvas, b.x - 3, b.y + b.h / 2)
	far := px(&canvas, b.x - 18, b.y + b.h / 2)
	testing.expectf(t, near[1] < far[1] && far[1] < 255, "fading red: near %v, far %v", near, far)
	testing.expect_value(t, px(&canvas, b.x + 50, b.y + b.h / 2), [4]u8{127, 127, 255, 255})

	// Inset: a 6px green band inside the edges, white in the middle.
	w := gler.rect(ui, gler.find(ui, "well"))
	testing.expect_value(t, px(&canvas, w.x + 3, w.y + w.h / 2), [4]u8{0, 255, 0, 255})
	testing.expect_value(t, px(&canvas, w.x + 50, w.y + w.h / 2), [4]u8{255, 255, 255, 255})
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
}

@(test)
shadow_transitions_and_errors :: proc(t: ^testing.T) {
	ui := new_ui(`
#card { box-shadow: 0 2px 4px #00000040; transition: box-shadow 100ms linear }
#card.up { box-shadow: 0 12px 24px #00000080 }
`)
	defer gler.destroy(ui)
	card := gler.mount(ui, gler.col(id = "card"))
	gler.update(ui)
	gler.set_class(ui, card, "up", true)
	gler.update(ui) // the transition starts when the change is computed
	gler.step_clock(ui, 50)
	gler.update(ui)
	s := gler.computed_style(ui, card)
	shadows := gler.style_records(ui, s).shadows
	testing.expect_value(t, shadows.count, 1)
	testing.expect_value(t, shadows.items[0].offset.y, 7) // half-way from 2 to 12
	testing.expect_value(t, shadows.items[0].blur, 14)
	gler.step_clock(ui, 50)
	gler.update(ui)
	testing.expect_value(t, gler.computed_records(ui, card).shadows.items[0].offset.y, 12)

	bad := []string{"box-shadow: 1px", "box-shadow: 1px 2px -3px", "box-shadow: inset inset 1px 1px", "box-shadow: 1px 1px red blue"}
	for b in bad {
		errs := gler.add_stylesheet(ui, "bad.css", b)
		testing.expectf(t, len(errs) == 1, "%q: %v", b, errs)
	}
}

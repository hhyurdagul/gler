package skald_tests

import "core:fmt"
import "core:math"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

@(test)
transform_moves_paint_and_hits_not_layout :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
#root { padding: 50px; align-items: flex-start }
#bar { width: 100px; height: 20px; background: #ff0000; transform: rotate(90deg) }
`, {300, 300})
	defer sk.destroy(ui)
	root := sk.mount(ui, sk.col(id = "root"))
	bar := sk.add(ui, root, sk.col(id = "bar"))
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, bar), sk.Rect{50, 50, 100, 20}) // layout ignores transforms
	// Turned about its center (100, 60): now 20 wide and 100 tall.
	hit, _ := sk.node_at(ui, {100, 100})
	testing.expect_value(t, hit, bar)
	miss, _ := sk.node_at(ui, {140, 60})
	testing.expect(t, miss != bar)
	canvas := sk.render(ui)
	defer raster.destroy_canvas(&canvas)
	testing.expect_value(t, raster.pixel(&canvas, 100, 100), [4]u8{255, 0, 0, 255})
	testing.expect_value(t, raster.pixel(&canvas, 140, 60), [4]u8{255, 255, 255, 255})
}

@(test)
rounded_clip_cuts_paint_and_hits :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
#root { padding: 20px; align-items: flex-start }
#clip { width: 100px; height: 100px; overflow: hidden; border-radius: 50px }
#fill { width: 100px; height: 100px; flex-shrink: 0; background: #0000ff }
`, {200, 200})
	defer sk.destroy(ui)
	root := sk.mount(ui, sk.col(id = "root"))
	clip := sk.add(ui, root, sk.col(id = "clip"))
	fill := sk.add(ui, clip, sk.col(id = "fill"))
	sk.update(ui)
	canvas := sk.render(ui)
	defer raster.destroy_canvas(&canvas)
	// The corner is outside the circle: neither painted nor hit.
	testing.expect_value(t, raster.pixel(&canvas, 24, 24), [4]u8{255, 255, 255, 255})
	corner, _ := sk.node_at(ui, {24, 24})
	testing.expect_value(t, corner, clip)
	testing.expect_value(t, raster.pixel(&canvas, 70, 70), [4]u8{0, 0, 255, 255})
	center, _ := sk.node_at(ui, {70, 70})
	testing.expect_value(t, center, fill)
}

@(test)
transform_transitions_interpolate :: proc(t: ^testing.T) {
	ui := new_ui(`
#b { width: 100px; height: 40px; transition: transform 100ms linear }
#b.spin { transform: rotate(90deg) }
#b.grow { transform: scale(2) }
`)
	defer sk.destroy(ui)
	root := sk.mount(ui, sk.col())
	b := sk.add(ui, root, sk.col(id = "b"))
	sk.update(ui)
	op :: proc(ui: ^sk.UI, b: sk.Node) -> sk.Transform_Op {
		return sk.computed_style(ui, b).transform.ops[0]
	}
	// none → rotate(90deg): none counts as rotate(0), function by function.
	sk.set_class(ui, b, "spin", true)
	sk.update(ui)
	sk.step_clock(ui, 50)
	sk.update(ui)
	testing.expect_value(t, op(ui, b).kind, sk.Transform_Kind.Rotate)
	testing.expect_value(t, op(ui, b).v[0], 45)
	sk.settle_clock(ui)
	sk.update(ui)
	testing.expect_value(t, op(ui, b).v[0], 90)

	// rotate(90deg) → scale(2): unlike lists go through decomposed matrices
	// (the rotation unwinds as the scale grows), and keep running.
	sk.set_class(ui, b, "spin", false)
	sk.set_class(ui, b, "grow", true)
	sk.update(ui)
	sk.step_clock(ui, 50)
	sk.update(ui)
	near :: proc(a, b: f32) -> bool {return abs(a - b) < 1e-3}
	m := op(ui, b)
	c45 := f32(1.5 * math.cos(math.PI / 4))
	testing.expectf(t, m.kind == .Matrix && near(m.v[0], c45) && near(m.v[1], c45) && near(m.v[2], -c45) && near(m.v[3], c45), "halfway: %v", m)
	sk.step_clock(ui, 25)
	sk.update(ui)
	m = op(ui, b)
	a := f32(22.5 * math.PI / 180)
	testing.expectf(t, near(m.v[0], 1.75 * math.cos(a)) && near(m.v[1], 1.75 * math.sin(a)), "three quarters: %v", m)
	sk.settle_clock(ui)
	sk.update(ui)
	testing.expect_value(t, op(ui, b).kind, sk.Transform_Kind.Scale)
	testing.expect_value(t, sk.transitions_running(ui, b), 0)
}

@(test)
transformed_box_contains_positioned_children :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: flex-start }
#box { margin: 40px; width: 100px; height: 100px; transform: rotate(0deg) }
#abs { position: absolute; top: 0; left: 0; width: 10px; height: 10px }
#fix { position: fixed; top: 5px; left: 5px; width: 10px; height: 10px }
`, {300, 300})
	defer sk.destroy(ui)
	root := sk.mount(ui, sk.col(id = "root"))
	box := sk.add(ui, root, sk.col(id = "box"))
	sk.add(ui, box, sk.col(id = "abs"))
	sk.add(ui, box, sk.col(id = "fix"))
	sk.update(ui)
	r := sk.rect(ui, box)
	abs := sk.rect(ui, sk.find(ui, "abs"))
	fix := sk.rect(ui, sk.find(ui, "fix"))
	testing.expect_value(t, [2]f32{abs.x, abs.y}, [2]f32{r.x, r.y})
	testing.expect_value(t, [2]f32{fix.x, fix.y}, [2]f32{r.x + 5, r.y + 5})
}

@(test)
transform_values_are_validated :: proc(t: ^testing.T) {
	good := []string {
		"transform: translate(10px, 50%) rotate(0.25turn) scale(1.5, 50%) skew(10deg) matrix(1, 0, 0, 1, 5, 5)",
		"transform: translateX(1em) scaleY(2) skewY(5deg) rotate(-1rad)",
		"transform: none",
		"transform-origin: top left",
		"transform-origin: left 10px",
		"transform-origin: bottom",
		"transform-origin: 10px 30%",
		"translate: 10px",
		"rotate: 45deg",
		"scale: 2 50%",
		"transition: transform 1s, rotate 1s",
	}
	bad := []string {
		"transform: rotateX(10deg)",
		"transform: translate(10px 20px)",
		"transform: rotate(10px)",
		"transform: scale()",
		"transform: wobble(1)",
		"transform: translate(10px,)",
		"transform-origin: 10px 20px 30px",
		"transform-origin: 10px left",
		"translate: 1px 2px 3px",
		"rotate: x 45deg",
		"scale: 1 2 3",
	}
	for decl in good {
		ui := new_ui(fmt.tprintf("#x {{ %s }}", decl), {100, 100})
		testing.expectf(t, len(sk.style_errors(ui)) == 0, "%s: %v", decl, sk.style_errors(ui))
		sk.destroy(ui)
	}
	for decl in bad {
		ui := new_ui(fmt.tprintf("#x {{ %s }}", decl), {100, 100})
		testing.expectf(t, len(sk.style_errors(ui)) == 1, "%s should fail", decl)
		sk.destroy(ui)
	}
}

package gler_tests

import "core:fmt"
import "core:math"
import "core:testing"
import "../gler"
import raster "../gler/raster"

@(test)
transform_moves_paint_and_hits_not_layout :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff }
#root { padding: 50px; align-items: flex-start }
#bar { width: 100px; height: 20px; background: #ff0000; transform: rotate(90deg) }
`, {300, 300})
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	bar := gler.add(ui, root, gler.col(id = "bar"))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, bar), gler.Rect{50, 50, 100, 20}) // layout ignores transforms
	// Turned about its center (100, 60): now 20 wide and 100 tall.
	hit, _ := gler.node_at(ui, {100, 100})
	testing.expect_value(t, hit, bar)
	miss, _ := gler.node_at(ui, {140, 60})
	testing.expect(t, miss != bar)
	canvas := gler.render(ui)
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
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	clip := gler.add(ui, root, gler.col(id = "clip"))
	fill := gler.add(ui, clip, gler.col(id = "fill"))
	gler.update(ui)
	canvas := gler.render(ui)
	defer raster.destroy_canvas(&canvas)
	// The corner is outside the circle: neither painted nor hit.
	testing.expect_value(t, raster.pixel(&canvas, 24, 24), [4]u8{255, 255, 255, 255})
	corner, _ := gler.node_at(ui, {24, 24})
	testing.expect_value(t, corner, root)
	testing.expect_value(t, raster.pixel(&canvas, 70, 70), [4]u8{0, 0, 255, 255})
	center, _ := gler.node_at(ui, {70, 70})
	testing.expect_value(t, center, fill)
}

@(test)
transform_transitions_interpolate :: proc(t: ^testing.T) {
	ui := new_ui(`
#b { width: 100px; height: 40px; transition: transform 100ms linear }
#b.spin { transform: rotate(90deg) }
#b.grow { transform: scale(2) }
`)
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col())
	b := gler.add(ui, root, gler.col(id = "b"))
	gler.update(ui)
	op :: proc(ui: ^gler.UI, b: gler.Node) -> gler.Transform_Op {
		return gler.computed_records(ui, b).transform.list.ops[0]
	}
	// none → rotate(90deg): none counts as rotate(0), function by function.
	gler.set_class(ui, b, "spin", true)
	gler.update(ui)
	gler.step_clock(ui, 50)
	gler.update(ui)
	testing.expect_value(t, op(ui, b).kind, gler.Transform_Kind.Rotate)
	testing.expect_value(t, op(ui, b).v[0], 45)
	gler.settle_clock(ui)
	gler.update(ui)
	testing.expect_value(t, op(ui, b).v[0], 90)

	// rotate(90deg) → scale(2): unlike lists go through decomposed matrices
	// (the rotation unwinds as the scale grows), and keep running.
	gler.set_class(ui, b, "spin", false)
	gler.set_class(ui, b, "grow", true)
	gler.update(ui)
	gler.step_clock(ui, 50)
	gler.update(ui)
	near :: proc(a, b: f32) -> bool {return abs(a - b) < 1e-3}
	m := op(ui, b)
	c45 := f32(1.5 * math.cos(math.PI / 4))
	testing.expectf(t, m.kind == .Matrix && near(m.v[0], c45) && near(m.v[1], c45) && near(m.v[2], -c45) && near(m.v[3], c45), "halfway: %v", m)
	gler.step_clock(ui, 25)
	gler.update(ui)
	m = op(ui, b)
	a := f32(22.5 * math.PI / 180)
	testing.expectf(t, near(m.v[0], 1.75 * math.cos(a)) && near(m.v[1], 1.75 * math.sin(a)), "three quarters: %v", m)
	gler.settle_clock(ui)
	gler.update(ui)
	testing.expect_value(t, op(ui, b).kind, gler.Transform_Kind.Scale)
	testing.expect_value(t, gler.transitions_running(ui, b), 0)
}

// A translation from or to 0 slides, though the other end is a percentage:
// its px and % parts interpolate apart (Chromium: 25px here).
@(test)
translations_mix_px_and_percent :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: flex-start }
col > col { width: 100px; height: 20px; background-color: #ff0000 }
#a { transition: transform 100ms linear; transform: translateX(0) }
#a.on { transform: translateX(100%) }
#b { transition: transform 100ms linear; transform: translate(-100px, 0) scale(1) }
#b.on { transform: translate(200%, 0) scale(1) }
#c { transition: translate 100ms linear; translate: 0 0 }
#c.on { translate: 100% 0 }
#d { animation: slide 100ms linear }
@keyframes slide { from { transform: translateX(0) } to { transform: translateX(calc(80% + 20px)) } }
`)
	defer gler.destroy(ui)
	ids := [4]string{"a", "b", "c", "d"}
	root := gler.mount(ui, gler.col(id = "root"))
	for id in ids do gler.add(ui, root, gler.col(id = id))
	gler.update(ui)
	for id in ids do gler.set_class(ui, gler.find(ui, id), "on", true)
	gler.update(ui)
	gler.step_clock(ui, 25)
	gler.update(ui)
	canvas := gler.render(ui)
	defer raster.destroy_canvas(&canvas)
	starts := [4]int{25, 0, 25, 25} // (b: -25)
	ends := [4]int{125, 75, 125, 125}
	for id, k in ids {
		y := 20 * k + 10
		red :: proc(c: ^raster.Canvas, x, y: int) -> bool {return raster.pixel(c, x, y) == {255, 0, 0, 255}}
		if starts[k] > 0 do testing.expectf(t, !red(&canvas, starts[k] - 1, y), "%s: starts before %d", id, starts[k])
		testing.expectf(t, red(&canvas, starts[k], y), "%s: not at %d", id, starts[k])
		testing.expectf(t, red(&canvas, ends[k] - 1, y) && !red(&canvas, ends[k], y), "%s: does not end at %d", id, ends[k])
	}
}

@(test)
transformed_box_contains_positioned_children :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: flex-start }
#box { margin: 40px; width: 100px; height: 100px; transform: rotate(0deg) }
#abs { position: absolute; top: 0; left: 0; width: 10px; height: 10px }
#fix { position: fixed; top: 5px; left: 5px; width: 10px; height: 10px }
`, {300, 300})
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	box := gler.add(ui, root, gler.col(id = "box"))
	gler.add(ui, box, gler.col(id = "abs"))
	gler.add(ui, box, gler.col(id = "fix"))
	gler.update(ui)
	r := gler.rect(ui, box)
	abs := gler.rect(ui, gler.find(ui, "abs"))
	fix := gler.rect(ui, gler.find(ui, "fix"))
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
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%s: %v", decl, gler.style_errors(ui))
		gler.destroy(ui)
	}
	for decl in bad {
		ui := new_ui(fmt.tprintf("#x {{ %s }}", decl), {100, 100})
		testing.expectf(t, len(gler.style_errors(ui)) == 1, "%s should fail", decl)
		gler.destroy(ui)
	}
}

@(private = "file")
rot_xf :: proc(deg: f32) -> raster.Affine {
	r := deg * math.PI / 180
	return {math.cos(r), math.sin(r), -math.sin(r), math.cos(r), 0, 0}
}

@(private = "file")
scale_xf :: proc(x, y: f32) -> raster.Affine {
	return {x, 0, 0, y, 0, 0}
}

@(private = "file")
skew_x_xf :: proc(deg: f32) -> raster.Affine {
	return {1, 0, math.tan(deg * math.PI / 180), 1, 0, 0}
}

// A transition from `from` to `to` (unlike lists, so both go through
// decomposed matrices), stopped `at` ms into 1000: the matrix it shows.
@(private = "file")
transition_matrix_at :: proc(from, to: string, at: i64) -> (m: [6]f32) {
	ui := new_ui(fmt.tprintf("#b {{ width: 100px; height: 40px; transform: %s; transition: transform 1000ms linear }} #b.to {{ transform: %s }}", from, to))
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col())
	b := gler.add(ui, root, gler.col(id = "b"))
	gler.update(ui)
	gler.set_class(ui, b, "to", true)
	gler.update(ui)
	gler.step_clock(ui, at)
	gler.update(ui)
	op := gler.computed_records(ui, b).transform.list.ops[0]
	return op.v if op.kind == .Matrix else {}
}

// Decomposing a matrix and putting it back together gives the same matrix,
// at both ends of a transition between unlike transform lists.
@(test)
transform_decomposition_round_trips :: proc(t: ^testing.T) {
	Case :: struct {
		css: string,
		m:   raster.Affine,
	}
	cases := [?]Case {
		{"rotate(90deg) skewX(45deg)", raster.affine_mul(rot_xf(90), skew_x_xf(45))},
		{"scale(2, 1) rotate(30deg)", raster.affine_mul(scale_xf(2, 1), rot_xf(30))},
		{"scale(-1, 2) rotate(20deg)", raster.affine_mul(scale_xf(-1, 2), rot_xf(20))},
		{"skewX(30deg) scale(1.5, 0.5) rotate(-70deg)", raster.affine_mul(skew_x_xf(30), raster.affine_mul(scale_xf(1.5, 0.5), rot_xf(-70)))},
		{"rotate(20deg) scale(0, 2)", raster.affine_mul(rot_xf(20), scale_xf(0, 2))},
		{"rotate(20deg) scale(2, 0)", raster.affine_mul(rot_xf(20), scale_xf(2, 0))},
		{"scale(0)", scale_xf(0, 0)},
	}
	end := raster.Affine{1, 0, 0, 1, 5, 7}
	for c in cases {
		m := transition_matrix_at(c.css, "matrix(1, 0, 0, 1, 5, 7)", 0)
		testing.expectf(t, is_near(m, c.m, 1e-4), "%s at the start: %v, want %v", c.css, m, c.m)
		// Almost at the end: the other list's matrix.
		m = transition_matrix_at(c.css, "matrix(1, 0, 0, 1, 5, 7)", 999)
		testing.expectf(t, is_near(m, end, 0.05), "%s near the end: %v, want %v", c.css, m, end)
	}
}

@(private = "file")
is_near :: proc(v: [6]f32, m: raster.Affine, tol: f32) -> bool {
	w := [6]f32{m.a, m.b, m.c, m.d, m.e, m.f}
	for k in 0 ..< 6 do if abs(v[k] - w[k]) > tol do return false
	return true
}

// A collapsed scale has no remaining shape of its own: growing out of
// scale(0) scales linearly, not with the square of the progress.
@(test)
transform_from_zero_scale_grows_linearly :: proc(t: ^testing.T) {
	m := transition_matrix_at("scale(0)", "rotate(90deg)", 500)
	h := 0.5 * f32(math.cos(math.PI / 4))
	want := raster.Affine{h, h, -h, h, 0, 0}
	testing.expectf(t, is_near(m, want, 1e-3), "halfway: %v, want %v", m, want)
}

@(test)
transform_scale_percent_is_finite :: proc(t: ^testing.T) {
	ui := new_ui(`#x { transform: scale(1e39%); scale: 1e39% }`)
	defer gler.destroy(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	root := gler.mount(ui, gler.col())
	x := gler.add(ui, root, gler.col(id = "x"))
	gler.update(ui)
	s := gler.computed_style(ui, x)
	xf := gler.style_records(ui, s).transform
	op := xf.list.ops[0]
	testing.expectf(t, finite(op.v[0]) && finite(op.v[1]), "transform scale: %v", op.v)
	testing.expectf(t, finite(xf.scale.x) && finite(xf.scale.y), "scale: %v", xf.scale)
}

@(private = "file")
finite :: proc(x: f32) -> bool {
	return !math.is_nan(x) && !math.is_inf(x)
}

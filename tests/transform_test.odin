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
		return sk.computed_records(ui, b).transform.list.ops[0]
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
	defer sk.destroy(ui)
	root := sk.mount(ui, sk.col())
	b := sk.add(ui, root, sk.col(id = "b"))
	sk.update(ui)
	sk.set_class(ui, b, "to", true)
	sk.update(ui)
	sk.step_clock(ui, at)
	sk.update(ui)
	op := sk.computed_records(ui, b).transform.list.ops[0]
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
	defer sk.destroy(ui)
	testing.expect_value(t, len(sk.style_errors(ui)), 0)
	root := sk.mount(ui, sk.col())
	x := sk.add(ui, root, sk.col(id = "x"))
	sk.update(ui)
	s := sk.computed_style(ui, x)
	xf := sk.style_records(ui, s).transform
	op := xf.list.ops[0]
	testing.expectf(t, finite(op.v[0]) && finite(op.v[1]), "transform scale: %v", op.v)
	testing.expectf(t, finite(xf.scale.x) && finite(xf.scale.y), "scale: %v", xf.scale)
}

@(private = "file")
finite :: proc(x: f32) -> bool {
	return !math.is_nan(x) && !math.is_inf(x)
}

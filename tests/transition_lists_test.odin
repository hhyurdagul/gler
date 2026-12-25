package gler_tests

import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"
import "../gler"

// Transitions of lists and records. The expected midpoints are what
// Chromium 158 reports for the same declarations (a CSSTransition paused at
// 50 of 100ms, linear), except where a test says it follows the spec where
// Chromium does not animate (mask-position).

// A box per case, `.on` set on all of them, the clock at `at` of 100ms.
@(private = "file")
run_cases :: proc(css: string, ids: []string, at: i64) -> ^gler.UI {
	ui := new_ui(css, {400, 300})
	kids := make([]gler.Desc, len(ids), context.temp_allocator)
	for id, k in ids do kids[k] = gler.col(id = id, class = "t")
	gler.mount(ui, gler.col(children = kids))
	gler.update(ui)
	for id in ids do gler.set_class(ui, gler.find(ui, id), "on", true)
	gler.update(ui)
	gler.step_clock(ui, at)
	gler.update(ui)
	return ui
}

@(private = "file")
style_of :: proc(ui: ^gler.UI, id: string) -> gler.Style {
	return gler.computed_style(ui, gler.find(ui, id))
}

@(private = "file")
close :: proc(a, b: f32) -> bool {
	return abs(a - b) <= 0.01
}

@(test)
transition_aspect_ratio_visibility_object_position :: proc(t: ^testing.T) {
	ui := run_cases(`
.t { width: 100px; height: 50px; transition: all 100ms linear }
#a { aspect-ratio: 1 / 1 } #a.on { aspect-ratio: 4 / 1 }
#b { aspect-ratio: auto 2 } #b.on { aspect-ratio: auto 8 }
#c { aspect-ratio: auto 2 } #c.on { aspect-ratio: 8 }
#v1 { visibility: visible } #v1.on { visibility: hidden }
#v2 { visibility: hidden } #v2.on { visibility: visible }
#o1 { object-position: 0% 0% } #o1.on { object-position: 100% 50% }
#o2 { object-position: 10px 20px } #o2.on { object-position: 30px 60px }
#o3 { object-position: 10px 20% } #o3.on { object-position: 30% 60px }
`, {"a", "b", "c", "v1", "v2", "o1", "o2", "o3"}, 25)
	defer gler.destroy(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	// A quarter of the way: the ratio goes by its logarithm (Chromium: 1.41421 / 1).
	testing.expect(t, close(style_of(ui, "a").aspect_ratio, 1.41421), fmt.tprint(style_of(ui, "a").aspect_ratio))
	b := style_of(ui, "b")
	testing.expect(t, close(b.aspect_ratio, 2 * math.pow(f32(4), 0.25)) && b.aspect_auto, "auto 2 to auto 8 keeps auto")
	c := style_of(ui, "c")
	testing.expect(t, c.aspect_ratio == 8 && !c.aspect_auto, "auto 2 to 8 does not interpolate: it changes at once")
	// Visible wins over hidden strictly between the ends, either way round.
	testing.expect_value(t, style_of(ui, "v1").visibility, gler.Visibility.Visible)
	testing.expect_value(t, style_of(ui, "v2").visibility, gler.Visibility.Visible)
	pos :: proc(ui: ^gler.UI, id: string) -> [2]gler.Bg_Offset {
		return gler.computed_records(ui, gler.find(ui, id)).object_position
	}
	testing.expect_value(t, pos(ui, "o1")[0].pct, 25)
	testing.expect_value(t, pos(ui, "o1")[1].pct, 12.5)
	testing.expect_value(t, pos(ui, "o2")[0].len.value, 15)
	testing.expect_value(t, pos(ui, "o2")[1].len.value, 30)
	// 10px to 30% and 20% to 60px: the parts interpolate apart (Chromium: calc(15% + 5px) at half).
	testing.expect_value(t, pos(ui, "o3")[0], gler.Bg_Offset{7.5, {7.5, .Px}})
	gler.step_clock(ui, 74)
	gler.update(ui)
	testing.expect_value(t, style_of(ui, "v1").visibility, gler.Visibility.Visible) // at 99ms
	gler.step_clock(ui, 1)
	gler.update(ui)
	testing.expect_value(t, style_of(ui, "v1").visibility, gler.Visibility.Hidden) // at the end
	testing.expect_value(t, style_of(ui, "v2").visibility, gler.Visibility.Visible)
}

@(test)
transition_border_image_sizes :: proc(t: ^testing.T) {
	ui := run_cases(`
.t { width: 100px; height: 50px; transition: all 100ms linear; border: 10px solid; border-image-source: linear-gradient(#ff0000, #0000ff) }
#w { border-image-width: 1px } #w.on { border-image-width: 5px }
#wn { border-image-width: 1 } #wn.on { border-image-width: 3 }
#wm { border-image-width: 1 } #wm.on { border-image-width: 10px }
#o { border-image-outset: 0px } #o.on { border-image-outset: 10px }
#s { border-image-slice: 10 20 30 40 } #s.on { border-image-slice: 30 40 50 60 }
#sp { border-image-slice: 10% } #sp.on { border-image-slice: 30% }
#sf { border-image-slice: 10 fill } #sf.on { border-image-slice: 30 fill }
#sm { border-image-slice: 10 } #sm.on { border-image-slice: 30 fill }
`, {"w", "wn", "wm", "o", "s", "sp", "sf", "sm"}, 50)
	defer gler.destroy(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	rec :: proc(ui: ^gler.UI, id: string) -> gler.Border_Image_Sizes {
		return gler.computed_records(ui, gler.find(ui, id)).border_image
	}
	testing.expect_value(t, rec(ui, "w").width.lengths[0], gler.Length{3, .Px})
	testing.expect_value(t, rec(ui, "wn").width.lengths[0].value, 2)
	testing.expect(t, rec(ui, "wn").width.number[0], "a number stays a number")
	testing.expect_value(t, rec(ui, "wm").width.lengths[0].value, 10) // number to length: at once
	testing.expect_value(t, rec(ui, "o").outset.lengths[0], gler.Length{5, .Px})
	testing.expect_value(t, rec(ui, "s").slice.lengths, [4]gler.Length{{20, .Px}, {30, .Px}, {40, .Px}, {50, .Px}}) // (numbers: image px)
	testing.expect_value(t, rec(ui, "sp").slice.lengths[0], gler.Length{20, .Percent})
	testing.expect(t, rec(ui, "sf").slice.fill && rec(ui, "sf").slice.lengths[0].value == 20, "fill kept")
	testing.expect_value(t, rec(ui, "sm").slice.lengths[0].value, 30) // 10 to 30 fill: at once
}

@(test)
transition_clip_path_shapes :: proc(t: ^testing.T) {
	ui := run_cases(`
.t { width: 100px; height: 50px; transition: all 100ms linear }
#i { clip-path: inset(0px) } #i.on { clip-path: inset(20px 10px 30px 0px) }
#ir { clip-path: inset(0px round 0px) } #ir.on { clip-path: inset(10px round 20px) }
#c { clip-path: circle(10px at 0% 0%) } #c.on { clip-path: circle(30px at 50% 100%) }
#c2 { clip-path: circle(10px) } #c2.on { clip-path: circle(30px at 50% 100%) }
#e { clip-path: ellipse(10px 20px) } #e.on { clip-path: ellipse(30px 40px) }
#p { clip-path: polygon(0 0, 100% 0, 100% 100%) } #p.on { clip-path: polygon(10% 10%, 50% 0, 100% 50%) }
#p2 { clip-path: polygon(0 0, 100% 0, 100% 100%) } #p2.on { clip-path: polygon(10% 10%, 50% 0, 100% 50%, 0 50%) }
#ic { clip-path: inset(0px) } #ic.on { clip-path: circle(10px) }
#n { clip-path: none } #n.on { clip-path: inset(10px) }
#pa { clip-path: path("M0 0 L10 0 L10 10 Z") } #pa.on { clip-path: path("M0 0 L30 0 L30 30 Z") }
#pb { clip-path: path("M0 0 L10 0 L10 10 Z") } #pb.on { clip-path: path("M0 0 C 1 1 2 2 3 3 Z") }
`, {"i", "ir", "c", "c2", "e", "p", "p2", "ic", "n", "pa", "pb"}, 50)
	defer gler.destroy(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	shape :: proc(ui: ^gler.UI, id: string) -> gler.Clip_Shape {
		return ui.clip_shapes[gler.computed_style(ui, gler.find(ui, id)).clip_path - 1]
	}
	L :: proc(v: f32, u: gler.Length_Unit = .Px) -> gler.Length {
		return {v, u}
	}
	// Chromium: inset(10px 5px 15px 0px), inset(5px round 10px), circle(20px at 25% 50%),
	// circle(20px at 50% 75%), ellipse(20px 30px), polygon(5% 5%, 75% 0px, 100% 75%),
	// path("M 0 0 L 20 0 L 20 20 Z"); the others do not animate.
	testing.expect_value(t, shape(ui, "i").v, [4]gler.Length{L(10), L(5), L(15), L(0)})
	ir := shape(ui, "ir")
	testing.expect_value(t, ir.v[0], L(5))
	testing.expect_value(t, ir.radius[0][0], L(10))
	c := shape(ui, "c")
	testing.expect_value(t, c.v[0], L(20))
	testing.expect_value(t, [2]f32{c.at[0].pct, c.at[1].pct}, [2]f32{25, 50})
	c2 := shape(ui, "c2")
	testing.expect_value(t, c2.at[1].pct, 75)
	e := shape(ui, "e")
	testing.expect_value(t, e.v[0], L(20))
	testing.expect_value(t, e.v[1], L(30))
	pts := shape(ui, "p").points
	want := [3][2]gler.Length{{L(5, .Percent), L(5, .Percent)}, {L(75, .Percent), L(0)}, {L(100, .Percent), L(75, .Percent)}}
	testing.expect_value(t, len(pts), 3)
	for k in 0 ..< min(len(pts), 3) do testing.expect_value(t, pts[k], want[k])
	testing.expect_value(t, len(shape(ui, "p2").points), 4) // a different count: at once
	testing.expect_value(t, shape(ui, "ic").kind, gler.Clip_Kind.Circle)
	testing.expect_value(t, shape(ui, "n").kind, gler.Clip_Kind.Inset)
	pa := shape(ui, "pa")
	testing.expect_value(t, len(pa.path), 3)
	testing.expect_value(t, pa.path[0].p[1], [2]f32{20, 0})
	testing.expect_value(t, pa.path[1].p[1], [2]f32{20, 20})
	testing.expect_value(t, u8(shape(ui, "pb").path[0].kind), 1) // a cubic: at once
}

// Background and mask position and size lists repeat to their least common
// multiple of layers and interpolate item by item; an auto against a length,
// cover or contain does not interpolate. (Chromium animates background-size
// and mask-size, and background-position through its -x and -y; it does not
// animate mask-position, which CSS Masking lists as animatable: followed here.)
@(test)
transition_background_and_mask_lists :: proc(t: ^testing.T) {
	two := "linear-gradient(#ff0000, #0000ff), linear-gradient(#ff0000, #0000ff)"
	ui := run_cases(strings.concatenate({`
.t { width: 100px; height: 50px; transition: all 100ms linear; background-image: `, two, "; mask-image: ", two, ` }
#p1 { background-position: 0px 0px, 10px 10px } #p1.on { background-position: 20px 20px, 30px 30px }
#p2 { background-position: 0px 0px } #p2.on { background-position: 20px 20px, 30px 30px }
#p3 { background-position: left top } #p3.on { background-position: right bottom }
#p4 { background-position: 10px 10px } #p4.on { background-position: 50% 30px }
#s1 { background-size: 10px 10px, 20px 20px } #s1.on { background-size: 50px 30px, 60px 40px }
#s2 { background-size: 10px 10px } #s2.on { background-size: 50px 30px, 60px 40px }
#s3 { background-size: 10px auto } #s3.on { background-size: 50px auto }
#s4 { background-size: 10px auto } #s4.on { background-size: 50px 20px }
#s5 { background-size: auto } #s5.on { background-size: 50px 30px }
#s6 { background-size: cover } #s6.on { background-size: 50px 30px }
#m1 { mask-size: 10px 10px, 20px 20px } #m1.on { mask-size: 50px 30px, 60px 40px }
#m2 { mask-position: 0px 0px } #m2.on { mask-position: 20px 40px }
`}, context.temp_allocator), {"p1", "p2", "p3", "p4", "s1", "s2", "s3", "s4", "s5", "s6", "m1", "m2"}, 50)
	defer gler.destroy(ui)
	for e in gler.style_errors(ui) do fmt.println(e)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	pos :: proc(ui: ^gler.UI, id: string) -> [][2]gler.Bg_Offset {
		return ui.bg_lists[gler.computed_style(ui, gler.find(ui, id)).bg_position - 1].positions
	}
	size :: proc(ui: ^gler.UI, id: string, mask := false) -> []gler.Bg_Size {
		s := gler.computed_style(ui, gler.find(ui, id))
		return ui.bg_lists[(s.mask_size if mask else s.bg_size) - 1].sizes
	}
	px :: proc(o: gler.Bg_Offset) -> [2]f32 {
		return {o.pct, o.len.value}
	}
	p1 := pos(ui, "p1")
	testing.expect_value(t, len(p1), 2)
	testing.expect_value(t, px(p1[0][0]), [2]f32{0, 10}) // 0px to 20px
	testing.expect_value(t, px(p1[1][1]), [2]f32{0, 20}) // 10px to 30px
	p2 := pos(ui, "p2") // one layer against two: repeated (Chromium: 10px 10px, 15px 15px per axis)
	testing.expect_value(t, len(p2), 2)
	testing.expect_value(t, px(p2[1][0]), [2]f32{0, 15})
	testing.expect_value(t, px(pos(ui, "p3")[0][0]), [2]f32{50, 0}) // left to right: 0% to 100%
	testing.expect_value(t, px(pos(ui, "p4")[0][0]), [2]f32{25, 5}) // 10px to 50%: calc(25% + 5px)
	s1 := size(ui, "s1")
	testing.expect_value(t, s1[0].w, gler.Length{30, .Px})
	testing.expect_value(t, s1[1].h, gler.Length{30, .Px})
	s2 := size(ui, "s2")
	testing.expect_value(t, len(s2), 2)
	testing.expect_value(t, s2[1].w, gler.Length{35, .Px}) // 10px repeated against 60px
	testing.expect_value(t, s2[1].h, gler.Length{25, .Px})
	s3 := size(ui, "s3")
	testing.expect_value(t, s3[0].w, gler.Length{30, .Px})
	testing.expect_value(t, s3[0].h.unit, gler.Length_Unit.Auto)
	testing.expect_value(t, size(ui, "s4")[0].h, gler.Length{20, .Px}) // auto against 20px: at once
	testing.expect_value(t, size(ui, "s5")[0].w, gler.Length{50, .Px})
	testing.expect_value(t, size(ui, "s6")[0].w, gler.Length{50, .Px})
	m1 := size(ui, "m1", true)
	testing.expect_value(t, m1[0].w, gler.Length{30, .Px})
	m2 := ui.bg_lists[gler.computed_style(ui, gler.find(ui, "m2")).mask_position - 1].positions
	testing.expect_value(t, px(m2[0][1]), [2]f32{0, 20})
}

// What a transition makes of a list is swept once no style holds it: a long
// run of frames over many boxes does not grow the UI's lists.
@(test)
transition_lists_stay_bounded :: proc(t: ^testing.T) {
	ui := new_ui(`
.t { width: 100px; height: 50px; transition: all 4000ms linear; background-image: linear-gradient(#ff0000, #0000ff) }
.a { background-size: 10px 10px; background-position: 0px 0px; clip-path: inset(0px) }
.a.on { background-size: 50px 30px; background-position: 40px 40px; clip-path: inset(20px) }
`, {400, 300})
	defer gler.destroy(ui)
	kids := make([]gler.Desc, 4, context.temp_allocator)
	for k in 0 ..< 4 do kids[k] = gler.col(id = fmt.tprintf("n%d", k), class = "t a")
	gler.mount(ui, gler.col(children = kids))
	gler.update(ui)
	for k in 0 ..< 4 do gler.set_class(ui, gler.find(ui, fmt.tprintf("n%d", k)), "on", true)
	most := 0
	for _ in 0 ..< 2000 {
		gler.step_clock(ui, 2)
		gler.update(ui)
		most = max(most, len(ui.bg_lists) + len(ui.clip_shapes))
	}
	testing.expectf(t, most < 400, "%d lists and shapes at most", most)
	gler.settle_clock(ui)
	gler.update(ui)
	testing.expect_value(t, ui.clip_shapes[gler.computed_style(ui, gler.find(ui, "n0")).clip_path - 1].v[0], gler.Length{20, .Px})
}

// Keyframes animate the same values.
@(test)
animation_lists_and_shapes :: proc(t: ^testing.T) {
	ui := new_ui(`
@keyframes k {
	from { clip-path: inset(0px); background-size: 10px 10px; object-position: 0% 0%; aspect-ratio: 1; visibility: visible; border-image-width: 1px }
	to { clip-path: inset(20px); background-size: 50px 30px, 60px 40px; object-position: 100% 100%; aspect-ratio: 4; visibility: hidden; border-image-width: 5px }
}
#a { width: 100px; height: 50px; background-image: linear-gradient(#ff0000, #0000ff), linear-gradient(#ff0000, #0000ff); border: 10px solid; border-image-source: linear-gradient(#ff0000, #0000ff); animation: k 100ms linear forwards }
`, {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "a")}))
	gler.update(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	gler.step_clock(ui, 50)
	gler.update(ui)
	s := gler.computed_style(ui, gler.find(ui, "a"))
	testing.expect_value(t, ui.clip_shapes[s.clip_path - 1].v[0], gler.Length{10, .Px})
	sizes := ui.bg_lists[s.bg_size - 1].sizes
	testing.expect_value(t, len(sizes), 2)
	testing.expect_value(t, sizes[0].w, gler.Length{30, .Px})
	testing.expect_value(t, sizes[1].w, gler.Length{35, .Px})
	testing.expect_value(t, s.aspect_ratio, 2)
	testing.expect_value(t, s.visibility, gler.Visibility.Visible)
	rec := gler.computed_records(ui, gler.find(ui, "a"))
	testing.expect_value(t, rec.object_position[0].pct, 50)
	testing.expect_value(t, rec.border_image.width.lengths[0], gler.Length{3, .Px})
	gler.settle_clock(ui)
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "a")).visibility, gler.Visibility.Hidden)
}

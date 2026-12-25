package gler_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "../gler"
import raster "../gler/raster"

// calc(), min(), max() and clamp() (CSS Values 4). The expected sizes are
// what headless Chromium 158 lays out for the same declarations (a 400px
// wide parent, 20px font, getBoundingClientRect; Chromium keeps 1/64 px).

// One `#aN` box per expression, each styled `prop: expression`, in a column
// of a 400 x 300 window, the root font 16px and the boxes' 20px.
@(private = "file")
calc_boxes :: proc(prop: string, exprs: []string, extra := "") -> ^gler.UI {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, ":root { font-size: 16px } col { flex-shrink: 0 }\n.a { font-size: 20px; height: 10px; position: relative }\n")
	for e, k in exprs do fmt.sbprintf(&b, "#a%d {{ %s: %s }}\n", k, prop, e)
	strings.write_string(&b, extra)
	ui := new_ui(strings.to_string(b), {400, 300})
	kids := make([]gler.Desc, len(exprs), context.temp_allocator)
	for _, k in exprs do kids[k] = gler.col(id = fmt.tprintf("a%d", k), class = "a")
	gler.mount(ui, gler.col(children = kids))
	gler.update(ui)
	return ui
}

@(private = "file")
Case :: struct {
	expr: string,
	want: f32, // -1: invalid
}

@(private = "file")
near :: proc(a, b: f32) -> bool {
	return abs(a - b) <= 1.0 / 64
}

@(test)
calc_widths_match_chromium :: proc(t: ^testing.T) {
	cases := []Case {
		{"calc(100% - 20px)", 380},
		{"calc(50% + 1em)", 220},
		{"min(50%, 300px)", 200},
		{"max(50%, 300px)", 300},
		{"clamp(100px, 10%, 200px)", 100},
		{"clamp(100px, 70%, 200px)", 200},
		{"clamp(200px, 10%, 100px)", 200}, // MIN wins over MAX
		{"calc(min(100%, 600px) - 2rem)", 368},
		{"calc((100% - 3 * 10px) / 4)", 92.5},
		{"calc(100% / 3)", 133.328125},
		{"max(10px, min(50%, 3em + 5px))", 65},
		{"calc(1px * 2 * 3)", 6},
		{"min(10px, 5%)", 10},
		{"calc(10px - 50px)", 0}, // a negative size is 0
		{"calc(2 * (3px + 1px))", 8},
		{"calc(100% - (10% + 5px))", 355},
		{"clamp(none, 50%, 100px)", 100},
		{"clamp(10px, 50%, none)", 200},
		{"min(1px)", 1},
		{"calc(-1 * 10px)", 0},
		{"calc(10px * -1 + 100%)", 390},
		{"calc(10px*2)", 20}, // * and / need no space
		{"calc(pi * 10px)", 31.40625},
		// Invalid: the declaration is dropped, the box stretches.
		{"calc(1px + 2)", -1},
		{"calc(10px +2px)", -1},
		{"min(10px 20px)", -1},
		{"calc(5% * 2%)", -1},
		{"calc(10px / 2px)", -1},
		{"max(1px, 2)", -1},
		{"calc()", -1},
		{"calc(1px + )", -1},
		{"calc(1 + 1)", -1}, // a number is not a length
	}
	exprs := make([]string, len(cases), context.temp_allocator)
	for c, k in cases do exprs[k] = c.expr
	ui := calc_boxes("width", exprs)
	defer gler.destroy(ui)
	invalid := 0
	for c, k in cases {
		w := gler.rect(ui, gler.find(ui, fmt.tprintf("a%d", k))).w
		want := c.want if c.want >= 0 else 400
		if c.want < 0 do invalid += 1
		testing.expectf(t, near(w, want), "width: %s: %v, want %v", c.expr, w, want)
	}
	testing.expect_value(t, len(gler.style_errors(ui)), invalid)
}

@(test)
calc_type_errors_name_the_problem :: proc(t: ^testing.T) {
	ui := new_ui(`
#a { width: calc(1px + 2) }
#b { width: calc(1px * 2px) }
#c { width: calc(1px / 2px) }
#d { width: calc(1px+2px) }
#e { width: calc(1px 2px) }
#f { width: calc(sin(1) * 1px) }
#g { border-top-width: calc(5% + 1px) }
#h { padding: calc(1deg) }
`)
	defer gler.destroy(ui)
	msgs := make([dynamic]string, context.temp_allocator)
	for e in gler.style_errors(ui) do append(&msgs, e.message)
	want := []string {
		"cannot add a length and a number",
		"cannot multiply a length and a length",
		"cannot divide by a length",
		"an operator is missing", // `1px+2px` is a length and the length +2px
		"an operator is missing",
		"'sin()' is not supported",
		"percentages are not supported in 'border-top-width'",
		"unsupported unit 'deg'",
	}
	testing.expect_value(t, len(msgs), len(want))
	for w, k in want do if k < len(msgs) do testing.expectf(t, strings.contains(msgs[k], w), "error %d: %q lacks %q", k, msgs[k], w)
}

// Padding, margins and offsets take percentages: an expression mixing them
// resolves against the containing block's width at layout.
@(test)
calc_edges_and_offsets_match_chromium :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { font-size: 16px }
.a { flex-shrink: 0; height: 10px; position: relative; font-size: 20px }
#p1 { padding-left: calc(5% + 2px) }
#p2 { padding-left: min(5%, 10px) }
#p3 { padding-left: calc(10px - 50px) }
#m1 { margin-left: min(5%, 10px) }
#m2 { margin-left: calc(-5% + 2px) }
#l1 { left: calc(100% - 20px) }
#g1 { padding-top: calc(1em + 4px) }
#p4 { padding-left: calc(10px - 20%) }
#p5 { padding-left: calc(100px - 20%) }
`, {400, 300})
	defer gler.destroy(ui)
	ids := []string{"p1", "p2", "p3", "m1", "m2", "l1", "g1", "p4", "p5"}
	kids := make([]gler.Desc, len(ids), context.temp_allocator)
	for id, k in ids do kids[k] = gler.col(id = id, class = "a", children = {gler.col(id = fmt.tprintf("%sk", id))})
	gler.mount(ui, gler.col(children = kids))
	gler.update(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	box := proc(ui: ^gler.UI, id: string) -> gler.Style {
		return gler.computed_style(ui, gler.find(ui, id))
	}
	// Linear expressions are the px and % parts of the style.
	testing.expect_value(t, box(ui, "p1").padding_pct[3], 5)
	testing.expect_value(t, box(ui, "g1").padding[0], 24)
	testing.expect_value(t, box(ui, "p3").padding[3], 0)
	// The laid out edges (the percentage of the 400px parent): p1 22, p2 min(20, 10).
	inner := proc(ui: ^gler.UI, id: string) -> f32 {
		return gler.rect(ui, gler.find(ui, fmt.tprintf("%sk", id))).x - gler.rect(ui, gler.find(ui, id)).x
	}
	testing.expect_value(t, inner(ui, "p1"), 22)
	testing.expect_value(t, inner(ui, "p2"), 10)
	testing.expect_value(t, inner(ui, "p3"), 0)
	testing.expect_value(t, inner(ui, "p4"), 0) // 10px - 80px: a padding is not negative (Chromium: 0)
	testing.expect_value(t, inner(ui, "p5"), 20)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "m1")).x, 10)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "m2")).x, -18)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "l1")).x, 380)
}

// Values that stay numbers: calc() folds to the number the property reads.
@(test)
calc_numbers_match_chromium :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { font-size: 16px }
#a { opacity: calc(1 / 4); z-index: calc(1 + 2); flex-grow: calc(1 + 1); order: calc(1.5); line-height: calc(1.5 * 2) }
#b { opacity: calc(50%); flex-grow: calc(-1); font-size: calc(100% - 2px); line-height: calc(1em + 4px) }
#c { font-size: calc(1rem + 2px); letter-spacing: calc(1px + 1em); border-top-style: solid; border-top-width: calc(1px + 2px) }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "a"), gler.col(id = "b"), gler.col(id = "c")}))
	gler.update(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	a, b, c := gler.computed_style(ui, gler.find(ui, "a")), gler.computed_style(ui, gler.find(ui, "b")), gler.computed_style(ui, gler.find(ui, "c"))
	testing.expect_value(t, a.opacity, 0.25)
	testing.expect_value(t, a.z_index, 3)
	testing.expect_value(t, a.flex_grow, 2)
	testing.expect_value(t, a.order, 2) // an integer: 1.5 rounds
	testing.expect_value(t, a.line_height, gler.Length{3, .Em})
	testing.expect_value(t, b.opacity, 0.5)
	testing.expect_value(t, b.flex_grow, 0) // clamped, not an error
	testing.expect_value(t, b.font_size, 14) // 100% of the root's 16, less 2px
	testing.expect_value(t, b.line_height, gler.Length{18, .Px})
	testing.expect_value(t, c.font_size, 18)
	testing.expect_value(t, c.letter_spacing, 19)
	testing.expect_value(t, c.border_width[0], 3)
}

// An expression is parsed from the tokens var() leaves, so a variable holds
// a whole expression or a part of one.
@(test)
calc_with_var_substitution :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { --total: calc(100% - 20px); --gap: 10px; --pct: 25%; font-size: 16px }
#a { width: var(--total) }
#b { width: calc(100% - var(--gap) * 2) }
#c { width: min(var(--pct), var(--gap)) }
#d { width: calc(var(--missing, 5px) + var(--pct)) }
#e { --inner: max(var(--gap), 1em); width: calc(var(--inner) * 2) }
#f { width: calc(var(--gap) + 1) }
`, {400, 300})
	defer gler.destroy(ui)
	ids := []string{"a", "b", "c", "d", "e", "f"}
	kids := make([]gler.Desc, len(ids), context.temp_allocator)
	for id, k in ids do kids[k] = gler.col(id = id, class = "x")
	gler.mount(ui, gler.col(children = kids))
	gler.update(ui)
	w := proc(ui: ^gler.UI, id: string) -> f32 {
		return gler.rect(ui, gler.find(ui, id)).w
	}
	testing.expect_value(t, w(ui, "a"), 380)
	testing.expect_value(t, w(ui, "b"), 380)
	testing.expect_value(t, w(ui, "c"), 10)
	testing.expect_value(t, w(ui, "d"), 105) // 5px + 25% of 400
	testing.expect_value(t, w(ui, "e"), 32) // max(10px, 1em = 16px) * 2
	// 10px + 1 is a type error, found when the variable is substituted.
	testing.expect_value(t, w(ui, "f"), 400)
	errs := gler.style_errors(ui)
	testing.expect_value(t, len(errs), 1)
	if len(errs) == 1 do testing.expect(t, strings.contains(errs[0].message, "cannot add a length and a number"), errs[0].message)
}

// vw, vh, vmin and vmax in an expression follow the window; a percentage
// alongside them resolves at layout against the parent.
@(test)
calc_viewport_units_follow_resizes :: proc(t: ^testing.T) {
	ui := new_ui(`
#a { width: calc(100vw - 20px) }
#b { width: calc(50% + 10vh) }
#c { width: min(50%, 20vmin) }
#d { width: max(10vmax, 5%) }
`, {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "a"), gler.col(id = "b"), gler.col(id = "c"), gler.col(id = "d")}))
	gler.update(ui)
	w := proc(ui: ^gler.UI, id: string) -> f32 {
		return gler.rect(ui, gler.find(ui, id)).w
	}
	testing.expect_value(t, w(ui, "a"), 380)
	testing.expect_value(t, w(ui, "b"), 230) // 200 + 30
	testing.expect_value(t, w(ui, "c"), 60) // min(200, 60)
	testing.expect_value(t, w(ui, "d"), 40) // max(40, 20)
	gler.set_window_size(ui, {800, 500})
	gler.update(ui)
	testing.expect_value(t, w(ui, "a"), 780)
	testing.expect_value(t, w(ui, "b"), 450) // 400 + 50
	testing.expect_value(t, w(ui, "c"), 100) // min(400, 100)
	testing.expect_value(t, w(ui, "d"), 80)  // max(80, 40)
}

// A computed expression that depends on a percentage is a record of the
// UI's pools: resizing through many sizes does not grow them without bound.
@(test)
calc_records_are_swept :: proc(t: ^testing.T) {
	ui := new_ui(`
#a { width: calc(100% - 3vw) }
#b { padding-left: min(5%, 2vw) }
#c { transform: translateX(calc(50% - 1vw)); border-radius: calc(10% + 1vw) }
`, {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "a"), gler.col(id = "b"), gler.col(id = "c")}))
	gler.update(ui)
	for k in 0 ..< 3000 {
		gler.set_window_size(ui, {f32(400 + k), 300})
		gler.update(ui)
	}
	testing.expect(t, near(gler.rect(ui, gler.find(ui, "a")).w, 3399 * 0.97))
	testing.expectf(t, gler.pool_records(ui) < 3 * 1024, "%d records", gler.pool_records(ui))
}

// Linear expressions transition: the px and % parts interpolate apart.
@(test)
calc_transitions_interpolate_linear_parts :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: flex-start }
#a { width: calc(100% - 20px); height: 10px; transition: width 100ms linear }
#a.on { width: calc(50% - 60px) }
#b { width: calc(100% - 20px); height: 10px; transition: width 100ms linear }
#b.on { width: min(50%, 100px) }
`, {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.col(id = "a"), gler.col(id = "b")}))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "a")).w, 380)
	gler.set_class(ui, gler.find(ui, "a"), "on", true)
	gler.set_class(ui, gler.find(ui, "b"), "on", true)
	gler.update(ui)
	gler.step_clock(ui, 50)
	gler.update(ui)
	// Halfway: (100% - 20px) -> (50% - 60px) is 75% - 40px = 260.
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "a")).w, 260)
	// An expression that is not one term changes at once.
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "b")).w, 100)
	gler.settle_clock(ui)
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "a")).w, 140)
}

// calc() in the lists and records other stages read: transforms, radii,
// background position and size, grid tracks, painted and hit as in a browser.
@(test)
calc_in_painted_and_list_values :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #ffffff; font-size: 16px }
#root { padding: 10px; align-items: flex-start }
#mv { width: 100px; height: 20px; flex-shrink: 0; background: #ff0000; transform: translate(calc(50% - 10px), calc(100% + 1px)) }
#rd { width: 200px; height: 200px; flex-shrink: 0; background: #0000ff; border-radius: min(50%, 10px) }
#bg { width: 100px; height: 40px; flex-shrink: 0; background: linear-gradient(#00ff00, #00ff00) calc(100% - 10px) 0 / calc(10% + 10px) 20px no-repeat }
#g { display: grid; grid-template-columns: calc(100% - 100px) minmax(calc(10px + 1em), 100px); width: 300px; height: 20px; flex-shrink: 0 }
`, {240, 600})
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	mv := gler.add(ui, root, gler.col(id = "mv"))
	gler.add(ui, root, gler.col(id = "rd"))
	gler.add(ui, root, gler.col(id = "bg"))
	g := gler.add(ui, root, gler.col(id = "g"))
	g1 := gler.add(ui, g, gler.col(id = "g1"))
	g2 := gler.add(ui, g, gler.col(id = "g2"))
	gler.update(ui)
	for e in gler.style_errors(ui) do fmt.println(e)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	canvas := gler.render(ui)
	defer raster.destroy_canvas(&canvas)
	px :: proc(c: ^raster.Canvas, x, y: int) -> [4]u8 {
		return raster.pixel(c, x, y)
	}
	RED, WHITE, BLUE, GREEN := [4]u8{255, 0, 0, 255}, [4]u8{255, 255, 255, 255}, [4]u8{0, 0, 255, 255}, [4]u8{0, 255, 0, 255}
	// translate(50% - 10px, 100% + 1px) of the 100 x 20 box at (10, 10): by (40, 21).
	testing.expect_value(t, gler.rect(ui, mv), gler.Rect{10, 10, 100, 20})
	testing.expect_value(t, px(&canvas, 55, 40), RED)
	testing.expect_value(t, px(&canvas, 20, 15), WHITE)
	hit, _ := gler.node_at(ui, {55, 40})
	testing.expect_value(t, hit, mv)
	// The corner radius is 10px, not 50% of 200: the box's corner (10, 30) is cut, and (30, 50) inside.
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "rd")).y, 30)
	testing.expect_value(t, px(&canvas, 11, 31), WHITE)
	testing.expect_value(t, px(&canvas, 30, 50), BLUE)
	// The layer: calc(100% - 10px) of the room left by the 20px (10% + 10px) wide tile.
	by := int(gler.rect(ui, gler.find(ui, "bg")).y)
	testing.expect_value(t, px(&canvas, 10 + 65, by + 5), WHITE) // left of the tile (70..90)
	testing.expect_value(t, px(&canvas, 10 + 75, by + 5), GREEN)
	testing.expect_value(t, px(&canvas, 10 + 75, by + 25), WHITE) // below its 20px height
	// Grid tracks: 300 - 100, and minmax(10px + 1em, 100px) takes the rest up to 100.
	testing.expect_value(t, gler.rect(ui, g1).w, 200)
	testing.expect_value(t, gler.rect(ui, g2).w, 100)
}

// Keyframes take expressions too; a `px + %` pair interpolates apart.
@(test)
calc_in_keyframes :: proc(t: ^testing.T) {
	ui := new_ui(`
@keyframes grow { from { width: calc(100% - 20px); margin-left: calc(1em + 4px) } to { width: calc(50% - 60px); margin-left: calc(2em + 4px) } }
#root { align-items: flex-start }
#a { height: 10px; font-size: 10px; animation: grow 100ms linear forwards }
`, {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.col(id = "a")}))
	gler.update(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	gler.step_clock(ui, 50)
	gler.update(ui)
	a := gler.rect(ui, gler.find(ui, "a"))
	testing.expect_value(t, a.w, 260) // 75% - 40px of 400
	testing.expect_value(t, a.x, 19) // 14px at the start, 24px at the end
	gler.settle_clock(ui)
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "a")).w, 140)
}

// A gap may be a calc(): without a percentage it is px, with one it
// resolves at layout against the content box (a percentage gap's basis).
@(test)
calc_in_gap :: proc(t: ^testing.T) {
	ui := new_ui(`
.r { flex-direction: row; width: 200px; font-size: 10px }
.r > * { width: 10px; height: 10px }
#a { column-gap: calc(1em + 4px) }
#b { column-gap: calc(10% + 4px) }
#c { column-gap: min(10%, 5px) }
#d { column-gap: calc(50% - 300px) }
#e { gap: 5px calc(10% + 10px); transition: column-gap 100ms linear }
#e.wide { column-gap: calc(30% + 10px) }
#f { flex-direction: column; height: 100px; row-gap: calc(10% + 1em) }
#bad { column-gap: calc(1px + 2) }
`)
	defer gler.destroy(ui)
	rows := []string{"a", "b", "c", "d", "e"}
	kids := make([]gler.Desc, len(rows) + 1, context.temp_allocator)
	for id, k in rows do kids[k] = gler.col(id = id, class = "r", children = {gler.col(id = fmt.tprintf("%s1", id)), gler.col(id = fmt.tprintf("%s2", id))})
	kids[len(rows)] = gler.col(id = "f", class = "r", children = {gler.col(id = "f1"), gler.col(id = "f2")})
	gler.mount(ui, gler.col(children = kids))
	gler.update(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 1) // #bad matches nothing, but is still a type error
	gap :: proc(ui: ^gler.UI, id: string) -> f32 {
		return gler.rect(ui, gler.find(ui, fmt.tprintf("%s2", id))).x - gler.rect(ui, gler.find(ui, fmt.tprintf("%s1", id))).x - 10
	}
	testing.expect_value(t, gap(ui, "a"), 14)
	testing.expect_value(t, gap(ui, "b"), 24) // 10% of 200 + 4
	testing.expect_value(t, gap(ui, "c"), 5)
	testing.expect_value(t, gap(ui, "d"), 0) // negative: 0
	testing.expect_value(t, gap(ui, "e"), 30)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "f2")).y - gler.rect(ui, gler.find(ui, "f1")).y - 10, 20) // 10% of 100 + 1em of 10
	// Linear expressions interpolate their parts apart: (10% + 10px) to (30% + 10px).
	gler.set_class(ui, gler.find(ui, "e"), "wide", true)
	gler.update(ui)
	gler.step_clock(ui, 50)
	gler.update(ui)
	testing.expect_value(t, gap(ui, "e"), 50) // 20% of 200 + 10
	gler.settle_clock(ui)
	gler.update(ui)
	testing.expect_value(t, gap(ui, "e"), 70)
}

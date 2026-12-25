package gler_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "../gler"
import raster "../gler/raster"

// Container queries and size containment. The expected boxes are what
// Chromium 158 lays out for the same sheet on <div>s (`display: flex`,
// columns unless `.row`, `box-sizing: border-box`) in an 800x600 body.

@(private = "file")
CQ_SHEET :: `
.a { container-type: inline-size; width: 50%; padding: 10px; }
.a-kid { height: 10px; }
@container (width > 300px) { .a-kid { height: 30px; width: 100px; } }
.b-row { height: 60px; }
.b1 { container-type: inline-size; flex: none; padding: 0 5px; }
.b2 { container-type: size; padding: 3px; }
.b-fill { width: 200px; height: 40px; }
.outer { container: outer / size; height: 120px; width: 700px; }
.inner { container-type: inline-size; width: 300px; }
.c-kid { height: 5px; }
@container outer (width > 500px) { .c-kid { height: 15px; } }
@container (width > 500px) { .c-kid { width: 50px; } }
.d-kid { height: 1px; }
@container (height > 100px) { .d-kid { height: 25px; } }
.e { container-type: inline-size; width: 320px; font-size: 20px; }
.e-kid { height: 2px; }
@container (width >= 16em) and (not (width > 400px)) { .e-kid { height: 22px; } }
.e-kid2 { height: 3px; }
@container (width < 10px) or (inline-size = 320px) { .e-kid2 { height: 33px; } }
.g1 { container-type: inline-size; }
.g2 { container-type: inline-size; width: 100px; }
@container (width > 400px) { .g2 { width: 300px; } }
.leaf { height: 4px; }
@container (width > 200px) { .leaf { height: 40px; } }
.h1 { container: foo / inline-size; width: 600px; }
.h2 { container-name: foo; }
.hkid { height: 1px; }
@container foo (width > 500px) { .hkid { height: 11px; } }
@container foo { .hkid2 { height: 12px; } }
.v { container-type: inline-size; writing-mode: vertical-rl; height: 100px; width: 50px; }
.vkid { width: 1px; }
@container (inline-size > 90px) { .vkid { width: 9px; } }
@container (width > 40px) { .vkid2 { width: 7px; } }
`

@(private = "file")
cq_tree :: proc() -> gler.Desc {
	box :: proc(class: string, children: []gler.Desc = nil) -> gler.Desc {
		return gler.col(id = class, class = class, children = children)
	}
	return gler.col(id = "page", children = {
		box("a", {box("a-kid")}),
		gler.row(id = "b-row", class = "b-row", children = {box("b1", {gler.col(class = "b-fill")}), box("b2", {gler.col(class = "b-fill")})}),
		box("outer", {box("inner", {box("c-kid"), box("d-kid")})}),
		box("e", {box("e-kid"), box("e-kid2")}),
		box("g1", {box("g2", {box("leaf")})}),
		box("h1", {box("h2", {box("hkid"), box("hkid2")})}),
		gler.row(children = {box("v", {box("vkid"), box("vkid2")})}),
	})
}

@(test)
container_queries_lay_out_as_in_chromium :: proc(t: ^testing.T) {
	ui := new_ui(":root { display: flex } #page { flex: 1 }" + CQ_SHEET, {800, 600})
	defer gler.destroy(ui)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
	gler.mount(ui, cq_tree())
	gler.update(ui)
	Want :: struct {
		id:         string,
		x, y, w, h: f32,
		why:        string,
	}
	wants := []Want {
		{"a", 0, 0, 400, 50, "an inline-size container is as tall as its content"},
		{"a-kid", 10, 10, 100, 30, "its content box is 380px wide"},
		{"b-row", 0, 50, 800, 60, ""},
		{"b1", 0, 50, 10, 60, "inline-size containment: as wide as its padding"},
		{"b2", 10, 50, 6, 60, "size containment: its content adds nothing"},
		{"outer", 0, 110, 700, 120, ""},
		{"inner", 0, 110, 300, 40, ""},
		{"c-kid", 0, 110, 300, 15, "a named query skips the nearer unnamed container; the unnamed one finds the 300px one"},
		{"d-kid", 0, 125, 300, 25, "a height query skips the inline-size container"},
		{"e", 0, 230, 320, 55, ""},
		{"e-kid", 0, 230, 320, 22, "and, not; em is the container's font size"},
		{"e-kid2", 0, 252, 320, 33, "or; inline-size"},
		{"g1", 0, 285, 800, 40, ""},
		{"g2", 0, 285, 300, 40, "a query on g1 widens g2"},
		{"leaf", 0, 285, 300, 40, "...which a query on g2 then reads: two rounds"},
		{"h1", 0, 325, 600, 23, ""},
		{"h2", 0, 325, 600, 23, ""},
		{"hkid", 0, 325, 600, 11, "a size query skips a named container that is not a size container"},
		{"hkid2", 0, 336, 600, 12, "a query giving only a name finds any container with it"},
	}
	for w in wants {
		got := gler.rect(ui, gler.find(ui, w.id))
		testing.expectf(t, got == gler.Rect{w.x, w.y, w.w, w.h}, "#%s: got %v, want %v %v %v %v (%s)", w.id, got, w.x, w.y, w.w, w.h, w.why)
	}
	// A vertical inline-size container measures its inline size along y; a
	// width query skips it (its width is not contained).
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "v")).h, 100)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "vkid")).w, 9)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "vkid2")).width, gler.Length{0, .Auto})
}

// Container units in lengths, calc(), grid tracks and queries, against
// Chromium 158 (its positions are in 1/64 px).
@(test)
container_units_lay_out_as_in_chromium :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { display: flex } #page { flex: 1 }
col { flex-shrink: 0 }
.s { container: s / size; width: 500px; height: 300px; }
.o { container-type: inline-size; width: 400px; padding: 0 10px; }
.a { width: 10cqw; height: 10cqh; }
.b { width: 10cqi; height: 10cqb; }
.c { width: 10cqmin; height: 10cqmax; }
.d { writing-mode: vertical-rl; width: 10cqi; height: 10cqb; }
.e { width: calc(50cqw + 10px); height: calc(2cqh - 1px); }
.f { font-size: 5cqw; width: 2em; height: 1px; }
.g { flex-direction: row; padding: 1cqw 2cqw; margin-left: 3cqw; gap: 1cqw; }
.g > col { width: 10px; height: 10px; }
.h { position: relative; left: 2cqw; top: 1cqh; width: 10px; height: 10px; }
.gr { display: grid; grid-template-columns: 10cqw 20cqi; grid-auto-rows: 2cqh; width: max-content; }
.i { container-type: inline-size; width: 50cqw; }
.k { width: 50cqw; height: 10cqh; }
.n { width: 100px; }
.m { width: 10cqw; height: 3px; }
.v { container-type: size; writing-mode: vertical-rl; width: 200px; height: 100px; }
.hz { writing-mode: horizontal-tb; width: 10cqi; height: 10cqb; }
.vk { width: 10cqi; height: 10cqb; }
.q { height: 1px; }
@container (width > 40cqw) { .q { height: 2px; } }
@container (width > 60cqw) { .q { width: 3px; } }
.q2 { height: 1px; }
@container s (width < 70cqw) { .q2 { height: 4px; } }
`, {800, 600})
	defer gler.destroy(ui)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
	box :: proc(class: string, children: []gler.Desc = nil) -> gler.Desc {
		return gler.col(id = class, class = class, children = children)
	}
	gler.mount(ui, gler.col(id = "page", children = {
		box("s", {box("o", {
			box("a"), box("b"), box("c"), box("d"), box("e"), box("f"),
			box("g", {gler.col(id = "g1"), gler.col(id = "g2")}),
			box("h"),
			box("gr", {gler.col(id = "gr1"), gler.col(id = "gr2")}),
			box("i", {box("k"), box("q"), box("q2")}),
		})}),
		box("n", {box("m")}),
		box("v", {box("hz"), box("vk")}),
	}))
	gler.update(ui)
	Want :: struct {
		id:         string,
		x, y, w, h: f32,
	}
	wants := []Want {
		{"o", 0, 0, 400, 211.59375},
		{"a", 10, 0, 38, 30},          // cqw: o's content box; cqh: s's (o contains only its width)
		{"b", 10, 30, 38, 30},
		{"c", 10, 60, 30, 38},
		{"d", 10, 98, 30, 38},         // cqi and cqb in the element's own (vertical) writing mode
		{"e", 10, 136, 200, 5},
		{"f", 10, 141, 38, 1},         // em of a font-size in cqw
		{"g", 21.390625, 142, 368.609375, 17.59375},
		{"g1", 28.984375, 145.796875, 10, 10},
		{"g2", 42.78125, 145.796875, 10, 10},
		{"h", 17.59375, 162.59375, 10, 10},
		{"gr1", 10, 169.59375, 38, 6}, // grid tracks
		{"gr2", 48, 169.59375, 76, 6},
		{"i", 10, 175.59375, 190, 36},
		{"k", 10, 175.59375, 95, 30},  // a container inside a container
		{"q", 10, 205.59375, 190, 2},  // a query's cqw: the containers around its container
		{"q2", 10, 207.59375, 190, 4}, // ... and the window's when there are none
		{"m", 0, 300, 80, 3},          // no container: the window
		{"hz", 180, 303, 20, 10},      // horizontal-tb in a vertical container: its own inline axis, x
		{"vk", 170, 303, 10, 20},      // ... a vertical one's, y
	}
	for w in wants {
		got := gler.rect(ui, gler.find(ui, w.id))
		close := abs(got.x - w.x) < 0.02 && abs(got.y - w.y) < 0.02 && abs(got.w - w.w) < 0.02 && abs(got.h - w.h) < 0.02
		testing.expectf(t, close, "#%s: got %v, want %v %v %v %v", w.id, got, w.x, w.y, w.w, w.h)
	}
}

// Style queries on custom properties, against Chromium 158: every element
// is a container for them (a named one with `container-type: normal`),
// the value computes on the container (var(), initial), a query that also
// reads a size needs a size container, and an element is the container of
// its own pseudo-elements.
@(test)
style_queries_match_as_in_chromium :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { display: flex } #page { flex: 1 }
col { flex-shrink: 0 }
.k { height: 1px; }
.p1 { --x: 1; }
.p2 { --x: a b; }
.p3 { --y: 2; --x: var(--y); }
.p4 { --x: initial; }
.p5 { container: card / normal; --x: 3; }
.p6 { --z: 5; }
.sz { container-type: inline-size; width: 300px; --x: 1; }
.p7 { --x: 1; }
.p7::before { content: ""; height: 1px; }
@container style(--x: 1) { .k { height: 2px; } .p7::before { height: 11px; } }
@container style(--x: a b) { .k { height: 3px; } }
@container style(--x: var(--y)) { .k { height: 4px; } }
@container style(--x) { .k { width: 7px; } }
@container not style(--x) { .k { width: 8px; } }
@container style((--x: 1) or (--x: 3)) { .k { margin-top: 5px; } }
@container card style(--x: 3) { .k { margin-left: 5px; } }
@container style(--z: 5) and style(--x: 3) { .k { margin-left: 6px; } }
@container style(--x: initial) { .k { height: 9px; } }
@container style(--x: 1) and (width > 0px) { .k { height: 10px; } }
@container style(--X: 1) { .k { height: 12px; } }
`, {800, 600})
	defer gler.destroy(ui)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
	in_ :: proc(class: string, children: ..gler.Desc) -> gler.Desc {
		return gler.col(class = class, children = children)
	}
	k :: proc(id: string) -> gler.Desc {
		return gler.col(id = id, class = "k")
	}
	gler.mount(ui, gler.col(id = "page", children = {
		in_("p1", k("a")), in_("p2", k("b")), in_("p3", k("c")), in_("p4", k("d")),
		in_("p5", in_("p6", k("e"))), in_("sz", k("f")), in_("p1", in_("p4", k("g"))),
		gler.col(id = "h", class = "p7"), k("i"),
	}))
	gler.update(ui)
	Want :: struct {
		id:         string,
		x, y, w, h: f32,
		why:        string,
	}
	wants := []Want {
		{"a", 0, 5, 7, 2, "the parent's value; or"},
		{"b", 0, 7, 7, 3, "a value of two tokens"},
		{"c", 0, 10, 7, 4, "var() in the query computes on the container"},
		{"d", 0, 14, 8, 9, "initial: not set"},
		{"e", 6, 28, 7, 1, "the nearest container named card; and; every element is one"},
		{"f", 0, 34, 7, 10, "with a size feature, the nearest size container"},
		{"g", 0, 44, 8, 9, "initial over an inherited value"},
		{"h", 0, 53, 800, 11, "an element answers for its ::before"},
		{"i", 0, 64, 8, 9, "the root: nothing set; names are case-sensitive"},
	}
	for w in wants {
		got := gler.rect(ui, gler.find(ui, w.id))
		testing.expectf(t, got == gler.Rect{w.x, w.y, w.w, w.h}, "#%s: got %v, want %v %v %v %v (%s)", w.id, got, w.x, w.y, w.w, w.h, w.why)
	}
}

// Values Gler keeps with their units until paint (backgrounds, masks,
// clip-path, object-position) or that it computes into records (shadows,
// radii, transforms, filters, outlines) draw with container units as with
// the px they compute to: here 1cqw is 2px, 1cqh 1px.
@(test)
container_units_paint_as_their_px :: proc(t: ^testing.T) {
	SHEET :: `
:root {{ background: #fff; align-items: flex-start; }}
.c {{ container-type: size; width: 200px; height: 100px; }}
.x {{ width: 100px; height: 60px; margin: 10px; border-radius: %s; box-shadow: %s red; outline: %s solid #00f; outline-offset: %s;
     background: linear-gradient(red %s, #00f 0) %s / %s no-repeat, radial-gradient(circle %s at %s, #0f0 50%%, #ff0 0); }}
.y {{ width: 60px; height: 40px; background: #f0f; clip-path: inset(%s round %s); transform: translate(%s); filter: drop-shadow(%s #0ff); }}
.z {{ width: 60px; height: 40px; background: #0f0; mask: linear-gradient(#000 %s, transparent 0) %s / %s no-repeat; }}
.i {{ width: 40px; height: 30px; object-fit: none; object-position: %s; }}
`
	CQ := []any {
		"4cqw", "2cqw 3cqh 1cqw", "1cqw", "2cqh", "5cqw", "calc(50% + 2cqw) 4cqh", "20cqw 30cqh", "5cqmin", "10cqw 5cqh",
		"2cqh 3cqw", "2cqw", "5cqw, 2cqh", "1cqw 1cqh 0", "4cqw", "2cqw 1cqh", "20cqw 20cqh", "3cqw 2cqh",
	}
	PX := []any {
		"8px", "4px 3px 2px", "2px", "2px", "10px", "calc(50% + 4px) 4px", "40px 30px", "5px", "20px 5px",
		"2px 6px", "4px", "10px, 2px", "2px 1px 0", "8px", "4px 1px", "40px 20px", "6px 2px",
	}
	src := raster.make_canvas(8, 8, {255, 0, 0, 255})
	png, ok := raster.encode_png(&src, context.temp_allocator)
	raster.destroy_canvas(&src)
	testing.expect(t, ok)
	draw :: proc(t: ^testing.T, sheet: string, png: []byte) -> raster.Canvas {
		ui := new_ui(sheet, {300, 200})
		defer gler.destroy(ui)
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
		testing.expect_value(t, gler.add_image(ui, "dot", png), "")
		gler.mount(ui, gler.col(class = "c", children = {gler.col(class = "x"), gler.col(class = "y"), gler.col(class = "z"), gler.image("dot", class = "i")}))
		gler.update(ui)
		return gler.render(ui)
	}
	a := draw(t, fmt.tprintf(SHEET, ..CQ), png)
	defer raster.destroy_canvas(&a)
	b := draw(t, fmt.tprintf(SHEET, ..PX), png)
	defer raster.destroy_canvas(&b)
	same := len(a.pixels) == len(b.pixels)
	if same do for p, k in a.pixels do if p != b.pixels[k] {
		same = false
		break
	}
	testing.expect(t, same, "container units draw otherwise than their px")
}

// Queries follow the container as it is resized (the window, a class),
// and a node added under a container is styled by its queries at once.
@(test)
container_queries_follow_size_changes :: proc(t: ^testing.T) {
	ui := new_ui(`
.c { container-type: inline-size; width: 50%; }
.c.wide { width: 90%; }
.k { height: 10px; }
@container (width >= 300px) { .k { height: 20px; } }
@container (width >= 500px) { .k { height: 30px; } }
`, {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "c", class = "c", children = {gler.col(id = "k", class = "k")}))
	gler.update(ui)
	height :: proc(ui: ^gler.UI, id: string) -> f32 {
		return gler.rect(ui, gler.find(ui, id)).h
	}
	testing.expect_value(t, height(ui, "k"), 10) // 200px
	gler.set_window_size(ui, {700, 300})
	gler.update(ui)
	testing.expect_value(t, height(ui, "k"), 20) // 350px
	gler.set_class(ui, gler.find(ui, "c"), "wide", true)
	gler.update(ui)
	testing.expect_value(t, height(ui, "k"), 30) // 630px
	gler.add(ui, gler.find(ui, "c"), gler.col(id = "k2", class = "k"))
	gler.update(ui)
	testing.expect_value(t, height(ui, "k2"), 30)
	gler.set_window_size(ui, {400, 300})
	gler.update(ui)
	testing.expect_value(t, height(ui, "k"), 20) // 360px
	testing.expect_value(t, height(ui, "k2"), 20)
	// No longer a container: no query holds.
	gler.add_stylesheet(ui, "more.css", ".c { container-type: normal }")
	gler.update(ui)
	testing.expect_value(t, height(ui, "k"), 10)
}

// A container whose own queries change its width (through a wrapping
// column: a taller container pushes its sibling to a second line, which
// halves the lines' width) would flip forever: the rounds stop at their
// bound, and the update ends.
@(test)
container_queries_stop_after_bounded_rounds :: proc(t: ^testing.T) {
	ui := new_ui(`
#w { flex-wrap: wrap; height: 200px; width: 400px; align-content: stretch; }
.c { container-type: inline-size; }
.k { height: 50px; }
@container (width > 300px) { .k { height: 180px; } }
.s { height: 40px; width: 10px; }
`, {800, 600})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "w", children = {gler.col(id = "c", class = "c", children = {gler.col(id = "k", class = "k")}), gler.col(id = "s", class = "s")}))
	styled := ui.nodes_styled
	gler.update(ui)
	rounds := (ui.nodes_styled - styled - 5) / 2 // the whole tree once (root, w, c, k, s), then c and k each round
	testing.expectf(t, rounds == 8, "%d rounds", rounds)
	h := gler.rect(ui, gler.find(ui, "k")).h
	testing.expectf(t, h == 50 || h == 180, "k is %v tall", h)
}

// Container units follow their container as it is resized (the window, a
// class), through nested containers, in grid tracks too; a node added under
// a container takes them at once; without a container they follow the
// window.
@(test)
container_units_follow_size_changes :: proc(t: ^testing.T) {
	ui := new_ui(`
.c { container-type: inline-size; width: 50%; }
.c.wide { width: 90%; }
.k { width: 50cqw; height: 1px; }
.i { container-type: inline-size; width: 50cqw; }
.ik { width: 50cqw; height: 1px; }
.g { display: grid; grid-template-columns: calc(25cqw + 1px); }
.gk { height: 1px; }
.n { width: 10cqw; height: 1px; }
`, {400, 300})
	defer gler.destroy(ui)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
	gler.mount(ui, gler.col(children = {
		gler.col(id = "c", class = "c", children = {
			gler.col(id = "k", class = "k"),
			gler.col(class = "i", children = {gler.col(id = "ik", class = "ik")}),
			gler.col(class = "g", children = {gler.col(id = "gk", class = "gk")}),
		}),
		gler.col(id = "n", class = "n"),
	}))
	gler.update(ui)
	width :: proc(ui: ^gler.UI, id: string) -> f32 {
		return gler.rect(ui, gler.find(ui, id)).w
	}
	check :: proc(t: ^testing.T, ui: ^gler.UI, c: f32, loc := #caller_location) {
		testing.expect_value(t, width(ui, "k"), c / 2, loc)
		testing.expect_value(t, width(ui, "ik"), c / 4, loc)
		testing.expect_value(t, width(ui, "gk"), c / 4 + 1, loc)
	}
	check(t, ui, 200)
	testing.expect_value(t, width(ui, "n"), 40)
	gler.set_window_size(ui, {700, 300})
	gler.update(ui)
	check(t, ui, 350)
	testing.expect_value(t, width(ui, "n"), 70)
	gler.set_class(ui, gler.find(ui, "c"), "wide", true)
	gler.update(ui)
	check(t, ui, 630)
	gler.add(ui, gler.find(ui, "c"), gler.col(id = "k2", class = "k"))
	gler.update(ui)
	testing.expect_value(t, width(ui, "k2"), 315)
	// No longer a container: the window's.
	gler.add_stylesheet(ui, "more.css", ".c { container-type: normal }")
	gler.update(ui)
	testing.expect_value(t, width(ui, "k"), 350)
}

// Container units whose values change what sizes their container from
// outside (a wrapping column: a taller item pushes its sibling to a second
// line, which halves the lines' width) would flip forever: the rounds stop
// at their bound.
@(test)
container_units_stop_after_bounded_rounds :: proc(t: ^testing.T) {
	ui := new_ui(`
#w { flex-wrap: wrap; height: 200px; width: 400px; align-content: stretch; }
.c { container-type: inline-size; }
.k { height: 45cqw; }
.s { height: 40px; width: 10px; }
`, {800, 600})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "w", children = {gler.col(id = "c", class = "c", children = {gler.col(id = "k", class = "k")}), gler.col(id = "s", class = "s")}))
	styled := ui.nodes_styled
	gler.update(ui)
	rounds := (ui.nodes_styled - styled - 5) / 2 // the whole tree once (root, w, c, k, s), then c and k each round
	testing.expectf(t, rounds == 8, "%d rounds", rounds)
}

// Style queries follow the custom properties of their container as they
// change (a class on the container, on an ancestor it inherits from, a
// var() they come from), and a container's name.
@(test)
style_queries_follow_custom_property_changes :: proc(t: ^testing.T) {
	ui := new_ui(`
.a.on { --x: 1; }
.b.on { --y: 1; }
.p { --x: var(--y, 0); }
.k { height: 1px; }
@container style(--x: 1) { .k { height: 2px; } }
.named { container-name: card; }
.k2 { height: 1px; }
@container card style(--x: 1) { .k2 { height: 3px; } }
`, {800, 600})
	defer gler.destroy(ui)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
	gler.mount(ui, gler.col(children = {
		gler.col(id = "a", class = "a", children = {gler.col(children = {gler.col(id = "k", class = "k"), gler.col(id = "k2", class = "k2")})}),
		gler.col(id = "b", class = "b", children = {gler.col(id = "p", class = "p", children = {gler.col(id = "pk", class = "k")})}),
	}))
	gler.update(ui)
	height :: proc(ui: ^gler.UI, id: string) -> f32 {
		return gler.rect(ui, gler.find(ui, id)).h
	}
	testing.expect_value(t, height(ui, "k"), 1)
	testing.expect_value(t, height(ui, "pk"), 1)
	gler.set_class(ui, gler.find(ui, "a"), "on", true)
	gler.update(ui)
	testing.expect_value(t, height(ui, "k"), 2) // inherited by the nearest container
	testing.expect_value(t, height(ui, "k2"), 1)
	gler.set_class(ui, gler.find(ui, "a"), "named", true)
	gler.update(ui)
	testing.expect_value(t, height(ui, "k2"), 3)
	gler.set_class(ui, gler.find(ui, "b"), "on", true)
	gler.update(ui)
	testing.expect_value(t, height(ui, "pk"), 2) // through var()
	gler.set_class(ui, gler.find(ui, "a"), "on", false)
	gler.set_class(ui, gler.find(ui, "b"), "on", false)
	gler.update(ui)
	testing.expect_value(t, height(ui, "k"), 1)
	testing.expect_value(t, height(ui, "k2"), 1)
	testing.expect_value(t, height(ui, "pk"), 1)
}

// A class making a node a container, or naming it, restyles what is below
// it; rules nested in a style rule query too.
@(test)
container_queries_follow_container_changes :: proc(t: ^testing.T) {
	ui := new_ui(`
#c { width: 300px; }
#c.on { container-type: inline-size; }
#c.named { container-name: card; }
.k { height: 1px; @container (width > 200px) { height: 2px; } }
.k2 { height: 1px; }
@container card (width > 200px) { .k2 { height: 3px; } }
`, {800, 600})
	defer gler.destroy(ui)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
	gler.mount(ui, gler.col(id = "c", children = {gler.col(id = "k", class = "k"), gler.col(id = "k2", class = "k2")}))
	gler.update(ui)
	height :: proc(ui: ^gler.UI, id: string) -> f32 {
		return gler.rect(ui, gler.find(ui, id)).h
	}
	c := gler.find(ui, "c")
	testing.expect_value(t, height(ui, "k"), 1)
	gler.set_class(ui, c, "on", true)
	gler.update(ui)
	testing.expect_value(t, height(ui, "k"), 2)
	testing.expect_value(t, height(ui, "k2"), 1)
	gler.set_class(ui, c, "named", true)
	gler.update(ui)
	testing.expect_value(t, height(ui, "k2"), 3)
	gler.set_class(ui, c, "on", false)
	gler.update(ui)
	testing.expect_value(t, height(ui, "k"), 1)
	testing.expect_value(t, height(ui, "k2"), 1)
}

@(test)
container_properties_parse :: proc(t: ^testing.T) {
	ui := new_ui(`
#a { container: card / size; }
#b { container: x y; }
#c { container-name: z; container-type: inline-size; }
#d { container: none / inline-size; }
`)
	defer gler.destroy(ui)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
	gler.mount(ui, gler.col(children = {gler.col(id = "a"), gler.col(id = "b"), gler.col(id = "c"), gler.col(id = "d")}))
	gler.update(ui)
	style :: proc(ui: ^gler.UI, id: string) -> gler.Style {
		return gler.computed_style(ui, gler.find(ui, id))
	}
	testing.expect_value(t, style(ui, "a").container_type, gler.Container_Type.Size)
	testing.expect_value(t, style(ui, "b").container_type, gler.Container_Type.Normal) // the shorthand resets it
	testing.expect_value(t, style(ui, "c").container_type, gler.Container_Type.Inline_Size)
	testing.expect_value(t, style(ui, "d").container_type, gler.Container_Type.Inline_Size)
	testing.expect(t, style(ui, "a").container_name != 0 && style(ui, "b").container_name != 0)
	testing.expect(t, style(ui, "a").container_name != style(ui, "b").container_name)
	testing.expect_value(t, style(ui, "d").container_name, 0)

	bad := []string {
		"#x { container-type: scroll-state }",
		"#x { container-name: none x }",
		"#x { container-name: and }",
		"#x { container-name: 1px }",
		"#x { container: / size }",
		"#x { container: a / size b }",
		"#x { container: a / wide }",
	}
	for src in bad {
		u := new_ui(src)
		errs := gler.style_errors(u)
		testing.expectf(t, len(errs) == 1, "%s: want one error, got %v", src, errs)
		gler.destroy(u)
	}
}

@(test)
container_rules_report_bad_queries :: proc(t: ^testing.T) {
	Case :: struct {
		src:  string,
		want: string,
	}
	cases := []Case {
		{"@container { .x { color: red } }", "needs a container name or a query"},
		{"@container (colour > 1px) { .x { color: red } }", "unknown container feature 'colour'"},
		{"@container (width > red) { .x { color: red } }", "expected a length"},
		{"@container (orientation > 1px) { .x { color: red } }", "'orientation' takes no"},
		{"@container scroll-state(stuck: top) { .x { color: red } }", "'scroll-state()' container queries are not supported"},
		{"@container style(color: red) { .x { color: red } }", "only custom properties (--name) can be queried"},
		{"@container style() { .x { color: red } }", "empty style() query"},
		{"@container style(--x 1) { .x { color: red } }", "expected ':' after '--x' in style()"},
		{"@container style((--x: 1) and (--y: 2) or (--z: 3)) { .x { color: red } }", "mixing 'and' and 'or' needs parentheses"},
		{"@container (width > 2cqz) { .x { color: red } }", "expected a length"},
		{"@container none (width > 1px) { .x { color: red } }", "'none' cannot be a container name"},
		{"@container card (width > 1px) and { .x { color: red } }", "condition ends with 'and'"},
	}
	for c in cases {
		ui := new_ui(c.src)
		errs := gler.style_errors(ui)
		msgs := make([dynamic]string, context.temp_allocator)
		for e in errs do append(&msgs, e.message)
		joined := strings.join(msgs[:], " | ", context.temp_allocator)
		testing.expectf(t, len(errs) == 1 && strings.contains(joined, c.want), "%s: got %s, want %q", c.src, joined, c.want)
		gler.destroy(ui)
	}
	// An unknown feature is neither true nor false: `or` still holds.
	ui := new_ui(`
.c { container-type: inline-size; width: 100px; }
.k { height: 1px; }
@container (colour) or (width = 100px) { .k { height: 2px; } }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(class = "c", children = {gler.col(id = "k", class = "k")}))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "k")).h, 2)
}

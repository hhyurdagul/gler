package skald_tests

import "core:strings"
import "core:testing"
import sk "../skald"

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
cq_tree :: proc() -> sk.Desc {
	box :: proc(class: string, children: []sk.Desc = nil) -> sk.Desc {
		return sk.col(id = class, class = class, children = children)
	}
	return sk.col(id = "page", children = {
		box("a", {box("a-kid")}),
		sk.row(id = "b-row", class = "b-row", children = {box("b1", {sk.col(class = "b-fill")}), box("b2", {sk.col(class = "b-fill")})}),
		box("outer", {box("inner", {box("c-kid"), box("d-kid")})}),
		box("e", {box("e-kid"), box("e-kid2")}),
		box("g1", {box("g2", {box("leaf")})}),
		box("h1", {box("h2", {box("hkid"), box("hkid2")})}),
		sk.row(children = {box("v", {box("vkid"), box("vkid2")})}),
	})
}

@(test)
container_queries_lay_out_as_in_chromium :: proc(t: ^testing.T) {
	ui := new_ui(":root { display: flex } #page { flex: 1 }" + CQ_SHEET, {800, 600})
	defer sk.destroy(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	sk.mount(ui, cq_tree())
	sk.update(ui)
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
		got := sk.rect(ui, sk.find(ui, w.id))
		testing.expectf(t, got == sk.Rect{w.x, w.y, w.w, w.h}, "#%s: got %v, want %v %v %v %v (%s)", w.id, got, w.x, w.y, w.w, w.h, w.why)
	}
	// A vertical inline-size container measures its inline size along y; a
	// width query skips it (its width is not contained).
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "v")).h, 100)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "vkid")).w, 9)
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "vkid2")).width, sk.Length{0, .Auto})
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "c", class = "c", children = {sk.col(id = "k", class = "k")}))
	sk.update(ui)
	height :: proc(ui: ^sk.UI, id: string) -> f32 {
		return sk.rect(ui, sk.find(ui, id)).h
	}
	testing.expect_value(t, height(ui, "k"), 10) // 200px
	sk.set_window_size(ui, {700, 300})
	sk.update(ui)
	testing.expect_value(t, height(ui, "k"), 20) // 350px
	sk.set_class(ui, sk.find(ui, "c"), "wide", true)
	sk.update(ui)
	testing.expect_value(t, height(ui, "k"), 30) // 630px
	sk.add(ui, sk.find(ui, "c"), sk.col(id = "k2", class = "k"))
	sk.update(ui)
	testing.expect_value(t, height(ui, "k2"), 30)
	sk.set_window_size(ui, {400, 300})
	sk.update(ui)
	testing.expect_value(t, height(ui, "k"), 20) // 360px
	testing.expect_value(t, height(ui, "k2"), 20)
	// No longer a container: no query holds.
	sk.add_stylesheet(ui, "more.css", ".c { container-type: normal }")
	sk.update(ui)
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "w", children = {sk.col(id = "c", class = "c", children = {sk.col(id = "k", class = "k")}), sk.col(id = "s", class = "s")}))
	styled := ui.nodes_styled
	sk.update(ui)
	rounds := (ui.nodes_styled - styled - 5) / 2 // the whole tree once (root, w, c, k, s), then c and k each round
	testing.expectf(t, rounds == 8, "%d rounds", rounds)
	h := sk.rect(ui, sk.find(ui, "k")).h
	testing.expectf(t, h == 50 || h == 180, "k is %v tall", h)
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
	defer sk.destroy(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	sk.mount(ui, sk.col(id = "c", children = {sk.col(id = "k", class = "k"), sk.col(id = "k2", class = "k2")}))
	sk.update(ui)
	height :: proc(ui: ^sk.UI, id: string) -> f32 {
		return sk.rect(ui, sk.find(ui, id)).h
	}
	c := sk.find(ui, "c")
	testing.expect_value(t, height(ui, "k"), 1)
	sk.set_class(ui, c, "on", true)
	sk.update(ui)
	testing.expect_value(t, height(ui, "k"), 2)
	testing.expect_value(t, height(ui, "k2"), 1)
	sk.set_class(ui, c, "named", true)
	sk.update(ui)
	testing.expect_value(t, height(ui, "k2"), 3)
	sk.set_class(ui, c, "on", false)
	sk.update(ui)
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
	defer sk.destroy(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	sk.mount(ui, sk.col(children = {sk.col(id = "a"), sk.col(id = "b"), sk.col(id = "c"), sk.col(id = "d")}))
	sk.update(ui)
	style :: proc(ui: ^sk.UI, id: string) -> sk.Style {
		return sk.computed_style(ui, sk.find(ui, id))
	}
	testing.expect_value(t, style(ui, "a").container_type, sk.Container_Type.Size)
	testing.expect_value(t, style(ui, "b").container_type, sk.Container_Type.Normal) // the shorthand resets it
	testing.expect_value(t, style(ui, "c").container_type, sk.Container_Type.Inline_Size)
	testing.expect_value(t, style(ui, "d").container_type, sk.Container_Type.Inline_Size)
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
		errs := sk.style_errors(u)
		testing.expectf(t, len(errs) == 1, "%s: want one error, got %v", src, errs)
		sk.destroy(u)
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
		{"@container style(--x: 1) { .x { color: red } }", "'style()' container queries are not supported"},
		{"@container none (width > 1px) { .x { color: red } }", "'none' cannot be a container name"},
		{"@container card (width > 1px) and { .x { color: red } }", "condition ends with 'and'"},
	}
	for c in cases {
		ui := new_ui(c.src)
		errs := sk.style_errors(ui)
		msgs := make([dynamic]string, context.temp_allocator)
		for e in errs do append(&msgs, e.message)
		joined := strings.join(msgs[:], " | ", context.temp_allocator)
		testing.expectf(t, len(errs) == 1 && strings.contains(joined, c.want), "%s: got %s, want %q", c.src, joined, c.want)
		sk.destroy(ui)
	}
	// An unknown feature is neither true nor false: `or` still holds.
	ui := new_ui(`
.c { container-type: inline-size; width: 100px; }
.k { height: 1px; }
@container (colour) or (width = 100px) { .k { height: 2px; } }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(class = "c", children = {sk.col(id = "k", class = "k")}))
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "k")).h, 2)
}

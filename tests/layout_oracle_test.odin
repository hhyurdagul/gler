package gler_tests

import "core:math"
import "core:testing"
import "../gler"

// Layout checked against Chromium: each case's expected boxes are what
// headless Chromium lays out for the same tree and CSS, every element a
// border-box flex column (Gler's defaults), text in Inter 14px, the root
// 780 × 600 px.

@(private = "file")
Want :: struct {
	id: string,
	r:  [4]f32,
}

@(private = "file")
Oracle_Case :: struct {
	name, css, tree: string,
	want:            []Want,
}

// Mounts `tree` under the root: `id ["text"] [( children )]`, a text node
// when it has text, else a column.
@(private = "file")
mount_tree :: proc(ui: ^gler.UI, parent: gler.Node, src: string) {
	pos := 0
	skip :: proc(src: string, pos: ^int) {
		for pos^ < len(src) && (src[pos^] == ' ' || src[pos^] == '\n' || src[pos^] == '\t') do pos^ += 1
	}
	node :: proc(ui: ^gler.UI, parent: gler.Node, src: string, pos: ^int) {
		skip(src, pos)
		start := pos^
		for pos^ < len(src) && src[pos^] != ' ' && src[pos^] != '(' && src[pos^] != ')' && src[pos^] != '"' do pos^ += 1
		id := src[start:pos^]
		skip(src, pos)
		if pos^ < len(src) && src[pos^] == '"' {
			pos^ += 1
			t := pos^
			for src[pos^] != '"' do pos^ += 1
			gler.add(ui, parent, gler.text(src[t:pos^], id = id))
			pos^ += 1
			return
		}
		n := gler.add(ui, parent, gler.col(id = id))
		if pos^ < len(src) && src[pos^] == '(' {
			pos^ += 1
			for {
				skip(src, pos)
				if src[pos^] == ')' do break
				node(ui, n, src, pos)
			}
			pos^ += 1
		}
	}
	for {
		skip(src, &pos)
		if pos >= len(src) do break
		node(ui, parent, src, &pos)
	}
}

@(private = "file")
check_cases :: proc(t: ^testing.T, cases: []Oracle_Case) {
	for c in cases do check_case(t, c.name, c.css, c.tree, c.want)
}

// One case; `scroll` is node #s's scroll offset, set before the boxes are read.
@(private = "file")
check_case :: proc(t: ^testing.T, name, css, tree: string, want: []Want, scroll := [2]f32{}) {
	ui := new_ui(css, {780, 600})
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	mount_tree(ui, root, tree)
	gler.update(ui)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%s: %v", name, gler.style_errors(ui))
	if scroll != {} {
		gler.scroll_to(ui, gler.find(ui, "s"), scroll)
		gler.update(ui)
	}
	for w in want {
		r := gler.rect(ui, gler.find(ui, w.id))
		got := [4]f32{r.x, r.y, r.w, r.h}
		ok := true
		for k in 0 ..< 4 do if math.abs(got[k] - w.r[k]) > 0.6 do ok = false
		testing.expectf(t, ok, "%s %s: got %v, want %v", name, w.id, got, w.r)
	}
}

// Font-relative and viewport units in grid tracks (sizes, minmax() and
// fit-content() bounds, auto-fill repetitions, calc()): em of the grid
// container's font size, rem of the root's.
@(test)
grid_track_units_match_chromium :: proc(t: ^testing.T) {
	check_cases(t, {
		{"em_track", "#g{display:grid;font-size:20px;width:400px;grid-template-columns:10em 1fr;grid-auto-rows:10px}", "g(c1 c2)", {{"g", {0, 0, 400, 10}}, {"c1", {0, 0, 200, 10}}, {"c2", {200, 0, 200, 10}}}},
		{"calc_em_track", "#g{display:grid;font-size:20px;width:400px;grid-template-columns:calc(5em + 10px) 1fr calc(10% + 1em);grid-auto-rows:10px}", "g(c1 c2 c3)", {{"g", {0, 0, 400, 10}}, {"c1", {0, 0, 110, 10}}, {"c2", {110, 0, 230, 10}}, {"c3", {340, 0, 60, 10}}}},
		{"rem_track", "#g{display:grid;font-size:20px;width:400px;grid-template-columns:3rem 1fr;grid-auto-rows:2em}", "g(c1 c2 c3)", {{"g", {0, 0, 400, 80}}, {"c1", {0, 0, 42, 40}}, {"c2", {42, 0, 358, 40}}, {"c3", {0, 40, 42, 40}}}},
		{"minmax_em", "#g{display:grid;font-size:20px;width:400px;grid-template-columns:minmax(2em,3em) minmax(1em,1fr) 4em;grid-auto-rows:10px}", "g(c1 c2 c3)", {{"g", {0, 0, 400, 10}}, {"c1", {0, 0, 60, 10}}, {"c2", {60, 0, 260, 10}}, {"c3", {320, 0, 80, 10}}}},
		{"auto_fill_em", "#g{display:grid;font-size:20px;width:430px;grid-template-columns:repeat(auto-fill,5em);grid-auto-rows:10px;column-gap:1em}", "g(c1 c2 c3 c4 c5)", {{"g", {0, 0, 430, 20}}, {"c1", {0, 0, 100, 10}}, {"c2", {120, 0, 100, 10}}, {"c3", {240, 0, 100, 10}}, {"c4", {0, 10, 100, 10}}, {"c5", {120, 10, 100, 10}}}},
		{"gap_em_calc", "#g{display:grid;font-size:20px;width:400px;grid-template-columns:1fr 1fr;grid-auto-rows:10px;column-gap:calc(1em + 5%);row-gap:1em}", "g(c1 c2 c3)", {{"g", {0, 0, 400, 40}}, {"c1", {0, 0, 180, 10}}, {"c2", {220, 0, 180, 10}}, {"c3", {0, 30, 180, 10}}}},
		{"inherited_font", "#p{font-size:10px} #g{display:grid;width:400px;grid-template-columns:4em 1fr;grid-auto-rows:10px}", "p(g(c1 c2))", {{"p", {0, 0, 780, 10}}, {"g", {0, 0, 400, 10}}, {"c1", {0, 0, 40, 10}}, {"c2", {40, 0, 360, 10}}}},
		{"auto_rows_calc_em", "#g{display:grid;font-size:20px;width:400px;grid-template-columns:1fr;grid-auto-rows:calc(1em + 3px);grid-template-rows:2em}", "g(c1 c2)", {{"g", {0, 0, 400, 63}}, {"c1", {0, 0, 400, 40}}, {"c2", {0, 40, 400, 23}}}},
		{"fit_content_em", "#root{align-items:flex-start} #g{display:grid;font-size:10px;grid-template-columns:fit-content(5em) auto;grid-auto-rows:10px} #c1{flex-direction:row;flex-wrap:wrap} #k1,#k2{width:30px;height:5px} #c2{width:30px}", "g(c1(k1 k2) c2)", {{"g", {0, 0, 80, 10}}, {"c1", {0, 0, 50, 10}}, {"k1", {0, 0, 30, 5}}, {"k2", {0, 5, 30, 5}}, {"c2", {50, 0, 30, 10}}}},
	})
	// vw of the window (780px here), which Chromium's headless window is not.
	check_case(t, "vw_track", "#g{display:grid;width:400px;grid-template-columns:10vw calc(5vw + 1em) 1fr;grid-auto-rows:10px}", "g(c1 c2 c3)", {{"c1", {0, 0, 78, 10}}, {"c2", {78, 0, 53, 10}}, {"c3", {131, 0, 269, 10}}})
}

@(test)
flex_reverse_matches_chromium :: proc(t: ^testing.T) {
	check_cases(t, {
		{"row_reverse", "#b{flex-direction:row-reverse;width:300px;gap:10px} #b>*{width:50px;height:20px} #a2{margin-left:5px}", "b(a1 a2 a3)", {{"b", {0, 0, 300, 20}}, {"a1", {250, 0, 50, 20}}, {"a2", {190, 0, 50, 20}}, {"a3", {125, 0, 50, 20}}}},
		{"row_reverse_flex_end", "#b{flex-direction:row-reverse;width:300px;justify-content:flex-end} #b>*{width:50px;height:20px}", "b(a1 a2 a3)", {{"b", {0, 0, 300, 20}}, {"a1", {100, 0, 50, 20}}, {"a2", {50, 0, 50, 20}}, {"a3", {0, 0, 50, 20}}}},
		{"row_reverse_start", "#b{flex-direction:row-reverse;width:300px;justify-content:start} #b>*{width:50px;height:20px}", "b(a1 a2 a3)", {{"b", {0, 0, 300, 20}}, {"a1", {100, 0, 50, 20}}, {"a2", {50, 0, 50, 20}}, {"a3", {0, 0, 50, 20}}}},
		{"row_reverse_end", "#b{flex-direction:row-reverse;width:300px;justify-content:end} #b>*{width:50px;height:20px}", "b(a1 a2 a3)", {{"b", {0, 0, 300, 20}}, {"a1", {250, 0, 50, 20}}, {"a2", {200, 0, 50, 20}}, {"a3", {150, 0, 50, 20}}}},
		{"row_reverse_between", "#b{flex-direction:row-reverse;width:300px;justify-content:space-between} #b>*{width:50px;height:20px} #a1{margin-right:7px}", "b(a1 a2 a3)", {{"b", {0, 0, 300, 20}}, {"a1", {243, 0, 50, 20}}, {"a2", {121.5, 0, 50, 20}}, {"a3", {0, 0, 50, 20}}}},
		{"row_reverse_auto_margin", "#b{flex-direction:row-reverse;width:300px} #b>*{width:50px;height:20px} #a2{margin-right:auto}", "b(a1 a2 a3)", {{"b", {0, 0, 300, 20}}, {"a1", {250, 0, 50, 20}}, {"a2", {50, 0, 50, 20}}, {"a3", {0, 0, 50, 20}}}},
		{"row_reverse_rtl", "#b{flex-direction:row-reverse;width:300px;direction:rtl;gap:4px} #b>*{width:50px;height:20px} #a1{margin-left:3px}", "b(a1 a2 a3)", {{"b", {0, 0, 300, 20}}, {"a1", {3, 0, 50, 20}}, {"a2", {57, 0, 50, 20}}, {"a3", {111, 0, 50, 20}}}},
		{"row_reverse_grow", "#b{flex-direction:row-reverse;width:300px} #b>*{width:50px;height:20px} #a3{flex-grow:1}", "b(a1 a2 a3)", {{"b", {0, 0, 300, 20}}, {"a1", {250, 0, 50, 20}}, {"a2", {200, 0, 50, 20}}, {"a3", {0, 0, 200, 20}}}},
		{"column_reverse", "#b{flex-direction:column-reverse;height:200px;width:100px;gap:5px} #b>*{height:30px} #a1{margin-bottom:10px}", "b(a1 a2 a3)", {{"b", {0, 0, 100, 200}}, {"a1", {0, 160, 100, 30}}, {"a2", {0, 125, 100, 30}}, {"a3", {0, 90, 100, 30}}}},
		{"column_reverse_center", "#b{flex-direction:column-reverse;height:200px;justify-content:center;align-items:flex-end;width:100px} #b>*{height:30px;width:20px}", "b(a1 a2 a3)", {{"b", {0, 0, 100, 200}}, {"a1", {80, 115, 20, 30}}, {"a2", {80, 85, 20, 30}}, {"a3", {80, 55, 20, 30}}}},
		{"column_reverse_auto_height", "#root{align-items:flex-start} #b{flex-direction:column-reverse} #b>*{height:30px;width:20px}", "b(a1 a2 a3)", {{"b", {0, 0, 20, 90}}, {"a1", {0, 60, 20, 30}}, {"a2", {0, 30, 20, 30}}, {"a3", {0, 0, 20, 30}}}},
		{"row_reverse_wrap", "#b{flex-direction:row-reverse;flex-wrap:wrap;width:130px;gap:10px} #b>*{width:50px;height:20px}", "b(a1 a2 a3)", {{"b", {0, 0, 130, 50}}, {"a1", {80, 0, 50, 20}}, {"a2", {20, 0, 50, 20}}, {"a3", {80, 30, 50, 20}}}},
		{"row_reverse_wrap_reverse", "#b{flex-flow:row-reverse wrap-reverse;width:130px;gap:10px} #b>*{width:50px;height:20px}", "b(a1 a2 a3)", {{"b", {0, 0, 130, 50}}, {"a1", {80, 30, 50, 20}}, {"a2", {20, 30, 50, 20}}, {"a3", {80, 0, 50, 20}}}},
		{"column_reverse_order", "#b{flex-direction:column-reverse;height:100px} #b>*{height:20px} #a1{order:2}", "b(a1 a2 a3)", {{"b", {0, 0, 780, 100}}, {"a1", {0, 40, 780, 20}}, {"a2", {0, 80, 780, 20}}, {"a3", {0, 60, 780, 20}}}},
	})
}

// What an item's flex adds to the size of a container sized by its content: a
// row takes the item's own width, whatever it flexes from, unless that is
// more than its basis and it cannot grow, or less and it cannot shrink; a
// column its basis; never less than its automatic minimum.
@(test)
flex_items_in_content_sizes_match_chromium :: proc(t: ^testing.T) {
	check_cases(t, {
		{"grows", "#root{align-items:flex-start} #b{flex-direction:row} #a1,#a2{flex-direction:row;flex-wrap:wrap} #k1,#k2,#k3{width:30px;height:10px} #m1{width:20px;height:10px} #a1{flex:1}", "b(a1(k1 k2 k3) a2(m1))", {{"b", {0, 0, 110, 10}}, {"a1", {0, 0, 90, 10}}, {"a2", {90, 0, 20, 10}}}},
		{"grows_clipped", "#root{align-items:flex-start} #b{flex-direction:row} #a1,#a2{flex-direction:row;flex-wrap:wrap} #k1,#k2,#k3{width:30px;height:10px} #m1{width:20px;height:10px} #a1{flex:1;overflow:hidden}", "b(a1(k1 k2 k3) a2(m1))", {{"b", {0, 0, 110, 10}}, {"a1", {0, 0, 90, 10}}, {"a2", {90, 0, 20, 10}}}},
		{"grows_width", "#root{align-items:flex-start} #b{flex-direction:row} #a1,#a2{flex-direction:row;flex-wrap:wrap} #k1,#k2,#k3{width:30px;height:10px} #m1{width:20px;height:10px} #a1{flex:1;width:120px;height:60px}", "b(a1(k1 k2 k3) a2(m1))", {{"b", {0, 0, 140, 60}}, {"a1", {0, 0, 120, 60}}, {"a2", {120, 0, 20, 60}}}},
		{"grows_max", "#root{align-items:flex-start} #b{flex-direction:row} #a1,#a2{flex-direction:row;flex-wrap:wrap} #k1,#k2,#k3{width:30px;height:10px} #m1{width:20px;height:10px} #a1{flex:1;max-width:60px;max-height:25px}", "b(a1(k1 k2 k3) a2(m1))", {{"b", {0, 0, 80, 20}}, {"a1", {0, 0, 60, 20}}, {"a2", {60, 0, 20, 20}}}},
		{"grows_padding", "#root{align-items:flex-start} #b{flex-direction:row} #a1,#a2{flex-direction:row;flex-wrap:wrap} #k1,#k2,#k3{width:30px;height:10px} #m1{width:20px;height:10px} #a1{flex:1;padding:3px;margin:2px}", "b(a1(k1 k2 k3) a2(m1))", {{"b", {0, 0, 120, 20}}, {"a1", {2, 2, 96, 16}}, {"a2", {100, 0, 20, 20}}}},
		{"stays_below_basis", "#root{align-items:flex-start} #b{flex-direction:row} #a1,#a2{flex-direction:row;flex-wrap:wrap} #k1,#k2,#k3{width:30px;height:10px} #m1{width:20px;height:10px} #a1{flex:0 1 200px}", "b(a1(k1 k2 k3) a2(m1))", {{"b", {0, 0, 110, 10}}, {"a1", {0, 0, 90, 10}}, {"a2", {90, 0, 20, 10}}}},
		{"basis_caps", "#root{align-items:flex-start} #b{flex-direction:row} #a1,#a2{flex-direction:row;flex-wrap:wrap} #k1,#k2,#k3{width:30px;height:10px} #m1{width:20px;height:10px} #a1{flex:0 1 50px}", "b(a1(k1 k2 k3) a2(m1))", {{"b", {0, 0, 70, 30}}, {"a1", {0, 0, 50, 30}}, {"a2", {50, 0, 20, 30}}}},
		{"basis_caps_min_content", "#root{align-items:flex-start} #b{flex-direction:row} #a1,#a2{flex-direction:row;flex-wrap:wrap} #k1,#k2,#k3{width:30px;height:10px} #m1{width:20px;height:10px} #a1{flex:0 0 0px}", "b(a1(k1 k2 k3) a2(m1))", {{"b", {0, 0, 50, 30}}, {"a1", {0, 0, 30, 30}}, {"a2", {30, 0, 20, 30}}}},
		{"basis_caps_clipped", "#root{align-items:flex-start} #b{flex-direction:row} #a1,#a2{flex-direction:row;flex-wrap:wrap} #k1,#k2,#k3{width:30px;height:10px} #m1{width:20px;height:10px} #a1{flex:0 0 0px;overflow:hidden}", "b(a1(k1 k2 k3) a2(m1))", {{"b", {0, 0, 20, 30}}, {"a1", {0, 0, 0, 30}}, {"a2", {0, 0, 20, 30}}}},
		{"basis_holds", "#root{align-items:flex-start} #b{flex-direction:row} #a1,#a2{flex-direction:row;flex-wrap:wrap} #k1,#k2,#k3{width:30px;height:10px} #m1{width:20px;height:10px} #a1{flex:0 0 200px}", "b(a1(k1 k2 k3) a2(m1))", {{"b", {0, 0, 220, 10}}, {"a1", {0, 0, 200, 10}}, {"a2", {200, 0, 20, 10}}}},
		{"grows_from_a_floor", "#root{align-items:flex-start} #b{flex-direction:row} #a1,#a2{flex-direction:row;flex-wrap:wrap} #k1,#k2,#k3{width:30px;height:10px} #m1{width:20px;height:10px} #a1{flex:1 0 200px}", "b(a1(k1 k2 k3) a2(m1))", {{"b", {0, 0, 220, 10}}, {"a1", {0, 0, 200, 10}}, {"a2", {200, 0, 20, 10}}}},
		{"column_basis_floor", "#root{align-items:flex-start} #b{flex-direction:column} #a1,#a2{} #k1,#k2,#k3{width:30px;height:10px} #m1{width:20px;height:10px} #a1{flex:2 1 0px}", "b(a1(k1 k2 k3) a2(m1))", {{"b", {0, 0, 30, 40}}, {"a1", {0, 0, 30, 30}}, {"a2", {0, 30, 30, 10}}}},
		{"column_basis_clipped", "#root{align-items:flex-start} #b{flex-direction:column} #a1,#a2{} #k1,#k2,#k3{width:30px;height:10px} #m1{width:20px;height:10px} #a1{flex:2 1 0px;overflow:hidden}", "b(a1(k1 k2 k3) a2(m1))", {{"b", {0, 0, 30, 10}}, {"a1", {0, 0, 30, 0}}, {"a2", {0, 0, 30, 10}}}},
		{"column_basis", "#root{align-items:flex-start} #b{flex-direction:column} #a1,#a2{} #k1,#k2,#k3{width:30px;height:10px} #m1{width:20px;height:10px} #a1{flex:0 1 50px}", "b(a1(k1 k2 k3) a2(m1))", {{"b", {0, 0, 30, 60}}, {"a1", {0, 0, 30, 50}}, {"a2", {0, 50, 30, 10}}}},
		{"grid_max_content", "#g{display:grid;grid-template-columns:max-content 1fr;width:400px} #b{flex-direction:row} #a1,#a2{flex-direction:row;flex-wrap:wrap} #k1,#k2,#k3{width:30px;height:10px} #m1{width:20px;height:10px} #a1{flex:1}", "g(b(a1(k1 k2 k3) a2(m1)) z)", {{"b", {0, 0, 110, 10}}, {"a1", {0, 0, 90, 10}}, {"a2", {90, 0, 20, 10}}}},
		{"narrow", "#root{width:100px} #o{align-items:flex-start} #b{flex-direction:row} #a1,#a2{flex-direction:row;flex-wrap:wrap} #k1,#k2,#k3{width:30px;height:10px} #m1{width:20px;height:10px} #a1{flex:1}", "o(b(a1(k1 k2 k3) a2(m1)))", {{"b", {0, 0, 100, 20}}, {"a1", {0, 0, 80, 20}}, {"a2", {80, 0, 20, 20}}}},
		{"wrapping", "#root{align-items:flex-start} #b{flex-direction:row;flex-wrap:wrap} #a1,#a2{flex-direction:row;flex-wrap:wrap} #k1,#k2,#k3{width:30px;height:10px} #m1{width:20px;height:10px} #a1{flex:0 0 50px}", "b(a1(k1 k2 k3) a2(m1))", {{"b", {0, 0, 70, 30}}, {"a1", {0, 0, 50, 30}}, {"a2", {50, 0, 20, 30}}}},
	})
}

// Percentage gaps: of the content box as laid out, 0 in intrinsic sizes
// (so a fit-content box's items shrink to make room for them, as Chromium's).
@(test)
percent_gap_matches_chromium :: proc(t: ^testing.T) {
	check_cases(t, {
		{"row_column_gap", "#b{flex-direction:row;width:300px;column-gap:10%} #b>*{width:50px;height:20px}", "b(a1 a2 a3)", {{"b", {0, 0, 300, 20}}, {"a1", {0, 0, 50, 20}}, {"a2", {80, 0, 50, 20}}, {"a3", {160, 0, 50, 20}}}},
		{"column_row_gap_definite", "#b{height:200px;row-gap:10%} #b>*{height:20px}", "b(a1 a2 a3)", {{"b", {0, 0, 780, 200}}, {"a1", {0, 0, 780, 20}}, {"a2", {0, 40, 780, 20}}, {"a3", {0, 80, 780, 20}}}},
		{"column_row_gap_auto", "#root{align-items:flex-start} #b{row-gap:10%} #b>*{height:20px;width:30px}", "b(a1 a2 a3)", {{"b", {0, 0, 30, 60}}, {"a1", {0, 0, 30, 16}}, {"a2", {0, 22, 30, 16}}, {"a3", {0, 44, 30, 16}}}},
		{"row_fit_width", "#root{align-items:flex-start} #b{flex-direction:row;column-gap:10%} #b>*{width:50px;height:20px}", "b(a1 a2 a3)", {{"b", {0, 0, 150, 20}}, {"a1", {0, 0, 40, 20}}, {"a2", {55, 0, 40, 20}}, {"a3", {110, 0, 40, 20}}}},
		{"wrap_row_gap", "#b{flex-direction:row;flex-wrap:wrap;width:130px;gap:10% 10%} #b>*{width:50px;height:20px}", "b(a1 a2 a3)", {{"b", {0, 0, 130, 40}}, {"a1", {0, 0, 50, 20}}, {"a2", {63, 0, 50, 20}}, {"a3", {0, 24, 50, 20}}}},
		{"wrap_row_gap_definite", "#b{flex-direction:row;flex-wrap:wrap;width:130px;height:100px;align-content:flex-start;gap:10%} #b>*{width:50px;height:20px}", "b(a1 a2 a3)", {{"b", {0, 0, 130, 100}}, {"a1", {0, 0, 50, 20}}, {"a2", {63, 0, 50, 20}}, {"a3", {0, 30, 50, 20}}}},
		{"grid_gap", "#b{display:grid;width:400px;height:300px;grid-template-columns:1fr 1fr;grid-auto-rows:20px;gap:10% 5%}", "b(a1 a2 a3)", {{"b", {0, 0, 400, 300}}, {"a1", {0, 0, 190, 20}}, {"a2", {210, 0, 190, 20}}, {"a3", {0, 50, 190, 20}}}},
		{"grid_gap_auto_height", "#b{display:grid;width:400px;grid-template-columns:1fr 1fr;grid-auto-rows:20px;gap:10% 5%}", "b(a1 a2 a3)", {{"b", {0, 0, 400, 40}}, {"a1", {0, 0, 190, 20}}, {"a2", {210, 0, 190, 20}}, {"a3", {0, 24, 190, 20}}}},
		{"grid_auto_fill_gap", "#b{display:grid;width:400px;grid-template-columns:repeat(auto-fill,90px);grid-auto-rows:20px;column-gap:5%}", "b(a1 a2 a3 a4 a5)", {{"b", {0, 0, 400, 40}}, {"a1", {0, 0, 90, 20}}, {"a2", {110, 0, 90, 20}}, {"a3", {220, 0, 90, 20}}, {"a4", {0, 20, 90, 20}}, {"a5", {110, 20, 90, 20}}}},
	})
}

// min-content, max-content and fit-content for width, height and flex-basis.
@(test)
intrinsic_sizes_match_chromium :: proc(t: ^testing.T) {
	check_cases(t, {
		{"row_max_content_overflows", "#b{flex-direction:row;width:100px} #a1{width:max-content}", "b(a1(x\"Hello world again\"))", {{"b", {0, 0, 100, 34}}, {"a1", {0, 0, 100, 34}}, {"x", {0, 0, 100, 34}}}},
		{"row_max_content_text", "#b{flex-direction:row;width:100px} #a1{width:max-content}", "b(a1\"Hello world again\")", {{"b", {0, 0, 100, 34}}, {"a1", {0, 0, 100, 34}}}},
		{"col_max_content", "#b{width:300px} #a1{width:max-content}", "b(a1\"Hello world\" a2\"x\")", {{"b", {0, 0, 300, 34}}, {"a1", {0, 0, 74.734, 17}}, {"a2", {0, 17, 300, 17}}}},
		{"col_min_content", "#b{width:300px} #a1{width:min-content}", "b(a1\"Hello world\")", {{"b", {0, 0, 300, 34}}, {"a1", {0, 0, 37.047, 34}}}},
		{"col_fit_content", "#b{width:100px} #a1{width:fit-content} #a2{width:fit-content}", "b(a1\"Hello world again\" a2\"Hi\")", {{"b", {0, 0, 100, 51}}, {"a1", {0, 0, 100, 34}}, {"a2", {0, 34, 13.797, 17}}}},
		{"row_basis_min", "#b{flex-direction:row;width:300px} #a1{flex-basis:min-content}", "b(a1\"Hello world\" a2\"x\")", {{"b", {0, 0, 300, 34}}, {"a1", {0, 0, 37.047, 34}}, {"a2", {37.047, 0, 7.656, 34}}}},
		{"row_basis_max_width", "#b{flex-direction:row;width:300px} #a1{flex-basis:max-content;width:20px} #a2{flex-basis:min-content;width:200px}", "b(a1\"Hello world\" a2\"Hello world\")", {{"b", {0, 0, 300, 34}}, {"a1", {0, 0, 74.734, 34}}, {"a2", {74.734, 0, 37.047, 34}}}},
		{"row_fit_content", "#b{flex-direction:row;width:150px} #a1{width:fit-content;flex-shrink:0}", "b(a1\"Hello world again and again\")", {{"b", {0, 0, 150, 34}}, {"a1", {0, 0, 150, 34}}}},
		{"row_height_max", "#b{flex-direction:row;height:100px} #a1{height:max-content} #a2{height:fit-content} #a3{height:min-content}", "b(a1\"A\" a2\"B\" a3\"C\")", {{"b", {0, 0, 780, 100}}, {"a1", {0, 0, 9.672, 17}}, {"a2", {9.672, 0, 9.172, 17}}, {"a3", {18.844, 0, 10.234, 17}}}},
		{"abs_max_content", "#b{position:relative;width:300px;height:100px} #a1{position:absolute;inset:0;width:max-content;height:min-content}", "b(a1\"Hello\")", {{"b", {0, 0, 300, 100}}, {"a1", {0, 0, 33.75, 17}}}},
		{"grid_max_content", "#b{display:grid;width:300px;grid-template-columns:1fr 1fr} #a1{width:max-content} #a2{width:min-content}", "b(a1\"Hi there\" a2\"Hi there\")", {{"b", {0, 0, 300, 34}}, {"a1", {0, 0, 51.953, 34}}, {"a2", {150, 0, 34.219, 34}}}},
		{"min_width_auto_max", "#b{flex-direction:row;width:50px} #a1{width:min-content}", "b(a1\"Hello world\")", {{"b", {0, 0, 50, 34}}, {"a1", {0, 0, 37.047, 34}}}},
		{"flex_shorthand", "#b{flex-direction:row;width:300px} #a1{flex:0 0 max-content} #a2{flex:1}", "b(a1\"Hello world\" a2\"x\")", {{"b", {0, 0, 300, 17}}, {"a1", {0, 0, 74.734, 17}}, {"a2", {74.734, 0, 225.266, 17}}}},
		{"basis_content", "#b{flex-direction:row;width:300px} #a1{flex-basis:content;width:10px}", "b(a1\"Hello world\" a2\"x\")", {{"b", {0, 0, 300, 17}}, {"a1", {0, 0, 74.734, 17}}, {"a2", {74.734, 0, 7.656, 17}}}},
	})
}

// Auto margins of a box between both insets (CSS 2.1 10.3.7, 10.6.4).
@(test)
abspos_auto_margins_match_chromium :: proc(t: ^testing.T) {
	check_cases(t, {
		{"center", "#b{position:relative;width:300px;height:200px} #a1{position:absolute;inset:0;width:100px;height:50px;margin:auto}", "b(a1)", {{"b", {0, 0, 300, 200}}, {"a1", {100, 75, 100, 50}}}},
		{"one_auto", "#b{position:relative;width:300px;height:200px} #a1{position:absolute;left:0;right:0;top:0;bottom:0;width:100px;height:50px;margin-left:auto;margin-top:auto;margin-bottom:10px}", "b(a1)", {{"b", {0, 0, 300, 200}}, {"a1", {200, 140, 100, 50}}}},
		{"overflow", "#b{position:relative;width:300px;height:200px} #a1{position:absolute;inset:0;width:400px;height:300px;margin:auto}", "b(a1)", {{"b", {0, 0, 300, 200}}, {"a1", {0, -50, 400, 300}}}},
		{"overflow_rtl", "#b{position:relative;width:300px;height:200px;direction:rtl} #a1{position:absolute;inset:0;width:400px;height:50px;margin:auto}", "b(a1)", {{"b", {0, 0, 300, 200}}, {"a1", {-100, 75, 400, 50}}}},
		{"one_inset", "#b{position:relative;width:300px;height:200px} #a1{position:absolute;left:10px;top:5px;width:100px;height:50px;margin:auto}", "b(a1)", {{"b", {0, 0, 300, 200}}, {"a1", {10, 5, 100, 50}}}},
		{"auto_size_fills", "#b{position:relative;width:300px;height:200px} #a1{position:absolute;inset:10px;margin:auto}", "b(a1)", {{"b", {0, 0, 300, 200}}, {"a1", {10, 10, 280, 180}}}},
		{"max_width", "#b{position:relative;width:300px;height:200px} #a1{position:absolute;inset:0;max-width:100px;max-height:60px;margin:auto}", "b(a1)", {{"b", {0, 0, 300, 200}}, {"a1", {100, 70, 100, 60}}}},
		{"fit_content", "#b{position:relative;width:300px;height:200px} #a1{position:absolute;inset:10px 20px;width:fit-content;height:fit-content;margin:auto}", "b(a1\"Hello\")", {{"b", {0, 0, 300, 200}}, {"a1", {133.125, 91.5, 33.75, 17}}}},
		{"insets_margins", "#b{position:relative;width:300px;height:200px;border:5px solid;padding:7px} #a1{position:absolute;inset:10px 20px 30px 40px;width:100px;height:50px;margin:auto 3px auto auto}", "b(a1)", {{"b", {0, 0, 300, 200}}, {"a1", {172, 65, 100, 50}}}},
	})
	// A fixed box centers in the window.
	ui := new_ui("#a1 { position: fixed; inset: 0; width: 100px; height: 100px; margin: auto }", {780, 600})
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	mount_tree(ui, root, "b(a1)")
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "a1")), gler.Rect{340, 250, 100, 100})
}

// position: sticky, at a scroll offset of its scroll container #s.
@(test)
sticky_matches_chromium :: proc(t: ^testing.T) {
	check_case(t, "top_direct", "#s{scrollbar-width:none;height:200px;overflow:auto;padding:5px} #h{position:sticky;top:10px;height:30px;flex-shrink:0;margin-top:3px} #c{height:600px;flex-shrink:0}", "s(h c)", {{"s", {0, 0, 780, 200}}, {"h", {5, 15, 770, 30}}, {"c", {5, -62, 770, 600}}}, {0, 100})
	check_case(t, "top_unscrolled", "#s{scrollbar-width:none;height:200px;overflow:auto;padding:5px} #h{position:sticky;top:10px;height:30px;flex-shrink:0;margin-top:3px} #c{height:600px;flex-shrink:0}", "s(h c)", {{"s", {0, 0, 780, 200}}, {"h", {5, 15, 770, 30}}, {"c", {5, 38, 770, 600}}}, {0, 0})
	check_case(t, "section_push", "#s{scrollbar-width:none;height:200px;overflow:auto} #s>*{flex-shrink:0} #sec1{height:150px;padding-bottom:4px} #sec2{height:400px} #h1,#h2{position:sticky;top:0;height:30px;flex-shrink:0;margin-bottom:6px}", "s(sec1(h1) sec2(h2))", {{"s", {0, 0, 780, 200}}, {"sec1", {0, -130, 780, 150}}, {"h1", {0, -20, 780, 30}}, {"sec2", {0, 20, 780, 400}}, {"h2", {0, 20, 780, 30}}}, {0, 130})
	check_case(t, "section_stuck", "#s{scrollbar-width:none;height:200px;overflow:auto} #s>*{flex-shrink:0} #sec1{height:150px;padding-bottom:4px} #sec2{height:400px} #h1,#h2{position:sticky;top:0;height:30px;flex-shrink:0;margin-bottom:6px}", "s(sec1(h1) sec2(h2))", {{"s", {0, 0, 780, 200}}, {"sec1", {0, -60, 780, 150}}, {"h1", {0, 0, 780, 30}}, {"sec2", {0, 90, 780, 400}}, {"h2", {0, 90, 780, 30}}}, {0, 60})
	check_case(t, "bottom", "#s{scrollbar-width:none;height:200px;overflow:auto} #s>*{flex-shrink:0} #a{height:300px} #f{position:sticky;bottom:5px;height:20px} #b2{height:300px}", "s(a f b2)", {{"s", {0, 0, 780, 200}}, {"a", {0, -50, 780, 300}}, {"f", {0, 175, 780, 20}}, {"b2", {0, 270, 780, 300}}}, {0, 50})
	check_case(t, "left", "#s{scrollbar-width:none;width:200px;overflow:auto;flex-direction:row;height:50px} #s>*{flex-shrink:0} #l{position:sticky;left:0;width:40px} #w{width:600px}", "s(w1 l w)", {{"s", {0, 0, 200, 50}}, {"w1", {-100, 0, 0, 50}}, {"l", {0, 0, 40, 50}}, {"w", {-60, 0, 600, 50}}}, {100, 0})
	check_case(t, "percent", "#s{scrollbar-width:none;height:200px;overflow:auto} #s>*{flex-shrink:0} #h{position:sticky;top:10%;height:30px} #c{height:600px}", "s(c0 h c)", {{"s", {0, 0, 780, 200}}, {"c0", {0, -150, 780, 0}}, {"h", {0, 20, 780, 30}}, {"c", {0, -120, 780, 600}}}, {0, 150})
	check_case(t, "abs_child", "#s{scrollbar-width:none;height:200px;overflow:auto} #s>*{flex-shrink:0} #h{position:sticky;top:0;height:30px} #ab{position:absolute;top:5px;left:5px;width:10px;height:10px} #c{height:600px}", "s(c0 h(ab) c)", {{"s", {0, 0, 780, 200}}, {"c0", {0, -150, 780, 0}}, {"h", {0, 0, 780, 30}}, {"ab", {5, 5, 10, 10}}, {"c", {0, -120, 780, 600}}}, {0, 150})
	check_case(t, "top_and_bottom", "#s{scrollbar-width:none;height:200px;overflow:auto} #s>*{flex-shrink:0} #h{position:sticky;top:0;bottom:0;height:30px} #c{height:600px} #c0{height:400px}", "s(c0 h c)", {{"s", {0, 0, 780, 200}}, {"c0", {0, -100, 780, 400}}, {"h", {0, 170, 780, 30}}, {"c", {0, 330, 780, 600}}}, {0, 100})
}

// A sticky header stays under the pointer as the wheel scrolls its
// container (no layout: the scroll pass moves it), and what it holds is
// placed with it: a dropdown's popup opens under the dropdown where it sticks.
@(test)
sticky_follows_scrolling :: proc(t: ^testing.T) {
	ui := new_ui(`
#s { height: 200px; overflow: auto }
#s > * { flex-shrink: 0 }
#h { position: sticky; top: 0; height: 40px; background-color: #eeeeee }
#c { height: 600px }
`, {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.col(id = "s", children = {gler.col(id = "top", children = {gler.text("x")}), gler.col(id = "h", children = {gler.dropdown({"One", "Two"}, id = "d")}), gler.col(id = "c")})}))
	gler.update(ui)
	h := gler.find(ui, "h")
	y0 := gler.rect(ui, h).y
	testing.expect(t, gler.pointer_wheel(ui, {50, 100}, {0, 150}))
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, gler.find(ui, "s")), [2]f32{0, 150})
	testing.expect_value(t, gler.rect(ui, h).y, 0)
	testing.expect(t, y0 > 0)
	d := gler.find(ui, "d")
	at, ok := gler.node_at(ui, {300, 20})
	testing.expect(t, ok && at == d)

	gler.click(ui, d)
	gler.update(ui)
	found, err := gler.find_all(ui, "#d .options")
	testing.expect_value(t, err, "")
	testing.expect_value(t, len(found), 1)
	if len(found) != 1 do return
	popup := gler.rect(ui, found[0])
	dr := gler.rect(ui, d)
	testing.expectf(t, abs(popup.y - (dr.y + dr.h)) < 8, "popup at %v, dropdown at %v", popup, dr)
}

// Baseline alignment (first baseline) across flex rows and along grid rows.
// Texts have explicit line heights: Gler's normal line height is the
// font's unrounded one, Chromium's its rounded ascent plus descent.
@(test)
baseline_matches_chromium :: proc(t: ^testing.T) {
	check_cases(t, {
		{"two_sizes", "#b{flex-direction:row;align-items:baseline;line-height:20px} #t2{font-size:28px;line-height:40px}", "b(t1\"Small\" t2\"Big\")", {{"b", {0, 0, 780, 40}}, {"t1", {0, 15, 35.891, 20}}, {"t2", {35.891, 0, 42.281, 40}}}},
		{"padded_box", "#b{flex-direction:row;align-items:baseline;line-height:20px} #p{padding-top:13px;border-top:2px solid} #t2{font-size:28px;line-height:40px}", "b(t1\"Small\" p(t3\"Inner\" t4\"Second\") t2\"Big\")", {{"b", {0, 0, 780, 55}}, {"t1", {0, 15, 35.891, 20}}, {"p", {35.891, 0, 50.391, 55}}, {"t3", {35.891, 15, 50.391, 20}}, {"t4", {35.891, 35, 50.391, 20}}, {"t2", {86.281, 0, 42.281, 40}}}},
		{"no_baseline", "#b{flex-direction:row;align-items:baseline;line-height:20px} #e{height:30px;width:10px}", "b(t1\"Small\" e)", {{"b", {0, 0, 780, 35}}, {"t1", {0, 15, 35.891, 20}}, {"e", {35.891, 0, 10, 30}}}},
		{"self_baseline", "#b{flex-direction:row;height:100px;align-items:center;line-height:20px} #t1,#t2{align-self:baseline} #t2{font-size:28px;line-height:40px;margin-top:7px}", "b(t1\"Small\" t2\"Big\" t3\"Mid\")", {{"b", {0, 0, 780, 100}}, {"t1", {0, 22, 35.891, 20}}, {"t2", {35.891, 7, 42.281, 40}}, {"t3", {78.172, 40, 24.609, 20}}}},
		{"below_grows", "#b{flex-direction:row;align-items:baseline;line-height:20px} #t1{padding-bottom:30px} #t2{font-size:28px;line-height:40px}", "b(t1\"Small\" t2\"Big\")", {{"b", {0, 0, 780, 65}}, {"t1", {0, 15, 35.891, 50}}, {"t2", {35.891, 0, 42.281, 40}}}},
		{"wrapped", "#b{flex-direction:row;flex-wrap:wrap;width:120px;align-items:baseline;line-height:20px} #t2,#t3{font-size:28px;line-height:40px}", "b(t1\"Aa\" t2\"Bb\" t3\"Cc\" t4\"Dd\")", {{"b", {0, 0, 120, 40}}, {"t1", {0, 15, 17.531, 20}}, {"t2", {17.531, 0, 35.469, 40}}, {"t3", {53, 0, 36.453, 40}}, {"t4", {89.453, 15, 18.688, 20}}}},
		{"column_falls_back", "#b{align-items:baseline;line-height:20px} #t2{font-size:28px;line-height:40px}", "b(t1\"Small\" t2\"Big\")", {{"b", {0, 0, 780, 60}}, {"t1", {0, 0, 35.891, 20}}, {"t2", {0, 20, 42.281, 40}}}},
		{"nested_row", "#b{flex-direction:row;align-items:baseline;line-height:20px} #r{flex-direction:row;align-items:baseline;padding-top:5px} #t2,#t5{font-size:28px;line-height:40px}", "b(t1\"Aa\" r(t4\"Cc\" t5\"Dd\") t2\"Bb\")", {{"b", {0, 0, 780, 45}}, {"t1", {0, 20, 17.531, 20}}, {"r", {17.531, 0, 55.594, 45}}, {"t4", {17.531, 20, 18.234, 20}}, {"t5", {35.766, 5, 37.359, 40}}, {"t2", {73.125, 5, 35.469, 40}}}},
		{"row_first_item_centered", "#b{flex-direction:row;align-items:baseline;line-height:20px} #r{flex-direction:row;height:60px;align-items:center} #t2{font-size:28px;line-height:40px}", "b(t1\"Aa\" r(t4\"Cc\") t2\"Bb\")", {{"b", {0, 0, 780, 60}}, {"t1", {0, 20, 17.531, 20}}, {"r", {17.531, 0, 18.234, 60}}, {"t4", {17.531, 20, 18.234, 20}}, {"t2", {35.766, 5, 35.469, 40}}}},
		{"column_justify_end", "#b{flex-direction:row;align-items:baseline;line-height:20px} #c{height:70px;justify-content:flex-end} #t2{font-size:28px;line-height:40px}", "b(t1\"Aa\" c(t4\"Cc\" t6\"Ee\") t2\"Bb\")", {{"b", {0, 0, 780, 70}}, {"t1", {0, 30, 17.531, 20}}, {"c", {17.531, 0, 18.234, 70}}, {"t4", {17.531, 30, 18.234, 20}}, {"t6", {17.531, 50, 18.234, 20}}, {"t2", {35.766, 15, 35.469, 40}}}},
		{"grid", "#b{display:grid;grid-template-columns:100px 100px 100px;align-items:baseline;line-height:20px} #t2{font-size:28px;line-height:40px} #t3{margin-top:4px}", "b(t1\"Aa\" t2\"Bb\" t3\"Cc\" t4\"Dd\" t5\"Ee\")", {{"b", {0, 0, 780, 60}}, {"t1", {0, 15, 100, 20}}, {"t2", {100, 0, 100, 40}}, {"t3", {200, 15, 100, 20}}, {"t4", {0, 40, 100, 20}}, {"t5", {100, 40, 100, 20}}}},
		{"grid_self", "#b{display:grid;grid-template-columns:100px 100px;grid-template-rows:80px;line-height:20px} #t1,#t2{align-self:baseline} #t2{font-size:28px;line-height:40px;padding-bottom:15px}", "b(t1\"Aa\" t2\"Bb\")", {{"b", {0, 0, 780, 80}}, {"t1", {0, 15, 100, 20}}, {"t2", {100, 0, 100, 55}}}},
	})
}

// Controls align by their text: a label beside an input and a button (the
// UA sheet's 1px border and 6px padding above a line of the same font) sits
// 7px below their tops.
@(test)
baseline_aligns_controls_by_their_text :: proc(t: ^testing.T) {
	ui := new_ui("#r { flex-direction: row; align-items: baseline }", {600, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.row(id = "r", children = {gler.text("Name", id = "l"), gler.input(id = "f"), gler.button("Go", Msg.Inc, id = "b")})}))
	gler.update(ui)
	l, f, b := gler.rect(ui, gler.find(ui, "l")), gler.rect(ui, gler.find(ui, "f")), gler.rect(ui, gler.find(ui, "b"))
	testing.expect_value(t, f.y, 0)
	testing.expect_value(t, b.y, 0)
	testing.expect_value(t, l.y, 7)
}

// A change deep in a baseline-aligned item moves its siblings: the
// incremental layout (compared with a whole one in tests) re-places the row.
@(test)
baseline_follows_incremental_changes :: proc(t: ^testing.T) {
	ui := new_ui("#r { flex-direction: row; align-items: baseline; line-height: 20px } .big { font-size: 28px; line-height: 40px }", {600, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.row(id = "r", children = {gler.text("Aa", id = "a"), gler.col(id = "c", children = {gler.col(children = {gler.text("Bb", id = "b")})})})}))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "a")).y, 0)
	gler.set_classes(ui, gler.find(ui, "b"), "big")
	gler.update(ui)
	// The big line's baseline is 30px down (1.5px half-leading floored, 27px ascent).
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "a")).y, 15)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "r")).h, 40)
	gler.set_classes(ui, gler.find(ui, "b"), "")
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "a")).y, 0)
}

// Logical properties, mapped by each element's own writing mode and
// direction; a logical and a physical property share a value, the later
// declaration (or the more specific one) winning.
@(test)
logical_properties_match_chromium :: proc(t: ^testing.T) {
	check_cases(t, {
		{"ltr", "#b{width:400px;height:300px;align-items:flex-start} #a{inline-size:100px;block-size:50px;margin-inline-start:10px;margin-block-start:4px;padding-inline:5px 20px;border-inline-start:3px solid red;position:relative;inset-inline-start:7px;inset-block-start:2px} #k{flex-grow:1}", "b(a(k))", {{"b", {0, 0, 400, 300}}, {"a", {17, 6, 100, 50}}, {"k", {25, 6, 72, 50}}}},
		{"rtl", "#b{width:400px;height:300px;align-items:flex-start;direction:rtl} #a{inline-size:100px;block-size:50px;margin-inline-start:10px;margin-block-start:4px;padding-inline:5px 20px;border-inline-start:3px solid red;position:relative;inset-inline-start:7px;inset-block-start:2px} #k{flex-grow:1}", "b(a(k))", {{"b", {0, 0, 400, 300}}, {"a", {283, 6, 100, 50}}, {"k", {303, 6, 72, 50}}}},
		{"own_direction", "#b{width:400px;align-items:flex-start} #a{margin-inline-start:10px;direction:rtl;inline-size:50px;block-size:20px;padding-inline-start:6px} #k{flex-grow:1}", "b(a(k))", {{"b", {0, 0, 400, 20}}, {"a", {0, 0, 50, 20}}, {"k", {0, 0, 44, 20}}}},
		{"later_wins", "#b{width:400px;align-items:flex-start} #b>*{width:50px;height:10px} #a1{margin-left:5px;margin-inline-start:10px} #a2{margin-inline-start:10px;margin-left:5px} #a3{margin-inline-start:10px} .x{margin-left:30px}", "b(a1 a2 a3)", {{"b", {0, 0, 400, 30}}, {"a1", {10, 0, 50, 10}}, {"a2", {5, 10, 50, 10}}, {"a3", {10, 20, 50, 10}}}},
		{"shorthands", "#b{width:400px;height:300px;position:relative;align-items:flex-start} #a{margin-block:4px 8px;padding-block:3px;border-block:2px solid red;width:50px;height:20px} #c{position:absolute;inset-inline:10px auto;inset-block:5px 15px;inline-size:30px} #d{margin-inline:auto;width:40px;height:10px;border-inline-width:1px 4px;border-inline-style:solid}", "b(a c d)", {{"b", {0, 0, 400, 300}}, {"a", {0, 4, 50, 20}}, {"c", {10, 5, 30, 280}}, {"d", {180, 32, 40, 10}}}},
		{"min_max", "#b{width:400px;align-items:flex-start} #a{min-inline-size:120px;max-block-size:15px;block-size:40px} #c{max-inline-size:60px;min-block-size:25px}", "b(a c\"Hello world again\")", {{"b", {0, 0, 400, 66}}, {"a", {0, 0, 120, 15}}, {"c", {0, 15, 60, 51}}}},
		{"vertical_rl", "#b{width:300px;height:200px;writing-mode:vertical-rl} #a{inline-size:50px;block-size:30px;margin-block-start:10px;margin-inline-start:5px;padding-block-end:4px;border-inline-end:2px solid} #c{inline-size:20px;block-size:20px}", "b(a c)", {{"b", {0, 0, 300, 200}}, {"a", {260, 5, 30, 50}}, {"c", {240, 0, 20, 20}}}},
		{"vertical_lr", "#b{width:300px;height:200px;writing-mode:vertical-lr} #a{inline-size:50px;block-size:30px;margin-block-start:10px;margin-inline-start:5px} #c{inline-size:20px;block-size:20px;margin-block-end:3px}", "b(a c)", {{"b", {0, 0, 300, 200}}, {"a", {10, 5, 30, 50}}, {"c", {40, 0, 20, 20}}}},
		{"specificity", "#b{width:400px;align-items:flex-start} #b>*{width:50px;height:10px} #b>#a1{margin-left:30px} #a1{margin-inline-start:10px} #a2{margin-inline-end:10px;margin-inline-start:auto}", "b(a1 a2)", {{"b", {0, 0, 400, 20}}, {"a1", {30, 0, 50, 10}}, {"a2", {340, 10, 50, 10}}}},
	})
}

// A reversed container's content starts at its main end: a scroll offset
// counts from there, and the overflow lies before its start.
@(test)
flex_reverse_scrolls_from_main_end :: proc(t: ^testing.T) {
	ui := new_ui("#b { flex-direction: column-reverse; height: 100px; overflow: auto } #b > * { height: 40px; flex-shrink: 0 }")
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	mount_tree(ui, root, "b(a1 a2 a3)")
	gler.update(ui)
	b := gler.find(ui, "b")
	// Unscrolled, the first item sits at the bottom and the third pokes out above.
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "a1")).y, 60)
	testing.expect(t, gler.scroll_to(ui, b, {0, 20}))
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, b), [2]f32{0, 20})
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "a3")).y, 0)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "a1")).y, 80)
}

@(private = "file")
LONG_TEXT :: "Lorem ipsum dolor sit amet consectetur adipiscing elit sed do eiusmod tempor incididunt ut labore et dolore magna aliqua Ut enim ad minim veniam quis nostrud exercitation ullamco laboris nisi ut aliquip ex ea commodo consequat Duis aute irure dolor in reprehenderit in voluptate velit esse cillum dolore"

// Orthogonal flows (CSS Writing Modes 4 §7): a horizontal-tb box inside a
// vertical one and a vertical box inside a horizontal one size in their
// own writing mode, at an inline size of the containing block's block
// size, a flex column item's max-content size, or the window's (the
// fallback); nested two and three levels deep; percentages of the
// containing block's physical sizes (paddings of its inline size).
@(test)
orthogonal_flows_match_chromium :: proc(t: ^testing.T) {
	SOME :: "Some words that wrap into a few lines when the box is narrow enough here and there"
	check_cases(t, {
		{"h_in_vrl_auto", "#v{writing-mode:vertical-rl} #h{writing-mode:horizontal-tb}", "v(h(t\"" + SOME + "\") s\"Next\")", {{"v", {0, 0, 780, 30.906}}, {"h", {215.969, 0, 564.031, 30.906}}, {"t", {215.969, 0, 564.031, 17}}, {"s", {198.969, 0, 17, 30.906}}}},
		{"h_in_vrl_width", "#v{writing-mode:vertical-rl;width:300px} #h{writing-mode:horizontal-tb}", "v(h(t\"" + SOME + "\") s\"Next\")", {{"v", {0, 0, 300, 34}}, {"h", {17, 0, 283, 34}}, {"t", {17, 0, 283, 51}}, {"s", {0, 0, 17, 34}}}},
		{"h_in_vrl_pct", "#v{writing-mode:vertical-rl;width:50%} #h{writing-mode:horizontal-tb;width:50%}", "v(h(t\"" + SOME + "\") s\"Next\")", {{"v", {0, 0, 390, 68}}, {"h", {195, 0, 195, 68}}, {"t", {195, 0, 195, 68}}, {"s", {178, 0, 17, 68}}}},
		{"h_in_vrl_row", "#r{flex-direction:row;align-items:flex-start} #v{writing-mode:vertical-rl} #h{writing-mode:horizontal-tb}", "r(v(h(t\"" + SOME + "\") s\"Next\"))", {{"r", {0, 0, 780, 30.906}}, {"v", {0, 0, 581.031, 30.906}}, {"h", {17, 0, 564.031, 30.906}}, {"t", {17, 0, 564.031, 17}}, {"s", {0, 0, 17, 30.906}}}},
		{"h_in_vrl_start", "#root{align-items:flex-start} #v{writing-mode:vertical-rl} #h{writing-mode:horizontal-tb}", "v(h(t\"" + SOME + "\") s\"Next\")", {{"v", {0, 0, 581.031, 30.906}}, {"h", {17, 0, 564.031, 30.906}}, {"t", {17, 0, 564.031, 17}}, {"s", {0, 0, 17, 30.906}}}},
		{"h_in_vrl_row_long", "#r{flex-direction:row;align-items:flex-start} #v{writing-mode:vertical-rl} #h{writing-mode:horizontal-tb}", "r(v(h(t\"" + LONG_TEXT + "\") s\"Next\"))", {{"r", {0, 0, 780, 30.906}}, {"v", {0, 0, 2017.97, 30.906}}, {"h", {17, 0, 2000.97, 30.906}}, {"t", {17, 0, 2000.97, 17}}, {"s", {0, 0, 17, 30.906}}}},
		{"h_in_vrl_edges", "#v{writing-mode:vertical-rl;height:300px;padding:5px} #h{writing-mode:horizontal-tb;width:200px;margin:3px 7px}", "v(h(t\"Some words that wrap\") s\"Next\")", {{"v", {0, 0, 780, 300}}, {"h", {568, 8, 200, 284}}, {"t", {568, 8, 200, 17}}, {"s", {544, 5, 17, 290}}}},
		{"h_in_vrl_percent", "#v{writing-mode:vertical-rl;height:300px;width:500px} #h{writing-mode:horizontal-tb;height:50%;width:40%;padding:10%}", "v(h(t\"Words\") s\"Next\")", {{"v", {0, 0, 500, 300}}, {"h", {300, 0, 200, 150}}, {"t", {330, 30, 140, 17}}, {"s", {283, 0, 17, 300}}}},
		{"h_in_vrl_cross", "#v{writing-mode:vertical-rl;flex-direction:row;width:400px} #h{writing-mode:horizontal-tb}", "v(h(t\"" + LONG_TEXT + "\") s\"Next\")", {{"v", {0, 0, 400, 132.906}}, {"h", {0, 0, 400, 102}}, {"t", {0, 0, 400, 102}}, {"s", {0, 102, 400, 30.906}}}},
		{"h_in_vrl_fallback", "#root{align-items:flex-start} #v{writing-mode:vertical-rl;flex-direction:row} #h{writing-mode:horizontal-tb}", "v(h(t\"" + LONG_TEXT + "\") s\"Next\")", {{"v", {0, 0, 780, 81.906}}, {"h", {0, 0, 780, 51}}, {"t", {0, 0, 780, 51}}, {"s", {0, 51, 780, 30.906}}}},
		{"h_in_vlr", "#v{writing-mode:vertical-lr;width:400px} #h{writing-mode:horizontal-tb;margin-left:6px;padding:4px 9px}", "v(s\"Next\" h(t\"Some words that wrap into a few lines here\") s2\"After\")", {{"v", {0, 0, 400, 32.25}}, {"s", {0, 0, 17, 32.25}}, {"h", {23, 0, 303.109, 32.25}}, {"t", {32, 4, 285.109, 17}}, {"s2", {326.109, 0, 17, 32.25}}}},
		{"h_in_slr", "#v{writing-mode:sideways-lr;width:400px;height:200px} #h{writing-mode:horizontal-tb;width:100px;margin-top:10px}", "v(s\"Next\" h(t\"Some words that wrap\") s2\"After\")", {{"v", {0, 0, 400, 200}}, {"s", {0, 0, 17, 200}}, {"h", {17, 10, 100, 190}}, {"t", {17, 10, 100, 34}}, {"s2", {117, 0, 17, 200}}}},
		{"h_leaf_pct_margin", "#v{writing-mode:vertical-rl;width:300px;height:200px} #t{writing-mode:horizontal-tb;margin:5%}", "v(t\"Some words that wrap into lines here\" s\"Next\")", {{"v", {0, 0, 300, 200}}, {"t", {44.766, 10, 245.234, 180}}, {"s", {17.766, 0, 17, 200}}}},
		{"vlr_percent", "#b{width:600px;height:400px} #v{writing-mode:vertical-lr;width:25%;height:50%;padding:5%}", "b(v(t\"Some words that wrap into lines\"))", {{"b", {0, 0, 600, 400}}, {"v", {0, 0, 150, 200}}, {"t", {30, 30, 34, 140}}}},
		{"h_absolute", "#v{writing-mode:vertical-rl;width:400px;height:200px;position:relative} #h{writing-mode:horizontal-tb;position:absolute;top:10px;left:20px;width:120px}", "v(s\"Next\" h(t\"Some words that wrap\"))", {{"v", {0, 0, 400, 200}}, {"s", {383, 0, 17, 200}}, {"h", {20, 10, 120, 34}}, {"t", {20, 10, 120, 34}}}},
		{"vlr_in_row", "#r{flex-direction:row;align-items:flex-start;height:200px} #v{writing-mode:vertical-lr}", "r(v(t\"Some words that wrap into a few vertical lines here\") s\"Next\")", {{"r", {0, 0, 780, 200}}, {"v", {0, 0, 34, 200}}, {"t", {0, 0, 34, 200}}, {"s", {34, 0, 30.906, 17}}}},
		{"root_vrl", "#root{writing-mode:vertical-rl;height:600px} #h{writing-mode:horizontal-tb}", "h(t\"" + SOME + "\") s\"Next\"", {{"h", {215.969, 0, 564.031, 600}}, {"t", {215.969, 0, 564.031, 17}}, {"s", {198.969, 0, 17, 600}}}},
		{"nest2", "#v{writing-mode:vertical-rl;width:500px} #h{writing-mode:horizontal-tb;width:300px} #w{writing-mode:vertical-lr;height:100px}", "v(h(w(t\"Some words that wrap into lines\") u\"Under\") s\"Next\")", {{"v", {0, 0, 500, 117}}, {"h", {200, 0, 300, 117}}, {"w", {200, 0, 300, 100}}, {"t", {200, 0, 51, 100}}, {"u", {200, 100, 300, 17}}, {"s", {183, 0, 17, 117}}}},
		{"nest2_auto", "#v{writing-mode:vertical-rl} #h{writing-mode:horizontal-tb} #w{writing-mode:vertical-lr}", "v(h(w(t\"Some words that wrap into lines\") u\"Under\") s\"Next\")", {{"v", {0, 0, 780, 228.656}}, {"h", {739.297, 0, 40.703, 228.656}}, {"w", {739.297, 0, 40.703, 211.656}}, {"t", {739.297, 0, 17, 211.656}}, {"u", {739.297, 211.656, 40.703, 17}}, {"s", {722.297, 0, 17, 228.656}}}},
		{"nest2_long", "#v{writing-mode:vertical-rl} #h{writing-mode:horizontal-tb} #w{writing-mode:vertical-lr}", "v(h(w(t\"" + LONG_TEXT + "\") u\"Under\") s\"Next\")", {{"v", {0, 0, 780, 2017.97}}, {"h", {739.297, 0, 40.703, 2017.97}}, {"w", {739.297, 0, 40.703, 2000.97}}, {"t", {739.297, 0, 17, 2000.97}}, {"u", {739.297, 2000.97, 40.703, 17}}, {"s", {722.297, 0, 17, 2017.97}}}},
		{"nest3", "#v{writing-mode:vertical-rl;width:500px;height:300px} #h{writing-mode:horizontal-tb;padding:5px} #w{writing-mode:vertical-lr;width:120px} #x{writing-mode:horizontal-tb;width:70px}", "v(h(a\"Top\" w(b\"Left\" x(t\"Deep words wrap\") c\"Right\")) s\"Next\")", {{"v", {0, 0, 500, 300}}, {"h", {370, 0, 130, 300}}, {"a", {375, 5, 120, 17}}, {"w", {375, 22, 120, 51}}, {"b", {375, 22, 17, 51}}, {"x", {392, 22, 70, 51}}, {"t", {392, 22, 70, 51}}, {"c", {462, 22, 17, 51}}, {"s", {353, 0, 17, 300}}}},
		// A flex container resizes an orthogonal box after its block size was
		// measured: it is laid out again at its final size, its lines wrap
		// within its width.
		{"shrunk", "#c{height:250px;align-items:flex-start} #v{writing-mode:vertical-rl;line-height:17px}", "c(v(t\"" + LONG_TEXT + "\") x\"x\")", {{"c", {0, 0, 780, 250}}, {"v", {0, 0, 170, 233}}, {"t", {0, 0, 170, 233}}, {"x", {0, 233, 7.656, 17}}}},
		{"shrunk_stretched", "#c{height:250px} #v{writing-mode:vertical-rl;line-height:17px}", "c(v(t\"" + LONG_TEXT + "\") x\"x\")", {{"c", {0, 0, 780, 250}}, {"v", {0, 0, 780, 233}}, {"t", {610, 0, 170, 233}}, {"x", {0, 233, 780, 17}}}},
		{"grown", "#c{height:400px;align-items:flex-start} #v{writing-mode:vertical-rl;flex-grow:1;line-height:17px}", "c(v(t\"" + LONG_TEXT + "\") x\"x\")", {{"c", {0, 0, 780, 400}}, {"v", {0, 0, 102, 383}}, {"t", {0, 0, 102, 383}}, {"x", {0, 383, 7.656, 17}}}},
		// An auto-height column in a row: the column's width is the
		// orthogonal box's block size laid out in the available space (the
		// window's height: an intrinsic contribution), the box itself takes
		// its max-content height and is laid out at it.
		{"column_in_row", "#r{flex-direction:row;align-items:flex-start} #c{align-items:flex-start} #v{writing-mode:vertical-rl}", "r(c(v(t\"" + LONG_TEXT + "\")))", {{"r", {0, 0, 780, 2000.97}}, {"c", {0, 0, 68, 2000.97}}, {"v", {0, 0, 17, 2000.97}}, {"t", {0, 0, 17, 2000.97}}}},
		{"column_in_row_stretched", "#r{flex-direction:row;align-items:flex-start} #v{writing-mode:vertical-rl}", "r(c(v(t\"" + LONG_TEXT + "\") x\"x\"))", {{"r", {0, 0, 780, 2017.97}}, {"c", {0, 0, 68, 2017.97}}, {"v", {0, 0, 68, 2000.97}}, {"t", {51, 0, 17, 2000.97}}, {"x", {0, 2000.97, 68, 17}}}},
		// The same inside a vertical box: its height sized from the
		// horizontal box's block size in the fallback (the window's width),
		// that box laid out at its max-content width; in a row, laid out
		// again at its flexed width, the box's height follows.
		{"h_contribution", "#root{align-items:flex-start} #v{writing-mode:vertical-rl} #h{writing-mode:horizontal-tb}", "v(h(t\"" + LONG_TEXT + "\"))", {{"v", {0, 0, 2000.97, 51}}, {"h", {0, 0, 2000.97, 51}}, {"t", {0, 0, 2000.97, 17}}}},
		{"h_contribution_row", "#r{flex-direction:row;align-items:flex-start} #v{writing-mode:vertical-rl} #h{writing-mode:horizontal-tb}", "r(v(h(t\"" + LONG_TEXT + "\")))", {{"r", {0, 0, 780, 17}}, {"v", {0, 0, 2000.97, 17}}, {"h", {0, 0, 2000.97, 17}}, {"t", {0, 0, 2000.97, 17}}}},
	})
}

// Flows of another direction inside a vertical box (vertical-lr or
// sideways-lr in vertical-rl, vertical-rl in vertical-lr) lay out their
// subtrees in their own direction; sideways-rl in vertical-rl lays out as
// vertical-rl.
@(test)
parallel_flows_match_chromium :: proc(t: ^testing.T) {
	check_cases(t, {
		{"vlr_in_vrl", "#v{writing-mode:vertical-rl;width:400px;height:200px} #p{writing-mode:vertical-lr;padding:3px 5px 7px 9px;margin-right:4px}", "v(a\"First\" p(b\"One\" c\"Two words here wrap\") d\"Last\")", {{"v", {0, 0, 400, 200}}, {"a", {383, 0, 17, 200}}, {"p", {331, 0, 48, 200}}, {"b", {340, 3, 17, 190}}, {"c", {357, 3, 17, 190}}, {"d", {314, 0, 17, 200}}}},
		{"slr_in_vrl", "#v{writing-mode:vertical-rl;width:400px;height:200px} #p{writing-mode:sideways-lr;padding:3px 5px 7px 9px}", "v(a\"First\" p(b\"One\" c\"Two words here wrap\") d\"Last\")", {{"v", {0, 0, 400, 200}}, {"a", {383, 0, 17, 200}}, {"p", {335, 0, 48, 200}}, {"b", {344, 3, 17, 190}}, {"c", {361, 3, 17, 190}}, {"d", {318, 0, 17, 200}}}},
		{"vrl_in_vlr", "#v{writing-mode:vertical-lr;width:400px;height:200px} #p{writing-mode:vertical-rl;margin-left:6px}", "v(a\"First\" p(b\"One\" c\"Two\") d\"Last\")", {{"v", {0, 0, 400, 200}}, {"a", {0, 0, 17, 200}}, {"p", {23, 0, 34, 200}}, {"b", {40, 0, 17, 200}}, {"c", {23, 0, 17, 200}}, {"d", {57, 0, 17, 200}}}},
		{"srl_in_vrl", "#v{writing-mode:vertical-rl;width:400px;height:200px} #p{writing-mode:sideways-rl}", "v(a\"First\" p(b\"One\" c\"Two\") d\"Last\")", {{"v", {0, 0, 400, 200}}, {"a", {383, 0, 17, 200}}, {"p", {349, 0, 34, 200}}, {"b", {366, 0, 17, 200}}, {"c", {349, 0, 17, 200}}, {"d", {332, 0, 17, 200}}}},
		{"vlr_auto", "#root{align-items:flex-start} #v{writing-mode:vertical-rl} #p{writing-mode:vertical-lr}", "v(a\"First\" p(b\"One\" c\"Two words\") d\"Last\")", {{"v", {0, 0, 68, 72.297}}, {"a", {51, 0, 17, 72.297}}, {"p", {17, 0, 34, 72.297}}, {"b", {17, 0, 17, 72.297}}, {"c", {34, 0, 17, 72.297}}, {"d", {0, 0, 17, 72.297}}}},
		{"parallel_nest", "#v{writing-mode:vertical-rl;width:400px;height:300px} #p{writing-mode:vertical-lr} #h{writing-mode:horizontal-tb;width:120px}", "v(a\"First\" p(b\"One\" h(t\"Some words that wrap here\") c\"Two\") d\"Last\")", {{"v", {0, 0, 400, 300}}, {"a", {383, 0, 17, 300}}, {"p", {229, 0, 154, 300}}, {"b", {229, 0, 17, 300}}, {"h", {246, 0, 120, 300}}, {"t", {246, 0, 120, 34}}, {"c", {366, 0, 17, 300}}, {"d", {212, 0, 17, 300}}}},
		{"parallel_row", "#v{writing-mode:vertical-rl;width:400px;height:200px} #p{writing-mode:vertical-lr;flex-direction:row;justify-content:flex-end}", "v(a\"First\" p(b\"One\" c\"Two\") d\"Last\")", {{"v", {0, 0, 400, 200}}, {"a", {383, 0, 17, 200}}, {"p", {366, 0, 17, 200}}, {"b", {366, 145.094, 17, 27.141}}, {"c", {366, 172.234, 17, 27.766}}, {"d", {349, 0, 17, 200}}}},
	})
}

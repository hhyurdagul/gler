package skald_tests

import "core:math"
import "core:testing"
import sk "../skald"

// Layout checked against Chromium: each case's expected boxes are what
// headless Chromium lays out for the same tree and CSS, every element a
// border-box flex column (Skald's defaults), text in Inter 14px, the root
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
mount_tree :: proc(ui: ^sk.UI, parent: sk.Node, src: string) {
	pos := 0
	skip :: proc(src: string, pos: ^int) {
		for pos^ < len(src) && (src[pos^] == ' ' || src[pos^] == '\n' || src[pos^] == '\t') do pos^ += 1
	}
	node :: proc(ui: ^sk.UI, parent: sk.Node, src: string, pos: ^int) {
		skip(src, pos)
		start := pos^
		for pos^ < len(src) && src[pos^] != ' ' && src[pos^] != '(' && src[pos^] != ')' && src[pos^] != '"' do pos^ += 1
		id := src[start:pos^]
		skip(src, pos)
		if pos^ < len(src) && src[pos^] == '"' {
			pos^ += 1
			t := pos^
			for src[pos^] != '"' do pos^ += 1
			sk.add(ui, parent, sk.text(src[t:pos^], id = id))
			pos^ += 1
			return
		}
		n := sk.add(ui, parent, sk.col(id = id))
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
	defer sk.destroy(ui)
	root := sk.mount(ui, sk.col(id = "root"))
	mount_tree(ui, root, tree)
	sk.update(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%s: %v", name, sk.style_errors(ui))
	if scroll != {} {
		sk.scroll_to(ui, sk.find(ui, "s"), scroll)
		sk.update(ui)
	}
	for w in want {
		r := sk.rect(ui, sk.find(ui, w.id))
		got := [4]f32{r.x, r.y, r.w, r.h}
		ok := true
		for k in 0 ..< 4 do if math.abs(got[k] - w.r[k]) > 0.6 do ok = false
		testing.expectf(t, ok, "%s %s: got %v, want %v", name, w.id, got, w.r)
	}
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
	defer sk.destroy(ui)
	root := sk.mount(ui, sk.col(id = "root"))
	mount_tree(ui, root, "b(a1)")
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "a1")), sk.Rect{340, 250, 100, 100})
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "s", children = {sk.col(id = "top", children = {sk.text("x")}), sk.col(id = "h", children = {sk.dropdown({"One", "Two"}, id = "d")}), sk.col(id = "c")})}))
	sk.update(ui)
	h := sk.find(ui, "h")
	y0 := sk.rect(ui, h).y
	testing.expect(t, sk.pointer_wheel(ui, {50, 100}, {0, 150}))
	sk.update(ui)
	testing.expect_value(t, sk.scroll_offset(ui, sk.find(ui, "s")), [2]f32{0, 150})
	testing.expect_value(t, sk.rect(ui, h).y, 0)
	testing.expect(t, y0 > 0)
	d := sk.find(ui, "d")
	at, ok := sk.node_at(ui, {300, 20})
	testing.expect(t, ok && at == d)

	sk.click(ui, d)
	sk.update(ui)
	found, err := sk.select(ui, "#d .options")
	testing.expect_value(t, err, "")
	testing.expect_value(t, len(found), 1)
	if len(found) != 1 do return
	popup := sk.rect(ui, found[0])
	dr := sk.rect(ui, d)
	testing.expectf(t, abs(popup.y - (dr.y + dr.h)) < 8, "popup at %v, dropdown at %v", popup, dr)
}

// A reversed container's content starts at its main end: a scroll offset
// counts from there, and the overflow lies before its start.
@(test)
flex_reverse_scrolls_from_main_end :: proc(t: ^testing.T) {
	ui := new_ui("#b { flex-direction: column-reverse; height: 100px; overflow: auto } #b > * { height: 40px; flex-shrink: 0 }")
	defer sk.destroy(ui)
	root := sk.mount(ui, sk.col(id = "root"))
	mount_tree(ui, root, "b(a1 a2 a3)")
	sk.update(ui)
	b := sk.find(ui, "b")
	// Unscrolled, the first item sits at the bottom and the third pokes out above.
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "a1")).y, 60)
	testing.expect(t, sk.scroll_to(ui, b, {0, 20}))
	sk.update(ui)
	testing.expect_value(t, sk.scroll_offset(ui, b), [2]f32{0, 20})
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "a3")).y, 0)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "a1")).y, 80)
}

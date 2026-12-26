package gler_tests

import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"
import "core:time"
import "../gler"

// The layout part of the review before v1: each test failed before the fix
// it came with. The boxes checked against Chromium are laid out as in
// layout_oracle_test.odin, text 14px on lines of 20px.

@(private = "file")
Box :: struct {
	id: string,
	r:  [4]f32,
}

@(private = "file")
Case :: struct {
	name, css, tree: string,
	want:            []Box,
}

// Mounts `src` in `parent`: `id ["text"] [( children )]`, a text node when it
// has text, else a column.
@(private = "file")
mount_nodes :: proc(ui: ^gler.UI, parent: gler.Node, src: string, pos: ^int) {
	for pos^ < len(src) {
		if src[pos^] == ' ' {
			pos^ += 1
			continue
		}
		if src[pos^] == ')' do return
		start := pos^
		for pos^ < len(src) {
			c := src[pos^]
			if c == ' ' || c == '(' || c == ')' || c == '"' do break
			pos^ += 1
		}
		id := src[start:pos^]
		if pos^ < len(src) && src[pos^] == '"' {
			text := pos^ + 1
			for pos^ += 1; src[pos^] != '"'; pos^ += 1 {}
			gler.add(ui, parent, gler.text(src[text:pos^], id = id))
			pos^ += 1
			continue
		}
		n := gler.add(ui, parent, gler.col(id = id))
		if pos^ < len(src) && src[pos^] == '(' {
			pos^ += 1
			mount_nodes(ui, n, src, pos)
			pos^ += 1
		}
	}
}

@(private = "file")
check_boxes :: proc(t: ^testing.T, cases: []Case, loc := #caller_location) {
	for c in cases {
		ui := new_ui(fmt.tprintf(":root {{ line-height: 20px }} %s", c.css), {780, 600})
		defer gler.destroy(ui)
		pos := 0
		mount_nodes(ui, gler.mount(ui, gler.col(id = "root")), c.tree, &pos)
		gler.update(ui)
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%s: %v", c.name, gler.style_errors(ui), loc = loc)
		for w in c.want {
			r := gler.rect(ui, gler.find(ui, w.id))
			got := [4]f32{r.x, r.y, r.w, r.h}
			ok := true
			for k in 0 ..< 4 do ok &&= math.abs(got[k] - w.r[k]) <= 0.6
			testing.expectf(t, ok, "%s #%s: got %v, want %v", c.name, w.id, got, w.r, loc = loc)
		}
	}
}

// `flex: 1` flexes from 0%, which in a column of auto height is the item's
// content (whatever its own height), as every percentage basis there.
@(test)
flex_one_matches_chromium :: proc(t: ^testing.T) {
	check_boxes(t, {
		{"auto_column", "#c{width:200px} #a{flex:1} #b{height:30px}", "c(a\"One\" b)", {{"c", {0, 0, 200, 50}}, {"a", {0, 0, 200, 20}}, {"b", {0, 20, 200, 30}}}},
		{"two", "#r{flex-direction:row;align-items:flex-start} #a{flex:1} #b{flex:1} #h{height:60px}", "r(c(a(h) b\"to\"))", {{"r", {0, 0, 780, 80}}, {"c", {0, 0, 12.844, 80}}, {"a", {0, 0, 12.844, 60}}, {"h", {0, 0, 12.844, 60}}, {"b", {0, 60, 12.844, 20}}}},
		{"own_height", "#n{flex:1;height:119px} #k{height:130px}", "n(k)", {{"n", {0, 0, 780, 130}}, {"k", {0, 0, 780, 130}}}},
		{"min_height", "#n{flex:1;min-height:80px} #m{flex:1}", "n m\"box\"", {{"n", {0, 0, 780, 80}}, {"m", {0, 80, 780, 20}}}},
		{"zero_min", "#n{flex:1;min-height:0} #k{height:40px}", "n(k)", {{"n", {0, 0, 780, 40}}, {"k", {0, 0, 780, 40}}}},
		{"clipped", "#r{flex-direction:row;align-items:flex-start} #n{flex:1;overflow:hidden} #k{height:40px} #b{height:10px}", "r(c(n(k) b))", {{"r", {0, 0, 780, 50}}, {"c", {0, 0, 0, 50}}, {"n", {0, 0, 0, 40}}, {"k", {0, 0, 0, 40}}, {"b", {0, 40, 0, 10}}}},
		{"calc_basis", "#r{flex-direction:row;align-items:flex-start} #n{flex:1 1 calc(10% + 5px)} #k{height:40px} #m{flex:1 1 50%}", "r(c(n(k) m\"box\"))", {{"r", {0, 0, 780, 60}}, {"c", {0, 0, 24.297, 60}}, {"n", {0, 0, 24.297, 40}}, {"k", {0, 0, 24.297, 40}}, {"m", {0, 40, 24.297, 20}}}},
		{"definite", "#c{height:200px} #a{flex:1} #b{flex:3}", "c(a\"One\" b\"Two\")", {{"c", {0, 0, 780, 200}}, {"a", {0, 0, 780, 50}}, {"b", {0, 50, 780, 150}}}},
		{"row", "#c{flex-direction:row;width:300px} #a{flex:1} #b{flex:2}", "c(a\"One\" b\"Two\")", {{"c", {0, 0, 300, 20}}, {"a", {0, 0, 100, 20}}, {"b", {100, 0, 200, 20}}}},
		{"fit_row", "#o{align-items:flex-start} #c{flex-direction:row} #a{flex:1} #b{flex:2}", "o(c(a\"One\" b\"Two and more\"))", {{"o", {0, 0, 780, 40}}, {"c", {0, 0, 121.344, 40}}, {"a", {0, 0, 40.453, 40}}, {"b", {40.453, 0, 80.891, 40}}}},
		{"nested_definite", "#c{height:200px} #a{flex:1} #x{flex:1} #y{height:30px}", "c(a(x y))", {{"c", {0, 0, 780, 200}}, {"a", {0, 0, 780, 200}}, {"x", {0, 0, 780, 170}}, {"y", {0, 170, 780, 30}}}},
		{"ratio", "#c{width:100px} #a{flex:1;aspect-ratio:2}", "c(a)", {{"c", {0, 0, 100, 50}}, {"a", {0, 0, 100, 50}}}},
		{"px_zero", "#r{flex-direction:row;align-items:flex-start} #n{flex:1 1 0px;overflow:hidden} #k{height:40px} #b{height:10px}", "r(c(n(k) b))", {{"r", {0, 0, 780, 10}}, {"c", {0, 0, 0, 10}}, {"n", {0, 0, 0, 0}}, {"k", {0, 0, 0, 0}}, {"b", {0, 0, 0, 10}}}},
		{"wrapping", "#r{flex-direction:row;align-items:flex-start} #c{flex-wrap:wrap} #a{flex:1} #b{height:30px}", "r(c(a\"One\" b))", {{"r", {0, 0, 780, 50}}, {"c", {0, 0, 27.141, 50}}, {"a", {0, 0, 27.141, 20}}, {"b", {0, 20, 27.141, 30}}}},
	})
}

// Percentages of a height that is not definite count as auto (gaps as 0), and
// such a height does not stretch; one of a definite height resolves.
@(test)
percent_heights_of_an_auto_height_match_chromium :: proc(t: ^testing.T) {
	check_boxes(t, {
		{"pct_height_auto_column", "#r{flex-direction:row;align-items:flex-start} #a{height:50%} #b{height:30px}", "r(w(a\"One\" b))", {{"r", {0, 0, 780, 50}}, {"w", {0, 0, 27.141, 50}}, {"a", {0, 0, 27.141, 20}}, {"b", {0, 20, 27.141, 30}}}},
		{"pct_height_auto_row", "#o{flex-direction:row;align-items:flex-start} #a{height:50%} #b{height:60px}", "o(w(r(a\"One\" b)))", {{"o", {0, 0, 780, 80}}, {"w", {0, 0, 27.141, 80}}, {"r", {0, 0, 27.141, 80}}, {"a", {0, 0, 27.141, 20}}, {"b", {0, 20, 27.141, 60}}}},
		{"pct_height_not_stretched", "#o{flex-direction:row;align-items:flex-start} #r{flex-direction:row} #a{height:50%} #b{height:60px}", "o(r(a\"One\" b))", {{"o", {0, 0, 780, 60}}, {"r", {0, 0, 27.141, 60}}, {"a", {0, 0, 27.141, 20}}, {"b", {27.141, 0, 0, 60}}}},
		{"pct_max_height", "#r{flex-direction:row;align-items:flex-start} #a{height:57px;max-height:40%}", "r(w(a))", {{"r", {0, 0, 780, 57}}, {"w", {0, 0, 0, 57}}, {"a", {0, 0, 0, 57}}}},
		{"pct_min_height", "#r{flex-direction:row;align-items:flex-start} #a{min-height:80%} #b{height:50px}", "r(w(a\"One\" b))", {{"r", {0, 0, 780, 70}}, {"w", {0, 0, 27.141, 70}}, {"a", {0, 0, 27.141, 20}}, {"b", {0, 20, 27.141, 50}}}},
		{"pct_gap", "#r{flex-direction:row;align-items:flex-start} #w{gap:10%}", "r(w(a\"One\" b\"Two\"))", {{"r", {0, 0, 780, 40}}, {"w", {0, 0, 27.766, 40}}, {"a", {0, 0, 27.766, 20}}, {"b", {0, 20, 27.766, 20}}}},
		{"pct_height_definite", "#w{height:200px} #a{height:50%} #b{max-height:10%;height:90px}", "w(a\"One\" b)", {{"w", {0, 0, 780, 200}}, {"a", {0, 0, 780, 100}}, {"b", {0, 100, 780, 20}}}},
		{"pct_of_px_basis", "#r{flex-direction:row;align-items:flex-start} #n{flex:0 0 100px} #k{height:30%}", "r(w(n(k)))", {{"r", {0, 0, 780, 100}}, {"w", {0, 0, 0, 100}}, {"n", {0, 0, 0, 100}}, {"k", {0, 0, 0, 30}}}},
	})
}

// Items flex from their size before min- and max-, and shrink by their content
// box.
@(test)
flex_base_sizes_match_chromium :: proc(t: ^testing.T) {
	check_boxes(t, {
		{"shrink_by_content_box", "#r{flex-direction:row;width:100px} #a{width:100px;padding:0 40px} #b{width:100px}", "r(a b)", {{"r", {0, 0, 100, 0}}, {"a", {0, 0, 83.328, 0}}, {"b", {83.328, 0, 16.672, 0}}}},
		{"base_before_min", "#c{height:209px} #a{flex:1 1 auto;min-height:50px} #b{flex:1 1 100px}", "c(a b)", {{"c", {0, 0, 780, 209}}, {"a", {0, 0, 780, 54.5}}, {"b", {0, 54.5, 780, 154.5}}}},
		{"base_before_max", "#r{flex-direction:row;width:60px} #a{max-width:50px} #b{width:40px} #k{width:200px;flex-shrink:0}", "r(a(k) b)", {{"r", {0, 0, 60, 0}}, {"a", {0, 0, 50, 0}}, {"k", {0, 0, 200, 0}}, {"b", {50, 0, 10, 0}}}},
	})
}

// What an item adds to its container's minimum: the size it flexes from down a
// column, its height whatever its min-height, its content however small its
// min-width.
@(test)
minimum_contributions_match_chromium :: proc(t: ^testing.T) {
	check_boxes(t, {
		{"column_basis_holds_ancestors", "#n{flex:0 0 30px} #k{flex:0 1 50px}", "n(k\"box\")", {{"n", {0, 0, 780, 50}}, {"k", {0, 0, 780, 50}}}},
		{"height_over_min_height", "#n{flex:1 1 0px} #k{height:249px;min-height:64px}", "n(k)", {{"n", {0, 0, 780, 249}}, {"k", {0, 0, 780, 249}}}},
		{"min_height_keeps_content", "#n{flex:0 0 30px} #a{min-height:9px}", "n(a\"One\" b\"Two\")", {{"n", {0, 0, 780, 40}}, {"a", {0, 0, 780, 20}}, {"b", {0, 20, 780, 20}}}},
		{"min_width_keeps_content", "#r{flex-direction:row;width:98px} #a{min-width:10px}", "r(n(a\"a to incremental\") b\"wraps\")", {{"r", {0, 0, 98, 40}}, {"n", {0, 0, 77.469, 40}}, {"a", {0, 0, 77.469, 40}}, {"b", {77.469, 0, 40.562, 40}}}},
		{"min_content_of_min_width", "#n{width:min-content} #a{min-width:41px} #b{min-width:196px}", "n(a(b\"a\"))", {{"n", {0, 0, 196, 20}}, {"a", {0, 0, 196, 20}}, {"b", {0, 0, 196, 20}}}},
		{"no_shrink_basis", "#n{width:min-content} #r{flex-direction:row-reverse} #a{flex:0 0 30px}", "n(r(a))", {{"n", {0, 0, 30, 0}}, {"r", {0, 0, 30, 0}}, {"a", {0, 0, 30, 0}}}},
		{"max_under_padding", "#o{align-items:flex-end} #a{max-width:11px;padding:3px 9px}", "o(w(a))", {{"o", {0, 0, 780, 6}}, {"w", {762, 0, 18, 6}}, {"a", {762, 0, 18, 6}}}},
		{"negative_margins_and_gap", "#n{gap:5px} #b{margin:-6px}", "n(a b) z\"z\"", {{"n", {0, 0, 780, 0}}, {"a", {0, 0, 780, 0}}, {"b", {-6, -1, 792, 0}}, {"z", {0, 0, 780, 20}}}},
	})
}

// In wrap-reverse the cross start is the end; space-around and -evenly that do
// not fit fall back to the writing mode's start.
@(test)
reversed_lines_match_chromium :: proc(t: ^testing.T) {
	check_boxes(t, {
		{"around_overflow", "#r{flex-direction:row-reverse;width:50px;justify-content:space-around;height:10px} #a{width:40px;flex-shrink:0} #b{width:40px;flex-shrink:0}", "r(a b)", {{"r", {0, 0, 50, 10}}, {"a", {40, 0, 40, 10}}, {"b", {0, 0, 40, 10}}}},
		{"evenly_overflow", "#r{flex-direction:column-reverse;height:50px;justify-content:space-evenly} #a{height:40px;flex-shrink:0} #b{height:40px;flex-shrink:0}", "r(a b)", {{"r", {0, 0, 780, 50}}, {"a", {0, 40, 780, 40}}, {"b", {0, 0, 780, 40}}}},
		{"wrap_reverse_items", "#r{flex-direction:row;flex-wrap:wrap-reverse;width:100px;height:100px;align-items:flex-start} #a{width:30px;height:20px} #b{width:30px;height:50px} #c{width:30px;height:10px;align-self:start}", "r(a b c)", {{"r", {0, 0, 100, 100}}, {"a", {0, 80, 30, 20}}, {"b", {30, 50, 30, 50}}, {"c", {60, 0, 30, 10}}}},
		{"wrap_reverse_end", "#r{flex-direction:row;flex-wrap:wrap-reverse;width:100px;height:100px;align-items:flex-end} #a{width:30px;height:20px} #b{width:30px;height:50px}", "r(a b)", {{"r", {0, 0, 100, 100}}, {"a", {0, 0, 30, 20}}, {"b", {30, 0, 30, 50}}}},
		{"wrap_reverse_stretch", "#r{flex-direction:row;flex-wrap:wrap-reverse;width:100px;height:100px} #a{width:30px;height:20px} #b{width:30px}", "r(a b)", {{"r", {0, 0, 100, 100}}, {"a", {0, 80, 30, 20}}, {"b", {30, 0, 30, 100}}}},
		{"wrap_reverse_lines_start", "#r{flex-direction:row;flex-wrap:wrap-reverse;width:50px;height:100px;align-content:start} #a{width:40px;height:20px} #b{width:40px;height:30px}", "r(a b)", {{"r", {0, 0, 50, 100}}, {"a", {0, 30, 40, 20}}, {"b", {0, 0, 40, 30}}}},
		{"wrap_reverse_lines_around", "#r{flex-direction:row;flex-wrap:wrap-reverse;width:50px;height:30px;align-content:space-around} #a{width:40px;height:25px} #b{width:40px;height:25px}", "r(a b)", {{"r", {0, 0, 50, 30}}, {"a", {0, 25, 40, 25}}, {"b", {0, 0, 40, 25}}}},
	})
}

// A wrapping column fits its items to its width, is as tall as its lines at
// least, and breaks them against its height within max-height, no item shorter
// than its content.
@(test)
wrapping_columns_match_chromium :: proc(t: ^testing.T) {
	check_boxes(t, {
		{"wrap_column_text", "#c{flex-wrap:wrap;width:109px}", "c(a\"incremental wraps wraps to box\")", {{"c", {0, 0, 109, 60}}, {"a", {0, 0, 109, 60}}}},
		{"wrap_column_minimum", "#n{flex:0 0 30px} #c{flex-wrap:wrap}", "n(c(a\"One\" b\"Two\"))", {{"n", {0, 0, 780, 40}}, {"c", {0, 0, 780, 40}}, {"a", {0, 0, 780, 20}}, {"b", {0, 20, 780, 20}}}},
		{"wrap_column_max_height", "#c{flex-wrap:wrap;height:194px;max-height:23px;width:200px}", "c(a\"One\" b\"Two\")", {{"c", {0, 0, 200, 23}}, {"a", {0, 0, 99.688, 20}}, {"b", {99.688, 0, 100.312, 20}}}},
		{"wrap_column_automatic_minimum", "#c{flex-wrap:wrap;height:29px;width:200px} #a{height:13px} #b{flex:2}", "c(a b\"Two\")", {{"c", {0, 0, 200, 29}}, {"a", {0, 0, 86.125, 13}}, {"b", {86.125, 0, 113.875, 29}}}},
		{"wrap_column_in_its_width", "#c{flex-wrap:wrap;height:70px;width:80px}", "c(a\"wraps to box to box\" b\"One\")", {{"c", {0, 0, 80, 70}}, {"a", {0, 0, 80, 40}}, {"b", {0, 40, 80, 20}}}},
	})
}

// Percentage paddings add to a box sized by its content instead of taking the
// content's room.
@(test)
percent_paddings_widen_fit_content_boxes :: proc(t: ^testing.T) {
	check_boxes(t, {
		{"pct_padding_text", "#o{align-items:flex-start;width:400px} #a{padding:5%}", "o(a\"wraps\")", {{"o", {0, 0, 400, 60}}, {"a", {0, 0, 80.562, 60}}}},
		{"pct_padding_row", "#r{flex-direction:row;width:400px} #a{padding:5%} #m{width:fit-content;padding:0 calc(5% - 3px)}", "r(a(b\"box\") m\"to\")", {{"r", {0, 0, 400, 60}}, {"a", {0, 0, 64.297, 60}}, {"b", {20, 20, 24.297, 20}}, {"m", {64.297, 0, 46.844, 60}}}},
		{"pct_padding_max_content", "#o{width:400px} #a{padding:5%;width:max-content}", "o(a\"wraps\")", {{"o", {0, 0, 400, 60}}, {"a", {0, 0, 80.562, 60}}}},
		{"pct_padding_absolute", "#o{position:relative;width:400px;height:90px} #a{padding:5%;position:absolute;left:9px;top:3px}", "o(a\"wraps\")", {{"o", {0, 0, 400, 90}}, {"a", {9, 3, 80.562, 60}}}},
	})
}

// In right-to-left containers auto margins stay on their physical sides, and
// between both insets the right one holds.
@(test)
rtl_margins_and_insets_match_chromium :: proc(t: ^testing.T) {
	check_boxes(t, {
		{"rtl_auto_left", "#o{direction:rtl;width:300px} #a{margin-left:auto} #b{margin-right:auto} #c{width:50px;margin:0 5px 0 auto}", "o(a\"One\" b\"Two\" c)", {{"o", {0, 0, 300, 40}}, {"a", {272.859, 0, 27.141, 20}}, {"b", {0, 20, 27.766, 20}}, {"c", {245, 40, 50, 0}}}},
		{"rtl_row_auto", "#o{direction:rtl;width:300px;flex-direction:row} #a{margin-right:auto} #b{margin-left:7px}", "o(a\"One\" b\"Two\" c\"Three\")", {{"o", {0, 0, 300, 20}}, {"a", {73.453, 0, 27.141, 20}}, {"b", {45.688, 0, 27.766, 20}}, {"c", {0, 0, 38.688, 20}}}},
		{"rtl_both_insets", "#o{direction:rtl;width:300px;height:50px;position:relative} #a{position:absolute;left:10px;right:20px;width:100px;top:0}", "o(a\"One\")", {{"o", {0, 0, 300, 50}}, {"a", {180, 0, 100, 20}}}},
	})
}

// A grid's own minimums: whole tracks along its height, no fr share in its
// min-content width, nothing for an item that clips; percentage paddings and
// margins of its items are of their areas.
@(test)
grid_minimums_match_chromium :: proc(t: ^testing.T) {
	check_boxes(t, {
		{"grid_minimum_height", "#n{height:26px} #g{display:grid;grid-template-rows:50px minmax(min-content,90px)}", "n(g)", {{"n", {0, 0, 780, 26}}, {"g", {0, 0, 780, 140}}}},
		{"grid_min_content_fr", "#g{display:grid;width:min-content;grid-template-columns:minmax(20px,1fr) 50px}", "g(a\"incremental\")", {{"g", {0, 0, 70, 20}}, {"a", {0, 0, 20, 20}}}},
		{"grid_auto_fit_shrinks", "#n{align-items:flex-end;width:20px} #g{display:grid;grid-template-columns:repeat(auto-fit,minmax(60px,1fr))}", "n(g(a\"incremental\"))", {{"n", {0, 0, 20, 20}}, {"g", {-40, 0, 60, 20}}, {"a", {-40, 0, 60, 20}}}},
		{"grid_clipped_minimum", "#g{display:grid;width:50px} #a{overflow:hidden}", "g(a\"incremental\")", {{"g", {0, 0, 50, 20}}, {"a", {0, 0, 50, 20}}}},
		{"grid_auto_fill_shrinks", "#r{flex-direction:row;width:123px} #g{display:grid;grid-template-columns:repeat(auto-fill,40px);width:209px}", "r(g(a b c d))", {{"r", {0, 0, 123, 0}}, {"g", {0, 0, 123, 0}}, {"a", {0, 0, 40, 0}}, {"b", {40, 0, 40, 0}}, {"c", {80, 0, 40, 0}}, {"d", {0, 0, 40, 0}}}},
		{"grid_area_padding", "#g{display:grid;width:400px;grid-template-columns:100px 1fr} #a{padding:10%} #b{margin:10%}", "g(a b\"One\")", {{"g", {0, 0, 400, 80}}, {"a", {0, 0, 100, 80}}, {"b", {130, 30, 240, 20}}}},
		{"grid_pct_min_width", "#g{display:grid;grid-template-columns:fit-content(60px)} #a{min-width:40%}", "g(a\"incremental\")", {{"g", {0, 0, 780, 20}}, {"a", {0, 0, 60, 20}}}},
		{"grid_rows_past_max_height", "#o{display:grid;align-items:center} #g{display:grid;grid-auto-rows:minmax(30px,max-content);max-height:72px} #a{height:120px}", "o(g(a b))", {{"o", {0, 0, 780, 72}}, {"g", {0, 0, 780, 72}}, {"a", {0, 0, 780, 120}}, {"b", {0, 120, 780, 30}}}},
		{"grid_fr_rows_in_max_height", "#o{display:grid;align-items:center} #g{display:grid;grid-template-rows:2fr 2fr;max-height:114px} #a{height:155px}", "o(g(a b))", {{"o", {0, 0, 780, 114}}, {"g", {0, 0, 780, 114}}, {"a", {0, 0, 780, 155}}, {"b", {0, 155, 780, 0}}}},
		{"grid_pct_rows_in_max_height", "#o{display:grid} #g{display:grid;grid-template-rows:20% auto;max-height:50px}", "o(g(a\"box\"))", {{"o", {0, 0, 780, 20}}, {"g", {0, 0, 780, 20}}, {"a", {0, 0, 780, 4}}}},
		{"grid_pct_of_area", "#r{flex-direction:row;align-items:flex-start} #g{display:grid;grid-auto-rows:50px} #a{height:50%} #b{height:30%}", "r(g(a(b)))", {{"r", {0, 0, 780, 50}}, {"g", {0, 0, 0, 50}}, {"a", {0, 0, 0, 25}}, {"b", {0, 0, 0, 7.5}}}},
	})
}

// A reversed container's baseline is its item nearest the start's; auto margins
// leave the baseline group; text may overflow below; wrap-reverse groups keep
// to the line's end.
@(test)
baselines_match_chromium :: proc(t: ^testing.T) {
	check_boxes(t, {
		{"baseline_row_reverse", "#g{flex-direction:row;align-items:baseline} #n{flex-direction:row-reverse;align-items:flex-start} #a{padding:9px} #b{padding:2px} #z{padding:30px}", "g(n(a\"box\" b\"to\") z\"z\")", {{"g", {0, 0, 780, 80}}, {"n", {0, 28, 59.141, 38}}, {"a", {16.844, 28, 42.297, 38}}, {"b", {0, 28, 16.844, 24}}, {"z", {59.141, 0, 67.734, 80}}}},
		{"baseline_column_reverse", "#g{flex-direction:row;align-items:baseline} #n{flex-direction:column-reverse;align-items:flex-start} #a{padding:9px} #b{padding:2px} #z{padding:30px}", "g(n(a\"box\" b\"to\") z\"z\")", {{"g", {0, 0, 780, 90}}, {"n", {0, 28, 42.297, 62}}, {"a", {0, 52, 42.297, 38}}, {"b", {0, 28, 16.844, 24}}, {"z", {42.297, 0, 67.734, 80}}}},
		{"baseline_auto_margin", "#g{flex-direction:row;align-items:baseline;height:60px} #a{margin:auto 0}", "g(a\"One\" b)", {{"g", {0, 0, 780, 60}}, {"a", {0, 20, 27.141, 20}}, {"b", {27.141, 0, 0, 0}}}},
		{"baseline_overflowing", "#g{flex-direction:row;align-items:baseline} #a{height:0}", "g(a\"One\") z\"z\"", {{"g", {0, 0, 780, 0}}, {"a", {0, 0, 27.141, 0}}, {"z", {0, 0, 780, 20}}}},
		{"baseline_wrap_reverse", "#g{flex-direction:row;flex-wrap:wrap-reverse;align-items:baseline;height:100px;width:200px} #a{padding:9px} #b{padding:2px}", "g(a\"box\" b\"to\")", {{"g", {0, 0, 200, 100}}, {"a", {0, 62, 42.297, 38}}, {"b", {42.297, 69, 16.844, 24}}}},
	})
}

// Fills the rows lists ask for with an input each (#inK), until none asks;
// returns the filled indices in order.
@(private = "file")
fill_inputs :: proc(ui: ^gler.UI) -> []int {
	filled := make([dynamic]int, context.temp_allocator)
	for _ in 0 ..< 10 {
		gler.update(ui)
		n := len(filled)
		for ev in gler.poll(ui) do if ev.kind == .Fill {
			append(&filled, ev.index)
			if gler.child_count(ui, ev.node) == 0 do gler.add(ui, ev.node, gler.input(id = fmt.tprintf("in%d", ev.index)))
		}
		clear(&ui.events)
		if len(filled) == n do break
	}
	return filled[:]
}

// The indices of list `n`'s rows, walking them both ways.
@(private = "file")
row_indices :: proc(t: ^testing.T, ui: ^gler.UI, n: gler.Node, loc := #caller_location) -> []int {
	out := make([dynamic]int, context.temp_allocator)
	for c in gler.children(ui, n) {
		k, _ := gler.list_row(ui, c)
		append(&out, k)
	}
	back := len(out)
	for c, ok := gler.last_child(ui, n); ok; c, ok = gler.prev_sibling(ui, c) {
		back -= 1
		k, _ := gler.list_row(ui, c)
		testing.expectf(t, back >= 0 && out[back] == k, "the rows differ walked backwards at %d", k, loc = loc)
		if back < 0 do break
	}
	testing.expect_value(t, back, 0, loc = loc)
	return out[:]
}

// Refreshing a list whose focused row scrolled out of view drops that row
// with the others (it was linked as node 0: the list lost its rows).
@(test)
list_refresh_with_the_focused_row_out_of_view :: proc(t: ^testing.T) {
	for away in ([]f32{0, 3000}) {
		ui := new_ui("#log { flex: 1 }", {300, 300})
		defer gler.destroy(ui)
		log := gler.mount(ui, gler.list(1000, 30, id = "log"))
		gler.scroll_to(ui, log, {0, 1500})
		fill_inputs(ui)
		testing.expect(t, gler.focus(ui, gler.find(ui, "in52")))
		gler.scroll_to(ui, log, {0, away})
		fill_inputs(ui)
		testing.expect(t, gler.is_valid(ui, gler.find(ui, "in52")))
		for _ in 0 ..< 2 {
			gler.refresh_list(ui, log)
			fill_inputs(ui)
			_, focused := gler.focused(ui)
			testing.expect(t, !focused, "its focus went with the row")
			rows := row_indices(t, ui, log)
			first := max(int(away) / 30 - 3, 0)
			testing.expect_value(t, len(rows), int(away) / 30 + 13 - first)
			for k, j in rows do testing.expect_value(t, k, first + j)
		}
	}
}

// A recycling list's kept row is filled again with the rest: scrolled back
// into view it would show the data from before.
@(test)
recycling_list_refresh_fills_the_focused_row_too :: proc(t: ^testing.T) {
	ui := new_ui("#log { flex: 1 }", {300, 300})
	defer gler.destroy(ui)
	log := gler.mount(ui, gler.list(1000, 30, id = "log", options = {.Recycle}))
	fill_inputs(ui)
	testing.expect(t, gler.focus(ui, gler.find(ui, "in4")))
	gler.scroll_to(ui, log, {0, 3000})
	fill_inputs(ui)
	gler.refresh_list(ui, log)
	filled := fill_inputs(ui)
	found := false
	for k in filled do found ||= k == 4
	testing.expectf(t, found, "row 4 was not filled again: %v", filled)
	_, focused := gler.focused(ui)
	testing.expect(t, focused)
}

// Rows past a count lowered for a moment go, though the count is back up
// before the next update: they stand for other rows now.
@(test)
list_count_lowered_and_raised_rebuilds_the_rows :: proc(t: ^testing.T) {
	for options in ([]gler.List_Options{{}, {.Recycle}, {.Variable}}) {
		ui := new_ui("#log { flex: 1 }", {300, 300})
		defer gler.destroy(ui)
		log := gler.mount(ui, gler.list(1000, 30, id = "log", options = options))
		fill_inputs(ui)
		n := len(gler.children(ui, log))
		gler.set_list_count(ui, log, 5)
		gler.set_list_count(ui, log, 1000)
		filled := fill_inputs(ui)
		testing.expectf(t, len(filled) >= n - 5 && filled[0] == 5, "%v: filled %v", options, filled)
	}
}

// Lowering the count of a variable list still settling a scroll_to_row.
@(test)
variable_list_shrinks_while_a_row_is_sought :: proc(t: ^testing.T) {
	ui := new_ui("#log { flex: 1 }", {300, 300})
	defer gler.destroy(ui)
	log := gler.mount(ui, gler.list(300, 20, id = "log", options = {.Variable}))
	fill_inputs(ui)
	for count in ([]int{203, 190, 40, 0, 10}) {
		// The rows around it get content, and the rows past the new end
		// go, in one event.
		gler.scroll_to_row(ui, log, 200)
		for ev in gler.poll(ui) do if ev.kind == .Fill && gler.child_count(ui, ev.node) == 0 do gler.add(ui, ev.node, gler.input())
		clear(&ui.events)
		gler.set_list_count(ui, log, count)
		gler.update(ui)
		testing.expect(t, len(gler.children(ui, log)) <= count)
	}
}

// Lists that build rows in one update report them in the order of their
// nodes, not of a hash map's, which changes from run to run.
@(test)
lists_fill_in_node_order :: proc(t: ^testing.T) {
	ui := new_ui(".l { height: 60px }", {300, 900})
	defer gler.destroy(ui)
	for _ in 0 ..< 12 do gler.mount(ui, gler.list(3, 30, class = "l"))
	gler.update(ui)
	last: u32
	for ev in gler.poll(ui) do if ev.kind == .Fill {
		l, _ := gler.parent(ui, ev.node)
		testing.expect(t, l.index >= last)
		last = l.index
	}
}

// A grid item locked to its row that spans past the free cells left takes
// implicit columns after them, not cells taken further on.
@(test)
grid_row_locked_span_skips_every_taken_cell :: proc(t: ^testing.T) {
	check_boxes(t, {
		{"span", "#g{display:grid;width:400px;grid-template-columns:repeat(5,40px);grid-auto-columns:40px;grid-auto-rows:10px} #a{grid-row:1;grid-column:4} #b{grid-row:1;grid-column:5} #c{grid-row:1;grid-column-end:span 4}", "g(a b c)", {{"a", {120, 0, 40, 10}}, {"b", {160, 0, 40, 10}}, {"c", {200, 0, 160, 10}}}},
	})
}

// Rows that wrap and align by their baselines, nested: laying out each one
// asked for its items' baselines twice, so every level doubled the work.
@(test)
nested_wrapping_baselines_stay_linear :: proc(t: ^testing.T) {
	ui := new_ui("row { flex-wrap: wrap; align-items: baseline }", {300, 300})
	defer gler.destroy(ui)
	n := gler.mount(ui, gler.row())
	for _ in 0 ..< 40 do n = gler.add(ui, n, gler.row())
	gler.add(ui, n, gler.text("deep"))
	testing.set_fail_timeout(t, 20 * time.Second)
	start := time.tick_now()
	gler.update(ui)
	took := time.tick_since(start)
	testing.expectf(t, took < 2 * time.Second, "took %v", took)
}

// A wrapping row with more lines than fit 16 bits keeps them apart.
@(test)
flex_wrap_beyond_65536_lines :: proc(t: ^testing.T) {
	ui := new_ui("#w { flex-direction: row; flex-wrap: wrap; width: 100px; align-content: flex-start } #w > * { width: 100px; height: 1px }", {300, 300})
	defer gler.destroy(ui)
	w := gler.mount(ui, gler.col(id = "w"))
	last: gler.Node
	for _ in 0 ..< 65600 do last = gler.add(ui, w, gler.col())
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, last).y, 65599)
}

// A dialog or popover in a list row that the update opening it removes
// (the list has no rows now): focus went to the freed node.
@(test)
overlay_removed_by_the_update_opening_it :: proc(t: ^testing.T) {
	for popover in ([]bool{false, true}) {
		ui := new_ui("#log { flex: 1 }", {300, 300})
		defer gler.destroy(ui)
		log := gler.mount(ui, gler.list(3, 30, id = "log"))
		gler.update(ui)
		box: gler.Node
		for ev in gler.poll(ui) do if ev.kind == .Fill && ev.index == 1 {
			kids := []gler.Desc{gler.input("abc")}
			box = gler.add(ui, ev.node, gler.popover(children = kids) if popover else gler.dialog(children = kids))
		}
		clear(&ui.events)
		gler.update(ui)
		gler.set_list_count(ui, log, 0)
		if popover do gler.open_popover(ui, box, log)
		else do gler.open_dialog(ui, box)
		testing.expect(t, !gler.is_valid(ui, box))
		_, focused := gler.focused(ui)
		testing.expect(t, !focused)
		testing.expect(t, !gler.text_input(ui, "x"))
	}
}

// Popovers and tooltips anchored to a link or span go where its line puts it
// in the same layout, scrolled containers included.
@(test)
overlays_follow_an_anchor_in_a_paragraph :: proc(t: ^testing.T) {
	ui := new_ui("#box { height: 100px; overflow: auto } #tall { height: 300px; flex-shrink: 0 } popover { padding: 0; border: none; width: 50px; height: 20px }", {400, 400})
	defer gler.destroy(ui)
	link: gler.Node
	gler.mount(ui, gler.col(id = "box", children = {
		gler.text("", id = "above"),
		gler.para(children = {gler.span("some text before "), gler.link("the link", Msg.Inc, ref = &link)}),
		gler.col(id = "tall"),
	}))
	pop := gler.mount(ui, gler.popover(children = {gler.text("x")}))
	gler.update(ui)
	gler.scroll_to(ui, gler.find(ui, "box"), {0, 10})
	gler.open_popover(ui, pop, link)
	check :: proc(t: ^testing.T, ui: ^gler.UI, pop, link: gler.Node, what: string) {
		gler.update(ui)
		l, p := gler.rect(ui, link), gler.rect(ui, pop)
		testing.expectf(t, abs(p.x - l.x) < 0.1 && abs(p.y - (l.y + l.h + 4)) < 0.1, "%s: the link at %v, its popover at %v", what, l, p)
	}
	check(t, ui, pop, link, "opened")
	gler.set_text(ui, gler.find(ui, "above"), "one\ntwo\nthree")
	check(t, ui, pop, link, "text above")
	before, _ := gler.prev_sibling(ui, link)
	gler.set_text(ui, before, "more text before it ")
	check(t, ui, pop, link, "text before")
	gler.scroll_to(ui, gler.find(ui, "box"), {0, 30})
	check(t, ui, pop, link, "scrolled")
}

// `display: none` on the root hides open popovers and dialogs too, and
// showing it again lays everything out where a fresh UI has it.
@(test)
undisplayed_root_hides_open_overlays :: proc(t: ^testing.T) {
	ui := new_ui(":root:has(#gone) { display: none } #s { height: 50px; overflow: auto } #tall { height: 200px; flex-shrink: 0 }", {300, 300})
	defer gler.destroy(ui)
	page := gler.mount(ui, gler.col(children = {gler.col(id = "s", children = {gler.col(id = "tall")})}))
	d := gler.mount(ui, gler.dialog(children = {gler.text("In the dialog", id = "in")}))
	gler.open_dialog(ui, d)
	want := gler.rect(ui, gler.find(ui, "in"))
	gler.scroll_to(ui, gler.find(ui, "s"), {0, 30})
	gone := gler.add(ui, page, gler.col(id = "gone"))
	for _ in 0 ..< 3 {
		gler.update(ui)
		r := gler.rect(ui, gler.find(ui, "in"))
		testing.expectf(t, r.w == 0 && r.h == 0, "shown at %v", r)
		gler.set_window_size(ui, gler.window_size(ui) + {1, 0})
	}
	gler.set_window_size(ui, {300, 300})
	gler.remove(ui, gone)
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "in")), want)
}

// The caret and selection of an editable paragraph stay within its text when
// the app changes its spans.
@(test)
editable_paragraph_keeps_its_caret_inside :: proc(t: ^testing.T) {
	Change :: enum {Remove, Text, Hide, Clear, Move}
	for change in Change {
		ui := new_ui(".gone { display: none }", {300, 300})
		defer gler.destroy(ui)
		last: gler.Node
		other := gler.mount(ui, gler.para())
		p := gler.mount(ui, gler.para(editable = true, children = {gler.span("one "), gler.span("two three", ref = &last)}))
		gler.update(ui)
		gler.focus(ui, p)
		gler.set_selection(ui, p, 6, 13)
		switch change {
		case .Remove: gler.remove(ui, last)
		case .Text:   gler.set_text(ui, last, "é")
		case .Hide:   gler.set_class(ui, last, "gone", true)
		case .Clear:  gler.clear_children(ui, p)
		case .Move:   gler.move_node(ui, last, other)
		}
		gler.update(ui)
		anchor, caret := gler.selection(ui, p)
		n := len(gler.rich_text(ui, p))
		testing.expectf(t, caret <= n && anchor <= n, "%v: selection %d-%d of %d bytes", change, anchor, caret, n)
		_ = gler.snapshot_text(ui, context.temp_allocator)
		testing.expect(t, gler.text_input(ui, "x"))
		gler.update(ui)
	}
}

// A row scroll_to_row put at the view's bottom stays there when the view
// changes its height before the rows around it are measured.
@(test)
variable_list_keeps_a_sought_row_as_the_view_resizes :: proc(t: ^testing.T) {
	ui := new_ui("#log { flex: 1 }", {300, 300})
	defer gler.destroy(ui)
	log := gler.mount(ui, gler.list(500, 20, id = "log", options = {.Variable}))
	fill_inputs(ui)
	gler.scroll_to_row(ui, log, 200)
	gler.set_window_size(ui, {300, 220})
	gler.update(ui)
	top, height, _ := gler.list_row_span(ui, log, 200)
	testing.expect_value(t, f64(gler.scroll_offset(ui, log).y), top + height - 220)
	fill_inputs(ui)
	top, height, _ = gler.list_row_span(ui, log, 200)
	testing.expectf(t, abs(f64(gler.scroll_offset(ui, log).y) - (top + height - 220)) < 1, "the row ends at %v, the view at %v", top + height, gler.scroll_offset(ui, log).y + 220)
}

// A box not displayed keeps its percentage paddings unresolved: they are of
// the window for a fixed one, and a resize that leaves its parent alone does
// not reach it (debug builds stopped at the difference).
@(test)
hidden_fixed_box_with_percent_padding :: proc(t: ^testing.T) {
	ui := new_ui("#p { width: 100px; height: 50px } #f { position: fixed; padding: 3%; display: none } #f.on { display: flex }", {300, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "p", children = {gler.col(id = "f")}))
	gler.update(ui)
	gler.set_window_size(ui, {600, 300})
	gler.update(ui)
	gler.set_class(ui, gler.find(ui, "f"), "on", true)
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "f")).w, 36)
}

// A drag selecting in a popover's textarea goes on after the popover closed.
@(test)
selecting_in_a_box_that_hides :: proc(t: ^testing.T) {
	ui := new_ui("", {300, 300})
	defer gler.destroy(ui)
	page := gler.mount(ui, gler.text("one\ntwo\nthree\nfour"))
	area: gler.Node
	pop := gler.mount(ui, gler.popover(children = {gler.textarea("a\nb\nc", ref = &area)}))
	gler.open_popover_at(ui, pop, {100, 100})
	gler.update(ui)
	r := gler.rect(ui, area)
	gler.pointer_down(ui, {r.x + 10, r.y + 10})
	gler.close_popover(ui, pop)
	gler.set_text(ui, area, "")
	gler.set_text(ui, page, "one") // fewer lines in all than came before its
	gler.update(ui)
	gler.pointer_move(ui, {r.x + 40, r.y + 30})
	gler.pointer_up(ui, {r.x + 40, r.y + 30})
	anchor, caret := gler.selection(ui, area)
	testing.expect(t, caret == 0 && anchor == 0)
}

// A fixed box in a sticky one belongs to the transformed box around both:
// it scrolls on while the sticky box stays (debug builds stopped at the
// difference to a whole pass).
@(test)
fixed_box_in_a_stuck_one_scrolls_on :: proc(t: ^testing.T) {
	ui := new_ui(`#s { height: 100px; overflow: auto } #t { transform: translate(0, 0); height: 500px; flex-shrink: 0 }
		#k { position: sticky; top: 0; height: 20px } #f { position: fixed; top: 60px; left: 0; width: 10px; height: 10px }`, {200, 200})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "s", children = {gler.col(id = "t", children = {gler.col(id = "k", children = {gler.col(children = {gler.col(id = "f")})})})}))
	gler.update(ui)
	for y in ([]f32{30, 50, 10}) {
		gler.scroll_to(ui, gler.find(ui, "s"), {0, y})
		gler.update(ui)
		testing.expect_value(t, gler.rect(ui, gler.find(ui, "k")).y, 0)
		testing.expect_value(t, gler.rect(ui, gler.find(ui, "f")).y, 60 - y)
	}
}

// A container query that makes a list taller builds the rows it now shows in
// the same update.
@(test)
list_grown_by_a_container_query_builds_its_rows :: proc(t: ^testing.T) {
	ui := new_ui("#c { container-type: inline-size; flex: 1 } #log { height: 60px } @container (min-width: 250px) { #log { height: 240px } }", {200, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "c", children = {gler.list(100, 20, id = "log")}))
	gler.update(ui)
	gler.set_window_size(ui, {300, 300})
	gler.update(ui)
	testing.expect(t, gler.child_count(ui, gler.find(ui, "log")) >= 12)
}

// Dense placement starts at the first row with a free cell, not at the first
// row for every item: 40,000 items took 15 s.
@(test)
dense_grid_of_many_items :: proc(t: ^testing.T) {
	ui := new_ui("#g { display: grid; grid-template-columns: repeat(4, 10px); grid-auto-rows: 10px; grid-auto-flow: dense } .w { grid-column: span 3 }", {200, 300})
	defer gler.destroy(ui)
	testing.set_fail_timeout(t, 10 * time.Second)
	g := gler.mount(ui, gler.col(id = "g"))
	last: gler.Node
	for k in 0 ..< 40_000 do last = gler.add(ui, g, gler.col(class = "w" if k % 2 == 0 else ""))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, last), gler.Rect{30, 199_990, 10, 10})
}

// A popover opened at a point outside the window (or no number at all)
// opens at the nearest point inside.
@(test)
popover_at_a_point_outside_the_window :: proc(t: ^testing.T) {
	ui := new_ui("", {200, 300})
	defer gler.destroy(ui)
	p := gler.mount(ui, gler.popover(children = {gler.text("x")}))
	for v in ([]f32{math.nan_f32(), math.inf_f32(1), math.inf_f32(-1), 1e38, 400, -50}) {
		gler.open_popover_at(ui, p, {v, v})
		gler.update(ui)
		r := gler.rect(ui, p)
		testing.expectf(t, r.x >= 0 && r.x + r.w <= 200.01 && r.y >= 0 && r.y + r.h <= 300.01, "at %v: %v", v, r)
		gler.close_popover(ui, p)
	}
}

// The window's title bar does not count in a snapshot's keys, as it does not
// in the keys of recordings and scripts: `window/row[0]` is the app's first
// row in a window too.
@(test)
snapshot_keys_skip_the_title_bar :: proc(t: ^testing.T) {
	ui := new_ui("", {200, 300})
	defer gler.destroy(ui)
	ui.titlebar = gler.mount(ui, gler.row(id = "bar"))
	gler.mount(ui, gler.row(children = {gler.text("mine")}))
	snap := gler.take_snapshot(ui, context.temp_allocator)
	key := ""
	for n in snap do if n.text == "mine" do key = n.key
	testing.expect_value(t, key, "window/row[0]/text[0]")
}

// Vertical flex items (and horizontal ones in a vertical box): they flex from
// their basis, shrink to their content below a size of their own, and only a
// definite size of theirs is one for the percentages in them.
@(test)
vertical_flex_items_match_chromium :: proc(t: ^testing.T) {
	check_boxes(t, {
		{"vertical_px_basis", "#n{writing-mode:vertical-lr;flex:0 1 50px}", "r(n(a))", {{"r", {0, 0, 780, 50}}, {"n", {0, 0, 780, 50}}, {"a", {0, 0, 0, 50}}}},
		{"vertical_basis_under_height", "#n{writing-mode:vertical-rl;height:201px;flex:2}", "r(n)", {{"r", {0, 0, 780, 0}}, {"n", {0, 0, 780, 0}}}},
		{"vertical_basis_in_a_row", "#n{flex-direction:row;writing-mode:vertical-lr} #a{writing-mode:horizontal-tb;height:31px;flex:0 0 30px}", "r(n(a))", {{"r", {0, 0, 780, 30}}, {"n", {0, 0, 780, 30}}, {"a", {0, 0, 780, 30}}}},
		{"vertical_shrinks_below_its_width", "#n{flex-direction:row;width:211px} #a{writing-mode:vertical-lr;width:234px}", "r(n(a b\"to\"))", {{"r", {0, 0, 780, 20}}, {"n", {0, 0, 211, 20}}, {"a", {0, 0, 198.156, 20}}, {"b", {198.156, 0, 12.844, 20}}}},
		{"horizontal_in_vertical_shrinks", "#n{writing-mode:vertical-rl;max-width:144px} #a{flex-direction:row;writing-mode:horizontal-tb} #b{width:181px}", "r(n(a(b c\"box a box\")))", {{"r", {0, 0, 780, 40}}, {"n", {0, 0, 144, 40}}, {"a", {-61.297, 0, 205.297, 40}}, {"b", {-61.297, 0, 151.469, 40}}, {"c", {90.172, 0, 53.828, 40}}}},
		{"vertical_block_size_not_definite", "#n{writing-mode:vertical-lr} #a{writing-mode:horizontal-tb;align-self:center} #b{height:27px;flex:0.3;padding:4px}", "r(n(a(b\"incremental\")))", {{"r", {0, 0, 780, 28}}, {"n", {0, 0, 780, 28}}, {"a", {0, 0, 85.469, 28}}, {"b", {0, 0, 85.469, 28}}}},
		{"vertical_stretched_adds_its_content", "#n{flex-direction:row;height:215px;flex:0 1 50px} #a{writing-mode:vertical-rl}", "r(n(a))", {{"r", {0, 0, 780, 50}}, {"n", {0, 0, 780, 50}}, {"a", {0, 0, 0, 50}}}},
	})
}

// scroll_to_row on a variable, recycling list keeps the row at its edge
// until the rows are filled: they were taken as measured with the content
// of the rows they showed before.
@(test)
recycling_list_seeks_past_its_old_rows :: proc(t: ^testing.T) {
	ui := new_ui("#log { flex: 1 }", {300, 200})
	defer gler.destroy(ui)
	log := gler.mount(ui, gler.list(60, 20, id = "log", options = {.Variable, .Recycle}))
	fill :: proc(ui: ^gler.UI) {
		gler.update(ui)
		for ev in gler.poll(ui) do if ev.kind == .Fill {
			if gler.child_count(ui, ev.node) == 0 do gler.add(ui, ev.node, gler.text(""))
			gler.set_text(ui, gler.children(ui, ev.node)[0], strings.repeat("word ", 1 + ev.index * 7 % 23, context.temp_allocator))
		}
		clear(&ui.events)
		gler.update(ui)
	}
	fill(ui)
	for row in 5 ..< 60 {
		gler.scroll_to_row(ui, log, row / 2)
		fill(ui)
		gler.scroll_to_row(ui, log, row)
		for _ in 0 ..< 4 do fill(ui)
		top, height, _ := gler.list_row_span(ui, log, row)
		scroll := f64(gler.scroll_offset(ui, log).y)
		testing.expectf(t, top >= scroll - 1 && top + height <= scroll + 201, "row %d at %v, %v tall, in the view at %v", row, top, height, scroll)
	}
}

// A smooth scroll_to_row on a variable list glides to where the row is by
// the heights measured on the way, not to where the estimates had it (it
// jumped there at the end).
@(test)
smooth_row_seek_follows_the_measured_rows :: proc(t: ^testing.T) {
	ui := new_ui("#log { flex: 1; scroll-behavior: smooth }", {300, 200})
	defer gler.destroy(ui)
	log := gler.mount(ui, gler.list(60, 20, id = "log", options = {.Variable}))
	fill :: proc(ui: ^gler.UI) {
		gler.update(ui)
		for ev in gler.poll(ui) do if ev.kind == .Fill do gler.add(ui, ev.node, gler.text("one\ntwo\nthree"))
		clear(&ui.events)
		gler.update(ui)
	}
	fill(ui)
	gler.scroll_to_row(ui, log, 25)
	last, jump: f32
	for ms := 0; ms <= 400; ms += 10 {
		gler.step_clock(ui, 10)
		fill(ui)
		at := gler.scroll_offset(ui, log).y
		if ms >= 280 do jump = max(jump, abs(at - last))
		last = at
	}
	top, height, _ := gler.list_row_span(ui, log, 25)
	testing.expect(t, abs(f64(last) - (top + height - 200)) < 1)
	testing.expectf(t, jump < 20, "jumped %v px at the end", jump)
}

// A list's options change on the way of a smooth scroll_to_row, and while it
// does not show.
@(test)
list_options_change_while_a_row_is_sought :: proc(t: ^testing.T) {
	ui := new_ui("#log { flex: 1; scroll-behavior: smooth } .gone { display: none }", {300, 200})
	defer gler.destroy(ui)
	log := gler.mount(ui, gler.list(60, 20, id = "log", options = {.Variable}))
	gler.update(ui)
	gler.scroll_to_row(ui, log, 40)
	gler.step_clock(ui, 100)
	gler.update(ui)
	gler.set_list_options(ui, log, {})
	gler.step_clock(ui, 400)
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, log).y, 41 * 20 - 200)
	gler.set_class(ui, log, "gone", true)
	gler.set_list_options(ui, log, {.Variable})
	gler.scroll_to_row(ui, log, 20)
	gler.step_clock(ui, 400)
	gler.set_class(ui, log, "gone", false)
	gler.update(ui)
	testing.expect(t, gler.child_count(ui, log) > 0)
}

// How far a box scrolls, as Chromium has it: a negative margin does not hide
// content, padding follows the boxes in the flow but not what runs out of
// them, a box without an area adds nothing, a relative box adds where it
// shows, and lines from the far side (wrap-reverse, rtl in vertical writing)
// can be scrolled to.
@(test)
scroll_extents_match_chromium :: proc(t: ^testing.T) {
	Extent :: struct {
		name, css, tree: string,
		max:             [2]f32,
	}
	for c in ([]Extent{
		{"scroll_negative_margin", "#n{overflow:hidden;width:100px;height:50px} #a{margin:-6px;height:80px}", "r(n(a))", {6, 6}},
		{"scroll_margins_add", "#n{overflow:hidden;width:100px;height:50px;padding:4px} #a{margin:5px;height:80px;flex:none}", "r(n(a))", {0, 48}},
		{"scroll_no_padding_past_overflow", "#n{overflow:hidden;width:100px;height:50px;padding:10px} #a{height:20px;flex:none} #b{height:90px;flex:none}", "r(n(a(b\"box\")))", {0, 50}},
		{"scroll_zero_area", "#n{overflow:hidden;width:100px;height:50px} #a{height:20px} #b{width:200px}", "r(n(a(b)))", {0, 0}},
		{"scroll_wrap_reverse", "#n{overflow:hidden;width:100px;height:30px;flex-direction:row;flex-wrap:wrap-reverse} #a{width:80px;height:20px} #b{width:80px;height:20px}", "r(n(a b))", {0, 10}},
		{"scroll_vertical_rtl", "#n{overflow:hidden;width:100px;height:30px;writing-mode:vertical-lr;direction:rtl} #a{width:80px;height:50px}", "r(n(a))", {0, 20}},
		{"scroll_relative", "#n{overflow:hidden;width:100px;height:50px;padding:10px} #a{position:relative;top:30px;height:20px}", "r(n(a\"box\"))", {0, 10}},
	}) {
		ui := new_ui(fmt.tprintf(":root {{ line-height: 20px }} %s", c.css), {780, 600})
		defer gler.destroy(ui)
		pos := 0
		mount_nodes(ui, gler.mount(ui, gler.col(id = "root")), c.tree, &pos)
		gler.scroll_to(ui, gler.find(ui, "n"), {1e6, 1e6})
		got := gler.scroll_offset(ui, gler.find(ui, "n"))
		testing.expectf(t, abs(got.x - c.max.x) < 0.6 && abs(got.y - c.max.y) < 0.6, "%s: scrolls %v, want %v", c.name, got, c.max)
	}
	check_boxes(t, {
		{"relative_rtl_both", "#n{direction:rtl} #a{position:relative;left:5px;right:9px;height:20px}", "r(n(a b\"box\"))", {{"r", {0, 0, 780, 40}}, {"n", {0, 0, 780, 40}}, {"a", {-9, 0, 780, 20}}, {"b", {0, 20, 780, 20}}}},
	})
}

// ...and until the rows that come into view as it moves are measured too:
// rows shorter than the estimate leave room for more above it.
@(test)
sought_row_waits_for_the_rows_above_it :: proc(t: ^testing.T) {
	ui := new_ui("#log { flex: 1 } .s { height: 5px } .t { height: 60px }", {300, 400})
	defer gler.destroy(ui)
	log := gler.mount(ui, gler.list(200, 40, id = "log", options = {.Variable}))
	fill :: proc(ui: ^gler.UI) {
		gler.update(ui)
		for ev in gler.poll(ui) do if ev.kind == .Fill do gler.add(ui, ev.node, gler.col(class = "s" if ev.index > 90 else "t"))
		clear(&ui.events)
		gler.update(ui)
	}
	fill(ui)
	gler.scroll_to_row(ui, log, 100)
	for _ in 0 ..< 6 do fill(ui)
	top, height, _ := gler.list_row_span(ui, log, 100)
	testing.expect_value(t, f64(gler.scroll_offset(ui, log).y), top + height - 400)
}

// A paragraph that clips keeps its text where it is whatever its scroll
// offset, and its spans with it: a popover opened at one opens there.
@(test)
popover_at_a_link_of_a_scrolled_paragraph :: proc(t: ^testing.T) {
	ui := new_ui("#p { width: 60px; height: 20px; overflow: hidden } popover { padding: 0; border: none }", {300, 300})
	defer gler.destroy(ui)
	link: gler.Node
	p := gler.mount(ui, gler.para(id = "p", children = {gler.span("one two three four "), gler.link("five", Msg.Inc, ref = &link)}))
	pop := gler.mount(ui, gler.popover(children = {gler.text("x")}))
	gler.update(ui)
	before := gler.rect(ui, link)
	gler.scroll_to(ui, p, {0, 15})
	testing.expect(t, gler.scroll_offset(ui, p).y > 0)
	testing.expect_value(t, gler.rect(ui, link), before)
	gler.open_popover(ui, pop, link)
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, pop).y, before.y + before.h + 4)
}

// The caret moves while a composition shows in a field: what is composed stays
// where it was, as typed text, and the field is laid out with it.
@(test)
composition_stays_where_the_caret_leaves_it :: proc(t: ^testing.T) {
	ui := new_ui("textarea { width: 90px }", {300, 200})
	defer gler.destroy(ui)
	area: gler.Node
	other := gler.mount(ui, gler.col(children = {gler.textarea("a wide word then a b c d e f", ref = &area), gler.text("x", id = "x")}))
	_ = other
	gler.update(ui)
	gler.focus(ui, area)
	gler.set_selection(ui, area, 0, 0)
	gler.set_preedit(ui, "composing")
	gler.update(ui)
	gler.set_selection(ui, area, 28, 28)
	gler.update(ui)
	gler.set_text(ui, gler.find(ui, "x"), "longer")
	gler.update(ui)
	testing.expect_value(t, ui.preedit, "")
	testing.expect_value(t, gler.get_text(ui, area), "composinga wide word then a b c d e f")
}

// Nodes nested far deeper than any UI: past MAX_DEPTH they go beside their
// parent, so no walk over the tree runs out of stack (3,000 levels did), and
// check_usability says so.
@(test)
nesting_past_the_limit_goes_beside_the_parent :: proc(t: ^testing.T) {
	ui := new_ui(".x:hover { color: red } .r { flex-direction: row; position: relative; opacity: 0.9 }", {300, 300})
	defer gler.destroy(ui)
	n := gler.root(ui)
	for k in 0 ..< 20_000 do n = gler.add(ui, n, gler.col(class = "x" if k % 2 == 0 else "x r"))
	leaf := gler.add(ui, n, gler.text("deep"))
	depth :: proc(ui: ^gler.UI, n: gler.Node) -> (d: int) {
		for p, ok := gler.parent(ui, n); ok; p, ok = gler.parent(ui, p) do d += 1
		return
	}
	testing.expect(t, depth(ui, leaf) <= 201)
	// One description nested as deep.
	desc := gler.tabs({"One", "Two"}, {gler.col(children = {gler.text("in", id = "in")}), gler.text("two")})
	for _ in 0 ..< 20_000 {
		kids := make([]gler.Desc, 1, context.temp_allocator)
		kids[0] = desc
		desc = gler.col(children = kids)
	}
	top := gler.mount(ui, desc)
	testing.expect(t, depth(ui, gler.find(ui, "in")) <= 201)
	// A subtree moved into another.
	kids := gler.children(ui, gler.root(ui))
	at := kids[0]
	for depth(ui, at) < 150 do at = gler.children(ui, at)[0]
	gler.move_node(ui, top, at)
	testing.expect(t, depth(ui, gler.find(ui, "in")) <= 201)
	gler.pointer_move(ui, {5, 5})
	gler.update(ui)
	_ = gler.render(ui, context.temp_allocator)
	_ = gler.snapshot_text(ui, context.temp_allocator)
	found := false
	for issue in gler.check_usability(ui, allocator = context.temp_allocator) do found ||= issue.kind == .Too_Deep
	testing.expect(t, found)
	gler.remove(ui, kids[0])
	gler.update(ui)
}

// A box taken out of a button no longer counts for how far the scroller
// around it scrolls.
@(test)
scroll_extent_without_a_buttons_child :: proc(t: ^testing.T) {
	ui := new_ui("#s { width: 100px; height: 50px; overflow: auto }", {300, 300})
	defer gler.destroy(ui)
	b: gler.Node
	gler.mount(ui, gler.col(id = "s", children = {gler.button("Go", Msg.Inc, ref = &b)}))
	child := gler.add(ui, b, gler.text("a text far wider than the box around it", class = "wide"))
	gler.add_stylesheet(ui, "wide", ".wide { white-space: pre }")
	gler.scroll_to(ui, gler.find(ui, "s"), {1e6, 0})
	testing.expect(t, gler.scroll_offset(ui, gler.find(ui, "s")).x > 0)
	gler.remove(ui, child)
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, gler.find(ui, "s")).x, 0)
}

// A list and the box around it that scroll at once can cancel out for the
// list's rows, which stay, but not for a fixed box in a row, which belongs to
// the transformed box around both: it moves (debug builds stopped at the
// difference to a whole pass).
@(test)
fixed_box_in_a_row_that_stays_scrolls_on :: proc(t: ^testing.T) {
	ui := new_ui(`#s { height: 200px; overflow: auto; scroll-behavior: smooth } #t { transform: translate(0, 0); height: 900px; flex-shrink: 0 }
		#l { height: 100px; overflow: auto; scroll-behavior: smooth; flex-shrink: 0; flex-direction: column-reverse } #in { height: 600px; flex-shrink: 0 }
		#f { position: fixed; top: 60px; left: 0; width: 10px; height: 10px }`, {200, 200})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "s", children = {gler.col(id = "t", children = {
		gler.col(id = "l", children = {gler.col(id = "in", children = {gler.col(id = "f")})}),
	})}))
	gler.update(ui)
	was := gler.rect(ui, gler.find(ui, "in"))
	// (A reversed box counts its offset from its end: as far, the other way.)
	gler.scroll_to(ui, gler.find(ui, "l"), {0, 100})
	gler.scroll_to(ui, gler.find(ui, "s"), {0, 100})
	for _ in 0 ..< 5 {
		gler.step_clock(ui, 80)
		gler.update(ui)
		testing.expect_value(t, gler.rect(ui, gler.find(ui, "in")), was)
		testing.expect_value(t, gler.rect(ui, gler.find(ui, "f")).y, 60 - math.round(gler.scroll_offset(ui, gler.find(ui, "s")).y))
	}
	testing.expect_value(t, gler.scroll_offset(ui, gler.find(ui, "s")).y, 100)
}

// What a :has() can style is marked once an update: a node that comes to be
// one of them after that, before the update, is styled all the same.
@(test)
has_reaches_nodes_changed_after_it_marked :: proc(t: ^testing.T) {
	ui := new_ui(".tag { width: 10px } #s:has(.on) .tag { width: 50px }", {300, 300})
	defer gler.destroy(ui)
	a, b: gler.Node
	gler.mount(ui, gler.col(id = "s", children = {gler.col(class = "tag", ref = &a), gler.col(ref = &b)}))
	gler.update(ui)
	s := gler.find(ui, "s")
	on := gler.add(ui, s, gler.col(class = "on"))
	c := gler.add(ui, s, gler.col(class = "tag"))
	gler.set_class(ui, b, "tag", true)
	gler.update(ui)
	for n in ([]gler.Node{a, b, c}) do testing.expect_value(t, gler.rect(ui, n).w, 50)
	gler.remove(ui, on)
	gler.update(ui)
	for n in ([]gler.Node{a, b, c}) do testing.expect_value(t, gler.rect(ui, n).w, 10)
}

// A dropdown an app put into another's open popup goes with that popup when a
// click opens it (its slot then became its own ancestor, and the walk up from
// it never ended).
@(test)
dropdown_in_an_open_popup_goes_with_it :: proc(t: ^testing.T) {
	ui := new_ui(".x:has(.y) { width: 10px }", {300, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.dropdown({"a", "b"}, id = "d"))
	gler.update(ui)
	gler.click(ui, gler.find(ui, "d"))
	gler.update(ui)
	popup, _ := gler.first_child(ui, gler.find(ui, "d"))
	box := gler.add(ui, popup, gler.col())
	inner := gler.add(ui, box, gler.dropdown({"c"}))
	gler.update(ui)
	gler.click(ui, inner)
	gler.update(ui)
	testing.expect(t, !gler.is_valid(ui, inner))
}

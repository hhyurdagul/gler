package gler_tests

import "core:fmt"
import "core:math"
import "core:testing"
import "../gler"

// Expected rects are what Chromium lays out for the same CSS (items are fixed-size boxes).
@(test)
grid_matches_chromium :: proc(t: ^testing.T) {
	Case :: struct {
		name, css: string,
		n:         int,
		want:      []struct {
			id: string,
			r:  [4]f32,
		},
	}
	cases := []Case {
		{"auto_fr", "#g{width:400px;grid-template-columns:auto 1fr auto;grid-auto-rows:20px} #c1{width:50px} #c3{width:80px}", 3, {{"g", {0, 0, 400, 20}}, {"c1", {0, 0, 50, 20}}, {"c2", {50, 0, 270, 20}}, {"c3", {320, 0, 80, 20}}}},
		{"minmax_mix", "#g{width:500px;grid-template-columns:minmax(100px,200px) minmax(50px,1fr) 2fr;grid-auto-rows:10px} #c1{width:30px} #c3{width:10px}", 3, {{"g", {0, 0, 500, 10}}, {"c1", {0, 0, 30, 10}}, {"c2", {200, 0, 100, 10}}, {"c3", {300, 0, 10, 10}}}},
		{"span_intrinsic", "#g{grid-template-columns:auto auto auto;grid-auto-rows:10px} #c1{width:50px} #c2{width:40px} #c3{width:30px} #c4{grid-column:1 / span 2;width:300px}", 4, {{"g", {0, 0, 780, 20}}, {"c1", {0, 0, 50, 10}}, {"c2", {305, 0, 40, 10}}, {"c3", {600, 0, 30, 10}}, {"c4", {0, 10, 300, 10}}}},
		{"fit_content", "#g{grid-template-columns:fit-content(100px) fit-content(100px) 1fr;width:400px;grid-auto-rows:10px} #c1{width:150px} #c2{width:60px}", 3, {{"g", {0, 0, 400, 10}}, {"c1", {0, 0, 150, 10}}, {"c2", {150, 0, 60, 10}}, {"c3", {210, 0, 190, 10}}}},
		{"distribute", "#g{width:400px;height:200px;grid-template-columns:repeat(3,50px);grid-template-rows:30px 30px;justify-content:space-between;align-content:center;column-gap:5px;row-gap:10px}", 6, {{"g", {0, 0, 400, 200}}, {"c1", {0, 65, 50, 30}}, {"c2", {175, 65, 50, 30}}, {"c3", {350, 65, 50, 30}}, {"c4", {0, 105, 50, 30}}, {"c5", {175, 105, 50, 30}}, {"c6", {350, 105, 50, 30}}}},
		{"rows_auto", "#g{width:300px;grid-template-columns:1fr 1fr;height:300px} #c1{height:40px} #c2{height:70px} #c3{height:20px}", 3, {{"g", {0, 0, 300, 300}}, {"c1", {0, 0, 150, 40}}, {"c2", {150, 0, 150, 70}}, {"c3", {0, 175, 150, 20}}}},
		{"auto_fill_gap", "#g{width:380px;grid-template-columns:repeat(auto-fill,minmax(80px,1fr));gap:10px;grid-auto-rows:10px}", 6, {{"g", {0, 0, 380, 30}}, {"c1", {0, 0, 87.5, 10}}, {"c2", {97.5, 0, 87.5, 10}}, {"c3", {195, 0, 87.5, 10}}, {"c4", {292.5, 0, 87.5, 10}}, {"c5", {0, 20, 87.5, 10}}, {"c6", {97.5, 20, 87.5, 10}}}},
		{"negative_lines", "#g{grid-template-columns:50px 50px;grid-auto-columns:20px;grid-auto-rows:10px} #c1{grid-column:-4} #c2{grid-column:4}", 3, {{"g", {0, 0, 780, 20}}, {"c1", {0, 0, 20, 10}}, {"c2", {140, 0, 20, 10}}, {"c3", {0, 10, 20, 10}}}},
		{"dense_spans", "#g{width:400px;grid-template-columns:repeat(4,1fr);grid-auto-rows:10px;grid-auto-flow:dense} #c1{grid-column:span 3} #c2{grid-column:span 2} #c3{grid-column:span 1} #c4{grid-column:span 2} #c5{grid-row:span 2}", 6, {{"g", {0, 0, 400, 40}}, {"c1", {0, 0, 300, 10}}, {"c2", {0, 10, 200, 10}}, {"c3", {300, 0, 100, 10}}, {"c4", {200, 10, 200, 10}}, {"c5", {0, 20, 100, 20}}, {"c6", {100, 20, 100, 10}}}},
		{"self_align", "#g{width:300px;grid-template-columns:100px 100px 100px;grid-template-rows:60px;align-items:center;justify-items:end} #c1,#c2,#c3{width:20px;height:20px} #c2{justify-self:start;align-self:start} #c3{justify-self:stretch;width:auto}", 3, {{"g", {0, 0, 300, 60}}, {"c1", {80, 20, 20, 20}}, {"c2", {100, 0, 20, 20}}, {"c3", {200, 20, 100, 20}}}},
		{"named_lines", "#g{width:300px;grid-template-columns:[a] 100px [b c] 100px [d] 100px [e];grid-auto-rows:10px} #c1{grid-column:b / e} #c2{grid-column:a / c} #c3{grid-column: d}", 3, {{"g", {0, 0, 300, 20}}, {"c1", {100, 0, 200, 10}}, {"c2", {0, 10, 100, 10}}, {"c3", {200, 10, 100, 10}}}},
	}
	for c in cases {
		ui := new_ui(fmt.tprintf("#g {{ display: grid }} %s", c.css), {780, 600})
		root := gler.mount(ui, gler.col(id = "root"))
		g := gler.add(ui, root, gler.col(id = "g"))
		for k in 1 ..= c.n do gler.add(ui, g, gler.col(id = fmt.tprintf("c%d", k)))
		gler.update(ui)
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%s: %v", c.name, gler.style_errors(ui))
		for w in c.want {
			r := gler.rect(ui, gler.find(ui, w.id))
			got := [4]f32{r.x, r.y, r.w, r.h}
			ok := true
			for k in 0 ..< 4 do if math.abs(got[k] - w.r[k]) > 0.6 do ok = false
			testing.expectf(t, ok, "%s %s: got %v, want %v", c.name, w.id, got, w.r)
		}
		gler.destroy(ui)
	}
}

// Items spanning intrinsic tracks (CSS Grid 11.5: spans in increasing
// groups, extra space to base sizes then growth limits, fit-content()
// limits, infinitely growable limits). An item with kids is a wrapping row of
// 10px-tall boxes of those widths: its min-content is the widest, its
// max-content their sum. Markers m1..mN are empty items in row 9, one per
// column, showing the tracks. Expected rects are Chromium's for the same CSS.
@(test)
grid_spans_match_chromium :: proc(t: ^testing.T) {
	Case :: struct {
		name, css: string,
		kids:      [][]f32,
		marks:     int,
		want:      []struct {
			id: string,
			r:  [4]f32,
		},
	}
	cases := []Case {
		{"auto_span_after_single", "#g{justify-content:start;grid-auto-rows:20px;grid-template-columns:auto auto} #c1,#c2{flex-direction:row;flex-wrap:wrap} #c2{grid-column:span 2}", {{10}, {30, 70}}, 0, {{"g", {0, 0, 780, 40}}, {"c1", {0, 0, 10, 20}}, {"c2", {0, 20, 100, 20}}}},
		{"auto_span_shared", "#g{justify-content:start;grid-auto-rows:20px;grid-template-columns:auto auto} #c1,#c2{flex-direction:row;flex-wrap:wrap} #c3{grid-column:span 2;width:60px}", {{10, 40}, {5}, {}}, 0, {{"g", {0, 0, 780, 40}}, {"c1", {0, 0, 52.5, 20}}, {"c2", {52.5, 0, 7.5, 20}}, {"c3", {0, 20, 60, 20}}}},
		{"fit_content_span3", "#g{justify-content:start;grid-auto-rows:20px;grid-template-columns:fit-content(40px) fit-content(200px) fit-content(30px)} #c1{grid-column:span 3;flex-direction:row;flex-wrap:wrap}", {{50, 100, 60}}, 3, {{"g", {0, 0, 780, 180}}, {"c1", {0, 0, 210, 20}}, {"m1", {0, 160, 40, 20}}, {"m2", {40, 160, 136.656, 20}}, {"m3", {176.656, 160, 33.3438, 20}}}},
		{"fit_content_caps", "#g{justify-content:start;grid-auto-rows:20px;grid-template-columns:fit-content(40px) fit-content(50px) fit-content(30px)} #c1{grid-column:span 3;flex-direction:row;flex-wrap:wrap}", {{50, 100, 60}}, 3, {{"g", {0, 0, 780, 180}}, {"c1", {0, 0, 123.344, 20}}, {"m1", {0, 160, 40, 20}}, {"m2", {40, 160, 50, 20}}, {"m3", {90, 160, 33.3438, 20}}}},
		{"fit_content_fixed_item", "#g{justify-content:start;grid-auto-rows:20px;grid-template-columns:fit-content(40px) fit-content(200px)} #c1{grid-column:span 2;width:300px}", {{}}, 2, {{"g", {0, 0, 780, 180}}, {"c1", {0, 0, 300, 20}}, {"m1", {0, 160, 150, 20}}, {"m2", {150, 160, 150, 20}}}},
		{"min_max_content", "#g{justify-content:start;grid-auto-rows:20px;grid-template-columns:min-content max-content} #c1{grid-column:span 2;flex-direction:row;flex-wrap:wrap}", {{60, 100}}, 2, {{"g", {0, 0, 780, 180}}, {"c1", {0, 0, 160, 20}}, {"m1", {0, 160, 50, 20}}, {"m2", {50, 160, 110, 20}}}},
		{"min_max_auto", "#g{justify-content:start;grid-auto-rows:20px;grid-template-columns:min-content max-content auto} #c1{grid-column:span 3;flex-direction:row;flex-wrap:wrap} #c2{grid-column:2;width:20px}", {{60, 100, 50}, {}}, 3, {{"g", {0, 0, 780, 180}}, {"c1", {0, 0, 210, 20}}, {"c2", {26.6562, 20, 20, 20}}, {"m1", {0, 160, 26.6562, 20}}, {"m2", {26.6562, 160, 156.672, 20}}, {"m3", {183.328, 160, 26.6719, 20}}}},
		{"max_content_min", "#g{justify-content:start;grid-auto-rows:20px;grid-template-columns:minmax(max-content,50px) minmax(0px,30px)} #c1{grid-column:span 2;flex-direction:row;flex-wrap:wrap}", {{60, 100}}, 2, {{"g", {0, 0, 780, 180}}, {"c1", {0, 0, 190, 20}}, {"m1", {0, 160, 160, 20}}, {"m2", {160, 160, 30, 20}}}},
		{"beyond_limits", "#g{justify-content:start;grid-auto-rows:20px;grid-template-columns:minmax(auto,20px) minmax(10px,100px)} #c1{grid-column:span 2;width:150px}", {{}}, 2, {{"g", {0, 0, 780, 180}}, {"c1", {0, 0, 150, 20}}, {"m1", {0, 160, 140, 20}}, {"m2", {140, 160, 100, 20}}}},
		{"fixed_max_clamp", "#g{width:10px;justify-content:start;grid-auto-rows:20px;grid-template-columns:minmax(auto,50px) minmax(auto,20px)} #c1{grid-column:span 2;flex-direction:row;flex-wrap:wrap}", {{100, 20}}, 2, {{"g", {0, 0, 10, 180}}, {"c1", {0, 0, 70, 20}}, {"m1", {0, 160, 50, 20}}, {"m2", {50, 160, 20, 20}}}},
		{"span_groups", "#g{justify-content:start;grid-auto-rows:20px;grid-template-columns:auto min-content max-content} #c1,#c2{flex-direction:row;flex-wrap:wrap} #c1{grid-column:1/span 2} #c2{grid-column:2/span 2} #c3{grid-column:1/span 3;width:400px}", {{40, 50}, {70, 30}, {}}, 3, {{"g", {0, 0, 780, 180}}, {"c1", {0, 0, 261.656, 20}}, {"c2", {128.328, 20, 271.672, 20}}, {"c3", {0, 40, 400, 20}}, {"m1", {0, 160, 128.328, 20}}, {"m2", {128.328, 160, 133.328, 20}}, {"m3", {261.656, 160, 138.344, 20}}}},
		{"flex_span", "#g{width:200px;grid-auto-rows:20px;grid-template-columns:1fr 3fr} #c1{grid-column:span 2;width:300px}", {{}}, 2, {{"g", {0, 0, 200, 180}}, {"c1", {0, 0, 300, 20}}, {"m1", {0, 160, 75, 20}}, {"m2", {75, 160, 225, 20}}}},
		{"max_content_width", "#root{align-items:flex-start} #g{grid-auto-rows:20px;grid-template-columns:auto fit-content(50px) min-content} #c1,#c2{flex-direction:row;flex-wrap:wrap} #c1{grid-column:span 3} #c2{grid-column:2}", {{60, 90, 40}, {30}}, 3, {{"g", {0, 0, 190, 180}}, {"c1", {0, 0, 190, 20}}, {"c2", {120, 20, 50, 20}}, {"m1", {0, 160, 120, 20}}, {"m2", {120, 160, 50, 20}}, {"m3", {170, 160, 20, 20}}}},
		{"span_gaps", "#g{justify-content:start;grid-auto-rows:20px;grid-template-columns:auto auto auto} #g{column-gap:10px} #c1,#c2{flex-direction:row;flex-wrap:wrap} #c1{grid-column:1/span 2} #c2{grid-column:2/span 2}", {{100, 50}, {80, 20}}, 3, {{"g", {0, 0, 780, 180}}, {"c1", {0, 0, 150, 20}}, {"c2", {80, 20, 120, 20}}, {"m1", {0, 160, 70, 20}}, {"m2", {80, 160, 70, 20}}, {"m3", {160, 160, 40, 20}}}},
		{"flex_span_content", "#g{width:300px;grid-auto-rows:20px;grid-template-columns:auto 1fr 2fr} #c1,#c2{flex-direction:row;flex-wrap:wrap} #c1{grid-column:1/span 2} #c2{grid-column:1}", {{200, 100}, {40}}, 3, {{"g", {0, 0, 300, 180}}, {"c1", {0, 0, 126.656, 20}}, {"c2", {0, 20, 40, 20}}, {"m1", {0, 160, 40, 20}}, {"m2", {40, 160, 86.6562, 20}}, {"m3", {126.656, 160, 173.344, 20}}}},
		{"stretch_auto", "#g{width:400px;grid-auto-rows:20px;grid-template-columns:min-content auto auto} #c1{flex-direction:row;flex-wrap:wrap;grid-column:span 2} #c2{flex-direction:row;flex-wrap:wrap;grid-column:2/span 2}", {{60, 40}, {90}}, 3, {{"g", {0, 0, 400, 180}}, {"c1", {0, 0, 227.5, 20}}, {"c2", {30, 20, 370, 20}}, {"m1", {0, 160, 30, 20}}, {"m2", {30, 160, 197.5, 20}}, {"m3", {227.5, 160, 172.5, 20}}}},
	}
	for c in cases {
		css := fmt.tprintf("#g {{ display: grid }} %s", c.css)
		for ws, i in c.kids do for w, j in ws do css = fmt.tprintf("%s #c%dk%d {{ width: %vpx; height: 10px; flex: none }}", css, i + 1, j + 1, w)
		for k in 1 ..= c.marks do css = fmt.tprintf("%s #m%d {{ grid-row: 9; grid-column: %d }}", css, k, k)
		ui := new_ui(css, {780, 600})
		root := gler.mount(ui, gler.col(id = "root"))
		g := gler.add(ui, root, gler.col(id = "g"))
		for ws, i in c.kids {
			item := gler.add(ui, g, gler.col(id = fmt.tprintf("c%d", i + 1)))
			for _, j in ws do gler.add(ui, item, gler.col(id = fmt.tprintf("c%dk%d", i + 1, j + 1)))
		}
		for k in 1 ..= c.marks do gler.add(ui, g, gler.col(id = fmt.tprintf("m%d", k)))
		gler.update(ui)
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%s: %v", c.name, gler.style_errors(ui))
		for w in c.want {
			r := gler.rect(ui, gler.find(ui, w.id))
			got := [4]f32{r.x, r.y, r.w, r.h}
			ok := true
			for k in 0 ..< 4 do if math.abs(got[k] - w.r[k]) > 0.6 do ok = false
			testing.expectf(t, ok, "%s %s: got %v, want %v", c.name, w.id, got, w.r)
		}
		gler.destroy(ui)
	}
}

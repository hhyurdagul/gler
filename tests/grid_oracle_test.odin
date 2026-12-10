package skald_tests

import "core:fmt"
import "core:math"
import "core:testing"
import sk "../skald"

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
		root := sk.mount(ui, sk.col(id = "root"))
		g := sk.add(ui, root, sk.col(id = "g"))
		for k in 1 ..= c.n do sk.add(ui, g, sk.col(id = fmt.tprintf("c%d", k)))
		sk.update(ui)
		testing.expectf(t, len(sk.style_errors(ui)) == 0, "%s: %v", c.name, sk.style_errors(ui))
		for w in c.want {
			r := sk.rect(ui, sk.find(ui, w.id))
			got := [4]f32{r.x, r.y, r.w, r.h}
			ok := true
			for k in 0 ..< 4 do if math.abs(got[k] - w.r[k]) > 0.6 do ok = false
			testing.expectf(t, ok, "%s %s: got %v, want %v", c.name, w.id, got, w.r)
		}
		sk.destroy(ui)
	}
}

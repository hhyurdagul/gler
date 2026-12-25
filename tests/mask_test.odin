package gler_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "../gler"
import raster "../gler/raster"

// clip-path shapes and mask layers against Chromium 158: pixels away from
// anti-aliased edges, and hit testing (clip-path clips the pointer, masks do
// not). Cells:
// m0: clip-path: circle(40%)
// m1: clip-path: inset(8px 12px round 10px)
// m2: clip-path: polygon(50% 0, 100% 100%, 0 100%)
// m3: clip-path: ellipse(40px 20px at 40% 60%)
// m4: clip-path: path(evenodd, 'M10 5 H90 V55 H10 Z M30 15 H70 V45 H30 Z')
// m5: clip-path: path('M10 50 A40 30 0 0 1 90 50 Q50 70 10 50 Z')
// m6: clip-path: padding-box; border: 6px solid #333333; border-radius: 16px
// m7: clip-path: rect(5px auto 50px 20px round 4px)
// m8: mask-image: linear-gradient(black, transparent)
// m9: mask: radial-gradient(circle, #000 45%, transparent 50%) 0 0 / 20px 20px
// m10: mask: linear-gradient(white, black) luminance
// m11: mask-image: linear-gradient(to right, black, transparent), radial-gradient(circle, black 40%, transparent 41%); mask-composite: intersect
// m12: mask-image: linear-gradient(to right, black, transparent), radial-gradient(circle, black 40%, transparent 41%); mask-composite: subtract
// m13: mask-image: linear-gradient(to right, black, transparent), radial-gradient(circle, black 40%, transparent 41%); mask-composite: exclude
// m14: clip-path: circle(30px at 30px 30px); mask-image: linear-gradient(to right, black, transparent)
// m15: clip-path: xywh(10px 10px 50% 40px round 50%); transform: rotate(10deg)
@(private = "file")
MASK_CSS :: `
	#root { width: 720px; height: 460px; background: #ffffff }
	.cell { position: absolute; width: 160px; height: 100px }
	.box { position: absolute; left: 30px; top: 20px; width: 100px; height: 60px; box-sizing: border-box; background: linear-gradient(to right, #e03020, #30c060, #2050e0); border-radius: 10px }
	.kid { position: absolute; left: 20px; top: 15px; width: 40px; height: 30px; background: #ffd040 }
	#m0 .box { clip-path: circle(40%) }
	#m0 { left: 10px; top: 10px }
	#m1 .box { clip-path: inset(8px 12px round 10px) }
	#m1 { left: 190px; top: 10px }
	#m2 .box { clip-path: polygon(50% 0, 100% 100%, 0 100%) }
	#m2 { left: 370px; top: 10px }
	#m3 .box { clip-path: ellipse(40px 20px at 40% 60%) }
	#m3 { left: 550px; top: 10px }
	#m4 .box { clip-path: path(evenodd, 'M10 5 H90 V55 H10 Z M30 15 H70 V45 H30 Z') }
	#m4 { left: 10px; top: 120px }
	#m5 .box { clip-path: path('M10 50 A40 30 0 0 1 90 50 Q50 70 10 50 Z') }
	#m5 { left: 190px; top: 120px }
	#m6 .box { clip-path: padding-box; border: 6px solid #333333; border-radius: 16px }
	#m6 { left: 370px; top: 120px }
	#m7 .box { clip-path: rect(5px auto 50px 20px round 4px) }
	#m7 { left: 550px; top: 120px }
	#m8 .box { mask-image: linear-gradient(black, transparent) }
	#m8 { left: 10px; top: 230px }
	#m9 .box { mask: radial-gradient(circle, #000 45%, transparent 50%) 0 0 / 20px 20px }
	#m9 { left: 190px; top: 230px }
	#m10 .box { mask: linear-gradient(white, black) luminance }
	#m10 { left: 370px; top: 230px }
	#m11 .box { mask-image: linear-gradient(to right, black, transparent), radial-gradient(circle, black 40%, transparent 41%); mask-composite: intersect }
	#m11 { left: 550px; top: 230px }
	#m12 .box { mask-image: linear-gradient(to right, black, transparent), radial-gradient(circle, black 40%, transparent 41%); mask-composite: subtract }
	#m12 { left: 10px; top: 340px }
	#m13 .box { mask-image: linear-gradient(to right, black, transparent), radial-gradient(circle, black 40%, transparent 41%); mask-composite: exclude }
	#m13 { left: 190px; top: 340px }
	#m14 .box { clip-path: circle(30px at 30px 30px); mask-image: linear-gradient(to right, black, transparent) }
	#m14 { left: 370px; top: 340px }
	#m15 .box { clip-path: xywh(10px 10px 50% 40px round 50%); transform: rotate(10deg) }
	#m15 { left: 550px; top: 340px }
`

@(private = "file")
mask_scene :: proc() -> ^gler.UI {
	ui := new_ui(MASK_CSS, {720, 460})
	gler.mount(ui, gler.col(id = "root", children = {
		gler.col(id = "m0", class = "cell", children = {gler.col(id = "b0", class = "box", children = {gler.col(id = "k0", class = "kid")})}),
		gler.col(id = "m1", class = "cell", children = {gler.col(id = "b1", class = "box", children = {gler.col(id = "k1", class = "kid")})}),
		gler.col(id = "m2", class = "cell", children = {gler.col(id = "b2", class = "box", children = {gler.col(id = "k2", class = "kid")})}),
		gler.col(id = "m3", class = "cell", children = {gler.col(id = "b3", class = "box", children = {gler.col(id = "k3", class = "kid")})}),
		gler.col(id = "m4", class = "cell", children = {gler.col(id = "b4", class = "box", children = {gler.col(id = "k4", class = "kid")})}),
		gler.col(id = "m5", class = "cell", children = {gler.col(id = "b5", class = "box", children = {gler.col(id = "k5", class = "kid")})}),
		gler.col(id = "m6", class = "cell", children = {gler.col(id = "b6", class = "box", children = {gler.col(id = "k6", class = "kid")})}),
		gler.col(id = "m7", class = "cell", children = {gler.col(id = "b7", class = "box", children = {gler.col(id = "k7", class = "kid")})}),
		gler.col(id = "m8", class = "cell", children = {gler.col(id = "b8", class = "box", children = {gler.col(id = "k8", class = "kid")})}),
		gler.col(id = "m9", class = "cell", children = {gler.col(id = "b9", class = "box", children = {gler.col(id = "k9", class = "kid")})}),
		gler.col(id = "m10", class = "cell", children = {gler.col(id = "b10", class = "box", children = {gler.col(id = "k10", class = "kid")})}),
		gler.col(id = "m11", class = "cell", children = {gler.col(id = "b11", class = "box", children = {gler.col(id = "k11", class = "kid")})}),
		gler.col(id = "m12", class = "cell", children = {gler.col(id = "b12", class = "box", children = {gler.col(id = "k12", class = "kid")})}),
		gler.col(id = "m13", class = "cell", children = {gler.col(id = "b13", class = "box", children = {gler.col(id = "k13", class = "kid")})}),
		gler.col(id = "m14", class = "cell", children = {gler.col(id = "b14", class = "box", children = {gler.col(id = "k14", class = "kid")})}),
		gler.col(id = "m15", class = "cell", children = {gler.col(id = "b15", class = "box", children = {gler.col(id = "k15", class = "kid")})}),
	}))
	gler.update(ui)
	return ui
}

@(test)
masks_match_chromium :: proc(t: ^testing.T) {
	ui := mask_scene()
	defer gler.destroy(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	canvas := gler.render(ui)
	defer raster.destroy_canvas(&canvas)
	Sample :: struct {
		x, y: int,
		want: [3]u8,
	}
	samples := [?]Sample {
		{44, 34, {255, 255, 255}}, // m0
		{44, 58, {255, 255, 255}}, // m0
		{72, 34, {109, 141, 73}}, // m0
		{65, 52, {255, 208, 64}}, // m0
		{65, 70, {255, 208, 64}}, // m0
		{224, 34, {255, 255, 255}}, // m1
		{224, 46, {255, 255, 255}}, // m1
		{238, 40, {159, 101, 55}}, // m1
		{252, 52, {255, 208, 64}}, // m1
		{273, 64, {255, 208, 64}}, // m1
		{404, 34, {255, 255, 255}}, // m2
		{481, 46, {255, 255, 255}}, // m2
		{446, 40, {60, 181, 91}}, // m2
		{453, 64, {255, 208, 64}}, // m2
		{453, 76, {47, 185, 105}}, // m2
		{584, 34, {255, 255, 255}}, // m3
		{598, 46, {255, 255, 255}}, // m3
		{598, 52, {159, 101, 55}}, // m3
		{584, 64, {208, 61, 37}}, // m3
		{626, 70, {255, 208, 64}}, // m3
		{44, 144, {255, 255, 255}}, // m4
		{93, 168, {255, 255, 255}}, // m4
		{51, 150, {184, 81, 47}}, // m4
		{121, 162, {38, 122, 177}}, // m4
		{65, 186, {135, 122, 65}}, // m4
		{224, 144, {255, 255, 255}}, // m5
		{266, 156, {255, 255, 255}}, // m5
		{266, 162, {255, 208, 64}}, // m5
		{287, 174, {43, 153, 141}}, // m5
		{259, 186, {85, 162, 83}}, // m5
		{404, 144, {255, 255, 255}}, // m6
		{495, 150, {255, 255, 255}}, // m6
		{411, 150, {202, 66, 40}}, // m6
		{453, 162, {255, 208, 64}}, // m6
		{418, 180, {174, 88, 50}}, // m6
		{584, 144, {255, 255, 255}}, // m7
		{591, 180, {255, 255, 255}}, // m7
		{605, 150, {135, 122, 65}}, // m7
		{626, 162, {255, 208, 64}}, // m7
		{661, 174, {38, 122, 177}}, // m7
		{44, 254, {212, 75, 53}}, // m8
		{135, 266, {95, 136, 225}}, // m8
		{44, 290, {240, 192, 184}}, // m8
		{224, 254, {255, 255, 255}}, // m9
		{259, 278, {255, 255, 255}}, // m9
		{231, 260, {184, 81, 47}}, // m9
		{266, 278, {255, 208, 64}}, // m9
		{266, 296, {60, 182, 91}}, // m9
		{404, 254, {212, 75, 54}}, // m10
		{495, 266, {95, 136, 225}}, // m10
		{404, 290, {240, 192, 185}}, // m10
		{584, 254, {255, 255, 255}}, // m11
		{591, 278, {255, 255, 255}}, // m11
		{619, 260, {152, 199, 151}}, // m11
		{626, 272, {255, 230, 153}}, // m11
		{633, 284, {255, 233, 166}}, // m11
		{79, 370, {255, 255, 255}}, // m12
		{93, 388, {255, 255, 255}}, // m12
		{44, 364, {210, 68, 46}}, // m12
		{65, 376, {255, 220, 113}}, // m12
		{44, 400, {210, 69, 46}}, // m12
		{224, 364, {210, 68, 46}}, // m13
		{308, 376, {230, 238, 248}}, // m13
		{224, 400, {210, 69, 46}}, // m13
		{404, 364, {255, 255, 255}}, // m14
		{474, 388, {255, 255, 255}}, // m14
		{418, 364, {177, 129, 92}}, // m14
		{425, 382, {255, 220, 113}}, // m14
		{453, 394, {255, 233, 166}}, // m14
		{584, 364, {255, 255, 255}}, // m15
		{668, 388, {255, 255, 255}}, // m15
		{619, 370, {97, 153, 79}}, // m15
		{619, 382, {255, 208, 64}}, // m15
		{605, 394, {255, 208, 64}}, // m15
	}
	for s in samples {
		got := raster.pixel(&canvas, s.x, s.y)
		for c in 0 ..< 3 do testing.expectf(t, abs(int(got[c]) - int(s.want[c])) <= 3, "pixel (%d, %d): got %v, want %v", s.x, s.y, got.rgb, s.want)
	}
}

@(test)
clip_path_clips_hits :: proc(t: ^testing.T) {
	ui := mask_scene()
	defer gler.destroy(ui)
	Probe :: struct {
		p:  [2]f32,
		id: string,
	}
	probes := [?]Probe {
		{{43, 33}, "m0"},
		{{137, 87}, "m0"},
		{{90, 32}, "b0"},
		{{90, 88}, "b0"},
		{{223, 33}, "m1"},
		{{317, 87}, "m1"},
		{{260, 60}, "k1"},
		{{290, 40}, "b1"},
		{{403, 33}, "m2"},
		{{405, 60}, "m2"},
		{{497, 87}, "b2"},
		{{450, 32}, "b2"},
		{{583, 33}, "m3"},
		{{677, 87}, "m3"},
		{{585, 60}, "b3"},
		{{620, 60}, "k3"},
		{{43, 143}, "m4"},
		{{137, 197}, "m4"},
		{{110, 150}, "b4"},
		{{65, 160}, "k4"},
		{{223, 143}, "m5"},
		{{317, 197}, "m5"},
		{{270, 198}, "b5"},
		{{260, 170}, "k5"},
		{{403, 143}, "m6"},
		{{497, 197}, "m6"},
		{{440, 170}, "k6"},
		{{470, 150}, "b6"},
		{{583, 143}, "m7"},
		{{677, 197}, "m7"},
		{{675, 170}, "b7"},
		{{620, 170}, "k7"},
		{{43, 253}, "b8"},
		{{137, 307}, "b8"},
		{{223, 253}, "b9"},
		{{317, 307}, "b9"},
		{{403, 253}, "b10"},
		{{497, 307}, "b10"},
		{{583, 253}, "b11"},
		{{677, 307}, "b11"},
		{{43, 363}, "b12"},
		{{137, 417}, "b12"},
		{{223, 363}, "b13"},
		{{317, 417}, "b13"},
		{{403, 363}, "m14"},
		{{497, 417}, "m14"},
		{{405, 390}, "b14"},
		{{440, 390}, "k14"},
		{{583, 363}, "m15"},
		{{677, 417}, "m15"},
		{{620, 390}, "k15"},
		{{605, 380}, "k15"},
	}
	for pr in probes {
		n, ok := gler.node_at(ui, pr.p)
		got := gler.node_id(ui, n) if ok else ""
		testing.expectf(t, got == pr.id, "hit at %v: got %q, want %q", pr.p, got, pr.id)
	}
}

@(test)
clip_path_and_mask_errors :: proc(t: ^testing.T) {
	bad := [?]string {
		"clip-path: url(#c)",
		"clip-path: star(10px)",
		"clip-path: polygon(0 0, 10px 10px)",
		"clip-path: circle(10px) ellipse(5px 5px)",
		"clip-path: path('M 10 10 X 5')",
		"clip-path: inset(1px 2px 3px 4px 5px)",
		"mask-mode: shiny",
		"mask-composite: add add",
		"mask: linear-gradient(red, blue) shiny",
	}
	for decl in bad {
		ui := new_ui(strings.concatenate({"#a { ", decl, " }"}, context.temp_allocator))
		testing.expectf(t, len(gler.style_errors(ui)) == 1, "%s: expected one error, got %v", decl, gler.style_errors(ui))
		gler.destroy(ui)
	}
}

// path() data follows the SVG grammar: after Z a number is an error (a new
// subpath starts with a command), reported like any bad value. It used to
// spin forever, so a hang here is the failure.
@(test)
clip_path_numbers_after_close_are_an_error :: proc(t: ^testing.T) {
	bad := [?]string {
		"M0 0 L10 0 L10 10 Z 5 5",
		"M0 0 L10 0 L10 10 z 5 5",
		"M0 0 L10 0 L10 10 Z, 5",
		"M2 2h2.2v12H2z 14 2v12L5 8z",
		"M4 2h5v18H4z M13 2h2.2v12H2z M14 2v12L5 8z5v18h-5z",
		"M1.5 2h2.6v12.5H1.5z M6 2h2.6v12.5H6z 11.2V12.8H3.5L10 4. M10.2 2.7l2.5-.7 3 11.9-2.5.7z",
	}
	for d in bad {
		ui := new_ui(strings.concatenate({`#a { clip-path: path("`, d, `") }`}, context.temp_allocator))
		errs := gler.style_errors(ui)
		testing.expectf(t, len(errs) == 1 && strings.contains(errs[0].message, "number after 'Z'"), "%s: %v", d, errs)
		gler.destroy(ui)
	}
	good := [?]string {
		"M0 0 L10 0 L10 10 Z M5 5 L6 6 Z",
		"M1 3.2V4.8H2.8L9.3 12.8H11V11.2H10L3.5 3.2Z M1 11.2V12.8H3.5L10 4.8H11V3.2H9.3L2.8 11.2Z M11 1L15 4L11 7Z",
		"M0 0 L10 0 10 10 Zz Z",
	}
	for d in good {
		ui := new_ui(strings.concatenate({`#a { clip-path: path("`, d, `") }`}, context.temp_allocator))
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%s: %v", d, gler.style_errors(ui))
		gler.destroy(ui)
	}
}

// A plain box cut by a polygon paints as the polygon in the box's color,
// keeping the box's opacity (paint folds the group away); a box whose
// shape reaches past it, or with a border, keeps the group.
@(test)
mask_clip_path_icon_keeps_opacity :: proc(t: ^testing.T) {
	ui := new_ui(`
		#root { padding: 10px; gap: 10px; background: #000 }
		.icon { width: 40px; height: 40px; flex-shrink: 0; background: #ff0000; opacity: 0.5; clip-path: polygon(0 0, 100% 0, 0 100%) }
		.wide { width: 40px; height: 40px; flex-shrink: 0; background: #00ff00; border: 2px solid #0000ff; clip-path: polygon(0 0, 100% 0, 0 100%) }
	`, {100, 120})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.col(class = "icon", id = "a"), gler.col(class = "wide", id = "b")}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	a := gler.rect(ui, gler.find(ui, "a"))
	in_a := raster.pixel(&c, int(a.x + 5), int(a.y + 5))
	testing.expectf(t, abs(int(in_a[0]) - 128) <= 2 && in_a[1] == 0 && in_a[2] == 0, "inside the shape: half red over black, got %v", in_a)
	out_a := raster.pixel(&c, int(a.x + a.w - 5), int(a.y + a.h - 5))
	testing.expect_value(t, out_a, [4]u8{0, 0, 0, 255})
	b := gler.rect(ui, gler.find(ui, "b"))
	testing.expect_value(t, raster.pixel(&c, int(b.x + 1), int(b.y + 10)), [4]u8{0, 0, 255, 255}) // its border, inside the shape
	testing.expect_value(t, raster.pixel(&c, int(b.x + b.w - 5), int(b.y + b.h - 5)), [4]u8{0, 0, 0, 255})
}

// The mask shorthand takes its keywords as the grammar places them: not
// between the parts of a position, and no scroll/fixed.
@(test)
mask_shorthand_rejects_stitched_and_foreign_keywords :: proc(t: ^testing.T) {
	bad := []string {
		"mask: linear-gradient(black, transparent) 10px alpha 20px",
		"mask: linear-gradient(black, transparent) scroll",
		"mask: linear-gradient(black, transparent) fixed",
		"mask: linear-gradient(black, transparent) alpha luminance",
		"mask: linear-gradient(black, transparent) add exclude",
		"mask: linear-gradient(black, transparent) red",
	}
	for decl in bad {
		ui := new_ui(fmt.tprintf("#x {{ %s }}", decl))
		testing.expectf(t, len(gler.style_errors(ui)) == 1, "%s should fail once, got %v", decl, gler.style_errors(ui))
		gler.destroy(ui)
	}
	good := []string {
		"mask: luminance linear-gradient(black, transparent) exclude no-clip",
		"mask: linear-gradient(black, transparent) 10px 20px / 30px padding-box content-box alpha",
		"mask: linear-gradient(black, transparent) repeat-x subtract, none",
		"mask: no-clip border-box url(a.png)",
	}
	for decl in good {
		ui := new_ui(fmt.tprintf("#x {{ %s }}", decl))
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%s: %v", decl, gler.style_errors(ui))
		gler.destroy(ui)
	}
}

// closest-side measures to the side lines even when the center lies outside
// the box: nothing of the box shows (the circle only touches the edge), and
// no negative radius reaches the painter.
@(test)
clip_path_closest_side_with_the_center_outside :: proc(t: ^testing.T) {
	for shape in ([]string{"circle(closest-side at 50% -20px)", "ellipse(closest-side closest-side at -30px 50%)", "circle(farthest-side at 50% -20px)"}) {
		ui := new_ui(fmt.tprintf("#a {{ width: 100px; height: 100px; background: #ff0000; clip-path: %s }}", shape), {200, 200})
		gler.mount(ui, gler.col(children = {gler.col(id = "a")}))
		gler.update(ui)
		c := gler.render(ui)
		r := gler.rect(ui, gler.find(ui, "a"))
		lit := 0
		for y in int(r.y) ..< int(r.y + r.h) do for x in int(r.x) ..< int(r.x + r.w) {
			if c.pixels[y * c.w + x][0] == 255 && c.pixels[y * c.w + x][1] == 0 do lit += 1
		}
		if shape[:6] == "circle" && shape[7:10] == "far" {
			testing.expectf(t, lit > 0, "%s: the farthest-side circle shows", shape)
		} else {
			testing.expectf(t, lit == 0, "%s: %d red pixels show", shape, lit)
		}
		raster.destroy_canvas(&c)
		gler.destroy(ui)
	}
}

// A clip-path whose contours overlap leaves no seam inside: two squares in
// one nonzero path, and a polygon crossing itself (a five-pointed star,
// nonzero: its middle is inside twice), are the fill at every pixel more
// than a px from their outline, on the CPU and the GPU alike.
@(test)
clip_path_overlapping_contours_have_no_seams :: proc(t: ^testing.T) {
	ui := new_ui(`
		:root { background: #ffffff }
		#root { padding: 0; flex-direction: row }
		#squares { width: 100px; height: 100px; background: #203080; clip-path: path('M10 10 H60 V60 H10 Z M35.5 35.5 H90 V90 H35.5 Z') }
		#star { width: 100px; height: 100px; background: #203080; clip-path: polygon(nonzero, 50% 2%, 79% 90%, 3% 35%, 97% 35%, 21% 90%) }
	`, {200, 100})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.col(id = "squares"), gler.col(id = "star")}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	FILL :: [4]u8{0x20, 0x30, 0x80, 255}
	// The squares' union, a px in from its outline.
	in_squares :: proc(x, y: int) -> bool {
		a := x >= 11 && x < 59 && y >= 11 && y < 59
		b := x >= 37 && x < 89 && y >= 37 && y < 89
		return a || b || (x >= 11 && x < 89 && y >= 37 && y < 59 && x < 59) || (y >= 11 && y < 89 && x >= 37 && x < 59 && y < 59)
	}
	for y in 0 ..< 100 do for x in 0 ..< 100 do if in_squares(x, y) {
		p := raster.pixel(&c, x, y)
		if p != FILL do testing.expectf(t, false, "squares: seam at %d,%d: %v", x, y, p)
	}
	// The star's pentagon (inside twice) and around its center.
	for y in 42 ..< 62 do for x in 135 ..< 165 {
		p := raster.pixel(&c, x, y)
		if p != FILL do testing.expectf(t, false, "star: seam at %d,%d: %v", x, y, p)
	}
	gpu_matches_cpu(t, ui)
}

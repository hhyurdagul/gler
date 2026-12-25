package gler_tests

import "core:strings"
import "core:testing"
import "../gler"
import raster "../gler/raster"

// One scene checked against Chromium 158 (pixels and elementFromPoint):
// group opacity, nested contexts, transformed / relative / will-change boxes
// stacking over later flow, a negative z-index child under its parent's
// box, mix-blend-mode with and without isolation, every blend mode, and an
// invisible (opacity 0) box that still hits.
@(private = "file")
STACKING_CSS :: `
#root { width: 720px; height: 600px; background: #ffffff }
.cell { position: absolute; width: 160px; height: 120px }
#c0 { left: 10px; top: 10px } #c1 { left: 190px; top: 10px } #c2 { left: 370px; top: 10px } #c3 { left: 550px; top: 10px }
#c4 { left: 10px; top: 150px } #c5 { left: 190px; top: 150px } #c6 { left: 370px; top: 150px } #c7 { left: 550px; top: 150px }
#g0 { opacity: 0.5; width: 150px; height: 110px }
#a0 { width: 80px; height: 80px; background: #ff0000 }
#b0 { position: absolute; left: 40px; top: 30px; width: 80px; height: 80px; background: #0000ff }
#p1 { position: relative; z-index: 1; width: 100px; height: 100px; background: #ffcc00 }
#k1 { position: absolute; z-index: 100; left: 30px; top: 30px; width: 60px; height: 60px; background: #ff0000 }
#s1 { position: absolute; z-index: 2; left: 50px; top: 50px; width: 90px; height: 50px; background: #0000ff }
#t2 { width: 80px; height: 50px; background: #ff0000; transform: translate(20px, 20px) }
#n2 { width: 80px; height: 50px; background: #0000ff }
#r3 { position: relative; top: 20px; left: 20px; width: 80px; height: 50px; background: #ff0000 }
#n3 { width: 80px; height: 50px; background: #0000ff }
#p4 { width: 120px; height: 90px; background: rgba(0, 255, 0, 0.5) }
#k4 { z-index: -1; position: relative; left: 40px; top: 20px; width: 60px; height: 60px; background: #ff0000 }
#c5 { background: linear-gradient(to right, #ff0000, #00ff00, #0000ff) }
#m5 { position: absolute; left: 20px; top: 20px; width: 110px; height: 70px; background: rgba(255, 200, 0, 0.8); mix-blend-mode: multiply }
#c6 { background: linear-gradient(to right, #ff0000, #00ff00, #0000ff) }
#i6 { isolation: isolate; width: 160px; height: 120px }
#m6 { position: absolute; left: 20px; top: 20px; width: 110px; height: 70px; background: rgba(255, 200, 0, 0.8); mix-blend-mode: multiply }
#w7 { will-change: opacity; width: 80px; height: 50px; background: #ff0000; position: relative; top: 0 }
#v7 { width: 80px; height: 50px; margin-top: -25px; margin-left: 30px; background: #0000ff }
#z7 { position: absolute; left: 100px; top: 70px; width: 50px; height: 40px; opacity: 0; background: #000000 }
.bm { position: absolute; width: 40px; height: 60px; background: linear-gradient(to bottom, #ff6040, #2080ff 50%, #ffffff) }
.bs { position: absolute; left: 0; top: 10px; width: 40px; height: 40px; background: rgba(60, 200, 120, 0.85) }
.bs2 { position: absolute; left: 10px; top: 25px; width: 20px; height: 30px; background: rgba(230, 40, 160, 0.7) }
#bm0 { left: 10px; top: 300px }
#bs0 { mix-blend-mode: normal }
#bt0 { mix-blend-mode: normal }
#bm1 { left: 58px; top: 300px }
#bs1 { mix-blend-mode: multiply }
#bt1 { mix-blend-mode: multiply }
#bm2 { left: 106px; top: 300px }
#bs2 { mix-blend-mode: screen }
#bt2 { mix-blend-mode: screen }
#bm3 { left: 154px; top: 300px }
#bs3 { mix-blend-mode: overlay }
#bt3 { mix-blend-mode: overlay }
#bm4 { left: 202px; top: 300px }
#bs4 { mix-blend-mode: darken }
#bt4 { mix-blend-mode: darken }
#bm5 { left: 250px; top: 300px }
#bs5 { mix-blend-mode: lighten }
#bt5 { mix-blend-mode: lighten }
#bm6 { left: 298px; top: 300px }
#bs6 { mix-blend-mode: color-dodge }
#bt6 { mix-blend-mode: color-dodge }
#bm7 { left: 346px; top: 300px }
#bs7 { mix-blend-mode: color-burn }
#bt7 { mix-blend-mode: color-burn }
#bm8 { left: 394px; top: 300px }
#bs8 { mix-blend-mode: hard-light }
#bt8 { mix-blend-mode: hard-light }
#bm9 { left: 10px; top: 380px }
#bs9 { mix-blend-mode: soft-light }
#bt9 { mix-blend-mode: soft-light }
#bm10 { left: 58px; top: 380px }
#bs10 { mix-blend-mode: difference }
#bt10 { mix-blend-mode: difference }
#bm11 { left: 106px; top: 380px }
#bs11 { mix-blend-mode: exclusion }
#bt11 { mix-blend-mode: exclusion }
#bm12 { left: 154px; top: 380px }
#bs12 { mix-blend-mode: hue }
#bt12 { mix-blend-mode: hue }
#bm13 { left: 202px; top: 380px }
#bs13 { mix-blend-mode: saturation }
#bt13 { mix-blend-mode: saturation }
#bm14 { left: 250px; top: 380px }
#bs14 { mix-blend-mode: color }
#bt14 { mix-blend-mode: color }
#bm15 { left: 298px; top: 380px }
#bs15 { mix-blend-mode: luminosity }
#bt15 { mix-blend-mode: luminosity }
#bm16 { left: 346px; top: 380px }
#bs16 { mix-blend-mode: plus-lighter }
#bt16 { mix-blend-mode: plus-lighter }
`

@(test)
stacking_matches_chromium :: proc(t: ^testing.T) {
	ui := new_ui(STACKING_CSS, {720, 600})
	defer gler.destroy(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	gler.mount(ui, gler.col(id = "root", class = "", children = {
		gler.col(id = "c0", class = "cell", children = {
			gler.col(id = "g0", class = "", children = {
				gler.col(id = "a0", class = ""),
				gler.col(id = "b0", class = ""),
			}),
		}),
		gler.col(id = "c1", class = "cell", children = {
			gler.col(id = "p1", class = "", children = {
				gler.col(id = "k1", class = ""),
			}),
			gler.col(id = "s1", class = ""),
		}),
		gler.col(id = "c2", class = "cell", children = {
			gler.col(id = "t2", class = ""),
			gler.col(id = "n2", class = ""),
		}),
		gler.col(id = "c3", class = "cell", children = {
			gler.col(id = "r3", class = ""),
			gler.col(id = "n3", class = ""),
		}),
		gler.col(id = "c4", class = "cell", children = {
			gler.col(id = "p4", class = "", children = {
				gler.col(id = "k4", class = ""),
			}),
		}),
		gler.col(id = "c5", class = "cell", children = {
			gler.col(id = "m5", class = ""),
		}),
		gler.col(id = "c6", class = "cell", children = {
			gler.col(id = "i6", class = "", children = {
				gler.col(id = "m6", class = ""),
			}),
		}),
		gler.col(id = "c7", class = "cell", children = {
			gler.col(id = "w7", class = ""),
			gler.col(id = "v7", class = ""),
			gler.col(id = "z7", class = ""),
		}),
		gler.col(id = "bm0", class = "bm", children = {
			gler.col(id = "bs0", class = "bs"),
			gler.col(id = "bt0", class = "bs2"),
		}),
		gler.col(id = "bm1", class = "bm", children = {
			gler.col(id = "bs1", class = "bs"),
			gler.col(id = "bt1", class = "bs2"),
		}),
		gler.col(id = "bm2", class = "bm", children = {
			gler.col(id = "bs2", class = "bs"),
			gler.col(id = "bt2", class = "bs2"),
		}),
		gler.col(id = "bm3", class = "bm", children = {
			gler.col(id = "bs3", class = "bs"),
			gler.col(id = "bt3", class = "bs2"),
		}),
		gler.col(id = "bm4", class = "bm", children = {
			gler.col(id = "bs4", class = "bs"),
			gler.col(id = "bt4", class = "bs2"),
		}),
		gler.col(id = "bm5", class = "bm", children = {
			gler.col(id = "bs5", class = "bs"),
			gler.col(id = "bt5", class = "bs2"),
		}),
		gler.col(id = "bm6", class = "bm", children = {
			gler.col(id = "bs6", class = "bs"),
			gler.col(id = "bt6", class = "bs2"),
		}),
		gler.col(id = "bm7", class = "bm", children = {
			gler.col(id = "bs7", class = "bs"),
			gler.col(id = "bt7", class = "bs2"),
		}),
		gler.col(id = "bm8", class = "bm", children = {
			gler.col(id = "bs8", class = "bs"),
			gler.col(id = "bt8", class = "bs2"),
		}),
		gler.col(id = "bm9", class = "bm", children = {
			gler.col(id = "bs9", class = "bs"),
			gler.col(id = "bt9", class = "bs2"),
		}),
		gler.col(id = "bm10", class = "bm", children = {
			gler.col(id = "bs10", class = "bs"),
			gler.col(id = "bt10", class = "bs2"),
		}),
		gler.col(id = "bm11", class = "bm", children = {
			gler.col(id = "bs11", class = "bs"),
			gler.col(id = "bt11", class = "bs2"),
		}),
		gler.col(id = "bm12", class = "bm", children = {
			gler.col(id = "bs12", class = "bs"),
			gler.col(id = "bt12", class = "bs2"),
		}),
		gler.col(id = "bm13", class = "bm", children = {
			gler.col(id = "bs13", class = "bs"),
			gler.col(id = "bt13", class = "bs2"),
		}),
		gler.col(id = "bm14", class = "bm", children = {
			gler.col(id = "bs14", class = "bs"),
			gler.col(id = "bt14", class = "bs2"),
		}),
		gler.col(id = "bm15", class = "bm", children = {
			gler.col(id = "bs15", class = "bs"),
			gler.col(id = "bt15", class = "bs2"),
		}),
		gler.col(id = "bm16", class = "bm", children = {
			gler.col(id = "bs16", class = "bs"),
			gler.col(id = "bt16", class = "bs2"),
		}),
	}))
	Hit :: struct {
		pos: [2]f32,
		id:  string,
	}
	for h in ([]Hit{{{60, 60}, "b0"}, {{100, 90}, "b0"}, {{250, 90}, "s1"}, {{222, 52}, "k1"}, {{400, 60}, "t2"}, {{410, 80}, "n2"}, {{395, 105}, "n2"}, {{580, 60}, "r3"}, {{590, 80}, "n3"}, {{60, 180}, "p4"}, {{90, 200}, "p4"}, {{250, 190}, "m5"}, {{420, 190}, "m6"}, {{600, 160}, "w7"}, {{620, 182}, "w7"}, {{670, 240}, "z7"}, {{570, 240}, "c7"}}) {
		n, ok := gler.node_at(ui, h.pos)
		testing.expectf(t, ok && gler.node_id(ui, n) == h.id, "at %v: %v, want %v", h.pos, gler.node_id(ui, n), h.id)
	}
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	for p in ([][5]int{{15, 15, 255, 127, 127}, {15, 45, 255, 127, 127}, {15, 70, 255, 127, 127}, {15, 95, 255, 255, 255}, {15, 115, 255, 255, 255}, {40, 15, 255, 127, 127}, {40, 45, 255, 127, 127}, {40, 70, 255, 127, 127}, {40, 95, 255, 255, 255}, {40, 115, 255, 255, 255}, {65, 15, 255, 127, 127}, {65, 45, 127, 127, 255}, {65, 70, 127, 127, 255}, {65, 95, 127, 127, 255}, {65, 115, 127, 127, 255}, {85, 15, 255, 127, 127}, {85, 45, 127, 127, 255}, {85, 70, 127, 127, 255}, {85, 95, 127, 127, 255}, {85, 115, 127, 127, 255}, {110, 15, 255, 255, 255}, {110, 45, 127, 127, 255}, {110, 70, 127, 127, 255}, {110, 95, 127, 127, 255}, {110, 115, 127, 127, 255}, {135, 15, 255, 255, 255}, {135, 45, 255, 255, 255}, {135, 70, 255, 255, 255}, {135, 95, 255, 255, 255}, {135, 115, 255, 255, 255}, {195, 15, 255, 204, 0}, {195, 45, 255, 204, 0}, {195, 70, 255, 204, 0}, {195, 95, 255, 204, 0}, {195, 115, 255, 255, 255}, {220, 15, 255, 204, 0}, {220, 45, 255, 0, 0}, {220, 70, 255, 0, 0}, {220, 95, 255, 0, 0}, {220, 115, 255, 255, 255}, {245, 15, 255, 204, 0}, {245, 45, 255, 0, 0}, {245, 70, 0, 0, 255}, {245, 95, 0, 0, 255}, {245, 115, 255, 255, 255}, {265, 15, 255, 204, 0}, {265, 45, 255, 0, 0}, {265, 70, 0, 0, 255}, {265, 95, 0, 0, 255}, {265, 115, 255, 255, 255}, {290, 15, 255, 255, 255}, {290, 45, 255, 255, 255}, {290, 70, 0, 0, 255}, {290, 95, 0, 0, 255}, {290, 115, 255, 255, 255}, {315, 15, 255, 255, 255}, {315, 45, 255, 255, 255}, {315, 70, 0, 0, 255}, {315, 95, 0, 0, 255}, {315, 115, 255, 255, 255}, {375, 15, 255, 255, 255}, {375, 45, 255, 255, 255}, {375, 70, 0, 0, 255}, {375, 95, 0, 0, 255}, {375, 115, 255, 255, 255}, {400, 15, 255, 255, 255}, {400, 45, 255, 0, 0}, {400, 70, 255, 0, 0}, {400, 95, 0, 0, 255}, {400, 115, 255, 255, 255}, {425, 15, 255, 255, 255}, {425, 45, 255, 0, 0}, {425, 70, 255, 0, 0}, {425, 95, 0, 0, 255}, {425, 115, 255, 255, 255}, {445, 15, 255, 255, 255}, {445, 45, 255, 0, 0}, {445, 70, 255, 0, 0}, {445, 95, 0, 0, 255}, {445, 115, 255, 255, 255}, {470, 15, 255, 255, 255}, {470, 45, 255, 255, 255}, {470, 70, 255, 255, 255}, {470, 95, 255, 255, 255}, {470, 115, 255, 255, 255}, {495, 15, 255, 255, 255}, {495, 45, 255, 255, 255}, {495, 70, 255, 255, 255}, {495, 95, 255, 255, 255}, {495, 115, 255, 255, 255}, {555, 15, 255, 255, 255}, {555, 45, 255, 255, 255}, {555, 70, 0, 0, 255}, {555, 95, 0, 0, 255}, {555, 115, 255, 255, 255}, {580, 15, 255, 255, 255}, {580, 45, 255, 0, 0}, {580, 70, 255, 0, 0}, {580, 95, 0, 0, 255}, {580, 115, 255, 255, 255}, {605, 15, 255, 255, 255}, {605, 45, 255, 0, 0}, {605, 70, 255, 0, 0}, {605, 95, 0, 0, 255}, {605, 115, 255, 255, 255}, {625, 15, 255, 255, 255}, {625, 45, 255, 0, 0}, {625, 70, 255, 0, 0}, {625, 95, 0, 0, 255}, {625, 115, 255, 255, 255}, {650, 15, 255, 255, 255}, {650, 45, 255, 255, 255}, {650, 70, 255, 255, 255}, {650, 95, 255, 255, 255}, {650, 115, 255, 255, 255}, {675, 15, 255, 255, 255}, {675, 45, 255, 255, 255}, {675, 70, 255, 255, 255}, {675, 95, 255, 255, 255}, {675, 115, 255, 255, 255}, {15, 155, 127, 255, 127}, {15, 185, 127, 255, 127}, {15, 210, 127, 255, 127}, {15, 235, 127, 255, 127}, {15, 255, 255, 255, 255}, {40, 155, 127, 255, 127}, {40, 185, 127, 255, 127}, {40, 210, 127, 255, 127}, {40, 235, 127, 255, 127}, {40, 255, 255, 255, 255}, {65, 155, 127, 255, 127}, {65, 185, 127, 255, 127}, {65, 210, 127, 255, 127}, {65, 235, 127, 255, 127}, {65, 255, 255, 255, 255}, {85, 155, 127, 255, 127}, {85, 185, 127, 255, 127}, {85, 210, 127, 255, 127}, {85, 235, 127, 255, 127}, {85, 255, 255, 255, 255}, {110, 155, 127, 255, 127}, {110, 185, 127, 255, 127}, {110, 210, 127, 255, 127}, {110, 235, 127, 255, 127}, {110, 255, 255, 255, 255}, {135, 155, 255, 255, 255}, {135, 185, 255, 255, 255}, {135, 210, 255, 255, 255}, {135, 235, 255, 255, 255}, {135, 255, 255, 255, 255}, {195, 155, 238, 18, 0}, {195, 185, 238, 18, 0}, {195, 210, 237, 17, 0}, {195, 235, 238, 18, 0}, {195, 255, 238, 18, 0}, {220, 155, 158, 97, 0}, {220, 185, 158, 80, 0}, {220, 210, 157, 80, 0}, {220, 235, 158, 80, 0}, {220, 255, 158, 97, 0}, {245, 155, 78, 177, 0}, {245, 185, 78, 146, 0}, {245, 210, 78, 146, 0}, {245, 235, 78, 146, 0}, {245, 255, 78, 177, 0}, {265, 155, 15, 241, 0}, {265, 185, 15, 199, 0}, {265, 210, 14, 199, 0}, {265, 235, 15, 199, 0}, {265, 255, 15, 241, 0}, {290, 155, 0, 190, 66}, {290, 185, 0, 157, 13}, {290, 210, 0, 156, 13}, {290, 235, 0, 157, 13}, {290, 255, 0, 190, 65}, {315, 155, 0, 110, 145}, {315, 185, 0, 91, 29}, {315, 210, 0, 91, 29}, {315, 235, 0, 91, 29}, {315, 255, 0, 110, 145}, {375, 155, 238, 18, 0}, {375, 185, 238, 18, 0}, {375, 210, 237, 17, 0}, {375, 235, 238, 18, 0}, {375, 255, 238, 18, 0}, {400, 155, 158, 97, 0}, {400, 185, 236, 179, 0}, {400, 210, 235, 179, 0}, {400, 235, 236, 179, 0}, {400, 255, 158, 97, 0}, {425, 155, 78, 177, 0}, {425, 185, 220, 195, 0}, {425, 210, 220, 195, 0}, {425, 235, 220, 195, 0}, {425, 255, 78, 177, 0}, {445, 155, 15, 241, 0}, {445, 185, 207, 208, 0}, {445, 210, 207, 208, 0}, {445, 235, 207, 208, 0}, {445, 255, 15, 241, 0}, {470, 155, 0, 190, 66}, {470, 185, 204, 198, 13}, {470, 210, 204, 198, 13}, {470, 235, 204, 198, 13}, {470, 255, 0, 190, 65}, {495, 155, 0, 110, 145}, {495, 185, 204, 182, 29}, {495, 210, 204, 182, 29}, {495, 235, 204, 182, 29}, {495, 255, 0, 110, 145}, {555, 155, 255, 0, 0}, {555, 185, 255, 0, 0}, {555, 210, 255, 255, 255}, {555, 235, 255, 255, 255}, {555, 255, 255, 255, 255}, {580, 155, 255, 0, 0}, {580, 185, 255, 0, 0}, {580, 210, 0, 0, 255}, {580, 235, 255, 255, 255}, {580, 255, 255, 255, 255}, {605, 155, 255, 0, 0}, {605, 185, 255, 0, 0}, {605, 210, 0, 0, 255}, {605, 235, 255, 255, 255}, {605, 255, 255, 255, 255}, {625, 155, 255, 0, 0}, {625, 185, 255, 0, 0}, {625, 210, 0, 0, 255}, {625, 235, 255, 255, 255}, {625, 255, 255, 255, 255}, {650, 155, 255, 255, 255}, {650, 185, 0, 0, 255}, {650, 210, 0, 0, 255}, {650, 235, 255, 255, 255}, {650, 255, 255, 255, 255}, {675, 155, 255, 255, 255}, {675, 185, 255, 255, 255}, {675, 210, 255, 255, 255}, {675, 235, 255, 255, 255}, {675, 255, 255, 255, 255}, {15, 315, 72, 187, 126}, {30, 335, 179, 86, 154}, {40, 348, 76, 201, 140}, {25, 357, 237, 245, 255}, {63, 315, 49, 92, 89}, {78, 335, 23, 50, 103}, {88, 348, 59, 168, 140}, {73, 357, 237, 245, 255}, {111, 315, 163, 208, 200}, {126, 335, 201, 224, 255}, {136, 348, 186, 239, 255}, {121, 357, 237, 245, 255}, {159, 315, 88, 167, 158}, {174, 335, 62, 175, 255}, {184, 348, 130, 230, 255}, {169, 357, 237, 245, 255}, {207, 315, 72, 113, 126}, {222, 335, 62, 73, 140}, {232, 348, 76, 201, 140}, {217, 357, 237, 245, 255}, {255, 315, 140, 187, 163}, {270, 335, 183, 192, 255}, {280, 348, 169, 206, 255}, {265, 357, 237, 245, 255}, {303, 315, 177, 234, 241}, {318, 335, 206, 250, 255}, {328, 348, 213, 248, 255}, {313, 357, 237, 245, 255}, {351, 315, 21, 80, 75}, {366, 335, 3, 38, 255}, {376, 348, 25, 194, 255}, {361, 357, 237, 245, 255}, {399, 315, 77, 181, 155}, {414, 335, 161, 104, 244}, {424, 348, 93, 230, 242}, {409, 357, 237, 245, 255}, {15, 395, 112, 140, 160}, {30, 415, 85, 146, 255}, {40, 428, 143, 217, 255}, {25, 437, 237, 245, 255}, {63, 395, 89, 91, 61}, {78, 415, 152, 36, 50}, {88, 428, 118, 36, 153}, {73, 437, 237, 245, 255}, {111, 395, 135, 132, 135}, {126, 415, 136, 122, 131}, {136, 428, 152, 101, 153}, {121, 437, 237, 245, 255}, {159, 395, 101, 140, 123}, {174, 415, 180, 113, 165}, {184, 428, 149, 228, 193}, {169, 437, 237, 245, 255}, {207, 395, 160, 92, 219}, {222, 415, 77, 151, 248}, {232, 428, 169, 206, 255}, {217, 437, 237, 245, 255}, {255, 395, 53, 168, 107}, {270, 415, 195, 105, 170}, {280, 428, 120, 244, 184}, {265, 437, 237, 245, 255}, {303, 395, 159, 132, 182}, {318, 415, 59, 132, 228}, {328, 428, 125, 162, 211}, {313, 437, 237, 245, 255}, {351, 395, 191, 255, 255}, {366, 415, 255, 255, 255}, {376, 428, 220, 255, 255}, {361, 437, 237, 245, 255}}) {
		got := raster.pixel(&c, p[0], p[1])
		near := true
		for ch in 0 ..< 3 do near &&= abs(int(got[ch]) - p[2 + ch]) <= 3
		testing.expectf(t, near, "%d,%d: %v, want %v %v %v", p[0], p[1], got.rgb, p[2], p[3], p[4])
	}
}

@(test)
stacking_properties_parse :: proc(t: ^testing.T) {
	ui := new_ui("")
	defer gler.destroy(ui)
	for css in ([]string{
		"col { isolation: separate }",
		"col { mix-blend-mode: multiply screen }",
		"col { mix-blend-mode: plus-darker }",
		"col { will-change: auto, opacity }",
		"col { will-change: opacity, }",
		"col { will-change: 3px }",
	}) {
		testing.expectf(t, len(gler.add_stylesheet(ui, "bad.css", css)) == 1, "%s", css)
	}
	testing.expect_value(t, len(gler.add_stylesheet(ui, "ok.css", "col { isolation: isolate; mix-blend-mode: soft-light; will-change: scroll-position, transform }")), 0)
}

// `will-change: transform` makes a containing block for fixed descendants
// now (CSS), as a transform would.
@(test)
will_change_transform_contains_fixed :: proc(t: ^testing.T) {
	ui := new_ui(`
#box { margin: 30px; width: 100px; height: 100px; will-change: transform }
#fixed { position: fixed; left: 10px; top: 10px; width: 20px; height: 20px }
`)
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col())
	box := gler.add(ui, root, gler.col(id = "box"))
	gler.add(ui, box, gler.col(id = "fixed"))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "fixed")), gler.Rect{40, 40, 20, 20})
}

// A layer (position, opacity, z-index, ...) inside a clipping box is cut to
// the box's rounded padding box, as Chromium cuts it: the same corner pixel
// as for a child in the flow, and the pointer passes through there.
@(private = "file")
LAYER_CLIP_CSS :: `
:root { background: #000000 }
#root { width: 300px; height: 300px }
.card { position: absolute; left: 20px; top: 20px; width: 100px; height: 100px; border-radius: 50px; overflow: hidden }
.fill { width: 100px; height: 100px; background: #ffffff }
`

@(private = "file")
expect_pixel :: proc(t: ^testing.T, c: ^raster.Canvas, x, y: int, want: [3]u8, what: string) {
	got := raster.pixel(c, x, y)
	near := true
	for ch in 0 ..< 3 do near &&= abs(int(got[ch]) - int(want[ch])) <= 4 // opacity 0.99 over black
	testing.expectf(t, near, "%s at (%d,%d): %v, want %v", what, x, y, got.rgb, want)
}

@(test)
layer_in_rounded_clip_is_cut_to_the_corner :: proc(t: ^testing.T) {
	for fill_css in ([]string{"", "opacity: 0.99", "position: relative", "position: relative; z-index: 1", "position: absolute; left: 0; top: 0; z-index: 1", "will-change: opacity"}) {
		ui := new_ui(LAYER_CLIP_CSS, {300, 300})
		defer gler.destroy(ui)
		gler.add_stylesheet(ui, "fill.css", strings.concatenate({".fill { ", fill_css, " }"}, context.temp_allocator))
		gler.mount(ui, gler.col(id = "root", children = {gler.col(class = "card", id = "card", children = {gler.col(class = "fill", id = "fill")})}))
		gler.update(ui)
		c := gler.render(ui)
		defer raster.destroy_canvas(&c)
		expect_pixel(t, &c, 23, 23, {0, 0, 0}, fill_css)
		expect_pixel(t, &c, 117, 117, {0, 0, 0}, fill_css)
		expect_pixel(t, &c, 70, 70, {255, 255, 255}, fill_css)
		n, ok := gler.node_at(ui, {23, 23})
		testing.expectf(t, ok && gler.node_id(ui, n) != "fill", "corner hit '%s': %v", fill_css, gler.node_id(ui, n))
		n, ok = gler.node_at(ui, {70, 70})
		testing.expectf(t, ok && gler.node_id(ui, n) == "fill", "center hit '%s': %v", fill_css, gler.node_id(ui, n))
	}
}

// The innermost shaped clip of a layer's chain is exact: a rounded box in a
// rounded box cuts by the inner one (the corner between them shows the
// outer's background), and plain clipping boxes between a rounded one and
// the layer do not hide it.
@(test)
layer_in_nested_rounded_clips :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #000000 }
#root { width: 300px; height: 300px }
#outer { position: absolute; left: 20px; top: 20px; width: 120px; height: 120px; border-radius: 60px; overflow: hidden; background: #880000 }
#inner { margin: 10px; width: 100px; height: 100px; border-radius: 50px; overflow: hidden }
#plain { position: absolute; left: 160px; top: 20px; width: 100px; height: 100px; border-radius: 50px; overflow: hidden }
#mid { width: 100px; height: 100px; overflow: hidden }
.fill { width: 100px; height: 100px; background: #ffffff; opacity: 0.99 }
`, {300, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.col(id = "outer", children = {gler.col(id = "inner", children = {gler.col(class = "fill", id = "f1")})}),
		gler.col(id = "plain", children = {gler.col(id = "mid", children = {gler.col(class = "fill", id = "f2")})}),
	}))
	gler.update(ui)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	// Inside the outer circle, outside the inner one (the outer's background).
	expect_pixel(t, &c, 100, 100, {255, 255, 255}, "inner center")
	expect_pixel(t, &c, 120, 120, {136, 0, 0}, "between the circles")
	expect_pixel(t, &c, 23, 23, {0, 0, 0}, "outside the outer circle")
	expect_pixel(t, &c, 163, 23, {0, 0, 0}, "rounded box behind a plain clip")
	expect_pixel(t, &c, 210, 70, {255, 255, 255}, "rounded box behind a plain clip, center")
	n, _ := gler.node_at(ui, {120, 120})
	testing.expect_value(t, gler.node_id(ui, n), "inner")
	n, _ = gler.node_at(ui, {100, 100})
	testing.expect_value(t, gler.node_id(ui, n), "f1")
	n, _ = gler.node_at(ui, {163, 23})
	testing.expect_value(t, gler.node_id(ui, n), "plain")
}

// A layer in a rotated clipping box is cut to the turned box.
@(test)
layer_in_rotated_clip_is_cut_to_the_turned_box :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { background: #000000 }
#root { width: 300px; height: 300px }
#card { position: absolute; left: 100px; top: 100px; width: 100px; height: 100px; overflow: hidden; transform: rotate(45deg) }
#fill { position: relative; width: 100px; height: 100px; background: #ffffff }
`, {300, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.col(id = "card", children = {gler.col(id = "fill")})}))
	gler.update(ui)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	expect_pixel(t, &c, 150, 150, {255, 255, 255}, "center")
	expect_pixel(t, &c, 150, 100, {255, 255, 255}, "turned box's inside near the old top edge")
	expect_pixel(t, &c, 106, 106, {0, 0, 0}, "old box corner, outside the turned box")
	n, ok := gler.node_at(ui, {150, 150})
	testing.expectf(t, ok && gler.node_id(ui, n) == "fill", "center hit: %v", gler.node_id(ui, n))
	n, _ = gler.node_at(ui, {106, 106})
	testing.expect_value(t, gler.node_id(ui, n), "root")
}

// The layers a context stacks are kept between paints and hit tests: a
// z-index changed by a style alone (no layout), a box that becomes a layer,
// stops being displayed or comes back reorders them at once, for paint and
// for hits alike.
@(test)
kept_layers_follow_z_index_and_display :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { width: 300px; height: 200px; background: #ffffff }
.box { position: absolute; left: 50px; top: 50px; width: 100px; height: 100px }
#a { background: #ff0000; z-index: 1 }
#b { background: #0000ff; z-index: 2 }
#c { width: 100px; height: 100px; margin-left: 50px; margin-top: 50px; background: #00ff00 }
#a.up { z-index: 3 }
.flat { position: static }
.none { display: none }
.lift { position: relative; z-index: 5 }
`, {300, 200})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.col(id = "c"), gler.col(id = "a", class = "box"), gler.col(id = "b", class = "box")}))
	gler.update(ui)
	top :: proc(t: ^testing.T, ui: ^gler.UI, want: string, color: [3]u8, what: string) {
		c := gler.render(ui)
		defer raster.destroy_canvas(&c)
		expect_pixel(t, &c, 100, 100, color, what)
		n, ok := gler.node_at(ui, {100, 100})
		testing.expectf(t, ok && gler.node_id(ui, n) == want, "%s: %s is hit, not %s", what, gler.node_id(ui, n), want)
	}
	top(t, ui, "b", {0, 0, 255}, "b over a")
	a, b, c := gler.find(ui, "a"), gler.find(ui, "b"), gler.find(ui, "c")
	gler.set_class(ui, a, "up", true)
	gler.update(ui)
	top(t, ui, "a", {255, 0, 0}, "a raised")
	gler.set_class(ui, a, "none", true)
	gler.update(ui)
	top(t, ui, "b", {0, 0, 255}, "a hidden")
	gler.set_class(ui, b, "flat", true)
	gler.update(ui)
	top(t, ui, "c", {0, 255, 0}, "b in the flow under c")
	gler.set_class(ui, a, "none", false)
	gler.update(ui)
	top(t, ui, "a", {255, 0, 0}, "a back")
	gler.set_class(ui, c, "lift", true)
	gler.update(ui)
	top(t, ui, "c", {0, 255, 0}, "c lifted over a")
	gler.set_class(ui, a, "up", false)
	gler.set_class(ui, c, "lift", false)
	gler.update(ui)
	top(t, ui, "a", {255, 0, 0}, "a over the flow")
}

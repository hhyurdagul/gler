package gler_tests

import "core:fmt"
import "core:math"
import "core:testing"
import "../gler"
import raster "../gler/raster"

// Every filter function, two chains, drop-shadow and backdrop-filter (blur
// with mirrored edges, a color chain, under opacity), against Chromium 158.
@(private = "file")
FILTER_CSS :: `
#root { width: 720px; height: 460px; background: #ffffff }
.cell { position: absolute; width: 160px; height: 100px }
.box { position: absolute; left: 30px; top: 20px; width: 100px; height: 60px; background: linear-gradient(to right, #e03020, #30c060, #2050e0); border-radius: 10px }
.kid { position: absolute; left: 20px; top: 15px; width: 40px; height: 30px; background: #ffd040 }
.stripes { background: repeating-linear-gradient(90deg, #202020 0px, #202020 8px, #f0e0a0 8px, #f0e0a0 16px) }
.glass { position: absolute; left: 30px; top: 20px; width: 100px; height: 60px; border-radius: 12px; background: rgba(255, 255, 255, 0.2) }
#f0 .box { filter: blur(4px) }
#f1 .box { filter: brightness(1.5) }
#f2 .box { filter: contrast(1.8) }
#f3 .box { filter: grayscale(0.7) }
#f4 .box { filter: hue-rotate(90deg) }
#f5 .box { filter: invert(0.8) }
#f6 .box { filter: opacity(0.4) }
#f7 .box { filter: saturate(2.5) }
#f8 .box { filter: sepia(0.9) }
#f9 .box { filter: drop-shadow(6px 6px 4px rgba(0, 0, 0, 0.6)) }
#f10 .box { filter: grayscale(1) blur(2px) brightness(1.3) }
#f11 .box { filter: drop-shadow(-4px 3px 0 #ff00ff) contrast(1.4) }
#f12 .glass { backdrop-filter: blur(5px) }
#f13 .glass { backdrop-filter: grayscale(1) invert(1) }
#f14 .glass { backdrop-filter: brightness(0.5); opacity: 0.7 }
#f15 .box { filter: blur(0) }
#f0 { left: 10px; top: 10px }
#f1 { left: 190px; top: 10px }
#f2 { left: 370px; top: 10px }
#f3 { left: 550px; top: 10px }
#f4 { left: 10px; top: 120px }
#f5 { left: 190px; top: 120px }
#f6 { left: 370px; top: 120px }
#f7 { left: 550px; top: 120px }
#f8 { left: 10px; top: 230px }
#f9 { left: 190px; top: 230px }
#f10 { left: 370px; top: 230px }
#f11 { left: 550px; top: 230px }
#f12 { left: 10px; top: 340px }
#f13 { left: 190px; top: 340px }
#f14 { left: 370px; top: 340px }
#f15 { left: 550px; top: 340px }
`

@(test)
filters_match_chromium :: proc(t: ^testing.T) {
	ui := new_ui(FILTER_CSS, {720, 460})
	defer gler.destroy(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	gler.mount(ui, gler.col(id = "root", class = "", children = {
		gler.col(id = "f0", class = "cell", children = {
			gler.col(id = "b0", class = "box", children = {
				gler.col(id = "k0", class = "kid"),
			}),
		}),
		gler.col(id = "f1", class = "cell", children = {
			gler.col(id = "b1", class = "box", children = {
				gler.col(id = "k1", class = "kid"),
			}),
		}),
		gler.col(id = "f2", class = "cell", children = {
			gler.col(id = "b2", class = "box", children = {
				gler.col(id = "k2", class = "kid"),
			}),
		}),
		gler.col(id = "f3", class = "cell", children = {
			gler.col(id = "b3", class = "box", children = {
				gler.col(id = "k3", class = "kid"),
			}),
		}),
		gler.col(id = "f4", class = "cell", children = {
			gler.col(id = "b4", class = "box", children = {
				gler.col(id = "k4", class = "kid"),
			}),
		}),
		gler.col(id = "f5", class = "cell", children = {
			gler.col(id = "b5", class = "box", children = {
				gler.col(id = "k5", class = "kid"),
			}),
		}),
		gler.col(id = "f6", class = "cell", children = {
			gler.col(id = "b6", class = "box", children = {
				gler.col(id = "k6", class = "kid"),
			}),
		}),
		gler.col(id = "f7", class = "cell", children = {
			gler.col(id = "b7", class = "box", children = {
				gler.col(id = "k7", class = "kid"),
			}),
		}),
		gler.col(id = "f8", class = "cell", children = {
			gler.col(id = "b8", class = "box", children = {
				gler.col(id = "k8", class = "kid"),
			}),
		}),
		gler.col(id = "f9", class = "cell", children = {
			gler.col(id = "b9", class = "box", children = {
				gler.col(id = "k9", class = "kid"),
			}),
		}),
		gler.col(id = "f10", class = "cell", children = {
			gler.col(id = "b10", class = "box", children = {
				gler.col(id = "k10", class = "kid"),
			}),
		}),
		gler.col(id = "f11", class = "cell", children = {
			gler.col(id = "b11", class = "box", children = {
				gler.col(id = "k11", class = "kid"),
			}),
		}),
		gler.col(id = "f12", class = "cell stripes", children = {
			gler.col(id = "g12", class = "glass"),
		}),
		gler.col(id = "f13", class = "cell stripes", children = {
			gler.col(id = "g13", class = "glass"),
		}),
		gler.col(id = "f14", class = "cell stripes", children = {
			gler.col(id = "g14", class = "glass"),
		}),
		gler.col(id = "f15", class = "cell", children = {
			gler.col(id = "b15", class = "box", children = {
				gler.col(id = "k15", class = "kid"),
			}),
		}),
	}))
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	for p in ([][5]int{{15, 15, 255, 255, 255}, {15, 35, 255, 255, 255}, {15, 50, 255, 255, 255}, {15, 70, 255, 255, 255}, {15, 95, 255, 255, 255}, {45, 15, 255, 255, 255}, {45, 35, 214, 114, 94}, {45, 50, 206, 81, 57}, {45, 70, 206, 81, 57}, {45, 95, 252, 246, 245}, {90, 15, 255, 255, 255}, {90, 35, 71, 190, 111}, {90, 50, 236, 206, 67}, {90, 70, 227, 205, 69}, {90, 95, 238, 249, 242}, {138, 15, 255, 255, 255}, {138, 35, 153, 179, 236}, {138, 50, 111, 147, 228}, {138, 70, 111, 147, 228}, {138, 95, 251, 252, 254}, {160, 15, 255, 255, 255}, {160, 35, 255, 255, 255}, {160, 50, 255, 255, 255}, {160, 70, 255, 255, 255}, {160, 95, 255, 255, 255}, {195, 15, 255, 255, 255}, {195, 35, 255, 255, 255}, {195, 50, 255, 255, 255}, {195, 70, 255, 255, 255}, {195, 95, 255, 255, 255}, {225, 15, 255, 255, 255}, {225, 35, 255, 96, 58}, {225, 50, 255, 96, 58}, {225, 70, 255, 96, 58}, {225, 95, 255, 255, 255}, {270, 15, 255, 255, 255}, {270, 35, 72, 255, 145}, {270, 50, 255, 255, 96}, {270, 70, 255, 255, 96}, {270, 95, 255, 255, 255}, {318, 15, 255, 255, 255}, {318, 35, 73, 141, 255}, {318, 50, 49, 126, 255}, {318, 70, 49, 126, 255}, {318, 95, 255, 255, 255}, {340, 15, 255, 255, 255}, {340, 35, 255, 255, 255}, {340, 50, 255, 255, 255}, {340, 70, 255, 255, 255}, {340, 95, 255, 255, 255}, {375, 15, 255, 255, 255}, {375, 35, 255, 255, 255}, {375, 50, 255, 255, 255}, {375, 70, 255, 255, 255}, {375, 95, 255, 255, 255}, {405, 15, 255, 255, 255}, {405, 35, 255, 13, 0}, {405, 50, 255, 13, 0}, {405, 70, 255, 13, 0}, {405, 95, 255, 255, 255}, {450, 15, 255, 255, 255}, {450, 35, 0, 242, 73}, {450, 50, 255, 255, 13}, {450, 70, 255, 255, 13}, {450, 95, 255, 255, 255}, {498, 15, 255, 255, 255}, {498, 35, 30, 73, 255}, {498, 50, 0, 49, 255}, {498, 70, 0, 49, 255}, {498, 95, 255, 255, 255}, {520, 15, 255, 255, 255}, {520, 35, 255, 255, 255}, {520, 50, 255, 255, 255}, {520, 70, 255, 255, 255}, {520, 95, 255, 255, 255}, {555, 15, 255, 255, 255}, {555, 35, 255, 255, 255}, {555, 50, 255, 255, 255}, {555, 70, 255, 255, 255}, {555, 95, 255, 255, 255}, {585, 15, 255, 255, 255}, {585, 35, 126, 84, 76}, {585, 50, 126, 84, 76}, {585, 70, 126, 84, 76}, {585, 95, 255, 255, 255}, {630, 15, 255, 255, 255}, {630, 35, 122, 165, 137}, {630, 50, 222, 208, 165}, {630, 70, 222, 208, 165}, {630, 95, 255, 255, 255}, {678, 15, 255, 255, 255}, {678, 35, 90, 103, 139}, {678, 50, 68, 83, 124}, {678, 70, 68, 83, 124}, {678, 95, 255, 255, 255}, {700, 15, 255, 255, 255}, {700, 35, 255, 255, 255}, {700, 50, 255, 255, 255}, {700, 70, 255, 255, 255}, {700, 95, 255, 255, 255}, {15, 125, 255, 255, 255}, {15, 145, 255, 255, 255}, {15, 160, 255, 255, 255}, {15, 180, 255, 255, 255}, {15, 205, 255, 255, 255}, {45, 125, 255, 255, 255}, {45, 145, 39, 119, 0}, {45, 160, 39, 119, 0}, {45, 180, 39, 119, 0}, {45, 205, 255, 255, 255}, {90, 125, 255, 255, 255}, {90, 145, 97, 160, 255}, {90, 160, 64, 255, 160}, {90, 180, 64, 255, 160}, {90, 205, 255, 255, 255}, {138, 125, 255, 255, 255}, {138, 145, 224, 63, 147}, {138, 160, 221, 37, 133}, {138, 180, 220, 37, 133}, {138, 205, 255, 255, 255}, {160, 125, 255, 255, 255}, {160, 145, 255, 255, 255}, {160, 160, 255, 255, 255}, {160, 180, 255, 255, 255}, {160, 205, 255, 255, 255}, {195, 125, 255, 255, 255}, {195, 145, 255, 255, 255}, {195, 160, 255, 255, 255}, {195, 180, 255, 255, 255}, {195, 205, 255, 255, 255}, {225, 125, 255, 255, 255}, {225, 145, 82, 166, 181}, {225, 160, 81, 166, 181}, {225, 180, 81, 166, 181}, {225, 205, 255, 255, 255}, {270, 125, 255, 255, 255}, {270, 145, 175, 89, 146}, {270, 160, 51, 79, 166}, {270, 180, 51, 79, 166}, {270, 205, 255, 255, 255}, {318, 125, 255, 255, 255}, {318, 145, 193, 166, 94}, {318, 160, 184, 154, 71}, {318, 180, 184, 154, 72}, {318, 205, 255, 255, 255}, {340, 125, 255, 255, 255}, {340, 145, 255, 255, 255}, {340, 160, 255, 255, 255}, {340, 180, 255, 255, 255}, {340, 205, 255, 255, 255}, {375, 125, 255, 255, 255}, {375, 145, 255, 255, 255}, {375, 160, 255, 255, 255}, {375, 180, 255, 255, 255}, {375, 205, 255, 255, 255}, {405, 125, 255, 255, 255}, {405, 145, 235, 179, 169}, {405, 160, 235, 179, 169}, {405, 180, 235, 179, 169}, {405, 205, 255, 255, 255}, {450, 125, 255, 255, 255}, {450, 145, 172, 229, 192}, {450, 160, 255, 236, 179}, {450, 180, 255, 236, 179}, {450, 205, 255, 255, 255}, {498, 125, 255, 255, 255}, {498, 145, 177, 195, 243}, {498, 160, 166, 187, 241}, {498, 180, 166, 187, 241}, {498, 205, 255, 255, 255}, {520, 125, 255, 255, 255}, {520, 145, 255, 255, 255}, {520, 160, 255, 255, 255}, {520, 180, 255, 255, 255}, {520, 205, 255, 255, 255}, {555, 125, 255, 255, 255}, {555, 145, 255, 255, 255}, {555, 160, 255, 255, 255}, {555, 180, 255, 255, 255}, {555, 205, 255, 255, 255}, {585, 125, 255, 255, 255}, {585, 145, 255, 22, 0}, {585, 160, 255, 22, 0}, {585, 180, 255, 22, 0}, {585, 205, 255, 255, 255}, {630, 125, 255, 255, 255}, {630, 145, 0, 247, 12}, {630, 160, 255, 209, 0}, {630, 180, 255, 209, 0}, {630, 205, 255, 255, 255}, {678, 125, 255, 255, 255}, {678, 145, 30, 105, 255}, {678, 160, 0, 85, 255}, {678, 180, 0, 86, 255}, {678, 205, 255, 255, 255}, {700, 125, 255, 255, 255}, {700, 145, 255, 255, 255}, {700, 160, 255, 255, 255}, {700, 180, 255, 255, 255}, {700, 205, 255, 255, 255}, {15, 235, 255, 255, 255}, {15, 255, 255, 255, 255}, {15, 270, 255, 255, 255}, {15, 290, 255, 255, 255}, {15, 315, 255, 255, 255}, {45, 235, 255, 255, 255}, {45, 255, 143, 116, 89}, {45, 270, 144, 116, 89}, {45, 290, 144, 116, 89}, {45, 315, 255, 255, 255}, {90, 235, 255, 255, 255}, {90, 255, 170, 167, 125}, {90, 270, 255, 239, 176}, {90, 290, 255, 239, 176}, {90, 315, 255, 255, 255}, {138, 235, 255, 255, 255}, {138, 255, 127, 121, 114}, {138, 270, 111, 104, 96}, {138, 290, 111, 104, 97}, {138, 315, 255, 255, 255}, {160, 235, 255, 255, 255}, {160, 255, 255, 255, 255}, {160, 270, 255, 255, 255}, {160, 290, 255, 255, 255}, {160, 315, 255, 255, 255}, {195, 235, 255, 255, 255}, {195, 255, 255, 255, 255}, {195, 270, 255, 255, 255}, {195, 290, 255, 255, 255}, {195, 315, 255, 255, 255}, {225, 235, 255, 255, 255}, {225, 255, 204, 64, 39}, {225, 270, 205, 64, 39}, {225, 290, 205, 64, 39}, {225, 315, 238, 238, 238}, {270, 235, 255, 255, 255}, {270, 255, 48, 191, 97}, {270, 270, 255, 208, 64}, {270, 290, 255, 208, 64}, {270, 315, 171, 171, 171}, {318, 235, 255, 255, 255}, {318, 255, 53, 98, 218}, {318, 270, 33, 84, 221}, {318, 290, 33, 84, 220}, {318, 315, 186, 186, 186}, {340, 235, 255, 255, 255}, {340, 255, 255, 255, 255}, {340, 270, 255, 255, 255}, {340, 290, 255, 255, 255}, {340, 315, 255, 255, 255}, {375, 235, 255, 255, 255}, {375, 255, 255, 255, 255}, {375, 270, 255, 255, 255}, {375, 290, 255, 255, 255}, {375, 315, 255, 255, 255}, {405, 235, 255, 255, 255}, {405, 255, 126, 126, 126}, {405, 270, 121, 121, 121}, {405, 290, 121, 121, 121}, {405, 315, 255, 255, 255}, {450, 235, 255, 255, 255}, {450, 255, 199, 199, 199}, {450, 270, 255, 255, 255}, {450, 290, 255, 255, 255}, {450, 315, 254, 254, 254}, {498, 235, 255, 255, 255}, {498, 255, 177, 177, 177}, {498, 270, 141, 141, 141}, {498, 290, 141, 141, 141}, {498, 315, 255, 255, 255}, {520, 235, 255, 255, 255}, {520, 255, 255, 255, 255}, {520, 270, 255, 255, 255}, {520, 290, 255, 255, 255}, {520, 315, 255, 255, 255}, {555, 235, 255, 255, 255}, {555, 255, 255, 255, 255}, {555, 270, 255, 255, 255}, {555, 290, 255, 255, 255}, {555, 315, 255, 255, 255}, {585, 235, 255, 255, 255}, {585, 255, 235, 39, 4}, {585, 270, 236, 39, 4}, {585, 290, 236, 39, 4}, {585, 315, 255, 255, 255}, {630, 235, 255, 255, 255}, {630, 255, 16, 216, 85}, {630, 270, 255, 240, 39}, {630, 290, 255, 240, 39}, {630, 315, 255, 255, 255}, {678, 235, 255, 255, 255}, {678, 255, 30, 89, 255}, {678, 270, 0, 67, 255}, {678, 290, 0, 67, 255}, {678, 315, 255, 255, 255}, {700, 235, 255, 255, 255}, {700, 255, 255, 255, 255}, {700, 270, 255, 255, 255}, {700, 290, 255, 255, 255}, {700, 315, 255, 255, 255}, {15, 345, 32, 32, 32}, {15, 365, 32, 32, 32}, {15, 380, 32, 32, 32}, {15, 400, 32, 32, 32}, {15, 425, 32, 32, 32}, {45, 345, 32, 32, 32}, {45, 365, 136, 131, 113}, {45, 380, 136, 131, 113}, {45, 400, 136, 131, 113}, {45, 425, 32, 32, 32}, {90, 345, 32, 32, 32}, {90, 365, 157, 150, 125}, {90, 380, 157, 150, 125}, {90, 400, 157, 150, 125}, {90, 425, 32, 32, 32}, {138, 345, 32, 32, 32}, {138, 365, 58, 56, 50}, {138, 380, 184, 176, 143}, {138, 400, 184, 176, 143}, {138, 425, 32, 32, 32}, {160, 345, 32, 32, 32}, {160, 365, 32, 32, 32}, {160, 380, 32, 32, 32}, {160, 400, 32, 32, 32}, {160, 425, 32, 32, 32}, {195, 345, 32, 32, 32}, {195, 365, 32, 32, 32}, {195, 380, 32, 32, 32}, {195, 400, 32, 32, 32}, {195, 425, 32, 32, 32}, {225, 345, 32, 32, 32}, {225, 365, 229, 229, 229}, {225, 380, 229, 229, 229}, {225, 400, 229, 229, 229}, {225, 425, 32, 32, 32}, {270, 345, 32, 32, 32}, {270, 365, 229, 229, 229}, {270, 380, 229, 229, 229}, {270, 400, 229, 229, 229}, {270, 425, 32, 32, 32}, {318, 345, 32, 32, 32}, {318, 365, 66, 66, 66}, {318, 380, 229, 229, 229}, {318, 400, 229, 229, 229}, {318, 425, 32, 32, 32}, {340, 345, 32, 32, 32}, {340, 365, 32, 32, 32}, {340, 380, 32, 32, 32}, {340, 400, 32, 32, 32}, {340, 425, 32, 32, 32}, {375, 345, 32, 32, 32}, {375, 365, 32, 32, 32}, {375, 380, 32, 32, 32}, {375, 400, 32, 32, 32}, {375, 425, 32, 32, 32}, {405, 345, 32, 32, 32}, {405, 365, 55, 55, 55}, {405, 380, 55, 55, 55}, {405, 400, 55, 55, 55}, {405, 425, 32, 32, 32}, {450, 345, 32, 32, 32}, {450, 365, 55, 55, 55}, {450, 380, 55, 55, 55}, {450, 400, 55, 55, 55}, {450, 425, 32, 32, 32}, {498, 345, 32, 32, 32}, {498, 365, 35, 35, 35}, {498, 380, 55, 55, 55}, {498, 400, 55, 55, 55}, {498, 425, 32, 32, 32}, {520, 345, 32, 32, 32}, {520, 365, 32, 32, 32}, {520, 380, 32, 32, 32}, {520, 400, 32, 32, 32}, {520, 425, 32, 32, 32}, {555, 345, 255, 255, 255}, {555, 365, 255, 255, 255}, {555, 380, 255, 255, 255}, {555, 400, 255, 255, 255}, {555, 425, 255, 255, 255}, {585, 345, 255, 255, 255}, {585, 365, 204, 64, 39}, {585, 380, 205, 64, 39}, {585, 400, 205, 64, 39}, {585, 425, 255, 255, 255}, {630, 345, 255, 255, 255}, {630, 365, 48, 191, 97}, {630, 380, 255, 208, 64}, {630, 400, 255, 208, 64}, {630, 425, 255, 255, 255}, {678, 345, 255, 255, 255}, {678, 365, 59, 104, 224}, {678, 380, 33, 84, 221}, {678, 400, 33, 84, 220}, {678, 425, 255, 255, 255}, {700, 345, 255, 255, 255}, {700, 365, 255, 255, 255}, {700, 380, 255, 255, 255}, {700, 400, 255, 255, 255}, {700, 425, 255, 255, 255}}) {
		got := raster.pixel(&c, p[0], p[1])
		near := true
		for ch in 0 ..< 3 do near &&= abs(int(got[ch]) - p[2 + ch]) <= 3
		testing.expectf(t, near, "%d,%d: %v, want %v %v %v", p[0], p[1], got.rgb, p[2], p[3], p[4])
	}
}

@(test)
filter_transitions :: proc(t: ^testing.T) {
	ui := new_ui(`
#card { width: 50px; height: 50px; filter: blur(0) grayscale(0); transition: filter 100ms linear }
#card.soft { filter: blur(8px) grayscale(1) }
#card.other { filter: sepia(1) }
`)
	defer gler.destroy(ui)
	card := gler.mount(ui, gler.col(id = "card"))
	gler.update(ui)
	gler.set_class(ui, card, "soft", true)
	gler.update(ui)
	gler.step_clock(ui, 50)
	gler.update(ui)
	f := gler.computed_records(ui, card).filter
	testing.expect_value(t, f.count, 2)
	testing.expect_value(t, f.ops[0].amount, 4) // half-way from 0 to 8
	testing.expect_value(t, f.ops[1].amount, 0.5)
	// Lists of other functions switch rather than interpolate.
	gler.set_class(ui, card, "soft", false)
	gler.set_class(ui, card, "other", true)
	gler.update(ui)
	f = gler.computed_records(ui, card).filter
	testing.expect_value(t, f.count, 1)
	testing.expect_value(t, f.ops[0].kind, raster.Filter_Kind.Sepia)
}

// A filter makes a containing block for fixed descendants (CSS).
@(test)
filter_contains_fixed :: proc(t: ^testing.T) {
	ui := new_ui(`
#box { margin: 30px; width: 100px; height: 100px; filter: brightness(1) }
#fixed { position: fixed; left: 10px; top: 10px; width: 20px; height: 20px }
`)
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col())
	box := gler.add(ui, root, gler.col(id = "box"))
	gler.add(ui, box, gler.col(id = "fixed"))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "fixed")), gler.Rect{40, 40, 20, 20})
}

@(test)
filter_parse_errors :: proc(t: ^testing.T) {
	ui := new_ui("")
	defer gler.destroy(ui)
	for css in ([]string{
		"col { filter: url(#f) }",
		"col { filter: blur(-1px) }",
		"col { filter: blur(1px, 2px) }",
		"col { filter: brightness(-1) }",
		"col { filter: hue-rotate(10px) }",
		"col { filter: drop-shadow(1px) }",
		"col { filter: drop-shadow(1px 1px -2px red) }",
		"col { filter: wobble(1) }",
		"col { backdrop-filter: 3px }",
		"col { filter: blur(1px) blur(1px) blur(1px) blur(1px) blur(1px) blur(1px) blur(1px) blur(1px) blur(1px) }",
	}) {
		testing.expectf(t, len(gler.add_stylesheet(ui, "bad.css", css)) == 1, "%s", css)
	}
	testing.expect_value(t, len(gler.add_stylesheet(ui, "ok.css", "col { filter: none; backdrop-filter: blur(2px) saturate(180%) } row { filter: drop-shadow(red 1px 2px) hue-rotate(0.5turn) opacity(50%) }")), 0)
}

// A blurred child filling an `overflow: hidden` card: the blur's halo stays
// inside the card (square and rounded), on the CPU and the GPU alike, in
// whole and partial frames.
@(test)
filtered_content_stays_in_its_ancestors_clip :: proc(t: ^testing.T) {
	for rounded in ([]bool{false, true}) {
		ui := new_ui(`
			:root { background: #ffffff }
			#root { padding: 40px }
			#card { width: 100px; height: 80px; overflow: hidden; flex-shrink: 0 }
			#card.round { border-radius: 20px }
			#kid { width: 100px; height: 80px; flex-shrink: 0; background: #ff0000; filter: blur(6px) }
			#kid.more { filter: blur(8px) }
		`, {200, 180})
		gler.mount(ui, gler.col(id = "root", children = {gler.col(id = "card", class = "round" if rounded else "", children = {gler.col(id = "kid")})}))
		check :: proc(t: ^testing.T, c: ^raster.Canvas, what: string, rounded: bool) {
			// Outside the card (40..140 x 40..120): white, all around.
			for p in ([][2]int{{38, 80}, {35, 80}, {142, 80}, {90, 37}, {90, 123}, {30, 30}}) {
				px := c.pixels[p.y * c.w + p.x]
				testing.expectf(t, px == {255, 255, 255, 255}, "rounded %v, %s: (%d,%d) outside the card is %v", rounded, what, p.x, p.y, px)
			}
			if rounded {
				// Past the rounded corner, inside the card's box.
				px := c.pixels[41 * c.w + 41]
				testing.expectf(t, px == {255, 255, 255, 255}, "rounded, %s: past the corner (41,41) is %v", what, px)
			}
			mid := c.pixels[80 * c.w + 90]
			testing.expectf(t, mid.r > 200 && mid.g < 60, "rounded %v, %s: the card's middle is %v", rounded, what, mid)
		}
		cpu := gler.render(ui)
		check(t, &cpu, "cpu", rounded)
		raster.destroy_canvas(&cpu)
		s: gler.Gpu_Session
		gpu, ok := gpu_matches_cpu(t, ui, "rounded" if rounded else "square", s = &s)
		if ok {
			check(t, &gpu, "gpu", rounded)
			// A partial frame over the last (the blur grows).
			gler.set_class(ui, gler.find(ui, "kid"), "more", true)
			if part, part_ok := gpu_matches_cpu(t, ui, "rounded, partial frame" if rounded else "square, partial frame", s = &s); part_ok do check(t, &part, "gpu partial", rounded)
		}
		gler.end_gpu_session(&s)
		gler.destroy(ui)
	}
}

// A large blur goes through a pyramid (raster.blur_plan): it stays within
// 2/255 of the Gaussian (3 sigma wide, normalized) on every channel, with
// transparent and mirrored edges, from the first sigma that takes a level
// to the largest. The image holds a step, thin lines, dots and fine
// stripes, one per channel, and reaches the box's edges.
@(test)
blur_pyramid_stays_near_the_gaussian :: proc(t: ^testing.T) {
	Case :: struct {
		sigma: f32,
		w, h:  int,
	}
	for c in ([]Case{{6.2, 60, 44}, {9, 70, 50}, {20, 120, 90}, {45, 160, 130}, {130, 48, 30}, {532, 40, 24}}) {
		testing.expectf(t, raster.blur_plan(c.sigma, c.w, c.h).levels > 0, "sigma %v takes no level", c.sigma)
		src := make([][4]f32, c.w * c.h, context.temp_allocator)
		seed := u32(7)
		for y in 0 ..< c.h do for x in 0 ..< c.w {
			seed = seed * 1103515245 + 12345
			src[y * c.w + x] = {
				1 if x < c.w / 2 && y > c.h / 3 else 0, // a step's corner
				1 if x % 9 == 4 || y % 11 == 5 else 0, // thin lines
				1 if (seed >> 16) % 23 == 0 else 0, // dots
				1 if (x / 2 + y / 3) % 2 == 0 else 0, // fine stripes
			}
		}
		for mirror in ([]bool{false, true}) {
			got := make([][4]f32, len(src), context.temp_allocator)
			copy(got, src)
			f := raster.Filters{count = 1}
			f.ops[0] = {kind = .Blur, amount = c.sigma}
			raster.filter_buffer(got, c.w, c.h, &f, mirror)
			want := gaussian_reference(src, c.w, c.h, c.sigma, mirror)
			worst: f32
			at: int
			for v, k in got {
				for ch in 0 ..< 4 do if d := abs(v[ch] - want[k][ch]); d > worst do worst, at = d, k
			}
			testing.expectf(t, worst <= 2.0 / 255, "sigma %v (mirrored %v): px (%d,%d) is %v off the Gaussian (%v, want %v)", c.sigma, mirror, at % c.w, at / c.w, worst * 255, got[at], want[at])
		}
	}
}

// `src` (w x h) blurred by a Gaussian of `sigma` as blur_pass defines it:
// 2 ceil(3 sigma) + 1 taps, normalized, read past the edges as transparent
// or (`mirror`) as the GPU's filter_src reflects; along x, then y, in f64.
@(private = "file")
gaussian_reference :: proc(src: [][4]f32, w, h: int, sigma: f32, mirror: bool) -> [][4]f32 {
	r := int(f64(3 * sigma) + 0.999999)
	k := make([]f64, 2 * r + 1, context.temp_allocator)
	sum: f64
	for &v, j in k {
		d := f64(j - r)
		v = math.exp(-d * d / (2 * f64(sigma) * f64(sigma)))
		sum += v
	}
	for &v in k do v /= sum
	source :: proc(x, n: int, mirror: bool) -> int {
		if !mirror do return x if x >= 0 && x < n else -1
		m := x %% (2 * n)
		return m if m < n else 2 * n - 1 - m
	}
	mid := make([][4]f64, w * h, context.temp_allocator)
	for y in 0 ..< h do for x in 0 ..< w {
		acc: [4]f64
		for v, j in k do if sx := source(x + j - r, w, mirror); sx >= 0 {
			p := src[y * w + sx]
			acc += [4]f64{f64(p[0]), f64(p[1]), f64(p[2]), f64(p[3])} * v
		}
		mid[y * w + x] = acc
	}
	out := make([][4]f32, w * h, context.temp_allocator)
	for y in 0 ..< h do for x in 0 ..< w {
		acc: [4]f64
		for v, j in k do if sy := source(y + j - r, h, mirror); sy >= 0 do acc += mid[sy * w + x] * v
		out[y * w + x] = {f32(acc[0]), f32(acc[1]), f32(acc[2]), f32(acc[3])}
	}
	return out
}


// Large blurs (the pyramid) draw the same on the GPU: blurs of one level
// and more, drop shadows, a chain, backdrop blurs whose edges mirror (one
// cut by the window), each over stripes.
@(test)
blur_pyramid_gpu_matches_cpu :: proc(t: ^testing.T) {
	for css in ([]string{
		"filter: blur(7px)",
		"filter: blur(20px)",
		"filter: blur(60px)",
		"filter: drop-shadow(10px 6px 14px rgba(0, 0, 0, 0.8))",
		"filter: grayscale(0.5) blur(9px) drop-shadow(-6px 4px 40px #ff00ff)",
		"background: rgba(255, 255, 255, 0.15); backdrop-filter: blur(30px)",
		"position: absolute; right: -20px; bottom: -10px; backdrop-filter: blur(60px)",
	}) {
		ui := new_ui(fmt.tprintf(`
:root {{ background: repeating-linear-gradient(60deg, #202020 0 7px, #f0e0a0 7px 15px, #3060c0 15px 22px) }}
#root {{ padding: 100px }}
#a {{ width: 90px; height: 70px; flex-shrink: 0; background: linear-gradient(to right, #e03020, #30c060, #2050e0); border-radius: 12px; %s }}
`, css), {300, 280})
		testing.expect_value(t, len(gler.style_errors(ui)), 0)
		gler.mount(ui, gler.col(id = "root", children = {gler.col(id = "a")}))
		gpu_matches_cpu(t, ui, css)
		gler.destroy(ui)
	}
}

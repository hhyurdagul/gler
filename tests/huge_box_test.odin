package gler_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "../gler"

// The near edges of a box 20,000,000 px long (a long list's, or a huge
// border's) lie where they are to the pixel, on the CPU and the GPU: what
// shows of it is what shows of one of 2,000 px.
@(test)
huge_boxes_keep_their_near_edges :: proc(t: ^testing.T) {
	BOXES := [?]string{
		"height: SIZE; border: 3px solid #c43; background: #eee",
		"height: SIZE; border: 3px solid #c43; border-radius: 14px; background: #eee",
		"height: 40px; border-width: SIZE 6px 8px 1px; border-style: dashed solid; border-color: #777 #0a0 #35a",
		"height: SIZE; transform: rotate(4deg); transform-origin: 0 0; border-radius: 9px 20px; border: 4px double #333",
		"width: SIZE; height: 30px; border: 3px groove #c43",
	}
	for box in BOXES {
		shots: [2][2][][4]u8
		for size, k in ([2]string{"2000px", "20000000px"}) {
			long, _ := strings.replace(box, "SIZE", size, 1, context.temp_allocator)
			css := fmt.tprintf("#a {{ margin: 21px 0 0 17px; flex-shrink: 0; width: 50px; %s }} #root {{ overflow: hidden; align-items: start }}", long)
			ui := new_ui(css, {90, 70})
			defer gler.destroy(ui)
			gler.mount(ui, gler.col(id = "root", children = {gler.col(id = "a")}))
			shots[k][0] = gler.render(ui, context.temp_allocator).pixels
			gpu, ok := gler.render_gpu(ui, context.temp_allocator)
			testing.expect(t, max(gler.rect(ui, gler.find(ui, "a")).w, gler.rect(ui, gler.find(ui, "a")).h) >= 2000)
			if !ok {
				no_gpu(t, "huge_boxes_keep_their_near_edges")
				gpu.pixels = shots[k][0]
			}
			shots[k][1] = gpu.pixels
		}
		for s, r in ([2]string{"CPU", "GPU"}) {
			n := 0
			for p, k in shots[0][r] do if p != shots[1][r][k] do n += 1
			// (A thicker border's corners slope otherwise.)
			testing.expectf(t, n == 0 || strings.contains(box, "border-width: SIZE"), "%s, %s: %d px differ", box, s, n)
		}
		worst := 0
		for p, k in shots[1][0] do for c in 0 ..< 3 do worst = max(worst, abs(int(p[c]) - int(shots[1][1][k][c])))
		testing.expectf(t, worst <= 3, "%s: the CPU and the GPU differ by %d", box, worst)
	}
}

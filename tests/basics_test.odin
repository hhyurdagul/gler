package skald_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

// Sizes Chromium gives (getBoundingClientRect) for the same boxes.
@(test)
aspect_ratio_matches_chromium :: proc(t: ^testing.T) {
	Case :: struct {
		container, item, child: string,
		want:                   [2]f32,
	}
	cases := []Case {
		{"width: 400px; height: 300px; align-items: stretch", "width: 100px; aspect-ratio: 1", "", {100, 300}}, // stretch wins
		{"width: 300px; flex-direction: column", "aspect-ratio: 2", "", {300, 150}},
		{"width: 300px; flex-direction: column; align-items: flex-start", "height: 50px; aspect-ratio: 2", "", {100, 50}},
		{"width: 300px; flex-direction: column; align-items: flex-start", "width: 100px; aspect-ratio: 1", "height: 150px", {100, 150}},
		{"width: 300px; flex-direction: column; align-items: flex-start", "width: 100px; aspect-ratio: 1; overflow: hidden", "height: 150px", {100, 100}},
		{"width: 300px; flex-direction: column; align-items: flex-start", "width: 160px; aspect-ratio: 16 / 9", "", {160, 90}},
		{"width: 300px; flex-direction: column; align-items: flex-start", "width: 100px; aspect-ratio: 1; box-sizing: content-box; padding: 10px", "", {120, 120}},
		{"width: 400px; height: 100px; align-items: flex-start", "aspect-ratio: 1; flex: 1", "", {400, 400}},
		{"width: 400px; height: 300px; align-items: stretch", "aspect-ratio: 2", "", {600, 300}}, // from the stretched height
		{"width: 300px; flex-direction: column; align-items: flex-start", "width: 100px; aspect-ratio: 1; max-height: 40px", "", {100, 40}},
		{"width: 300px; flex-direction: column; align-items: flex-start", "height: 40px; width: 100px; aspect-ratio: 1", "", {100, 40}},
	}
	for cs, k in cases {
		ui := new_ui(fmt.tprintf("#root {{ align-items: flex-start }} #c {{ %s }} #it {{ %s }} #kid {{ %s }}", cs.container, cs.item, cs.child), {800, 600})
		root := sk.mount(ui, sk.col(id = "root"))
		c := sk.add(ui, root, sk.row(id = "c"))
		it := sk.add(ui, c, sk.col(id = "it"))
		if cs.child != "" do sk.add(ui, it, sk.col(id = "kid"))
		sk.update(ui)
		testing.expectf(t, len(sk.style_errors(ui)) == 0, "case %d: %v", k + 1, sk.style_errors(ui))
		r := sk.rect(ui, it)
		testing.expectf(t, r.w == cs.want.x && r.h == cs.want.y, "case %d (%s): %vx%v, want %v", k + 1, cs.item, r.w, r.h, cs.want)
		sk.destroy(ui)
	}
	ui := new_ui()
	defer sk.destroy(ui)
	errs := sk.add_stylesheet(ui, "bad.css", "col { aspect-ratio: 1 / } col { aspect-ratio: -1 } col { aspect-ratio: auto auto }")
	testing.expect_value(t, len(errs), 3)
}

// A w x h PNG: left half red, right half blue.
@(private = "file")
halves :: proc(w, h: int) -> []byte {
	c := raster.make_canvas(w, h, {0, 0, 255, 255}, context.temp_allocator)
	for y in 0 ..< h do for x in 0 ..< w / 2 do c.pixels[y * w + x] = {255, 0, 0, 255}
	data, ok := raster.encode_png(&c, context.temp_allocator)
	assert(ok)
	return data
}

@(test)
object_position_places_the_image :: proc(t: ^testing.T) {
	// A 20x10 image at natural size in a 100x50 box: left/top, then the
	// bottom-right corner 10px in.
	ui := new_ui(`
:root { background: #ffffff }
#root { align-items: flex-start }
image { width: 100px; height: 50px; object-fit: none }
#a { object-position: left top }
#b { object-position: right 10px bottom 10px }
`, {200, 200})
	defer sk.destroy(ui)
	testing.expect_value(t, sk.add_image(ui, "h", halves(20, 10)), "")
	sk.mount(ui, sk.col(id = "root", children = {sk.image("h", id = "a"), sk.image("h", id = "b")}))
	c := sk.render(ui)
	defer raster.destroy_canvas(&c)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	testing.expect_value(t, raster.pixel(&c, 2, 2), [4]u8{255, 0, 0, 255})
	testing.expect_value(t, raster.pixel(&c, 18, 8), [4]u8{0, 0, 255, 255})
	testing.expect_value(t, raster.pixel(&c, 30, 5), [4]u8{255, 255, 255, 255})
	// #b's box starts at y 50: the image spans x 70-90, y 80-90.
	testing.expect_value(t, raster.pixel(&c, 72, 85), [4]u8{255, 0, 0, 255})
	testing.expect_value(t, raster.pixel(&c, 88, 85), [4]u8{0, 0, 255, 255})
	testing.expect_value(t, raster.pixel(&c, 50, 75), [4]u8{255, 255, 255, 255})
}

@(test)
pointer_events_none_lets_hits_through :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: flex-start }
#under { width: 100px; height: 40px }
#veil { position: absolute; left: 0; top: 0; width: 200px; height: 100px; pointer-events: none }
#hole { position: absolute; left: 150px; top: 0; width: 50px; height: 50px; pointer-events: auto }
`)
	defer sk.destroy(ui)
	root := sk.mount(ui, sk.col(id = "root"))
	under := sk.add(ui, root, sk.col(id = "under"))
	veil := sk.add(ui, root, sk.col(id = "veil"))
	hole := sk.add(ui, veil, sk.col(id = "hole"))
	sk.update(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	hit, _ := sk.node_at(ui, {20, 20})
	testing.expect_value(t, hit, under)
	hit, _ = sk.node_at(ui, {160, 20}) // a child can opt back in
	testing.expect_value(t, hit, hole)
}

@(test)
resize_drags_the_corner :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: flex-start }
#box { width: 100px; height: 60px; overflow: auto; resize: both; border: 1px solid #000000 }
#wide { width: 100px; height: 60px; overflow: hidden; resize: horizontal }
`, {400, 300})
	defer sk.destroy(ui)
	root := sk.mount(ui, sk.col(id = "root"))
	box := sk.add(ui, root, sk.col(id = "box"))
	wide := sk.add(ui, root, sk.col(id = "wide"))
	sk.update(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	// The grip is the padding box's bottom-right 12px.
	testing.expect_value(t, sk.cursor_at(ui, {95, 55}), sk.Cursor.Nwse_Resize)
	testing.expect_value(t, sk.cursor_at(ui, {50, 30}), sk.Cursor.Default)
	sk.pointer_down(ui, {95, 55})
	sk.pointer_move(ui, {125, 75})
	testing.expect_value(t, sk.cursor_at(ui, {125, 75}), sk.Cursor.Nwse_Resize) // while dragging
	sk.pointer_up(ui, {125, 75})
	r := sk.rect(ui, box)
	testing.expect_value(t, [2]f32{r.w, r.h}, [2]f32{130, 80})
	// Not below its edges plus the grip.
	sk.pointer_down(ui, {125, 75})
	sk.pointer_up(ui, {-50, -50})
	r = sk.rect(ui, box)
	testing.expect_value(t, [2]f32{r.w, r.h}, [2]f32{14, 14})

	w := sk.rect(ui, wide)
	testing.expect_value(t, sk.cursor_at(ui, {w.x + 95, w.y + 55}), sk.Cursor.Ew_Resize)
	sk.pointer_down(ui, {w.x + 95, w.y + 55})
	sk.pointer_move(ui, {w.x + 135, w.y + 95})
	sk.pointer_up(ui, {w.x + 135, w.y + 95})
	w = sk.rect(ui, wide)
	testing.expect_value(t, [2]f32{w.w, w.h}, [2]f32{140, 60})
}

@(test)
smooth_scroll_behavior_animates_programmatic_scrolls :: proc(t: ^testing.T) {
	ui := new_ui("#log { flex: 1; scroll-behavior: smooth }", {300, 300})
	defer sk.destroy(ui)
	log := sk.mount(ui, sk.list(1000, 30, id = "log"))
	sk.update(ui)
	scroll_y :: proc(ui: ^sk.UI) -> string {
		tree := sk.snapshot_text(ui, context.temp_allocator)
		at := strings.index(tree, "scroll=0,")
		return tree[at + len("scroll=0,"):][:strings.index(tree[at + len("scroll=0,"):], "/")]
	}
	testing.expect(t, sk.scroll_to_row(ui, log, 100)) // row 100 at the bottom: 3030 - 300
	testing.expect_value(t, scroll_y(ui), "0")
	sk.step_clock(ui, 150) // halfway, eased in and out
	sk.update(ui)
	testing.expect_value(t, scroll_y(ui), "1365")
	sk.settle_clock(ui)
	sk.update(ui)
	testing.expect_value(t, scroll_y(ui), "2730")

	// auto: at once.
	sk.add_stylesheet(ui, "auto.css", "#log { scroll-behavior: auto }")
	testing.expect(t, sk.scroll_to_row(ui, log, 0))
	testing.expect_value(t, scroll_y(ui), "0")
}

package gler_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "../gler"

// Images kept larger than MAX_IMAGE_SIDE (gler/image_tiles.odin).

@(private = "file")
W :: 5003
@(private = "file")
H :: 3001

// Fine detail everywhere: lines two px wide and blocks told apart by color.
@(private = "file")
picture :: proc() -> []u8 {
	out := make([]u8, W * H * 4)
	for y in 0 ..< H do for x in 0 ..< W {
		p := out[(y * W + x) * 4:][:4]
		line := (x / 2 + y / 2) % 7 == 0
		p[0], p[1], p[2], p[3] = u8(x * 255 / W), u8(y * 255 / H), u8((x / 64 + y / 64) % 2 * 200), 255
		if line do p[0], p[1], p[2] = 255 - p[0], 255 - p[1], 40
	}
	return out
}

@(private = "file")
UI_CSS :: `
#view { width: 300px; height: 200px; overflow: hidden; position: relative; background: #fff; }
#photo { position: absolute; left: 0; top: 0; }
`

@(test)
large_images_match_the_cpu :: proc(t: ^testing.T) {
	px := picture()
	defer delete(px)
	ui := new_ui(UI_CSS, {320, 220})
	defer gler.destroy(ui)
	testing.expect_value(t, gler.add_rgba_image(ui, "photo", W, H, px), "")
	n := gler.mount(ui, gler.col(id = "view", children = {gler.image("photo", id = "photo")}))
	photo := gler.find(ui, "photo")
	testing.expect_value(t, gler.image_size(ui, photo), [2]int{W, H})
	s: gler.Gpu_Session
	defer gler.end_gpu_session(&s)
	stats: gler.Gpu_Stats
	for c in ([]struct {css: string, most: int}{
		{"width: 300px; height: 180px;", 4 << 20}, // whole, from a small level
		{"left: -1000px; top: -900px;", 24 << 20}, // its own size, over tiles' edges
		{"left: -1500.5px; top: -1400.25px; width: 3400px; height: 2040px;", 24 << 20}, // between two levels
		{"left: -700px; top: -300px; width: 1490px; height: 894px;", 24 << 20}, // tiles of a smaller level
		{"left: -40000px; top: -20000px; width: 90054px; height: 54018px;", 12 << 20}, // much larger
		{"left: -4900px; top: -2950px;", 24 << 20}, // its corner, and past it
		{"transform-origin: 0 0; transform: translate(-1200px, -800px) scale(1.7);", 24 << 20},
		{"left: -1950px; top: -1000px; transform: rotate(20deg);", 48 << 20},
		{"left: -1000px; top: -900px; opacity: 0.5; border-radius: 30px;", 24 << 20},
	}) {
		gler.add_stylesheet(ui, "at.css", strings.concatenate({"#photo { ", c.css, " }"}, context.temp_allocator))
		_, ok := gpu_matches_cpu(t, ui, c.css, s = &s, stats = &stats)
		if !ok do return
		testing.expectf(t, stats.bytes <= c.most, "%s: %d bytes went to the GPU", c.css, stats.bytes)
		_, _ = gler.render_gpu(ui, context.temp_allocator, stats = &stats, session = &s)
		testing.expect_value(t, stats.bytes, 0) // the same again: nothing
	}
	// What changes in place shows, and no more than the tiles with it go up.
	gler.add_stylesheet(ui, "at.css", "#photo { left: -1000px; top: -900px; }")
	_, _ = gpu_matches_cpu(t, ui, "before the change", s = &s)
	patch := make([]u8, 40 * 30 * 4, context.temp_allocator)
	for &b in patch do b = 255
	testing.expect_value(t, gler.update_rgba_image(ui, "photo", 1100, 950, 40, 30, patch), "")
	_, _ = gpu_matches_cpu(t, ui, "changed", s = &s, stats = &stats)
	testing.expect(t, stats.bytes > 0 && stats.bytes < 8 << 20)
	gler.remove(ui, n)
}

@(test)
large_images_as_backgrounds :: proc(t: ^testing.T) {
	px := picture()
	defer delete(px)
	ui := new_ui("#b { width: 300px; height: 200px; background: url(photo) 10px 10px / 120px 72px; } #c { width: 300px; height: 100px; border: 20px solid; border-image: url(photo) 900 / 20px; }", {320, 320})
	defer gler.destroy(ui)
	testing.expect_value(t, gler.add_rgba_image(ui, "photo", W, H, px), "")
	gler.mount(ui, gler.col(id = "b"))
	gler.mount(ui, gler.col(id = "c"))
	_, _ = gpu_matches_cpu(t, ui)
	// Over the whole of its box, by default a pattern of one tile: as sharp as an image.
	gler.add_stylesheet(ui, "cover.css", "#b { background: url(photo) center / 1600px 960px; }")
	_, _ = gpu_matches_cpu(t, ui, "cover")
}

@(test)
images_are_kept_as_large_as_asked :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	px := make([]u8, 3000 * 10 * 4, context.temp_allocator)
	for &b in px do b = 128
	testing.expect_value(t, gler.add_rgba_image(ui, "a", 3000, 10, px), "")
	testing.expect_value(t, gler.set_clipboard_image(ui, "a"), "")
	png, err := gler.clipboard_image(ui, context.temp_allocator)
	testing.expect_value(t, err, "")
	n := gler.mount(ui, gler.image("b"))
	testing.expect_value(t, gler.add_image(ui, "b", png), "")
	testing.expect_value(t, gler.image_size(ui, n), [2]int{1500, 5})
	testing.expect_value(t, gler.add_image(ui, "b", png, gler.MAX_LARGE_IMAGE_SIDE), "")
	testing.expect_value(t, gler.image_size(ui, n), [2]int{3000, 10})
	testing.expect(t, gler.add_rgba_image(ui, "c", 20000, 1, nil) != "")
}

// What the GPU holds goes by the window: a photo dragged about in part of it,
// where every frame draws a part, keeps none of the tiles left behind.
@(test)
large_images_leave_no_tiles_behind :: proc(t: ^testing.T) {
	px := picture()
	defer delete(px)
	ui := new_ui(UI_CSS, {800, 600})
	defer gler.destroy(ui)
	testing.expect_value(t, gler.add_rgba_image(ui, "photo", W, H, px), "")
	gler.mount(ui, gler.col(id = "view", children = {gler.image("photo", id = "photo")}))
	s: gler.Gpu_Session
	defer gler.end_gpu_session(&s)
	for k in 0 ..< 30 {
		gler.add_stylesheet(ui, "at.css", fmt.tprintf("#photo {{ left: %dpx; top: %dpx; }}", -k * 150, -k * 90))
		gler.update(ui)
		if _, ok := gler.render_gpu(ui, context.temp_allocator, session = &s); !ok do return
	}
	testing.expectf(t, len(s.gpu.big_textures) <= 4, "%d textures of one photo", len(s.gpu.big_textures))
	// A small change of one sends that alone up.
	stats: gler.Gpu_Stats
	patch := make([]u8, 4 * 4 * 4, context.temp_allocator)
	testing.expect_value(t, gler.update_rgba_image(ui, "photo", 29 * 150 + 50, 29 * 90 + 50, 4, 4, patch), "")
	gler.update(ui)
	_, _ = gler.render_gpu(ui, context.temp_allocator, stats = &stats, session = &s)
	testing.expectf(t, stats.bytes > 0 && stats.bytes < 1000, "%d bytes for 4 x 4 px", stats.bytes)
}

// A photo behind the page is drawn again where something changes, not whole.
@(test)
large_backgrounds_are_redrawn_in_part :: proc(t: ^testing.T) {
	px := make([]u8, 3000 * 2000 * 4)
	defer delete(px)
	for &b, k in px do b = 255 if k % 4 == 3 else u8(k >> 8)
	ui := new_ui("#b { width: 400px; height: 300px; background: url(photo) center / cover; } #c { width: 20px; height: 20px; background: red; } #c.on { background: blue; }", {400, 300})
	defer gler.destroy(ui)
	testing.expect_value(t, gler.add_rgba_image(ui, "photo", 3000, 2000, px), "")
	gler.mount(ui, gler.col(id = "b", children = {gler.col(id = "c")}))
	s: gler.Gpu_Session
	defer gler.end_gpu_session(&s)
	stats: gler.Gpu_Stats
	if _, ok := gler.render_gpu(ui, context.temp_allocator, session = &s); !ok do return
	gler.set_class(ui, gler.find(ui, "c"), "on", true)
	_, _ = gler.render_gpu(ui, context.temp_allocator, stats = &stats, session = &s)
	testing.expectf(t, stats.drawn_px > 0 && stats.drawn_px < 1000, "%d px drawn for a small box", stats.drawn_px)
}

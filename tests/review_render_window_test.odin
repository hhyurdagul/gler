#+build !js
package gler_tests

import "base:runtime"
import "core:log"
import "core:os"
import "core:sync"
import "core:testing"
import "core:time"
import SDL "vendor:sdl3"
import "../gler"
import raster "../gler/raster"

// A window without a screen (SDL's dummy driver keeps its surface in
// memory), drawn by the CPU backend: what it shows is read back and compared
// with a screenshot.

// Set before the test threads start; a hint overrides it where a test wants
// another driver (try_create_reports_instead_of_exiting).
@(init)
review_render_dummy_video :: proc "contextless" () {
	context = runtime.default_context()
	_ = os.set_env("SDL_VIDEO_DRIVER", "dummy")
}

@(private = "file")
Turn :: enum {
	Go,
}

@(private = "file")
one_window: sync.Mutex // SDL is the process's: SDL.Quit takes every window

@(private = "file")
cpu_window :: proc(t: ^testing.T, css: string) -> ^gler.UI {
	sync.mutex_lock(&one_window)
	err: string
	for _ in 0 ..< 200 { // (another test may hold the driver hint for a moment)
		ui: ^gler.UI
		ui, err = gler.try_create({size = {200, 150}, quiet = true, ignore_args = true, no_system_fonts = true, no_control = true, titlebar = .System, gpu = .Off, a11y_bus = "unix:path=/nonexistent/gler"})
		if ui != nil {
			gler.add_stylesheet(ui, "test.css", css)
			return ui
		}
		time.sleep(10 * time.Millisecond)
	}
	testing.expect(t, false, err)
	sync.mutex_unlock(&one_window)
	return nil
}

@(private = "file")
close_window :: proc(ui: ^gler.UI) {
	gler.destroy(ui)
	sync.mutex_unlock(&one_window)
}

// The same for tests in other files.
review_render_try_window :: proc(t: ^testing.T) -> ^gler.UI {
	return cpu_window(t, "")
}

review_render_done :: proc(ui: ^gler.UI) {
	close_window(ui)
}

// Turns of the app's loop, each with a post waiting, until the window's
// events are handled. Each may draw, however soon after the last.
@(private = "file")
turns :: proc(ui: ^gler.UI, n := 12) {
	for _ in 0 ..< n {
		ui.window.presented_at = {}
		gler.post(ui, Turn.Go)
		gler.wait(ui)
	}
}

// The px of the window that differ from a screenshot's.
@(private = "file")
window_differs :: proc(ui: ^gler.UI) -> (n: int) {
	s := SDL.GetWindowSurface(ui.window.os.handle)
	c := gler.render(ui, context.temp_allocator)
	if s == nil || int(s.w) != c.w || int(s.h) != c.h do return max(int)
	for y in 0 ..< c.h do for x in 0 ..< c.w {
		r, g, b, a: u8
		_ = SDL.ReadSurfacePixel(s, i32(x), i32(y), &r, &g, &b, &a)
		if ([3]u8{r, g, b}) != raster.pixel(&c, x, y).rgb do n += 1
	}
	return
}

// SDL empties a window's surface whenever the window is resized. One that
// is resized and has its old size back before the app looks still shows the
// whole frame.
@(test)
review_render_cpu_window_resized_and_back :: proc(t: ^testing.T) {
	ui := cpu_window(t, `:root { background: #fff } #a { width: 50px; height: 50px; margin: 10px; background: #f00 } #a.on { background: #00f }`)
	if ui == nil do return
	defer close_window(ui)
	gler.mount(ui, gler.col(id = "a"))
	turns(ui)
	testing.expect_value(t, window_differs(ui), 0)
	there_and_back :: proc(ui: ^gler.UI) {
		_ = SDL.SetWindowSize(ui.window.os.handle, 120, 100)
		_ = SDL.GetWindowSurface(ui.window.os.handle)
		_ = SDL.SetWindowSize(ui.window.os.handle, 200, 150)
	}
	there_and_back(ui)
	turns(ui)
	testing.expect_value(t, window_differs(ui), 0)
	// With a change that alone would draw a part of it.
	there_and_back(ui)
	gler.set_class(ui, gler.find(ui, "a"), "on", true)
	turns(ui)
	testing.expect_value(t, window_differs(ui), 0)
	// A frame drawn for a size the window no longer has.
	_ = SDL.SetWindowSize(ui.window.os.handle, 90, 80)
	gler.set_class(ui, gler.find(ui, "a"), "on", false)
	turns(ui)
	testing.expect_value(t, window_differs(ui), 0)
}

// The window's events are handled as they come while a thread posts
// without a pause: a turn that starts with a post for the app took one of
// them, its own wake-up, and input and resizes waited behind the others.
@(test)
review_render_posts_do_not_hold_back_the_window :: proc(t: ^testing.T) {
	ui := cpu_window(t, `:root { background: #fff }`)
	if ui == nil do return
	defer close_window(ui)
	turns(ui, 40)
	_ = SDL.SetWindowSize(ui.window.os.handle, 240, 120)
	turns(ui, 4)
	testing.expect_value(t, ui.size, [2]f32{240, 120})
	testing.expect_value(t, window_differs(ui), 0)
}

// A partial CPU frame draws what reaches the damage, groups and filtered
// boxes among it, and shows what a whole one would.
@(test)
cpu_partial_frames_with_groups_and_filters :: proc(t: ^testing.T) {
	ui := cpu_window(t, `
:root { background: linear-gradient(#fff, #cdf) }
#root { width: 100%; height: 100% }
.b { position: absolute; width: 60px; height: 40px; background: #c43 }
.b.on { background: #3a5 }
#blur { left: 10px; top: 10px; filter: blur(5px) }
#shadow { left: 50px; top: 30px; filter: drop-shadow(30px 20px 4px #000) }
#fade { left: 100px; top: 20px; opacity: .5; border-radius: 12px }
#in { position: static; width: 30px; height: 20px; mix-blend-mode: multiply; margin: 5px }
#glass { left: 80px; top: 60px; backdrop-filter: blur(4px); background: #fff4 }
#mask { left: 20px; top: 90px; mask: linear-gradient(90deg, #000, transparent); clip-path: circle(30px) }
#plain { left: 150px; top: 100px }`)
	if ui == nil do return
	defer close_window(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.col(id = "blur", class = "b"),
		gler.col(id = "shadow", class = "b"),
		gler.col(id = "fade", class = "b", children = {gler.col(id = "in", class = "b")}),
		gler.col(id = "glass", class = "b"),
		gler.col(id = "mask", class = "b"),
		gler.col(id = "plain", class = "b"),
	}))
	turns(ui)
	testing.expect_value(t, window_differs(ui), 0)
	for id in ([]string{"plain", "blur", "in", "shadow", "mask", "fade", "plain", "blur"}) {
		partial := ui.perf.partial
		n := gler.find(ui, id)
		gler.set_class(ui, n, "on", !gler.has_class(ui, n, "on"))
		turns(ui)
		testing.expectf(t, ui.perf.partial > partial, "%s: the frame was drawn whole", id)
		testing.expectf(t, window_differs(ui) == 0, "%s: %d px differ from a whole frame", id, window_differs(ui))
	}
}

// A large blur works on a smaller copy of its group, laid out from the box
// of what the group draws: when that box changes, all of the blur is drawn
// again, so a partial frame is still a whole one to the bit.
@(test)
cpu_partial_frames_with_large_blurs :: proc(t: ^testing.T) {
	ui := cpu_window(t, PARTIAL_BLUR_CSS)
	if ui == nil do return
	defer close_window(ui)
	partial_blur_mount(ui)
	turns(ui)
	for id in PARTIAL_BLUR_STEPS {
		partial_blur_step(ui, id)
		turns(ui)
		testing.expectf(t, window_differs(ui) == 0, "%s: %d px differ from a whole frame", id, window_differs(ui))
	}
	testing.expect(t, ui.perf.partial > 0)
}
@(test)
cpu_partial_backdrop_in_a_filtered_group :: proc(t: ^testing.T) {
	ui := cpu_window(t, `
:root { background: #fff }
#a { position: absolute; left: 0; top: 0; width: 190px; height: 140px; background: #cde; opacity: .9 }
#b { position: absolute; left: 10px; top: 10px; width: 20px; height: 20px; filter: blur(2px); backdrop-filter: invert(1) }
#c { position: absolute; left: 120px; top: 90px; width: 10px; height: 10px; background: #c43 }
#c.on { background: #35a }`)
	if ui == nil do return
	defer close_window(ui)
	gler.mount(ui, gler.col(id = "a", children = {gler.col(id = "b", children = {gler.col(id = "c")})}))
	turns(ui)
	gler.set_class(ui, gler.find(ui, "c"), "on", true)
	turns(ui)
	testing.expect(t, ui.perf.partial > 0)
	testing.expect_value(t, window_differs(ui), 0)
}

// What input changes many times between two frames of the display is drawn once.
@(test)
frames_come_no_faster_than_the_display :: proc(t: ^testing.T) {
	ui := cpu_window(t, `:root { background: #fff } #a { width: 50px; height: 50px; background: #f00 } #a.on { background: #00f }`)
	if ui == nil do return
	defer close_window(ui)
	a := gler.mount(ui, gler.col(id = "a"))
	turns(ui)
	drawn, start := ui.perf.presented, time.tick_now()
	for k in 0 ..< 200 {
		gler.set_class(ui, a, "on", k % 2 == 0)
		gler.post(ui, Turn.Go)
		gler.wait(ui)
	}
	most := u64(time.duration_milliseconds(time.tick_since(start)) / f64(max(ui.frame_ms, 4) - 1)) + 2
	testing.expectf(t, ui.perf.presented - drawn <= most, "%d frames, not %d at most", ui.perf.presented - drawn, most)
	// The last change reaches the screen, though nothing more happens.
	gler.after(ui, 60, Turn.Go)
	gler.wait(ui)
	testing.expect_value(t, window_differs(ui), 0)
}

// Frames keep the display's pace: the time that drawing one takes is not added to
// the wait for the next.
@(test)
animations_keep_the_pace_of_the_display :: proc(t: ^testing.T) {
	ui := cpu_window(t, `:root { background: #fff } #a { width: 300px; height: 200px; background: #f00; filter: blur(9px); animation: go 9s linear infinite } @keyframes go { to { opacity: 0.1; } }`)
	if ui == nil do return
	defer close_window(ui)
	gler.mount(ui, gler.col(id = "a"))
	turns(ui)
	ui.frame_len, ui.frame_ms = 40 * time.Millisecond, 40
	alone := time.tick_now()
	_ = gler.render(ui, context.temp_allocator)
	if ms := time.duration_milliseconds(time.tick_since(alone)); ms > 15 {
		log.warnf("animations_keep_the_pace_of_the_display: a frame takes %.0f ms on this machine, too long for the pace it tests; it did NOT run", ms)
		return
	}
	n, ms: int
	for _ in 0 ..< 4 { // (other programs may take the machine for a while: at fault it is each time)
		drawn, start := ui.perf.presented, time.tick_now()
		gler.after(ui, 1200, Turn.Go)
		gler.wait(ui)
		n, ms = int(ui.perf.presented - drawn), int(time.duration_milliseconds(time.tick_since(start)))
		if n >= ms / 40 - 1 && n <= ms / 40 + 2 do return
	}
	testing.expectf(t, false, "%d frames in %d ms, one due every 40", n, ms)
}

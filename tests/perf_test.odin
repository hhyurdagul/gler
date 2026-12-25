package gler_tests

import "core:testing"
import "../gler"

// A UI 200x200 px with #a (40x40 at 20,20; its hover recolors it) over #b
// (40x40 at 20,100; nothing styles its hover), running `commands`.
@(private = "file")
perf_ui :: proc(commands: string) -> ^gler.UI {
	ui := gler.create({size = {200, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands_name = "perf.txt", commands = commands})
	gler.add_stylesheet(ui, "perf.css", `
#a, #b { width: 40px; height: 40px; margin: 20px }
#a { background: red }
#a:hover { background: blue }
`)
	gler.mount(ui, gler.col(children = {gler.col(id = "a"), gler.col(id = "b")}))
	for gler.wait(ui) do _ = gler.poll(ui)
	return ui
}

// A hover that recolors restyles without a layout; with no window and no
// windowless frames, nothing is painted.
@(test)
perf_counts_a_restyle_without_layout :: proc(t: ^testing.T) {
	ui := perf_ui("perf reset\nmove 40 40\nexpect #a:hover\n")
	defer gler.destroy(ui)
	testing.expect_value(t, gler.run_failure(ui), "")
	p := &ui.perf
	testing.expect(t, p.stages[.Update].calls >= 1)
	testing.expect_value(t, p.stages[.Update].calls, p.frames)
	testing.expect(t, p.stages[.Style].calls >= 1)
	testing.expect_value(t, p.stages[.Layout].calls, 0)
	testing.expect_value(t, p.stages[.Scroll].calls, 0)
	testing.expect_value(t, p.stages[.Paint].calls, 0)
	testing.expect_value(t, p.presented, 0)
	testing.expect(t, ui.cascades > p.cascades)
}

// Windowless frames: a changed frame that draws the same (a hover nothing
// styles) is skipped, one that recolors a box is drawn there only.
@(test)
perf_frames_present_changed_frames_and_skip_unchanged :: proc(t: ^testing.T) {
	ui := perf_ui("perf frames on 2\nperf reset\nmove 40 120\nexpect #b:hover\nmove 40 40\nexpect #a:hover\n")
	defer gler.destroy(ui) // frees the windowless frames' state: the test fails on a leak
	testing.expect_value(t, gler.run_failure(ui), "")
	p := &ui.perf
	testing.expect_value(t, p.frames, 2)
	testing.expect_value(t, p.skipped, 1)
	testing.expect_value(t, p.presented, 1)
	testing.expect_value(t, p.partial, 1)
	testing.expect_value(t, p.stages[.Paint].calls, 2)
	testing.expect_value(t, p.stages[.Damage].calls, 2)
	testing.expect_value(t, p.stages[.Encode].calls, 1)
	// #a's 80x80 device px, at most a little more.
	testing.expectf(t, p.drawn_px >= 80 * 80 && p.drawn_px < 400 * 400 / 4, "drawn_px %d", p.drawn_px)
	testing.expect(t, p.instances > 0)
}

// A click changes the frame more than once on its way (hovered and pressed,
// then released), all before the next command: a window shows only the
// last of them, and so do windowless frames.
@(test)
perf_frames_draw_once_per_command :: proc(t: ^testing.T) {
	ui := gler.create({size = {200, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands_name = "perf.txt", commands = "perf frames on 1\nperf reset\nclick #a\nexpect #a:hover\n"})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "perf.css", `
#a { width: 40px; height: 40px; margin: 20px; background: red }
#a:hover { background: blue }
#a:active { background: green }
`)
	gler.mount(ui, gler.col(children = {gler.col(id = "a")}))
	for gler.wait(ui) do _ = gler.poll(ui)
	testing.expect_value(t, gler.run_failure(ui), "")
	p := &ui.perf
	testing.expect_value(t, p.frames, 2)
	testing.expect_value(t, p.stages[.Paint].calls, 1)
	testing.expect_value(t, p.presented, 1)
	testing.expect_value(t, p.skipped, 0)
}

// The frame kept for the next one's damage keeps what its commands point to
// (gradient stops in the paint arena) through a frame that draws nothing and
// the next frame's paint: a gradient that changes is found changed, and
// only there.
@(test)
perf_frames_keep_the_drawn_frame_across_a_skipped_one :: proc(t: ^testing.T) {
	ui := gler.create({size = {200, 260}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands_name = "perf.txt", commands = "perf frames on 1\nperf reset\nmove 40 120\nexpect #b:hover\nmove 40 200\nexpect #c:hover\n"})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "perf.css", `
#a, #b, #c { width: 40px; height: 40px; margin: 20px }
#a, #c { background: linear-gradient(red, blue) }
#c:hover { background: linear-gradient(green, yellow) }
`)
	gler.mount(ui, gler.col(children = {gler.col(id = "a"), gler.col(id = "b"), gler.col(id = "c")}))
	for gler.wait(ui) do _ = gler.poll(ui)
	testing.expect_value(t, gler.run_failure(ui), "")
	p := &ui.perf
	testing.expect_value(t, p.frames, 2)
	testing.expect_value(t, p.skipped, 1)
	testing.expect_value(t, p.presented, 1)
	testing.expect_value(t, p.partial, 1)
	// #c's 40x40 px, and the pixel around it.
	testing.expectf(t, p.drawn_px >= 40 * 40 && p.drawn_px <= 44 * 44, "drawn_px %d", p.drawn_px)
}

// A hover that only recolors a box with percentage paddings and margins
// lays nothing out again and starts no transition: layout's resolved
// values are not compared with the computed ones (IMP-26).
@(test)
perf_percent_edges_restyle_without_layout :: proc(t: ^testing.T) {
	ui := gler.create({size = {200, 200}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands_name = "perf.txt", commands = "perf reset\nmove 40 40\nexpect #a:hover\n"})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "perf.css", `
#a { width: 40px; height: 40px; padding: 10% 5px; margin: 5% 4px; background: red; transition: all 1s }
#a:hover { background: blue }
`)
	gler.mount(ui, gler.col(children = {gler.col(id = "a")}))
	for gler.wait(ui) do _ = gler.poll(ui)
	testing.expect_value(t, gler.run_failure(ui), "")
	testing.expect_value(t, ui.perf.stages[.Layout].calls, 0)
	a := gler.find(ui, "a")
	// background-color only: no padding or margin transition from the used
	// 20px to the computed 0px.
	testing.expect_value(t, gler.transitions_running(ui, a), 1)
	testing.expect_value(t, gler.computed_style(ui, a).padding, [4]f32{20, 5, 20, 5})
}

package skald_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import sk "../skald"

@(private = "file")
bg :: proc(ui: ^sk.UI, id: string) -> [4]u8 {
	return sk.computed_style(ui, sk.find(ui, id)).background
}

@(test)
transition_colors_retarget_from_what_shows :: proc(t: ^testing.T) {
	ui := new_ui(`
#b { width: 100px; height: 40px; background: #000000; transition: background-color 100ms linear }
#b:hover { background: #ffffff }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.col(id = "b")}))
	sk.update(ui)
	testing.expect_value(t, bg(ui, "b"), [4]u8{0, 0, 0, 255}) // the first style pass never animates

	sk.pointer_move(ui, {10, 10})
	sk.update(ui)
	testing.expect_value(t, bg(ui, "b"), [4]u8{0, 0, 0, 255}) // starts where it was
	testing.expect_value(t, sk.transitions_running(ui, sk.find(ui, "b")), 1)
	sk.step_clock(ui, 50)
	sk.update(ui)
	testing.expect_value(t, bg(ui, "b"), [4]u8{128, 128, 128, 255})

	// Leaving mid-way goes back from the gray that shows, over the full duration.
	sk.pointer_move(ui, {200, 200})
	sk.update(ui)
	testing.expect_value(t, bg(ui, "b"), [4]u8{128, 128, 128, 255})
	sk.step_clock(ui, 50)
	sk.update(ui)
	testing.expect_value(t, bg(ui, "b"), [4]u8{64, 64, 64, 255})
	tree := sk.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, "col #b animating"), "%s", tree)

	sk.settle_clock(ui)
	sk.update(ui)
	testing.expect_value(t, bg(ui, "b"), [4]u8{0, 0, 0, 255})
	testing.expect_value(t, sk.transitions_running(ui, sk.find(ui, "b")), 0)
}

@(test)
transition_layout_delay_steps_and_lists :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: flex-start }
#w { width: 100px; height: 10px; transition: width 200ms linear }
#w.wide { width: 300px }
#s { width: 10px; height: 10px; opacity: 1; transition: opacity 100ms steps(2) 50ms }
#s.faded { opacity: 0 }
#l { width: 10px; height: 10px; background: #000000; color: #000000; transition: color 1s linear, background-color 2s linear }
#l.fast { transition-duration: 100ms }
#l.on { background: #ffffff; color: #ffffff }
#p { color: #000000; transition: color 100ms linear }
#p.on { color: #ffffff }
#gone { width: 10px; height: 10px; background: #000000; transition: background-color 100ms }
#gone.on { display: none; background: #ffffff }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {
		sk.col(id = "w"),
		sk.col(id = "s"),
		sk.col(id = "l", class = "fast"),
		sk.col(id = "p", children = {sk.text("inherits", id = "child")}),
		sk.col(id = "gone"),
	}))
	sk.update(ui)
	for id in ([]string{"w", "s", "p", "gone"}) {
		cls := "wide" if id == "w" else "faded" if id == "s" else "on"
		sk.set_class(ui, sk.find(ui, id), cls, true)
	}
	sk.set_class(ui, sk.find(ui, "l"), "on", true)
	sk.update(ui)

	sk.step_clock(ui, 50)
	sk.update(ui)
	// Width drives layout: a quarter of the way, 150px.
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "w")).w, 150)
	// The delay has just passed: steps(2) still shows the start.
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "s")).opacity, 1)
	// transition-duration's one item applies to both listed properties.
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "l")).color, [4]u8{128, 128, 128, 255})
	testing.expect_value(t, bg(ui, "l"), [4]u8{128, 128, 128, 255})
	// The child inherits its parent's animated color.
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "child")).color, [4]u8{128, 128, 128, 255})
	// Hidden by display: none: no transition, the end value at once.
	testing.expect_value(t, sk.transitions_running(ui, sk.find(ui, "gone")), 0)

	sk.step_clock(ui, 50)
	sk.update(ui)
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "s")).opacity, 0.5) // the second step
	sk.step_clock(ui, 1000)
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "w")).w, 300)
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "s")).opacity, 0)
}

@(test)
transition_command_settles :: proc(t: ^testing.T) {
	commands := `
hover #b
clock step 30
clock settle
`
	ui := sk.create({size = {200, 100}, quiet = true, ignore_args = true, no_window = true, commands_name = "t.txt", commands = commands})
	defer sk.destroy(ui)
	sk.add_stylesheet(ui, "t.css", `#b { height: 40px; background: #000000; transition: background-color 400ms } #b:hover { background: #ffffff }`)
	sk.mount(ui, sk.col(children = {sk.col(id = "b")}))
	for sk.wait(ui) {}
	testing.expect_value(t, sk.run_failure(ui), "")
	testing.expect_value(t, bg(ui, "b"), [4]u8{255, 255, 255, 255})
	tree := sk.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, !strings.contains(tree, "animating"), "%s", tree)
}

@(test)
transition_errors :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	errs := sk.add_stylesheet(ui, "bad.css", `col {
  transition: width 1;
  transition-duration: -1s;
  transition: none, width 1s;
  transition-property: widht;
  transition-timing-function: cubic-bezier(2, 0, 1, 1);
  transition: width 1s 2s 3s;
  transition: width 1s ease, color 2s steps(3, jump-start) 1s;
}`)
	want := []string {
		"2:3: 'transition' takes times like 200ms or 0.2s, got '1'",
		"3:3: 'transition-duration' cannot be negative",
		"4:3: 'none' must be the only item of 'transition'",
		"5:3: unknown property 'widht' (did you mean 'width'?) in 'transition-property'",
		"6:3: cubic-bezier() x values must be between 0 and 1",
		"7:3: 'transition' takes at most two times (duration, then delay)",
	}
	testing.expect_value(t, len(errs), len(want))
	for w, i in want {
		if i >= len(errs) do break
		full := fmt.tprintf("%d:%d: %s", errs[i].line, errs[i].col, errs[i].message)
		testing.expectf(t, full == w, "error %d: got %q, want %q", i, full, w)
	}
}

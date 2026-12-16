package skald_tests

import "core:fmt"
import "core:math"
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

// A node inside a display: none subtree has no before-change style (browsers
// start no transition there): showing the ancestor shows the new values at
// once, and hiding it ends running transitions.
@(test)
transition_hidden_ancestor_starts_none :: proc(t: ^testing.T) {
	ui := new_ui(`
#p { display: none }
#p.on { display: flex }
#c { width: 10px; height: 10px; opacity: 1; transition: opacity 1s linear }
#p.on #c { opacity: 0 }
#p.on #c.dim { opacity: 0.5 }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.col(id = "p", children = {sk.col(id = "mid", children = {sk.col(id = "c")})})}))
	sk.update(ui)
	p, c := sk.find(ui, "p"), sk.find(ui, "c")
	opacity :: proc(ui: ^sk.UI, c: sk.Node) -> f32 {return sk.computed_style(ui, c).opacity}

	sk.set_class(ui, p, "on", true)
	sk.update(ui)
	testing.expect_value(t, sk.transitions_running(ui, c), 0)
	testing.expect_value(t, opacity(ui, c), 0) // the new value at once

	// Shown, it transitions like any node.
	sk.set_class(ui, c, "dim", true)
	sk.update(ui)
	testing.expect_value(t, sk.transitions_running(ui, c), 1)
	sk.step_clock(ui, 500)
	sk.update(ui)
	testing.expectf(t, abs(opacity(ui, c) - 0.25) < 1e-3, "half way from 0 to 0.5: %v", opacity(ui, c))

	// Hidden: the transition ends, the target shows.
	sk.set_class(ui, p, "on", false)
	sk.update(ui)
	testing.expect_value(t, sk.transitions_running(ui, c), 0)
	testing.expect_value(t, opacity(ui, c), 1)
}

// A transition in its delay changes nothing until it starts: the loop sleeps
// until then instead of drawing a frame every refresh.
@(test)
transition_delay_wakes_at_its_start :: proc(t: ^testing.T) {
	ui := new_ui(`
.tip { opacity: 0; transition: opacity 200ms linear 2s }
.tip.on { opacity: 1 }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.col(id = "tip", class = "tip")}))
	sk.update(ui)
	tip := sk.find(ui, "tip")
	sk.set_class(ui, tip, "on", true)
	sk.update(ui)
	testing.expect_value(t, sk.transitions_running(ui, tip), 1)

	sk.run_clock(ui)
	next := sk.anim_next_ms(ui)
	testing.expectf(t, next > 1000 && next <= 2000, "next frame in %d ms, want its start in 2000", next)

	sk.step_clock(ui, 1500)
	testing.expect(t, !sk.update(ui)) // still in the delay: no frame
	sk.step_clock(ui, 600)
	testing.expect(t, sk.update(ui))
	opacity := sk.computed_style(ui, tip).opacity
	testing.expectf(t, opacity > 0.3 && opacity < 0.7, "half way: %v", opacity)
	sk.run_clock(ui)
	next = sk.anim_next_ms(ui)
	testing.expectf(t, next > 0 && next <= 16, "moving: next frame in %d ms", next)
}

// The clock moving a transition changes no selector match: a :has() or a
// sibling combinator in a sheet must not widen its restyle.
@(test)
transition_tick_restyles_only_the_transitioning_node :: proc(t: ^testing.T) {
	sheets := []string {
		"#never:has(> #nothing) { opacity: 0.5 }",
		".x + .y { opacity: 0.5 }",
	}
	for rules in sheets {
		ui := new_ui(strings.concatenate({`
#fade { width: 10px; height: 10px; opacity: 1; transition: opacity 1s linear }
#fade.on { opacity: 0 }
`, rules}, context.temp_allocator))
		defer sk.destroy(ui)
		kids := make([dynamic]sk.Desc, context.temp_allocator)
		for _ in 0 ..< 20 do append(&kids, sk.col(class = "x"), sk.col(class = "y"))
		sk.mount(ui, sk.col(children = {
			sk.col(id = "wrap", children = {sk.col(id = "fade"), sk.col(class = "x"), sk.col(class = "y")}),
			sk.col(children = kids[:]),
		}))
		sk.update(ui)
		fade := sk.find(ui, "fade")
		sk.set_class(ui, fade, "on", true) // the class change itself restyles as far as the sheet reaches
		sk.update(ui)
		before, cascades := ui.nodes_styled, ui.cascades
		sk.step_clock(ui, 250)
		testing.expect(t, sk.update(ui))
		testing.expectf(t, ui.nodes_styled == before && ui.cascades == cascades, "%s: %d node styles, %d cascades for one transition frame", rules, ui.nodes_styled - before, ui.cascades - cascades)
		testing.expectf(t, abs(sk.computed_style(ui, fade).opacity - 0.75) < 1e-3, "a quarter of the way: %v", sk.computed_style(ui, fade).opacity)
	}
}

@(private = "file")
fade_in :: proc(css: string) -> (ui: ^sk.UI, node: sk.Node) {
	ui = new_ui(css)
	root := sk.mount(ui, sk.col())
	node = sk.add(ui, root, sk.col(id = "b"))
	sk.update(ui)
	sk.set_class(ui, node, "on", true)
	sk.update(ui)
	return
}

// A time too long for an i64 (or the clock's sums) is capped, not wrapped
// into a negative duration that never transitions.
@(test)
transition_times_and_steps_are_capped :: proc(t: ^testing.T) {
	{
		ui, b := fade_in(`#b { width: 10px; height: 10px; opacity: 0; transition: opacity 1e30s linear } #b.on { opacity: 1 }`)
		defer sk.destroy(ui)
		testing.expect_value(t, len(sk.style_errors(ui)), 0)
		testing.expect_value(t, sk.transitions_running(ui, b), 1)
	}
	steps := []string{"steps(1e30)", "steps(2147483647, jump-both)", "steps(2147483647, jump-none)"}
	for timing in steps {
		ui, b := fade_in(fmt.tprintf(`#b {{ width: 10px; height: 10px; opacity: 0; transition: opacity 100ms {} }} #b.on {{ opacity: 1 }}`, timing))
		defer sk.destroy(ui)
		testing.expectf(t, len(sk.style_errors(ui)) == 0, "%s: %v", timing, sk.style_errors(ui))
		sk.step_clock(ui, 50)
		sk.update(ui)
		o := sk.computed_style(ui, b).opacity
		testing.expectf(t, abs(o - 0.5) < 0.01, "%s halfway: opacity %v", timing, o)
	}
}

@(test)
transition_easing_overshoot_is_finite_and_sizes_stay_positive :: proc(t: ^testing.T) {
	{
		ui, b := fade_in(`#b { width: 10px; height: 10px; outline-offset: 0; transition: outline-offset 100ms cubic-bezier(0, 1e39, 1, 1) } #b.on { outline-offset: 10px }`)
		defer sk.destroy(ui)
		testing.expect_value(t, len(sk.style_errors(ui)), 0)
		sk.step_clock(ui, 50)
		sk.update(ui)
		o := sk.computed_style(ui, b).outline_offset
		testing.expectf(t, !math.is_nan(o) && !math.is_inf(o), "outline-offset %v", o)
	}
	// A spring that dips far below its start would take sizes negative.
	ui, b := fade_in(`
#b { width: 10px; height: 10px; padding: 10px; row-gap: 10px; line-height: 10px; border: 10px solid #000;
	transition: width 100ms cubic-bezier(0.25, -10, 0.25, 1), padding-left 100ms cubic-bezier(0.25, -10, 0.25, 1),
	row-gap 100ms cubic-bezier(0.25, -10, 0.25, 1), border-left-width 100ms cubic-bezier(0.25, -10, 0.25, 1) }
#b.on { width: 20px; padding-left: 20px; row-gap: 20px; border-left-width: 20px }
`)
	defer sk.destroy(ui)
	testing.expect_value(t, len(sk.style_errors(ui)), 0)
	sk.step_clock(ui, 20)
	sk.update(ui)
	s := sk.computed_style(ui, b)
	testing.expectf(t, s.width.value >= 0, "width %v", s.width)
	testing.expectf(t, s.padding[3] >= 0, "padding-left %v", s.padding[3])
	testing.expectf(t, s.gap[0] >= 0, "row-gap %v", s.gap[0])
	testing.expectf(t, s.border_width[3] >= 0, "border-left-width %v", s.border_width[3])
}

@(test)
easing_functions_need_commas_and_idents :: proc(t: ^testing.T) {
	good := []string {
		"cubic-bezier(0.1, 0.2, 0.3, 0.4)",
		"cubic-bezier( 0.1 , 0.2 ,0.3, 1 )",
		"steps(4, jump-end)",
		"steps(3)",
		"steps(2, start)",
	}
	bad := []string {
		"cubic-bezier(0.1 0.2, 0.3, 0.4)",
		"cubic-bezier(0.1 0.2 0.3 0.4)",
		"cubic-bezier(0.1, 0.2, 0.3, 0.4,)",
		"cubic-bezier(, 0.1, 0.2, 0.3, 0.4)",
		"cubic-bezier(0.1,, 0.2, 0.3, 0.4)",
		"steps(2 end)",
		"steps(2, \"end\")",
		"steps(2, 3)",
		"steps(2,)",
	}
	for f in good {
		ui := new_ui(fmt.tprintf("#x {{ transition-timing-function: %s; animation-timing-function: %s }}", f, f))
		testing.expectf(t, len(sk.style_errors(ui)) == 0, "%s: %v", f, sk.style_errors(ui))
		sk.destroy(ui)
	}
	for f in bad {
		ui := new_ui(fmt.tprintf("#x {{ transition-timing-function: %s }}", f))
		testing.expectf(t, len(sk.style_errors(ui)) == 1, "%s should fail", f)
		sk.destroy(ui)
	}
}

// A transition of a node that is gone does not keep the loop awake.
@(test)
transition_of_removed_node_wants_no_frame :: proc(t: ^testing.T) {
	ui, b := fade_in(`#b { width: 10px; height: 10px; opacity: 0; transition: opacity 1s linear } #b.on { opacity: 1 }`)
	defer sk.destroy(ui)
	sk.run_clock(ui)
	testing.expect(t, sk.anim_next_ms(ui) > 0)
	sk.remove(ui, b)
	testing.expect_value(t, sk.anim_next_ms(ui), -1)
}

// A border and an underline that are currentcolor follow the text color
// as it transitions or animates, not its target; an explicit border color
// stays. Halfway from black to red they are what the text is.
@(test)
currentcolor_follows_an_animated_color :: proc(t: ^testing.T) {
	for anim in ([]bool{false, true}) {
		css := `
#t { color: #000000; border-bottom: 2px solid; text-decoration: underline; transition: color 1s linear }
#t.red { color: #ff0000 }
#u { color: #000000; border: 2px solid #0000ff; transition: color 1s linear }
#u.red { color: #ff0000 }
@keyframes redden { from { color: #000000 } to { color: #ff0000 } }
#t.anim { animation: redden 1s linear }
`
		ui := new_ui(css)
		sk.mount(ui, sk.col(children = {sk.text("text", id = "t"), sk.text("other", id = "u")}))
		tn, un := sk.find(ui, "t"), sk.find(ui, "u")
		sk.update(ui)
		sk.set_class(ui, tn, "anim" if anim else "red", true)
		sk.set_class(ui, un, "red", true)
		sk.update(ui)
		sk.step_clock(ui, 500)
		sk.update(ui)
		s := sk.computed_style(ui, tn)
		testing.expectf(t, s.color.r > 100 && s.color.r < 160, "anim %v: the text is %v halfway", anim, s.color)
		testing.expectf(t, s.border_colors[2] == s.color, "anim %v: the border is %v, the text %v", anim, s.border_colors[2], s.color)
		testing.expectf(t, s.decoration.color == s.color, "anim %v: the underline is %v, the text %v", anim, s.decoration.color, s.color)
		testing.expect_value(t, sk.computed_style(ui, un).border_colors[0], sk.Color{0, 0, 255, 255})
		sk.destroy(ui)
	}
}

// A change undone before its transition's delay ends: what shows is the
// value it goes back to, so nothing runs and nothing wakes the loop.
@(test)
a_change_undone_in_its_delay_runs_nothing :: proc(t: ^testing.T) {
	ui := new_ui(`#a { opacity: 1; transition: opacity 1s linear 2s } #a.faded { opacity: 0.2 }`)
	defer sk.destroy(ui)
	a := sk.mount(ui, sk.col(id = "a"))
	sk.update(ui)
	sk.set_class(ui, a, "faded", true)
	sk.update(ui)
	sk.step_clock(ui, 500) // in the delay: it still shows 1
	sk.update(ui)
	sk.set_class(ui, a, "faded", false)
	sk.update(ui)
	testing.expect_value(t, len(ui.transitions), 0)
	sk.run_clock(ui)
	testing.expect_value(t, sk.anim_next_ms(ui), -1)
	sk.pause_clock(ui)
	testing.expect_value(t, sk.computed_style(ui, a).opacity, 1)
}

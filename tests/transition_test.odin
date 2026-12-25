package gler_tests

import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"
import "../gler"

@(private = "file")
bg :: proc(ui: ^gler.UI, id: string) -> [4]u8 {
	return gler.computed_style(ui, gler.find(ui, id)).background
}

@(test)
transition_colors_retarget_from_what_shows :: proc(t: ^testing.T) {
	ui := new_ui(`
#b { width: 100px; height: 40px; background: #000000; transition: background-color 100ms linear }
#b:hover { background: #ffffff }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "b")}))
	gler.update(ui)
	testing.expect_value(t, bg(ui, "b"), [4]u8{0, 0, 0, 255}) // the first style pass never animates

	gler.pointer_move(ui, {10, 10})
	gler.update(ui)
	testing.expect_value(t, bg(ui, "b"), [4]u8{0, 0, 0, 255}) // starts where it was
	testing.expect_value(t, gler.transitions_running(ui, gler.find(ui, "b")), 1)
	gler.step_clock(ui, 50)
	gler.update(ui)
	testing.expect_value(t, bg(ui, "b"), [4]u8{128, 128, 128, 255})

	// Leaving mid-way goes back from the gray that shows, over the half of
	// the duration it had covered (CSS reverses a transition in the time it ran).
	gler.pointer_move(ui, {200, 200})
	gler.update(ui)
	testing.expect_value(t, bg(ui, "b"), [4]u8{128, 128, 128, 255})
	gler.step_clock(ui, 25)
	gler.update(ui)
	testing.expect_value(t, bg(ui, "b"), [4]u8{64, 64, 64, 255})
	tree := gler.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, "col #b animating"), "%s", tree)

	gler.settle_clock(ui)
	gler.update(ui)
	testing.expect_value(t, bg(ui, "b"), [4]u8{0, 0, 0, 255})
	testing.expect_value(t, gler.transitions_running(ui, gler.find(ui, "b")), 0)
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
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.col(id = "w"),
		gler.col(id = "s"),
		gler.col(id = "l", class = "fast"),
		gler.col(id = "p", children = {gler.text("inherits", id = "child")}),
		gler.col(id = "gone"),
	}))
	gler.update(ui)
	for id in ([]string{"w", "s", "p", "gone"}) {
		cls := "wide" if id == "w" else "faded" if id == "s" else "on"
		gler.set_class(ui, gler.find(ui, id), cls, true)
	}
	gler.set_class(ui, gler.find(ui, "l"), "on", true)
	gler.update(ui)

	gler.step_clock(ui, 50)
	gler.update(ui)
	// Width drives layout: a quarter of the way, 150px.
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "w")).w, 150)
	// The delay has just passed: steps(2) still shows the start.
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "s")).opacity, 1)
	// transition-duration's one item applies to both listed properties.
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "l")).color, [4]u8{128, 128, 128, 255})
	testing.expect_value(t, bg(ui, "l"), [4]u8{128, 128, 128, 255})
	// The child inherits its parent's animated color.
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "child")).color, [4]u8{128, 128, 128, 255})
	// Hidden by display: none: no transition, the end value at once.
	testing.expect_value(t, gler.transitions_running(ui, gler.find(ui, "gone")), 0)

	gler.step_clock(ui, 50)
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "s")).opacity, 0.5) // the second step
	gler.step_clock(ui, 1000)
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "w")).w, 300)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "s")).opacity, 0)
}

@(test)
transition_command_settles :: proc(t: ^testing.T) {
	commands := `
hover #b
clock step 30
clock settle
`
	ui := gler.create({size = {200, 100}, quiet = true, ignore_args = true, no_window = true, commands_name = "t.txt", commands = commands})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "t.css", `#b { height: 40px; background: #000000; transition: background-color 400ms } #b:hover { background: #ffffff }`)
	gler.mount(ui, gler.col(children = {gler.col(id = "b")}))
	for gler.wait(ui) {}
	testing.expect_value(t, gler.run_failure(ui), "")
	testing.expect_value(t, bg(ui, "b"), [4]u8{255, 255, 255, 255})
	tree := gler.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, !strings.contains(tree, "animating"), "%s", tree)
}

@(test)
transition_errors :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	errs := gler.add_stylesheet(ui, "bad.css", `col {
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
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "p", children = {gler.col(id = "mid", children = {gler.col(id = "c")})})}))
	gler.update(ui)
	p, c := gler.find(ui, "p"), gler.find(ui, "c")
	opacity :: proc(ui: ^gler.UI, c: gler.Node) -> f32 {return gler.computed_style(ui, c).opacity}

	gler.set_class(ui, p, "on", true)
	gler.update(ui)
	testing.expect_value(t, gler.transitions_running(ui, c), 0)
	testing.expect_value(t, opacity(ui, c), 0) // the new value at once

	// Shown, it transitions like any node.
	gler.set_class(ui, c, "dim", true)
	gler.update(ui)
	testing.expect_value(t, gler.transitions_running(ui, c), 1)
	gler.step_clock(ui, 500)
	gler.update(ui)
	testing.expectf(t, abs(opacity(ui, c) - 0.25) < 1e-3, "half way from 0 to 0.5: %v", opacity(ui, c))

	// Hidden: the transition ends, the target shows.
	gler.set_class(ui, p, "on", false)
	gler.update(ui)
	testing.expect_value(t, gler.transitions_running(ui, c), 0)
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
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "tip", class = "tip")}))
	gler.update(ui)
	tip := gler.find(ui, "tip")
	gler.set_class(ui, tip, "on", true)
	gler.update(ui)
	testing.expect_value(t, gler.transitions_running(ui, tip), 1)

	gler.run_clock(ui)
	next := gler.anim_next_ms(ui)
	testing.expectf(t, next > 1000 && next <= 2000, "next frame in %d ms, want its start in 2000", next)

	gler.step_clock(ui, 1500)
	testing.expect(t, !gler.update(ui)) // still in the delay: no frame
	gler.step_clock(ui, 600)
	testing.expect(t, gler.update(ui))
	opacity := gler.computed_style(ui, tip).opacity
	testing.expectf(t, opacity > 0.3 && opacity < 0.7, "half way: %v", opacity)
	gler.run_clock(ui)
	next = gler.anim_next_ms(ui)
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
		defer gler.destroy(ui)
		kids := make([dynamic]gler.Desc, context.temp_allocator)
		for _ in 0 ..< 20 do append(&kids, gler.col(class = "x"), gler.col(class = "y"))
		gler.mount(ui, gler.col(children = {
			gler.col(id = "wrap", children = {gler.col(id = "fade"), gler.col(class = "x"), gler.col(class = "y")}),
			gler.col(children = kids[:]),
		}))
		gler.update(ui)
		fade := gler.find(ui, "fade")
		gler.set_class(ui, fade, "on", true) // the class change itself restyles as far as the sheet reaches
		gler.update(ui)
		before, cascades := ui.nodes_styled, ui.cascades
		gler.step_clock(ui, 250)
		testing.expect(t, gler.update(ui))
		testing.expectf(t, ui.nodes_styled == before && ui.cascades == cascades, "%s: %d node styles, %d cascades for one transition frame", rules, ui.nodes_styled - before, ui.cascades - cascades)
		testing.expectf(t, abs(gler.computed_style(ui, fade).opacity - 0.75) < 1e-3, "a quarter of the way: %v", gler.computed_style(ui, fade).opacity)
	}
}

@(private = "file")
fade_in :: proc(css: string) -> (ui: ^gler.UI, node: gler.Node) {
	ui = new_ui(css)
	root := gler.mount(ui, gler.col())
	node = gler.add(ui, root, gler.col(id = "b"))
	gler.update(ui)
	gler.set_class(ui, node, "on", true)
	gler.update(ui)
	return
}

// A time too long for an i64 (or the clock's sums) is capped, not wrapped
// into a negative duration that never transitions.
@(test)
transition_times_and_steps_are_capped :: proc(t: ^testing.T) {
	{
		ui, b := fade_in(`#b { width: 10px; height: 10px; opacity: 0; transition: opacity 1e30s linear } #b.on { opacity: 1 }`)
		defer gler.destroy(ui)
		testing.expect_value(t, len(gler.style_errors(ui)), 0)
		testing.expect_value(t, gler.transitions_running(ui, b), 1)
	}
	steps := []string{"steps(1e30)", "steps(2147483647, jump-both)", "steps(2147483647, jump-none)"}
	for timing in steps {
		ui, b := fade_in(fmt.tprintf(`#b {{ width: 10px; height: 10px; opacity: 0; transition: opacity 100ms {} }} #b.on {{ opacity: 1 }}`, timing))
		defer gler.destroy(ui)
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%s: %v", timing, gler.style_errors(ui))
		gler.step_clock(ui, 50)
		gler.update(ui)
		o := gler.computed_style(ui, b).opacity
		testing.expectf(t, abs(o - 0.5) < 0.01, "%s halfway: opacity %v", timing, o)
	}
}

@(test)
transition_easing_overshoot_is_finite_and_sizes_stay_positive :: proc(t: ^testing.T) {
	{
		ui, b := fade_in(`#b { width: 10px; height: 10px; outline-offset: 0; transition: outline-offset 100ms cubic-bezier(0, 1e39, 1, 1) } #b.on { outline-offset: 10px }`)
		defer gler.destroy(ui)
		testing.expect_value(t, len(gler.style_errors(ui)), 0)
		gler.step_clock(ui, 50)
		gler.update(ui)
		o := gler.computed_style(ui, b).outline_offset
		testing.expectf(t, !math.is_nan(o) && !math.is_inf(o), "outline-offset %v", o)
	}
	// A spring that dips far below its start would take sizes negative.
	ui, b := fade_in(`
#b { width: 10px; height: 10px; padding: 10px; row-gap: 10px; line-height: 10px; border: 10px solid #000;
	transition: width 100ms cubic-bezier(0.25, -10, 0.25, 1), padding-left 100ms cubic-bezier(0.25, -10, 0.25, 1),
	row-gap 100ms cubic-bezier(0.25, -10, 0.25, 1), border-left-width 100ms cubic-bezier(0.25, -10, 0.25, 1) }
#b.on { width: 20px; padding-left: 20px; row-gap: 20px; border-left-width: 20px }
`)
	defer gler.destroy(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	gler.step_clock(ui, 20)
	gler.update(ui)
	s := gler.computed_style(ui, b)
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
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%s: %v", f, gler.style_errors(ui))
		gler.destroy(ui)
	}
	for f in bad {
		ui := new_ui(fmt.tprintf("#x {{ transition-timing-function: %s }}", f))
		testing.expectf(t, len(gler.style_errors(ui)) == 1, "%s should fail", f)
		gler.destroy(ui)
	}
}

// A transition of a node that is gone does not keep the loop awake.
@(test)
transition_of_removed_node_wants_no_frame :: proc(t: ^testing.T) {
	ui, b := fade_in(`#b { width: 10px; height: 10px; opacity: 0; transition: opacity 1s linear } #b.on { opacity: 1 }`)
	defer gler.destroy(ui)
	gler.run_clock(ui)
	testing.expect(t, gler.anim_next_ms(ui) > 0)
	gler.remove(ui, b)
	testing.expect_value(t, gler.anim_next_ms(ui), -1)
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
		gler.mount(ui, gler.col(children = {gler.text("text", id = "t"), gler.text("other", id = "u")}))
		tn, un := gler.find(ui, "t"), gler.find(ui, "u")
		gler.update(ui)
		gler.set_class(ui, tn, "anim" if anim else "red", true)
		gler.set_class(ui, un, "red", true)
		gler.update(ui)
		gler.step_clock(ui, 500)
		gler.update(ui)
		s := gler.computed_style(ui, tn)
		testing.expectf(t, s.color.r > 100 && s.color.r < 160, "anim %v: the text is %v halfway", anim, s.color)
		testing.expectf(t, s.border_colors[2] == s.color, "anim %v: the border is %v, the text %v", anim, s.border_colors[2], s.color)
		testing.expectf(t, s.decoration.color == s.color, "anim %v: the underline is %v, the text %v", anim, s.decoration.color, s.color)
		testing.expect_value(t, gler.computed_style(ui, un).border_colors[0], gler.Color{0, 0, 255, 255})
		gler.destroy(ui)
	}
}

// A change undone before its transition's delay ends: what shows is the
// value it goes back to, so nothing runs and nothing wakes the loop.
@(test)
a_change_undone_in_its_delay_runs_nothing :: proc(t: ^testing.T) {
	ui := new_ui(`#a { opacity: 1; transition: opacity 1s linear 2s } #a.faded { opacity: 0.2 }`)
	defer gler.destroy(ui)
	a := gler.mount(ui, gler.col(id = "a"))
	gler.update(ui)
	gler.set_class(ui, a, "faded", true)
	gler.update(ui)
	gler.step_clock(ui, 500) // in the delay: it still shows 1
	gler.update(ui)
	gler.set_class(ui, a, "faded", false)
	gler.update(ui)
	testing.expect_value(t, len(ui.transitions), 0)
	gler.run_clock(ui)
	testing.expect_value(t, gler.anim_next_ms(ui), -1)
	gler.pause_clock(ui)
	testing.expect_value(t, gler.computed_style(ui, a).opacity, 1)
}

@(private = "file")
width_of :: proc(ui: ^gler.UI, id: string) -> f32 {
	return gler.rect(ui, gler.find(ui, id)).w
}

// Steps the clock `ms` and updates.
@(private = "file")
advance :: proc(ui: ^gler.UI, ms: i64) {
	gler.step_clock(ui, ms)
	gler.update(ui)
}

@(private = "file")
near_px :: proc(t: ^testing.T, got, want: f32, what: string, loc := #caller_location) {
	testing.expectf(t, abs(got - want) <= 0.25, "%s: got %v, want %v", what, got, want, loc = loc)
}

// The Transition_End events of `ui` raised since the last call, per node.
@(private = "file")
ended :: proc(ui: ^gler.UI, id: string) -> int {
	n := 0
	for ev in gler.poll(ui) {
		if ev.kind == .Transition_End && ev.node == gler.find(ui, id) do n += 1
	}
	return n
}

// A transition back to the value it started from runs for the part of its
// duration it had covered (CSS Transitions, "reversing"). The expected
// durations are what Chromium 158 reports for the same sequences (the
// duration and delay of the CSSTransition after each change, the animation
// paused at the given time): linear at 500 of 1000 reverses in 500; `ease`
// at 300 in 513.3 (the easing's output at 0.3); a second reversal in 1000 *
// |ease(p) * 0.4 + 0.6|; a negative delay shortens too (-160 after 800), a
// positive one stays; another target runs the whole duration. Each box
// below is one of those sequences, all on one clock.
@(test)
transition_reversal_matches_chromium :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: flex-start }
.w { width: 0px; height: 10px; transition: width 1000ms linear }
#e { transition-timing-function: ease }
#n { transition-delay: -200ms }
#p { transition-delay: 300ms }
.on { width: 100px }
.half { width: 40px }
`, {400, 300})
	defer gler.destroy(ui)
	ids := []string{"a", "d", "e", "m", "n", "p"}
	kids := make([]gler.Desc, len(ids), context.temp_allocator)
	for id, k in ids do kids[k] = gler.col(id = id, class = "w")
	gler.mount(ui, gler.col(id = "root", children = kids))
	gler.update(ui)
	node :: proc(ui: ^gler.UI, id: string) -> gler.Node {
		return gler.find(ui, id)
	}
	on :: proc(ui: ^gler.UI, id: string, class := "on", set := true) {
		gler.set_class(ui, gler.find(ui, id), class, set)
	}
	for id in ids do on(ui, id)
	gler.update(ui)
	near_px(t, width_of(ui, "n"), 20, "a negative delay starts that far in")
	clear(&ui.events)
	counts: [6]int
	count :: proc(ui: ^gler.UI, ids: []string, counts: ^[6]int) {
		for id, k in ids do counts[k] += ended(ui, id)
		clear(&ui.events)
	}

	advance(ui, 300) // t = 300
	on(ui, "e", set = false) // reversed at 0.3: 51.33px, back in 1000 * ease(0.3) = 513ms
	gler.update(ui)
	near_px(t, width_of(ui, "e"), 51.33, "ease at 0.3 (Chromium: 51.3281px)")
	count(ui, ids, &counts)

	advance(ui, 100) // 400
	on(ui, "m", set = false) // 40px, back in 400ms
	gler.update(ui)
	near_px(t, width_of(ui, "m"), 40, "linear at 0.4")
	near_px(t, width_of(ui, "e"), 36.78, "the reversed ease, 100ms into its 513 (Chromium: 36.7812px)")
	count(ui, ids, &counts)

	advance(ui, 100) // 500
	near_px(t, width_of(ui, "m"), 30, "100ms into the 400 back")
	on(ui, "a", set = false) // 50px, back in 500ms
	on(ui, "d", set = false) // another value: 50px to 40px takes the whole 1000ms
	on(ui, "d", "half")
	on(ui, "m") // up again: 1000 * |0.25 * 0.4 + 0.6| = 700ms from 30px
	gler.update(ui)
	near_px(t, width_of(ui, "a"), 50, "reversed from what shows")
	near_px(t, width_of(ui, "d"), 50, "retargeted from what shows")
	near_px(t, width_of(ui, "m"), 30, "reversed twice from what shows")
	count(ui, ids, &counts)

	advance(ui, 100) // 600
	near_px(t, width_of(ui, "a"), 40, "100 of the 500 back")
	near_px(t, width_of(ui, "d"), 49, "100 of 1000 for 10px")
	near_px(t, width_of(ui, "m"), 40, "100 of the 700 up: 30 + 70 * 1/7")
	on(ui, "n", set = false) // 80px (600 + 200 of 1000), back in 800ms starting 160 in: 64px at once
	gler.update(ui)
	near_px(t, width_of(ui, "n"), 64, "a negative delay shortens with the duration (Chromium: 64px)")
	count(ui, ids, &counts)

	advance(ui, 200) // 800
	near_px(t, width_of(ui, "e"), 0.02, "the reversed ease at 500 of its 513 (Chromium: 0.0156px)")
	near_px(t, width_of(ui, "n"), 44, "360 of the 800")
	on(ui, "p", set = false) // 500 into the run: 50px, back in 500ms after the same 300ms delay
	gler.update(ui)
	near_px(t, width_of(ui, "p"), 50, "reversed during... its run")
	count(ui, ids, &counts)

	advance(ui, 100) // 900
	near_px(t, width_of(ui, "a"), 10, "400 of the 500 back")
	near_px(t, width_of(ui, "m"), 70, "400 of the 700 up")
	near_px(t, width_of(ui, "p"), 50, "waiting out the delay")
	testing.expect_value(t, gler.transitions_running(ui, node(ui, "e")), 0) // its 513ms were up at 813
	count(ui, ids, &counts)

	advance(ui, 200) // 1100
	near_px(t, width_of(ui, "a"), 0, "done at 1000")
	near_px(t, width_of(ui, "m"), 90, "600 of the 700 up")
	near_px(t, width_of(ui, "n"), 14, "660 of the 800")
	count(ui, ids, &counts)

	advance(ui, 150) // 1250
	near_px(t, width_of(ui, "m"), 100, "done at 1200")
	near_px(t, width_of(ui, "n"), 0, "done at 1240")
	near_px(t, width_of(ui, "p"), 35, "150 of the 500 after the delay")
	count(ui, ids, &counts)

	advance(ui, 400) // 1650
	near_px(t, width_of(ui, "p"), 0, "done at 1600")
	near_px(t, width_of(ui, "d"), 40, "done at 1500")
	count(ui, ids, &counts)
	for id in ids do testing.expect_value(t, gler.transitions_running(ui, node(ui, id)), 0)
	// One Transition_End per box: the transitions that were reversed or
	// retargeted were cancelled, only the last one of each ran to its end.
	testing.expect_value(t, counts, [6]int{1, 1, 1, 1, 1, 1})
}

// Transition_End: one event per property and node when the end value shows,
// after the last frame; not for a transition that was cancelled.
@(test)
transition_end_events :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: flex-start }
.w { width: 10px; height: 10px; background: #000000; transition: width 100ms linear, background-color 200ms linear }
.on { width: 50px; background: #ffffff }
.gone { display: none }
@keyframes grow { from { width: 10px } to { width: 70px } }
.anim { animation: grow 1000ms linear }
`, {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.col(id = "a", class = "w"), gler.col(id = "b", class = "w"), gler.col(id = "c", class = "w"), gler.col(id = "d", class = "w"), gler.col(id = "e", class = "w")}))
	gler.update(ui)
	clear(&ui.events)
	for id in ([]string{"a", "b", "c", "d", "e"}) do gler.set_class(ui, gler.find(ui, id), "on", true)
	gler.update(ui)
	testing.expect_value(t, len(gler.poll(ui)), 0) // nothing has ended yet

	// A transition that ends raises its event in the update that shows the
	// end value, one per property (a and e ran width and background-color).
	advance(ui, 100)
	props := make([dynamic]gler.Prop, context.temp_allocator)
	for ev in gler.poll(ui) {
		if ev.kind != .Transition_End do continue
		append(&props, ev.prop)
		testing.expect_value(t, width_of(ui, "a"), 50)
	}
	testing.expect_value(t, len(props), 5) // the five widths
	for p in props do testing.expect_value(t, p, gler.Prop.Width)
	clear(&ui.events)
	advance(ui, 100)
	props2 := 0
	for ev in gler.poll(ui) {
		testing.expect_value(t, ev.kind, gler.Event_Kind.Transition_End)
		testing.expect_value(t, ev.prop, gler.Prop.Background_Color)
		props2 += 1
	}
	testing.expect_value(t, props2, 5)
	clear(&ui.events)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "a")).background, gler.Color{255, 255, 255, 255})
	gler.settle_clock(ui)
	gler.update(ui)
	testing.expect_value(t, len(gler.poll(ui)), 0) // each ended once

	// Not for the cancelled: a change back and forth, an animation taking
	// the property, display: none, a removed node.
	for id in ([]string{"a", "b", "c", "d", "e"}) do gler.set_class(ui, gler.find(ui, id), "on", false)
	gler.update(ui)
	advance(ui, 50)
	gler.set_class(ui, gler.find(ui, "a"), "on", true) // retargeted at once: a new transition from what shows
	gler.set_class(ui, gler.find(ui, "b"), "anim", true) // an animation takes the width
	gler.set_class(ui, gler.find(ui, "c"), "gone", true) // hidden
	gler.update(ui)
	gler.remove(ui, gler.find(ui, "d")) // removed mid-way
	gler.update(ui)
	advance(ui, 150)
	got := make(map[u32]int, context.temp_allocator)
	for ev in gler.poll(ui) {
		if ev.kind == .Transition_End && ev.prop == .Width do got[ev.node.index] += 1
	}
	testing.expect_value(t, got[gler.find(ui, "a").index], 1) // a: the one it ran to the end (the first was cancelled)
	testing.expect_value(t, got[gler.find(ui, "b").index], 0)
	testing.expect_value(t, got[gler.find(ui, "c").index], 0)
	testing.expect_value(t, got[gler.find(ui, "e").index], 1) // e: its width back down ran to its end
}

// Properties CSS lists as animatable (letter-spacing, word-spacing,
// text-indent, tab-size, font-stretch, z-index, order, text-decoration-color
// and -thickness) transition: halfway, the value is the middle one.
@(test)
transition_text_and_integer_properties :: proc(t: ^testing.T) {
	ui := new_ui(`
#a { transition: all 100ms linear; letter-spacing: 0px; word-spacing: 2px; text-indent: 10px; font-stretch: 100%; position: relative; z-index: 2; order: 0; tab-size: 4;
	text-decoration: underline 2px #000000 }
#a.on { letter-spacing: 4px; word-spacing: 10px; text-indent: 30px; font-stretch: 150%; z-index: 6; order: 5; tab-size: 8; text-decoration-color: #ffffff; text-decoration-thickness: 6px }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.text("x", id = "a")}))
	gler.update(ui)
	a := gler.find(ui, "a")
	gler.set_class(ui, a, "on", true)
	gler.update(ui)
	gler.step_clock(ui, 50)
	gler.update(ui)
	s := gler.computed_style(ui, a)
	testing.expect_value(t, s.letter_spacing, 2)
	testing.expect_value(t, s.word_spacing, 6)
	testing.expect_value(t, s.text_indent, gler.Length{20, .Px})
	testing.expect_value(t, s.font_stretch, 125)
	testing.expect_value(t, s.z_index, 4)
	testing.expect_value(t, s.order, 3) // 2.5 rounds
	testing.expect_value(t, s.tab_size, gler.Length{6, .Auto})
	testing.expect_value(t, s.decoration.color, gler.Color{128, 128, 128, 255})
	testing.expect_value(t, s.decoration.thickness, gler.Length{4, .Px})
	// The decorations in effect (what paints) move with it.
	rec := gler.computed_records(ui, a)
	testing.expect_value(t, rec.decorations.items[rec.decorations.count - 1].color, gler.Color{128, 128, 128, 255})
	gler.settle_clock(ui)
	gler.update(ui)
	s = gler.computed_style(ui, a)
	testing.expect_value(t, s.z_index, 6)
	testing.expect_value(t, s.decoration.color, gler.Color{255, 255, 255, 255})
}

// Shadow and filter lists of different lengths interpolate, the shorter one
// padded with neutral entries (CSS): `none` to a shadow grows it from a
// transparent zero one; blur() to blur() brightness() grows brightness from 1.
@(test)
transition_pads_shorter_shadow_and_filter_lists :: proc(t: ^testing.T) {
	ui := new_ui(`
.b { transition: all 100ms linear; box-shadow: none; filter: blur(2px) }
.b.on { box-shadow: 10px 20px 30px 4px #000000; filter: blur(4px) brightness(2) }
.c { transition: box-shadow 100ms linear; box-shadow: 0 0 0 #000000, inset 8px 8px 0 #ffffff }
.c.on { box-shadow: 10px 10px 10px #000000 }
.d { transition: box-shadow 100ms linear; box-shadow: inset 0 0 0 #000000 }
.d.on { box-shadow: 10px 10px 10px #000000 }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "b", class = "b"), gler.col(id = "c", class = "c"), gler.col(id = "d", class = "d")}))
	gler.update(ui)
	for id in ([]string{"b", "c", "d"}) do gler.set_class(ui, gler.find(ui, id), "on", true)
	gler.update(ui)
	gler.step_clock(ui, 50)
	gler.update(ui)
	rec := gler.computed_records(ui, gler.find(ui, "b"))
	testing.expect_value(t, rec.shadows.count, 1)
	testing.expect_value(t, rec.shadows.items[0].offset, [2]f32{5, 10})
	testing.expect_value(t, rec.shadows.items[0].blur, 15)
	testing.expect_value(t, rec.shadows.items[0].spread, 2)
	testing.expect_value(t, rec.shadows.items[0].color, gler.Color{0, 0, 0, 128})
	testing.expect_value(t, rec.filter.count, 2)
	testing.expect_value(t, rec.filter.ops[0].amount, 3) // blur 2 to 4
	testing.expect_value(t, rec.filter.ops[1].amount, 1.5) // brightness 1 to 2
	// Two shadows to one: the second shrinks away (it stays a list of two
	// while it moves, and the inset one keeps its inset).
	rec = gler.computed_records(ui, gler.find(ui, "c"))
	testing.expect_value(t, rec.shadows.count, 2)
	testing.expect(t, !rec.shadows.items[0].inset && rec.shadows.items[1].inset, "insets as the longer list has them")
	testing.expect_value(t, rec.shadows.items[1].offset, [2]f32{4, 4})
	// An inset shadow and an outer one do not match: it changes at once.
	rec = gler.computed_records(ui, gler.find(ui, "d"))
	testing.expect_value(t, rec.shadows.count, 1)
	testing.expect_value(t, rec.shadows.items[0].offset, [2]f32{10, 10})
	gler.settle_clock(ui)
	gler.update(ui)
	rec = gler.computed_records(ui, gler.find(ui, "c"))
	testing.expect_value(t, rec.shadows.count, 1)
	testing.expect_value(t, gler.transitions_running(ui, gler.find(ui, "c")), 0)
	testing.expect_value(t, gler.computed_records(ui, gler.find(ui, "b")).filter.count, 2)
}

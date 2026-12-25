package gler_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "../gler"

@(private = "file")
opacity :: proc(ui: ^gler.UI, id: string) -> f32 {
	return gler.computed_style(ui, gler.find(ui, id)).opacity
}

@(private = "file")
near :: proc(a, b: f32) -> bool {
	return abs(a - b) < 1e-3
}

@(test)
animation_runs_through_keyframes :: proc(t: ^testing.T) {
	ui := new_ui(`
@keyframes fade {
  from { opacity: 0 }
  50% { opacity: 1; animation-timing-function: steps(2, end) }
  to { opacity: 0.5 }
}
#a { width: 10px; height: 10px; animation: fade 200ms linear 2 alternate }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "a")}))
	gler.update(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	a := gler.find(ui, "a")
	testing.expect_value(t, gler.animations_running(ui, a), 1)
	testing.expect(t, near(opacity(ui, "a"), 0)) // starts at its first keyframe
	gler.step_clock(ui, 50)
	gler.update(ui)
	testing.expect(t, near(opacity(ui, "a"), 0.5)) // linear 0 → 1 over the first half
	gler.step_clock(ui, 60)
	gler.update(ui)
	testing.expect(t, near(opacity(ui, "a"), 1)) // 55%: the 50% keyframe's steps(2) holds 1
	gler.step_clock(ui, 50)
	gler.update(ui)
	testing.expect(t, near(opacity(ui, "a"), 0.75)) // 80%: second step
	// The second iteration alternates: back from the end.
	gler.step_clock(ui, 90)
	gler.update(ui)
	testing.expect(t, near(opacity(ui, "a"), 0.75)) // 250ms: iteration 2 at 25%, reversed = 75%, past the step
	tree := gler.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, "#a animating"), "%s", tree)
	// Over (fill none): the underlying value comes back and nothing ticks.
	gler.settle_clock(ui)
	gler.update(ui)
	testing.expect_value(t, opacity(ui, "a"), 1)
	testing.expect_value(t, gler.animations_running(ui, a), 0)
}

@(test)
animation_fill_delay_and_play_state :: proc(t: ^testing.T) {
	ui := new_ui(`
@keyframes slide { from { margin-left: 0 } to { margin-left: 100px } }
#a { animation: slide 100ms linear 50ms both }
#b { animation: slide 100ms linear forwards }
#b.hold { animation-play-state: paused }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "a"), gler.col(id = "b")}))
	gler.update(ui)
	margin :: proc(ui: ^gler.UI, id: string) -> f32 {return gler.computed_style(ui, gler.find(ui, id)).margin[3]}
	testing.expect(t, near(margin(ui, "a"), 0)) // backwards fill during the delay
	gler.step_clock(ui, 50)
	gler.update(ui)
	testing.expect(t, near(margin(ui, "b"), 50))
	gler.set_class(ui, gler.find(ui, "b"), "hold", true)
	gler.update(ui)
	gler.step_clock(ui, 30)
	gler.update(ui)
	testing.expect(t, near(margin(ui, "b"), 50)) // paused: time stands still
	testing.expect(t, near(margin(ui, "a"), 30))
	gler.set_class(ui, gler.find(ui, "b"), "hold", false)
	gler.update(ui)
	gler.step_clock(ui, 20)
	gler.update(ui)
	testing.expect(t, near(margin(ui, "b"), 70))
	gler.settle_clock(ui)
	gler.update(ui)
	testing.expect(t, near(margin(ui, "a"), 100)) // forwards fill keeps the end
	testing.expect(t, near(margin(ui, "b"), 100))
	// Layout follows the animated margin.
	testing.expect(t, near(gler.rect(ui, gler.find(ui, "b")).x, 100))
}

@(test)
animation_restarts_on_rename_and_stops_on_removal :: proc(t: ^testing.T) {
	ui := new_ui(`
@keyframes grow { from { width: 10px } to { width: 110px } }
@keyframes spin { to { transform: rotate(360deg) } }
#a { width: 50px; height: 10px; animation: grow 100ms linear infinite }
#a.off { animation: none }
#a.spin { animation: spin 100ms linear infinite }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "a")}))
	a := gler.find(ui, "a")
	gler.update(ui)
	gler.step_clock(ui, 30)
	gler.update(ui)
	testing.expect(t, near(gler.rect(ui, a).w, 40))
	gler.settle_clock(ui) // endless animations do not hold the clock back
	gler.update(ui)
	gler.set_class(ui, a, "spin", true)
	gler.update(ui)
	gler.step_clock(ui, 25)
	gler.update(ui)
	op := gler.computed_records(ui, a).transform.list.ops[0]
	testing.expectf(t, op.kind == .Rotate && near(op.v[0], 90), "spin at 25%%: %v", op) // from none = rotate(0)
	testing.expect_value(t, gler.rect(ui, a).w, 50) // the width animation ended with its name
	gler.set_class(ui, a, "spin", false)
	gler.set_class(ui, a, "off", true)
	gler.update(ui)
	testing.expect_value(t, gler.animations_running(ui, a), 0)
	testing.expect_value(t, gler.computed_records(ui, a).transform.list.count, 0)
}

@(test)
animation_values_are_validated :: proc(t: ^testing.T) {
	good := []string {
		"@keyframes k { 0%, 50% { opacity: 0 } to { opacity: 1 } } #x { animation: k 1s }",
		"@keyframes \"quoted name\" { from { color: red } } #x { animation-name: \"quoted name\" }",
		"#x { animation: 1s ease-in 200ms infinite alternate-reverse both paused slide, none }",
		"#x { animation-iteration-count: 2.5, infinite; animation-direction: reverse }",
		"@keyframes k { from { width: 10px !important } } #x { animation-name: k }", // ignored, as CSS
	}
	bad := []string {
		"@media screen { @keyframes k { from { opacity: 0 } } }",
		"@keyframes none { from { opacity: 0 } }",
		"@keyframes k { 120% { opacity: 0 } }",
		"@keyframes k { from { opacity: 0 } middle { opacity: 1 } }",
		"@keyframes k { from { animation-duration: 1s } }",
		"@keyframes k { from { opacity: var(--o) } }",
		"#x { animation: 1s 2s 3s k }",
		"#x { animation-iteration-count: -1 }",
		"#x { color: \"red\" }", // strings reach the typed parsers, which reject them
		"#x { width: \"10px\" }",
		"#x { animation-fill-mode: sideways }",
	}
	for src in good {
		ui := new_ui(src, {100, 100})
		testing.expectf(t, len(gler.style_errors(ui)) == 0, "%s: %v", src, gler.style_errors(ui))
		gler.destroy(ui)
	}
	for src in bad {
		ui := new_ui(src, {100, 100})
		testing.expectf(t, len(gler.style_errors(ui)) == 1, "%s should fail once, got %v", src, gler.style_errors(ui))
		gler.destroy(ui)
	}
}

// Nothing runs inside a display: none subtree: its animations end (a hidden
// equalizer bar must not redraw the app every refresh) and start over when it
// is shown, as in a browser.
@(test)
animation_hidden_by_an_ancestor_is_cancelled :: proc(t: ^testing.T) {
	ui := new_ui(`
@keyframes fade { from { opacity: 0 } to { opacity: 1 } }
#page.hidden { display: none }
#bar { width: 10px; height: 10px; animation: fade 1s linear infinite }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "page", class = "hidden", children = {
		gler.col(id = "track", children = {gler.col(id = "bar")}),
	}))
	gler.update(ui)
	page, bar := gler.find(ui, "page"), gler.find(ui, "bar")
	testing.expect_value(t, gler.animations_running(ui, bar), 0) // two levels below the display: none
	gler.step_clock(ui, 400)
	testing.expect(t, !gler.update(ui)) // time passing is no frame

	gler.set_class(ui, page, "hidden", false)
	gler.update(ui)
	testing.expect_value(t, gler.animations_running(ui, bar), 1)
	testing.expect(t, near(opacity(ui, "bar"), 0)) // from its first keyframe
	gler.step_clock(ui, 250)
	gler.update(ui)
	testing.expect(t, near(opacity(ui, "bar"), 0.25))

	// Hidden again: the animation ends, the underlying value comes back.
	gler.set_class(ui, page, "hidden", true)
	gler.update(ui)
	testing.expect_value(t, gler.animations_running(ui, bar), 0)
	testing.expect_value(t, opacity(ui, "bar"), 1)
	// ...and shown, it starts over (not 500 ms in).
	gler.step_clock(ui, 500)
	gler.set_class(ui, page, "hidden", false)
	gler.update(ui)
	gler.step_clock(ui, 100)
	gler.update(ui)
	testing.expect(t, near(opacity(ui, "bar"), 0.1))

	// While it runs a frame is due every refresh; hidden, none.
	gler.run_clock(ui)
	due := gler.anim_next_ms(ui)
	testing.expectf(t, due > 0 && due <= 16, "shown: next frame in %d ms", due)
	gler.set_class(ui, page, "hidden", true)
	gler.update(ui)
	testing.expect_value(t, gler.anim_next_ms(ui), -1)
}

// An animation in its delay changes nothing until it starts (fill none, or
// backwards holding its first keyframe): the loop sleeps until then instead of
// drawing a frame every refresh.
@(test)
animation_delay_wakes_at_its_start :: proc(t: ^testing.T) {
	ui := new_ui(`
@keyframes fade { from { opacity: 0 } to { opacity: 1 } }
#a { width: 10px; height: 10px; animation: fade 1s linear 2s }
#b { width: 10px; height: 10px; animation: fade 1s linear 3s backwards }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "a"), gler.col(id = "b")}))
	gler.update(ui)
	testing.expect(t, near(opacity(ui, "b"), 0)) // backwards fill holds the first keyframe

	gler.run_clock(ui)
	next := gler.anim_next_ms(ui) // the earlier start: a's, 2 s in
	testing.expectf(t, next > 1000 && next <= 2000, "next frame in %d ms, want its start in 2000", next)

	gler.step_clock(ui, 1500)
	testing.expect(t, !gler.update(ui)) // still in the delay: no frame
	gler.step_clock(ui, 600)
	testing.expect(t, gler.update(ui))
	testing.expect(t, near(opacity(ui, "a"), 0.1))
	testing.expect(t, near(opacity(ui, "b"), 0)) // b still waits, holding
	gler.run_clock(ui)
	next = gler.anim_next_ms(ui)
	testing.expectf(t, next > 0 && next <= 16, "a moves: next frame in %d ms", next)
}

// The clock moving an animation changes no selector match and no cascaded
// value: a :has() or a sibling combinator in a sheet must not widen its
// frames, which advance the animation without cascading (every frame of a
// spinner would cascade the whole tree).
@(test)
animation_tick_restyles_only_the_animated_node :: proc(t: ^testing.T) {
	sheets := []string {
		"#never:has(> #nothing) { opacity: 0.5 }", // restyle widens to the root
		".x + .y { opacity: 0.5 }", // ...to the parent's subtree
	}
	for rules in sheets {
		ui := new_ui(strings.concatenate({`
@keyframes fade { from { opacity: 0 } to { opacity: 1 } }
#spin { width: 10px; height: 10px; animation: fade 1s linear infinite }
`, rules}, context.temp_allocator))
		defer gler.destroy(ui)
		kids := make([dynamic]gler.Desc, context.temp_allocator)
		for _ in 0 ..< 20 do append(&kids, gler.col(class = "x"), gler.col(class = "y"))
		gler.mount(ui, gler.col(children = {
			gler.col(id = "wrap", children = {gler.col(id = "spin"), gler.col(class = "x"), gler.col(class = "y")}),
			gler.col(children = kids[:]),
		}))
		gler.update(ui)
		before, cascades := ui.nodes_styled, ui.cascades
		gler.step_clock(ui, 250)
		testing.expect(t, gler.update(ui))
		testing.expectf(t, ui.nodes_styled == before && ui.cascades == cascades, "%s: %d node styles, %d cascades for one animation frame", rules, ui.nodes_styled - before, ui.cascades - cascades)
		testing.expect(t, near(opacity(ui, "spin"), 0.25))
	}
}

// rem and viewport units inside @keyframes resolve like they do in rules.
@(test)
keyframes_resolve_rem_and_viewport_units :: proc(t: ^testing.T) {
	ui := new_ui(`
@keyframes size { from { width: 10rem; font-size: 2rem; margin-left: 25vw } to { width: 10rem; font-size: 2rem; margin-left: 25vw } }
@keyframes move { from { transform: translateX(50vw) } to { transform: translateX(50vw) } }
:root { font-size: 20px }
#a { height: 10px; animation: size 100ms linear forwards }
#b { width: 10px; height: 10px; animation: move 100ms linear forwards }
`, {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "a"), gler.col(id = "b")}))
	gler.update(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	a := gler.computed_style(ui, gler.find(ui, "a"))
	testing.expect_value(t, a.width, gler.Length{200, .Px})
	testing.expect_value(t, a.font_size, 40)
	testing.expect_value(t, a.margin[3], 100)
	bx := gler.computed_records(ui, gler.find(ui, "b")).transform.list
	testing.expect_value(t, bx.ops[0].v[0], 200)
	testing.expect_value(t, bx.ops[0].units[0], gler.Length_Unit.Px)
	gler.step_clock(ui, 50)
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "a")).width, gler.Length{200, .Px})
}

// An endless animation with no duration is over at once, at its end state.
@(test)
zero_duration_infinite_animation_ends_at_100_percent :: proc(t: ^testing.T) {
	ui := new_ui(`
@keyframes grow { from { margin-left: 10px } to { margin-left: 50px } }
#a { animation: grow 0s infinite forwards }
#b { margin-left: 3px; animation: grow 0s infinite }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "a"), gler.col(id = "b")}))
	gler.update(ui)
	gler.step_clock(ui, 10)
	gler.update(ui)
	margin :: proc(ui: ^gler.UI, id: string) -> f32 {return gler.computed_style(ui, gler.find(ui, id)).margin[3]}
	testing.expect_value(t, margin(ui, "a"), 50) // forwards: the last keyframe
	testing.expect_value(t, margin(ui, "b"), 3) // no fill: nothing
	testing.expect_value(t, gler.animations_running(ui, gler.find(ui, "a")), 0)
}

// Percentage paddings and margins animate (a mix of px and %, as calc()
// would), and layout keeps the animated value; `padding: inherit` follows
// its parent's animation.
@(test)
keyframes_animate_percent_paddings :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { width: 200px; height: 200px; align-items: flex-start }
@keyframes grow { from { padding-left: 0% } to { padding-left: 50% } }
@keyframes mix { from { margin-left: 20px } to { margin-left: 10% } }
#p { width: 200px; animation: grow 1s linear }
#c { padding-left: inherit; height: 10px }
#m { width: 10px; height: 10px; animation: mix 1s linear }
`, {200, 200})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.col(id = "p", children = {gler.col(id = "c")}), gler.col(id = "m")}))
	gler.update(ui)
	gler.step_clock(ui, 500)
	gler.update(ui)
	p, c, m := gler.find(ui, "p"), gler.find(ui, "c"), gler.find(ui, "m")
	// 25% of the 200px containing block.
	testing.expect_value(t, gler.computed_style(ui, p).padding[3], 50)
	// #c inherits 25%, of its own containing block (#p's content box: 150px).
	testing.expect_value(t, gler.computed_style(ui, c).padding[3], 37.5)
	// Halfway from 20px to 10% (20px): 10px + 5%.
	testing.expect_value(t, gler.computed_style(ui, m).margin[3], 20)
	gler.step_clock(ui, 250)
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, p).padding[3], 75)
	testing.expect_value(t, gler.computed_style(ui, m).margin[3], 20)
}

// The keyframes an animation names go (their sheet is removed) while the
// name stays: the animation ends and wakes nothing; when they come back it
// starts over. A definition in another sheet still in place keeps it going.
@(test)
animation_ends_when_its_keyframes_go :: proc(t: ^testing.T) {
	ui := new_ui(`#a { width: 50px; height: 10px; animation: grow 100ms linear infinite }`)
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "frames.css", `@keyframes grow { from { width: 10px } to { width: 110px } }`)
	gler.mount(ui, gler.col(children = {gler.col(id = "a")}))
	a := gler.find(ui, "a")
	gler.update(ui)
	gler.step_clock(ui, 30)
	gler.update(ui)
	testing.expect_value(t, gler.animations_running(ui, a), 1)
	testing.expect(t, near(gler.rect(ui, a).w, 40))

	gler.remove_stylesheet(ui, "frames.css")
	gler.update(ui)
	testing.expect_value(t, gler.animations_running(ui, a), 0)
	testing.expect_value(t, gler.rect(ui, a).w, 50)
	gler.run_clock(ui)
	testing.expect_value(t, gler.anim_next_ms(ui), -1)
	gler.pause_clock(ui)

	gler.add_stylesheet(ui, "frames.css", `@keyframes grow { from { width: 10px } to { width: 110px } }`)
	gler.update(ui)
	testing.expect_value(t, gler.animations_running(ui, a), 1)
	gler.step_clock(ui, 50)
	gler.update(ui)
	testing.expect(t, near(gler.rect(ui, a).w, 60)) // started over when it came back

	// A second definition keeps it going when the first goes.
	gler.add_stylesheet(ui, "more.css", `@keyframes grow { from { width: 20px } to { width: 120px } }`)
	gler.update(ui)
	gler.remove_stylesheet(ui, "more.css")
	gler.update(ui)
	testing.expect_value(t, gler.animations_running(ui, a), 1)
}

// An endless animation keeps its phase after weeks of clock time: at
// 2,097,152,300 ms a 1 s linear fade is 30% through (alternating: 70% on an
// odd iteration).
@(test)
long_running_animation_keeps_its_phase :: proc(t: ^testing.T) {
	ui := new_ui(`
@keyframes fade { from { opacity: 0 } to { opacity: 1 } }
#n { animation: fade 1s linear infinite }
#a { animation: fade 1s linear infinite alternate }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "n"), gler.col(id = "a")}))
	gler.update(ui)
	gler.step_clock(ui, 2_097_152_300)
	gler.update(ui)
	testing.expectf(t, abs(gler.computed_style(ui, gler.find(ui, "n")).opacity - 0.3) < 0.002, "normal: %v", gler.computed_style(ui, gler.find(ui, "n")).opacity)
	testing.expectf(t, abs(gler.computed_style(ui, gler.find(ui, "a")).opacity - 0.3) < 0.002, "alternate, even iteration: %v", gler.computed_style(ui, gler.find(ui, "a")).opacity)
	gler.step_clock(ui, 1000)
	gler.update(ui)
	testing.expectf(t, abs(gler.computed_style(ui, gler.find(ui, "a")).opacity - 0.7) < 0.002, "alternate, odd iteration: %v", gler.computed_style(ui, gler.find(ui, "a")).opacity)
}

// Animation_Iteration and Animation_End events (`text`: the keyframes' name):
// one per iteration after the first, one at the end of a finite run; none
// for an endless one's end, a paused animation, or one that was cut short.
@(test)
animation_events_report_iterations_and_the_end :: proc(t: ^testing.T) {
	ui := new_ui(`
@keyframes slide { from { margin-left: 0px } to { margin-left: 10px } }
.a { height: 10px; width: 10px; animation: slide 100ms linear 50ms 3 }
.inf { animation-iteration-count: infinite }
.p { animation-play-state: paused }
.gone { display: none }
`)
	defer gler.destroy(ui)
	ids := []string{"a", "inf", "p", "gone"}
	kids := make([]gler.Desc, len(ids), context.temp_allocator)
	for id, k in ids do kids[k] = gler.col(id = id, class = "a" if id == "a" else fmt.tprintf("a %s", id))
	gler.mount(ui, gler.col(children = kids))
	gler.update(ui)
	clear(&ui.events)
	log: [4][dynamic]string
	for &l in log do l = make([dynamic]string, context.temp_allocator)
	step :: proc(ui: ^gler.UI, ms: i64, log: ^[4][dynamic]string) {
		gler.step_clock(ui, ms)
		gler.update(ui)
		for ev in gler.poll(ui) {
			for id, k in ([]string{"a", "inf", "p", "gone"}) do if gler.find(ui, id) == ev.node {
				#partial switch ev.kind {
				case .Animation_Iteration: append(&log[k], fmt.tprintf("iteration %d %s", ev.index, ev.text))
				case .Animation_End:       append(&log[k], fmt.tprintf("end %s", ev.text))
				}
			}
		}
		clear(&ui.events)
	}
	step(ui, 40, &log) // inside the delay
	step(ui, 10, &log) // 50: the first iteration begins: no event
	step(ui, 100, &log) // 150: the second
	step(ui, 100, &log) // 250: the third
	step(ui, 100, &log) // 350: over (50 + 3 * 100)
	step(ui, 500, &log) // 850: the endless one is at its eighth, the finished one silent
	testing.expect_value(t, strings.join(log[0][:], "|", context.temp_allocator), "iteration 1 slide|iteration 2 slide|end slide")
	testing.expect_value(t, strings.join(log[1][:], "|", context.temp_allocator), "iteration 1 slide|iteration 2 slide|iteration 3 slide|iteration 8 slide")
	testing.expect_value(t, len(log[2]), 0)
	testing.expect_value(t, len(log[3]), 0)
}

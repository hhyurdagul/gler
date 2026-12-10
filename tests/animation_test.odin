package skald_tests

import "core:strings"
import "core:testing"
import sk "../skald"

@(private = "file")
opacity :: proc(ui: ^sk.UI, id: string) -> f32 {
	return sk.computed_style(ui, sk.find(ui, id)).opacity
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.col(id = "a")}))
	sk.update(ui)
	testing.expect_value(t, len(sk.style_errors(ui)), 0)
	a := sk.find(ui, "a")
	testing.expect_value(t, sk.animations_running(ui, a), 1)
	testing.expect(t, near(opacity(ui, "a"), 0)) // starts at its first keyframe
	sk.step_clock(ui, 50)
	sk.update(ui)
	testing.expect(t, near(opacity(ui, "a"), 0.5)) // linear 0 → 1 over the first half
	sk.step_clock(ui, 60)
	sk.update(ui)
	testing.expect(t, near(opacity(ui, "a"), 1)) // 55%: the 50% keyframe's steps(2) holds 1
	sk.step_clock(ui, 50)
	sk.update(ui)
	testing.expect(t, near(opacity(ui, "a"), 0.75)) // 80%: second step
	// The second iteration alternates: back from the end.
	sk.step_clock(ui, 90)
	sk.update(ui)
	testing.expect(t, near(opacity(ui, "a"), 0.75)) // 250ms: iteration 2 at 25%, reversed = 75%, past the step
	tree := sk.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, "#a animating"), "%s", tree)
	// Over (fill none): the underlying value comes back and nothing ticks.
	sk.settle_clock(ui)
	sk.update(ui)
	testing.expect_value(t, opacity(ui, "a"), 1)
	testing.expect_value(t, sk.animations_running(ui, a), 0)
}

@(test)
animation_fill_delay_and_play_state :: proc(t: ^testing.T) {
	ui := new_ui(`
@keyframes slide { from { margin-left: 0 } to { margin-left: 100px } }
#a { animation: slide 100ms linear 50ms both }
#b { animation: slide 100ms linear forwards }
#b.hold { animation-play-state: paused }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.col(id = "a"), sk.col(id = "b")}))
	sk.update(ui)
	margin :: proc(ui: ^sk.UI, id: string) -> f32 {return sk.computed_style(ui, sk.find(ui, id)).margin[3]}
	testing.expect(t, near(margin(ui, "a"), 0)) // backwards fill during the delay
	sk.step_clock(ui, 50)
	sk.update(ui)
	testing.expect(t, near(margin(ui, "b"), 50))
	sk.set_class(ui, sk.find(ui, "b"), "hold", true)
	sk.update(ui)
	sk.step_clock(ui, 30)
	sk.update(ui)
	testing.expect(t, near(margin(ui, "b"), 50)) // paused: time stands still
	testing.expect(t, near(margin(ui, "a"), 30))
	sk.set_class(ui, sk.find(ui, "b"), "hold", false)
	sk.update(ui)
	sk.step_clock(ui, 20)
	sk.update(ui)
	testing.expect(t, near(margin(ui, "b"), 70))
	sk.settle_clock(ui)
	sk.update(ui)
	testing.expect(t, near(margin(ui, "a"), 100)) // forwards fill keeps the end
	testing.expect(t, near(margin(ui, "b"), 100))
	// Layout follows the animated margin.
	testing.expect(t, near(sk.rect(ui, sk.find(ui, "b")).x, 100))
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
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.col(id = "a")}))
	a := sk.find(ui, "a")
	sk.update(ui)
	sk.step_clock(ui, 30)
	sk.update(ui)
	testing.expect(t, near(sk.rect(ui, a).w, 40))
	sk.settle_clock(ui) // endless animations do not hold the clock back
	sk.update(ui)
	sk.set_class(ui, a, "spin", true)
	sk.update(ui)
	sk.step_clock(ui, 25)
	sk.update(ui)
	op := sk.computed_style(ui, a).transform.ops[0]
	testing.expectf(t, op.kind == .Rotate && near(op.v[0], 90), "spin at 25%%: %v", op) // from none = rotate(0)
	testing.expect_value(t, sk.rect(ui, a).w, 50) // the width animation ended with its name
	sk.set_class(ui, a, "spin", false)
	sk.set_class(ui, a, "off", true)
	sk.update(ui)
	testing.expect_value(t, sk.animations_running(ui, a), 0)
	testing.expect_value(t, sk.computed_style(ui, a).transform.count, 0)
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
		testing.expectf(t, len(sk.style_errors(ui)) == 0, "%s: %v", src, sk.style_errors(ui))
		sk.destroy(ui)
	}
	for src in bad {
		ui := new_ui(src, {100, 100})
		testing.expectf(t, len(sk.style_errors(ui)) == 1, "%s should fail once, got %v", src, sk.style_errors(ui))
		sk.destroy(ui)
	}
}

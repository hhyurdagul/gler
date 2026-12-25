package gler_tests

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "../gler"
import raster "../gler/raster"

// An animation frame advances transitions and animations on each node's
// stored cascaded style instead of cascading again, and restyles the
// subtree only where the moving values reach other nodes' styles. Each scene
// runs in two UIs through the same history: one as an app runs, the other
// restyling its whole tree on every frame (a class no rule matches flips
// on the root), so every style there comes from a full cascade. After each
// step every node's computed style and the CPU render must be the same.

@(private = "file")
Tick_Step :: struct {
	ms:     i64,
	action: proc(ui: ^gler.UI), // nil: a frame where only the clock moved
}

// How a scene's frames where only the clock moved must be computed.
@(private = "file")
Tick_Path :: enum {
	Fast,    // never a cascade
	Restyle, // the animated subtree is restyled (some frame cascades)
}

@(private = "file")
Tick_Scene :: struct {
	name:  string,
	css:   string,
	steps: []Tick_Step,
	path:  Tick_Path,
}

@(private = "file")
compare_nodes :: proc(t: ^testing.T, scene, at: string, fast, full: ^gler.UI, a, b: gler.Node) {
	what := gler.node_id(fast, a)
	testing.expectf(t, same_style_across(fast, full, a, b), "%s, %s: #%s (%v) style differs from a full cascade", scene, at, what, gler.node_kind(fast, a))
	testing.expectf(t, gler.transitions_running(fast, a) == gler.transitions_running(full, b), "%s, %s: #%s transitions differ", scene, at, what)
	testing.expectf(t, gler.animations_running(fast, a) == gler.animations_running(full, b), "%s, %s: #%s animations differ", scene, at, what)
	ka, kb := gler.children(fast, a), gler.children(full, b)
	if !testing.expectf(t, len(ka) == len(kb), "%s, %s: #%s has %d children, %d in the full cascade", scene, at, what, len(ka), len(kb)) do return
	for c, k in ka do compare_nodes(t, scene, at, fast, full, c, kb[k])
}

@(private = "file")
run_scene :: proc(t: ^testing.T, sc: Tick_Scene) {
	fast := new_ui(sc.css, {160, 120})
	defer gler.destroy(fast)
	full := new_ui(sc.css, {160, 120})
	defer gler.destroy(full)
	// The twin's root class flips every step; a rule testing it before a
	// descendant combinator (with a custom property nothing reads) makes
	// that restyle the whole tree.
	gler.add_stylesheet(full, "full-cascade.css", ".full-cascade * { --full-cascade: 1 }")
	testing.expectf(t, len(gler.style_errors(fast)) == 0, "%s: %v", sc.name, gler.style_errors(fast))
	mount_boxes(fast)
	mount_boxes(full)
	gler.update(fast)
	gler.update(full)
	flip := false
	restyled := false
	for step, k in sc.steps {
		at := fmt.tprintf("step %d (+%d ms%s)", k, step.ms, ", action" if step.action != nil else "")
		if step.action != nil {
			step.action(fast)
			step.action(full)
		}
		gler.step_clock(fast, step.ms)
		gler.step_clock(full, step.ms)
		flip = !flip
		gler.set_class(full, gler.root(full), "full-cascade", flip)
		before := fast.cascades
		before_full := full.cascades
		gler.update(fast)
		gler.update(full)
		// Every node of the twin cascaded again: it is a full cascade.
		nodes := count_nodes(full, gler.root(full))
		testing.expectf(t, int(full.cascades - before_full) >= nodes, "%s, %s: the twin cascaded %d times for %d nodes", sc.name, at, full.cascades - before_full, nodes)
		if step.action == nil {
			cascades := fast.cascades - before
			if sc.path == .Fast do testing.expectf(t, cascades == 0, "%s, %s: %d cascades on an animation frame", sc.name, at, cascades)
			restyled ||= cascades > 0
		}
		compare_nodes(t, sc.name, at, fast, full, gler.root(fast), gler.root(full))
		a := gler.render(fast)
		defer raster.destroy_canvas(&a)
		b := gler.render(full)
		defer raster.destroy_canvas(&b)
		testing.expectf(t, slice.equal(a.pixels, b.pixels), "%s, %s: the render differs from a full cascade", sc.name, at)
	}
	if sc.path == .Restyle do testing.expectf(t, restyled, "%s: no animation frame restyled", sc.name)
}

@(private = "file")
count_nodes :: proc(ui: ^gler.UI, n: gler.Node) -> int {
	count := 1
	for c in gler.children(ui, n) do count += count_nodes(ui, c)
	return count
}

@(private = "file")
ticks :: proc(ms: i64, n: int) -> []Tick_Step {
	out := make([]Tick_Step, n, context.temp_allocator)
	for &s in out do s.ms = ms
	return out
}

@(private = "file")
steps :: proc(parts: ..[]Tick_Step) -> []Tick_Step {
	out := make([dynamic]Tick_Step, context.temp_allocator)
	for p in parts do append(&out, ..p)
	return out[:]
}

@(private = "file")
act :: proc(ms: i64, action: proc(ui: ^gler.UI)) -> []Tick_Step {
	out := make([]Tick_Step, 1, context.temp_allocator)
	out[0] = {ms, action}
	return out
}

@(private = "file")
BOXES :: `
.box { width: 24px; height: 24px; margin: 4px; background: #c03030 }
`

// Each scene's tree: four boxes in a row, the first two with text.
@(private = "file")
mount_boxes :: proc(ui: ^gler.UI) {
	gler.mount(ui, gler.row(id = "wrap", children = {
		gler.col(id = "a", class = "box", children = {gler.text("a", id = "ta")}),
		gler.col(id = "b", class = "box", children = {gler.text("b", id = "tb")}),
		gler.col(id = "c", class = "box"),
		gler.col(id = "d", class = "box"),
	}))
}

@(private = "file")
set :: proc(ui: ^gler.UI, id, class: string, on: bool) {
	gler.set_class(ui, gler.find(ui, id), class, on)
}

@(test)
anim_tick_transform_opacity_rotate_take_the_short_way :: proc(t: ^testing.T) {
	run_scene(t, {
		name = "transforms",
		css = BOXES + `
@keyframes spin { to { rotate: 360deg } }
@keyframes pulse { from { scale: 1 } 50% { scale: 1.5 } to { scale: 0.5 } }
@keyframes fade { from { opacity: 0.2 } to { opacity: 1 } }
@keyframes move { from { transform: translateX(0) } to { transform: translateX(30px) rotate(30deg) } }
#a { animation: spin 400ms linear infinite }
#b { animation: pulse 300ms ease-in-out infinite }
#c { animation: fade 500ms linear infinite alternate }
#d { animation: move 350ms ease infinite }
#wrap:has(> #nothing) { padding: 9px }
`,
		steps = ticks(37, 14),
		path = .Fast,
	})
}

@(test)
anim_tick_inherited_values_restyle_the_subtree :: proc(t: ^testing.T) {
	run_scene(t, {
		name = "color animation",
		css = BOXES + `
@keyframes tint { from { color: #ff0000 } to { color: #0000ff } }
#a { animation: tint 400ms linear infinite }
`,
		steps = ticks(45, 8),
		path = .Restyle,
	})
	run_scene(t, {
		name = "font-size transition",
		css = BOXES + `
#a { font-size: 12px; transition: font-size 300ms linear }
#a.big { font-size: 24px }
`,
		steps = steps(act(0, proc(ui: ^gler.UI) {set(ui, "a", "big", true)}), ticks(40, 9)),
		path = .Restyle,
	})
	run_scene(t, {
		name = "letter-spacing animation",
		css = BOXES + `
@keyframes spread { from { letter-spacing: 0 } to { letter-spacing: 4px } }
#b { animation: spread 300ms linear infinite }
`,
		steps = ticks(45, 8),
		path = .Restyle,
	})
}

@(test)
anim_tick_explicit_inherit_restyles_the_subtree :: proc(t: ^testing.T) {
	run_scene(t, {
		name = "child opacity: inherit",
		css = BOXES + `
@keyframes fade { from { opacity: 0.2 } to { opacity: 1 } }
#a { animation: fade 400ms linear infinite }
#ta { opacity: inherit }
`,
		steps = ticks(45, 8),
		path = .Restyle,
	})
	run_scene(t, {
		name = "child keyframes scale: inherit",
		css = BOXES + `
@keyframes pulse { from { scale: 1 } to { scale: 1.5 } }
@keyframes follow { from { scale: inherit } to { scale: 1 } }
#a { animation: pulse 400ms linear infinite }
#ta { animation: follow 400ms linear infinite }
`,
		steps = ticks(45, 8),
		path = .Restyle,
	})
	run_scene(t, {
		name = "::before opacity: inherit",
		css = BOXES + `
@keyframes fade { from { opacity: 0.2 } to { opacity: 1 } }
#c { animation: fade 400ms linear infinite }
#c::before { content: "x"; width: 8px; height: 8px; background: #0000ff; opacity: inherit }
`,
		steps = ticks(45, 8),
		path = .Restyle,
	})
}

@(test)
anim_tick_with_before_content :: proc(t: ^testing.T) {
	run_scene(t, {
		name = "::before content",
		css = BOXES + `
@keyframes pulse { from { scale: 1 } to { scale: 1.4 } }
@keyframes fade { from { opacity: 0.2 } to { opacity: 1 } }
#c { animation: pulse 300ms linear infinite }
#c::before { content: "x"; width: 8px; height: 8px; background: #0000ff }
#b { animation: fade 300ms linear infinite }
#b::before { content: "»"; color: #00aa00 }
`,
		steps = ticks(40, 9),
		path = .Fast,
	})
}

@(test)
anim_tick_transition_retargeted_mid_flight :: proc(t: ^testing.T) {
	run_scene(t, {
		name = "retargeted transition",
		css = BOXES + `
#a { transition: width 300ms linear, opacity 300ms ease-out, scale 250ms }
#a.wide { width: 90px; opacity: 0.3; scale: 1.2 }
#a.narrow { width: 40px; opacity: 0.6 }
`,
		steps = steps(
			act(0, proc(ui: ^gler.UI) {set(ui, "a", "wide", true)}),
			ticks(40, 3),
			act(10, proc(ui: ^gler.UI) {
				set(ui, "a", "wide", false)
				set(ui, "a", "narrow", true)
			}),
			ticks(45, 8),
		),
		path = .Fast,
	})
}

@(test)
anim_tick_play_state_delay_fill_direction :: proc(t: ^testing.T) {
	run_scene(t, {
		name = "paused and resumed",
		css = BOXES + `
@keyframes pulse { from { scale: 1 } to { scale: 1.5 } }
#a { animation: pulse 300ms linear infinite }
#a.hold { animation-play-state: paused }
`,
		steps = steps(
			ticks(40, 3),
			act(10, proc(ui: ^gler.UI) {set(ui, "a", "hold", true)}),
			ticks(50, 3),
			act(10, proc(ui: ^gler.UI) {set(ui, "a", "hold", false)}),
			ticks(40, 5),
		),
		path = .Fast,
	})
	run_scene(t, {
		name = "delay and fill modes",
		css = BOXES + `
@keyframes fade { from { opacity: 0.2 } to { opacity: 0.9 } }
@keyframes slide { from { translate: 0 } to { translate: 20px 4px } }
#a { animation: fade 200ms linear 100ms backwards }
#b { animation: slide 150ms linear 50ms 2 forwards }
#c { animation: fade 120ms ease-in 30ms both }
`,
		steps = ticks(35, 14),
		path = .Fast,
	})
	run_scene(t, {
		name = "alternate ending",
		css = BOXES + `
@keyframes pulse { from { scale: 1 } to { scale: 1.6 } }
@keyframes spin { from { rotate: 0deg } to { rotate: 90deg } }
#a { animation: pulse 100ms linear 3 alternate forwards }
#b { animation: spin 90ms ease 2 alternate-reverse }
#c { animation: pulse 70ms linear 2.5 alternate both }
`,
		steps = ticks(23, 16),
		path = .Fast,
	})
}

@(test)
anim_tick_tree_and_class_changes :: proc(t: ^testing.T) {
	run_scene(t, {
		name = "removed mid-animation",
		css = BOXES + `
@keyframes pulse { from { scale: 1 } to { scale: 1.5 } }
@keyframes fade { from { opacity: 0.2 } to { opacity: 1 } }
#b, #c { animation: pulse 300ms linear infinite }
.late { animation: fade 200ms linear infinite }
`,
		steps = steps(
			ticks(40, 2),
			act(10, proc(ui: ^gler.UI) {gler.remove(ui, gler.find(ui, "b"))}),
			ticks(40, 2),
			// New nodes take the freed slots: one with nothing running, one animating.
			act(10, proc(ui: ^gler.UI) {
				gler.add(ui, gler.find(ui, "wrap"), gler.col(id = "n1", class = "box"))
				gler.add(ui, gler.find(ui, "wrap"), gler.col(id = "n2", class = "box late"))
			}),
			ticks(40, 5),
		),
		path = .Fast,
	})
	run_scene(t, {
		name = "class change mid-animation",
		css = BOXES + `
@keyframes spin { to { rotate: 360deg } }
#a { animation: spin 400ms linear infinite }
#a.blue { background: #2040c0; width: 40px; scale: 1.2 }
`,
		steps = steps(
			ticks(40, 3),
			act(5, proc(ui: ^gler.UI) {set(ui, "a", "blue", true)}),
			ticks(40, 3),
			act(5, proc(ui: ^gler.UI) {set(ui, "a", "blue", false)}),
			ticks(40, 3),
		),
		path = .Fast,
	})
	run_scene(t, {
		name = "hover transition during an animation",
		css = BOXES + `
@keyframes spin { to { rotate: 360deg } }
#a { animation: spin 400ms linear infinite; transition: background-color 200ms linear, scale 150ms }
#a:hover { background: #2040c0; scale: 1.3 }
`,
		steps = steps(
			ticks(40, 2),
			act(5, proc(ui: ^gler.UI) {
				r := gler.rect(ui, gler.find(ui, "a"))
				gler.pointer_move(ui, {r.x + r.w / 2, r.y + r.h / 2})
			}),
			ticks(40, 3),
			act(5, proc(ui: ^gler.UI) {gler.pointer_move(ui, {150, 110})}),
			ticks(40, 6),
		),
		path = .Fast,
	})
	run_scene(t, {
		name = "keyframes over var() values",
		css = BOXES + `
@keyframes grow { to { scale: 0.5; opacity: 0.4 } }
#wrap { --s: 1.5; --o: 0.8 }
#wrap.big { --s: 2 }
#a { scale: var(--s); opacity: var(--o); animation: grow 300ms linear infinite }
`,
		steps = steps(
			ticks(40, 3),
			act(5, proc(ui: ^gler.UI) {set(ui, "wrap", "big", true)}),
			ticks(40, 5),
		),
		path = .Fast,
	})
}

// An animation frame cascades nothing, whatever the sheets' selectors
// reach; one that must restyle (an inherited value) restyles only the
// animated subtree.
@(test)
anim_tick_cost :: proc(t: ^testing.T) {
	ui := new_ui(`
@keyframes pulse { from { scale: 1 } to { scale: 2 } }
@keyframes tint { from { color: #ff0000 } to { color: #0000ff } }
#never:has(> #nothing) { opacity: 0.5 }
.x + .y { padding: 1px }
#spin { width: 10px; height: 10px; animation: pulse 1s linear infinite }
#fade { width: 10px; height: 10px; opacity: 1; transition: opacity 1s linear }
#fade.on { opacity: 0 }
#tint { animation: tint 1s linear infinite; animation-play-state: paused }
#tint.go { animation-play-state: running }
`, {400, 300})
	defer gler.destroy(ui)
	kids := make([dynamic]gler.Desc, context.temp_allocator)
	for _ in 0 ..< 150 do append(&kids, gler.col(class = "x"), gler.col(class = "y"))
	gler.mount(ui, gler.col(children = {
		gler.col(id = "spin", children = {gler.text("s")}),
		gler.col(id = "fade"),
		gler.col(id = "tint", children = {gler.text("t1"), gler.text("t2")}),
		gler.col(children = kids[:]),
	}))
	gler.update(ui)
	gler.set_class(ui, gler.find(ui, "fade"), "on", true)
	gler.update(ui)
	styled, cascades := ui.nodes_styled, ui.cascades
	gler.step_clock(ui, 250)
	testing.expect(t, gler.update(ui)) // a frame
	testing.expectf(t, ui.nodes_styled == styled, "%d node styles for one animation frame", ui.nodes_styled - styled)
	testing.expectf(t, ui.cascades == cascades, "%d cascades for one animation frame", ui.cascades - cascades)
	testing.expectf(t, abs(gler.computed_records(ui, gler.find(ui, "spin")).transform.scale[0] - 1.25) < 1e-3, "scale %v", gler.computed_records(ui, gler.find(ui, "spin")).transform.scale)
	testing.expectf(t, abs(gler.computed_style(ui, gler.find(ui, "fade")).opacity - 0.75) < 1e-3, "opacity %v", gler.computed_style(ui, gler.find(ui, "fade")).opacity)

	// A color animation restyles its node and its text children, no more.
	gler.set_class(ui, gler.find(ui, "tint"), "go", true)
	gler.update(ui)
	styled = ui.nodes_styled
	gler.step_clock(ui, 250)
	testing.expect(t, gler.update(ui))
	testing.expectf(t, ui.nodes_styled - styled == 3, "%d node styles for a color animation frame", ui.nodes_styled - styled)
	tree := gler.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, "#spin animating"), "%s", tree)
}

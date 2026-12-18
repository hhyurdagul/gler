package skald_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import sk "../skald"

// Custom properties are computed where they are declared: a var() inside a
// custom property's value is substituted on that element, and descendants
// inherit the result, whatever they define themselves.
@(test)
var_alias_resolves_on_the_declaring_element :: proc(t: ^testing.T) {
	ui := new_ui(`
#p { --a: #ff0000; --b: var(--a) }
#c { --a: #0000ff; color: var(--b) }
#q { --b: var(--a); --a: #00ff00; color: var(--b) }
#d { --a: #0000ff; color: var(--b, #123456) }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "p", children = {sk.col(id = "c"), sk.col(id = "q", children = {sk.col(id = "d")})}))
	sk.update(ui)
	testing.expect_value(t, len(sk.style_errors(ui)), 0)
	// The child's own --a does not reach the alias its parent declared.
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "c")).color, sk.Color{255, 0, 0, 255})
	// Declaration order on one element does not matter.
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "q")).color, sk.Color{0, 255, 0, 255})
	// #d inherits #q's already substituted --b, not its own --a.
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "d")).color, sk.Color{0, 255, 0, 255})
}

// A long chain of custom properties on one element resolves; one past the
// limit is an error instead of exhausting the stack. Each property refers to
// one declared after it, so resolving the first walks the whole chain.
@(test)
var_long_chains_are_capped :: proc(t: ^testing.T) {
	chain :: proc(n: int) -> string {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "#c {")
		for i := n - 1; i >= 1; i -= 1 do fmt.sbprintf(&b, " --v%d: var(--v%d);", i, i - 1)
		fmt.sbprintf(&b, " --v0: #ff0000; color: var(--v%d, #0000ff) }}", n - 1)
		return strings.to_string(b)
	}
	ui := new_ui(chain(500))
	sk.mount(ui, sk.col(id = "c"))
	sk.update(ui)
	testing.expect_value(t, len(sk.style_errors(ui)), 0)
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "c")).color, sk.Color{255, 0, 0, 255})
	sk.destroy(ui)

	ui = new_ui(chain(3000))
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "c"))
	sk.update(ui)
	testing.expect(t, len(sk.style_errors(ui)) > 0)
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "c")).color, sk.Color{0, 0, 255, 255}) // the fallback
}

// An alias redefined on a descendant is substituted there against what that
// element inherits and declares.
@(test)
var_alias_redefined_on_a_descendant :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { --base: #ff0000; --accent: var(--base) }
#c { --base: #0000ff; --accent: var(--base) }
#g { color: var(--accent) }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "c", children = {sk.col(id = "g")}))
	sk.update(ui)
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "g")).color, sk.Color{0, 0, 255, 255})
}

// A restyle below elements that declare custom properties takes theirs as
// they resolved them last; once they change (by the element's own rules or
// by what it inherits), a restyle below sees the new values.
@(test)
var_restyle_below_sees_changed_custom_properties :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { --base: #ff0000 }
:root.blue { --base: #0000ff }
#p { --accent: var(--base) }
#p.green { --accent: #00ff00 }
.leaf.on { color: var(--accent) }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "p", children = {sk.col(id = "mid", children = {sk.col(id = "leaf", class = "leaf")})}))
	sk.update(ui)
	p, leaf := sk.find(ui, "p"), sk.find(ui, "leaf")
	color_after_toggle :: proc(ui: ^sk.UI, leaf: sk.Node) -> sk.Color {
		sk.set_class(ui, leaf, "on", false)
		sk.update(ui)
		sk.set_class(ui, leaf, "on", true)
		sk.update(ui)
		return sk.computed_style(ui, leaf).color
	}
	testing.expect_value(t, color_after_toggle(ui, leaf), sk.Color{255, 0, 0, 255})
	sk.set_class(ui, sk.root(ui), "blue", true)
	sk.update(ui)
	testing.expect_value(t, color_after_toggle(ui, leaf), sk.Color{0, 0, 255, 255})
	sk.set_class(ui, p, "green", true)
	sk.update(ui)
	testing.expect_value(t, color_after_toggle(ui, leaf), sk.Color{0, 255, 0, 255})
	sk.set_class(ui, p, "green", false)
	sk.update(ui)
	testing.expect_value(t, color_after_toggle(ui, leaf), sk.Color{0, 0, 255, 255})
	sk.set_class(ui, sk.root(ui), "blue", false)
	sk.update(ui)
	testing.expect_value(t, color_after_toggle(ui, leaf), sk.Color{255, 0, 0, 255})
}

// A cycle makes its custom properties invalid (a var() with a fallback uses
// it; one without is an error), as in browsers, not an endless expansion.
@(test)
var_cycles_are_invalid :: proc(t: ^testing.T) {
	ui := new_ui(`
#a { --x: var(--y); --y: var(--x); color: var(--x, #00ff00) }
#b { --s: var(--s); color: var(--s, #00ff00) }
#c { --x: var(--y, #ffffff); --y: var(--x, #ffffff); color: var(--x, #00ff00) }
#d { --x: var(--y); --y: var(--x); color: var(--x) }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.col(id = "a"), sk.col(id = "b"), sk.col(id = "c"), sk.col(id = "d")}))
	sk.update(ui)
	green := sk.Color{0, 255, 0, 255}
	for id in ([]string{"a", "b", "c"}) {
		testing.expect_value(t, sk.computed_style(ui, sk.find(ui, id)).color, green)
	}
	// #d: no fallback, so `color` stays inherited.
	testing.expect(t, sk.computed_style(ui, sk.find(ui, "d")).color != green)
	found := false
	for e in sk.style_errors(ui) do found ||= strings.contains(e.message, "depends on itself")
	testing.expectf(t, found, "no cycle error in %v", sk.style_errors(ui))
	testing.expect(t, len(sk.style_errors(ui)) <= 12, "cycles report once per declaration")
}

// Each level of var() uses the one before it many times over; the expansion
// is capped (65536 tokens) and reported, not computed.
@(test)
var_exponential_expansion_is_capped :: proc(t: ^testing.T) {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "#c { --v0: 1px; ")
	for k in 1 ..= 20 {
		fmt.sbprintf(&b, "--v%d:", k)
		for _ in 0 ..< 8 do fmt.sbprintf(&b, " var(--v%d)", k - 1)
		strings.write_string(&b, "; ")
	}
	strings.write_string(&b, "padding: var(--v20); margin: var(--v20, 3px) }")
	ui := new_ui(strings.to_string(b))
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "c"))
	start := time.tick_now()
	sk.update(ui)
	testing.expectf(t, time.duration_milliseconds(time.tick_since(start)) < 2000, "took %v", time.tick_since(start))
	found := false
	for e in sk.style_errors(ui) do found ||= strings.contains(e.message, "65536 tokens")
	testing.expectf(t, found, "no size error in %v", sk.style_errors(ui))
	s := sk.computed_style(ui, sk.find(ui, "c"))
	testing.expect_value(t, s.padding, [4]f32{}) // the invalid property was dropped
	testing.expect_value(t, s.margin[0], 3) // the invalid property used its fallback
}

// An expansion under the cap works.
@(test)
var_large_expansion_under_the_cap :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { --t: 10px; --t8: var(--t) var(--t) var(--t) var(--t) var(--t) var(--t) var(--t) var(--t); --t64: var(--t8) var(--t8) var(--t8) var(--t8) var(--t8) var(--t8) var(--t8) var(--t8) }
#g { display: grid; width: 640px; grid-template-columns: var(--t64) }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "g", children = {sk.col(id = "k")})}))
	sk.update(ui)
	testing.expect_value(t, len(sk.style_errors(ui)), 0)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "k")).w, 10)
}

// --- no growth per restyle ---------------------------------------------------

@(private = "file")
List_Counts :: struct {
	grid, bg, anim, clip: int,
}

@(private = "file")
list_counts :: proc(ui: ^sk.UI) -> List_Counts {
	return {len(ui.grid_lists), len(ui.bg_lists), len(ui.anim_lists), len(ui.clip_shapes)}
}

// Restyles the whole tree `times` times (the root's class toggles).
@(private = "file")
restyle_many :: proc(ui: ^sk.UI, root: sk.Node, times: int) {
	for k in 0 ..< times {
		sk.set_class(ui, root, "alt", k % 2 == 0)
		sk.update(ui)
	}
}

// A value with var() is parsed again on every restyle; it must not add a
// list each time (Grid_Ref used to wrap and point nodes at other grids).
@(test)
var_grid_lists_do_not_grow_per_restyle :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { --ca: 100px 50px; --cb: 30px 20px; --cc: 70px 10px; --areas: "x y"; align-items: start }
#root.alt { color: #010101 }
.box { display: grid; width: 400px }
.a { grid-template-columns: var(--ca) }
.b { grid-template-columns: var(--cb) }
.c { grid-template-columns: var(--cc); grid-auto-rows: var(--cb) }
.d { grid-template-areas: var(--areas) }
`)
	defer sk.destroy(ui)
	kids: [12]sk.Desc
	classes := [4]string{"box a", "box b", "box c", "box d"}
	widths := [4]f32{100, 30, 70, 200}
	for &k, i in kids do k = sk.col(class = classes[i % 4], children = {sk.col()})
	root := sk.mount(ui, sk.col(id = "root", children = kids[:]))
	sk.update(ui)
	before := list_counts(ui)
	restyle_many(ui, root, 1000)
	testing.expect_value(t, len(sk.style_errors(ui)), 0)
	testing.expect_value(t, list_counts(ui), before)
	for box, i in sk.children(ui, root) {
		testing.expect_value(t, sk.rect(ui, sk.children(ui, box)[0]).w, widths[i % 4])
	}
}

@(test)
var_background_and_mask_lists_do_not_grow_per_restyle :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { --bg: linear-gradient(#ff0000, #0000ff); --pos: 10px 20px; --m: radial-gradient(#000, transparent) }
#root.alt { color: #010101 }
.a { background: var(--bg) }
.b { background-image: var(--bg); background-position: var(--pos); background-repeat: no-repeat }
.c { mask: var(--m) no-repeat; mask-image: var(--m); mask-position: var(--pos) }
`)
	defer sk.destroy(ui)
	kids: [9]sk.Desc
	classes := [3]string{"a", "b", "c"}
	for &k, i in kids do k = sk.col(class = classes[i % 3])
	root := sk.mount(ui, sk.col(id = "root", children = kids[:]))
	sk.update(ui)
	before := list_counts(ui)
	testing.expect(t, before.bg > 0)
	restyle_many(ui, root, 1000)
	testing.expect_value(t, len(sk.style_errors(ui)), 0)
	testing.expect_value(t, list_counts(ui), before)
}

@(test)
var_clip_path_shapes_do_not_grow_per_restyle :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { --cp: polygon(0 0, 100% 0, 50% 100%); --r: inset(4px round 2px) }
#root.alt { color: #010101 }
.a { clip-path: var(--cp) }
.b { clip-path: var(--r) border-box }
`)
	defer sk.destroy(ui)
	kids: [6]sk.Desc
	classes := [2]string{"a", "b"}
	for &k, i in kids do k = sk.col(class = classes[i % 2])
	root := sk.mount(ui, sk.col(id = "root", children = kids[:]))
	sk.update(ui)
	before := list_counts(ui)
	testing.expect_value(t, before.clip, 2)
	restyle_many(ui, root, 1000)
	testing.expect_value(t, len(sk.style_errors(ui)), 0)
	testing.expect_value(t, list_counts(ui), before)
}

@(test)
var_transition_and_animation_lists_do_not_grow_per_restyle :: proc(t: ^testing.T) {
	ui := new_ui(`
:root { --d: 200ms; --t: width; --n: spin }
@keyframes spin { from { opacity: 0 } to { opacity: 1 } }
#root.alt { color: #010101 }
#c { width: 10px; height: 10px; transition: var(--t) var(--d) ease-in; animation: var(--n) 1s infinite }
#e { transition-property: var(--t); transition-duration: var(--d); animation-name: var(--n); animation-duration: var(--d) }
`)
	defer sk.destroy(ui)
	root := sk.mount(ui, sk.col(id = "root", children = {sk.col(id = "c"), sk.col(id = "e")}))
	sk.update(ui)
	before := list_counts(ui)
	testing.expect(t, before.anim > 0)
	for _ in 0 ..< 100 {
		sk.step_clock(ui, 16)
		sk.update(ui)
	}
	restyle_many(ui, root, 1000)
	testing.expect_value(t, len(sk.style_errors(ui)), 0)
	testing.expect_value(t, list_counts(ui), before)
}

// `initial` un-sets a custom property (var() takes its fallback) and
// `inherit` / `unset` take the parent's, even where a rule above set it.
@(test)
var_initial_and_inherit_keywords :: proc(t: ^testing.T) {
	ui := new_ui(`
#p { --c: #ff0000 }
#a { --c: initial; color: var(--c, #0000ff) }
#b { --c: inherit; color: var(--c, #0000ff) }
#d { --c: unset; color: var(--c, #0000ff) }
#e { color: var(--c, #0000ff) }
#a2 { color: var(--c, #00ff00) }
#n { --c: inherit; color: var(--c, #123456) }
`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(id = "p", children = {
		sk.col(id = "a", children = {sk.col(id = "a2")}),
		sk.col(id = "b"),
		sk.col(id = "d"),
		sk.col(id = "e"),
	}))
	sk.add(ui, sk.find(ui, "e"), sk.col(id = "n"))
	sk.update(ui)
	testing.expect_value(t, len(sk.style_errors(ui)), 0)
	color :: proc(ui: ^sk.UI, id: string) -> sk.Color {return sk.computed_style(ui, sk.find(ui, id)).color}
	testing.expect_value(t, color(ui, "a"), sk.Color{0, 0, 255, 255})  // initial: the fallback
	testing.expect_value(t, color(ui, "a2"), sk.Color{0, 255, 0, 255}) // and below it too
	testing.expect_value(t, color(ui, "b"), sk.Color{255, 0, 0, 255})  // inherit: the parent's
	testing.expect_value(t, color(ui, "d"), sk.Color{255, 0, 0, 255})  // unset: inherited
	testing.expect_value(t, color(ui, "e"), sk.Color{255, 0, 0, 255})
	testing.expect_value(t, color(ui, "n"), sk.Color{255, 0, 0, 255})
}

// A font family given by var(): the family starts at the token after the
// size, found by index, not by comparing source positions (those of tokens
// from another stylesheet may equal the size's).
@(test)
var_font_family_through_var_in_another_sheet :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	sk.add_stylesheet(ui, "vars.css", ":root { --f: Inter }")
	sk.mount(ui, sk.col(id = "a"))
	for pad in 0 ..< 24 {
		sk.add_stylesheet(ui, "use.css", fmt.tprintf("#a {{%s font: 12px var(--f) }}", strings.repeat(" ", pad, context.temp_allocator)))
		sk.update(ui)
		testing.expectf(t, len(sk.style_errors(ui)) == 0, "padding %d: %v", pad, sk.style_errors(ui))
	}
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "a")).font_size, 12)
}

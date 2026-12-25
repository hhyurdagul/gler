package gler_tests

import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import "../gler"
import "../gler/raster"

// An allocator (on `data`, a virtual.Arena) that overwrites what it frees
// and never reuses it, so what is read after it was freed shows.
@(private = "file")
scribbling_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> (out: []byte, err: mem.Allocator_Error) {
	size_of_block :: proc(p: rawptr) -> ^int {return ([^]int)(p)[-1:]} // kept before it
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if size > 0 {
			head := max(alignment, 16)
			out = (virtual.arena_alloc((^virtual.Arena)(data), uint(size + head), uint(head)) or_return)[head:]
			size_of_block(raw_data(out))^ = size
		}
		if old != nil {
			copy(out, ([^]byte)(old)[:size_of_block(old)^])
			mem.set(old, 0xDD, size_of_block(old)^)
		}
		return out, nil
	case .Free:
		if old != nil do mem.set(old, 0xDD, size_of_block(old)^)
		return nil, nil
	case .Free_All, .Query_Features, .Query_Info:
	}
	return nil, .Mode_Not_Implemented
}

@(private = "file")
style_of :: proc(ui: ^gler.UI, id: string) -> gler.Style {return gler.computed_style(ui, gler.find(ui, id))}

// The cascade key once held a sheet's index in 8 bits: the 257th sheet
// lost to the first ones.
@(test)
review_later_sheets_win_past_256 :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "a"))
	for k in 0 ..< 300 do gler.add_stylesheet(ui, fmt.tprintf("s%d", k), fmt.tprintf("#a {{ width: %dpx }}", k))
	gler.update(ui)
	testing.expect_value(t, style_of(ui, "a").width, gler.Length{299, .Px})
}

// What the UI keeps lives on its own allocator, whatever allocator the
// caller's context has when it adds a sheet or updates.
@(test)
review_nothing_kept_on_the_callers_allocator :: proc(t: ^testing.T) {
	ui := new_ui()
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	left :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator, what: string) {
		for _, e in track.allocation_map do testing.expectf(t, false, "%s: %d bytes left on the caller's allocator, from %v", what, e.size, e.location)
		clear(&track.allocation_map)
	}
	{
		context.allocator = mem.tracking_allocator(&track)
		root := gler.mount(ui, gler.col(id = "root"))
		gler.add(ui, root, gler.text("x", id = "x"))
		left(t, &track, "build")
		for k in 0 ..< 4 {
			css := fmt.tprintf(`
@keyframes k%d {{ from {{ width: 1px }} to {{ width: %dpx }} }}
@layer a.b, c;
@media (min-width: %dpx) {{ #x {{ color: red }} }}
@container box (width > %dpx) {{ #x {{ color: blue }} }}
#root {{ container: box%d / inline-size; counter-reset: n%d; --a: %dpx }}
#root::before {{ content: "a%d" counter(n%d); quotes: "%d" "x" }}
#x {{ width: calc(100%% - var(--a)); transition: all %dms; animation: k%d %dms; background: linear-gradient(red %dpx, blue);
 clip-path: circle(%dpx); grid-template-columns: [q%d] %dpx; cursor: url(a%d), auto; font-feature-settings: "ss0%d"; font-variation-settings: "wght" %d;
 grid-column-start: q%d; box-shadow: %dpx 0 red; transform: rotate(%ddeg); filter: blur(%dpx); border-radius: %dpx; border-image-width: %dpx; object-position: %dpx 0; text-decoration: underline }}
`, k, k, k, k, k, k, k, k, k, k, k + 100, k, k + 200, k, k, k, k, k, k, k + 1, k, k, k, k, k, k, k)
			for e in gler.add_stylesheet(ui, "a.css", css) do testing.expectf(t, false, "%v", e)
			left(t, &track, "add_stylesheet")
			gler.update(ui)
			left(t, &track, "update")
			gler.step_clock(ui, 50)
			gler.update(ui)
			left(t, &track, "tick")
			gler.set_var(ui, gler.find(ui, "x"), "--a", fmt.tprintf("%dpx", k + 7))
			gler.set_class(ui, gler.find(ui, "x"), "z", k % 2 == 0)
			gler.update(ui)
			left(t, &track, "set_var")
		}
		gler.remove_stylesheet(ui, "a.css")
		gler.update(ui)
		left(t, &track, "remove_stylesheet")
	}
	gler.destroy(ui)
}

// A path's line at 0 became a curve when the other path had one there:
// unlike paths change at once.
@(test)
review_unlike_paths_do_not_interpolate :: proc(t: ^testing.T) {
	ui := new_ui(`#a { width: 100px; height: 100px; clip-path: path("M0 0 L100 0 L100 100 Z"); transition: all 1000ms linear }
#a.b { clip-path: path("M0 0 C10 10 20 20 100 0 L100 100 Z") }`)
	defer gler.destroy(ui)
	a := gler.mount(ui, gler.col(id = "a"))
	gler.update(ui)
	gler.set_class(ui, a, "b", true)
	gler.update(ui)
	testing.expect_value(t, gler.transitions_running(ui, a), 0)
}

// An Animation_End event's name is promised while the UI is: it was the
// animation list's, freed with the sheet that named the animation.
@(test)
review_animation_event_names_outlive_their_sheet :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = mem.Allocator{scribbling_proc, &arena}
	ui := new_ui("@keyframes spin { from { width: 1px } to { width: 9px } } #a { animation: spin 100ms 2 }")
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "a"))
	gler.update(ui)
	gler.step_clock(ui, 150)
	gler.update(ui)
	gler.step_clock(ui, 150)
	gler.update(ui)
	// The app replaces the sheet before it reads its events.
	gler.add_stylesheet(ui, "test.css", "#a { width: 3px }")
	gler.update(ui)
	heard := 0
	for ev in ui.events do if ev.kind == .Animation_End || ev.kind == .Animation_Iteration {
		heard += 1
		testing.expect_value(t, ev.text, "spin")
	}
	testing.expect_value(t, heard, 2)
}

// A calc() over a var() that changes (a progress bar's) parsed to new
// expressions kept as long as the UI.
@(test)
review_calc_expressions_stay_bounded :: proc(t: ^testing.T) {
	ui := new_ui(`
#a { width: calc(100% - var(--p)); background: linear-gradient(red calc(10% + var(--p)), blue); translate: calc(50% - var(--p)) }
#s { width: calc(100% - 17px); height: 20px; margin-left: min(5%, 9px); translate: calc(1px + 1%); background: linear-gradient(to right, red calc(50% + 1px), blue calc(50% + 1px)) }
#g { display: grid; width: 200px; grid-template-columns: calc(10% + 3px) 1fr }
`)
	defer gler.destroy(ui)
	a := gler.mount(ui, gler.col(id = "a"))
	s := gler.mount(ui, gler.col(id = "s"))
	gler.mount(ui, gler.col(id = "g", children = {gler.col(id = "g1"), gler.col()}))
	most := 0
	for k in 0 ..< 3000 {
		gler.set_var(ui, a, "--p", fmt.tprintf("%d.5px", k))
		gler.set_class(ui, s, "x", k % 2 == 0)
		gler.update(ui)
		most = max(most, len(ui.pools.calcs.exprs))
	}
	// At most 1024 var() parses are kept, of an expression or two each.
	testing.expectf(t, most < 5000, "%d expressions", most)
	// The expressions that stay are still theirs.
	gler.add_stylesheet(ui, "again", "")
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, s).w, 383)
	testing.expect_value(t, gler.rect(ui, s).x, 9)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "g1")).w, 23)
	shown := gler.render(ui)
	defer raster.destroy_canvas(&shown)
	y := int(gler.rect(ui, s).y) + 10
	testing.expect_value(t, raster.pixel(&shown, 190, y), [4]u8{255, 0, 0, 255})
	testing.expect_value(t, raster.pixel(&shown, 215, y), [4]u8{0, 0, 255, 255})
}

// A NaN term makes the whole expression 0 (CSS Values 4 10.9): it was
// stored as -33554431px, which put the box out of the window.
@(test)
review_calc_nan_is_zero :: proc(t: ^testing.T) {
	ui := new_ui(`
#a { width: 100px; height: 50px; margin-left: calc((1px / 0 - 1px / 0) + 1%); margin-top: calc(1% + 1px * (0 / 0)) }
#b { width: min(calc(0px * (1 / 0)), 10px); height: max(20px + 1%, 1px / 0 - 1px / 0) }
#c { width: calc(1px / 0); max-width: calc(50% / 0) }
`)
	defer gler.destroy(ui)
	for id in ([]string{"a", "b", "c"}) do gler.mount(ui, gler.col(id = id))
	gler.update(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "a")), gler.Rect{0, 0, 100, 50})
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "b")), gler.Rect{0, 50, 0, 0})
	testing.expect_value(t, style_of(ui, "c").width, gler.Length{33554431, .Px})
}

// The size the user dragged a box to is not the cascade's: each restyle
// started transitions from one to the other that showed nothing, and told
// the app of their end.
@(test)
review_a_resized_box_does_not_transition_its_size :: proc(t: ^testing.T) {
	ui := new_ui(`
#a { width: 100px; height: 100px; overflow: hidden; resize: both; transition: all 200ms }
#a.x { color: #ff0000 }
`)
	defer gler.destroy(ui)
	a := gler.mount(ui, gler.col(id = "a"))
	gler.update(ui)
	gler.pointer_move(ui, {97, 97})
	gler.pointer_down(ui, {97, 97})
	gler.pointer_move(ui, {147, 137})
	gler.pointer_up(ui, {147, 137})
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, a), gler.Rect{0, 0, 150, 140})
	testing.expect_value(t, gler.transitions_running(ui, a), 0)
	gler.set_class(ui, a, "x", true)
	gler.update(ui)
	gler.step_clock(ui, 1000)
	gler.update(ui)
	ended := 0
	for ev in ui.events do if ev.kind == .Transition_End do #partial switch ev.prop {
	case .Width, .Height, .Flex_Basis, .Flex_Grow: ended += 1
	}
	testing.expect_value(t, ended, 0)
	testing.expect_value(t, gler.rect(ui, a), gler.Rect{0, 0, 150, 140})
}

// What does not apply to a span computes to its initial value, so it does
// not transition from there at every restyle.
@(test)
review_a_span_does_not_transition_what_it_cannot_have :: proc(t: ^testing.T) {
	ui := new_ui(`
#s { box-shadow: 0 1px 2px #ff0000; transform: rotate(3deg); filter: blur(1px); z-index: 3; transition: all 200ms }
#s.x { font-weight: 700 }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.para(children = {gler.span("hello "), gler.span("world", id = "s")}))
	gler.update(ui)
	s := gler.find(ui, "s")
	gler.set_class(ui, s, "x", true)
	gler.update(ui)
	testing.expect_value(t, gler.transitions_running(ui, s), 1)
}

// A tick's cost grows with the nodes that transition, not with their
// square: every property of every node searched all the transitions running
// (a theme change over 500 rows ticked at 4 frames a second).
@(test)
review_transition_ticks_scale_with_the_nodes :: proc(t: ^testing.T) {
	fastest_tick :: proc(rows: int) -> time.Duration {
		ui := new_ui(`
.r { height: 2px; background: #ffffff; color: #000000; border: 1px solid #000000; transition: background-color 1s, color 1s, border-color 1s }
.dark .r { background: #000000; color: #ffffff; border-color: #ffffff }
`)
		defer gler.destroy(ui)
		list := gler.mount(ui, gler.col())
		for _ in 0 ..< rows do gler.add(ui, list, gler.row(class = "r"))
		gler.update(ui)
		gler.set_class(ui, list, "dark", true)
		gler.update(ui)
		best := max(time.Duration)
		for _ in 0 ..< 10 {
			gler.step_clock(ui, 16)
			start := time.tick_now()
			gler.update(ui)
			best = min(best, time.tick_since(start))
		}
		return best
	}
	few, many := fastest_tick(150), fastest_tick(900)
	ratio := f64(many) / f64(few)
	// 36 times when quadratic; the caches the larger list leaves cost some.
	testing.expectf(t, ratio < 24, "6 times the nodes took %.1f times as long (%v, %v)", ratio, few, many)
}

// :nth-of-type() and its kin number a list's children once, as :nth-child()
// does, instead of counting each one's siblings again.
@(test)
review_of_type_costs_what_nth_child_does :: proc(t: ^testing.T) {
	fastest_style :: proc(selector: string) -> time.Duration {
		best := max(time.Duration)
		for _ in 0 ..< 3 {
			ui := new_ui(fmt.tprintf("%s {{ color: #ff0000 }}", selector))
			defer gler.destroy(ui)
			list := gler.mount(ui, gler.col())
			for k in 0 ..< 4000 do gler.add(ui, list, gler.row(class = "r") if k % 3 > 0 else gler.col(class = "r"))
			start := time.tick_now()
			gler.update(ui)
			best = min(best, time.tick_since(start))
		}
		return best
	}
	plain := fastest_style(".r:nth-child(2n)")
	for selector in ([]string{".r:nth-of-type(2n)", ".r:last-of-type", ".r:only-of-type"}) {
		took := fastest_style(selector)
		testing.expectf(t, took < 3 * plain, "%s took %v, :nth-child() %v", selector, took, plain)
	}
}

// Two runs of the same steps raise the same events in the same order.
@(test)
review_transition_ends_come_in_a_fixed_order :: proc(t: ^testing.T) {
	run :: proc() -> []string {
		ui := new_ui(".r { width: 10px; transition: width 100ms } .on { width: 20px }")
		defer gler.destroy(ui)
		list := gler.mount(ui, gler.col(id = "l"))
		for k in 0 ..< 40 do gler.add(ui, list, gler.col(id = fmt.tprintf("r%d", k), class = "r"))
		gler.update(ui)
		for r in gler.children(ui, list) do gler.set_class(ui, r, "on", true)
		gler.update(ui)
		gler.step_clock(ui, 200)
		gler.update(ui)
		out := make([dynamic]string, context.temp_allocator)
		for ev in ui.events do if ev.kind == .Transition_End do append(&out, strings.clone(gler.node_id(ui, ev.node), context.temp_allocator))
		return out[:]
	}
	first := run()
	testing.expect_value(t, len(first), 40)
	for _ in 0 ..< 4 do testing.expect(t, slice.equal(run(), first), "another order")
}

// `currentcolor` inherits as the keyword (CSS Color 4), so `inherit` of a
// current-colored border takes the child's color, as the default does.
@(test)
review_inherited_currentcolor_is_the_childs :: proc(t: ^testing.T) {
	ui := new_ui(`#a { color: red; border: 1px solid; outline: 1px solid; text-decoration: underline } #b { color: blue; border: 1px solid; border-color: inherit; outline-color: inherit; caret-color: inherit; text-decoration-color: inherit }`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "a", children = {gler.col(id = "b")}))
	gler.update(ui)
	b := style_of(ui, "b")
	testing.expect_value(t, b.border_colors[0], [4]u8{0, 0, 255, 255})
	testing.expect_value(t, b.outline_color, [4]u8{0, 0, 255, 255})
	testing.expect_value(t, b.caret_color, [4]u8{0, 0, 255, 255})
	testing.expect_value(t, b.decoration.color, [4]u8{0, 0, 255, 255})
}

// A custom property that substitutes to `initial` or `inherit` is as one
// declared so (CSS Variables 1), as Chromium has it.
@(test)
review_a_substituted_wide_keyword_means_itself :: proc(t: ^testing.T) {
	ui := new_ui(`#a { --x: var(--none, initial); color: var(--x, red) } #p { --y: 1px } #c { --y: var(--none, inherit); width: var(--y, 3px) }`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "a"))
	gler.mount(ui, gler.col(id = "p", children = {gler.col(id = "c")}))
	gler.update(ui)
	testing.expect_value(t, style_of(ui, "a").color, [4]u8{255, 0, 0, 255})
	testing.expect_value(t, style_of(ui, "c").width, gler.Length{1, .Px})
}

// The query of an @media block that only names layers was never checked: a
// feature Gler does not know was false there instead of unknown, so `not`
// of it held and ordered the layers, unreported.
@(test)
review_media_around_a_layer_statement_is_checked :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	errs := gler.add_stylesheet(ui, "a.css", `
@media not (unknown-thing) { @layer b, a; }
@supports (nope: 1) { @media (also-unknown) { @layer c; } }
@layer a { #a { width: 1px } }
@layer b { #a { width: 2px } }
`)
	testing.expect_value(t, len(errs), 1)
	if len(errs) == 1 do testing.expect(t, strings.contains(errs[0].message, "unknown media feature 'unknown-thing'"), errs[0].message)
	gler.mount(ui, gler.col(id = "a"))
	gler.update(ui)
	testing.expect_value(t, style_of(ui, "a").width, gler.Length{2, .Px})
}

// Grid tracks in viewport units or rem resolved at layout, which nothing
// ran again for a grid the window's size or the root's font reached only
// through them.
@(test)
review_grid_tracks_follow_the_window_and_the_root_font :: proc(t: ^testing.T) {
	build :: proc(size: [2]int, class: string) -> ^gler.UI {
		ui := new_ui(`
:root.big { font-size: 20px }
#o { width: 300px; height: 100px; font-size: 10px }
#g { display: grid; grid-template-columns: 10vw calc(2rem + 5px) 1fr; grid-auto-rows: 1rem }
`, size)
		gler.mount(ui, gler.row(id = "o", children = {gler.col(id = "g", children = {gler.col(id = "a"), gler.col(id = "b"), gler.col(id = "c"), gler.col(id = "d")})}))
		if class != "" do gler.set_class(ui, gler.root(ui), class, true)
		gler.update(ui)
		return ui
	}
	same :: proc(t: ^testing.T, ui, fresh: ^gler.UI) {
		for id in ([]string{"a", "b", "c", "d"}) do testing.expect_value(t, gler.rect(ui, gler.find(ui, id)), gler.rect(fresh, gler.find(fresh, id)))
	}
	ui := build({400, 300}, "")
	defer gler.destroy(ui)
	gler.set_window_size(ui, {600, 300})
	gler.update(ui)
	wide := build({600, 300}, "")
	defer gler.destroy(wide)
	same(t, ui, wide)
	gler.set_class(ui, gler.root(ui), "big", true)
	gler.update(ui)
	big := build({600, 300}, "big")
	defer gler.destroy(big)
	same(t, ui, big)
}

// Lengths in em, rem or viewport units inside the lists styles share compute
// to px like any other: they transition, and `inherit` takes the px.
@(test)
review_relative_lengths_in_lists_compute_to_px :: proc(t: ^testing.T) {
	ui := new_ui(`
#a { width: 100px; height: 100px; font-size: 10px; transition: all 1s linear; background: linear-gradient(red, blue) 0 0 / 1em 1em; clip-path: circle(1em); object-position: 0 0 }
#a.x { background-position: 2em 1rem; background-size: 3em 2em; clip-path: circle(3em); object-position: 1em 0 }
#p { font-size: 10px; background-size: 2em 2em } #c { font-size: 20px; background-size: inherit }
`)
	defer gler.destroy(ui)
	a := gler.mount(ui, gler.col(id = "a"))
	gler.mount(ui, gler.col(id = "p", children = {gler.col(id = "c")}))
	gler.update(ui)
	gler.set_class(ui, a, "x", true)
	gler.update(ui)
	testing.expect_value(t, gler.transitions_running(ui, a), 4)
	gler.step_clock(ui, 500)
	gler.update(ui)
	s := style_of(ui, "a")
	testing.expect_value(t, ui.bg_lists[s.bg_position - 1].positions[0][0].len, gler.Length{10, .Px})
	testing.expect_value(t, ui.bg_lists[s.bg_size - 1].sizes[0].w, gler.Length{20, .Px})
	testing.expect_value(t, ui.clip_shapes[s.clip_path - 1].v[0], gler.Length{20, .Px})
	testing.expect_value(t, ui.bg_lists[style_of(ui, "c").bg_size - 1].sizes[0].w, gler.Length{20, .Px})
}

// Each level of color-mix() inside color-mix() recursed: a sheet nesting a
// few thousand crashed the app.
@(test)
review_deeply_nested_colors_are_an_error :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "a"))
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "#a { color: ")
	for _ in 0 ..< 3000 do strings.write_string(&b, "color-mix(in srgb, red, ")
	strings.write_string(&b, "blue")
	for _ in 0 ..< 3000 do strings.write_string(&b, ")")
	strings.write_string(&b, "}")
	errs := gler.add_stylesheet(ui, "a", strings.to_string(b))
	testing.expect_value(t, len(errs), 1)
	gler.update(ui)
}

// Ordering layers recursed into each sublayer: a dotted name of thousands
// of parts crashed the app (and took gigabytes to parse).
@(test)
review_deeply_nested_layer_names_are_an_error :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "@layer a")
	for _ in 0 ..< 20000 do strings.write_string(&b, ".a")
	strings.write_string(&b, ";")
	errs := gler.add_stylesheet(ui, "a", strings.to_string(b))
	testing.expect_value(t, len(errs), 1)
	gler.update(ui)
}

// The root has no siblings: it is a first, last and only child (Selectors 4,
// Chromium), which the structural pseudo-classes denied it.
@(test)
review_the_root_is_an_only_child :: proc(t: ^testing.T) {
	ui := new_ui(`
:root:first-child { width: 11px }
:root:only-of-type { height: 12px }
:root:nth-last-child(1) .a { order: 1 }
.a:not(:nth-of-type(2n + 1) > *) { order: 2 }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "a", class = "a"))
	gler.update(ui)
	root := gler.computed_style(ui, gler.root(ui))
	testing.expect_value(t, root.width, gler.Length{11, .Px})
	testing.expect_value(t, root.height, gler.Length{12, .Px})
	testing.expect_value(t, style_of(ui, "a").order, 1)
	found, err := gler.find_all(ui, "window:nth-child(2)")
	testing.expect_value(t, err, "")
	testing.expect_value(t, len(found), 0)
}

// Values Chromium takes that were errors, or computed otherwise (found by
// comparing computed values of random declarations).
@(test)
review_shorthand_and_integer_values_match_chromium :: proc(t: ^testing.T) {
	ui := new_ui(`
#a { transition: margin-top -1s; animation: -300ms spin 2s }
#b { transition: -200ms 1s opacity; flex: content; order: calc(0.5 - 1); z-index: calc(0.5 - 3) }
#c { flex: min-content; order: calc(1 / 0); line-clamp: calc(0 / 1) }
#d { flex: auto }
`)
	defer gler.destroy(ui)
	for id in ([]string{"a", "b", "c", "d"}) do gler.mount(ui, gler.col(id = id))
	gler.update(ui)
	for e in gler.style_errors(ui) do testing.expect(t, false, e.message)
	times :: proc(ui: ^gler.UI, r: gler.Anim_Ref) -> i64 {return ui.anim_lists[r - 1].times[0] if r != 0 else 0}
	a, b, c, d := style_of(ui, "a"), style_of(ui, "b"), style_of(ui, "c"), style_of(ui, "d")
	testing.expect_value(t, [2]i64{times(ui, a.transition_duration), times(ui, a.transition_delay)}, [2]i64{0, -1000})
	testing.expect_value(t, [2]i64{times(ui, a.animation_duration), times(ui, a.animation_delay)}, [2]i64{2000, -300})
	testing.expect_value(t, [2]i64{times(ui, b.transition_duration), times(ui, b.transition_delay)}, [2]i64{1000, -200})
	testing.expect_value(t, [2]f32{b.flex_grow, b.flex_shrink}, [2]f32{1, 1})
	testing.expect_value(t, b.flex_basis, gler.Length{2, .Auto}) // the item's content size
	testing.expect_value(t, c.flex_basis, gler.Length{1, .Auto})
	testing.expect_value(t, d.flex_basis, gler.Length{})
	testing.expect_value(t, b.order, 0)
	testing.expect_value(t, b.z_index, -2)
	testing.expect_value(t, c.order, 1000000)
	testing.expect_value(t, c.line_clamp, 1)
}

// `right calc(...)`: counting back from the far edge negated the index of
// the stored expression, which read out of the store's bounds.
@(test)
review_calc_offsets_from_the_far_edge :: proc(t: ^testing.T) {
	ui := new_ui(`
#a { width: 100px; height: 100px; background: linear-gradient(#ff0000, #ff0000) right calc(10% + 5px) bottom min(20%, 7px) / 20px 20px no-repeat }
#b { width: 100px; height: 100px; clip-path: circle(10px at right calc(1em + 4px) bottom calc(10% - 2px)); object-position: right calc(10% + 5px) top }
`)
	defer gler.destroy(ui)
	a := gler.mount(ui, gler.col(id = "a"))
	gler.mount(ui, gler.col(id = "b"))
	gler.update(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 0)
	// x = 80 - (8 + 5), y = 80 - 7.
	shown := gler.render(ui)
	defer raster.destroy_canvas(&shown)
	at := gler.rect(ui, a)
	for p in ([][3]int{{67, 73, 1}, {86, 92, 1}, {66, 80, 0}, {87, 80, 0}, {70, 72, 0}, {70, 93, 0}}) {
		red := raster.pixel(&shown, int(at.x) + p.x, int(at.y) + p.y) == [4]u8{255, 0, 0, 255}
		testing.expectf(t, red == (p[2] == 1), "pixel %v", p.xy)
	}
	testing.expect_value(t, gler.computed_records(ui, gler.find(ui, "b")).object_position[0], gler.Bg_Offset{90, {-5, .Px}})
}

// Interpolation as Chromium's: `auto` margins do not interpolate, integers
// round a half up, an easing past 0 at its start shows there, and a
// position's calc() of px and % moves by its two parts.
@(test)
review_interpolation_matches_chromium :: proc(t: ^testing.T) {
	ui := new_ui(`
col { font-size: 10px; transition: all 1000ms linear }
#a { margin-left: 25px; z-index: 0; order: 0; object-position: calc(10% + 5px) 0 }
#a.x { margin-left: auto; z-index: -5; order: -5; object-position: 0 0 }
#b { width: 100px; transition-timing-function: step-start }
#b.x { width: 200px }
#c { width: 100px; transition-timing-function: steps(4, jump-both) }
#c.x { width: 200px }
`)
	defer gler.destroy(ui)
	for id in ([]string{"a", "b", "c"}) do gler.mount(ui, gler.col(id = id))
	gler.update(ui)
	for id in ([]string{"a", "b", "c"}) do gler.set_class(ui, gler.find(ui, id), "x", true)
	gler.update(ui)
	testing.expect_value(t, style_of(ui, "b").width, gler.Length{200, .Px})
	testing.expect_value(t, style_of(ui, "c").width, gler.Length{120, .Px})
	testing.expect_value(t, gler.transitions_running(ui, gler.find(ui, "a")), 3) // z-index, order, object-position
	gler.step_clock(ui, 500)
	gler.update(ui)
	a := style_of(ui, "a")
	testing.expect_value(t, a.margin_auto[3], true)
	testing.expect_value(t, a.z_index, -2)
	testing.expect_value(t, a.order, -2)
	testing.expect_value(t, gler.computed_records(ui, gler.find(ui, "a")).object_position[0], gler.Bg_Offset{5, {2.5, .Px}})
}

// During a delay `step-start` has not taken its step yet, nor has a reversed
// animation held at its end: the first keyframe shows (CSS Easing's before
// flag), where the second one did.
@(test)
review_steps_wait_for_their_start :: proc(t: ^testing.T) {
	ui := new_ui(`
@keyframes grow { from { width: 10px } to { width: 90px } }
#a { animation: grow 100ms step-start 200ms both }
#b { animation: grow 100ms steps(2, jump-both) reverse forwards }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "a"))
	gler.mount(ui, gler.col(id = "b"))
	gler.update(ui)
	width :: proc(ui: ^gler.UI, id: string) -> f32 {return style_of(ui, id).width.value}
	testing.expect_value(t, width(ui, "a"), 10)
	gler.step_clock(ui, 200)
	gler.update(ui)
	testing.expect_value(t, width(ui, "a"), 90)
	testing.expect_value(t, width(ui, "b"), 10)
}

// `.z a a a a` with no `.z` tried every choice of ancestors (and siblings)
// for the `a`s: 9 s for 150 nodes, 30 deep.
@(test)
review_failing_combinators_do_not_backtrack :: proc(t: ^testing.T) {
	ui := new_ui(`
.z col col col col col col col { width: 1px }
.z ~ col ~ col col ~ col ~ col col ~ col { width: 1px }
.y > col ~ col col > col ~ col { width: 2px }
`)
	defer gler.destroy(ui)
	p := gler.mount(ui, gler.col(class = "y"))
	last: gler.Node
	for _ in 0 ..< 30 {
		for _ in 0 ..< 3 do gler.add(ui, p, gler.col())
		p = gler.add(ui, p, gler.col())
		last = p
	}
	t0 := time.tick_now()
	gler.update(ui)
	took := time.tick_since(t0)
	testing.expectf(t, took < time.Second, "styling took %v", took)
	testing.expect_value(t, ui.nodes[last.index].style.width, gler.Length{2, .Px})
}

// Every level of `& & {` doubles what the selector stands for: 30 of them
// hung loading the sheet.
@(test)
review_doubling_nests_are_an_error :: proc(t: ^testing.T) {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "col { ")
	for _ in 0 ..< 26 do strings.write_string(&b, "& & { ")
	strings.write_string(&b, "width: 1px ")
	for _ in 0 ..< 27 do strings.write_string(&b, "} ")
	strings.write_string(&b, "col { &:hover, &:focus { & > &, & + & { width: 2px } } }")
	ui := new_ui(strings.to_string(b))
	defer gler.destroy(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 1)
}

// `--x: ;` is a valid value that stands for nothing, not a missing one.
@(test)
review_an_empty_custom_property_is_a_value :: proc(t: ^testing.T) {
	ui := new_ui(`
#a { --x: ; --y: var(--x) 3px; --z:; width: var(--y); height: var(--z, 5px) var(--x, 6px) 7px; order: var(--x, 8) }
#b { order: var(--x, 9); --w: ; --w: !important; width: 4px var(--w) }
`)
	defer gler.destroy(ui)
	a := gler.mount(ui, gler.col(id = "a"))
	gler.add(ui, a, gler.col(id = "b"))
	gler.update(ui)
	testing.expect_value(t, style_of(ui, "a").width, gler.Length{3, .Px})
	testing.expect_value(t, style_of(ui, "a").height, gler.Length{7, .Px})
	testing.expect_value(t, style_of(ui, "b").width, gler.Length{4, .Px})
	// `order` is nothing in both: the only errors.
	testing.expect_value(t, len(gler.style_errors(ui)), 2)
	testing.expect(t, strings.contains(gler.explain(ui, a, context.temp_allocator), "width"))
}

// A calc() that keeps a unit where no declaration is parsed (a keyframe's
// easing, a @font-face descriptor) read the app's `context.user_ptr` as
// Gler's own.
@(test)
review_calc_outside_declarations_is_an_error :: proc(t: ^testing.T) {
	ui := new_ui(`
@keyframes k { from { animation-timing-function: calc(1em + 5%) } to { width: 3px; animation-timing-function: min(1em, 3px) } }
@font-face { font-family: "Odd"; src: url(none.ttf); font-weight: calc(1em + 5%) }
@font-face { font-family: "Odd"; src: url(none.ttf); unicode-range: calc(1em + 5%) }
`)
	defer gler.destroy(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 4)
}

// Spacing in units of a font of 1e-30px is infinite: lines came out NaN wide
// (and an incremental layout, unequal to itself, stopped the program).
@(test)
review_tiny_fonts_keep_widths_finite :: proc(t: ^testing.T) {
	ui := new_ui(`
#a { font-size: 1e-30px; word-spacing: 33554431px }
#b { font-size: 10px; transition: font-size 1000ms linear; letter-spacing: 33554431px }
#b.x { font-size: 0 }
`)
	defer gler.destroy(ui)
	for id in ([]string{"a", "b"}) do gler.mount(ui, gler.col(id = id, children = {gler.text("hello world foo")}))
	gler.update(ui)
	gler.set_class(ui, gler.find(ui, "b"), "x", true)
	gler.update(ui)
	gler.step_clock(ui, 1000 - 1)
	gler.update(ui)
	gler.set_window_size(ui, {100, 90})
	gler.update(ui)
	testing.expect_value(t, style_of(ui, "a").font_size, 0)
	for id in ([]string{"a", "b"}) {
		w := gler.rect(ui, gler.children(ui, gler.find(ui, id))[0]).w
		testing.expectf(t, w >= 0, "#%s's text is %v wide", id, w)
	}
}

// A string among the line names, and no row of areas: read as areas, of
// which there were none (a read past the end).
@(test)
review_strings_as_line_names_are_an_error :: proc(t: ^testing.T) {
	ui := new_ui(`#a { grid-template: ["a"] / 1fr } #b { grid: ["a" 1fr] }`)
	defer gler.destroy(ui)
	testing.expect_value(t, len(gler.style_errors(ui)), 2)
}

// An animation that starts in the pass that changes a property it sets:
// the property's transition started too, then stopped at the next pass, so
// one frame showed the old value under the animation.
@(test)
review_a_starting_animation_takes_its_properties :: proc(t: ^testing.T) {
	ui := new_ui(`
@keyframes m { 50% { opacity: 0.1 } }
#a { opacity: 0.5; transition: opacity 100ms linear }
#a.x { opacity: 1; animation: m 100ms linear infinite }
`)
	defer gler.destroy(ui)
	a := gler.mount(ui, gler.col(id = "a"))
	gler.update(ui)
	gler.set_class(ui, a, "x", true)
	gler.update(ui)
	testing.expect_value(t, style_of(ui, "a").opacity, 1)
	testing.expect_value(t, gler.transitions_running(ui, a), 0)
}

// Borders and shadows that are `currentcolor` under an animated `color`
// follow it: they started transitions of their own from the color last shown
// to the one without the animation, at every tick.
@(test)
review_animated_color_starts_no_transitions :: proc(t: ^testing.T) {
	ui := new_ui(`
@keyframes k { from { color: #000000 } to { color: #ffffff } }
#a { color: #ff0000; border: 1px solid; text-shadow: 1px 1px; transition: all 100ms linear; animation: k 100ms linear infinite }
`)
	defer gler.destroy(ui)
	a := gler.mount(ui, gler.col(id = "a"))
	gler.update(ui)
	for _ in 0 ..< 3 {
		gler.step_clock(ui, 20)
		gler.update(ui)
	}
	testing.expect_value(t, gler.transitions_running(ui, a), 0)
	s := style_of(ui, "a")
	testing.expect_value(t, s.color, gler.Color{153, 153, 153, 255})
	testing.expect_value(t, s.border_colors[0], s.color)
}

// Nodes styled alike hold one style; one that moves has its own until it
// stops, and none outlives its nodes.
@(test)
review_like_nodes_share_a_style :: proc(t: ^testing.T) {
	ui := new_ui(`
.r { height: 2px }
.r:nth-child(odd) { background: #ff0000 }
.on { opacity: 0.5; transition: opacity 100ms linear }
`)
	defer gler.destroy(ui)
	list := gler.mount(ui, gler.col())
	gler.update(ui)
	before := len(ui.styles)
	rows: [40]gler.Node
	for &r in rows do r = gler.add(ui, list, gler.row(class = "r"))
	gler.update(ui)
	testing.expect_value(t, len(ui.styles), before + 2)
	testing.expect(t, ui.nodes[rows[0].index].style == ui.nodes[rows[38].index].style)

	gler.set_class(ui, rows[0], "on", true)
	gler.update(ui)
	gler.step_clock(ui, 50)
	gler.update(ui)
	testing.expect_value(t, ui.nodes[rows[0].index].style.opacity, 0.75)
	testing.expect_value(t, ui.nodes[rows[38].index].style.opacity, 1)
	testing.expect_value(t, len(ui.styles), before + 2)
	gler.step_clock(ui, 60)
	gler.update(ui)
	testing.expect_value(t, len(ui.styles), before + 3)

	for r in rows do gler.remove(ui, r)
	gler.update(ui)
	testing.expect_value(t, len(ui.styles), before)
}

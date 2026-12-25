package gler_tests

import "core:fmt"
import "core:slice"
import "core:testing"
import "../gler"

// Large style values (filters, transforms, shadows, border-image sizes,
// decorations, radii, object-position) are records the UI interns; a style
// holds their indices (style_pool.odin).

// The most records a UI's pools may hold in these tests: what is in use
// plus garbage up to a sweep (256 per pool, or twice what is in use).
@(private = "file")
POOL_BOUND :: 7 * 512

@(test)
style_pools_stay_bounded_under_animation :: proc(t: ^testing.T) {
	CSS :: `
@keyframes wobble {
	from { filter: blur(0px) brightness(1); transform: rotate(0deg) translateX(0px); box-shadow: 0 0 0 #000000; text-shadow: 0 0 0 #000000; border-radius: 0 }
	to { filter: blur(8px) brightness(2); transform: rotate(360deg) translateX(40px); box-shadow: 10px 10px 20px #ff0000; text-shadow: 2px 2px 4px #0000ff; border-radius: 20px }
}
.w { animation: wobble 1000ms linear infinite }
.d1 { animation-delay: -130ms }
.d2 { animation-delay: -270ms }
.d3 { animation-delay: -410ms }
`
	build :: proc(css: string) -> ^gler.UI {
		ui := new_ui(css)
		root := gler.mount(ui, gler.col())
		for k in 0 ..< 12 do gler.add(ui, root, gler.text("x", id = fmt.tprintf("n%d", k), class = fmt.tprintf("w d%d", k % 4)))
		gler.update(ui)
		return ui
	}
	ui := build(CSS)
	defer gler.destroy(ui)
	TICKS :: 5000
	STEP :: 7
	most := 0
	for _ in 0 ..< TICKS {
		gler.step_clock(ui, STEP)
		gler.update(ui)
		most = max(most, gler.pool_records(ui))
	}
	// Every frame interns new values (five per node), 300,000 records in
	// all without reclaiming them.
	testing.expectf(t, most <= POOL_BOUND, "the pools grew to %d records", most)
	// What the sweeps kept is what the nodes show: the same as a UI that
	// jumped there at once.
	twin := build(CSS)
	defer gler.destroy(twin)
	gler.step_clock(twin, TICKS * STEP)
	gler.update(twin)
	for k in 0 ..< 12 {
		id := fmt.tprintf("n%d", k)
		testing.expectf(t, same_style_across(ui, twin, gler.find(ui, id), gler.find(twin, id)), "#%s differs from a UI that jumped to the same time", id)
	}
	rec := gler.computed_records(ui, gler.find(ui, "n0"))
	testing.expect_value(t, rec.filter.count, 2)
	testing.expect_value(t, rec.shadows.count, 1)
}

@(test)
style_pools_stay_bounded_across_reloads :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col())
	a := gler.add(ui, root, gler.col(id = "a"))
	b := gler.add(ui, root, gler.col(id = "b"))
	RELOADS :: 2000
	most := 0
	for k in 0 ..< RELOADS {
		// A new value each time, as written and through var().
		css := fmt.tprintf(`#a {{ box-shadow: %dpx 0 0 #000000; transform: rotate(%ddeg); filter: blur(%dpx); border-radius: %dpx; border-image-outset: %dpx }}
#b {{ --x: %dpx; text-shadow: var(--x) 1px 0 #000000; translate: var(--x); backdrop-filter: blur(var(--x)) }}`, k, k, k, k, k, k)
		gler.add_stylesheet(ui, "live.css", css)
		gler.update(ui)
		most = max(most, gler.pool_records(ui))
	}
	testing.expectf(t, most <= POOL_BOUND, "the pools grew to %d records over %d reloads", most, RELOADS)
	ra, rb := gler.computed_records(ui, a), gler.computed_records(ui, b)
	last :: f32(RELOADS - 1)
	testing.expect_value(t, ra.shadows.items[0].offset.x, last)
	testing.expect_value(t, ra.transform.list.ops[0].v[0], last)
	testing.expect_value(t, ra.border_image.outset.lengths[0].value, last)
	testing.expect_value(t, rb.text_shadows.items[0].offset.x, last)
	testing.expect_value(t, rb.transform.translate[0].value, last)
	testing.expect_value(t, rb.backdrop_filter.count, 1)
	// The sheet's values went with it: nothing but the initial records.
	gler.remove_stylesheet(ui, "live.css")
	for _ in 0 ..< 2 do gler.update(ui)
	sa := gler.computed_style(ui, a)
	testing.expect(t, sa.shadows == 0 && sa.transform == 0 && sa.filter == 0 && sa.radius == 0 && sa.border_image_sizes == 0)
}

// Equal values share one record whichever way they were reached, and the
// initial value is record 0: comparing indices compares values.
@(test)
style_records_equal_values_share_an_index :: proc(t: ^testing.T) {
	ui := new_ui(`
#a { transform: rotate(30deg) translateX(10px); box-shadow: 2px 3px 4px #ff0000; border-radius: 6px }
.same { transform: rotate(30deg) translateX(10px); box-shadow: 2px 3px 4px #ff0000; border-top-left-radius: 6px; border-top-right-radius: 6px; border-bottom-right-radius: 6px; border-bottom-left-radius: 6px }
#none { transform: none; box-shadow: none; filter: none; text-decoration: none }
#zero { transform: rotate(0deg) }
#c { transition: box-shadow 100ms linear; box-shadow: 0 0 0 #ff0000 }
#c.on { box-shadow: 2px 3px 4px #ff0000 }
#p { text-shadow: 1px 1px 2px #00ff00 }
`)
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col())
	a := gler.add(ui, root, gler.col(id = "a"))
	b := gler.add(ui, root, gler.col(id = "b", class = "same"))
	none := gler.add(ui, root, gler.col(id = "none"))
	zero := gler.add(ui, root, gler.col(id = "zero"))
	c := gler.add(ui, root, gler.col(id = "c"))
	p := gler.add(ui, root, gler.col(id = "p"))
	child := gler.add(ui, p, gler.text("t", id = "child"))
	gler.update(ui)
	sa, sb := gler.computed_style(ui, a), gler.computed_style(ui, b)
	testing.expect(t, sa.transform != 0 && sa.transform == sb.transform)
	testing.expect(t, sa.shadows != 0 && sa.shadows == sb.shadows)
	testing.expect(t, sa.radius != 0 && sa.radius == sb.radius) // the shorthand and four longhands
	sn := gler.computed_style(ui, none)
	testing.expect(t, sn.transform == 0 && sn.shadows == 0 && sn.filter == 0 && sn.decorations == 0)
	testing.expect(t, gler.computed_style(ui, zero).transform != 0) // rotate(0deg) is a value, not none
	// A transition's end shows the same record as the value it ran to.
	gler.set_class(ui, c, "on", true)
	gler.update(ui)
	gler.step_clock(ui, 50)
	gler.update(ui)
	mid := gler.computed_style(ui, c).shadows
	testing.expect(t, mid != 0 && mid != sa.shadows)
	gler.step_clock(ui, 60)
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, c).shadows, sa.shadows)
	// An inherited value is the parent's record.
	testing.expect(t, gler.computed_style(ui, p).text_shadows != 0)
	testing.expect_value(t, gler.computed_style(ui, child).text_shadows, gler.computed_style(ui, p).text_shadows)
}

// A sheet that is reloaded leaves the lists of its values (backgrounds,
// masks, transitions, animations, grid templates, clip paths, cursor images,
// generated content, counters, quotes, container names, font features and
// variations) behind; the sweep after the update that follows frees them.
@(private = "file")
lists_sheet :: proc(k: int) -> string {
	return fmt.tprintf(`
@keyframes spin%d {{ from {{ opacity: 0.5 }} to {{ opacity: 1 }} }}
#a {{
	width: 120px; height: 40px;
	background: linear-gradient(#ff0000 %d%%, #0000ff);
	mask-image: linear-gradient(#000000, transparent %d%%);
	clip-path: polygon(0 0, %d%% 0, 100%% 100%%);
	transition: opacity %dms, width %dms;
	animation: spin%d %dms linear infinite;
	grid-template-columns: %dpx 1fr; display: grid;
	cursor: url(c%d.png) 1 2, pointer;
	font-feature-settings: "ss01" %d;
	font-variation-settings: "wght" %d;
	container-name: box%d;
	quotes: "<%d" ">";
	counter-reset: n%d %d;
}}
#a::before {{ content: open-quote counter(n%d) "x%d" }}
#b {{ --x: %dpx; --y: %d; width: 60px; height: 20px; background-position: var(--x) 0; grid-template-rows: var(--x) 1fr; display: grid; font-feature-settings: "ss02" var(--y) }}
`, k, k % 100, k % 100, k % 100, 100 + k, 200 + k, k, 1000 + k, 10 + k, k, k % 65000, 100 + k % 800, k, k, k, k, k, k, k, k)
}

@(private = "file")
lists_ui :: proc(k: int) -> ^gler.UI {
	ui := new_ui(lists_sheet(k), {160, 80})
	root := gler.mount(ui, gler.col())
	gler.add(ui, root, gler.col(id = "a", children = {gler.text("Hi")}))
	gler.add(ui, root, gler.col(id = "b"))
	gler.update(ui)
	return ui
}

@(test)
list_pools_stay_bounded_across_reloads :: proc(t: ^testing.T) {
	RELOADS :: 1000
	ui := lists_ui(0)
	defer gler.destroy(ui)
	a, b := gler.find(ui, "a"), gler.find(ui, "b")
	base := gler.list_records(ui)
	most := base
	for k in 1 ..< RELOADS {
		gler.add_stylesheet(ui, "test.css", lists_sheet(k))
		gler.update(ui)
		most = max(most, gler.list_records(ui))
	}
	// Each reload's lists were unreachable by the next: what a sheet
	// holds is all that stays.
	testing.expectf(t, most <= base + 8, "the list pools grew from %d to %d over %d reloads", base, most, RELOADS)
	// The styles are what a UI that loaded the last sheet at once shows.
	twin := lists_ui(RELOADS - 1)
	defer gler.destroy(twin)
	ta, tb := gler.find(twin, "a"), gler.find(twin, "b")
	for pair in ([][2]gler.Node{{a, ta}, {b, tb}}) {
		sa, sb := gler.computed_style(ui, pair[0]), gler.computed_style(twin, pair[1])
		testing.expect(t, without_records(without_refs(sa)) == without_records(without_refs(sb)), "a style differs from a UI that loaded the last sheet at once")
		testing.expect_value(t, gler.rect(ui, pair[0]), gler.rect(twin, pair[1]))
	}
	testing.expect_value(t, gler.rect(ui, a).w, 120)
	testing.expect_value(t, gler.rect(ui, b).h, 20)
	canvas, twin_canvas := gler.render(ui), gler.render(twin)
	defer delete(canvas.pixels)
	defer delete(twin_canvas.pixels)
	testing.expect(t, len(canvas.pixels) > 0 && slice.equal(canvas.pixels, twin_canvas.pixels), "the render differs from a UI that loaded the last sheet at once")

	// The same sheet again finds its lists where they were: the same refs.
	before := gler.computed_style(ui, a)
	gler.add_stylesheet(ui, "test.css", lists_sheet(RELOADS - 1))
	gler.update(ui)
	testing.expect(t, gler.computed_style(ui, a) == before, "a reload of the same sheet changed a style")
	testing.expectf(t, gler.list_records(ui) <= most, "a reload of the same sheet grew the lists from %d to %d", most, gler.list_records(ui))

	// The sheet's lists went with it.
	gler.remove_stylesheet(ui, "test.css")
	gler.update(ui)
	testing.expectf(t, gler.list_records(ui) < base, "%d lists stay without a sheet (%d with one)", gler.list_records(ui), base)
}

// A transition over font-variation-settings makes a list for every value it
// passes: the lists grown past a limit are swept without a reload.
@(test)
list_pools_stay_bounded_under_a_transition :: proc(t: ^testing.T) {
	CSS :: `
#v { font-variation-settings: "wght" 100; transition: font-variation-settings 1000ms linear }
#v.on { font-variation-settings: "wght" 900 }
`
	build :: proc() -> ^gler.UI {
		ui := new_ui(CSS)
		root := gler.mount(ui, gler.col())
		gler.add(ui, root, gler.text("Hamburg", id = "v"))
		gler.update(ui)
		return ui
	}
	ui := build()
	defer gler.destroy(ui)
	v := gler.find(ui, "v")
	gler.set_class(ui, v, "on", true)
	most := 0
	for _ in 0 ..< 1000 {
		gler.step_clock(ui, 1)
		gler.update(ui)
		most = max(most, gler.list_records(ui))
	}
	// 800 distinct values (more, at 1/32) were passed over: without
	// sweeping, every one stays.
	testing.expectf(t, most <= 2 * 256 + 64, "the lists grew to %d", most)
	twin := build()
	defer gler.destroy(twin)
	gler.set_class(twin, gler.find(twin, "v"), "on", true)
	gler.step_clock(twin, 1000)
	gler.update(twin)
	sa, sb := gler.computed_style(ui, v), gler.computed_style(twin, gler.find(twin, "v"))
	testing.expect(t, without_records(without_refs(sa)) == without_records(without_refs(sb)))
	canvas, twin_canvas := gler.render(ui), gler.render(twin)
	defer delete(canvas.pixels)
	defer delete(twin_canvas.pixels)
	testing.expect(t, slice.equal(canvas.pixels, twin_canvas.pixels), "the render differs from a UI that jumped to the end")
}

// A running animation keeps running through reloads that swap the lists of
// its node's style (its name list is freed and made again each time).
@(test)
animation_survives_the_sweep_of_its_lists :: proc(t: ^testing.T) {
	sheet :: proc(k: int) -> string {
		return fmt.tprintf(`
@keyframes pulse {{ from {{ opacity: 0 }} to {{ opacity: 1 }} }}
#a {{ animation: pulse 1000ms linear infinite; background: linear-gradient(#ff0000 %d%%, #0000ff); grid-template-columns: %dpx 1fr }}
`, k % 100, 10 + k)
	}
	ui := new_ui(sheet(0))
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col())
	a := gler.add(ui, root, gler.col(id = "a"))
	gler.update(ui)
	for k in 1 ..< 60 {
		gler.step_clock(ui, 10)
		gler.add_stylesheet(ui, "test.css", sheet(k))
		gler.update(ui)
	}
	gler.step_clock(ui, 10)
	gler.update(ui)
	// 600 of its 1000 ms: still the one animation it started, at 0.6.
	testing.expect_value(t, gler.computed_style(ui, a).opacity, 0.6)
}

// Grid line and area names are interned in a table of the UI: those no style,
// sheet value or var() parse refers to are freed by the sweep after a reload.
@(private = "file")
names_sheet :: proc(k: int) -> string {
	return fmt.tprintf(`
#g {{ display: grid; width: 300px; grid-template-columns: [l%d] 100px [m%d] 1fr [r%d]; grid-template-areas: "x%d y%d" }}
#i {{ grid-column: m%d / r%d; height: 10px }}
#j {{ grid-area: x%d; height: 10px }}
#k {{ grid-column: span 1 l%d; --c: v%d; height: 10px }}
`, k, k, k, k, k, k, k, k, k, k)
}

@(private = "file")
names_ui :: proc(k: int) -> ^gler.UI {
	ui := new_ui(names_sheet(k), {400, 200})
	g := gler.mount(ui, gler.col(id = "g"))
	for id in ([]string{"i", "j", "k"}) do gler.add(ui, g, gler.col(id = id))
	gler.update(ui)
	return ui
}

@(test)
grid_names_stay_bounded_across_reloads :: proc(t: ^testing.T) {
	RELOADS :: 1000
	ui := names_ui(0)
	defer gler.destroy(ui)
	base := len(ui.grid_names)
	most := base
	for k in 1 ..< RELOADS {
		gler.add_stylesheet(ui, "test.css", names_sheet(k))
		gler.update(ui)
		most = max(most, len(ui.grid_names))
	}
	// A reload's names are unreachable by the next one.
	testing.expectf(t, most <= base + 600, "the grid names grew from %d to %d over %d reloads", base, most, RELOADS)
	testing.expectf(t, len(ui.grid_name_index) <= len(ui.grid_names), "the name index holds %d names of a table of %d", len(ui.grid_name_index), len(ui.grid_names))
	twin := names_ui(RELOADS - 1)
	defer gler.destroy(twin)
	for id in ([]string{"g", "i", "j", "k"}) {
		testing.expect_value(t, gler.rect(ui, gler.find(ui, id)), gler.rect(twin, gler.find(twin, id)))
	}
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "i")).x, 100)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "j")).x, 0)
	gler.remove_stylesheet(ui, "test.css")
	gler.update(ui)
	testing.expect_value(t, len(ui.grid_names) - len(ui.grid_name_free), 0)
}

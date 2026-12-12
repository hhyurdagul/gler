package skald_tests

import "core:fmt"
import "core:testing"
import sk "../skald"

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
	build :: proc(css: string) -> ^sk.UI {
		ui := new_ui(css)
		root := sk.mount(ui, sk.col())
		for k in 0 ..< 12 do sk.add(ui, root, sk.text("x", id = fmt.tprintf("n%d", k), class = fmt.tprintf("w d%d", k % 4)))
		sk.update(ui)
		return ui
	}
	ui := build(CSS)
	defer sk.destroy(ui)
	TICKS :: 5000
	STEP :: 7
	most := 0
	for _ in 0 ..< TICKS {
		sk.step_clock(ui, STEP)
		sk.update(ui)
		most = max(most, sk.pool_records(ui))
	}
	// Every frame interns new values (five per node), 300,000 records in
	// all without reclaiming them.
	testing.expectf(t, most <= POOL_BOUND, "the pools grew to %d records", most)
	// What the sweeps kept is what the nodes show: the same as a UI that
	// jumped there at once.
	twin := build(CSS)
	defer sk.destroy(twin)
	sk.step_clock(twin, TICKS * STEP)
	sk.update(twin)
	for k in 0 ..< 12 {
		id := fmt.tprintf("n%d", k)
		testing.expectf(t, same_style_across(ui, twin, sk.find(ui, id), sk.find(twin, id)), "#%s differs from a UI that jumped to the same time", id)
	}
	rec := sk.computed_records(ui, sk.find(ui, "n0"))
	testing.expect_value(t, rec.filter.count, 2)
	testing.expect_value(t, rec.shadows.count, 1)
}

@(test)
style_pools_stay_bounded_across_reloads :: proc(t: ^testing.T) {
	ui := new_ui()
	defer sk.destroy(ui)
	root := sk.mount(ui, sk.col())
	a := sk.add(ui, root, sk.col(id = "a"))
	b := sk.add(ui, root, sk.col(id = "b"))
	RELOADS :: 2000
	most := 0
	for k in 0 ..< RELOADS {
		// A new value each time, as written and through var().
		css := fmt.tprintf(`#a {{ box-shadow: %dpx 0 0 #000000; transform: rotate(%ddeg); filter: blur(%dpx); border-radius: %dpx; border-image-outset: %dpx }}
#b {{ --x: %dpx; text-shadow: var(--x) 1px 0 #000000; translate: var(--x); backdrop-filter: blur(var(--x)) }}`, k, k, k, k, k, k)
		sk.add_stylesheet(ui, "live.css", css)
		sk.update(ui)
		most = max(most, sk.pool_records(ui))
	}
	testing.expectf(t, most <= POOL_BOUND, "the pools grew to %d records over %d reloads", most, RELOADS)
	ra, rb := sk.computed_records(ui, a), sk.computed_records(ui, b)
	last :: f32(RELOADS - 1)
	testing.expect_value(t, ra.shadows.items[0].offset.x, last)
	testing.expect_value(t, ra.transform.list.ops[0].v[0], last)
	testing.expect_value(t, ra.border_image.outset.lengths[0].value, last)
	testing.expect_value(t, rb.text_shadows.items[0].offset.x, last)
	testing.expect_value(t, rb.transform.translate[0].value, last)
	testing.expect_value(t, rb.backdrop_filter.count, 1)
	// The sheet's values went with it: nothing but the initial records.
	sk.remove_stylesheet(ui, "live.css")
	for _ in 0 ..< 2 do sk.update(ui)
	sa := sk.computed_style(ui, a)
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
	defer sk.destroy(ui)
	root := sk.mount(ui, sk.col())
	a := sk.add(ui, root, sk.col(id = "a"))
	b := sk.add(ui, root, sk.col(id = "b", class = "same"))
	none := sk.add(ui, root, sk.col(id = "none"))
	zero := sk.add(ui, root, sk.col(id = "zero"))
	c := sk.add(ui, root, sk.col(id = "c"))
	p := sk.add(ui, root, sk.col(id = "p"))
	child := sk.add(ui, p, sk.text("t", id = "child"))
	sk.update(ui)
	sa, sb := sk.computed_style(ui, a), sk.computed_style(ui, b)
	testing.expect(t, sa.transform != 0 && sa.transform == sb.transform)
	testing.expect(t, sa.shadows != 0 && sa.shadows == sb.shadows)
	testing.expect(t, sa.radius != 0 && sa.radius == sb.radius) // the shorthand and four longhands
	sn := sk.computed_style(ui, none)
	testing.expect(t, sn.transform == 0 && sn.shadows == 0 && sn.filter == 0 && sn.decorations == 0)
	testing.expect(t, sk.computed_style(ui, zero).transform != 0) // rotate(0deg) is a value, not none
	// A transition's end shows the same record as the value it ran to.
	sk.set_class(ui, c, "on", true)
	sk.update(ui)
	sk.step_clock(ui, 50)
	sk.update(ui)
	mid := sk.computed_style(ui, c).shadows
	testing.expect(t, mid != 0 && mid != sa.shadows)
	sk.step_clock(ui, 60)
	sk.update(ui)
	testing.expect_value(t, sk.computed_style(ui, c).shadows, sa.shadows)
	// An inherited value is the parent's record.
	testing.expect(t, sk.computed_style(ui, p).text_shadows != 0)
	testing.expect_value(t, sk.computed_style(ui, child).text_shadows, sk.computed_style(ui, p).text_shadows)
}

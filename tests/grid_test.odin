package gler_tests

import "core:fmt"
import "core:math"
import "core:testing"
import "core:time"
import "../gler"

@(private = "file")
near :: proc(a, b: f32) -> bool {return math.abs(a - b) < 0.6}

@(private = "file")
expect_rect :: proc(t: ^testing.T, ui: ^gler.UI, id: string, want: [4]f32, loc := #caller_location) {
	r := gler.rect(ui, gler.find(ui, id))
	ok := near(r.x, want[0]) && near(r.y, want[1]) && near(r.w, want[2]) && near(r.h, want[3])
	testing.expectf(t, ok, "%s: got [%v %v %v %v], want %v", id, r.x, r.y, r.w, r.h, want, loc = loc)
}

// #g at the window's top-left, with children c1..cN.
@(private = "file")
grid_ui :: proc(css: string, n: int, size := [2]int{400, 300}) -> ^gler.UI {
	ui := new_ui(fmt.tprintf("#root {{ align-items: flex-start }} #g {{ display: grid }} %s", css), size)
	root := gler.mount(ui, gler.col(id = "root"))
	g := gler.add(ui, root, gler.col(id = "g"))
	for k in 1 ..= n do gler.add(ui, g, gler.col(id = fmt.tprintf("c%d", k)))
	gler.update(ui)
	return ui
}

@(test)
grid_tracks_fixed_fr_and_gaps :: proc(t: ^testing.T) {
	ui := grid_ui("#g { width: 400px; grid-template-columns: 100px 1fr 2fr; grid-auto-rows: 30px; gap: 10px 10px }", 4)
	defer gler.destroy(ui)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
	// 400 - 100 - 2*10 = 280: 1fr = 93.33.
	expect_rect(t, ui, "c1", {0, 0, 100, 30})
	expect_rect(t, ui, "c2", {110, 0, 93.33, 30})
	expect_rect(t, ui, "c3", {213.33, 0, 186.67, 30})
	expect_rect(t, ui, "c4", {0, 40, 100, 30}) // the next row
	expect_rect(t, ui, "g", {0, 0, 400, 70})
}

@(test)
grid_lines_spans_and_areas :: proc(t: ^testing.T) {
	ui := grid_ui(`
#g { width: 300px; grid-template-columns: repeat(3, 100px); grid-template-rows: [top] 20px [mid] 30px; grid-auto-rows: 10px }
#c1 { grid-column: 2 / -1 }
#c2 { grid-row: span 2; grid-column: 1 }
#c3 { grid-area: mid / 3 }
#c4 { grid-column: 2; grid-row: 3 / span 2 }
`, 4)
	defer gler.destroy(ui)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
	expect_rect(t, ui, "c1", {100, 0, 200, 20})
	expect_rect(t, ui, "c2", {0, 20, 100, 40}) // c1 left the cursor at column 2: column 1 is on the next row
	expect_rect(t, ui, "c3", {200, 20, 100, 30})
	expect_rect(t, ui, "c4", {100, 50, 100, 20}) // implicit rows of 10px

	areas := grid_ui(`
#g { width: 300px; height: 100px; grid-template: "head head" 20px "side main" 1fr / 100px 1fr }
#c1 { grid-area: main }
#c2 { grid-area: head }
#c3 { grid-area: side }
`, 3)
	defer gler.destroy(areas)
	testing.expectf(t, len(gler.style_errors(areas)) == 0, "%v", gler.style_errors(areas))
	expect_rect(t, areas, "c1", {100, 20, 200, 80})
	expect_rect(t, areas, "c2", {0, 0, 300, 20})
	expect_rect(t, areas, "c3", {0, 20, 100, 80})
}

@(test)
grid_auto_fill_auto_fit_and_alignment :: proc(t: ^testing.T) {
	fill := grid_ui("#g { width: 350px; grid-template-columns: repeat(auto-fill, minmax(100px, 1fr)); grid-auto-rows: 10px }", 4)
	defer gler.destroy(fill)
	// 3 tracks fit; they share 350.
	expect_rect(t, fill, "c1", {0, 0, 116.67, 10})
	expect_rect(t, fill, "c3", {233.33, 0, 116.67, 10})
	expect_rect(t, fill, "c4", {0, 10, 116.67, 10})

	fit := grid_ui("#g { width: 400px; grid-template-columns: repeat(auto-fit, minmax(100px, 1fr)); grid-auto-rows: 10px }", 2)
	defer gler.destroy(fit)
	// 4 repeats, 2 empty collapse: the two items share the width.
	expect_rect(t, fit, "c1", {0, 0, 200, 10})
	expect_rect(t, fit, "c2", {200, 0, 200, 10})

	align := grid_ui(`
#g { width: 200px; grid-template-columns: 100px 100px; grid-template-rows: 50px; justify-items: center }
#c1, #c2 { width: 20px; height: 10px }
#c2 { justify-self: end; align-self: end }
`, 2)
	defer gler.destroy(align)
	expect_rect(t, align, "c1", {40, 0, 20, 10})
	expect_rect(t, align, "c2", {180, 40, 20, 10})
}

@(test)
grid_dense_flow_and_intrinsic_size :: proc(t: ^testing.T) {
	dense := grid_ui(`
#g { width: 300px; grid-template-columns: repeat(3, 100px); grid-auto-rows: 10px; grid-auto-flow: row dense }
#c1 { grid-column: span 2 }
#c2 { grid-column: span 2 }
`, 3)
	defer gler.destroy(dense)
	// c2 does not fit after c1: next row; c3 backfills the hole after c1.
	expect_rect(t, dense, "c1", {0, 0, 200, 10})
	expect_rect(t, dense, "c2", {0, 10, 200, 10})
	expect_rect(t, dense, "c3", {200, 0, 100, 10})

	// In a row, the grid is as wide as its tracks.
	ui := new_ui(`
#root { flex-direction: row; align-items: flex-start }
#g { display: grid; grid-template-columns: 50px auto; column-gap: 5px }
#wide { width: 70px; height: 10px }
`)
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	g := gler.add(ui, root, gler.col(id = "g"))
	gler.add(ui, g, gler.col(id = "a"))
	gler.add(ui, g, gler.col(id = "wide"))
	gler.update(ui)
	expect_rect(t, ui, "g", {0, 0, 125, 10})
	expect_rect(t, ui, "wide", {55, 0, 70, 10})
}

@(test)
grid_values_are_validated :: proc(t: ^testing.T) {
	good := []string {
		"grid-template-columns: [a] 1fr [b c] minmax(10px, auto) fit-content(20%) repeat(2, [x] 5px) [end]",
		"grid-template-rows: repeat(auto-fit, minmax(10px, 1fr))",
		"grid: auto-flow dense 40px / 1fr 2fr",
		"grid: 20px 1fr / auto-flow 30px",
		"grid-template: none",
		"grid-area: a / b / c / d",
		"grid-row: 1 / span 2 x",
		"grid-column: -1",
		"place-items: center start; place-self: end; place-content: space-between center",
		"display: inline-grid; justify-items: left; justify-self: right",
	}
	bad := []string {
		"grid-template-columns: 1fr minmax(1fr, 2fr)",
		"grid-template-columns: repeat(auto-fill, 1fr)",
		"grid-template-columns: repeat(auto-fill, 10px) repeat(auto-fit, 10px)",
		"grid-template-columns: repeat(0, 10px)",
		"grid-template-columns: subgrid",
		"grid-template: \"a b\" / none",
		"grid-template-areas: \"a b\" \"a\"",
		"grid-template-areas: \"a b a\"",
		"grid-row: 0",
		"grid-row: span -1",
		"grid-column: auto / auto / auto",
		"grid-auto-flow: row column",
		"grid-auto-columns: [a] 10px",
		"justify-items: auto",
	}
	for decl in good {
		u := new_ui(fmt.tprintf("#x {{ %s }}", decl))
		testing.expectf(t, len(gler.style_errors(u)) == 0, "%s: %v", decl, gler.style_errors(u))
		gler.destroy(u)
	}
	for decl in bad {
		u := new_ui(fmt.tprintf("#x {{ %s }}", decl))
		testing.expectf(t, len(gler.style_errors(u)) == 1, "%s should fail once, got %v", decl, gler.style_errors(u))
		gler.destroy(u)
	}
}

// A grid item with a definite height contributes it even when it clips
// (`overflow: hidden`), so a grid in a scrolling column keeps its rows
// apart instead of shrinking to its gaps.
@(test)
grid_clipping_items_keep_their_height :: proc(t: ^testing.T) {
	ui := new_ui(`#page { height: 300px; overflow: auto } #g { display: grid; grid-template-columns: repeat(3, 1fr); gap: 10px } .c { height: 56px; overflow: hidden } #more { height: 400px; flex-shrink: 0 }`, {400, 400})
	defer gler.destroy(ui)
	kids := make([]gler.Desc, 6, context.temp_allocator)
	for &k in kids do k = gler.row(class = "c", children = {gler.text("Title")})
	gler.mount(ui, gler.col(id = "page", children = {gler.col(id = "g", children = kids), gler.col(id = "more")}))
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "g")).h, 122) // 2 rows of 56 + a 10px gap
}

// Implicit columns the areas map makes explicit take grid-auto-columns in
// turn from the end of the template; before line 1 they run backwards from
// the last one.
@(test)
grid_areas_columns_take_auto_columns :: proc(t: ^testing.T) {
	ui := grid_ui(`#g { grid-template-areas: "a b c"; grid-auto-columns: 10px 20px; grid-auto-rows: 5px }`, 4)
	defer gler.destroy(ui)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
	expect_rect(t, ui, "c1", {0, 0, 10, 5})
	expect_rect(t, ui, "c2", {10, 0, 20, 5})
	expect_rect(t, ui, "c3", {30, 0, 10, 5})
	expect_rect(t, ui, "c4", {0, 5, 10, 5})

	// A template column first: the auto pattern starts after it.
	with_template := grid_ui(`#g { grid-template-columns: 50px; grid-template-areas: "a b c"; grid-auto-columns: 10px 20px }`, 3)
	defer gler.destroy(with_template)
	expect_rect(t, with_template, "c1", {0, 0, 50, 0})
	expect_rect(t, with_template, "c2", {50, 0, 10, 0})
	expect_rect(t, with_template, "c3", {60, 0, 20, 0})

	// Tracks before line 1: the last auto track is next to it.
	before := grid_ui(`#g { grid-template-columns: 50px; grid-auto-columns: 10px 20px 30px } #c1 { grid-column: -5 / -3 } #c2 { grid-column: 1 }`, 2)
	defer gler.destroy(before)
	// Three tracks before line 1, nearest first: 30px, 20px, 10px.
	expect_rect(t, before, "c1", {0, 0, 30, 0}) // lines -5 to -3: the 10px and 20px ones
	expect_rect(t, before, "c2", {60, 0, 50, 0})

	// The same on the row axis: the areas' row is explicit, with no row
	// template, so it takes the first auto row.
	rows := grid_ui(`#g { grid-template-columns: 70px 10px; grid-template-areas: "x y"; grid-auto-rows: 30px 20px }`, 3)
	defer gler.destroy(rows)
	expect_rect(t, rows, "c1", {0, 0, 70, 30})
	expect_rect(t, rows, "c3", {0, 30, 70, 20})
}

// More tracks than the limit are dropped, whether they come from repeat()
// counts, auto-fill or explicit lines: no index wraps and layout stays fast.
@(test)
grid_track_limit :: proc(t: ^testing.T) {
	// 10000 x 4 tracks clamp to 10000; the last line is track 10000.
	four := grid_ui("#g { grid-template-columns: repeat(10000, 1px 1px 1px 1px) } #c1 { grid-column: -2 }", 1)
	defer gler.destroy(four)
	testing.expectf(t, len(gler.style_errors(four)) == 0, "%v", gler.style_errors(four))
	expect_rect(t, four, "c1", {9999, 0, 1, 0})
	expect_rect(t, four, "g", {0, 0, 10000, 0})

	// auto-fill with 40000 fitting tracks stops at 10000.
	fill := grid_ui("#g { width: 40000px; grid-template-columns: repeat(auto-fill, 1px) } #c1 { grid-column: -2 }", 1)
	defer gler.destroy(fill)
	expect_rect(t, fill, "c1", {9999, 0, 1, 0})

	// Lines past the limit clamp to it: no implicit track beyond it.
	far := grid_ui("#g { grid-auto-columns: 1px; grid-auto-rows: 1px } #c1 { grid-column: 10000 / span 10000 }", 1)
	defer gler.destroy(far)
	expect_rect(t, far, "c1", {9999, 0, 1, 1})
}

@(test)
grid_huge_declarations_lay_out_fast :: proc(t: ^testing.T) {
	// 1e7 tracks of 0.001px: clamped to 10000 of them.
	start := time.tick_now()
	tiny := grid_ui("#g { width: 10000px; grid-template-columns: repeat(auto-fill, 0.001px) } #c1 { grid-column: -2 }", 1)
	defer gler.destroy(tiny)
	took := time.tick_since(start)
	testing.expectf(t, took < 500 * time.Millisecond, "auto-fill 0.001px took %v", took)
	r := gler.rect(tiny, gler.find(tiny, "c1"))
	testing.expectf(t, math.abs(r.x - 9.999) < 0.01, "c1.x = %v, want 9.999 (10000 tracks of 0.001px)", r.x)

	// 1e8 cells in one item; a second item auto-places after it.
	start = time.tick_now()
	area := grid_ui("#g { grid-auto-columns: 1px; grid-auto-rows: 1px } #c1 { grid-row: 1 / 10000; grid-column: 1 / 10000 }", 2)
	defer gler.destroy(area)
	took = time.tick_since(start)
	testing.expectf(t, took < 500 * time.Millisecond, "1e8-cell item took %v", took)
	expect_rect(t, area, "c1", {0, 0, 9999, 9999})
	expect_rect(t, area, "c2", {0, 9999, 1, 1}) // every cell of the first 9999 rows is taken

	// Extreme lines on both axes (both clamp): the item spans 20000 tracks.
	wide := grid_ui("#g { grid-auto-columns: 1px; grid-auto-rows: 1px } #c1 { grid-row: -10000 / 10000; grid-column: -10000 / 10000 }", 1)
	defer gler.destroy(wide)
	r = gler.rect(wide, gler.find(wide, "c1"))
	testing.expectf(t, r.w > 9000 && r.h > 9000, "c1 = %v", r)
}

@(test)
grid_min_width_zero_shrinks_a_clipped_item_in_an_auto_track :: proc(t: ^testing.T) {
	build :: proc(item_css: string) -> ^gler.UI {
		ui := grid_ui(fmt.tprintf("#g {{ width: 100px; grid-template-columns: auto }} #c1 {{ overflow: hidden; height: 10px; %s }} #big {{ width: 200px; height: 10px; flex-shrink: 0 }}", item_css), 1)
		gler.add(ui, gler.find(ui, "c1"), gler.col(id = "big"))
		gler.update(ui)
		return ui
	}
	// Chromium: the track takes the 100px there is and the item clips.
	zero := build("min-width: 0")
	defer gler.destroy(zero)
	expect_rect(t, zero, "c1", {0, 0, 100, 10})
	expect_rect(t, zero, "g", {0, 0, 100, 10})

	// A clipped item's automatic minimum is 0 too (Chromium).
	auto := build("")
	defer gler.destroy(auto)
	expect_rect(t, auto, "c1", {0, 0, 100, 10})

	// A bigger explicit minimum is the track's minimum; a smaller one lowers it.
	wide := build("min-width: 150px")
	defer gler.destroy(wide)
	expect_rect(t, wide, "c1", {0, 0, 150, 10})
	small := build("min-width: 30px")
	defer gler.destroy(small)
	expect_rect(t, small, "c1", {0, 0, 100, 10})
}

// `1fr` is minmax(auto, 1fr): an item wider than its share keeps its
// width and the other flexible track takes what is left.
@(test)
grid_fr_track_keeps_its_item_minimum :: proc(t: ^testing.T) {
	ui := grid_ui("#g { width: 200px; grid-template-columns: 1fr 1fr } #c1 { width: 150px; height: 10px }", 2)
	defer gler.destroy(ui)
	expect_rect(t, ui, "c1", {0, 0, 150, 10})
	expect_rect(t, ui, "c2", {150, 0, 50, 10})
}

// `span 2 name` runs to the second line of that name, from either edge.
@(test)
grid_named_span_counts_named_lines :: proc(t: ^testing.T) {
	ui := grid_ui(
		`#g { width: 250px; grid-template-columns: 50px [b] 50px 50px [b] 50px 50px; grid-auto-rows: 10px }
#c1 { grid-column: 1 / span 2 b }
#c2 { grid-column: span 1 b / 6; grid-row: 2 }`,
		2,
	)
	defer gler.destroy(ui)
	expect_rect(t, ui, "c1", {0, 0, 150, 10})
	expect_rect(t, ui, "c2", {150, 10, 100, 10})
}

// auto-fit's collapsed tracks take no part in distributing the free space.
@(test)
grid_auto_fit_collapsed_tracks_do_not_split_free_space :: proc(t: ^testing.T) {
	ui := grid_ui(
		"#g { width: 400px; justify-content: space-between; grid-template-columns: repeat(auto-fit, 50px); grid-auto-rows: 10px }",
		2,
	)
	defer gler.destroy(ui)
	expect_rect(t, ui, "c1", {0, 0, 50, 10})
	expect_rect(t, ui, "c2", {350, 0, 50, 10})
}

// repeat(auto-fill) rows fill a height the grid only gets from layout: a
// flex item's flexed height, a % of a definite height, a grid area it
// stretches across; a min-height as few rows as fill it. Expected rects are
// Chromium's for the same CSS.
@(test)
grid_auto_fill_rows_fill_laid_out_height :: proc(t: ^testing.T) {
	ROWS :: "#root { height: 600px } #g { display: grid; grid-template-columns: 100px; grid-template-rows: repeat(auto-fill, 50px); grid-auto-rows: 60px } #c2 { grid-row: -2 }"
	// The items go in a grid `g` below an optional box `h`, in a wrapper
	// `w` when `wrap`.
	build :: proc(css: string, wrap := false, n := 3) -> ^gler.UI {
		ui := new_ui(css, {780, 600})
		root := gler.mount(ui, gler.col(id = "root"))
		gler.add(ui, root, gler.col(id = "h"))
		parent := gler.add(ui, root, gler.col(id = "w")) if wrap else root
		g := gler.add(ui, parent, gler.col(id = "g"))
		for k in 1 ..= n do gler.add(ui, g, gler.col(id = fmt.tprintf("c%d", k)))
		gler.update(ui)
		return ui
	}

	// flex: 1 below a 100px box in the 600px window: 500px, 10 rows; c2 on
	// the last one.
	flexed := build(fmt.tprintf("%s #h {{ height: 100px; flex: none }} #h.tall {{ height: 200px }} #g {{ flex: 1 }}", ROWS))
	defer gler.destroy(flexed)
	testing.expectf(t, len(gler.style_errors(flexed)) == 0, "%v", gler.style_errors(flexed))
	expect_rect(t, flexed, "g", {0, 100, 780, 500})
	expect_rect(t, flexed, "c1", {0, 100, 100, 50})
	expect_rect(t, flexed, "c2", {0, 550, 100, 50})
	expect_rect(t, flexed, "c3", {0, 150, 100, 50})
	// A taller box above leaves 400px: 8 rows, in an incremental layout.
	gler.set_class(flexed, gler.find(flexed, "h"), "tall", true)
	gler.update(flexed)
	expect_rect(t, flexed, "c1", {0, 200, 100, 50})
	expect_rect(t, flexed, "c2", {0, 550, 100, 50})
	gler.set_class(flexed, gler.find(flexed, "h"), "tall", false)
	gler.update(flexed)
	expect_rect(t, flexed, "c2", {0, 550, 100, 50})
	expect_rect(t, flexed, "c3", {0, 150, 100, 50})

	// height: 100% of a 300px box: 6 rows; 50% of a flex: 1 box (600px): 6.
	pct := build(fmt.tprintf("%s #h {{ height: 0 }} #w {{ height: 300px; flex: none }} #g {{ height: 100%% }}", ROWS), wrap = true)
	defer gler.destroy(pct)
	expect_rect(t, pct, "g", {0, 0, 780, 300})
	expect_rect(t, pct, "c2", {0, 250, 100, 50})
	expect_rect(t, pct, "c3", {0, 50, 100, 50})
	half := build(fmt.tprintf("%s #h {{ height: 0 }} #w {{ flex: 1 }} #g {{ height: 50%% }}", ROWS), wrap = true)
	defer gler.destroy(half)
	expect_rect(t, half, "c2", {0, 250, 100, 50})

	// Stretched across a 240px grid row: 4 rows.
	area := build(fmt.tprintf("%s #h {{ height: 0 }} #w {{ display: grid; grid-template-rows: 240px; flex: none }}", ROWS), wrap = true)
	defer gler.destroy(area)
	expect_rect(t, area, "g", {0, 0, 780, 240})
	expect_rect(t, area, "c2", {0, 150, 100, 50})

	// min-height: 170px: as few rows as fill it, 4 (200px).
	least := build(fmt.tprintf("%s #root {{ align-items: flex-start }} #h {{ height: 0 }} #g {{ min-height: 170px; flex: none }}", ROWS))
	defer gler.destroy(least)
	expect_rect(t, least, "g", {0, 0, 100, 200})
	expect_rect(t, least, "c2", {0, 150, 100, 50})

	// Centered in a row its height is its content's: indefinite, 1 row (c2
	// on it, the others on implicit rows).
	centered := build(fmt.tprintf("%s #root {{ flex-direction: row; align-items: center }} #h {{ width: 0 }}", ROWS))
	defer gler.destroy(centered)
	expect_rect(t, centered, "g", {0, 215, 100, 170})
	expect_rect(t, centered, "c1", {0, 265, 100, 60})
	expect_rect(t, centered, "c2", {0, 215, 100, 50})
}

// A column-flow grid whose rows fill its flexed height puts its items in
// columns by them: the columns follow the rows' count, in whole and
// incremental layouts. Expected rects are Chromium's.
@(test)
grid_auto_fill_rows_move_items_to_columns :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { height: 600px }
#h { height: 100px; flex: none }
#h.tall { height: 200px }
#g { display: grid; grid-auto-flow: column; grid-template-rows: repeat(auto-fill, 50px); grid-auto-columns: minmax(min-content, max-content); flex: 1 }
#c1 { width: 30px }
#c5 { width: 40px }
#c11 { width: 70px }
`, {780, 600})
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	gler.add(ui, root, gler.col(id = "h"))
	g := gler.add(ui, root, gler.col(id = "g"))
	for k in 1 ..= 11 do gler.add(ui, g, gler.col(id = fmt.tprintf("c%d", k)))
	gler.update(ui)
	testing.expectf(t, len(gler.style_errors(ui)) == 0, "%v", gler.style_errors(ui))
	// 500px: 10 rows, c11 starts the second column.
	expect_rect(t, ui, "c1", {0, 100, 30, 50})
	expect_rect(t, ui, "c2", {0, 150, 40, 50})
	expect_rect(t, ui, "c10", {0, 550, 40, 50})
	expect_rect(t, ui, "c11", {40, 100, 70, 50})
	// 400px: 8 rows; c9 to c11 make the second column, as wide as c11.
	gler.set_class(ui, gler.find(ui, "h"), "tall", true)
	gler.update(ui)
	expect_rect(t, ui, "c8", {0, 550, 40, 50})
	expect_rect(t, ui, "c9", {40, 200, 70, 50})
	expect_rect(t, ui, "c11", {40, 300, 70, 50})
	gler.set_class(ui, gler.find(ui, "h"), "tall", false)
	gler.update(ui)
	expect_rect(t, ui, "c10", {0, 550, 40, 50})
	expect_rect(t, ui, "c11", {40, 100, 70, 50})
}

// Whether a height is definite comes down from the boxes above: a column
// that stops stretching (its min-height keeps it as tall) leaves its flex
// items' heights indefinite, and the grid's rows go back to one repetition,
// in an incremental layout that moves no box. Expected rects are Chromium's.
@(test)
grid_auto_fill_rows_follow_definiteness_from_above :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { height: 600px; flex-direction: row }
#x { width: 200px }
#x.loose { align-self: flex-start; min-height: 600px }
#w, #g { flex: 1 }
#g { display: grid; grid-template-columns: 100px; grid-template-rows: repeat(auto-fill, 50px); grid-auto-rows: 60px }
#c2 { grid-row: -2 }
`, {780, 600})
	defer gler.destroy(ui)
	root := gler.mount(ui, gler.col(id = "root"))
	x := gler.add(ui, root, gler.col(id = "x"))
	w := gler.add(ui, x, gler.col(id = "w"))
	g := gler.add(ui, w, gler.col(id = "g"))
	for k in 1 ..= 3 do gler.add(ui, g, gler.col(id = fmt.tprintf("c%d", k)))
	gler.update(ui)
	expect_rect(t, ui, "g", {0, 0, 200, 600})
	expect_rect(t, ui, "c2", {0, 550, 100, 50}) // 12 rows
	expect_rect(t, ui, "c3", {0, 50, 100, 50})
	gler.set_class(ui, x, "loose", true)
	gler.update(ui)
	expect_rect(t, ui, "g", {0, 0, 200, 600})
	expect_rect(t, ui, "c2", {0, 0, 100, 50}) // 1 row, then implicit ones
	expect_rect(t, ui, "c1", {0, 50, 100, 60})
	expect_rect(t, ui, "c3", {0, 110, 100, 60})
	gler.set_class(ui, x, "loose", false)
	gler.update(ui)
	expect_rect(t, ui, "c2", {0, 550, 100, 50})
}

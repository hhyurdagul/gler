package skald_tests

import "core:fmt"
import "core:math"
import "core:testing"
import "core:time"
import sk "../skald"

@(private = "file")
near :: proc(a, b: f32) -> bool {return math.abs(a - b) < 0.6}

@(private = "file")
expect_rect :: proc(t: ^testing.T, ui: ^sk.UI, id: string, want: [4]f32, loc := #caller_location) {
	r := sk.rect(ui, sk.find(ui, id))
	ok := near(r.x, want[0]) && near(r.y, want[1]) && near(r.w, want[2]) && near(r.h, want[3])
	testing.expectf(t, ok, "%s: got [%v %v %v %v], want %v", id, r.x, r.y, r.w, r.h, want, loc = loc)
}

// #g at the window's top-left, with children c1..cN.
@(private = "file")
grid_ui :: proc(css: string, n: int, size := [2]int{400, 300}) -> ^sk.UI {
	ui := new_ui(fmt.tprintf("#root {{ align-items: flex-start }} #g {{ display: grid }} %s", css), size)
	root := sk.mount(ui, sk.col(id = "root"))
	g := sk.add(ui, root, sk.col(id = "g"))
	for k in 1 ..= n do sk.add(ui, g, sk.col(id = fmt.tprintf("c%d", k)))
	sk.update(ui)
	return ui
}

@(test)
grid_tracks_fixed_fr_and_gaps :: proc(t: ^testing.T) {
	ui := grid_ui("#g { width: 400px; grid-template-columns: 100px 1fr 2fr; grid-auto-rows: 30px; gap: 10px 10px }", 4)
	defer sk.destroy(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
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
	defer sk.destroy(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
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
	defer sk.destroy(areas)
	testing.expectf(t, len(sk.style_errors(areas)) == 0, "%v", sk.style_errors(areas))
	expect_rect(t, areas, "c1", {100, 20, 200, 80})
	expect_rect(t, areas, "c2", {0, 0, 300, 20})
	expect_rect(t, areas, "c3", {0, 20, 100, 80})
}

@(test)
grid_auto_fill_auto_fit_and_alignment :: proc(t: ^testing.T) {
	fill := grid_ui("#g { width: 350px; grid-template-columns: repeat(auto-fill, minmax(100px, 1fr)); grid-auto-rows: 10px }", 4)
	defer sk.destroy(fill)
	// 3 tracks fit; they share 350.
	expect_rect(t, fill, "c1", {0, 0, 116.67, 10})
	expect_rect(t, fill, "c3", {233.33, 0, 116.67, 10})
	expect_rect(t, fill, "c4", {0, 10, 116.67, 10})

	fit := grid_ui("#g { width: 400px; grid-template-columns: repeat(auto-fit, minmax(100px, 1fr)); grid-auto-rows: 10px }", 2)
	defer sk.destroy(fit)
	// 4 repeats, 2 empty collapse: the two items share the width.
	expect_rect(t, fit, "c1", {0, 0, 200, 10})
	expect_rect(t, fit, "c2", {200, 0, 200, 10})

	align := grid_ui(`
#g { width: 200px; grid-template-columns: 100px 100px; grid-template-rows: 50px; justify-items: center }
#c1, #c2 { width: 20px; height: 10px }
#c2 { justify-self: end; align-self: end }
`, 2)
	defer sk.destroy(align)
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
	defer sk.destroy(dense)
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
	defer sk.destroy(ui)
	root := sk.mount(ui, sk.col(id = "root"))
	g := sk.add(ui, root, sk.col(id = "g"))
	sk.add(ui, g, sk.col(id = "a"))
	sk.add(ui, g, sk.col(id = "wide"))
	sk.update(ui)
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
		testing.expectf(t, len(sk.style_errors(u)) == 0, "%s: %v", decl, sk.style_errors(u))
		sk.destroy(u)
	}
	for decl in bad {
		u := new_ui(fmt.tprintf("#x {{ %s }}", decl))
		testing.expectf(t, len(sk.style_errors(u)) == 1, "%s should fail once, got %v", decl, sk.style_errors(u))
		sk.destroy(u)
	}
}

// A grid item with a definite height contributes it even when it clips
// (`overflow: hidden`), so a grid in a scrolling column keeps its rows
// apart instead of shrinking to its gaps.
@(test)
grid_clipping_items_keep_their_height :: proc(t: ^testing.T) {
	ui := new_ui(`#page { height: 300px; overflow: auto } #g { display: grid; grid-template-columns: repeat(3, 1fr); gap: 10px } .c { height: 56px; overflow: hidden } #more { height: 400px; flex-shrink: 0 }`, {400, 400})
	defer sk.destroy(ui)
	kids := make([]sk.Desc, 6, context.temp_allocator)
	for &k in kids do k = sk.row(class = "c", children = {sk.text("Title")})
	sk.mount(ui, sk.col(id = "page", children = {sk.col(id = "g", children = kids), sk.col(id = "more")}))
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "g")).h, 122) // 2 rows of 56 + a 10px gap
}

// Implicit columns the areas map makes explicit take grid-auto-columns in
// turn from the end of the template; before line 1 they run backwards from
// the last one.
@(test)
grid_areas_columns_take_auto_columns :: proc(t: ^testing.T) {
	ui := grid_ui(`#g { grid-template-areas: "a b c"; grid-auto-columns: 10px 20px; grid-auto-rows: 5px }`, 4)
	defer sk.destroy(ui)
	testing.expectf(t, len(sk.style_errors(ui)) == 0, "%v", sk.style_errors(ui))
	expect_rect(t, ui, "c1", {0, 0, 10, 5})
	expect_rect(t, ui, "c2", {10, 0, 20, 5})
	expect_rect(t, ui, "c3", {30, 0, 10, 5})
	expect_rect(t, ui, "c4", {0, 5, 10, 5})

	// A template column first: the auto pattern starts after it.
	with_template := grid_ui(`#g { grid-template-columns: 50px; grid-template-areas: "a b c"; grid-auto-columns: 10px 20px }`, 3)
	defer sk.destroy(with_template)
	expect_rect(t, with_template, "c1", {0, 0, 50, 0})
	expect_rect(t, with_template, "c2", {50, 0, 10, 0})
	expect_rect(t, with_template, "c3", {60, 0, 20, 0})

	// Tracks before line 1: the last auto track is next to it.
	before := grid_ui(`#g { grid-template-columns: 50px; grid-auto-columns: 10px 20px 30px } #c1 { grid-column: -5 / -3 } #c2 { grid-column: 1 }`, 2)
	defer sk.destroy(before)
	// Three tracks before line 1, nearest first: 30px, 20px, 10px.
	expect_rect(t, before, "c1", {0, 0, 30, 0}) // lines -5 to -3: the 10px and 20px ones
	expect_rect(t, before, "c2", {60, 0, 50, 0})

	// The same on the row axis: the areas' row is explicit, with no row
	// template, so it takes the first auto row.
	rows := grid_ui(`#g { grid-template-columns: 70px 10px; grid-template-areas: "x y"; grid-auto-rows: 30px 20px }`, 3)
	defer sk.destroy(rows)
	expect_rect(t, rows, "c1", {0, 0, 70, 30})
	expect_rect(t, rows, "c3", {0, 30, 70, 20})
}

// More tracks than the limit are dropped, whether they come from repeat()
// counts, auto-fill or explicit lines: no index wraps and layout stays fast.
@(test)
grid_track_limit :: proc(t: ^testing.T) {
	// 10000 x 4 tracks clamp to 10000; the last line is track 10000.
	four := grid_ui("#g { grid-template-columns: repeat(10000, 1px 1px 1px 1px) } #c1 { grid-column: -2 }", 1)
	defer sk.destroy(four)
	testing.expectf(t, len(sk.style_errors(four)) == 0, "%v", sk.style_errors(four))
	expect_rect(t, four, "c1", {9999, 0, 1, 0})
	expect_rect(t, four, "g", {0, 0, 10000, 0})

	// auto-fill with 40000 fitting tracks stops at 10000.
	fill := grid_ui("#g { width: 40000px; grid-template-columns: repeat(auto-fill, 1px) } #c1 { grid-column: -2 }", 1)
	defer sk.destroy(fill)
	expect_rect(t, fill, "c1", {9999, 0, 1, 0})

	// Lines past the limit clamp to it: no implicit track beyond it.
	far := grid_ui("#g { grid-auto-columns: 1px; grid-auto-rows: 1px } #c1 { grid-column: 10000 / span 10000 }", 1)
	defer sk.destroy(far)
	expect_rect(t, far, "c1", {9999, 0, 1, 1})
}

@(test)
grid_huge_declarations_lay_out_fast :: proc(t: ^testing.T) {
	// 1e7 tracks of 0.001px: clamped to 10000 of them.
	start := time.tick_now()
	tiny := grid_ui("#g { width: 10000px; grid-template-columns: repeat(auto-fill, 0.001px) } #c1 { grid-column: -2 }", 1)
	defer sk.destroy(tiny)
	took := time.tick_since(start)
	testing.expectf(t, took < 500 * time.Millisecond, "auto-fill 0.001px took %v", took)
	r := sk.rect(tiny, sk.find(tiny, "c1"))
	testing.expectf(t, math.abs(r.x - 9.999) < 0.01, "c1.x = %v, want 9.999 (10000 tracks of 0.001px)", r.x)

	// 1e8 cells in one item; a second item auto-places after it.
	start = time.tick_now()
	area := grid_ui("#g { grid-auto-columns: 1px; grid-auto-rows: 1px } #c1 { grid-row: 1 / 10000; grid-column: 1 / 10000 }", 2)
	defer sk.destroy(area)
	took = time.tick_since(start)
	testing.expectf(t, took < 500 * time.Millisecond, "1e8-cell item took %v", took)
	expect_rect(t, area, "c1", {0, 0, 9999, 9999})
	expect_rect(t, area, "c2", {0, 9999, 1, 1}) // every cell of the first 9999 rows is taken

	// Extreme lines on both axes (both clamp): the item spans 20000 tracks.
	wide := grid_ui("#g { grid-auto-columns: 1px; grid-auto-rows: 1px } #c1 { grid-row: -10000 / 10000; grid-column: -10000 / 10000 }", 1)
	defer sk.destroy(wide)
	r = sk.rect(wide, sk.find(wide, "c1"))
	testing.expectf(t, r.w > 9000 && r.h > 9000, "c1 = %v", r)
}

@(test)
grid_min_width_zero_shrinks_a_clipped_item_in_an_auto_track :: proc(t: ^testing.T) {
	build :: proc(item_css: string) -> ^sk.UI {
		ui := grid_ui(fmt.tprintf("#g {{ width: 100px; grid-template-columns: auto }} #c1 {{ overflow: hidden; height: 10px; %s }} #big {{ width: 200px; height: 10px; flex-shrink: 0 }}", item_css), 1)
		sk.add(ui, sk.find(ui, "c1"), sk.col(id = "big"))
		sk.update(ui)
		return ui
	}
	// Chromium: the track takes the 100px there is and the item clips.
	zero := build("min-width: 0")
	defer sk.destroy(zero)
	expect_rect(t, zero, "c1", {0, 0, 100, 10})
	expect_rect(t, zero, "g", {0, 0, 100, 10})

	// With the automatic minimum, the content's width is the track's minimum.
	auto := build("")
	defer sk.destroy(auto)
	expect_rect(t, auto, "c1", {0, 0, 200, 10})

	// A bigger explicit minimum is the track's minimum; a smaller one lowers it.
	wide := build("min-width: 150px")
	defer sk.destroy(wide)
	expect_rect(t, wide, "c1", {0, 0, 150, 10})
	small := build("min-width: 30px")
	defer sk.destroy(small)
	expect_rect(t, small, "c1", {0, 0, 100, 10})
}

// `1fr` is minmax(auto, 1fr): an item wider than its share keeps its
// width and the other flexible track takes what is left.
@(test)
grid_fr_track_keeps_its_item_minimum :: proc(t: ^testing.T) {
	ui := grid_ui("#g { width: 200px; grid-template-columns: 1fr 1fr } #c1 { width: 150px; height: 10px }", 2)
	defer sk.destroy(ui)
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
	defer sk.destroy(ui)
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
	defer sk.destroy(ui)
	expect_rect(t, ui, "c1", {0, 0, 50, 10})
	expect_rect(t, ui, "c2", {350, 0, 50, 10})
}

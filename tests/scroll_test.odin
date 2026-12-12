package skald_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import sk "../skald"
import raster "../skald/raster"

// Window 300x200: a header, then a list of 20 rows of 30px that has to scroll.
@(private = "file")
list_ui :: proc() -> ^sk.UI {
	ui := new_ui(`
:root { background: #ffffff }
#root { flex: 1 }
#header { height: 40px }
#list { flex: 1; overflow: auto; background: #ffffff }
.row { height: 30px; flex-shrink: 0; background: #000000 }
`, {300, 200})
	rows := make([]sk.Desc, 20, context.temp_allocator)
	for &r, k in rows do r = sk.button(fmt.tprintf("row %d", k), Msg.Inc, id = fmt.tprintf("row-%d", k), class = "row")
	sk.mount(ui, sk.col(id = "root", children = {sk.text("Header", id = "header"), sk.col(id = "list", children = rows)}))
	sk.update(ui)
	return ui
}

@(test)
scroll_container_shrinks_and_scrolls :: proc(t: ^testing.T) {
	ui := list_ui()
	defer sk.destroy(ui)
	list := sk.find(ui, "list")
	r := sk.rect(ui, list)
	// The list gets what is left of the window; its content scrolls inside.
	testing.expect_value(t, r.y, 40)
	testing.expect_value(t, r.h, 160)
	tree := sk.snapshot_text(ui, context.temp_allocator)
	testing.expect(t, strings.contains(tree, "scroll=0,0/0,440"))
	testing.expect(t, strings.contains(tree, `button #row-19 .row "row 19" clipped action=Inc`))

	center := [2]f32{r.x + r.w / 2, r.y + r.h / 2}
	testing.expect(t, sk.pointer_wheel(ui, center, {0, 100}))
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "row-0")).y, 40 - 100)
	testing.expect(t, sk.pointer_wheel(ui, center, {0, 1e6}))
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "row-19")).y + 30, 200) // last row at the bottom
	testing.expect(t, !sk.pointer_wheel(ui, center, {0, 50}))                // already at the end
	testing.expect(t, !sk.pointer_wheel(ui, {150, 20}, {0, -50}))           // over the header: nothing scrolls

	// Rows scrolled away cannot be hit: above the list is the header.
	hit, ok := sk.node_at(ui, {150, 20})
	testing.expect(t, ok && sk.node_id(ui, hit) == "header")
}

@(test)
click_and_tab_scroll_into_view :: proc(t: ^testing.T) {
	ui := list_ui()
	defer sk.destroy(ui)
	before := sk.take_snapshot(ui, context.temp_allocator)
	testing.expect_value(t, sk.click(ui, sk.find(ui, "row-12")), sk.Click_Result.Clicked)
	after := sk.take_snapshot(ui, context.temp_allocator)
	diff := sk.diff_snapshots(before, after, context.temp_allocator)
	// One scroll line, no flood of moved rows.
	joined := strings.join(diff, "\n", context.temp_allocator)
	testing.expectf(t, strings.contains(joined, "#list scroll 0,0 → 0,230"), "diff:\n%s", joined)
	testing.expectf(t, !strings.contains(joined, " rect "), "diff:\n%s", joined)
	n := 0
	for ev in sk.poll(ui) do if ev.kind == .Action do n += 1
	testing.expect_value(t, n, 1)

	// Tab to the last row brings it into view; PageUp scrolls back.
	sk.focus(ui, sk.find(ui, "row-19"))
	r := sk.rect(ui, sk.find(ui, "row-19"))
	testing.expect_value(t, r.y + r.h, 200)
	sk.key_down(ui, .Page_Up)
	testing.expect(t, sk.rect(ui, sk.find(ui, "row-19")).y > 200)
}

@(test)
scrolled_content_is_clipped_when_drawn :: proc(t: ^testing.T) {
	ui := list_ui()
	defer sk.destroy(ui)
	sk.pointer_wheel(ui, {150, 120}, {0, 15}) // rows straddle the list's top edge
	canvas := sk.render(ui)
	defer raster.destroy_canvas(&canvas)
	// The header area stays white: row 0, partly scrolled above the list, is cut.
	for y in 25 ..< 40 {
		for x in 0 ..< 300 {
			p := raster.pixel(&canvas, x, y)
			if p == {0, 0, 0, 255} {
				testing.expectf(t, false, "row ink at (%d,%d) above the list", x, y)
				return
			}
		}
	}
	// Inside the list, the rows are drawn.
	testing.expect_value(t, raster.pixel(&canvas, 150, 45), [4]u8{0, 0, 0, 255})
}

@(test)
overflow_values :: proc(t: ^testing.T) {
	ui := new_ui(`#a { overflow: hidden auto } #b { overflow-x: scroll } #c { overflow: clip }`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.col(id = "a"), sk.col(id = "b"), sk.col(id = "c")}))
	sk.update(ui)
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "a")).overflow, [2]sk.Overflow{.Hidden, .Auto})
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "b")).overflow, [2]sk.Overflow{.Scroll, .Auto}) // visible → auto
	testing.expect_value(t, sk.computed_style(ui, sk.find(ui, "c")).overflow, [2]sk.Overflow{.Hidden, .Hidden})
}

// Scrolling alone skips measure and arrange: every box must land exactly
// where a full layout puts it, with in-flow, absolute and fixed boxes and
// a nested scroll container.
@(test)
scroll_only_update_matches_full_layout :: proc(t: ^testing.T) {
	ui := new_ui(`
		#outer { height: 200px; overflow: auto; position: relative }
		.tall { height: 150px; flex-shrink: 0 }
		#abs { position: absolute; top: 30px; left: 10px; width: 20px; height: 20px }
		#fix { position: fixed; top: 5px; left: 300px; width: 20px; height: 20px }
		#inner { height: 100px; flex-shrink: 0; overflow: auto }
	`)
	defer sk.destroy(ui)
	ids := [?]string{"a", "abs", "fix", "inner", "deep", "b"}
	sk.mount(ui, sk.col(children = {sk.col(id = "outer", children = {
		sk.col(id = "a", class = "tall"),
		sk.col(id = "abs"),
		sk.col(id = "fix"),
		sk.col(id = "inner", children = {sk.col(class = "tall"), sk.col(id = "deep", class = "tall")}),
		sk.col(id = "b", class = "tall"),
	})}))
	sk.update(ui)
	testing.expect(t, sk.pointer_wheel(ui, {50, 50}, {0, 120}))  // the outer box
	testing.expect(t, sk.pointer_wheel(ui, {50, 100}, {0, 60})) // the inner one, now under the pointer
	sk.update(ui)
	cheap: [len(ids)]sk.Rect
	for id, k in ids do cheap[k] = sk.rect(ui, sk.find(ui, id))
	sk.set_window_size(ui, {401, 300}) // two full layouts, back at the same size
	sk.update(ui)
	sk.set_window_size(ui, {400, 300})
	sk.update(ui)
	for id, k in ids do testing.expectf(t, sk.rect(ui, sk.find(ui, id)) == cheap[k], "%s: %v after scrolling, %v after layout", id, cheap[k], sk.rect(ui, sk.find(ui, id)))
}

// The app scrolls a container itself: clamped to its content, no event.
@(test)
scroll_to_moves_a_container :: proc(t: ^testing.T) {
	ui := list_ui()
	defer sk.destroy(ui)
	list := sk.find(ui, "list")
	testing.expect(t, sk.scroll_to(ui, list, {0, 100}), "moved")
	testing.expect_value(t, sk.scroll_offset(ui, list), [2]f32{0, 100})
	sk.update(ui)
	testing.expect_value(t, sk.rect(ui, sk.find(ui, "row-0")).y, 40 - 100)
	testing.expect(t, sk.scroll_to(ui, list, {50, 1000}), "moved to the end")
	testing.expect_value(t, sk.scroll_offset(ui, list), [2]f32{0, 440}) // 20 rows of 30px in 160px; no x overflow
	testing.expect(t, sk.scroll_to(ui, list, {}), "back to the top")
	testing.expect(t, !sk.scroll_to(ui, list, {}), "already there")
	testing.expect_value(t, len(sk.poll(ui)), 0)
}

// Overflow counts once the content's snapped edge passes the box's, as in
// browsers: less than that is layout rounding, and the box neither scrolls
// nor shows a bar. Past it, the whole fractional range scrolls.
@(test)
scroll_ignores_sub_pixel_overflow :: proc(t: ^testing.T) {
	for c in ([]struct{width: string, scrolls: f32}{{"100.0001px", 0}, {"100.4px", 0}, {"100.7px", 0.7}}) {
		ui := new_ui(fmt.tprintf(`#s {{ width: 100px; height: 50px; overflow: auto; flex-shrink: 0 }} #in {{ width: %s; height: 20px; flex-shrink: 0 }}`, c.width), {300, 300})
		defer sk.destroy(ui)
		s := sk.add(ui, sk.mount(ui, sk.col(id = "root")), sk.col(id = "s"))
		sk.add(ui, s, sk.col(id = "in"))
		sk.update(ui)
		testing.expectf(t, sk.scroll_to(ui, s, {1000, 0}) == (c.scrolls > 0), "%s: scrolls", c.width)
		got := sk.scroll_offset(ui, s).x
		testing.expectf(t, abs(got - c.scrolls) < 1e-3, "%s: scrolled %v, want %v", c.width, got, c.scrolls)
	}
}

@(test)
scroll_extent_includes_descendant_overflow_and_absolute_boxes :: proc(t: ^testing.T) {
	// A 400px box inside a 50px one inside the scroller: Chromium scrolls 300.
	nested := new_ui(`#s { height: 100px; overflow: auto; flex-shrink: 0 } #w { height: 50px; flex-shrink: 0 } #in { height: 400px; flex-shrink: 0 }`, {300, 300})
	defer sk.destroy(nested)
	s := sk.add(nested, sk.mount(nested, sk.col(id = "root")), sk.col(id = "s"))
	sk.add(nested, sk.add(nested, s, sk.col(id = "w")), sk.col(id = "in"))
	sk.update(nested)
	testing.expect(t, sk.scroll_to(nested, s, {0, 1000}))
	sk.update(nested)
	testing.expect_value(t, sk.scroll_offset(nested, s), [2]f32{0, 300})

	// An absolute box whose containing block is the scroller: 320 - 100.
	abs := new_ui(`#s { height: 100px; overflow: auto; flex-shrink: 0; position: relative } #abs { position: absolute; top: 300px; height: 20px; width: 20px }`, {300, 300})
	defer sk.destroy(abs)
	s = sk.add(abs, sk.mount(abs, sk.col(id = "root")), sk.col(id = "s"))
	sk.add(abs, s, sk.col(id = "abs"))
	sk.update(abs)
	sk.scroll_to(abs, s, {0, 1000})
	sk.update(abs)
	testing.expect_value(t, sk.scroll_offset(abs, s), [2]f32{0, 220})

	// ... also through a positioned, unclipped box inside the scroller.
	deep := new_ui(`#s { height: 100px; overflow: auto; flex-shrink: 0 } #p { position: relative; height: 10px; flex-shrink: 0 } #abs { position: absolute; top: 300px; height: 20px; width: 20px }`, {300, 300})
	defer sk.destroy(deep)
	s = sk.add(deep, sk.mount(deep, sk.col(id = "root")), sk.col(id = "s"))
	sk.add(deep, sk.add(deep, s, sk.col(id = "p")), sk.col(id = "abs"))
	sk.update(deep)
	sk.scroll_to(deep, s, {0, 1000})
	sk.update(deep)
	testing.expect_value(t, sk.scroll_offset(deep, s), [2]f32{0, 220}) // the box sits 300px below its containing block

	// What a clipping child holds stays inside it, and an absolute box whose
	// containing block is outside the scroller is not part of its content.
	clipped := new_ui(`#s { height: 100px; overflow: auto; flex-shrink: 0 } #w { height: 50px; overflow: hidden; flex-shrink: 0 } #in { height: 400px; flex-shrink: 0 } #abs { position: absolute; top: 250px; height: 20px; width: 20px }`, {300, 300})
	defer sk.destroy(clipped)
	s = sk.add(clipped, sk.mount(clipped, sk.col(id = "root")), sk.col(id = "s"))
	w := sk.add(clipped, s, sk.col(id = "w"))
	sk.add(clipped, w, sk.col(id = "in"))
	sk.add(clipped, s, sk.col(id = "abs"))
	sk.update(clipped)
	testing.expect(t, !sk.scroll_to(clipped, s, {0, 1000}))
	testing.expect_value(t, sk.scroll_offset(clipped, s), [2]f32{0, 0})
}

// Scrolls that are not the wheel's (the app's, PageDown) move content under a
// still pointer: hover, and the tooltip's owner, follow.
@(test)
hover_follows_content_after_any_scroll :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { flex: 1 }
#header { height: 40px }
#list { flex: 1; overflow: auto }
.row { height: 30px; flex-shrink: 0; background: #000000 }
.row:hover { background: #ff0000 }
`, {300, 200})
	defer sk.destroy(ui)
	rows := make([]sk.Desc, 20, context.temp_allocator)
	for &r, k in rows do r = sk.button(fmt.tprintf("row %d", k), Msg.Inc, id = fmt.tprintf("row-%d", k), class = "row", tooltip = "tip" if k == 1 else "")
	sk.mount(ui, sk.col(id = "root", children = {sk.text("Header", id = "header"), sk.col(id = "list", children = rows)}))
	sk.update(ui)
	list := sk.find(ui, "list")
	hovered :: proc(ui: ^sk.UI, k: int) -> bool {
		return sk.computed_style(ui, sk.find(ui, fmt.tprintf("row-%d", k))).background == [4]u8{255, 0, 0, 255}
	}

	sk.pointer_move(ui, {20, 80}) // row 1 (y 70..100)
	sk.step_clock(ui, 600)
	sk.update(ui)
	testing.expect(t, hovered(ui, 1))
	_, shown := tooltip_node(ui)
	testing.expect(t, shown, "row 1's tooltip shows")

	testing.expect(t, sk.scroll_to(ui, list, {0, 30}))
	sk.update(ui)
	sk.update(ui)
	testing.expect(t, !hovered(ui, 1), "row 1 left the pointer")
	testing.expect(t, hovered(ui, 2), "row 2 is under the pointer")
	_, shown = tooltip_node(ui)
	testing.expect(t, !shown, "row 1's tooltip left with its row")

	// PageDown scrolls by 90% of the list's height (144px).
	sk.key_down(ui, .Page_Down)
	sk.update(ui)
	sk.update(ui)
	offset := sk.scroll_offset(ui, list).y
	testing.expect(t, offset > 30)
	under := int((80 - 40 + offset) / 30)
	for k in 0 ..< 20 do testing.expectf(t, hovered(ui, k) == (k == under), "row %d hover after PageDown (under the pointer: %d)", k, under)

	// Before any pointer motion nothing is hovered by a scroll.
	ui2 := new_ui(".row { height: 30px; flex-shrink: 0 } .row:hover { background: #ff0000 } #list { height: 100px; overflow: auto; flex-shrink: 0 }", {300, 200})
	defer sk.destroy(ui2)
	sk.mount(ui2, sk.col(id = "list", children = {sk.col(class = "row", id = "r0"), sk.col(class = "row", id = "r1"), sk.col(class = "row", id = "r2"), sk.col(class = "row", id = "r3"), sk.col(class = "row", id = "r4")}))
	sk.update(ui2)
	sk.scroll_to(ui2, sk.find(ui2, "list"), {0, 40})
	sk.update(ui2)
	for k in 0 ..< 5 do testing.expect_value(t, sk.computed_style(ui2, sk.find(ui2, fmt.tprintf("r%d", k))).background, [4]u8{})
}

// Text that runs past its own box (nowrap in a narrow box) is part of the
// scroller's overflow.
@(test)
scroll_extent_counts_overflowing_text :: proc(t: ^testing.T) {
	ui := new_ui(`
#view { width: 100px; height: 40px; overflow: auto; flex-shrink: 0 }
#t { width: 50px; white-space: nowrap; flex-shrink: 0 }
`, {300, 200})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.col(id = "view", children = {sk.text("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", id = "t")})}))
	sk.update(ui)
	testing.expect(t, sk.scroll_to(ui, sk.find(ui, "view"), {1000, 0}))
	testing.expect(t, sk.scroll_offset(ui, sk.find(ui, "view")).x > 100)
}

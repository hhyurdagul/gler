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

// On a running clock the wheel eases toward its target instead of jumping:
// the first frame moves part of the way, quick wheels add up to one target,
// and the scroll arrives exactly there.
@(test)
scroll_wheel_eases_to_its_target :: proc(t: ^testing.T) {
	ui := new_ui(`#box { height: 100px; overflow: auto } .tall { height: 1000px; flex-shrink: 0 }`)
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.col(id = "box", children = {sk.col(class = "tall")})}))
	sk.update(ui)
	box := sk.find(ui, "box")
	sk.run_clock(ui)
	testing.expect(t, sk.pointer_wheel(ui, {50, 50}, {0, 40}))
	testing.expect(t, sk.pointer_wheel(ui, {50, 50}, {0, 40}))
	sk.pause_clock(ui)
	mid := sk.scroll_offset(ui, box)
	testing.expectf(t, mid.y > 0 && mid.y < 80, "eased part of the way, got %v", mid)
	sk.step_clock(ui, 300)
	sk.update(ui)
	testing.expect_value(t, sk.scroll_offset(ui, box), [2]f32{0, 80})
}

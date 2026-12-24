package skald_tests

import "core:fmt"
import "core:os"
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

@(private = "file")
Scroll_Rng :: struct {
	s: u64,
}

@(private = "file")
roll :: proc(r: ^Scroll_Rng, n: int) -> int {
	r.s ~= r.s << 13
	r.s ~= r.s >> 7
	r.s ~= r.s << 17
	return int(r.s % u64(n))
}

// Scrolling moves only the content of the containers that scrolled, from
// where it was. After random wheel steps, programmatic and smooth scrolls
// (several containers moving in one update), hovers and z-index changes, in
// nested scrollers holding absolute boxes (some escaping to an outer
// containing block), fixed boxes, layers above and below the flow and
// fractional sizes, every box is where a full layout puts it and the same
// nodes are hit. Checked builds also compare each incremental pass with the
// whole one, the layers kept per context and the bisected flows with
// computing them afresh.
@(test)
incremental_scroll_matches_full_layout :: proc(t: ^testing.T) {
	ui := new_ui(`
#outer { height: 260px; width: 300px; overflow: auto; position: relative; flex-shrink: 0; scroll-behavior: smooth }
.row { height: 37.3px; flex-shrink: 0; margin-bottom: 1.7px; background: #102030 }
.inner { height: 90.5px; flex-shrink: 0; overflow: auto; scroll-behavior: smooth; background: #203040 }
.rel { position: relative }
.abs { position: absolute; top: 13.5px; left: 20.25px; width: 30px; height: 30px; background: #ff0000 }
.fix { position: fixed; top: 7px; left: 320px; width: 20px; height: 20px; background: #00ff00 }
.z { position: relative; z-index: 3; left: 3.5px }
.zn { position: relative; z-index: -1 }
.lift { z-index: 7 }
.wide { width: 500.5px; height: 20px; flex-shrink: 0 }
.tr { transform: translate(5px, 3px) }
#side { position: absolute; left: 320px; top: 40px; width: 70px; height: 200px; overflow: auto }
`, {400, 300})
	defer sk.destroy(ui)
	id := 0
	next_id :: proc(id: ^int) -> string {
		id^ += 1
		return fmt.tprintf("n%d", id^)
	}
	items := make([dynamic]sk.Desc, context.temp_allocator)
	for k in 0 ..< 48 {
		switch {
		case k % 7 == 0:
			rows := make([]sk.Desc, 13, context.temp_allocator)
			for &r, j in rows {
				switch j {
				case 1:
					// In an inner scroller that is not positioned, an
					// absolute box belongs to #outer and does not
					// scroll with it.
					r = sk.col(id = next_id(&id), class = "abs")
				case 4:
					r = sk.col(id = next_id(&id), class = "row rel", children = {sk.col(id = next_id(&id), class = "abs")})
				case:
					r = sk.col(id = next_id(&id), class = "row")
				}
			}
			append(&items, sk.col(id = next_id(&id), class = "inner rel" if k % 14 == 0 else "inner", children = rows))
		case k % 5 == 1:
			append(&items, sk.col(id = next_id(&id), class = "row", children = {sk.col(id = next_id(&id), class = "abs")}))
		case k % 9 == 2:
			append(&items, sk.col(id = next_id(&id), class = "row", children = {sk.col(id = next_id(&id), class = "fix")}))
		case k % 4 == 3:
			append(&items, sk.col(id = next_id(&id), class = "row z"))
		case k % 6 == 5:
			append(&items, sk.col(id = next_id(&id), class = "row zn"))
		case k % 11 == 4:
			append(&items, sk.col(id = next_id(&id), class = "wide"))
		case k % 13 == 6:
			append(&items, sk.col(id = next_id(&id), class = "row tr", children = {sk.text("moved", id = next_id(&id))}))
		case:
			append(&items, sk.text(fmt.tprintf("row %d", k), id = next_id(&id), class = "row"))
		}
	}
	side := make([]sk.Desc, 50, context.temp_allocator)
	for &r in side do r = sk.col(id = next_id(&id), class = "row")
	sk.mount(ui, sk.col(children = {sk.col(id = "outer", children = items[:]), sk.col(id = "side", children = side)}))
	sk.update(ui)

	scrollers := make([dynamic]sk.Node, context.temp_allocator)
	append(&scrollers, sk.find(ui, "outer"), sk.find(ui, "side"))
	for k in 1 ..= id {
		n := sk.find(ui, fmt.tprintf("n%d", k))
		if sk.has_class(ui, n, "inner") do append(&scrollers, n)
	}
	rects := make([]sk.Rect, id + 1, context.temp_allocator)
	near :: proc(a, b: sk.Rect) -> bool {
		d := [4]f32{a.x - b.x, a.y - b.y, a.w - b.w, a.h - b.h}
		for v in d do if abs(v) > 0.01 do return false
		return true
	}
	rng := Scroll_Rng{s = 0x9e3779b97f4a7c15}
	DELTAS := [?]f32{-90, -40, -13.7, 25, 60, 120, 300}
	for step in 0 ..< 160 {
		switch roll(&rng, 6) {
		case 0, 1:
			pos := [2]f32{f32(roll(&rng, 400)), f32(roll(&rng, 300))}
			delta := [2]f32{0, DELTAS[roll(&rng, len(DELTAS))]}
			if roll(&rng, 4) == 0 do delta = {DELTAS[roll(&rng, len(DELTAS))], 0}
			sk.pointer_wheel(ui, pos, delta)
		case 2:
			sk.scroll_to(ui, scrollers[roll(&rng, len(scrollers))], {f32(roll(&rng, 300)), f32(roll(&rng, 900)) + 0.37})
			if roll(&rng, 2) == 0 do sk.scroll_to(ui, scrollers[roll(&rng, len(scrollers))], {0, f32(roll(&rng, 400))})
		case 3:
			sk.step_clock(ui, i64(40 + roll(&rng, 120)))
		case 4:
			sk.pointer_move(ui, {f32(roll(&rng, 400)), f32(roll(&rng, 300))})
		case 5:
			n := sk.find(ui, fmt.tprintf("n%d", 1 + roll(&rng, id)))
			sk.set_class(ui, n, "lift", !sk.has_class(ui, n, "lift"))
		}
		sk.update(ui)
		if step % 4 != 3 do continue
		for k in 1 ..= id do rects[k] = sk.rect(ui, sk.find(ui, fmt.tprintf("n%d", k)))
		probes: [16][2]f32
		hits: [16]sk.Node
		for &p, j in probes {
			p = {f32(roll(&rng, 400)), f32(roll(&rng, 300))}
			hits[j], _ = sk.node_at(ui, p)
		}
		// Two full layouts, back at the same size.
		sk.set_window_size(ui, {401, 300})
		sk.update(ui)
		sk.set_window_size(ui, {400, 300})
		sk.update(ui)
		for k in 1 ..= id {
			full := sk.rect(ui, sk.find(ui, fmt.tprintf("n%d", k)))
			testing.expectf(t, near(rects[k], full), "step %d, n%d: %v after scrolling, %v after layout", step, k, rects[k], full)
		}
		for p, j in probes {
			hit, _ := sk.node_at(ui, p)
			testing.expectf(t, hit == hits[j], "step %d: %v hits %v after scrolling, %v after layout", step, p, hits[j], hit)
		}
	}
}

// Content as long as lengths go (1e30px, from a fuzzed stylesheet, clamps to
// 2^25) scrolls exactly: a rect comes from where layout put the box less its
// shift, never from adding a shift of 3e7 back, which loses the box's own
// 0.5px.
@(test)
scrolling_a_huge_extent_keeps_boxes_exact :: proc(t: ^testing.T) {
	ui := new_ui(`
#outer { height: 200px; width: 300px; overflow: auto; flex-shrink: 0; padding-top: 0.5px }
#first { height: 20.25px; flex-shrink: 0 }
#huge { height: 1e30px; width: 1e30px; margin-left: -1e30px; flex-shrink: 0 }
#last { height: 20px; flex-shrink: 0 }
`, {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.col(id = "outer", children = {sk.col(id = "first"), sk.col(id = "huge"), sk.col(id = "last")})}))
	sk.update(ui)
	ids := [?]string{"first", "huge", "last"}
	at_rest: [len(ids)]sk.Rect
	for id, k in ids do at_rest[k] = sk.rect(ui, sk.find(ui, id))
	outer := sk.find(ui, "outer")
	testing.expect(t, sk.scroll_to(ui, outer, {0, 1e30}))
	sk.update(ui)
	testing.expect(t, sk.pointer_wheel(ui, {50, 50}, {0, -40}))
	testing.expect(t, sk.scroll_to(ui, outer, {0, 0}))
	sk.update(ui)
	for id, k in ids do testing.expectf(t, sk.rect(ui, sk.find(ui, id)) == at_rest[k], "%s: %v after scrolling far and back, %v at first", id, sk.rect(ui, sk.find(ui, id)), at_rest[k])
	testing.expect(t, sk.scroll_to(ui, outer, {0, 5e29}))
	sk.update(ui)
	scrolled: [len(ids)]sk.Rect
	for id, k in ids do scrolled[k] = sk.rect(ui, sk.find(ui, id))
	sk.set_window_size(ui, {401, 300}) // two full layouts, back at the same size
	sk.update(ui)
	sk.set_window_size(ui, {400, 300})
	sk.update(ui)
	for id, k in ids do testing.expectf(t, sk.rect(ui, sk.find(ui, id)) == scrolled[k], "%s: %v after scrolling, %v after layout", id, scrolled[k], sk.rect(ui, sk.find(ui, id)))
}

// Text wider than its box overflows where its lines are placed: a
// right-to-left line to the left (a right-to-left scroller reaches it), a
// centered one by half on each side (no blank room past its far edge).
@(test)
text_overflow_scrolls_where_its_lines_are :: proc(t: ^testing.T) {
	Case :: struct {
		css:  string,
		want: f32,
	}
	cases := []Case {
		{`#s { direction: rtl } #t { direction: rtl }`, 200},
		{`#t { text-align: center }`, 100},
		{``, 200},
	}
	for c in cases {
		ui := new_ui(strings.concatenate({`#s { width: 100px; height: 40px; overflow: auto; flex-shrink: 0 } #t { width: 100px; white-space: nowrap; font-size: 20px; letter-spacing: 0 } `, c.css}, context.temp_allocator), {300, 200})
		s := sk.mount(ui, sk.col(id = "s", children = {sk.text("", id = "t")}))
		tn := sk.find(ui, "t")
		// A line exactly 300px wide: spaces of a known width are not
		// guaranteed; grow the text until it passes 300 and measure it.
		text := "MMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMM"
		sk.set_text(ui, tn, text)
		sk.update(ui)
		w := ui.nodes[tn.index].text_size.x
		testing.expect(t, w > 150)
		sk.scroll_to(ui, s, {1e9, 0})
		got := sk.scroll_offset(ui, s).x
		want := c.want / 200 * (w - 100) // the cases' numbers are for a 300px line
		testing.expectf(t, abs(got - want) < 1, "%q: scrolls %v, not %v (line %v px)", c.css, got, want, w)
		sk.destroy(ui)
	}
}

// Wheel turns give the same offsets one by one, merged into a batch (as a
// window or a browser merges turns at one place) or replayed from a
// recording: a turn the inner scroller cannot take whole passes the rest on
// to the one around it, and turns that reverse are not summed.
@(test)
wheel_turns_add_up_however_they_are_batched :: proc(t: ^testing.T) {
	CSS :: `#outer { height: 200px; overflow: auto; flex-shrink: 0 } #inner { height: 100px; overflow: auto; flex-shrink: 0 } .tall { height: 300px; flex-shrink: 0 } #after { height: 400px; flex-shrink: 0 }`
	build :: proc(commands := "") -> ^sk.UI {
		ui := sk.create({size = {300, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = commands, commands_name = "wheel.txt"})
		sk.add_stylesheet(ui, "t.css", CSS)
		sk.mount(ui, sk.col(id = "outer", children = {sk.col(id = "inner", children = {sk.col(class = "tall")}), sk.col(id = "after")}))
		sk.update(ui)
		return ui
	}
	Case :: struct {
		name:  string,
		start: f32, // the inner scroller's offset first
		turns: []f32,
	}
	cases := []Case {
		{"reversal at the top", 0, {-40, 40}},
		{"past the inner end", 190, {10, 10}},
		{"uneven past the end", 185, {15, 15}},
		{"down then up", 100, {30, -50, 20}},
	}
	for c in cases {
		offsets :: proc(ui: ^sk.UI) -> [2]f32 {
			return {sk.scroll_offset(ui, sk.find(ui, "inner")).y, sk.scroll_offset(ui, sk.find(ui, "outer")).y}
		}
		// One by one.
		one := build()
		sk.scroll_to(one, sk.find(one, "inner"), {0, c.start})
		at := [2]f32{50, 50}
		for d in c.turns do sk.pointer_wheel(one, at, {0, d})
		want := offsets(one)
		sk.destroy(one)
		// In one batch.
		batched := build()
		sk.scroll_to(batched, sk.find(batched, "inner"), {0, c.start})
		b: sk.Pointer_Batch
		for d in c.turns do sk.pointer_batch_wheel(batched, &b, at, {0, d})
		sk.pointer_batch_flush(batched, &b)
		testing.expectf(t, offsets(batched) == want, "%s: batched %v, one by one %v", c.name, offsets(batched), want)
		sk.destroy(batched)
		// Recorded one by one, replayed.
		path := tmp_path("skald-wheel-%s-%d.txt", c.name[:4], len(c.turns))
		rec := build()
		sk.scroll_to(rec, sk.find(rec, "inner"), {0, c.start})
		_ = sk.start_recording(rec, path)
		for d in c.turns do sk.pointer_wheel(rec, at, {0, d})
		sk.stop_recording(rec)
		sk.destroy(rec)
		data, _ := os.read_entire_file(path, context.temp_allocator)
		os.remove(path)
		replay := build(string(data))
		sk.scroll_to(replay, sk.find(replay, "inner"), {0, c.start})
		for sk.wait(replay) do clear(&replay.batch)
		testing.expectf(t, sk.run_failure(replay) == "" && offsets(replay) == want, "%s: replayed %v (%s), one by one %v:\n%s", c.name, offsets(replay), sk.run_failure(replay), want, string(data))
		sk.destroy(replay)
	}
}

// Text with nothing to focus in it scrolls from the keyboard: the largest
// container, or the one last pressed in; with a control focused the arrows
// stay the app's, and so does a key that has nothing left to scroll.
@(test)
keys_scroll_a_page_without_controls :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { flex-direction: row; flex: 1 }
#side { width: 100px; overflow: auto }
#page { flex: 1; overflow: auto }
.tall { height: 1000px; flex: none }
.off { display: none }
`, {400, 300})
	defer sk.destroy(ui)
	side, page, button, dialog: sk.Node
	sk.mount(ui, sk.col(id = "root", children = {
		sk.col(id = "side", ref = &side, children = {sk.button("Go", Msg.Inc, ref = &button), sk.col(class = "tall")}),
		sk.col(id = "page", ref = &page, children = {sk.text("Text"), sk.col(class = "tall")}),
		sk.col(id = "gone", class = "off", children = {sk.col(class = "tall")}),
	}))
	sk.mount(ui, sk.dialog(ref = &dialog, children = {sk.text("A question")}))
	sk.update(ui)
	at :: proc(ui: ^sk.UI, n: sk.Node) -> f32 {return sk.scroll_offset(ui, n).y}
	keys :: proc(ui: ^sk.UI) -> (n: int) {
		for ev in ui.events do if ev.kind == .Key do n += 1
		clear(&ui.events)
		return
	}
	end := 1000 + sk.rect(ui, sk.children(ui, page)[0]).h - 300

	sk.pointer_move(ui, {20, 200}) // where the pointer rests does not matter
	sk.key_down(ui, .Down)
	testing.expect_value(t, at(ui, page), 40)
	sk.key_down(ui, .Page_Down)
	testing.expect_value(t, at(ui, page), 310)
	sk.key_down(ui, .End)
	testing.expect_value(t, at(ui, page), end)
	testing.expect_value(t, keys(ui), 0)
	sk.key_down(ui, .Down) // no further: the app's
	sk.key_down(ui, .Space)
	testing.expect_value(t, keys(ui), 2)
	sk.key_down(ui, .Home)
	testing.expect_value(t, at(ui, page), 0)
	testing.expect_value(t, at(ui, side), 0)

	// A press in the side pane makes it the one, until the focus moves.
	sk.pointer_down(ui, {50, 200})
	sk.pointer_up(ui, {50, 200})
	sk.key_down(ui, .Down)
	testing.expect_value(t, at(ui, side), 40)
	sk.blur(ui)
	sk.key_down(ui, .Down)
	testing.expect_value(t, at(ui, page), 40)
	testing.expect_value(t, at(ui, side), 40)

	// A focused control keeps its arrows; PageDown scrolls what holds it.
	sk.focus(ui, button)
	keys(ui)
	sk.key_down(ui, .Down)
	testing.expect_value(t, keys(ui), 1)
	sk.key_down(ui, .Page_Down)
	testing.expect_value(t, at(ui, page), 40)
	testing.expect_value(t, at(ui, side), 270)

	// Nothing behind an open dialog.
	sk.blur(ui)
	sk.open_dialog(ui, dialog)
	sk.key_down(ui, .Down)
	testing.expect_value(t, at(ui, page), 40)
}

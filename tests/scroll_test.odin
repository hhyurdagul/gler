package gler_tests

import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "core:testing"
import "../gler"
import raster "../gler/raster"

// Window 300x200: a header, then a list of 20 rows of 30px that has to scroll.
@(private = "file")
list_ui :: proc() -> ^gler.UI {
	ui := new_ui(`
:root { background: #ffffff }
#root { flex: 1 }
#header { height: 40px }
#list { flex: 1; overflow: auto; background: #ffffff }
.row { height: 30px; flex-shrink: 0; background: #000000 }
`, {300, 200})
	rows := make([]gler.Desc, 20, context.temp_allocator)
	for &r, k in rows do r = gler.button(fmt.tprintf("row %d", k), Msg.Inc, id = fmt.tprintf("row-%d", k), class = "row")
	gler.mount(ui, gler.col(id = "root", children = {gler.text("Header", id = "header"), gler.col(id = "list", children = rows)}))
	gler.update(ui)
	return ui
}

@(test)
scroll_container_shrinks_and_scrolls :: proc(t: ^testing.T) {
	ui := list_ui()
	defer gler.destroy(ui)
	list := gler.find(ui, "list")
	r := gler.rect(ui, list)
	// The list gets what is left of the window; its content scrolls inside.
	testing.expect_value(t, r.y, 40)
	testing.expect_value(t, r.h, 160)
	tree := gler.snapshot_text(ui, context.temp_allocator)
	testing.expect(t, strings.contains(tree, "scroll=0,0/0,440"))
	testing.expect(t, strings.contains(tree, `button #row-19 .row "row 19" clipped action=Inc`))

	center := [2]f32{r.x + r.w / 2, r.y + r.h / 2}
	testing.expect(t, gler.pointer_wheel(ui, center, {0, 100}))
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "row-0")).y, 40 - 100)
	testing.expect(t, gler.pointer_wheel(ui, center, {0, 1e6}))
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "row-19")).y + 30, 200) // last row at the bottom
	testing.expect(t, !gler.pointer_wheel(ui, center, {0, 50}))                // already at the end
	testing.expect(t, !gler.pointer_wheel(ui, {150, 20}, {0, -50}))           // over the header: nothing scrolls

	// Rows scrolled away cannot be hit: above the list is the header.
	hit, ok := gler.node_at(ui, {150, 20})
	testing.expect(t, ok && gler.node_id(ui, hit) == "header")
}

@(test)
click_and_tab_scroll_into_view :: proc(t: ^testing.T) {
	ui := list_ui()
	defer gler.destroy(ui)
	before := gler.take_snapshot(ui, context.temp_allocator)
	testing.expect_value(t, gler.click(ui, gler.find(ui, "row-12")), gler.Click_Result.Clicked)
	after := gler.take_snapshot(ui, context.temp_allocator)
	diff := gler.diff_snapshots(before, after, context.temp_allocator)
	// One scroll line, no flood of moved rows.
	joined := strings.join(diff, "\n", context.temp_allocator)
	testing.expectf(t, strings.contains(joined, "#list scroll 0,0 → 0,230"), "diff:\n%s", joined)
	testing.expectf(t, !strings.contains(joined, " rect "), "diff:\n%s", joined)
	n := 0
	for ev in gler.poll(ui) do if ev.kind == .Action do n += 1
	testing.expect_value(t, n, 1)

	// Tab to the last row brings it into view; PageUp scrolls back.
	gler.focus(ui, gler.find(ui, "row-19"))
	r := gler.rect(ui, gler.find(ui, "row-19"))
	testing.expect_value(t, r.y + r.h, 200)
	gler.key_down(ui, .Page_Up)
	testing.expect(t, gler.rect(ui, gler.find(ui, "row-19")).y > 200)
}

@(test)
scrolled_content_is_clipped_when_drawn :: proc(t: ^testing.T) {
	ui := list_ui()
	defer gler.destroy(ui)
	gler.pointer_wheel(ui, {150, 120}, {0, 15}) // rows straddle the list's top edge
	canvas := gler.render(ui)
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
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "a"), gler.col(id = "b"), gler.col(id = "c")}))
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "a")).overflow, [2]gler.Overflow{.Hidden, .Auto})
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "b")).overflow, [2]gler.Overflow{.Scroll, .Auto}) // visible → auto
	testing.expect_value(t, gler.computed_style(ui, gler.find(ui, "c")).overflow, [2]gler.Overflow{.Hidden, .Hidden})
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
	defer gler.destroy(ui)
	ids := [?]string{"a", "abs", "fix", "inner", "deep", "b"}
	gler.mount(ui, gler.col(children = {gler.col(id = "outer", children = {
		gler.col(id = "a", class = "tall"),
		gler.col(id = "abs"),
		gler.col(id = "fix"),
		gler.col(id = "inner", children = {gler.col(class = "tall"), gler.col(id = "deep", class = "tall")}),
		gler.col(id = "b", class = "tall"),
	})}))
	gler.update(ui)
	testing.expect(t, gler.pointer_wheel(ui, {50, 50}, {0, 120}))  // the outer box
	testing.expect(t, gler.pointer_wheel(ui, {50, 100}, {0, 60})) // the inner one, now under the pointer
	gler.update(ui)
	cheap: [len(ids)]gler.Rect
	for id, k in ids do cheap[k] = gler.rect(ui, gler.find(ui, id))
	gler.set_window_size(ui, {401, 300}) // two full layouts, back at the same size
	gler.update(ui)
	gler.set_window_size(ui, {400, 300})
	gler.update(ui)
	for id, k in ids do testing.expectf(t, gler.rect(ui, gler.find(ui, id)) == cheap[k], "%s: %v after scrolling, %v after layout", id, cheap[k], gler.rect(ui, gler.find(ui, id)))
}

// The app scrolls a container itself: clamped to its content, no event.
@(test)
scroll_to_moves_a_container :: proc(t: ^testing.T) {
	ui := list_ui()
	defer gler.destroy(ui)
	list := gler.find(ui, "list")
	testing.expect(t, gler.scroll_to(ui, list, {0, 100}), "moved")
	testing.expect_value(t, gler.scroll_offset(ui, list), [2]f32{0, 100})
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "row-0")).y, 40 - 100)
	testing.expect(t, gler.scroll_to(ui, list, {50, 1000}), "moved to the end")
	testing.expect_value(t, gler.scroll_offset(ui, list), [2]f32{0, 440}) // 20 rows of 30px in 160px; no x overflow
	testing.expect(t, gler.scroll_to(ui, list, {}), "back to the top")
	testing.expect(t, !gler.scroll_to(ui, list, {}), "already there")
	testing.expect_value(t, len(gler.poll(ui)), 0)
}

// Overflow counts once the content's snapped edge passes the box's, as in
// browsers: less than that is layout rounding, and the box neither scrolls
// nor shows a bar. Past it, the whole fractional range scrolls.
@(test)
scroll_ignores_sub_pixel_overflow :: proc(t: ^testing.T) {
	for c in ([]struct{width: string, scrolls: f32}{{"100.0001px", 0}, {"100.4px", 0}, {"100.7px", 0.7}}) {
		ui := new_ui(fmt.tprintf(`#s {{ width: 100px; height: 50px; overflow: auto; flex-shrink: 0 }} #in {{ width: %s; height: 20px; flex-shrink: 0 }}`, c.width), {300, 300})
		defer gler.destroy(ui)
		s := gler.add(ui, gler.mount(ui, gler.col(id = "root")), gler.col(id = "s"))
		gler.add(ui, s, gler.col(id = "in"))
		gler.update(ui)
		testing.expectf(t, gler.scroll_to(ui, s, {1000, 0}) == (c.scrolls > 0), "%s: scrolls", c.width)
		got := gler.scroll_offset(ui, s).x
		testing.expectf(t, abs(got - c.scrolls) < 1e-3, "%s: scrolled %v, want %v", c.width, got, c.scrolls)
	}
}

@(test)
scroll_extent_includes_descendant_overflow_and_absolute_boxes :: proc(t: ^testing.T) {
	// A 400px box inside a 50px one inside the scroller: Chromium scrolls 300.
	nested := new_ui(`#s { height: 100px; overflow: auto; flex-shrink: 0 } #w { height: 50px; flex-shrink: 0 } #in { height: 400px; flex-shrink: 0 }`, {300, 300})
	defer gler.destroy(nested)
	s := gler.add(nested, gler.mount(nested, gler.col(id = "root")), gler.col(id = "s"))
	gler.add(nested, gler.add(nested, s, gler.col(id = "w")), gler.col(id = "in"))
	gler.update(nested)
	testing.expect(t, gler.scroll_to(nested, s, {0, 1000}))
	gler.update(nested)
	testing.expect_value(t, gler.scroll_offset(nested, s), [2]f32{0, 300})

	// An absolute box whose containing block is the scroller: 320 - 100.
	abs := new_ui(`#s { height: 100px; overflow: auto; flex-shrink: 0; position: relative } #abs { position: absolute; top: 300px; height: 20px; width: 20px }`, {300, 300})
	defer gler.destroy(abs)
	s = gler.add(abs, gler.mount(abs, gler.col(id = "root")), gler.col(id = "s"))
	gler.add(abs, s, gler.col(id = "abs"))
	gler.update(abs)
	gler.scroll_to(abs, s, {0, 1000})
	gler.update(abs)
	testing.expect_value(t, gler.scroll_offset(abs, s), [2]f32{0, 220})

	// ... also through a positioned, unclipped box inside the scroller.
	deep := new_ui(`#s { height: 100px; overflow: auto; flex-shrink: 0 } #p { position: relative; height: 10px; flex-shrink: 0 } #abs { position: absolute; top: 300px; height: 20px; width: 20px }`, {300, 300})
	defer gler.destroy(deep)
	s = gler.add(deep, gler.mount(deep, gler.col(id = "root")), gler.col(id = "s"))
	gler.add(deep, gler.add(deep, s, gler.col(id = "p")), gler.col(id = "abs"))
	gler.update(deep)
	gler.scroll_to(deep, s, {0, 1000})
	gler.update(deep)
	testing.expect_value(t, gler.scroll_offset(deep, s), [2]f32{0, 220}) // the box sits 300px below its containing block

	// What a clipping child holds stays inside it, and an absolute box whose
	// containing block is outside the scroller is not part of its content.
	clipped := new_ui(`#s { height: 100px; overflow: auto; flex-shrink: 0 } #w { height: 50px; overflow: hidden; flex-shrink: 0 } #in { height: 400px; flex-shrink: 0 } #abs { position: absolute; top: 250px; height: 20px; width: 20px }`, {300, 300})
	defer gler.destroy(clipped)
	s = gler.add(clipped, gler.mount(clipped, gler.col(id = "root")), gler.col(id = "s"))
	w := gler.add(clipped, s, gler.col(id = "w"))
	gler.add(clipped, w, gler.col(id = "in"))
	gler.add(clipped, s, gler.col(id = "abs"))
	gler.update(clipped)
	testing.expect(t, !gler.scroll_to(clipped, s, {0, 1000}))
	testing.expect_value(t, gler.scroll_offset(clipped, s), [2]f32{0, 0})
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
	defer gler.destroy(ui)
	rows := make([]gler.Desc, 20, context.temp_allocator)
	for &r, k in rows do r = gler.button(fmt.tprintf("row %d", k), Msg.Inc, id = fmt.tprintf("row-%d", k), class = "row", tooltip = "tip" if k == 1 else "")
	gler.mount(ui, gler.col(id = "root", children = {gler.text("Header", id = "header"), gler.col(id = "list", children = rows)}))
	gler.update(ui)
	list := gler.find(ui, "list")
	hovered :: proc(ui: ^gler.UI, k: int) -> bool {
		return gler.computed_style(ui, gler.find(ui, fmt.tprintf("row-%d", k))).background == [4]u8{255, 0, 0, 255}
	}

	gler.pointer_move(ui, {20, 80}) // row 1 (y 70..100)
	gler.step_clock(ui, 600)
	gler.update(ui)
	testing.expect(t, hovered(ui, 1))
	_, shown := tooltip_node(ui)
	testing.expect(t, shown, "row 1's tooltip shows")

	testing.expect(t, gler.scroll_to(ui, list, {0, 30}))
	gler.update(ui)
	gler.update(ui)
	testing.expect(t, !hovered(ui, 1), "row 1 left the pointer")
	testing.expect(t, hovered(ui, 2), "row 2 is under the pointer")
	_, shown = tooltip_node(ui)
	testing.expect(t, !shown, "row 1's tooltip left with its row")

	// PageDown scrolls by 90% of the list's height (144px).
	gler.key_down(ui, .Page_Down)
	gler.update(ui)
	gler.update(ui)
	offset := gler.scroll_offset(ui, list).y
	testing.expect(t, offset > 30)
	under := int((80 - 40 + offset) / 30)
	for k in 0 ..< 20 do testing.expectf(t, hovered(ui, k) == (k == under), "row %d hover after PageDown (under the pointer: %d)", k, under)

	// Before any pointer motion nothing is hovered by a scroll.
	ui2 := new_ui(".row { height: 30px; flex-shrink: 0 } .row:hover { background: #ff0000 } #list { height: 100px; overflow: auto; flex-shrink: 0 }", {300, 200})
	defer gler.destroy(ui2)
	gler.mount(ui2, gler.col(id = "list", children = {gler.col(class = "row", id = "r0"), gler.col(class = "row", id = "r1"), gler.col(class = "row", id = "r2"), gler.col(class = "row", id = "r3"), gler.col(class = "row", id = "r4")}))
	gler.update(ui2)
	gler.scroll_to(ui2, gler.find(ui2, "list"), {0, 40})
	gler.update(ui2)
	for k in 0 ..< 5 do testing.expect_value(t, gler.computed_style(ui2, gler.find(ui2, fmt.tprintf("r%d", k))).background, [4]u8{})
}

// Text that runs past its own box (nowrap in a narrow box) is part of the
// scroller's overflow.
@(test)
scroll_extent_counts_overflowing_text :: proc(t: ^testing.T) {
	ui := new_ui(`
#view { width: 100px; height: 40px; overflow: auto; flex-shrink: 0 }
#t { width: 50px; white-space: nowrap; flex-shrink: 0 }
`, {300, 200})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "view", children = {gler.text("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", id = "t")})}))
	gler.update(ui)
	testing.expect(t, gler.scroll_to(ui, gler.find(ui, "view"), {1000, 0}))
	testing.expect(t, gler.scroll_offset(ui, gler.find(ui, "view")).x > 100)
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
	defer gler.destroy(ui)
	id := 0
	next_id :: proc(id: ^int) -> string {
		id^ += 1
		return fmt.tprintf("n%d", id^)
	}
	items := make([dynamic]gler.Desc, context.temp_allocator)
	for k in 0 ..< 48 {
		switch {
		case k % 7 == 0:
			rows := make([]gler.Desc, 13, context.temp_allocator)
			for &r, j in rows {
				switch j {
				case 1:
					// In an inner scroller that is not positioned, an
					// absolute box belongs to #outer and does not
					// scroll with it.
					r = gler.col(id = next_id(&id), class = "abs")
				case 4:
					r = gler.col(id = next_id(&id), class = "row rel", children = {gler.col(id = next_id(&id), class = "abs")})
				case:
					r = gler.col(id = next_id(&id), class = "row")
				}
			}
			append(&items, gler.col(id = next_id(&id), class = "inner rel" if k % 14 == 0 else "inner", children = rows))
		case k % 5 == 1:
			append(&items, gler.col(id = next_id(&id), class = "row", children = {gler.col(id = next_id(&id), class = "abs")}))
		case k % 9 == 2:
			append(&items, gler.col(id = next_id(&id), class = "row", children = {gler.col(id = next_id(&id), class = "fix")}))
		case k % 4 == 3:
			append(&items, gler.col(id = next_id(&id), class = "row z"))
		case k % 6 == 5:
			append(&items, gler.col(id = next_id(&id), class = "row zn"))
		case k % 11 == 4:
			append(&items, gler.col(id = next_id(&id), class = "wide"))
		case k % 13 == 6:
			append(&items, gler.col(id = next_id(&id), class = "row tr", children = {gler.text("moved", id = next_id(&id))}))
		case:
			append(&items, gler.text(fmt.tprintf("row %d", k), id = next_id(&id), class = "row"))
		}
	}
	side := make([]gler.Desc, 50, context.temp_allocator)
	for &r in side do r = gler.col(id = next_id(&id), class = "row")
	gler.mount(ui, gler.col(children = {gler.col(id = "outer", children = items[:]), gler.col(id = "side", children = side)}))
	gler.update(ui)

	scrollers := make([dynamic]gler.Node, context.temp_allocator)
	append(&scrollers, gler.find(ui, "outer"), gler.find(ui, "side"))
	for k in 1 ..= id {
		n := gler.find(ui, fmt.tprintf("n%d", k))
		if gler.has_class(ui, n, "inner") do append(&scrollers, n)
	}
	rects := make([]gler.Rect, id + 1, context.temp_allocator)
	near :: proc(a, b: gler.Rect) -> bool {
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
			gler.pointer_wheel(ui, pos, delta)
		case 2:
			gler.scroll_to(ui, scrollers[roll(&rng, len(scrollers))], {f32(roll(&rng, 300)), f32(roll(&rng, 900)) + 0.37})
			if roll(&rng, 2) == 0 do gler.scroll_to(ui, scrollers[roll(&rng, len(scrollers))], {0, f32(roll(&rng, 400))})
		case 3:
			gler.step_clock(ui, i64(40 + roll(&rng, 120)))
		case 4:
			gler.pointer_move(ui, {f32(roll(&rng, 400)), f32(roll(&rng, 300))})
		case 5:
			n := gler.find(ui, fmt.tprintf("n%d", 1 + roll(&rng, id)))
			gler.set_class(ui, n, "lift", !gler.has_class(ui, n, "lift"))
		}
		gler.update(ui)
		if step % 4 != 3 do continue
		for k in 1 ..= id do rects[k] = gler.rect(ui, gler.find(ui, fmt.tprintf("n%d", k)))
		probes: [16][2]f32
		hits: [16]gler.Node
		for &p, j in probes {
			p = {f32(roll(&rng, 400)), f32(roll(&rng, 300))}
			hits[j], _ = gler.node_at(ui, p)
		}
		// Two full layouts, back at the same size.
		gler.set_window_size(ui, {401, 300})
		gler.update(ui)
		gler.set_window_size(ui, {400, 300})
		gler.update(ui)
		for k in 1 ..= id {
			full := gler.rect(ui, gler.find(ui, fmt.tprintf("n%d", k)))
			testing.expectf(t, near(rects[k], full), "step %d, n%d: %v after scrolling, %v after layout", step, k, rects[k], full)
		}
		for p, j in probes {
			hit, _ := gler.node_at(ui, p)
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
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.col(id = "outer", children = {gler.col(id = "first"), gler.col(id = "huge"), gler.col(id = "last")})}))
	gler.update(ui)
	ids := [?]string{"first", "huge", "last"}
	at_rest: [len(ids)]gler.Rect
	for id, k in ids do at_rest[k] = gler.rect(ui, gler.find(ui, id))
	outer := gler.find(ui, "outer")
	testing.expect(t, gler.scroll_to(ui, outer, {0, 1e30}))
	gler.update(ui)
	testing.expect(t, gler.pointer_wheel(ui, {50, 50}, {0, -40}))
	testing.expect(t, gler.scroll_to(ui, outer, {0, 0}))
	gler.update(ui)
	for id, k in ids do testing.expectf(t, gler.rect(ui, gler.find(ui, id)) == at_rest[k], "%s: %v after scrolling far and back, %v at first", id, gler.rect(ui, gler.find(ui, id)), at_rest[k])
	testing.expect(t, gler.scroll_to(ui, outer, {0, 5e29}))
	gler.update(ui)
	scrolled: [len(ids)]gler.Rect
	for id, k in ids do scrolled[k] = gler.rect(ui, gler.find(ui, id))
	gler.set_window_size(ui, {401, 300}) // two full layouts, back at the same size
	gler.update(ui)
	gler.set_window_size(ui, {400, 300})
	gler.update(ui)
	for id, k in ids do testing.expectf(t, gler.rect(ui, gler.find(ui, id)) == scrolled[k], "%s: %v after scrolling, %v after layout", id, scrolled[k], gler.rect(ui, gler.find(ui, id)))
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
		s := gler.mount(ui, gler.col(id = "s", children = {gler.text("", id = "t")}))
		tn := gler.find(ui, "t")
		// A line exactly 300px wide: spaces of a known width are not
		// guaranteed; grow the text until it passes 300 and measure it.
		text := "MMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMMM"
		gler.set_text(ui, tn, text)
		gler.update(ui)
		w := ui.nodes[tn.index].text_size.x
		testing.expect(t, w > 150)
		gler.scroll_to(ui, s, {1e9, 0})
		got := gler.scroll_offset(ui, s).x
		want := c.want / 200 * (w - 100) // the cases' numbers are for a 300px line
		testing.expectf(t, abs(got - want) < 1, "%q: scrolls %v, not %v (line %v px)", c.css, got, want, w)
		gler.destroy(ui)
	}
}

// Wheel turns give the same offsets one by one, merged into a batch (as a
// window or a browser merges turns at one place) or replayed from a
// recording: a turn the inner scroller cannot take whole passes the rest on
// to the one around it, and turns that reverse are not summed.
@(test)
wheel_turns_add_up_however_they_are_batched :: proc(t: ^testing.T) {
	CSS :: `#outer { height: 200px; overflow: auto; flex-shrink: 0 } #inner { height: 100px; overflow: auto; flex-shrink: 0 } .tall { height: 300px; flex-shrink: 0 } #after { height: 400px; flex-shrink: 0 }`
	build :: proc(commands := "") -> ^gler.UI {
		ui := gler.create({size = {300, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands = commands, commands_name = "wheel.txt"})
		gler.add_stylesheet(ui, "t.css", CSS)
		gler.mount(ui, gler.col(id = "outer", children = {gler.col(id = "inner", children = {gler.col(class = "tall")}), gler.col(id = "after")}))
		gler.update(ui)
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
		offsets :: proc(ui: ^gler.UI) -> [2]f32 {
			return {gler.scroll_offset(ui, gler.find(ui, "inner")).y, gler.scroll_offset(ui, gler.find(ui, "outer")).y}
		}
		// One by one.
		one := build()
		gler.scroll_to(one, gler.find(one, "inner"), {0, c.start})
		at := [2]f32{50, 50}
		for d in c.turns do gler.pointer_wheel(one, at, {0, d})
		want := offsets(one)
		gler.destroy(one)
		// In one batch.
		batched := build()
		gler.scroll_to(batched, gler.find(batched, "inner"), {0, c.start})
		b: gler.Pointer_Batch
		for d in c.turns do gler.pointer_batch_wheel(batched, &b, at, {0, d})
		gler.pointer_batch_flush(batched, &b)
		testing.expectf(t, offsets(batched) == want, "%s: batched %v, one by one %v", c.name, offsets(batched), want)
		gler.destroy(batched)
		// Recorded one by one, replayed.
		path := tmp_path("gler-wheel-%s-%d.txt", c.name[:4], len(c.turns))
		rec := build()
		gler.scroll_to(rec, gler.find(rec, "inner"), {0, c.start})
		_ = gler.start_recording(rec, path)
		for d in c.turns do gler.pointer_wheel(rec, at, {0, d})
		gler.stop_recording(rec)
		gler.destroy(rec)
		data, _ := os.read_entire_file(path, context.temp_allocator)
		os.remove(path)
		replay := build(string(data))
		gler.scroll_to(replay, gler.find(replay, "inner"), {0, c.start})
		for gler.wait(replay) do clear(&replay.batch)
		testing.expectf(t, gler.run_failure(replay) == "" && offsets(replay) == want, "%s: replayed %v (%s), one by one %v:\n%s", c.name, offsets(replay), gler.run_failure(replay), want, string(data))
		gler.destroy(replay)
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
	defer gler.destroy(ui)
	side, page, button, dialog: gler.Node
	gler.mount(ui, gler.col(id = "root", children = {
		gler.col(id = "side", ref = &side, children = {gler.button("Go", Msg.Inc, ref = &button), gler.col(class = "tall")}),
		gler.col(id = "page", ref = &page, children = {gler.text("Text"), gler.col(class = "tall")}),
		gler.col(id = "gone", class = "off", children = {gler.col(class = "tall")}),
	}))
	gler.mount(ui, gler.dialog(ref = &dialog, children = {gler.text("A question")}))
	gler.update(ui)
	at :: proc(ui: ^gler.UI, n: gler.Node) -> f32 {return gler.scroll_offset(ui, n).y}
	keys :: proc(ui: ^gler.UI) -> (n: int) {
		for ev in ui.events do if ev.kind == .Key do n += 1
		clear(&ui.events)
		return
	}
	end := 1000 + gler.rect(ui, gler.children(ui, page)[0]).h - 300

	gler.pointer_move(ui, {20, 200}) // where the pointer rests does not matter
	gler.key_down(ui, .Down)
	testing.expect_value(t, at(ui, page), 40)
	gler.key_down(ui, .Page_Down)
	testing.expect_value(t, at(ui, page), 310)
	gler.key_down(ui, .End)
	testing.expect_value(t, at(ui, page), end)
	testing.expect_value(t, keys(ui), 0)
	gler.key_down(ui, .Down) // no further: the app's
	gler.key_down(ui, .Space)
	testing.expect_value(t, keys(ui), 2)
	gler.key_down(ui, .Home)
	testing.expect_value(t, at(ui, page), 0)
	testing.expect_value(t, at(ui, side), 0)

	// A press in the side pane makes it the one, until the focus moves or
	// another press.
	gler.pointer_down(ui, {50, 200})
	gler.pointer_up(ui, {50, 200})
	gler.key_down(ui, .Down)
	testing.expect_value(t, at(ui, side), 40)
	gler.pointer_down(ui, {250, 200})
	gler.pointer_up(ui, {250, 200})
	gler.key_down(ui, .Down)
	testing.expect_value(t, at(ui, page), 40)
	testing.expect_value(t, at(ui, side), 40)

	// A focused control keeps its arrows; PageDown scrolls what holds it.
	gler.focus(ui, button)
	keys(ui)
	gler.key_down(ui, .Down)
	testing.expect_value(t, keys(ui), 1)
	gler.key_down(ui, .Page_Down)
	testing.expect_value(t, at(ui, page), 40)
	testing.expect_value(t, at(ui, side), 270)

	// Nothing behind an open dialog.
	gler.blur(ui)
	gler.open_dialog(ui, dialog)
	gler.key_down(ui, .Down)
	testing.expect_value(t, at(ui, page), 40)
}

// A touchpad's steps are fractions of a pixel. What scrolls moves by whole
// ones, all of it alike: rows whose heights are fractions keep the heights
// they are drawn with, instead of trading a pixel at each step.
@(test)
scrolled_content_moves_as_one :: proc(t: ^testing.T) {
	ui := new_ui(`
#list { height: 100px; overflow: auto }
.row { height: 16.94px; flex-shrink: 0 }
#area { height: 60px; font-size: 14px; line-height: 16.94px }
`, {200, 160})
	defer gler.destroy(ui)
	rows := make([]gler.Desc, 20, context.temp_allocator)
	for &r, k in rows do r = gler.col(id = fmt.tprintf("r%d", k), class = "row")
	gler.mount(ui, gler.col(children = {gler.col(id = "list", children = rows), gler.textarea(value = strings.repeat("line\n", 20, context.temp_allocator), id = "area")}))
	gler.update(ui)
	list := gler.find(ui, "list")
	tops: [20]f32
	for &y, k in tops do y = gler.rect(ui, gler.find(ui, fmt.tprintf("r%d", k))).y
	for step in 1 ..= 12 {
		gler.pointer_wheel(ui, {20, 20}, {0, 0.7}, precise = true)
		gler.update(ui)
		moved := math.round(gler.scroll_offset(ui, list).y)
		for y, k in tops {
			at := gler.rect(ui, gler.find(ui, fmt.tprintf("r%d", k))).y
			testing.expectf(t, abs(y - moved - at) < 1e-3, "step %d: row %d is at %v, not %v", step, k, at, y - moved)
		}
	}
	// The text of a textarea likewise: a step of less than half a pixel shows
	// nothing new.
	before := gler.render(ui, context.temp_allocator)
	area := gler.rect(ui, gler.find(ui, "area"))
	gler.pointer_wheel(ui, {area.x + 20, area.y + 20}, {0, 0.4}, precise = true)
	after := gler.render(ui, context.temp_allocator)
	same := true
	for y in int(area.y) + 2 ..< int(area.y + area.h) - 2 do for x in int(area.x) + 2 ..< int(area.x) + 100 do same &&= raster.pixel(&before, x, y) == raster.pixel(&after, x, y)
	testing.expect(t, same, "a textarea scrolled by 0.4px draws its lines elsewhere")
}

// A layout that takes two runs (a square as wide as its column made it tall)
// clamps offsets once, at its end: the run before has a wider page beside the
// square, shorter text and rows, and must not take the reader's place.
@(test)
scroll_stays_beside_a_box_with_a_ratio :: proc(t: ^testing.T) {
	ui := gler.create({size = {640, 300}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true})
	gler.add_stylesheet(ui, "page.css", `#page { flex-direction: row; height: 100% } #s, list { flex: 1; min-width: 0; overflow: auto }
#side { align-items: flex-start } #label { height: 24px } #square { flex: 1; aspect-ratio: 1 }`)
	defer gler.destroy(ui)
	WORDS :: "Lines of a long paragraph that wraps a lot. "
	box, list, label: gler.Node
	gler.mount(ui, gler.col(id = "page", children = {
		gler.col(id = "s", ref = &box, children = {gler.text(strings.repeat(WORDS, 60, context.temp_allocator))}),
		gler.list(200, 40, options = {.Variable}, ref = &list),
		gler.col(id = "side", children = {gler.text("0", ref = &label), gler.col(id = "square")}),
	}))
	settle :: proc(ui: ^gler.UI) {
		for _ in 0 ..< 6 {
			gler.update(ui)
			for ev in gler.poll(ui) do if ev.kind == .Fill do gler.add(ui, ev.node, gler.text(strings.repeat(WORDS, 1 + ev.index % 7, context.temp_allocator)))
			clear(&ui.events)
		}
	}
	settle(ui)
	gler.scroll_to(ui, box, {0, 1e6})
	gler.scroll_to(ui, list, {0, 1e6})
	settle(ui)
	gler.scroll_to(ui, list, {0, 1e6})
	settle(ui)
	for text in ([]string{"1", "2", "3"}) {
		gler.set_text(ui, label, text)
		settle(ui)
		for n in ([]gler.Node{box, list}) {
			testing.expect(t, gler.scroll_range(ui, n).y > 0)
			testing.expect_value(t, gler.scroll_offset(ui, n), gler.scroll_range(ui, n)) // still at its end
		}
	}
}

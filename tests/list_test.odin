package skald_tests

import "core:fmt"
import "core:strings"
import "core:testing"
import sk "../skald"

// Fills the rows the list asked for; returns how many.
@(private = "file")
fill_rows :: proc(ui: ^sk.UI) -> int {
	n := 0
	for ev in sk.poll(ui) {
		if ev.kind != .Fill do continue
		sk.add(ui, ev.node, sk.text(fmt.tprintf("Item %d", ev.index)))
		n += 1
	}
	clear(&ui.events)
	return n
}

@(test)
list_builds_only_rows_in_view :: proc(t: ^testing.T) {
	ui := new_ui("#log { flex: 1 }", {300, 300})
	defer sk.destroy(ui)
	log := sk.mount(ui, sk.list(10_000, 30, id = "log"))
	sk.update(ui)
	// 10 rows fit, plus 3 below: rows 0-12.
	testing.expect_value(t, fill_rows(ui), 13)
	sk.update(ui)
	testing.expect_value(t, len(sk.children(ui, log)), 13)
	r := sk.rect(ui, log)
	testing.expect_value(t, r.h, 300)

	// The wheel scrolls through all 10000 rows' height; rows follow.
	sk.pointer_wheel(ui, {150, 150}, {0, 3000})
	testing.expect_value(t, fill_rows(ui), 16) // rows 97-112
	tree := sk.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, "list #log count=10000 rows=97-112 scroll=0,3000/0,299700"), "tree:\n%s", tree)
	first := sk.children(ui, log)[0]
	idx, ok := sk.list_row(ui, first)
	testing.expect(t, ok && idx == 97)
	testing.expect_value(t, sk.rect(ui, first).y, 97 * 30 - 3000)

	// Rows that scroll away before the app fills them never reach it.
	sk.pointer_wheel(ui, {150, 150}, {0, 900})
	sk.pointer_wheel(ui, {150, 150}, {0, 900})
	for ev in sk.poll(ui) do testing.expect(t, sk.valid(ui, ev.node))
	clear(&ui.events)

	// scroll_to_row shows a row whole, at the bottom edge coming from above.
	testing.expect(t, sk.scroll_to_row(ui, log, 5000))
	fill_rows(ui)
	sk.update(ui)
	tree = sk.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, `index=5000`) && strings.contains(tree, `"Item 5000"`), "tree:\n%s", tree)

	// Fewer rows: the scroll clamps and the rows past the end go.
	sk.set_list_count(ui, log, 20)
	sk.update(ui)
	fill_rows(ui)
	testing.expect_value(t, sk.list_count(ui, log), 20)
	sk.update(ui)
	last := sk.children(ui, log)
	idx, _ = sk.list_row(ui, last[len(last) - 1])
	testing.expect_value(t, idx, 19)

	// Refresh: every row in view is rebuilt.
	n := len(sk.children(ui, log))
	sk.refresh_list(ui, log)
	sk.update(ui)
	testing.expect_value(t, fill_rows(ui), n)
}

@(test)
list_replies_wait_for_filled_rows :: proc(t: ^testing.T) {
	commands := `
expect "#log text" "Item 0"
scroll #log 500
expect "#log text" "Item 488"
scroll #log 10000
`
	ui := sk.create({size = {300, 300}, quiet = true, ignore_args = true, no_window = true, commands_name = "log.txt", commands = commands})
	defer sk.destroy(ui)
	sk.add_stylesheet(ui, "test.css", "#log { flex: 1 }")
	sk.mount(ui, sk.list(10_000, 30, id = "log"))
	for sk.wait(ui) do fill_rows(ui)
	testing.expect_value(t, sk.run_failure(ui), `log.txt:5: scroll #log 10000: #log has rows 0 to 9999; "10000" is not one`)
}

@(test)
list_rows_keep_their_spacing_far_down_a_huge_list :: proc(t: ^testing.T) {
	// 3e6 rows of 33px: 1e8px of content, where f32 steps by 8px.
	ui := new_ui("#log { flex: 1 }", {300, 300})
	defer sk.destroy(ui)
	log := sk.mount(ui, sk.list(3_000_000, 33, id = "log"))
	sk.update(ui)
	fill_rows(ui)
	testing.expect(t, sk.scroll_to_row(ui, log, 2_999_990))
	sk.update(ui)
	fill_rows(ui)
	sk.update(ui)

	rows := sk.children(ui, log)
	testing.expect(t, len(rows) > 10)
	view := sk.rect(ui, log)
	prev: sk.Rect
	for row, k in rows {
		r := sk.rect(ui, row)
		testing.expectf(t, r.h == 33, "row %d: h = %v", k, r.h)
		if k > 0 do testing.expectf(t, r.y - prev.y == 33, "row %d: y = %v after %v", k, r.y, prev.y)
		prev = r
	}
	// The target row is whole in view (nothing hides it behind the edge).
	target: Maybe(sk.Rect)
	found := false
	for row in rows {
		if idx, _ := sk.list_row(ui, row); idx == 2_999_990 {
			target, found = sk.rect(ui, row), true
		}
	}
	testing.expect(t, found)
	r, _ := target.?
	testing.expectf(t, r.y >= view.y && r.y + r.h <= view.y + view.h, "row at %v, view %v", r, view)
}

@(private = "file")
Pick :: enum {Row}

// A clickable list builds clickable rows: the Action event's node is the
// row, its data the row's index, and a control inside a row keeps its clicks.
@(test)
clickable_list_rows_report_their_index :: proc(t: ^testing.T) {
	ui := new_ui("#log { flex: 1 } .list-row { align-items: center } #log button { width: 40px; height: 20px }", {300, 300})
	defer sk.destroy(ui)
	log := sk.mount(ui, sk.clickable(sk.list(1000, 30, id = "log"), Pick.Row))
	sk.update(ui)
	for ev in sk.poll(ui) {
		if ev.kind != .Fill do continue
		sk.add(ui, ev.node, sk.text(fmt.tprintf("Item %d", ev.index)))
		if ev.index == 2 do sk.add(ui, ev.node, sk.button("x", Pick.Row, data = -1, id = "inner"))
	}
	clear(&ui.events)
	sk.update(ui)

	rows := sk.children(ui, log)
	testing.expect_value(t, sk.click(ui, rows[4]), sk.Click_Result.Clicked)
	evs := without_focus(ui)
	testing.expect_value(t, len(evs), 1)
	msg, ok := sk.action(evs[0], Pick)
	testing.expect(t, ok && msg == .Row && evs[0].node == rows[4], "the row reports the action")
	testing.expect_value(t, evs[0].action.data, 4)
	clear(&ui.events)

	// The keyboard: the row is a tab stop; its action carries its index.
	sk.focus(ui, rows[1])
	sk.key_down(ui, .Enter)
	evs = without_focus(ui)
	testing.expect_value(t, len(evs), 1)
	testing.expect_value(t, evs[0].action.data, 1)
	testing.expect_value(t, evs[0].key, sk.Key.Enter)
	clear(&ui.events)

	// A button inside a row keeps its own action and payload.
	testing.expect_value(t, sk.click(ui, sk.find(ui, "inner")), sk.Click_Result.Clicked)
	evs = without_focus(ui)
	testing.expect_value(t, len(evs), 1)
	testing.expect_value(t, evs[0].node, sk.find(ui, "inner"))
	testing.expect_value(t, evs[0].action.data, -1)
	clear(&ui.events)

	// Rows built later (after scrolling) carry their own index; assistive
	// technology sees list items that can be activated.
	sk.pointer_wheel(ui, {150, 150}, {0, 3000})
	sk.update(ui)
	for ev in sk.poll(ui) do if ev.kind == .Fill do sk.add(ui, ev.node, sk.text(fmt.tprintf("Item %d", ev.index)))
	clear(&ui.events)
	sk.update(ui)
	rows = sk.children(ui, log)
	idx, _ := sk.list_row(ui, rows[len(rows) / 2])
	testing.expect(t, idx > 90)
	testing.expect(t, sk.a11y_do(ui, rows[len(rows) / 2], .Activate))
	evs = without_focus(ui)
	testing.expect_value(t, len(evs), 1)
	testing.expect_value(t, evs[0].action.data, idx)
	for a in sk.accessibility_tree(ui) do if a.node == rows[0] do testing.expect_value(t, a.role, sk.Role.List_Item)
}

// A list that was `visibility: hidden` is laid out and keeps its rows, so
// showing it again does not leave it blank.
@(test)
list_hidden_by_visibility_still_builds_its_rows :: proc(t: ^testing.T) {
	ui := new_ui("#log { flex: 1 } #log.hide { visibility: hidden }", {300, 300})
	defer sk.destroy(ui)
	log := sk.mount(ui, sk.list(100, 30, id = "log", class = "hide"))
	sk.update(ui)
	sk.set_class(ui, log, "hide", false)
	sk.update(ui)
	testing.expect_value(t, len(sk.children(ui, log)), 13)
}

// Rows scrolled under the list's padding show there: they are built too.
@(test)
list_builds_rows_under_its_padding :: proc(t: ^testing.T) {
	ui := new_ui("#log { flex: 1; padding: 200px 0 }", {300, 300})
	defer sk.destroy(ui)
	log := sk.mount(ui, sk.list(100, 30, id = "log"))
	sk.update(ui)
	testing.expect(t, sk.scroll_to(ui, log, {0, 500}))
	sk.update(ui)
	first, ok := sk.list_row(ui, sk.children(ui, log)[0])
	// The padding box starts 200px above the first row's start: row 10 is its first one.
	testing.expectf(t, ok && first <= 10, "first row built: %d", first)
}

// A handle saved before `refresh_list` names a row the next update removes;
// its slot can go to another row. Clicking, focusing, activating, scrolling
// to or explaining the old handle must not reach that row.
@(test)
stale_row_handle_after_refresh_reaches_no_other_row :: proc(t: ^testing.T) {
	setup :: proc() -> (^sk.UI, sk.Node, sk.Node) {
		ui := new_ui("#log { flex: 1 } .list-row { height: 30px }", {300, 300})
		log := sk.mount(ui, sk.clickable(sk.list(2, 30, id = "log"), Pick.Row))
		sk.update(ui)
		clear(&ui.events) // the rows stay empty
		sk.update(ui)
		rows := sk.children(ui, log)
		first := rows[0]
		sk.refresh_list(ui, log)
		return ui, log, first
	}
	no_action :: proc(t: ^testing.T, ui: ^sk.UI, what: string) {
		for ev in sk.poll(ui) do testing.expectf(t, ev.kind != .Action, "%s: an Action reached %v (data %d)", what, ev.node, ev.action.data)
	}

	{
		ui, _, first := setup()
		testing.expect_value(t, sk.click(ui, first), sk.Click_Result.Hidden)
		no_action(t, ui, "click")
		sk.destroy(ui)
	}
	{
		ui, _, first := setup()
		testing.expect(t, !sk.focus(ui, first))
		_, has := sk.focused(ui)
		testing.expect(t, !has, "focus went to another row")
		sk.destroy(ui)
	}
	{
		ui, _, first := setup()
		testing.expect(t, !sk.a11y_do(ui, first, .Activate))
		no_action(t, ui, "a11y activate")
		sk.destroy(ui)
	}
	{
		ui, _, first := setup()
		testing.expect(t, !sk.a11y_do(ui, first, .Focus))
		_, has := sk.focused(ui)
		testing.expect(t, !has, "a11y focus went to another row")
		sk.destroy(ui)
	}
	{
		ui, _, first := setup()
		s := sk.explain(ui, first, context.temp_allocator)
		testing.expectf(t, !strings.contains(s, "list-row"), "explained another row:\n%s", s)
		sk.destroy(ui)
	}
	{
		// A fresh handle still works, with its row's payload.
		ui, log, _ := setup()
		sk.update(ui)
		clear(&ui.events)
		rows := sk.children(ui, log)
		testing.expect_value(t, sk.click(ui, rows[1]), sk.Click_Result.Clicked)
		evs := without_focus(ui)
		testing.expect_value(t, len(evs), 1)
		if len(evs) == 1 do testing.expect_value(t, evs[0].action.data, 1)
		sk.destroy(ui)
	}
}

// Far down a long list (past what an f32 offset holds to the pixel) small
// wheel turns still add up: what the offset cannot hold waits for the next.
@(test)
small_wheel_turns_add_up_far_down_a_long_list :: proc(t: ^testing.T) {
	ui := new_ui("#log { flex: 1 }", {300, 300})
	defer sk.destroy(ui)
	log := sk.mount(ui, sk.list(1_000_000, 50, id = "log")) // 50M px
	sk.update(ui)
	fill_rows(ui)
	sk.scroll_to(ui, log, {0, 40_000_000})
	sk.update(ui)
	fill_rows(ui)
	start := sk.scroll_offset(ui, log).y
	for _ in 0 ..< 16 do sk.pointer_wheel(ui, {150, 150}, {0, 0.5})
	fill_rows(ui)
	moved := sk.scroll_offset(ui, log).y - start
	testing.expectf(t, moved >= 4 && moved <= 12, "16 turns of 0.5 px moved %v px", moved) // 8 px, in steps of what f32 holds there
}

// Fills the rows a recycling list asks for: a row that already has its text
// (it took over a row that left the view) gets the new one in place.
@(private = "file")
fill_in_place :: proc(ui: ^sk.UI) -> (built, reused: int) {
	for ev in sk.poll(ui) {
		if ev.kind != .Fill do continue
		kids := sk.children(ui, ev.node)
		if len(kids) > 0 {
			sk.set_text(ui, kids[0], fmt.tprintf("Item %d", ev.index))
			reused += 1
		} else {
			sk.add(ui, ev.node, sk.text(fmt.tprintf("Item %d", ev.index)))
			built += 1
		}
	}
	clear(&ui.events)
	return
}

// Rows that leave the view are taken over by the rows that enter it: no node
// is freed or built after the first fill, and every row shows its own index.
@(test)
recycling_list_reuses_the_rows_that_left :: proc(t: ^testing.T) {
	ui := new_ui("#log { flex: 1 }", {300, 300})
	defer sk.destroy(ui)
	log := sk.mount(ui, sk.list(100_000, 30, id = "log", options = {.Recycle}))
	sk.update(ui)
	built, reused := fill_in_place(ui)
	testing.expect_value(t, built, 13)
	testing.expect_value(t, reused, 0)
	sk.update(ui)
	nodes := len(ui.nodes)
	seen := make(map[sk.Node]struct{}, context.temp_allocator)
	for r in sk.children(ui, log) do seen[r] = {}

	total_built, total_reused := 0, 0
	for _ in 0 ..< 200 {
		sk.pointer_wheel(ui, {150, 150}, {0, 70})
		b, r := fill_in_place(ui)
		total_built += b
		total_reused += r
		sk.update(ui)
	}
	// 200 turns bring in about 470 rows; only the rows the view grew by (at
	// most 4: a partly shown row at each edge, with its overscan) are built.
	testing.expect(t, total_reused > 450, "reused rows")
	testing.expect(t, total_built <= 4, "built rows")
	rows := sk.children(ui, log)
	testing.expect_value(t, len(ui.nodes), nodes + 2 * total_built)
	for row in rows {
		_, held := seen[row]
		idx, _ := sk.list_row(ui, row)
		testing.expectf(t, held || total_built > 0, "row %d is new", idx)
		kids := sk.children(ui, row)
		testing.expect_value(t, sk.get_text(ui, kids[0]), fmt.tprintf("Item %d", idx))
	}
	// Rows keep their place: row index * 30 less the scroll.
	for row in rows {
		idx, _ := sk.list_row(ui, row)
		testing.expect_value(t, sk.rect(ui, row).y, f32(idx * 30) - sk.scroll_offset(ui, log).y)
	}

	// refresh_list fills every row in view again, in place.
	sk.refresh_list(ui, log)
	sk.update(ui)
	b, r := fill_in_place(ui)
	testing.expect_value(t, b, 0)
	testing.expect_value(t, r, len(rows))
}

// Events for a row that left the view before the app handled them are
// dropped with its old content: a recycled row never reports the old row's.
@(test)
recycling_drops_events_of_the_row_it_took_over :: proc(t: ^testing.T) {
	ui := new_ui("#log { flex: 1 }", {300, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.list(1000, 30, id = "log", options = {.Recycle}))
	sk.update(ui)
	fill_in_place(ui)
	sk.update(ui)
	sk.pointer_wheel(ui, {150, 150}, {0, 3000}) // far: every row is recycled, their Fill events pending
	sk.pointer_wheel(ui, {150, 150}, {0, 3000})
	n := 0
	for ev in sk.poll(ui) {
		if ev.kind != .Fill do continue
		n += 1
		testing.expect(t, ev.index >= 197, "a Fill event for a row that went")
	}
	testing.expect_value(t, n, 16) // rows 197-212
}

// A row holding keyboard focus is kept when it scrolls out of the rows in
// view, so a field in it keeps what is typed; it goes when focus leaves it.
@(test)
list_keeps_the_row_with_focus :: proc(t: ^testing.T) {
	ui := new_ui("#log { flex: 1 }", {300, 300})
	defer sk.destroy(ui)
	log := sk.mount(ui, sk.list(1000, 30, id = "log"))
	sk.update(ui)
	fill_with_inputs :: proc(ui: ^sk.UI) {
		for ev in sk.poll(ui) do if ev.kind == .Fill do sk.add(ui, ev.node, sk.input(id = fmt.tprintf("in%d", ev.index)))
		clear(&ui.events)
	}
	fill_with_inputs(ui)
	sk.update(ui)
	field := sk.find(ui, "in4")
	testing.expect(t, sk.focus(ui, field))
	sk.text_input(ui, "abc")
	sk.pointer_wheel(ui, {150, 150}, {0, 6000})
	fill_with_inputs(ui)
	sk.update(ui)
	testing.expect(t, sk.valid(ui, field))
	f, has := sk.focused(ui)
	testing.expect(t, has && f == field, "focus stays")
	testing.expect_value(t, sk.get_text(ui, field), "abc")
	rows := sk.children(ui, log)
	idx, _ := sk.list_row(ui, rows[0])
	testing.expect_value(t, idx, 4) // kept, in index order before the rows in view
	idx, _ = sk.list_row(ui, rows[1])
	testing.expect(t, idx > 190)
	tree := sk.snapshot_text(ui, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, "pinned=4"), "tree:\n%s", tree)

	// Scrolling back finds it where it was.
	sk.pointer_wheel(ui, {150, 150}, {0, -6000})
	fill_with_inputs(ui)
	sk.update(ui)
	testing.expect_value(t, sk.get_text(ui, sk.find(ui, "in4")), "abc")

	// Away again, then focus leaves: the row goes at the next layout.
	sk.pointer_wheel(ui, {150, 150}, {0, 6000})
	fill_with_inputs(ui)
	sk.update(ui)
	testing.expect_value(t, len(sk.children(ui, log)), 17) // 16 in view + the pinned row
	sk.blur(ui)
	sk.update(ui)
	testing.expect_value(t, len(sk.children(ui, log)), 16)
}

// Row k is 20 + 10 * (k % 5) px tall: its content is a box of that height.
@(private = "file")
var_height :: proc(k: int) -> f32 {
	return f32(20 + 10 * (k % 5))
}

@(private = "file")
fill_var :: proc(ui: ^sk.UI) -> int {
	n := 0
	for ev in sk.poll(ui) {
		if ev.kind != .Fill do continue
		sk.add(ui, ev.node, sk.col(class = fmt.tprintf("h%d", ev.index % 5)))
		n += 1
	}
	clear(&ui.events)
	return n
}

@(private = "file")
VAR_CSS :: "#log { flex: 1 } .list-row { align-items: stretch } .h0 { height: 20px } .h1 { height: 30px } .h2 { height: 40px } .h3 { height: 50px } .h4 { height: 60px }"

// Updates and fills until the list stops asking.
@(private = "file")
settle :: proc(ui: ^sk.UI) {
	for _ in 0 ..< 10 {
		sk.update(ui)
		if fill_var(ui) == 0 do break
	}
	sk.update(ui)
}

// Rows are as tall as their content, placed one after the other, and the
// content's length is what was measured plus the estimate for the rest.
@(test)
variable_list_places_rows_by_their_measured_height :: proc(t: ^testing.T) {
	ui := new_ui(VAR_CSS, {300, 300})
	defer sk.destroy(ui)
	log := sk.mount(ui, sk.list(1000, 20, id = "log", options = {.Variable}))
	settle(ui)
	y: f32
	for row in sk.children(ui, log) {
		idx, _ := sk.list_row(ui, row)
		r := sk.rect(ui, row)
		testing.expectf(t, r.h == var_height(idx), "row %d is %v tall", idx, r.h)
		if idx > 0 do testing.expectf(t, r.y == y, "row %d at %v, want %v", idx, r.y, y)
		y = r.y + r.h
	}
	// The view (300 px) is covered by rows: the estimate (20, the smallest) never leaves a gap.
	testing.expect(t, y >= 300)
	top, height, measured := sk.list_row_span(ui, log, 2)
	testing.expect_value(t, top, 50)
	testing.expect_value(t, height, 40)
	testing.expect(t, measured)
	_, _, measured = sk.list_row_span(ui, log, 900)
	testing.expect(t, !measured)
}

// The offset of any row is the sum of the rows before it (the measured ones'
// heights, the estimate for the others), and the row at any scroll position
// is the one that holds it.
@(test)
variable_list_offsets_add_up :: proc(t: ^testing.T) {
	ui := new_ui(VAR_CSS, {300, 300})
	defer sk.destroy(ui)
	log := sk.mount(ui, sk.list(300, 20, id = "log", options = {.Variable}))
	settle(ui)
	// Measure rows all the way down, scattered.
	for pos in ([]f32{900, 2500, 1700, 4000, 600, 7000}) {
		sk.scroll_to(ui, log, {0, pos})
		settle(ui)
	}
	known := make([]bool, 300, context.temp_allocator)
	for k in 0 ..< 300 {
		_, _, known[k] = sk.list_row_span(ui, log, k)
	}
	sum: f64
	for k in 0 ..< 300 {
		top, height, _ := sk.list_row_span(ui, log, k)
		testing.expectf(t, top == sum, "row %d at %v, want %v", k, top, sum)
		sum += f64(var_height(k)) if known[k] else 20
		_ = height
	}
	// Every row of the rows built is measured, and the scroll range ends at the content's.
	sk.scroll_to(ui, log, {0, 1e9})
	settle(ui)
	total: f64
	for k in 0 ..< 300 do total += f64(var_height(k) if known[k] else 20)
	_, last_h, _ := sk.list_row_span(ui, log, 299)
	testing.expect(t, last_h == f64(var_height(299)))
	max_scroll := sk.scroll_offset(ui, log).y
	testing.expectf(t, f64(max_scroll) > total * 0.5 && f64(max_scroll) <= total, "scroll %v of %v", max_scroll, total)
}

// As rows are measured the first row in view stays where it is: replacing
// the estimates of the rows above it does not move what the user looks at.
@(test)
variable_list_keeps_the_first_visible_row_in_place :: proc(t: ^testing.T) {
	ui := new_ui(VAR_CSS, {300, 300})
	defer sk.destroy(ui)
	log := sk.mount(ui, sk.list(10_000, 20, id = "log", options = {.Variable}))
	settle(ui)
	sk.scroll_to(ui, log, {0, 100_000})
	sk.update(ui)
	// Rows around 100000/20 = 5000 are built but empty: estimates.
	at := func_first_visible(ui, log)
	before_idx, before_y := at.index, at.y
	fill_var(ui)
	sk.update(ui)
	after := func_first_visible(ui, log)
	testing.expect_value(t, after.index, before_idx)
	testing.expectf(t, abs(after.y - before_y) < 0.01, "the row moved from %v to %v", before_y, after.y)
	// More measures arrive as it scrolls on: the row under the view's start stays put by wheel steps too.
	for _ in 0 ..< 20 {
		sk.pointer_wheel(ui, {150, 150}, {0, -45})
		sk.update(ui)
		fill_var(ui)
		sk.update(ui)
	}
	testing.expect(t, sk.scroll_offset(ui, log).y < 100_000)
}

@(private = "file")
First_Visible :: struct {
	index: int,
	y:     f32,
}

@(private = "file")
func_first_visible :: proc(ui: ^sk.UI, log: sk.Node) -> First_Visible {
	view := sk.rect(ui, log)
	for row in sk.children(ui, log) {
		r := sk.rect(ui, row)
		if r.y + r.h > view.y {
			idx, _ := sk.list_row(ui, row)
			return {idx, r.y - view.y}
		}
	}
	return {-1, 0}
}

// scroll_to_row lands: the row is whole at the edge of the view it came
// from, though the heights of the rows on the way were estimates when it
// scrolled and the rows around it are measured only afterwards.
@(test)
variable_list_scroll_to_row_lands_right :: proc(t: ^testing.T) {
	ui := new_ui(VAR_CSS, {300, 300})
	defer sk.destroy(ui)
	log := sk.mount(ui, sk.list(5000, 20, id = "log", options = {.Variable}))
	settle(ui)
	// Down: the row's bottom meets the view's bottom.
	testing.expect(t, sk.scroll_to_row(ui, log, 2500))
	settle(ui)
	view := sk.rect(ui, log)
	row: sk.Node
	for r in sk.children(ui, log) do if idx, _ := sk.list_row(ui, r); idx == 2500 do row = r
	testing.expect(t, row != {})
	r := sk.rect(ui, row)
	testing.expectf(t, abs(r.y + r.h - (view.y + view.h)) < 0.01, "row at %v-%v, view %v-%v", r.y, r.y + r.h, view.y, view.y + view.h)
	// Up: a row above shows at the top edge.
	testing.expect(t, sk.scroll_to_row(ui, log, 1200))
	settle(ui)
	for r in sk.children(ui, log) do if idx, _ := sk.list_row(ui, r); idx == 1200 do row = r
	r = sk.rect(ui, row)
	testing.expectf(t, abs(r.y - view.y) < 0.01, "row at %v, view %v", r.y, view.y)
	// The user's own scroll after that is not undone by the row.
	sk.pointer_wheel(ui, {150, 150}, {0, 130})
	settle(ui)
	idx, _ := sk.list_row(ui, row)
	testing.expect_value(t, idx, 1200)
	testing.expectf(t, abs(sk.rect(ui, row).y - (view.y - 130)) < 0.01, "row moved to %v", sk.rect(ui, row).y)
}

// With scroll-behavior: smooth the glide ends at the row's edge, measured by
// then.
@(test)
variable_list_smooth_scroll_to_row_ends_at_the_row :: proc(t: ^testing.T) {
	ui := new_ui(VAR_CSS + " #log { scroll-behavior: smooth }", {300, 300})
	defer sk.destroy(ui)
	log := sk.mount(ui, sk.list(5000, 20, id = "log", options = {.Variable}))
	settle(ui)
	testing.expect(t, sk.scroll_to_row(ui, log, 2500))
	for _ in 0 ..< 40 {
		sk.step_clock(ui, 20)
		settle(ui)
	}
	view := sk.rect(ui, log)
	for r in sk.children(ui, log) {
		if idx, _ := sk.list_row(ui, r); idx == 2500 {
			rect := sk.rect(ui, r)
			testing.expectf(t, abs(rect.y + rect.h - (view.y + view.h)) < 0.01, "row at %v-%v, view %v", rect.y, rect.y + rect.h, view.y + view.h)
			return
		}
	}
	testing.expect(t, false, "row 2500 is not built")
}

// Recycling and variable heights together: rows keep their nodes, their new
// content is measured, and offsets stay the sum of the heights.
@(test)
recycling_variable_list_measures_the_rows_it_reuses :: proc(t: ^testing.T) {
	ui := new_ui(VAR_CSS, {300, 300})
	defer sk.destroy(ui)
	log := sk.mount(ui, sk.list(2000, 20, id = "log", options = {.Variable, .Recycle}))
	fill :: proc(ui: ^sk.UI) -> int {
		n := 0
		for ev in sk.poll(ui) {
			if ev.kind != .Fill do continue
			kids := sk.children(ui, ev.node)
			if len(kids) == 0 do kids = {sk.add(ui, ev.node, sk.col())}
			for c in 0 ..< 5 do sk.set_class(ui, kids[0], fmt.tprintf("h%d", c), c == ev.index % 5)
			n += 1
		}
		clear(&ui.events)
		return n
	}
	for _ in 0 ..< 60 {
		sk.update(ui)
		fill(ui)
		sk.pointer_wheel(ui, {150, 150}, {0, 47})
	}
	for _ in 0 ..< 4 {
		sk.update(ui)
		fill(ui)
	}
	sk.update(ui)
	nodes := len(ui.nodes)
	y: f32
	for row in sk.children(ui, log) {
		idx, _ := sk.list_row(ui, row)
		r := sk.rect(ui, row)
		testing.expectf(t, r.h == var_height(idx), "row %d is %v tall", idx, r.h)
		if y != 0 do testing.expectf(t, r.y == y, "row %d at %v, want %v", idx, r.y, y)
		y = r.y + r.h
	}
	for _ in 0 ..< 40 {
		sk.pointer_wheel(ui, {150, 150}, {0, 61})
		fill(ui)
		sk.update(ui)
	}
	testing.expect(t, len(ui.nodes) <= nodes + 4, "rows were built, not taken over")
}

// Changing a variable list's count keeps what was measured of the rows that
// stay; switching its options rebuilds the rows in view.
@(test)
variable_list_count_and_options_changes :: proc(t: ^testing.T) {
	ui := new_ui(VAR_CSS, {300, 300})
	defer sk.destroy(ui)
	log := sk.mount(ui, sk.list(100, 20, id = "log", options = {.Variable}))
	settle(ui)
	top, _, _ := sk.list_row_span(ui, log, 8)
	testing.expect_value(t, top, 20 + 30 + 40 + 50 + 60 + 20 + 30 + 40)
	sk.set_list_count(ui, log, 5000)
	settle(ui)
	measured: bool
	top, _, measured = sk.list_row_span(ui, log, 8)
	testing.expect_value(t, top, 20 + 30 + 40 + 50 + 60 + 20 + 30 + 40)
	testing.expect(t, measured)
	_, _, measured = sk.list_row_span(ui, log, 4000)
	testing.expect(t, !measured)
	sk.set_list_count(ui, log, 3)
	settle(ui)
	testing.expect_value(t, len(sk.children(ui, log)), 3)
	sk.set_list_count(ui, log, 40)
	settle(ui)
	h: f64
	_, h, measured = sk.list_row_span(ui, log, 2)
	testing.expect(t, measured && h == 40)

	// Fixed again: rows are as tall as the list says, whatever they hold.
	sk.set_list_options(ui, log, {})
	settle(ui)
	for row in sk.children(ui, log) do testing.expect_value(t, sk.rect(ui, row).h, 20)
	sk.set_list_options(ui, log, {.Variable})
	settle(ui)
	for row in sk.children(ui, log) {
		idx, _ := sk.list_row(ui, row)
		testing.expect_value(t, sk.rect(ui, row).h, var_height(idx))
	}
}

// Scrolling to a row of a list that does not show yet (in a dialog about to
// open) puts it at the top, not a row's height off.
@(test)
scroll_to_row_in_a_hidden_list :: proc(t: ^testing.T) {
	ui := new_ui("#l { height: 100px } .off { display: none }")
	defer sk.destroy(ui)
	list: sk.Node
	box := sk.mount(ui, sk.col(class = "off", children = {sk.list(50, 20, id = "l", ref = &list)}))
	for want in ([]struct {row: int, y: f32} {{0, 0}, {10, 200}, {49, 900}}) {
		sk.set_class(ui, box, "off", true)
		sk.scroll_to_row(ui, list, want.row)
		sk.set_class(ui, box, "off", false)
		sk.update(ui)
		testing.expect_value(t, sk.scroll_offset(ui, list).y, want.y)
	}
}

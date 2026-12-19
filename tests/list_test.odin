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

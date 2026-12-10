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

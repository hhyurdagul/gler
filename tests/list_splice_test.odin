package gler_tests

import "core:fmt"
import "core:math/rand"
import "core:strings"
import "core:testing"

import "../gler"

// Rows that come and go in a list (insert_rows, remove_rows, refresh_list) and
// lists that follow their end, against a plain array of what each row shows.

@(private = "file")
Rows :: struct {
	ui:   ^gler.UI,
	list: gler.Node,
	data: [dynamic]int, // each row's id: its text and, in a variable list, its height
}

@(private = "file")
rows_make :: proc(n: int, options: gler.List_Options) -> (r: Rows) {
	r.ui = new_ui("list { width: 300px; height: 200px } text { flex-shrink: 0 } #page { gap: 5px }")
	r.data = make([dynamic]int, context.temp_allocator)
	for k in 0 ..< n do append(&r.data, 1000 + k)
	gler.mount(r.ui, gler.col(id = "page", children = {gler.list(n, 20, id = "list", options = options)}))
	r.list = gler.find(r.ui, "list")
	return
}

@(private = "file")
height_of :: proc(id: int) -> int {
	return 14 + (id * 7) % 60
}

// Updates and fills rows until nothing asks for more.
@(private = "file")
settle :: proc(r: ^Rows, variable: bool) {
	for _ in 0 ..< 50 {
		gler.update(r.ui)
		events := gler.poll(r.ui)
		if len(events) == 0 do return
		for ev in events {
			if ev.kind != .Fill || !gler.is_valid(r.ui, ev.node) do continue
			id := r.data[ev.index]
			style := gler.text(fmt.tprint(id), class = fmt.tprintf("h%d", height_of(id)) if variable else "")
			gler.replace_children(r.ui, ev.node, {style})
		}
		clear(&r.ui.events)
	}
	panic("the list does not settle")
}

// The id of the first row in view and where its top is on screen.
@(private = "file")
first_shown :: proc(r: ^Rows) -> (id: int, y: f32) {
	view := gler.rect(r.ui, r.list)
	best: f32 = max(f32)
	for row in gler.children(r.ui, r.list) {
		k, ok := gler.list_row(r.ui, row)
		if !ok do continue
		at := gler.rect(r.ui, row)
		if at.y + at.h > view.y + 0.5 && at.y < best do best, id = at.y, r.data[k]
	}
	return id, best
}

@(private = "file")
check_rows :: proc(t: ^testing.T, r: ^Rows, what: string) {
	for row in gler.children(r.ui, r.list) {
		k, ok := gler.list_row(r.ui, row)
		if !ok do continue
		kids := gler.children(r.ui, row)
		testing.expectf(t, len(kids) == 1 && gler.get_text(r.ui, kids[0]) == fmt.tprint(r.data[k]), "%s: row %d shows %q, not %d", what, k, gler.get_text(r.ui, kids[0]) if len(kids) > 0 else "nothing", r.data[k])
	}
}

@(test)
list_rows_come_and_go_in_place :: proc(t: ^testing.T) {
	heights := strings.builder_make(context.temp_allocator)
	for h in 14 ..< 74 do fmt.sbprintf(&heights, ".h%d {{ height: %dpx }}\n", h, h)
	for options in ([]gler.List_Options{{}, {.Recycle}, {.Variable}, {.Variable, .Recycle}, {.Follow_End}, {.Follow_End, .Variable}}) do for seed in 0 ..< 12 {
		context.random_generator = rand.default_random_generator()
		rand.reset(u64(seed) + 1)
		variable := .Variable in options
		r := rows_make(60, options)
		defer gler.destroy(r.ui)
		gler.add_stylesheet(r.ui, "heights.css", strings.to_string(heights))
		settle(&r, variable)
		for step in 0 ..< 60 {
			if rand.int_max(3) == 0 {
				limit := gler.scroll_range(r.ui, r.list).y
				gler.scroll_to(r.ui, r.list, {0, limit * rand.float32()})
				settle(&r, variable)
			}
			id, y := first_shown(&r)
			was_end := gler.scroll_offset(r.ui, r.list).y >= gler.scroll_range(r.ui, r.list).y - 1
			what: string
			gone := false
			switch at := rand.int_max(len(r.data) + 1); rand.int_max(4) {
			case 0, 1:
				n := 1 + rand.int_max(30)
				new := make([]int, n, context.temp_allocator)
				for &v in new do v = 2000 + rand.int_max(100_000)
				inject_at(&r.data, at, ..new)
				gler.insert_rows(r.ui, r.list, at, n)
				what = fmt.tprintf("%v seed %d step %d: insert %d at %d", options, seed, step, n, at)
			case 2:
				n := min(rand.int_max(12), len(r.data) - at)
				for v in r.data[at:at + n] do gone ||= v == id
				remove_range(&r.data, at, at + n)
				gler.remove_rows(r.ui, r.list, at, n)
				what = fmt.tprintf("%v seed %d step %d: remove %d at %d", options, seed, step, n, at)
			case 3:
				gler.refresh_list(r.ui, r.list)
				what = fmt.tprintf("%v seed %d step %d: refresh", options, seed, step)
			}
			settle(&r, variable)
			check_rows(t, &r, what)
			testing.expect_value(t, gler.list_count(r.ui, r.list), len(r.data))
			// What was first in view is where it was, unless it went or the
			// content ends before that.
			now, y_now := first_shown(&r)
			at_end := gler.scroll_offset(r.ui, r.list).y >= gler.scroll_range(r.ui, r.list).y - 1
			if .Follow_End in options do testing.expectf(t, !was_end || at_end, "%s: it does not follow its end", what)
			if gone || at_end || len(r.data) == 0 do continue
			if now != id || abs(y_now - y) > 1 {
				testing.expectf(t, false, "%s: %d was first in view at %v, now %d at %v", what, id, y, now, y_now)
				break
			}
		}
	}
}

// A list that follows its end shows the newest row through additions, taller
// rows and a smaller view; one scrolled up stays there.
@(test)
list_follows_its_end :: proc(t: ^testing.T) {
	for options in ([]gler.List_Options{{.Follow_End}, {.Follow_End, .Variable}}) {
		variable := .Variable in options
		r := rows_make(100, options)
		defer gler.destroy(r.ui)
		gler.add_stylesheet(r.ui, "heights.css", ".h14 { height: 14px } .h21 { height: 40px } .small list { height: 90px }")
		at_end :: proc(t: ^testing.T, r: ^Rows, what: string, loc := #caller_location) {
			at, limit := gler.scroll_offset(r.ui, r.list).y, gler.scroll_range(r.ui, r.list).y
			testing.expectf(t, limit > 0 && abs(at - limit) < 0.5, "%s: at %v of %v", what, at, limit, loc = loc)
		}
		settle(&r, variable)
		at_end(t, &r, "at first")
		for _ in 0 ..< 5 {
			append(&r.data, 1001)
			gler.insert_rows(r.ui, r.list, len(r.data) - 1, 1)
			settle(&r, variable)
			at_end(t, &r, "a row added")
		}
		gler.set_class(r.ui, gler.find(r.ui, "page"), "small", true)
		settle(&r, variable)
		at_end(t, &r, "a smaller view")
		gler.scroll_to(r.ui, r.list, {0, 300})
		settle(&r, variable)
		id, y := first_shown(&r)
		append(&r.data, 1001)
		gler.insert_rows(r.ui, r.list, len(r.data) - 1, 1)
		settle(&r, variable)
		now, y_now := first_shown(&r)
		testing.expect(t, now == id && abs(y - y_now) < 1, "scrolled up it stays")
	}
}

// Content of a row fills it by percentages, and a watched container tells when
// it scrolls.
@(test)
list_rows_are_definite_and_scrolls_are_told :: proc(t: ^testing.T) {
	ui := new_ui("list { height: 100px } .cell { height: 100%; width: 20px }")
	defer gler.destroy(ui)
	gler.mount(ui, gler.list(50, 40, id = "list"))
	list := gler.find(ui, "list")
	gler.set_track_scroll(ui, list, true)
	gler.update(ui)
	for ev in gler.poll(ui) do if ev.kind == .Fill do gler.add(ui, ev.node, gler.col(class = "cell", id = fmt.tprintf("c%d", ev.index)))
	clear(&ui.events)
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, gler.find(ui, "c1")).h, 40)
	scrolls := 0
	gler.scroll_to(ui, list, {0, 100})
	gler.scroll_to(ui, list, {0, 200})
	gler.update(ui)
	for ev in gler.poll(ui) do if ev.kind == .Scroll && ev.node == list do scrolls += 1
	testing.expect_value(t, scrolls, 1)
	clear(&ui.events)
	gler.set_track_scroll(ui, list, false)
	gler.scroll_to(ui, list, {0, 0})
	gler.update(ui)
	for ev in gler.poll(ui) do testing.expect(t, ev.kind != .Scroll)
}

// The row the keyboard is on stays the current one as rows come before it.
@(test)
list_keyboard_row_moves_with_its_content :: proc(t: ^testing.T) {
	ui := new_ui("list { height: 200px }")
	defer gler.destroy(ui)
	Go :: enum {
		Row,
	}
	gler.mount(ui, gler.clickable(gler.list(50, 20, id = "list"), Go.Row))
	list := gler.find(ui, "list")
	gler.update(ui)
	gler.key_down(ui, .Tab)
	gler.key_down(ui, .Down)
	gler.key_down(ui, .Down)
	at :: proc(ui: ^gler.UI) -> int {
		n, _ := gler.focused(ui)
		k, _ := gler.list_row(ui, n)
		return k
	}
	testing.expect_value(t, at(ui), 2)
	gler.insert_rows(ui, list, 0, 5)
	gler.update(ui)
	testing.expect_value(t, at(ui), 7)
	gler.key_down(ui, .Down)
	testing.expect_value(t, at(ui), 8)
	gler.remove_rows(ui, list, 1, 3)
	gler.update(ui)
	testing.expect_value(t, at(ui), 5)
}

// A turn of a pixel or less at the end is the user's, not the list's.
@(test)
list_near_its_end_stays :: proc(t: ^testing.T) {
	ui := new_ui("list { height: 200px }")
	defer gler.destroy(ui)
	gler.mount(ui, gler.list(100, 20, id = "list", options = {.Follow_End}))
	list := gler.find(ui, "list")
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, list).y, 1800)
	gler.pointer_wheel(ui, {50, 50}, {0, -0.5}, true)
	gler.update(ui) // CHECKED: as the whole pass has it
	testing.expect_value(t, gler.scroll_offset(ui, list).y, 1799.5)
}

// Events raised before rows came in are about the rows they were raised for, by
// their index now.
@(test)
list_events_move_with_their_rows :: proc(t: ^testing.T) {
	ui := new_ui("list { height: 100px }")
	defer gler.destroy(ui)
	Go :: enum {
		Row,
	}
	gler.mount(ui, gler.clickable(gler.list(50, 20, id = "list"), Go.Row))
	list := gler.find(ui, "list")
	gler.update(ui)
	clear(&ui.events)
	gler.pointer_wheel(ui, {50, 50}, {0, 200}, true)
	gler.update(ui)
	gler.pointer_down(ui, {50, 50})
	gler.pointer_up(ui, {50, 50})
	gler.insert_rows(ui, list, 0, 5)
	seen := 0
	for ev in gler.poll(ui) {
		k, _ := gler.list_row(ui, ev.node)
		#partial switch ev.kind {
		case .Fill:   testing.expect_value(t, ev.index, k)
		case .Action: testing.expect_value(t, ev.action.data, k)
		case:         continue
		}
		seen += 1
	}
	testing.expect(t, seen > 1)
}

// A dialog in a row has the keyboard to itself.
@(test)
dialog_in_a_list_row_takes_the_keys :: proc(t: ^testing.T) {
	ui := new_ui("list { height: 100px }")
	defer gler.destroy(ui)
	Go :: enum {
		Row,
		Ok,
	}
	gler.mount(ui, gler.clickable(gler.list(50, 20, id = "list"), Go.Row))
	list := gler.find(ui, "list")
	gler.update(ui)
	row := gler.children(ui, list)[2]
	dialog := gler.add(ui, row, gler.dialog(children = {gler.button("OK", Go.Ok, id = "ok")}))
	gler.open_dialog(ui, dialog)
	gler.update(ui)
	n, _ := gler.focused(ui)
	testing.expect_value(t, n, gler.find(ui, "ok"))
	gler.key_down(ui, .Down)
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, list).y, 0)
}

// End goes to a row the app disables as it fills it: the one before has the focus.
@(test)
disabled_row_yields_the_focus :: proc(t: ^testing.T) {
	ui := new_ui("list { height: 100px }")
	defer gler.destroy(ui)
	Go :: enum {
		Row,
	}
	gler.mount(ui, gler.clickable(gler.list(50, 20, id = "list"), Go.Row))
	fill :: proc(ui: ^gler.UI) {
		gler.update(ui)
		for ev in gler.poll(ui) do if ev.kind == .Fill && ev.index % 7 == 0 do gler.set_disabled(ui, ev.node, true)
		clear(&ui.events)
		gler.update(ui)
	}
	fill(ui)
	gler.key_down(ui, .Tab)
	gler.key_down(ui, .End)
	fill(ui)
	n, ok := gler.focused(ui)
	testing.expect(t, ok)
	k, _ := gler.list_row(ui, n)
	testing.expect_value(t, k, 48)
}

// A popover whose anchor is in a list that is not displayed any more has no
// anchor: it goes to the window's corner, however the list was scrolled.
@(test)
popover_of_a_hidden_row :: proc(t: ^testing.T) {
	ui := new_ui("list { height: 100px } .gone { display: none }")
	defer gler.destroy(ui)
	page, list, pop, other: gler.Node
	gler.mount(ui, gler.col(children = {
		gler.col(ref = &page, children = {gler.list(60, 40, options = {.Variable}, ref = &list)}),
		gler.text("0", ref = &other),
		gler.popover(ref = &pop, children = {gler.text("popover")}),
	}))
	fill :: proc(ui: ^gler.UI) {
		gler.update(ui)
		for ev in gler.poll(ui) do if ev.kind == .Fill do gler.replace_children(ui, ev.node, {gler.text("row")})
		clear(&ui.events)
		gler.update(ui)
	}
	fill(ui)
	gler.scroll_to(ui, list, {0, 333})
	fill(ui)
	gler.open_popover(ui, pop, gler.children(ui, gler.children(ui, list)[4])[0])
	fill(ui)
	gler.set_class(ui, page, "gone", true)
	gler.update(ui)
	at := gler.rect(ui, pop)
	testing.expect_value(t, [2]f32{at.x, at.y}, [2]f32{})
	gler.refresh_list(ui, list)
	gler.set_text(ui, other, "1")
	gler.update(ui) // CHECKED: as a whole layout places it
	testing.expect_value(t, gler.rect(ui, pop), at)
}

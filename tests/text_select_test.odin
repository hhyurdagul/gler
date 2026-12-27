package gler_tests

import "core:os"
import "core:strings"
import "core:testing"
import "../gler"

// A selection over several texts (gler/text_select.odin).

@(private = "file")
CHAT :: `
#chat { gap: 10px; padding: 10px; }
.msg { gap: 2px; }
.head { gap: 8px; }
.off { user-select: none; }
`

@(private = "file")
message :: proc(id, name, time, body: string) -> gler.Desc {
	return gler.col(id = id, class = "msg", children = {gler.row(class = "head", children = {gler.text(name, class = "name"), gler.text(time, class = "time")}), gler.para(children = {gler.span(body)}, class = "body")})
}

@(private = "file")
chat :: proc() -> ^gler.UI {
	ui := new_ui(CHAT, {400, 400})
	gler.mount(ui, gler.col(id = "chat", children = {
		message("m1", "Ana", "12:01", "Hello there"),
		gler.text("unread", class = "off"),
		gler.button("Reply", Nothing.None, id = "reply"),
		message("m2", "Bo", "12:02", "How are you?"),
		message("m3", "Ana", "12:03", "Fine, thanks"),
	}))
	gler.update(ui)
	return ui
}

@(private = "file")
Nothing :: enum {
	None,
}

@(private = "file")
node :: proc(ui: ^gler.UI, sel: string) -> gler.Node {
	found, err := gler.find_all(ui, sel, allocator = context.temp_allocator)
	assert(err == "" && len(found) > 0, sel)
	return found[0]
}

// The left or right edge of what matches `sel`, in its first line.
@(private = "file")
edge :: proc(ui: ^gler.UI, sel: string, right := false) -> [2]f32 {
	r := gler.rect(ui, node(ui, sel))
	return {r.x + r.w - 1 if right else r.x + 1, r.y + 6}
}

@(private = "file")
drag :: proc(ui: ^gler.UI, from, to: [2]f32) {
	gler.pointer_move(ui, from)
	gler.pointer_down(ui, from)
	gler.pointer_move(ui, (from + to) / 2)
	gler.pointer_move(ui, to)
	gler.pointer_up(ui, to)
	gler.update(ui)
}

@(test)
drag_selects_across_texts :: proc(t: ^testing.T) {
	ui := chat()
	defer gler.destroy(ui)
	all := "there\nBo 12:02\nHow are you?\nAna 12:03\nFine, thanks"
	// From the middle of the first message to the end of the last: its button
	// and what cannot be selected stay out.
	a := node(ui, "#m1 .body")
	from := gler.rect(ui, a)
	x := gler.text_offset_at(ui, a, {from.x + 40, from.y + 6})
	drag(ui, {from.x + 40, from.y + 6}, edge(ui, "#m3 .body", true))
	hello := "Hello there"
	want := strings.concatenate({hello[x:], all[len("there"):]}, context.temp_allocator)
	testing.expect_value(t, gler.selected_text(ui), want)
	// The other way round: the same.
	drag(ui, edge(ui, "#m3 .body", true), {from.x + 40, from.y + 6})
	testing.expect_value(t, gler.selected_text(ui), want)
	// Copied as it is; a press elsewhere drops it all.
	gler.key_down(ui, .C, {gler.PRIMARY_MOD})
	testing.expect_value(t, gler.clipboard(ui), want)
	gler.pointer_down(ui, {390, 390})
	gler.pointer_up(ui, {390, 390})
	testing.expect_value(t, gler.selected_text(ui), "")
	for sel in ([]string{"#m1 .body", "#m2 .name", "#m2 .body", "#m3 .body"}) {
		_, caret := gler.selection(ui, node(ui, sel))
		testing.expect_value(t, caret, 0)
	}
}

@(test)
drag_back_leaves_no_trace :: proc(t: ^testing.T) {
	ui := chat()
	defer gler.destroy(ui)
	before := gler.render(ui)
	defer delete(before.pixels)
	from, back := edge(ui, "#m1 .name"), edge(ui, "#m1 .name")
	gler.pointer_down(ui, from)
	gler.pointer_move(ui, edge(ui, "#m3 .body", true))
	testing.expect(t, strings.has_prefix(gler.selected_text(ui), "Ana 12:01\nHello there\nBo"), gler.selected_text(ui))
	gler.pointer_move(ui, back)
	testing.expect_value(t, gler.selected_text(ui), "")
	gler.pointer_up(ui, back)
	gler.pointer_move(ui, {-1, -1})
	after := gler.render(ui)
	defer delete(after.pixels)
	same := true
	for p, k in after.pixels do if p != before.pixels[k] do same = false
	testing.expect(t, same, "nothing is highlighted any more")
}

@(test)
shift_press_extends_into_another_text :: proc(t: ^testing.T) {
	ui := chat()
	defer gler.destroy(ui)
	p := edge(ui, "#m2 .name")
	gler.pointer_down(ui, p)
	gler.pointer_up(ui, p)
	q := edge(ui, "#m2 .body", true)
	gler.pointer_down(ui, q, mods = {.Shift})
	gler.pointer_up(ui, q)
	testing.expect_value(t, gler.selected_text(ui), "Bo 12:02\nHow are you?")
	// And back over where it began.
	q = edge(ui, "#m1 .body")
	gler.pointer_down(ui, q, mods = {.Shift})
	gler.pointer_up(ui, q)
	testing.expect_value(t, gler.selected_text(ui), "Hello there")
}

@(test)
selection_follows_the_tree :: proc(t: ^testing.T) {
	ui := chat()
	defer gler.destroy(ui)
	drag(ui, edge(ui, "#m1 .body"), edge(ui, "#m3 .name", true))
	testing.expect_value(t, gler.selected_text(ui), "Hello there\nBo 12:02\nHow are you?\nAna")
	// Between the ends: a text that changed, one that came, one that went.
	gler.set_text(ui, node(ui, "#m2 .time"), "yesterday")
	gler.insert_before(ui, node(ui, "#m3"), message("m4", "Cy", "12:04", "New"))
	gler.remove(ui, node(ui, "#m2 .name"))
	gler.update(ui)
	testing.expect_value(t, gler.selected_text(ui), "Hello there\nyesterday\nHow are you?\nCy 12:04\nNew\nAna")
	// An end that goes takes the selection along.
	gler.remove(ui, node(ui, "#m3"))
	gler.update(ui)
	testing.expect_value(t, gler.selected_text(ui), "")
	_, caret := gler.selection(ui, node(ui, "#m2 .body"))
	testing.expect_value(t, caret, 0)
}

@(test)
selection_stays_in_its_dialog :: proc(t: ^testing.T) {
	ui := new_ui("dialog { width: 200px; }", {400, 300})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.text("behind"), gler.dialog(id = "d", children = {gler.text("one", id = "one"), gler.text("two", id = "two")}), gler.text("also behind")}))
	gler.open_dialog(ui, gler.find(ui, "d"))
	gler.update(ui)
	drag(ui, edge(ui, "#one"), {390, 290})
	testing.expect_value(t, gler.selected_text(ui), "one\ntwo")
}

@(test)
table_cells_copy_with_tabs :: proc(t: ^testing.T) {
	ui := new_ui("row { gap: 20px; }", {400, 300})
	defer gler.destroy(ui)
	cell :: proc(text, id: string) -> gler.Desc {
		return gler.col(role = .Cell, children = {gler.text(text, id = id)})
	}
	gler.mount(ui, gler.col(role = .Table, children = {
		gler.row(role = .Table_Row, children = {cell("a", "a"), cell("b", "b")}),
		gler.row(role = .Table_Row, children = {cell("c", "c"), cell("d", "d")}),
	}))
	gler.update(ui)
	drag(ui, edge(ui, "#a"), edge(ui, "#d", true))
	testing.expect_value(t, gler.selected_text(ui), "a\tb\nc\td")
}

@(test)
select_command_across_texts :: proc(t: ^testing.T) {
	ui := gler.create({size = {400, 400}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands_name = "sel.txt", commands = `select "#m1 .body" 6 "#m2 .name" 2
key primary+c
expect ".body:nth-child(2)"
select "#m1 .body" 0 "#reply" 1
`})
	defer gler.destroy(ui)
	gler.add_stylesheet(ui, "c.css", CHAT)
	gler.mount(ui, gler.col(id = "chat", children = {message("m1", "Ana", "12:01", "Hello there"), gler.button("Reply", Nothing.None, id = "reply"), message("m2", "Bo", "12:02", "How are you?")}))
	for gler.wait(ui) {}
	testing.expect_value(t, gler.clipboard(ui), "there\nBo")
	testing.expect_value(t, gler.run_failure(ui), `sel.txt:4: select "#m1 .body" 0 "#reply" 1: #reply is no text a selection from #m1/text[0] can reach (texts and paragraphs of the same dialog or window, not editable, not in a control; or parts of one document)`)
}

@(test)
selection_across_texts_is_recorded :: proc(t: ^testing.T) {
	ui := chat()
	defer gler.destroy(ui)
	path := tmp_path("gler-select-record-%d.txt", os.get_pid())
	defer os.remove(path)
	testing.expect_value(t, gler.start_recording(ui, path), "")
	drag(ui, edge(ui, "#m1 .body"), edge(ui, "#m2 .name", true))
	_, _, _ = gler.stop_recording(ui)
	data, _ := os.read_entire_file(path, context.temp_allocator)
	testing.expect(t, strings.has_suffix(string(data), "size 400 400\nselect \"#m1/text[0]\" 0 \"#m2/row[0]/text[0]\" 2\n"), string(data))
}

// After a double click a drag goes on by words, the first one always in; after
// a triple click by whole texts. In a field too.
@(test)
double_click_drags_by_words :: proc(t: ^testing.T) {
	ui := new_ui("col { gap: 10px; } input { width: 300px; }", {400, 200})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.text("one two three", id = "a"), gler.text("four five six", id = "b"), gler.input("one two three", id = "f")}))
	gler.update(ui)
	// The middle of `word` in the text `id` shows.
	at :: proc(ui: ^gler.UI, id, word: string) -> [2]f32 {
		n := gler.find(ui, id)
		text := gler.get_text(ui, n)
		k := strings.index(text, word)
		r := gler.rect(ui, n)
		x := gler.canvas_text_size(gler.Canvas{ui = ui}, text[:k]).x + gler.canvas_text_size(gler.Canvas{ui = ui}, word).x / 2 + (9 if id == "f" else 0)
		return {r.x + x, r.y + r.h / 2}
	}
	go :: proc(ui: ^gler.UI, from, to: [2]f32, clicks: int) -> string {
		for n in 1 ..= clicks {
			gler.pointer_down(ui, from, clicks = n)
			if n < clicks do gler.pointer_up(ui, from)
		}
		gler.pointer_move(ui, to)
		gler.pointer_up(ui, to)
		return gler.selected_text(ui)
	}
	for id in ([]string{"a", "f"}) {
		testing.expect_value(t, go(ui, at(ui, id, "two"), at(ui, id, "two"), 2), "two")
		testing.expect_value(t, go(ui, at(ui, id, "two"), at(ui, id, "three"), 2), "two three")
		testing.expect_value(t, go(ui, at(ui, id, "two"), at(ui, id, "one"), 2), "one two")
		testing.expect_value(t, go(ui, at(ui, id, "two"), at(ui, id, "one"), 3), "one two three")
	}
	testing.expect_value(t, go(ui, at(ui, "a", "two"), at(ui, "b", "five"), 2), "two three\nfour five")
	testing.expect_value(t, go(ui, at(ui, "b", "five"), at(ui, "a", "three"), 2), "three\nfour five")
	testing.expect_value(t, go(ui, at(ui, "b", "five"), at(ui, "a", "three"), 3), "one two three\nfour five six")
}

// The highlight of a line cut with "…" is under what shows of it.
@(test)
cut_lines_are_selected_where_they_show :: proc(t: ^testing.T) {
	ui := new_ui("#a, #p { width: 100px; line-height: 20px; overflow: hidden; white-space: pre; text-overflow: ellipsis; text-align: center; color: transparent; accent-color: rgb(255, 0, 0); }", {200, 100})
	defer gler.destroy(ui)
	testing.expect_value(t, len(gler.style_errors(ui, context.temp_allocator)), 0)
	long := "a long line that does not fit"
	for d in ([]gler.Desc{gler.text(long, id = "a"), gler.para(id = "p", children = {gler.span("a long "), gler.span("line that does not fit")})}) {
		n := gler.mount(ui, d)
		gler.update(ui)
		r := gler.rect(ui, n)
		p := [2]f32{r.x + 20, r.y + 8}
		for k in 1 ..= 3 {
			gler.pointer_down(ui, p, clicks = k)
			gler.pointer_up(ui, p)
		}
		gler.update(ui)
		testing.expect_value(t, gler.selected_text(ui), long)
		c := gler.render(ui, context.temp_allocator)
		// Red from the left edge, over nearly all of the box.
		y := int(r.y) + 8
		testing.expect_value(t, c.pixels[y * c.w + int(r.x) + 1], [4]u8{255, 0, 0, 255})
		red := 0
		for x in int(r.x) ..< int(r.x + r.w) do if c.pixels[y * c.w + x] == {255, 0, 0, 255} do red += 1
		testing.expectf(t, red > 80, "%d px", red)
		gler.remove(ui, n)
	}
}

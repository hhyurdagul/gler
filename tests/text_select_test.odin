package skald_tests

import "core:os"
import "core:strings"
import "core:testing"
import sk "../skald"

// A selection over several texts (skald/text_select.odin).

@(private = "file")
CHAT :: `
#chat { gap: 10px; padding: 10px; }
.msg { gap: 2px; }
.head { gap: 8px; }
.off { user-select: none; }
`

@(private = "file")
message :: proc(id, name, time, body: string) -> sk.Desc {
	return sk.col(id = id, class = "msg", children = {sk.row(class = "head", children = {sk.text(name, class = "name"), sk.text(time, class = "time")}), sk.para(children = {sk.span(body)}, class = "body")})
}

@(private = "file")
chat :: proc() -> ^sk.UI {
	ui := new_ui(CHAT, {400, 400})
	sk.mount(ui, sk.col(id = "chat", children = {
		message("m1", "Ana", "12:01", "Hello there"),
		sk.text("unread", class = "off"),
		sk.button("Reply", Nothing.None, id = "reply"),
		message("m2", "Bo", "12:02", "How are you?"),
		message("m3", "Ana", "12:03", "Fine, thanks"),
	}))
	sk.update(ui)
	return ui
}

@(private = "file")
Nothing :: enum {
	None,
}

@(private = "file")
node :: proc(ui: ^sk.UI, sel: string) -> sk.Node {
	found, err := sk.find_all(ui, sel, allocator = context.temp_allocator)
	assert(err == "" && len(found) > 0, sel)
	return found[0]
}

// The left or right edge of what matches `sel`, in its first line.
@(private = "file")
edge :: proc(ui: ^sk.UI, sel: string, right := false) -> [2]f32 {
	r := sk.rect(ui, node(ui, sel))
	return {r.x + r.w - 1 if right else r.x + 1, r.y + 6}
}

@(private = "file")
drag :: proc(ui: ^sk.UI, from, to: [2]f32) {
	sk.pointer_move(ui, from)
	sk.pointer_down(ui, from)
	sk.pointer_move(ui, (from + to) / 2)
	sk.pointer_move(ui, to)
	sk.pointer_up(ui, to)
	sk.update(ui)
}

@(test)
drag_selects_across_texts :: proc(t: ^testing.T) {
	ui := chat()
	defer sk.destroy(ui)
	all := "there\nBo 12:02\nHow are you?\nAna 12:03\nFine, thanks"
	// From the middle of the first message to the end of the last: its button
	// and what cannot be selected stay out.
	a := node(ui, "#m1 .body")
	from := sk.rect(ui, a)
	x := sk.text_offset_at(ui, a, {from.x + 40, from.y + 6})
	drag(ui, {from.x + 40, from.y + 6}, edge(ui, "#m3 .body", true))
	hello := "Hello there"
	want := strings.concatenate({hello[x:], all[len("there"):]}, context.temp_allocator)
	testing.expect_value(t, sk.selected_text(ui), want)
	// The other way round: the same.
	drag(ui, edge(ui, "#m3 .body", true), {from.x + 40, from.y + 6})
	testing.expect_value(t, sk.selected_text(ui), want)
	// Copied as it is; a press elsewhere drops it all.
	sk.key_down(ui, .C, {sk.PRIMARY_MOD})
	testing.expect_value(t, sk.clipboard(ui), want)
	sk.pointer_down(ui, {390, 390})
	sk.pointer_up(ui, {390, 390})
	testing.expect_value(t, sk.selected_text(ui), "")
	for sel in ([]string{"#m1 .body", "#m2 .name", "#m2 .body", "#m3 .body"}) {
		_, caret := sk.selection(ui, node(ui, sel))
		testing.expect_value(t, caret, 0)
	}
}

@(test)
drag_back_leaves_no_trace :: proc(t: ^testing.T) {
	ui := chat()
	defer sk.destroy(ui)
	before := sk.render(ui)
	defer delete(before.pixels)
	from, back := edge(ui, "#m1 .name"), edge(ui, "#m1 .name")
	sk.pointer_down(ui, from)
	sk.pointer_move(ui, edge(ui, "#m3 .body", true))
	testing.expect(t, strings.has_prefix(sk.selected_text(ui), "Ana 12:01\nHello there\nBo"), sk.selected_text(ui))
	sk.pointer_move(ui, back)
	testing.expect_value(t, sk.selected_text(ui), "")
	sk.pointer_up(ui, back)
	sk.pointer_move(ui, {-1, -1})
	after := sk.render(ui)
	defer delete(after.pixels)
	same := true
	for p, k in after.pixels do if p != before.pixels[k] do same = false
	testing.expect(t, same, "nothing is highlighted any more")
}

@(test)
shift_press_extends_into_another_text :: proc(t: ^testing.T) {
	ui := chat()
	defer sk.destroy(ui)
	p := edge(ui, "#m2 .name")
	sk.pointer_down(ui, p)
	sk.pointer_up(ui, p)
	q := edge(ui, "#m2 .body", true)
	sk.pointer_down(ui, q, mods = {.Shift})
	sk.pointer_up(ui, q)
	testing.expect_value(t, sk.selected_text(ui), "Bo 12:02\nHow are you?")
	// And back over where it began.
	q = edge(ui, "#m1 .body")
	sk.pointer_down(ui, q, mods = {.Shift})
	sk.pointer_up(ui, q)
	testing.expect_value(t, sk.selected_text(ui), "Hello there")
}

@(test)
selection_follows_the_tree :: proc(t: ^testing.T) {
	ui := chat()
	defer sk.destroy(ui)
	drag(ui, edge(ui, "#m1 .body"), edge(ui, "#m3 .name", true))
	testing.expect_value(t, sk.selected_text(ui), "Hello there\nBo 12:02\nHow are you?\nAna")
	// Between the ends: a text that changed, one that came, one that went.
	sk.set_text(ui, node(ui, "#m2 .time"), "yesterday")
	sk.insert_before(ui, node(ui, "#m3"), message("m4", "Cy", "12:04", "New"))
	sk.remove(ui, node(ui, "#m2 .name"))
	sk.update(ui)
	testing.expect_value(t, sk.selected_text(ui), "Hello there\nyesterday\nHow are you?\nCy 12:04\nNew\nAna")
	// An end that goes takes the selection along.
	sk.remove(ui, node(ui, "#m3"))
	sk.update(ui)
	testing.expect_value(t, sk.selected_text(ui), "")
	_, caret := sk.selection(ui, node(ui, "#m2 .body"))
	testing.expect_value(t, caret, 0)
}

@(test)
selection_stays_in_its_dialog :: proc(t: ^testing.T) {
	ui := new_ui("dialog { width: 200px; }", {400, 300})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.text("behind"), sk.dialog(id = "d", children = {sk.text("one", id = "one"), sk.text("two", id = "two")}), sk.text("also behind")}))
	sk.open_dialog(ui, sk.find(ui, "d"))
	sk.update(ui)
	drag(ui, edge(ui, "#one"), {390, 290})
	testing.expect_value(t, sk.selected_text(ui), "one\ntwo")
}

@(test)
table_cells_copy_with_tabs :: proc(t: ^testing.T) {
	ui := new_ui("row { gap: 20px; }", {400, 300})
	defer sk.destroy(ui)
	cell :: proc(text, id: string) -> sk.Desc {
		return sk.col(role = .Cell, children = {sk.text(text, id = id)})
	}
	sk.mount(ui, sk.col(role = .Table, children = {
		sk.row(role = .Table_Row, children = {cell("a", "a"), cell("b", "b")}),
		sk.row(role = .Table_Row, children = {cell("c", "c"), cell("d", "d")}),
	}))
	sk.update(ui)
	drag(ui, edge(ui, "#a"), edge(ui, "#d", true))
	testing.expect_value(t, sk.selected_text(ui), "a\tb\nc\td")
}

@(test)
select_command_across_texts :: proc(t: ^testing.T) {
	ui := sk.create({size = {400, 400}, quiet = true, ignore_args = true, no_window = true, no_system_fonts = true, commands_name = "sel.txt", commands = `select "#m1 .body" 6 "#m2 .name" 2
key primary+c
expect ".body:nth-child(2)"
select "#m1 .body" 0 "#reply" 1
`})
	defer sk.destroy(ui)
	sk.add_stylesheet(ui, "c.css", CHAT)
	sk.mount(ui, sk.col(id = "chat", children = {message("m1", "Ana", "12:01", "Hello there"), sk.button("Reply", Nothing.None, id = "reply"), message("m2", "Bo", "12:02", "How are you?")}))
	for sk.wait(ui) {}
	testing.expect_value(t, sk.clipboard(ui), "there\nBo")
	testing.expect_value(t, sk.run_failure(ui), `sel.txt:4: select "#m1 .body" 0 "#reply" 1: #reply is no text a selection from #m1/text[0] can reach (texts and paragraphs of the same dialog or window, not editable, not in a control)`)
}

@(test)
selection_across_texts_is_recorded :: proc(t: ^testing.T) {
	ui := chat()
	defer sk.destroy(ui)
	path := tmp_path("skald-select-record-%d.txt", os.get_pid())
	defer os.remove(path)
	testing.expect_value(t, sk.start_recording(ui, path), "")
	drag(ui, edge(ui, "#m1 .body"), edge(ui, "#m2 .name", true))
	_, _, _ = sk.stop_recording(ui)
	data, _ := os.read_entire_file(path, context.temp_allocator)
	testing.expect(t, strings.has_suffix(string(data), "size 400 400\nselect \"#m1/text[0]\" 0 \"#m2/row[0]/text[0]\" 2\n"), string(data))
}

// After a double click a drag goes on by words, the first one always in; after
// a triple click by whole texts. In a field too.
@(test)
double_click_drags_by_words :: proc(t: ^testing.T) {
	ui := new_ui("col { gap: 10px; } input { width: 300px; }", {400, 200})
	defer sk.destroy(ui)
	sk.mount(ui, sk.col(children = {sk.text("one two three", id = "a"), sk.text("four five six", id = "b"), sk.input("one two three", id = "f")}))
	sk.update(ui)
	// The middle of `word` in the text `id` shows.
	at :: proc(ui: ^sk.UI, id, word: string) -> [2]f32 {
		n := sk.find(ui, id)
		text := sk.get_text(ui, n)
		k := strings.index(text, word)
		r := sk.rect(ui, n)
		x := sk.canvas_text_size(sk.Canvas{ui = ui}, text[:k]).x + sk.canvas_text_size(sk.Canvas{ui = ui}, word).x / 2 + (9 if id == "f" else 0)
		return {r.x + x, r.y + r.h / 2}
	}
	go :: proc(ui: ^sk.UI, from, to: [2]f32, clicks: int) -> string {
		for n in 1 ..= clicks {
			sk.pointer_down(ui, from, n)
			if n < clicks do sk.pointer_up(ui, from)
		}
		sk.pointer_move(ui, to)
		sk.pointer_up(ui, to)
		return sk.selected_text(ui)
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
	defer sk.destroy(ui)
	testing.expect_value(t, len(sk.style_errors(ui, context.temp_allocator)), 0)
	long := "a long line that does not fit"
	for d in ([]sk.Desc{sk.text(long, id = "a"), sk.para(id = "p", children = {sk.span("a long "), sk.span("line that does not fit")})}) {
		n := sk.mount(ui, d)
		sk.update(ui)
		r := sk.rect(ui, n)
		p := [2]f32{r.x + 20, r.y + 8}
		for k in 1 ..= 3 {
			sk.pointer_down(ui, p, k)
			sk.pointer_up(ui, p)
		}
		sk.update(ui)
		testing.expect_value(t, sk.selected_text(ui), long)
		c := sk.render(ui, context.temp_allocator)
		// Red from the left edge, over nearly all of the box.
		y := int(r.y) + 8
		testing.expect_value(t, c.pixels[y * c.w + int(r.x) + 1], [4]u8{255, 0, 0, 255})
		red := 0
		for x in int(r.x) ..< int(r.x + r.w) do if c.pixels[y * c.w + x] == {255, 0, 0, 255} do red += 1
		testing.expectf(t, red > 80, "%d px", red)
		sk.remove(ui, n)
	}
}

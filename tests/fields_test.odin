package gler_tests

import "core:strings"
import "core:testing"
import "../gler"
import raster "../gler/raster"

// Moves and deletes by word (Option on a Mac).
@(private = "file")
FD_WORD :: gler.Mods{.Alt} when ODIN_OS == .Darwin else gler.Mods{.Ctrl}

// The tree's line for `key` (the first that names it).
@(private = "file")
tree_line :: proc(ui: ^gler.UI, key: string) -> string {
	tree := gler.snapshot_text(ui, context.temp_allocator)
	for line in strings.split_lines(tree, context.temp_allocator) do if strings.contains(line, key) do return line
	return ""
}

// A password field shows a mask per grapheme everywhere (the tree,
// assistive technology), never lets its text out (copy, cut), and moves by
// the whole value where it would move by words; the app reads the value.
@(test)
password_field_masks_its_value :: proc(t: ^testing.T) {
	ui := new_ui(`#pw { width: 200px }`)
	defer gler.destroy(ui)
	pw := gler.mount(ui, gler.input(id = "pw", label = "Password", password = true))
	gler.focus(ui, pw)
	gler.text_input(ui, "ab👍🏽 c") // the thumb and its skin tone are one grapheme
	testing.expect_value(t, gler.get_text(ui, pw), "ab👍🏽 c")
	line := tree_line(ui, "#pw")
	testing.expectf(t, strings.contains(line, `"•••••"`) && strings.contains(line, "caret=5"), "the tree shows the mask: %s", line)
	testing.expectf(t, !strings.contains(line, "ab"), "the tree shows the value: %s", line)

	// Copy and cut leave the clipboard and the value as they were.
	gler.key_down(ui, .A, {gler.PRIMARY_MOD})
	gler.key_down(ui, .C, {gler.PRIMARY_MOD})
	gler.key_down(ui, .X, {gler.PRIMARY_MOD})
	testing.expect_value(t, ui.clipboard, "")
	testing.expect_value(t, gler.get_text(ui, pw), "ab👍🏽 c")

	// A word move goes to the end; a word deletion takes all before the caret.
	gler.key_down(ui, .Home)
	gler.key_down(ui, .Right, FD_WORD)
	_, caret := gler.selection(ui, pw)
	testing.expect_value(t, caret, len("ab👍🏽 c"))
	gler.key_down(ui, .Left)
	gler.key_down(ui, .Backspace, FD_WORD)
	testing.expect_value(t, gler.get_text(ui, pw), "c")

	// Assistive technology sees a password field with the mask, and edits it
	// in the mask: deleting the bullet before the caret deletes that grapheme.
	gler.set_text(ui, pw, "xy👍🏽z")
	gler.set_selection(ui, pw, len("xy"), len("xy"))
	gler.update(ui)
	for a in gler.a11y_tree(ui) {
		if a.node != pw do continue
		testing.expect_value(t, a.role, gler.Role.Password_Text)
		testing.expect_value(t, a.value, "••••")
		testing.expect_value(t, a.caret, i32(len("••")))
	}
	testing.expect(t, gler.a11y_set_text(ui, pw, "•••", len("•")))
	testing.expect_value(t, gler.get_text(ui, pw), "x👍🏽z")

	// A plain field again: its value shows.
	gler.set_password(ui, pw, false)
	testing.expect(t, !strings.contains(tree_line(ui, "#pw"), "•"))
}

// A read-only field takes focus, selects and copies, and takes nothing the
// user types, pastes, cuts or deletes; keys that would type reach the app.
@(test)
read_only_field_is_not_editable :: proc(t: ^testing.T) {
	ui := new_ui(`#ro:read-only { color: #ff0000 } #ro:read-write { color: #00ff00 }`)
	defer gler.destroy(ui)
	ro := gler.mount(ui, gler.textarea("fixed text", id = "ro", read_only = true))
	testing.expect(t, gler.focus(ui, ro))
	testing.expect_value(t, gler.text_input_mode(ui), gler.Text_Input.Read_Only)
	testing.expect(t, !gler.text_input(ui, "typed"))
	gler.key_down(ui, .A, {gler.PRIMARY_MOD})
	gler.key_down(ui, .C, {gler.PRIMARY_MOD})
	testing.expect_value(t, ui.clipboard, "fixed text")
	gler.key_down(ui, .X, {gler.PRIMARY_MOD})
	gler.key_down(ui, .Backspace)
	gler.key_down(ui, .Enter)
	gler.key_down(ui, .V, {gler.PRIMARY_MOD})
	testing.expect_value(t, gler.get_text(ui, ro), "fixed text")
	testing.expect(t, !gler.a11y_set_text(ui, ro, "changed"))
	clear(&ui.events)
	gler.key_down(ui, .Q)
	evs := gler.poll(ui)
	testing.expect(t, len(evs) == 1 && gler.is_key(evs[0], .Q), "a printable key reaches the app")
	for ev in evs do testing.expect(t, ev.kind != .Change, "the value changed")
	testing.expect_value(t, gler.computed_style(ui, ro).color, gler.Color{255, 0, 0, 255})
	testing.expect(t, strings.contains(tree_line(ui, "#ro"), "read-only"))

	// Editable again: :read-write, typing works; disabled: :read-only.
	gler.set_read_only(ui, ro, false)
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, ro).color, gler.Color{0, 255, 0, 255})
	testing.expect_value(t, gler.text_input_mode(ui), gler.Text_Input.Text)
	gler.key_down(ui, .End)
	testing.expect(t, gler.text_input(ui, "!"))
	testing.expect_value(t, gler.get_text(ui, ro), "fixed text!")
	gler.set_disabled(ui, ro, true)
	gler.update(ui)
	testing.expect_value(t, gler.computed_style(ui, ro).color, gler.Color{255, 0, 0, 255})
}

// A max length counts graphemes: typing, pasting and an IME's commit are cut
// to fit, a combining mark that joins the last letter still fits, and a
// value the app made longer takes nothing more until it is shorter.
@(test)
max_length_cuts_what_the_user_puts_in :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	f := gler.mount(ui, gler.input(id = "f", max_length = 5))
	gler.focus(ui, f)
	gler.text_input(ui, "abcdefg")
	testing.expect_value(t, gler.get_text(ui, f), "abcde")
	gler.text_input(ui, "\u0301") // joins the e: still five graphemes
	testing.expect_value(t, gler.get_text(ui, f), "abcde\u0301")
	clear(&ui.events)
	gler.text_input(ui, "z")
	testing.expect_value(t, len(gler.poll(ui)), 0) // full: no change, no event

	// A paste over two graphemes puts two in; an emoji with its skin tone is one.
	ui.clipboard = strings.clone("👍🏽XYZ", ui.allocator)
	gler.set_selection(ui, f, 0, 2)
	gler.key_down(ui, .V, {gler.PRIMARY_MOD})
	testing.expect_value(t, gler.get_text(ui, f), "👍🏽Xcde\u0301")
	gler.commit_composition(ui, "Q")
	testing.expect_value(t, gler.get_text(ui, f), "👍🏽Xcde\u0301")

	// The app's own text is not cut; the user can only shorten it.
	gler.set_text(ui, f, "1234567")
	gler.text_input(ui, "8")
	testing.expect_value(t, gler.get_text(ui, f), "1234567")
	gler.key_down(ui, .Backspace)
	gler.key_down(ui, .Backspace)
	gler.key_down(ui, .Backspace)
	gler.text_input(ui, "xyz")
	testing.expect_value(t, gler.get_text(ui, f), "1234x")
	gler.set_max_length(ui, f, 0)
	gler.text_input(ui, "yz")
	testing.expect_value(t, gler.get_text(ui, f), "1234xyz")
}

// An emoji ZWJ sequence is one grapheme (UAX #29 GB11), however many
// pictographs it joins: the caret steps over it whole, Backspace takes it
// whole, a max length counts it once, and a word move passes it whole.
@(test)
zwj_emoji_sequences_are_one_grapheme :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	f := gler.mount(ui, gler.input(id = "f"))
	gler.focus(ui, f)
	for seq in ([]string{"👩‍👩‍👧", "👩‍👩‍👧‍👦", "🏳️‍🌈", "👨🏽‍💻", "🧑‍🤝‍🧑", "❤️‍🔥"}) {
		text := strings.concatenate({"a", seq, "b"}, context.temp_allocator)
		gler.set_text(ui, f, text)
		gler.key_down(ui, .Home)
		gler.key_down(ui, .Right)
		gler.key_down(ui, .Right)
		_, caret := gler.selection(ui, f)
		testing.expectf(t, caret == 1 + len(seq), "%s: one Right went to %d, not past it (%d)", seq, caret, 1 + len(seq))
		gler.key_down(ui, .Backspace)
		testing.expectf(t, gler.get_text(ui, f) == "ab", "%s: Backspace left %q", seq, gler.get_text(ui, f))

		// Four graphemes fit a max length of 4; a fifth does not.
		gler.set_text(ui, f, "")
		gler.set_max_length(ui, f, 4)
		gler.text_input(ui, strings.concatenate({"x", seq, "yz!"}, context.temp_allocator))
		testing.expectf(t, gler.get_text(ui, f) == strings.concatenate({"x", seq, "yz"}, context.temp_allocator), "%s: max length 4 kept %q", seq, gler.get_text(ui, f))
		gler.set_max_length(ui, f, 0)

		// A word move back from after it stops at the word before it.
		gler.set_text(ui, f, strings.concatenate({"go ", seq}, context.temp_allocator))
		gler.key_down(ui, .End)
		gler.key_down(ui, .Left, FD_WORD)
		_, caret = gler.selection(ui, f)
		testing.expectf(t, caret == 0, "%s: a word move back stopped at %d", seq, caret)
	}
}

// Hiding a focused textarea in the update that lays the whole window out
// again: its lines are gone, and it keeps its place for when it shows again.
@(test)
hiding_a_focused_textarea :: proc(t: ^testing.T) {
	ui := new_ui("#e { height: 60px; width: 200px } .off { display: none }", {400, 300})
	defer gler.destroy(ui)
	e, page: gler.Node
	gler.mount(ui, gler.col(ref = &page, children = {gler.textarea("one\ntwo\nthree\nfour\nfive\nsix\nseven\neight", id = "e", ref = &e)}))
	gler.focus(ui, e)
	gler.update(ui)
	at := gler.scroll_offset(ui, e).y
	testing.expect(t, at > 0) // its caret is at the end
	gler.set_class(ui, page, "off", true)
	gler.set_window_size(ui, {500, 300})
	gler.update(ui)
	_, focused := gler.focused(ui)
	testing.expect(t, !focused)
	gler.set_class(ui, page, "off", false)
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, e).y, at)
}

// What a field is for is known to the platform while it has the focus, and
// checks nothing.
@(test)
input_purpose_is_the_focused_fields :: proc(t: ^testing.T) {
	ui := new_ui("", {300, 200})
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(children = {gler.input(id = "mail", purpose = .Email), gler.input(id = "name")}))
	testing.expect_value(t, gler.input_purpose(ui), gler.Input_Purpose.Text)
	mail, name := gler.find(ui, "mail"), gler.find(ui, "name")
	gler.focus(ui, mail)
	testing.expect_value(t, gler.input_purpose(ui), gler.Input_Purpose.Email)
	gler.text_input(ui, "no address")
	testing.expect_value(t, gler.get_text(ui, mail), "no address")
	gler.focus(ui, name)
	testing.expect_value(t, gler.input_purpose(ui), gler.Input_Purpose.Text)
	gler.set_input_purpose(ui, name, .Phone)
	testing.expect_value(t, gler.input_purpose(ui), gler.Input_Purpose.Phone)
}

// `field-sizing: content`: a composer as tall as its text up to its
// max-height, then it scrolls; a field as wide as its text or placeholder. The
// app's own width and height still rule.
@(test)
field_sizing_goes_by_the_content :: proc(t: ^testing.T) {
	ui := new_ui(`
#root { align-items: start }
input, textarea { field-sizing: content; padding: 0; border: none; line-height: 20px }
#composer { width: 100px; max-height: 60px }
#fixed { width: 90px; height: 30px }
`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {
		gler.textarea(id = "composer"),
		gler.input(id = "name", placeholder = "Your name"),
		gler.textarea("long enough to be wider than ninety px", id = "fixed"),
		gler.input("mm", id = "limited", class = "l"),
	}))
	size :: proc(ui: ^gler.UI, id: string) -> [2]f32 {
		gler.update(ui)
		r := gler.rect(ui, gler.find(ui, id))
		return {r.w, r.h}
	}
	composer, name := gler.find(ui, "composer"), gler.find(ui, "name")
	testing.expect_value(t, size(ui, "composer"), [2]f32{100, 20})
	gler.focus(ui, composer)
	gler.text_input(ui, "one\ntwo")
	testing.expect_value(t, size(ui, "composer"), [2]f32{100, 40})
	gler.text_input(ui, "\nthree\nfour\nfive")
	testing.expect_value(t, size(ui, "composer"), [2]f32{100, 60})
	testing.expect_value(t, gler.scroll_offset(ui, composer), [2]f32{0, 40}) // at the caret
	hint := size(ui, "name").x
	testing.expect(t, hint > 40 && hint < 100)
	gler.set_placeholder(ui, name, "Your name and your surname")
	testing.expect(t, size(ui, "name").x > hint + 40)
	gler.focus(ui, name)
	gler.text_input(ui, "i")
	testing.expect(t, size(ui, "name").x < 10)
	testing.expect_value(t, size(ui, "fixed"), [2]f32{90, 30})
}

// An editable paragraph has a placeholder, which shows (and matches
// :placeholder-shown) while it is empty, and a label.
@(test)
editable_paragraph_shows_its_placeholder :: proc(t: ^testing.T) {
	ui := new_ui(`#root { background-color: white } #p { width: 200px } #p::placeholder { color: #ff0000 } #p:placeholder-shown { padding-left: 10px }`)
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.para(id = "p", editable = true, placeholder = "Say something")}))
	p := gler.find(ui, "p")
	red :: proc(ui: ^gler.UI) -> bool {
		c := gler.render(ui)
		defer raster.destroy_canvas(&c)
		for y in 0 ..< 30 do for x in 0 ..< 200 do if px := raster.pixel(&c, x, y); px.r > 200 && px.g < 100 do return true
		return false
	}
	testing.expect(t, red(ui))
	testing.expect_value(t, gler.computed_style(ui, p).padding[3], 10)
	testing.expect(t, strings.contains(tree_line(ui, "#p"), `placeholder="Say something"`))
	for a in gler.a11y_tree(ui, context.temp_allocator) do if a.node == p do testing.expect_value(t, a.name, "Say something")
	gler.focus(ui, p)
	gler.text_input(ui, "a")
	testing.expect(t, !red(ui))
	testing.expect_value(t, gler.computed_style(ui, p).padding[3], 0)
	gler.key_down(ui, .Backspace)
	testing.expect(t, red(ui))
	gler.set_preedit(ui, "x")
	testing.expect(t, !red(ui))
}

// Lines that do not wrap scroll sideways in a textarea: with the caret, the
// wheel and `scroll_to`.
@(test)
unwrapped_lines_scroll_sideways :: proc(t: ^testing.T) {
	ui := new_ui("textarea { white-space: pre; width: 100px; height: 60px; padding: 0; border: none; line-height: 20px } #rtl { direction: rtl }")
	defer gler.destroy(ui)
	LONG :: "short\nmmmmmmmmmmmmmmmmmmmmmmmmmmmmmm\nshort"
	HEBREW :: "short\n\u05D0\u05D1\u05D2\u05D3\u05D4\u05D5\u05D6\u05D7\u05D8\u05D0\u05D1\u05D2\u05D3\u05D4\u05D5\u05D6\u05D7\u05D8\u05D0\u05D1\u05D2\u05D3\u05D4\u05D5\u05D6\u05D7\u05D8\u05D0\u05D1\u05D2\u05D3\u05D4\u05D5\u05D6\u05D7\u05D8"
	gler.mount(ui, gler.col(children = {gler.textarea(LONG, id = "code"), gler.textarea(HEBREW, id = "rtl")}))
	for id in ([]string{"code", "rtl"}) {
		code := gler.find(ui, id)
		gler.focus(ui, code)
		gler.set_selection(ui, code, 6, 6)
		gler.key_down(ui, .End)
		gler.update(ui)
		at, _ := gler.ime_area(ui)
		x := at[0] + at[4]
		testing.expectf(t, x >= 0 && x < 100, "%s: the caret at %d", id, x)
		end := gler.scroll_offset(ui, code).x
		testing.expect(t, end > 100)
		testing.expect_value(t, end, gler.scroll_range(ui, code).x)
		gler.key_down(ui, .Home)
		gler.update(ui)
		testing.expect_value(t, gler.scroll_offset(ui, code).x, 0)
	}
	code := gler.find(ui, "code")
	r := gler.rect(ui, code)
	gler.pointer_wheel(ui, {r.x + 5, r.y + 5}, {30, 0})
	gler.update(ui)
	testing.expect_value(t, gler.scroll_offset(ui, code).x, 30)
	gler.scroll_to(ui, code, {50, 0})
	testing.expect_value(t, gler.scroll_offset(ui, code).x, 50)
	testing.expect(t, gler.text_offset_at(ui, code, {r.x + 1, r.y + 30}) > 7)
}

// Text selected last is pasted with the middle button where it is pressed (the
// primary selection of X11 and Wayland); a password is never selected so.
@(test)
middle_button_pastes_the_selection :: proc(t: ^testing.T) {
	when ODIN_OS != .Linux do return
	ui := new_ui("input, #text { width: 200px }")
	defer gler.destroy(ui)
	text, field, secret: gler.Node
	gler.mount(ui, gler.col(children = {
		gler.text("some words", id = "text", ref = &text),
		gler.input("ab", ref = &field),
		gler.input("hidden", password = true, ref = &secret),
	}))
	middle :: proc(ui: ^gler.UI, node: gler.Node) {
		gler.update(ui)
		r := gler.rect(ui, node)
		p := [2]f32{r.x + r.w - 2, r.y + r.h / 2}
		gler.pointer_down(ui, p, .Middle)
		gler.pointer_up(ui, p, .Middle)
	}
	r: gler.Rect
	gler.update(ui)
	r = gler.rect(ui, text)
	gler.pointer_down(ui, {r.x + 2, r.y + r.h / 2}, clicks = 2)
	gler.pointer_up(ui, {r.x + 2, r.y + r.h / 2})
	gler.set_clipboard(ui, "copied")
	middle(ui, field)
	testing.expect_value(t, gler.get_text(ui, field), "absome")
	_, caret := gler.selection(ui, field)
	testing.expect_value(t, caret, 6)
	gler.focus(ui, secret)
	gler.key_down(ui, .A, {gler.PRIMARY_MOD})
	middle(ui, field)
	testing.expect_value(t, gler.get_text(ui, field), "absomesome")
	gler.key_down(ui, .A, {gler.PRIMARY_MOD})
	middle(ui, field)
	testing.expect_value(t, gler.get_text(ui, field), "absomesomeabsomesome")
	for ev in gler.poll(ui) do testing.expect(t, ev.kind != .Aux_Click)
}

// A right press on a field opens Gler's menu for it once the app handled the
// event, unless it opened one of its own or refused it. Its choices are the
// editing keys.
@(test)
right_press_opens_the_fields_menu :: proc(t: ^testing.T) {
	ui := new_ui()
	defer gler.destroy(ui)
	field, own: gler.Node
	gler.mount(ui, gler.col(children = {gler.input("some words", ref = &field), gler.menu({gler.menu_item("Own", Msg.Inc)}, ref = &own)}))
	gler.set_clipboard(ui, "x")
	menu :: proc(ui: ^gler.UI) -> string {
		found, _ := gler.find_all(ui, "#window-edit menu-item")
		out := make([dynamic]string, context.temp_allocator)
		for n in found do append(&out, gler.get_text(ui, n))
		return strings.join(out[:], ",", context.temp_allocator)
	}
	turn :: proc(ui: ^gler.UI) { // what the app does between two waits
		gler.post(ui, Msg.Inc)
		gler.wait(ui)
	}
	press :: proc(ui: ^gler.UI, field: gler.Node) {
		gler.click(ui, field, .Right)
		turn(ui)
	}
	press(ui, field)
	testing.expect_value(t, menu(ui), "") // the app has the event now
	turn(ui)
	testing.expect_value(t, menu(ui), "Paste,Select all")
	f, _ := gler.focused(ui)
	testing.expect_value(t, f, field) // the selection stays in sight
	found, _ := gler.find_all(ui, "#window-edit menu-item:last-child")
	gler.click(ui, found[0])
	anchor, caret := gler.selection(ui, field)
	testing.expect_value(t, [2]int{anchor, caret}, [2]int{0, 10})
	testing.expect_value(t, menu(ui), "")

	press(ui, field)
	gler.refuse_edit_menu(ui)
	turn(ui)
	testing.expect_value(t, menu(ui), "")
	press(ui, field)
	gler.open_popover_at(ui, own, {5, 5})
	turn(ui)
	testing.expect_value(t, menu(ui), "")
	gler.close_popover(ui, own)

	// With the keyboard: the focus goes into it and back.
	gler.focus(ui, field)
	gler.set_selection(ui, field, 0, 4)
	gler.key_down(ui, .F10, {.Shift})
	turn(ui)
	turn(ui)
	testing.expect_value(t, menu(ui), "Cut,Copy,Paste,Select all")
	gler.key_down(ui, .Down)
	gler.key_down(ui, .Enter)
	testing.expect_value(t, gler.get_text(ui, field), " words")
	f, _ = gler.focused(ui)
	testing.expect_value(t, f, field)
}

// The part of a composition the IME converts now is underlined thicker than
// the rest of it, in an input and in an editable paragraph.
@(test)
the_converted_clause_is_underlined_thicker :: proc(t: ^testing.T) {
	ui := new_ui("#root { background-color: white } input, #p { width: 200px; padding: 0; border: none; line-height: 30px; color: black; caret-color: transparent }")
	defer gler.destroy(ui)
	gler.mount(ui, gler.col(id = "root", children = {gler.input(id = "in"), gler.para(id = "p", editable = true)}))
	// The x of the composition's caret at byte `cursor`.
	caret_x :: proc(ui: ^gler.UI, cursor: int) -> f32 {
		gler.set_preedit(ui, "        ", cursor, {4, 8})
		gler.update(ui)
		area, _ := gler.ime_area(ui)
		return f32(area[0] + area[4])
	}
	// The rows with ink at column `x`: spaces are composed, so only the
	// underline paints there.
	rows :: proc(ui: ^gler.UI, node: gler.Node, x: f32) -> (n: int) {
		c := gler.render(ui)
		defer raster.destroy_canvas(&c)
		r := gler.rect(ui, node)
		for y in int(r.y) ..< int(r.y + r.h) do if raster.pixel(&c, int(x), y).r < 128 do n += 1
		return
	}
	for id in ([]string{"in", "p"}) {
		node := gler.find(ui, id)
		gler.focus(ui, node)
		x0, x1, x2 := caret_x(ui, 0), caret_x(ui, 4), caret_x(ui, 8)
		testing.expectf(t, x1 > x0 + 2 && x2 > x1 + 2, "%s: the spaces go from %v to %v to %v", id, x0, x1, x2)
		rest, clause := (x0 + x1) / 2, (x1 + x2) / 2
		testing.expectf(t, rows(ui, node, rest) == 1, "%s: %d rows under the rest", id, rows(ui, node, rest))
		testing.expectf(t, rows(ui, node, clause) == 2, "%s: %d rows under the clause", id, rows(ui, node, clause))
		gler.set_preedit(ui, "        ") // no clause
		testing.expectf(t, rows(ui, node, clause) == 1, "%s: %d rows without a clause", id, rows(ui, node, clause))
		gler.set_preedit(ui, "")
	}
}

// A field sized by its content follows its placeholder's style.
@(test)
placeholder_style_sizes_the_field :: proc(t: ^testing.T) {
	ui := new_ui("input { field-sizing: content; align-self: flex-start } .big::placeholder { font-size: 30px }")
	defer gler.destroy(ui)
	field: gler.Node
	gler.mount(ui, gler.col(children = {gler.input(placeholder = "Your name", ref = &field)}))
	gler.update(ui)
	was := gler.rect(ui, field).w
	gler.set_class(ui, field, "big", true)
	gler.update(ui)
	testing.expect(t, gler.rect(ui, field).w > was * 1.5)
	gler.set_class(ui, field, "big", false)
	gler.update(ui)
	testing.expect_value(t, gler.rect(ui, field).w, was)
}

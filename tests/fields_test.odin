package gler_tests

import "core:strings"
import "core:testing"
import "../gler"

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

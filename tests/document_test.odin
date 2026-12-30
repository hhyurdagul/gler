package gler_tests

import "core:fmt"
import "core:math/rand"
import "core:os"
import "core:strings"
import "core:testing"
import gler "../gler"

// Selections over several parts of a document.

@(private = "file")
Doc :: struct {
	ui:    ^gler.UI,
	box:   gler.Node,
	parts: [dynamic]gler.Node,
}

// A document with these parts: "|text" is a textarea, "" an empty paragraph, "--" no part.
@(private = "file")
doc_open :: proc(texts: ..string) -> (d: Doc) {
	d.ui = new_ui("textarea { height: 60px; padding: 0; border: none; } .gap { height: 30px; } #doc { gap: 4px; padding: 0 40px; } para, text { line-height: 20px; }")
	d.box = gler.mount(d.ui, gler.col(id = "doc"))
	d.parts = make([dynamic]gler.Node, context.temp_allocator)
	for s in texts do doc_add(&d, s)
	gler.update(d.ui)
	return
}

@(private = "file")
doc_add :: proc(d: ^Doc, s: string) {
	if s == "--" {
		gler.add(d.ui, d.box, gler.col(class = "gap"))
		return
	}
	row := gler.add(d.ui, d.box, gler.row())
	part := gler.add(d.ui, row, gler.textarea(s[1:]) if strings.has_prefix(s, "|") else gler.para(editable = true, children = {gler.span(s)} if s != "" else nil))
	gler.set_document_part(d.ui, part, d.box)
	append(&d.parts, part)
}

@(private = "file")
text_of :: proc(d: ^Doc, k: int) -> string {
	return gler.get_text(d.ui, d.parts[k]) if gler.node_kind(d.ui, d.parts[k]) == .Textarea else gler.rich_text(d.ui, d.parts[k])
}

// "0:3-2:1" from part 0, byte 3 to part 2, byte 1; "0:3-0:3" for a caret.
@(private = "file")
shown :: proc(d: ^Doc) -> string {
	index :: proc(d: ^Doc, n: gler.Node) -> int {
		for p, k in d.parts do if p == n do return k
		return -1
	}
	if sel, ok := gler.document_selection(d.ui); ok do return fmt.tprintf("%d:%d-%d:%d", index(d, sel.anchor), sel.anchor_at, index(d, sel.caret), sel.caret_at)
	f, ok := gler.focused(d.ui)
	if !ok || index(d, f) < 0 do return "none"
	a, c := gler.selection(d.ui, f)
	return fmt.tprintf("%d:%d-%d:%d", index(d, f), a, index(d, f), c)
}

@(private = "file")
at :: proc(d: ^Doc, a, from, b, to: int) {
	gler.select_document(d.ui, {d.parts[a], d.parts[b], from, to})
	clear(&d.ui.events)
}

@(private = "file")
clear_doc_events :: proc(d: ^Doc) {
	for ev in d.ui.events do if ev.kind == .Replace do delete(ev.text, d.ui.allocator)
	clear(&d.ui.events)
}

@(private = "file")
key :: proc(d: ^Doc, k: gler.Key, mods: gler.Mods = {}) -> string {
	gler.key_down(d.ui, k, mods)
	return shown(d)
}

@(private = "file")
P :: gler.PRIMARY_MOD

@(test)
document_selects_by_keys :: proc(t: ^testing.T) {
	d := doc_open("one", "", "|two\nlines", "--", "three")
	defer gler.destroy(d.ui)
	at(&d, 0, 1, 0, 1)
	testing.expect_value(t, shown(&d), "0:1-0:1")
	for want in ([]string{"0:1-0:2", "0:1-0:3", "0:1-1:0", "0:1-2:0", "0:1-2:1"}) do testing.expect_value(t, key(&d, .Right, {.Shift}), want)
	f, _ := gler.focused(d.ui)
	testing.expect_value(t, f, d.parts[0]) // the focus stays where it began
	testing.expect_value(t, gler.selected_text(d.ui), "ne\n\nt")
	for want in ([]string{"0:1-2:0", "0:1-1:0", "0:1-0:3", "0:1-0:2", "0:1-0:1", "0:1-0:0", "0:1-0:0"}) do testing.expect_value(t, key(&d, .Left, {.Shift}), want)
	// Lines, over an empty part, into the textarea's lines, over what is no part.
	at(&d, 0, 1, 0, 1)
	for want in ([]string{"0:1-1:0", "0:1-2:1", "0:1-2:6", "0:1-3:1", "0:1-3:1"}) do testing.expect_value(t, key(&d, .Down, {.Shift}), want)
	for want in ([]string{"0:1-2:6", "0:1-2:1", "0:1-1:0", "0:1-0:1"}) do testing.expect_value(t, key(&d, .Up, {.Shift}), want)
	// Its ends, and words; upwards from the end.
	at(&d, 3, 2, 3, 2)
	testing.expect_value(t, key(&d, .Home, {P, .Shift}), "3:2-0:0")
	testing.expect_value(t, key(&d, .End, {P, .Shift}), "3:2-3:5")
	at(&d, 3, 0, 3, 0)
	testing.expect_value(t, key(&d, .Left, {.Shift}), "3:0-2:9")
	when ODIN_OS != .Darwin {
		testing.expect_value(t, key(&d, .Left, {P, .Shift}), "3:0-2:4")
		testing.expect_value(t, key(&d, .Left, {P, .Shift}), "3:0-2:3")
		testing.expect_value(t, key(&d, .Left, {P, .Shift}), "3:0-2:0")
		testing.expect_value(t, key(&d, .Left, {P, .Shift}), "3:0-1:0")
	}
	// Without Shift it collapses: to its start, its end.
	at(&d, 3, 2, 0, 1)
	testing.expect_value(t, key(&d, .Left), "0:1-0:1")
	at(&d, 3, 2, 0, 1)
	testing.expect_value(t, key(&d, .Right), "3:2-3:2")
	at(&d, 0, 1, 2, 1)
	testing.expect_value(t, key(&d, .Down), "2:5-2:5")
	at(&d, 0, 1, 2, 5)
	testing.expect_value(t, key(&d, .Home, {P}), "0:0-0:0")
	testing.expect_value(t, key(&d, .End, {P}), "3:5-3:5")
}

// What changes a document over its parts is the app's: typing as a Replace event, the rest
// as keys; copying is done.
@(test)
document_edits_are_the_apps :: proc(t: ^testing.T) {
	d := doc_open("one", "two", "three")
	defer gler.destroy(d.ui)
	at(&d, 2, 2, 0, 1)
	gler.text_input(d.ui, "x")
	gler.text_input(d.ui, "y")
	events := gler.poll(d.ui)
	if testing.expect_value(t, len(events), 1) {
		ev := events[0]
		testing.expect_value(t, ev.kind, gler.Event_Kind.Replace)
		testing.expect_value(t, ev.text, "xy") // what came before the app looked
		testing.expect_value(t, ev.selection, gler.Document_Selection{d.parts[2], d.parts[0], 2, 1})
	}
	for want, k in ([]string{"one", "two", "three"}) do testing.expect_value(t, text_of(&d, k), want)
	keys :: proc(d: ^Doc, k: gler.Key, mods: gler.Mods = {}) -> (n: int) {
		gler.key_down(d.ui, k, mods)
		for ev in gler.poll(d.ui) do if ev.kind == .Key && ev.key == k && ev.mods == mods && ev.node == d.parts[2] do n += 1
		return
	}
	testing.expect_value(t, keys(&d, .Backspace), 1)
	testing.expect_value(t, keys(&d, .Delete), 1)
	testing.expect_value(t, keys(&d, .Enter), 1)
	testing.expect_value(t, keys(&d, .Tab), 1)
	testing.expect_value(t, keys(&d, .V, {P}), 1)
	testing.expect_value(t, keys(&d, .Z, {P}), 1)
	testing.expect_value(t, keys(&d, .A, {P}), 1)
	testing.expect_value(t, keys(&d, .B, {P}), 1)
	gler.set_clipboard(d.ui, "")
	testing.expect_value(t, keys(&d, .C, {P}), 1)
	testing.expect_value(t, gler.clipboard(d.ui), "ne\ntwo\nth")
	gler.set_clipboard(d.ui, "")
	testing.expect_value(t, keys(&d, .X, {P}), 1)
	testing.expect_value(t, gler.clipboard(d.ui), "ne\ntwo\nth")
	testing.expect_value(t, shown(&d), "2:2-0:1")

	// A composition begins at its start, and goes on while the app joins the rest to it.
	clear_doc_events(&d)
	gler.set_preedit(d.ui, "ni")
	events = gler.poll(d.ui)
	n := 0
	for ev in events do if ev.kind == .Replace {
		n += 1
		testing.expect_value(t, ev.text, "")
		testing.expect_value(t, ev.selection, gler.Document_Selection{d.parts[2], d.parts[0], 2, 1})
	}
	testing.expect_value(t, n, 1)
	clear_doc_events(&d)
	testing.expect_value(t, shown(&d), "0:1-0:1")
	gler.rich_replace(d.ui, d.parts[0], 1, 3, {{text = "ree"}})
	gler.set_selection(d.ui, d.parts[0], 1, 1)
	testing.expect_value(t, d.ui.preedit, "ni")
	gler.remove(d.ui, d.parts[1])
	gler.set_preedit(d.ui, "nihao")
	testing.expect_value(t, d.ui.preedit, "nihao")
	gler.set_preedit(d.ui, "")
	gler.text_input(d.ui, "你好")
	testing.expect_value(t, gler.rich_text(d.ui, d.parts[0]), "o你好ree")
}

@(test)
document_selects_by_mouse :: proc(t: ^testing.T) {
	d := doc_open("one two", "", "|a\nb", "--", "three", "four")
	defer gler.destroy(d.ui)
	ui := d.ui
	mid :: proc(d: ^Doc, k: int) -> [2]f32 {
		r := gler.rect(d.ui, d.parts[k])
		return {r.x + 1, r.y + 8}
	}
	selects :: proc(ui: ^gler.UI) -> (n: int) {
		for ev in gler.poll(ui) do if ev.kind == .Select do n += 1
		clear(&ui.events)
		return
	}
	gler.pointer_down(ui, mid(&d, 0))
	testing.expect_value(t, selects(ui), 0)
	gler.pointer_move(ui, mid(&d, 1))
	testing.expect_value(t, shown(&d), "0:0-1:0")
	testing.expect_value(t, selects(ui), 1)
	gler.pointer_move(ui, mid(&d, 3) + {500, 0}) // beside its text: its end
	testing.expect_value(t, shown(&d), "0:0-3:5")
	gap := gler.rect(ui, gler.children(ui, d.box)[3])
	gler.pointer_move(ui, {gap.x + 5, gap.y + 2}) // over what is no part: the nearest
	testing.expect_value(t, shown(&d), "0:0-2:3")
	gler.pointer_move(ui, {gap.x + 5, gap.y + gap.h - 2})
	testing.expect_value(t, shown(&d), "0:0-3:0")
	gler.pointer_move(ui, {5, 5000})
	testing.expect_value(t, shown(&d), "0:0-4:4")
	testing.expect_value(t, selects(ui), 1)
	gler.pointer_move(ui, mid(&d, 0) + {500, 0}) // back in its own
	testing.expect_value(t, shown(&d), "0:0-0:7")
	testing.expect_value(t, selects(ui), 1)
	gler.pointer_up(ui, mid(&d, 0) + {500, 0})
	// With Shift a press takes it there, above and below.
	gler.pointer_down(ui, mid(&d, 3))
	gler.pointer_up(ui, mid(&d, 3))
	gler.pointer_down(ui, mid(&d, 0), mods = {.Shift})
	gler.pointer_up(ui, mid(&d, 0), mods = {.Shift})
	testing.expect_value(t, shown(&d), "3:0-0:0")
	gler.pointer_down(ui, mid(&d, 4) + {200, 0}, mods = {.Shift})
	gler.pointer_up(ui, mid(&d, 4) + {200, 0}, mods = {.Shift})
	testing.expect_value(t, shown(&d), "3:0-4:4")
	// The right button on it leaves it, elsewhere it places the caret.
	gler.pointer_down(ui, mid(&d, 4), .Right)
	testing.expect_value(t, shown(&d), "3:0-4:4")
	gler.pointer_down(ui, mid(&d, 0), .Right)
	testing.expect_value(t, shown(&d), "0:0-0:0")
	// By words, whole at both ends.
	gler.pointer_down(ui, mid(&d, 0) + {30, 0}, clicks = 1)
	gler.pointer_up(ui, mid(&d, 0) + {30, 0})
	gler.pointer_down(ui, mid(&d, 0) + {30, 0}, clicks = 2)
	gler.pointer_move(ui, mid(&d, 3))
	testing.expect(t, strings.has_suffix(shown(&d), "-3:5"), shown(&d))
	gler.pointer_up(ui, mid(&d, 3))
	// A press on a control leaves it for that, one on a field or nothing drops it.
	button := gler.mount(ui, gler.button("Bold", Doc_Msg.Bold))
	gler.click(ui, button)
	first, _ := gler.document_selection(ui)
	gler.focus(ui, first.anchor)
	testing.expect(t, strings.has_suffix(shown(&d), "-3:5"), shown(&d))
	testing.expect(t, strings.has_suffix(gler.selected_text(ui), "\nthree"), gler.selected_text(ui))
	field := gler.mount(ui, gler.input("x"))
	gler.focus(ui, field)
	testing.expect_value(t, shown(&d), "none")
}

@(private = "file")
Doc_Msg :: enum {
	Bold,
}

// Two documents stay apart; parts come and go; a command selects over them.
@(test)
document_parts_come_and_go :: proc(t: ^testing.T) {
	d := doc_open("one", "two", "three")
	defer gler.destroy(d.ui)
	ui := d.ui
	other := gler.mount(ui, gler.col())
	alien := gler.add(ui, other, gler.para(editable = true, children = {gler.span("alien")}))
	gler.set_document_part(ui, alien, other)
	gler.update(ui)
	at(&d, 0, 1, 2, 5)
	testing.expect_value(t, key(&d, .Right, {.Shift}), "0:1-2:5") // there is no more
	r := gler.rect(ui, d.parts[0])
	gler.pointer_down(ui, {r.x + 1, r.y + 5})
	a := gler.rect(ui, alien)
	gler.pointer_move(ui, {a.x + 5, a.y + 5})
	testing.expect_value(t, shown(&d), "0:0-2:5" if a.x + 5 > r.x + 60 else shown(&d))
	sel, ok := gler.document_selection(ui)
	testing.expect(t, ok && sel.caret == d.parts[2])
	gler.pointer_up(ui, {a.x + 5, a.y + 5})

	at(&d, 0, 1, 2, 2)
	gler.remove(ui, d.parts[1])
	gler.update(ui)
	testing.expect_value(t, gler.selected_text(ui), "ne\nth")
	doc_add(&d, "four")
	gler.update(ui)
	testing.expect_value(t, shown(&d), "0:1-2:2")
	at(&d, 3, 4, 0, 0)
	testing.expect_value(t, shown(&d), "3:4-0:0")
	gler.remove(ui, d.parts[3])
	gler.update(ui)
	testing.expect_value(t, shown(&d), "none")
}

// Whatever keys and presses come, each part holds the piece of the selection that is
// between its ends, and none outside.
@(test)
document_selection_holds :: proc(t: ^testing.T) {
	context.random_generator = rand.default_random_generator()
	for round in 0 ..< 60 {
		rand.reset(u64(round) + 1)
		TEXTS := []string{"", "a", "one two", "|x\ny", "|", "--", "a longer text that goes on and on, over a line or two of its box, as texts in documents do", "שלום a"}
		texts: [6]string
		for &s in texts do s = rand.choice(TEXTS)
		texts[0] = "first"
		d := doc_open(..texts[:])
		at(&d, 0, 0, 0, 0)
		for step in 0 ..< 60 {
			KEYS := []gler.Key{.Left, .Right, .Up, .Down, .Home, .End, .Page_Up, .Page_Down}
			switch rand.int_max(8) {
			case 0 ..= 4:
				mods := gler.Mods{.Shift} if rand.int_max(4) > 0 else {}
				if rand.int_max(3) == 0 do mods += {P}
				gler.key_down(d.ui, rand.choice(KEYS), mods)
			case 5:
				pos := [2]f32{rand.float32() * 700, rand.float32() * 400}
				gler.pointer_down(d.ui, pos, mods = {.Shift} if rand.int_max(2) == 0 else {}, clicks = 1 + rand.int_max(3))
				for _ in 0 ..< rand.int_max(4) do gler.pointer_move(d.ui, {rand.float32() * 700, rand.float32() * 400})
				gler.pointer_up(d.ui, pos)
			case 6:
				a, b := rand.int_max(len(d.parts)), rand.int_max(len(d.parts))
				at(&d, a, rand.int_max(9), b, rand.int_max(9))
			case 7: if rand.int_max(4) == 0 do doc_add(&d, rand.choice(TEXTS))
			}
			gler.poll(d.ui)
			gler.update(d.ui)
			sel, ok := gler.document_selection(d.ui)
			if !ok do continue
			first, last := -1, -1
			for p, k in d.parts {
				if p == sel.anchor do first = k
				if p == sel.caret do last = k
			}
			good := first >= 0 && last >= 0 && first != last
			f, _ := gler.focused(d.ui)
			good &&= f == sel.anchor
			for p, k in d.parts {
				a, c := gler.selection(d.ui, p)
				n := len(text_of(&d, k))
				lo, hi := min(first, last), max(first, last)
				want: [2]int
				switch {
				case k < lo || k > hi: want = {a, c} // (what it had as it lost the focus)
				case k == first:       want = {sel.anchor_at, n if last > first else 0}
				case k == last:        want = {0 if last > first else n, sel.caret_at}
				case:                  want = {0, n} if last > first else {n, 0}
				}
				good &&= want == {a, c} && (.Selected in d.ui.nodes[p.index].bits) == (k >= lo && k <= hi)
			}
			if !testing.expectf(t, good, "round %d step %d: %s", round, step, shown(&d)) do break
		}
		gler.destroy(d.ui)
		free_all(context.temp_allocator)
	}
}

@(private = "file")
events_of :: proc(d: ^Doc) -> string {
	out := make([dynamic]string, context.temp_allocator)
	for ev in d.ui.events {
		#partial switch ev.kind {
		case .Key:     append(&out, fmt.tprintf("Key %v", ev.command))
		case .Replace, .Drop: append(&out, fmt.tprintf("%v %q", ev.kind, ev.text))
		case:          append(&out, fmt.tprint(ev.kind))
		}
		if ev.kind == .Replace || ev.kind == .Drop do delete(ev.text, d.ui.allocator)
	}
	clear(&d.ui.events)
	return strings.join(out[:], ", ", context.temp_allocator)
}

@(private = "file")
spot :: proc(d: ^Doc, k: int, dx: f32) -> [2]f32 {
	r := gler.rect(d.ui, d.parts[k])
	return {r.x + clamp(dx, 0, max(r.w - 1, 0)), r.y + 8}
}

// What edits one part of a selection by itself ends it, or is the app's: nothing typed
// after goes over parts the user no longer sees selected.
@(test)
document_edits_in_a_part_end_the_selection :: proc(t: ^testing.T) {
	for first in ([]string{"one", "|one"}) {
		d := doc_open(first, "|two", "three")
		defer gler.destroy(d.ui)
		ui := d.ui
		at(&d, 0, 0, 2, 2)
		gler.pointer_drop(ui, spot(&d, 0, 60), nil, "!")
		testing.expect_value(t, shown(&d), "0:3-0:4")
		testing.expect_value(t, text_of(&d, 0), "one!")
		at(&d, 0, 1, 2, 2)
		gler.a11y_set_text(ui, d.parts[0], "o")
		testing.expect_value(t, shown(&d), "0:1-0:1")
		gler.update(ui) // (what was dropped is no longer selected: that is told)
		clear_doc_events(&d)
		gler.text_input(ui, "x")
		testing.expect_value(t, events_of(&d), "Change")
		// One between the ends stays selected, all of it.
		at(&d, 0, 1, 2, 2)
		gler.a11y_set_text(ui, d.parts[1], "two more")
		gler.update(ui)
		testing.expect_value(t, gler.selected_text(ui), "x\ntwo more\nth")
		clear_doc_events(&d)
	}
	ui := gler.create({size = {300, 200}, quiet = true, ignore_args = true, no_window = true, commands = "select #a 1 #b 1\nfill #a hello\ntype !\nselection", commands_name = "doc.txt"})
	defer gler.destroy(ui)
	box := gler.mount(ui, gler.col())
	for s, k in ([]string{"one", "two"}) do gler.set_document_part(ui, gler.add(ui, box, gler.textarea(s, id = "a" if k == 0 else "b")), box)
	for gler.wait(ui) {}
	testing.expect_value(t, gler.run_failure(ui), "")
	testing.expect_value(t, gler.get_text(ui, gler.find(ui, "a")), "hello!")
	testing.expect_value(t, gler.get_text(ui, gler.find(ui, "b")), "two")
}

// Several lines dropped on a paragraph are the app's, as pasted ones are.
@(test)
document_takes_dropped_lines :: proc(t: ^testing.T) {
	d := doc_open("one", "two", "|three")
	defer gler.destroy(d.ui)
	gler.pointer_drop(d.ui, spot(&d, 1, 60), nil, "a\nb")
	testing.expect_value(t, events_of(&d), `Focus, Drop "a\nb"`)
	testing.expect_value(t, text_of(&d, 1), "two")
	testing.expect_value(t, shown(&d), "1:3-1:3") // where it fell
	gler.pointer_drop(d.ui, spot(&d, 2, 200), nil, "a\nb")
	testing.expect_value(t, text_of(&d, 2), "threea\nb")
}

// A composition over a selection that was made upwards, in a browser (which tells where it
// begins), and one that begins in a textarea, go on while the app joins the rest.
@(test)
document_composes_over_a_selection :: proc(t: ^testing.T) {
	for first in ([]string{"one", "|one"}) do for up in ([]bool{false, true}) {
		d := doc_open(first, "two", "|three")
		defer gler.destroy(d.ui)
		ui := d.ui
		if up do at(&d, 2, 2, 0, 1)
		else do at(&d, 0, 1, 2, 2)
		gler.begin_composition(ui)
		gler.set_preedit(ui, "n")
		testing.expect_value(t, shown(&d), "0:1-0:1")
		if first == "one" do gler.rich_replace(ui, d.parts[0], 1, 3, {{text = "ree"}})
		else do gler.replace_text(ui, d.parts[0], 1, 3, "ree")
		gler.focus(ui, d.parts[0])
		gler.set_selection(ui, d.parts[0], 1, 1)
		testing.expect_value(t, ui.preedit, "n")
		gler.set_preedit(ui, "ni")
		testing.expect_value(t, ui.preedit, "ni")
		testing.expect(t, gler.commit_composition(ui, "你"))
		testing.expect_value(t, text_of(&d, 0), "o你ree")
		clear_doc_events(&d)
	}
}

// A phone's keyboard deletes in the browser's textarea, which has the text of one part.
@(test)
document_edits_by_the_browsers_textarea :: proc(t: ^testing.T) {
	d := doc_open("one", "two", "three")
	defer gler.destroy(d.ui)
	at(&d, 0, 1, 2, 2)
	gler.textarea_changed(d.ui, d.parts[0], "o", 1)
	testing.expect_value(t, events_of(&d), "Key Delete_Left")
	at(&d, 0, 3, 2, 2) // (nothing of it in the first)
	gler.textarea_changed(d.ui, d.parts[0], "on", 2)
	testing.expect_value(t, events_of(&d), "Key Delete_Left")
	testing.expect_value(t, shown(&d), "0:3-2:2")
	gler.textarea_changed(d.ui, d.parts[0], "one!", 4)
	testing.expect_value(t, events_of(&d), `Replace "!"`)
	testing.expect_value(t, text_of(&d, 0), "one")
	at(&d, 0, 1, 0, 1)
	gler.textarea_changed(d.ui, d.parts[0], "o", 1)
	testing.expect_value(t, text_of(&d, 0), "o")
}

@(test)
document_copies_whole_lines_and_no_password :: proc(t: ^testing.T) {
	d := doc_open("one", "", "", "three")
	defer gler.destroy(d.ui)
	at(&d, 0, 1, 3, 2)
	testing.expect_value(t, gler.selected_text(d.ui), "ne\n\n\nth")
	at(&d, 0, 1, 1, 0)
	testing.expect_value(t, gler.selected_text(d.ui), "ne\n")
	secret := gler.add(d.ui, d.box, gler.input("secret", password = true))
	last := gler.add(d.ui, d.box, gler.textarea("four"))
	gler.set_document_part(d.ui, secret, d.box)
	gler.set_document_part(d.ui, last, d.box)
	gler.select_document(d.ui, {d.parts[3], last, 0, 4})
	gler.key_down(d.ui, .C, {P})
	testing.expect_value(t, gler.clipboard(d.ui), "three\nfour")
}

// The menu of a field over a selection of several: from any part of it, for all of it.
@(test)
document_menu :: proc(t: ^testing.T) {
	d := doc_open("one one", "two", "", "three")
	defer gler.destroy(d.ui)
	ui := d.ui
	gler.add_stylesheet(ui, "wide.css", "text { width: 100px; height: 20px; }") // (the empty one can be pressed)
	gler.update(ui)
	menu :: proc(ui: ^gler.UI) -> string {
		found, _ := gler.find_all(ui, "#window-edit menu-item")
		out := make([dynamic]string, context.temp_allocator)
		for n in found do append(&out, gler.get_text(ui, n))
		return strings.join(out[:], ",", context.temp_allocator)
	}
	turns :: proc(ui: ^gler.UI) {
		for _ in 0 ..< 2 {
			gler.post(ui, Doc_Msg.Bold)
			gler.wait(ui)
		}
	}
	for from in ([]int{0, 7}) do for k in 0 ..< 4 { // (from 7 the part it began in holds none of it)
		at(&d, 0, from, 3, 2)
		gler.pointer_down(ui, spot(&d, k, 5 if from == 0 || k > 0 else 60), .Right)
		turns(ui)
		testing.expect_value(t, menu(ui), "Cut,Copy,Select all")
		testing.expect_value(t, shown(&d), fmt.tprintf("0:%d-3:2", from))
		gler.key_down(ui, .Escape)
		turns(ui)
	}
	// A button has the focus: the keys go back to the document.
	button := gler.mount(ui, gler.button("Bold", Doc_Msg.Bold))
	at(&d, 0, 0, 3, 2)
	gler.click(ui, button)
	gler.pointer_down(ui, spot(&d, 1, 5), .Right)
	f, _ := gler.focused(ui)
	testing.expect_value(t, f, d.parts[0])
	turns(ui)
	testing.expect_value(t, menu(ui), "Cut,Copy,Select all")
	gler.key_down(ui, .Escape)
	turns(ui)

	// A finger's Select all goes on to the document's: the menu comes once the app selected it.
	p := spot(&d, 0, 5)
	gler.touch_down(ui, p)
	gler.step_clock(ui, 600)
	gler.update(ui)
	gler.touch_up(ui, p)
	for want in ([]string{"0:0-0:7", "3:5-0:0"}) {
		items, _ := gler.find_all(ui, "#window-edit menu-item:last-child")
		if !testing.expect(t, len(items) == 1) do break
		gler.click(ui, items[0])
		gler.post(ui, Doc_Msg.Bold)
		gler.wait(ui)
		for ev in gler.poll(ui) do if ev.command == .Select_All do gler.select_document(ui, {d.parts[3], d.parts[0], 5, 0})
		turns(ui)
		testing.expect_value(t, shown(&d), want)
		testing.expect_value(t, menu(ui), "Cut,Copy,Select all")
	}
}

// A drag out of a textarea scrolls what the document is in.
@(test)
document_drag_scrolls_from_a_textarea :: proc(t: ^testing.T) {
	ui := new_ui("textarea { height: 30px; } text { line-height: 20px; } #scroll { height: 100px; overflow-y: auto; }")
	defer gler.destroy(ui)
	scroll := gler.mount(ui, gler.col(id = "scroll"))
	first := gler.add(ui, scroll, gler.textarea("one"))
	gler.set_document_part(ui, first, scroll)
	for k in 0 ..< 30 do gler.set_document_part(ui, gler.add(ui, scroll, gler.para(editable = true, children = {gler.span(fmt.tprint(k))})), scroll)
	gler.update(ui)
	gler.pointer_down(ui, {10, 10})
	for k in 0 ..< 10 do gler.pointer_move(ui, {15, 140 + f32(k % 2)})
	testing.expect(t, gler.scroll_offset(ui, scroll).y > 60, fmt.tprint(gler.scroll_offset(ui, scroll)))
}

// The part it ends in shows that end.
@(test)
document_selection_scrolls_a_textarea :: proc(t: ^testing.T) {
	d := doc_open("one", "|1\n2\n3\n4\n5\n6\n7\n8\n9")
	defer gler.destroy(d.ui)
	at(&d, 0, 0, 0, 0)
	for _ in 0 ..< 8 do key(&d, .Down, {.Shift})
	gler.update(d.ui)
	testing.expect_value(t, shown(&d), "0:0-1:14")
	testing.expect(t, gler.scroll_offset(d.ui, d.parts[1]).y > 40)
}

// So does an input, and its start again once the selection is gone.
@(test)
document_selection_scrolls_an_input :: proc(t: ^testing.T) {
	for rtl in ([]bool{false, true}) {
		d := doc_open("one")
		defer gler.destroy(d.ui)
		gler.add_stylesheet(d.ui, "input.css", "input { width: 100px; padding: 0; border: none } .rtl { direction: rtl }")
		text := "שלום עולם שלום עולם שלום עולם שלום" if rtl else "People of the whole wide world"
		last := gler.add(d.ui, d.box, gler.input(text, class = "rtl" if rtl else ""))
		gler.set_document_part(d.ui, last, d.box)
		append(&d.parts, last)
		gler.update(d.ui)
		r := gler.rect(d.ui, last)
		sides := [2][2]f32{{r.x + 1, r.y + r.h / 2}, {r.x + r.w - 1, r.y + r.h / 2}}
		if rtl do sides = {sides[1], sides[0]}
		at(&d, 0, 0, 1, len(text))
		gler.update(d.ui)
		testing.expect_value(t, gler.text_offset_at(d.ui, last, sides[1]), len(text))
		at(&d, 0, 0, 0, 0)
		gler.update(d.ui)
		testing.expect_value(t, gler.text_offset_at(d.ui, last, sides[0]), 0)
	}
}

// Styling what is selected leaves it selected, and tells the app nothing.
@(test)
document_styled_stays_selected :: proc(t: ^testing.T) {
	d := doc_open("one", "two", "three")
	defer gler.destroy(d.ui)
	at(&d, 2, 2, 0, 1)
	gler.rich_set_class(d.ui, d.parts[0], 1, 3, "b", true)
	gler.rich_set_class(d.ui, d.parts[1], 0, 3, "b", true)
	gler.rich_set_class(d.ui, d.parts[2], 0, 2, "b", true)
	gler.update(d.ui)
	testing.expect_value(t, shown(&d), "2:2-0:1")
	testing.expect_value(t, gler.selected_text(d.ui), "ne\ntwo\nth")
	testing.expect_value(t, events_of(&d), "")
	testing.expect(t, gler.rich_has_class(d.ui, d.parts[2], 0, 2, "b"))
	// Nor does a node that comes and is no part of it.
	doc_add(&d, "--")
	gler.update(d.ui)
	testing.expect_value(t, events_of(&d), "")
}

// Parts that are none any more, or that cannot be selected in.
@(test)
document_parts_that_go :: proc(t: ^testing.T) {
	d := doc_open("one", "two", "three")
	defer gler.destroy(d.ui)
	ui := d.ui
	at(&d, 0, 1, 2, 2)
	gler.set_disabled(ui, d.parts[2], true)
	gler.update(ui)
	testing.expect_value(t, shown(&d), "0:1-0:1")
	testing.expect_value(t, events_of(&d), "Select")
	testing.expect(t, !gler.select_document(ui, {d.parts[0], d.parts[2], 0, 1}))
	testing.expect(t, !gler.select_document(ui, {d.parts[2], d.parts[2], 0, 1}))
	testing.expect_value(t, shown(&d), "0:1-0:1")
	gler.set_disabled(ui, d.parts[2], false)
	testing.expect(t, gler.select_document(ui, {d.parts[0], d.parts[2], 1, 2}))
	gler.set_disabled(ui, d.parts[1], true)
	gler.update(ui)
	testing.expect_value(t, gler.selected_text(ui), "ne\nth")
	gler.set_disabled(ui, d.parts[1], false)
	gler.update(ui)
	testing.expect_value(t, gler.selected_text(ui), "ne\ntwo\nth")
	clear_doc_events(&d)

	gler.set_editable(ui, d.parts[2], false)
	testing.expect_value(t, shown(&d), "0:1-0:1")
	testing.expect_value(t, key(&d, .End, {P}), "1:3-1:3")
	gler.set_document_part(ui, d.parts[2], {}) // (it is none)

	at(&d, 0, 1, 1, 2)
	gler.remove(ui, d.parts[0])
	testing.expect(t, strings.contains(events_of(&d), "Select"))
}

// Without Shift the arrows collapse the selection and go on from there: past the part's
// edge that is the app's, about the part the caret is in.
@(test)
document_collapses_and_goes_on :: proc(t: ^testing.T) {
	ui := new_ui("text { line-height: 20px; } #scroll { height: 100px; overflow-y: auto; }")
	d := Doc{ui = ui, box = gler.mount(ui, gler.col(id = "scroll")), parts = make([dynamic]gler.Node, context.temp_allocator)}
	defer gler.destroy(ui)
	for k in 0 ..< 20 do doc_add(&d, fmt.tprintf("part %d", k))
	gler.update(ui)
	at(&d, 0, 1, 1, 2)
	testing.expect_value(t, key(&d, .Down), "1:2-1:2")
	last := ui.events[len(ui.events) - 1]
	testing.expect_value(t, last.command, gler.Edit_Command.Down)
	testing.expect_value(t, last.node, d.parts[1])
	at(&d, 0, 1, 1, 2)
	key(&d, .Page_Down)
	gler.step_clock(ui, 1000)
	gler.update(ui)
	testing.expect(t, gler.scroll_offset(ui, d.box).y > 50)
	clear_doc_events(&d)
}

// The next part's line at the same place, in vertical text too.
@(test)
document_lines_keep_their_place :: proc(t: ^testing.T) {
	Case :: struct {mode: string, next: gler.Key}
	for c in ([]Case{{"horizontal-tb", .Down}, {"vertical-rl", .Left}, {"vertical-lr", .Right}, {"sideways-lr", .Right}}) {
		ui := new_ui(fmt.tprintf("#doc {{ writing-mode: %s; height: 200px; }} text {{ line-height: 20px; }}", c.mode))
		defer gler.destroy(ui)
		d := Doc{ui = ui, box = gler.mount(ui, gler.col(id = "doc")), parts = make([dynamic]gler.Node, context.temp_allocator)}
		for _ in 0 ..< 3 do doc_add(&d, "one one one")
		gler.update(ui)
		at(&d, 0, 5, 0, 5)
		testing.expect_value(t, key(&d, c.next, {.Shift}), "0:5-1:5")
		testing.expect_value(t, key(&d, c.next, {.Shift}), "0:5-2:5")
		clear_doc_events(&d)
	}
}

// The focus goes elsewhere while the button is held: the drag is over.
@(test)
document_drag_ends_with_the_focus :: proc(t: ^testing.T) {
	d := doc_open("one", "two", "three")
	defer gler.destroy(d.ui)
	gler.pointer_down(d.ui, spot(&d, 0, 5))
	gler.focus(d.ui, d.parts[2])
	gler.pointer_move(d.ui, spot(&d, 1, 20))
	_, ok := gler.document_selection(d.ui)
	testing.expect(t, !ok)
	gler.pointer_up(d.ui, spot(&d, 1, 20))
	clear_doc_events(&d)
}

// Each system's own keys come with what they do.
@(test)
document_keys_say_what_they_do :: proc(t: ^testing.T) {
	d := doc_open("one", "two", "three")
	defer gler.destroy(d.ui)
	Case :: struct {mac: bool, key: gler.Key, mods: gler.Mods, want: gler.Edit_Command}
	for c in ([]Case{
		{false, .Backspace, {.Shift}, .Delete_Left}, {false, .Backspace, {.Ctrl}, .Delete_Word_Left}, {false, .Delete, {.Shift}, .Cut},
		{false, .Insert, {.Shift}, .Paste}, {false, .Z, {P, .Shift}, .Redo}, {false, .Enter, {}, .None},
		{true, .Backspace, {.Alt}, .Delete_Word_Left}, {true, .Backspace, {P}, .Delete_To_Line_Start}, {true, .Delete, {.Shift}, .Delete_Right},
	}) {
		d.ui.edit_system = .Mac if c.mac else .Linux
		at(&d, 0, 1, 2, 2)
		gler.key_down(d.ui, c.key, c.mods)
		if !testing.expect_value(t, len(d.ui.events), 1) do break
		testing.expect_value(t, d.ui.events[0].command, c.want)
		clear_doc_events(&d)
	}
}

// A drag from a textarea into others is recorded as the selection it made.
@(test)
document_drag_is_recorded :: proc(t: ^testing.T) {
	path := tmp_path("gler-record-document-%d.txt", os.get_pid())
	defer os.remove(path)
	d := doc_open("|one", "two")
	defer gler.destroy(d.ui)
	testing.expect_value(t, gler.start_recording(d.ui, path), "")
	gler.pointer_down(d.ui, spot(&d, 0, 1))
	gler.pointer_move(d.ui, spot(&d, 1, 60))
	gler.pointer_up(d.ui, spot(&d, 1, 60))
	gler.stop_recording(d.ui)
	data, _ := os.read_entire_file(path, context.temp_allocator)
	testing.expectf(t, strings.contains(string(data), `select "#doc/row[0]/textarea[0]" 0 "#doc/row[1]/text[0]" 3`), "%s", string(data))
	clear_doc_events(&d)
}

// A selection within a part is told, too, once however it came, and its end; and where it stands is
// known, on its line and through a transform.
@(test)
document_tells_of_a_part :: proc(t: ^testing.T) {
	d := doc_open("one two", "three")
	defer gler.destroy(d.ui)
	ui := d.ui
	told :: proc(ui: ^gler.UI) -> (node: gler.Node, n: int) {
		gler.update(ui)
		for ev in gler.poll(ui) do if ev.kind == .Select do node, n = ev.node, n + 1
		clear(&ui.events)
		return
	}
	gler.focus(ui, d.parts[0])
	gler.set_selection(ui, d.parts[0], 2, 2)
	_, n := told(ui)
	testing.expect_value(t, n, 0)
	gler.key_down(ui, .Right, {.Shift})
	gler.key_down(ui, .Right, {.Shift})
	node: gler.Node
	node, n = told(ui)
	testing.expect(t, node == d.parts[0] && n == 1)
	_, n = told(ui)
	testing.expect_value(t, n, 0)
	gler.text_input(ui, "x") // (it goes)
	node, n = told(ui)
	testing.expect(t, node == d.parts[0] && n == 1)
	gler.set_selection(ui, d.parts[0], 0, 1)
	_, n = told(ui)
	gler.focus(ui, d.parts[1])
	node, n = told(ui)
	testing.expect(t, node == d.parts[0] && n == 1)

	gler.set_text(ui, d.parts[0], "a line\nand one")
	box := gler.rect(ui, d.parts[0])
	first, second := gler.text_offset_rect(ui, d.parts[0], 2), gler.text_offset_rect(ui, d.parts[0], 7)
	testing.expectf(t, first.x > box.x && first.y < second.y && second.x == gler.text_offset_rect(ui, d.parts[0], 0).x, "%v %v in %v", first, second, box)
	testing.expect_value(t, gler.text_offset_at(ui, d.parts[0], {first.x, first.y + 2}), 2)
	testing.expect_value(t, gler.text_offset_at(ui, d.parts[0], {second.x, second.y + 2}), 7)
	gler.add_stylesheet(ui, "t.css", ".moved { translate: 10px 20px; }")
	gler.set_class(ui, d.parts[0], "moved", true)
	moved := gler.text_offset_rect(ui, d.parts[0], 2)
	testing.expectf(t, abs(moved.x - first.x - 10) < 0.01 && abs(moved.y - first.y - 20) < 0.01, "%v from %v", moved, first)
}

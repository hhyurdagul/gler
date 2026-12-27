package gler_tests

import "core:fmt"
import "core:math/rand"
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
	testing.expect_value(t, gler.selected_text(d.ui), "ne\nt")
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

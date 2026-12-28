package gler_tests

import "core:fmt"
import "core:math/rand"
import "core:strings"
import "core:testing"
import "../gler"
import raster "../gler/raster"

// Documents of paragraphs with spans of many sizes, in every writing mode, and textareas,
// used at random. Under CHECKED each update's layout is compared with a whole one; here the
// tree is compared with one built afresh, what is painted with what a press there hits, and
// the text with what the edits should leave of it.

// More documents: -define:MIX_SEEDS=N.
@(private = "file")
SEEDS :: #config(MIX_SEEDS, 12)

@(private = "file")
CSS :: `
#doc { align-items: start; font-size: 14px; line-height: 20px; color: #000000; background: #ffffff; gap: 3px; padding: 4px }
.big { font-size: 30px; line-height: 38px } .tiny { font-size: 8px; line-height: 9px } .b { font-weight: 700 }
.code { background: #eeeeee; padding: 0 3px; border: 1px solid #00aa00 } .norm { font-size: 20px; line-height: normal } .flat { line-height: 4px }
.hid { visibility: hidden } .up { text-transform: uppercase }
.narrow { width: 90px } .wide { width: 280px } .rtl { direction: rtl } .center { text-align: center } .just { text-align: justify; width: 130px }
.vrl { writing-mode: vertical-rl; height: 90px } .vlr { writing-mode: vertical-lr; height: 90px } .slr { writing-mode: sideways-lr; height: 90px }
.srl { writing-mode: sideways-rl; height: 80px } .upr { text-orientation: upright } .pre { white-space: pre } .ind { text-indent: 17px }
.bef::before { content: "§ "; font-size: 25px; line-height: 31px } .pad { padding: 5px 9px 2px 3px }
text::selection, textarea::selection { background: #ff00ff; color: #ff00ff }
textarea { width: 150px; height: 70px; padding: 0; border: none; border-radius: 0 }
`
@(private = "file")
SPAN := []string{"big", "tiny", "b", "code", "norm", "flat", "hid", "up"}
@(private = "file")
PARA := []string{"narrow", "wide", "rtl", "center", "just", "vrl", "vlr", "slr", "srl", "upr", "pre", "ind", "bef", "pad"}

@(private = "file")
words :: proc(n: int, latin := false) -> string {
	WORDS := []string{"one ", "two", "a", "wide words ", "漢字", "\n", "\nq", "x y z ", "longerthanaline", " ", "שלום ", "אב"}
	b := strings.builder_make(context.temp_allocator)
	for _ in 0 ..< n do strings.write_string(&b, rand.choice(WORDS[:len(WORDS) - 2] if latin else WORDS))
	return strings.to_string(b)
}

// A document: each part a paragraph or a textarea.
@(private = "file")
Mix :: struct {
	ui:    ^gler.UI,
	box:   gler.Node,
	parts: [dynamic]gler.Node,
	latin: bool, // left-to-right text alone
}

@(private = "file")
is_area :: proc(m: ^Mix, k: int) -> bool {return gler.node_kind(m.ui, m.parts[k]) == .Textarea}

@(private = "file")
text_of :: proc(m: ^Mix, k: int) -> string {
	return gler.get_text(m.ui, m.parts[k]) if is_area(m, k) else gler.rich_text(m.ui, m.parts[k])
}

@(private = "file")
classes_of :: proc(ui: ^gler.UI, n: gler.Node) -> string {
	out := make([dynamic]string, context.temp_allocator)
	for c in PARA do if gler.has_class(ui, n, c) do append(&out, c)
	return strings.join(out[:], " ", context.temp_allocator)
}

@(private = "file")
random_at :: proc(s: string) -> int {
	at := rand.int_max(len(s) + 1)
	for at > 0 && at < len(s) && s[at] & 0xC0 == 0x80 do at -= 1
	return at
}

@(private = "file")
open :: proc(size: [2]f32, latin := false) -> (m: Mix) {
	m.ui = new_ui(CSS, size)
	m.box = gler.mount(m.ui, gler.col(id = "doc"))
	m.parts = make([dynamic]gler.Node, context.temp_allocator)
	m.latin = latin
	return
}

@(private = "file")
add_part :: proc(m: ^Mix, at: int, d: gler.Desc) {
	n := gler.insert_before(m.ui, m.parts[at], d) if at < len(m.parts) else gler.add(m.ui, m.box, d)
	gler.set_document_part(m.ui, n, m.box)
	inject_at(&m.parts, at, n)
}

@(private = "file")
drop_events :: proc(ui: ^gler.UI) {
	for ev in ui.events do if ev.kind == .Replace || ev.kind == .Drop do delete(ev.text, ui.allocator)
	clear(&ui.events)
}

// One random change or input; its name.
@(private = "file")
use :: proc(m: ^Mix) -> string {
	ui := m.ui
	k := rand.int_max(len(m.parts))
	p, text := m.parts[k], text_of(m, k)
	a, b := random_at(text), random_at(text)
	point :: proc() -> [2]f32 {return {rand.float32_range(0, 330), rand.float32_range(0, 700)}}
	switch rand.int_max(13) {
	case 0, 1:
		gler.focus(ui, p)
		gler.set_selection(ui, p, a, a)
		gler.text_input(ui, words(1, m.latin))
		return "type"
	case 2:
		if !is_area(m, k) do gler.rich_set_class(ui, p, min(a, b), max(a, b), rand.choice(SPAN), rand.int_max(3) > 0)
		return "style"
	case 3:
		c := rand.choice(PARA)
		if is_area(m, k) && c != "rtl" && c != "narrow" && c != "just" && c != "center" do return "nothing"
		gler.set_class(ui, p, c, !gler.has_class(ui, p, c))
		return "class"
	case 4:
		if is_area(m, k) do gler.replace_text(ui, p, a, b, words(2, m.latin))
		else do gler.rich_replace(ui, p, a, b, {{text = words(1, m.latin), class = rand.choice(SPAN)}, {text = words(1, m.latin)}})
		return "replace"
	case 5, 6:
		j := rand.int_max(len(m.parts))
		gler.select_document(ui, {p, m.parts[j], a, random_at(text_of(m, j))})
		return "select"
	case 7, 8:
		KEYS := []gler.Key{.Left, .Right, .Up, .Down, .Home, .End, .Backspace, .Delete, .Enter, .Page_Down, .Page_Up}
		MODS := []gler.Mods{{}, {.Shift}, {.Shift}, {gler.PRIMARY_MOD}, {gler.PRIMARY_MOD, .Shift}}
		gler.key_down(ui, rand.choice(KEYS), rand.choice(MODS))
		return "key"
	case 9:
		gler.pointer_down(ui, point(), clicks = 1 + rand.int_max(3))
		for _ in 0 ..< 3 do gler.pointer_move(ui, point())
		if rand.int_max(3) == 0 do gler.set_text(ui, p, "short")
		gler.pointer_move(ui, point())
		gler.pointer_up(ui, point())
		return "drag"
	case 10:
		gler.touch_down(ui, point())
		if rand.int_max(2) == 0 {
			gler.step_clock(ui, 700)
			gler.update(ui)
			gler.touch_move(ui, point())
		}
		gler.touch_up(ui, point())
		return "touch"
	case 11:
		gler.set_disabled(ui, p, rand.int_max(3) == 0)
		return "disable"
	case 12:
		gler.set_window_size(ui, {f32(200 + rand.int_max(200)), 900})
		return "size"
	}
	return ""
}

// Every part and span is where it is in a document built afresh.
@(private = "file")
as_afresh :: proc(t: ^testing.T, m: ^Mix, what: string) -> bool {
	ui := m.ui
	f := open(gler.window_size(ui))
	defer gler.destroy(f.ui)
	for p, k in m.parts {
		class := classes_of(ui, p)
		spans := make([dynamic]gler.Desc, context.temp_allocator)
		if !is_area(m, k) do for s in gler.rich_spans(ui, p) do append(&spans, gler.span(s.text, class = s.class))
		add_part(&f, k, gler.textarea(text_of(m, k), class = class) if is_area(m, k) else gler.para(editable = true, class = class, children = spans[:]))
		gler.set_disabled(f.ui, f.parts[k], gler.is_disabled(ui, p))
	}
	gler.update(f.ui)
	for p, k in m.parts {
		a, b := gler.rect(ui, p), gler.rect(f.ui, f.parts[k])
		if a != b do return testing.expectf(t, false, "%s: part %d (%s) at %v, afresh at %v", what, k, classes_of(ui, p), a, b)
		x, y := gler.children(ui, p), gler.children(f.ui, f.parts[k])
		if len(x) != len(y) do continue // (an empty span kept)
		for c, n in x do if ra, rb := gler.rect(ui, c), gler.rect(f.ui, y[n]); ra != rb do return testing.expectf(t, false, "%s: span %d of part %d (%s) at %v, afresh at %v", what, n, k, classes_of(ui, p), ra, rb)
	}
	return true
}

// The middle of the caret of `p`, which has the focus.
@(private = "file")
caret_point :: proc(ui: ^gler.UI, p: gler.Node) -> [2]f32 {
	a, _ := gler.ime_area(ui)
	if gler.computed_style(ui, p).writing_mode == .Horizontal_Tb do return {f32(a[0] + a[4]) + 0.5, f32(a[1]) + f32(a[3]) / 2}
	return {f32(a[0]) + f32(a[2]) / 2, f32(a[1]) + 0.5}
}

// A character selected alone is hit in the middle of where that paints, and so is the
// caret. False when it has none that can be tried or something is wrong.
@(private = "file")
hit_where_painted :: proc(t: ^testing.T, m: ^Mix, what: string) -> bool {
	pink :: proc(q: [4]u8) -> bool {return q.r >= 100 && q.g <= 10 && abs(int(q.r) - int(q.b)) <= 4} // (over black text's edges too)
	ui := m.ui
	k := rand.int_max(len(m.parts))
	p, text := m.parts[k], text_of(m, k)
	a := random_at(text)
	if a == len(text) || text[a] == '\n' || gler.is_disabled(ui, p) do return false
	b := a + 1
	for b < len(text) && text[b] & 0xC0 == 0x80 do b += 1
	gler.focus(ui, p)
	if ui.selected != {} do return false // (text of a disabled part stays selected beside it)
	gler.set_selection(ui, p, a, b)
	gler.update(ui)
	c := gler.render(ui)
	defer raster.destroy_canvas(&c)
	lo, hi := [2]int{max(int), max(int)}, [2]int{-1, -1}
	for y in 0 ..< c.h do for x in 0 ..< c.w do if pink(raster.pixel(&c, x, y)) {
		lo = {min(lo.x, x), min(lo.y, y)}
		hi = {max(hi.x, x), max(hi.y, y)}
	}
	if hi.x - lo.x < 2 || hi.y - lo.y < 2 do return false // out of the window, or a sliver
	mid := [2]f32{f32(lo.x + hi.x + 1) / 2, f32(lo.y + hi.y + 1) / 2}
	about := fmt.tprintf("%s: part %d (%s) %q %d-%d, painted at %v-%v", what, k, classes_of(ui, p), text, a, b, lo, hi)
	// (Where the direction turns two offsets share an edge.)
	straight := m.latin && !gler.has_class(ui, p, "rtl")
	if got := gler.text_offset_at(ui, p, mid); straight && got != a && got != b do return testing.expectf(t, false, "%s, is hit as offset %d", about, got)
	if n, hit := gler.node_at(ui, mid); hit && !is_area(m, k) && gler.node_kind(ui, n) == .Span {
		at := 0
		for s in gler.children(ui, p) {
			size := len(gler.get_text(ui, s))
			if s == n && !(a >= at && a < at + size) do return testing.expectf(t, false, "%s, hits the span of %d-%d", about, at, at + size)
			at += size
		}
	}
	gler.set_selection(ui, p, a, a)
	caret := caret_point(ui, p)
	// (Spaces past the line's end keep the caret at the box's edge.)
	if o := gler.text_offset_at(ui, p, caret); straight && text[a] != ' ' && o != a && o != b {
		gler.set_selection(ui, p, o, o)
		again := caret_point(ui, p)
		return testing.expectf(t, abs(again.x - caret.x) <= 2 && abs(again.y - caret.y) <= 2, "%s: the caret at %v, offset %d there is at %v", about, caret, o, again)
	}
	return true
}

@(test)
document_mix_lays_out_and_hits_as_it_paints :: proc(t: ^testing.T) {
	context.random_generator = rand.default_random_generator()
	tried := 0
	for seed in 0 ..< SEEDS {
		rand.reset(u64(seed) + 77)
		m := open({330, 900}, latin = seed % 3 != 0)
		for k in 0 ..< 6 {
			spans := make([]gler.Desc, 1 + rand.int_max(5), context.temp_allocator)
			for &s in spans do s = gler.span(words(1 + rand.int_max(4), m.latin), class = rand.choice(SPAN))
			add_part(&m, k, gler.textarea(words(6, m.latin)) if k == 2 else gler.para(editable = true, class = rand.choice(PARA), children = spans))
		}
		for n in 0 ..< 60 {
			what := fmt.tprintf("seed %d step %d, %s", seed, n, use(&m))
			gler.update(m.ui) // CHECKED: compared with a whole layout here
			drop_events(m.ui)
			if n % 6 != 5 do continue
			if !as_afresh(t, &m, what) do break
			for _ in 0 ..< 4 do if hit_where_painted(t, &m, what) do tried += 1
			drop_events(m.ui)
		}
		gler.destroy(m.ui)
		free_all(context.temp_allocator)
	}
	testing.expectf(t, tried > SEEDS * 10, "only %d characters could be tried", tried)
}

// ---- The document as one text

@(private = "file")
part_index :: proc(m: ^Mix, n: gler.Node) -> int {
	for p, k in m.parts do if p == n do return k
	return -1
}

@(private = "file")
whole_text :: proc(m: ^Mix) -> string {
	out := make([dynamic]string, context.temp_allocator)
	for _, k in m.parts do append(&out, text_of(m, k))
	return strings.join(out[:], "\n", context.temp_allocator)
}

// `s` in the place of the selection, as an app does it: the first part takes what is left
// of the last, and the others go.
@(private = "file")
put :: proc(m: ^Mix, sel: gler.Document_Selection, s: string) {
	i, j := part_index(m, sel.anchor), part_index(m, sel.caret)
	from, to := sel.anchor_at, sel.caret_at
	if i > j do i, j, from, to = j, i, to, from
	joined := strings.concatenate({s, text_of(m, j)[to:]}, context.temp_allocator)
	if is_area(m, i) do gler.replace_text(m.ui, m.parts[i], from, len(text_of(m, i)), joined)
	else do gler.rich_replace(m.ui, m.parts[i], from, len(text_of(m, i)), {{text = joined}} if joined != "" else nil)
	for k := j; k > i; k -= 1 {
		gler.remove(m.ui, m.parts[k])
		ordered_remove(&m.parts, k)
	}
	gler.focus(m.ui, m.parts[i])
	gler.set_selection(m.ui, m.parts[i], from + len(s), from + len(s))
}

// The app's answers to what was raised.
@(private = "file")
answer :: proc(m: ^Mix) {
	for len(m.ui.events) > 0 {
		ev := m.ui.events[0]
		ordered_remove(&m.ui.events, 0)
		#partial switch ev.kind {
		case .Replace:
			put(m, ev.selection, ev.text)
			delete(ev.text, m.ui.allocator)
		case .Key:
			sel, over := gler.document_selection(m.ui)
			#partial switch ev.command {
			case .Delete_Left, .Delete_Right, .Cut: if over do put(m, sel, "")
			}
		}
	}
}

// Whatever is typed, composed, deleted, cut or styled over a selection of several parts,
// the document is left with what a plain text would be.
@(test)
document_mix_edits_as_one_text :: proc(t: ^testing.T) {
	context.random_generator = rand.default_random_generator()
	rounds: for round in 0 ..< SEEDS * 4 {
		rand.reset(u64(round) + 5)
		m := open({330, 700})
		defer gler.destroy(m.ui)
		ui := m.ui
		for step in 0 ..< 25 {
			for len(m.parts) < 5 {
				s, _ := strings.replace_all(words(rand.int_max(4)), "\n", "", context.temp_allocator)
				add_part(&m, rand.int_max(len(m.parts) + 1), gler.textarea(s) if rand.int_max(3) == 0 else gler.para(editable = true, children = {gler.span(s, class = rand.choice(SPAN))} if s != "" else nil))
			}
			i, j := rand.int_max(len(m.parts)), rand.int_max(len(m.parts))
			x, y := random_at(text_of(&m, i)), random_at(text_of(&m, j))
			if !testing.expect(t, gler.select_document(ui, {m.parts[i], m.parts[j], x, y})) do break rounds
			before := whole_text(&m)
			lo, hi := x, y
			for k in 0 ..< i do lo += len(text_of(&m, k)) + 1
			for k in 0 ..< j do hi += len(text_of(&m, k)) + 1
			if lo > hi do lo, hi = hi, lo
			if lo == hi do continue
			typed, what := "", ""
			switch rand.int_max(5) {
			case 0:
				what, typed = "typing", "xy"
				gler.text_input(ui, "x")
				gler.text_input(ui, "y") // before the app looked
			case 1:
				what = "deleting"
				gler.key_down(ui, .Backspace if rand.int_max(2) == 0 else .Delete)
			case 2:
				what, typed = "composing", "你"
				gler.begin_composition(ui)
				for s in ([]string{"n", "ni"}) {
					gler.set_preedit(ui, s)
					answer(&m) // (what an event raised is handled before the next)
				}
				gler.commit_composition(ui, typed)
			case 3:
				what = "cutting"
				gler.key_down(ui, .X, {gler.PRIMARY_MOD})
				testing.expect_value(t, gler.clipboard(ui), before[lo:hi])
			case 4:
				what, typed = "styling, then typing", "z"
				if k := rand.int_max(len(m.parts)); !is_area(&m, k) do gler.rich_set_class(ui, m.parts[k], 0, len(text_of(&m, k)), "big", rand.int_max(2) == 0)
				testing.expect_value(t, gler.selected_text(ui), before[lo:hi])
				gler.text_input(ui, typed)
			}
			answer(&m)
			gler.update(ui)
			want := strings.concatenate({before[:lo], typed, before[hi:]}, context.temp_allocator)
			if got := whole_text(&m); !testing.expectf(t, got == want, "round %d step %d, %s over %d:%d-%d:%d of %q: %q, not %q", round, step, what, i, x, j, y, before, got, want) do break
		}
		answer(&m)
		drop_events(ui)
		free_all(context.temp_allocator)
	}
}

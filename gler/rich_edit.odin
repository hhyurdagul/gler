package gler

import "base:intrinsics"
import "core:strings"

// Editable paragraphs (rich text). A `para` made editable (`editable =
// true`, set_editable) is edited as a field is: it takes focus, a caret and
// a selection in its content (its spans' text in order, `rich_text`), the
// editing keys, typing, the IME, undo and redo, the clipboard and drops,
// and the `type`, `key` and `fill` commands. Its text is all in its spans
// (making it editable moves its own text into a first span without
// classes), each a style: a `span` with classes, or a `link`. Edits keep
// that structure minimal:
//
// - Typed text takes the style of the character before the caret, as in
//   browsers' contenteditable and word processors; at the paragraph's
//   start, the one after it. A link is not extended: typing at its edge
//   goes into the neighbouring span, or a new one with the link's classes.
//   Typing over a selection takes its first character's style. A style
//   set at a collapsed caret (`rich_set_class`) is what typing there takes
//   next, until the caret moves.
// - Deleting across spans cuts each; a span left empty is removed, and
//   neighbours of one style (classes, kind, a link's action, tooltip and
//   label; neither with an id) merge into the first of them.
// - Styling a range splits the spans at its ends: the part before keeps the
//   span's node (and its handle), the parts after are new spans.
//
// Spans with `display: none` hold no offsets and stay where they are.
// Edits by the user report Change events and are undo steps; the app's
// (`rich_replace`, `rich_set_class`, `rich_set_link`) report none, and are
// undo steps once the paragraph has had focus (a toolbar's button may have
// it now); `set_text` starts the history over. Enter reports
// Submit, Shift+Enter breaks the line; Backspace at the start, Delete at
// the end, and Up and Down past the first and last line reach the app as
// Key events (to join, split or leave paragraphs; more of them for one of
// several: set_document_part). Links in an editable paragraph are its text: no
// tab stops, and a click places the caret. It also reports the link's action, with
// the modifiers held: whether to follow it is the app's to say.

// A run of an editable paragraph's text in one style: what `rich_spans`
// gives and `rich_replace` takes.
Rich_Span :: struct {
	text:  string,
	class: string, // its classes, space-separated
	link:  Action, // a link's action (`button`'s kind: an enum value and data); none (`type` nil) for a plain span
}

// A span of an editable paragraph as the editing sees it: its text and
// style, the span it is (its node, kept; {} for a new one).
@(private)
Rich_Seg :: struct {
	text:    string,
	class:   string,
	kind:    Kind, // .Span or .Link
	action:  Action,
	tooltip: string,
	label:   string,
	node:    Node,
	shown:   bool, // displayed: display: none holds no offsets
}

// The style typing at a collapsed caret takes next (rich_set_class there):
// until the caret moves or an edit happens.
@(private)
Typing_Style :: struct {
	para:  Node,
	at:    i32,
	class: string, // owned
}

// What the last copy from a paragraph with spans put on the clipboard: its
// text, and its spans to paste with their styles while the clipboard still
// holds that text.
@(private)
Rich_Clip :: struct {
	text: string,
	segs: []Rich_Seg, // owned, as Undo_Step.spans
}

// Whether node `i` is an editable paragraph (set_editable).
@(private)
is_rich :: #force_inline proc(ui: ^UI, i: u32) -> bool {
	return len(ui.fields) > 0 && ui.nodes[i].kind == .Text && ui.fields[i].rich
}

// Whether node `i` edits as text when focused: an input, a textarea, an
// editable paragraph.
@(private)
is_editor :: #force_inline proc(ui: ^UI, i: u32) -> bool {
	return is_field(ui.nodes[i].kind) || is_rich(ui, i)
}

// Whether input, textarea or editable paragraph `i` holds nothing: its
// placeholder shows (while no composition does).
@(private)
is_blank :: proc(ui: ^UI, i: u32) -> bool {
	if ui.nodes[i].text != "" || !is_editor(ui, i) do return false
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do if span_shown(ui, c) && ui.nodes[c].text != "" do return false
	return true
}

// Makes text node (para) `node` editable, or static again; see the top of
// rich_edit.odin. Its own text moves into a first span without classes.
// CSS matches an editable one as :read-write. A paragraph made static
// while focused loses focus, and is no part of a document any more (set_document_part).
set_editable :: proc(ui: ^UI, node: Node, on: bool, loc := #caller_location) {
	i := index_of(ui, node, loc)
	assert(ui.nodes[i].kind == .Text, "gler: set_editable takes a text node (para)", loc)
	o := field_opts(ui, i)
	if o.rich == on do return
	if on && ui.nodes[i].text != "" {
		segs := rich_segs(ui, i)
		inject_at(&segs, 0, Rich_Seg{text = ui.nodes[i].text, kind = .Span, shown = true})
		rich_apply(ui, i, segs[:])
		delete(ui.nodes[i].text, ui.allocator)
		ui.nodes[i].text = ""
		ui.nodes[i].caret, ui.nodes[i].anchor = 0, 0
	}
	if !on {
		if in_document_selection(ui, i) do clear_text_selection(ui)
		o.document = {}
	}
	o.rich = on
	set_field_opts(ui, i, o)
	if !on && i == live(ui, ui.focused) do blur(ui)
	restyle_state(ui, i, {.Read_Only, .Read_Write})
	if node_ext(ui, i).placeholder != "" do restyle(ui, i) // its ::placeholder
	mark_layout(ui, i)
	ui.dirty += {.Paint}
}

// A text node's content: its own text, then its displayed spans' (an
// editable paragraph's text), allocated with `allocator`.
rich_text :: proc(ui: ^UI, node: Node, allocator := context.temp_allocator, loc := #caller_location) -> string {
	i := index_of(ui, node, loc)
	return strings.clone(content_text(ui, i), allocator)
}

// The runs of text node `node`'s content[from:to] (to -1: its end), each in
// its style: its spans' parts (its own text, if any, as a plain span),
// copied with `allocator`. What an app saves an editable paragraph as.
rich_spans :: proc(ui: ^UI, node: Node, from := 0, to := -1, allocator := context.temp_allocator, loc := #caller_location) -> []Rich_Span {
	i := index_of(ui, node, loc)
	segs := rich_segs(ui, i)
	if own := ui.nodes[i].text; own != "" do inject_at(&segs, 0, Rich_Seg{text = own, kind = .Span, shown = true})
	total := 0
	for s in segs do if s.shown do total += len(s.text)
	lo := clamp(from, 0, total)
	hi := total if to < 0 else clamp(to, lo, total)
	out := make([dynamic]Rich_Span, allocator)
	at := 0
	for s in segs {
		if !s.shown do continue
		a, b := max(lo, at), min(hi, at + len(s.text))
		if a < b do append(&out, Rich_Span{text = strings.clone(s.text[a - at:b - at], allocator), class = strings.clone(s.class, allocator), link = s.action if s.kind == .Link else {}})
		at += len(s.text)
	}
	return out[:]
}

// Replaces content[from:to] of editable paragraph `node` with `spans`, each
// in its style (no Change event: the app did it; an undo step once it has
// had focus). The caret and the selection stay on the text they are on;
// within the range they go after the spans. With no spans it deletes the
// range. (`replace_text` does this for an input or a textarea.)
rich_replace :: proc(ui: ^UI, node: Node, from, to: int, spans: []Rich_Span, loc := #caller_location) {
	i := rich_index(ui, node, loc)
	lo, hi := rich_range(ui, i, from, to)
	caret, anchor := int(ui.nodes[i].caret), int(ui.nodes[i].anchor)
	composed := composed_before(ui, i, lo)
	rich_edit(ui, i, lo, hi, "", spans, true, .Other, false)
	ui.nodes[i].caret, ui.nodes[i].anchor = edited_selection(caret, anchor, lo, hi, int(ui.nodes[i].caret))
	compose_on(ui, i, caret, composed)
}

// Adds class `class` to content[from:to] of editable paragraph `node`, or
// removes it, splitting spans at the range's ends (no Change event; an undo
// step once it has had focus). At a collapsed range, sets what typing there
// takes next instead (until the caret moves). A toolbar's bold button:
//
//	anchor, caret := gler.selection(ui, para)
//	lo, hi := min(caret, anchor), max(caret, anchor)
//	gler.rich_set_class(ui, para, lo, hi, "b", !gler.rich_has_class(ui, para, lo, hi, "b"))
rich_set_class :: proc(ui: ^UI, node: Node, from, to: int, class: string, on: bool, loc := #caller_location) {
	i := rich_index(ui, node, loc)
	lo, hi := rich_range(ui, i, from, to)
	if lo == hi {
		segs := rich_segs(ui, i)
		style := rich_caret_style(ui, i, segs[:], lo)
		next := with_class(style.class, class, on)
		typing_clear(ui)
		ui.typing = {handle(ui, i), i32(lo), strings.clone(next, ui.allocator)}
		return
	}
	change := Class_Change{class, on}
	rich_restyle(ui, i, lo, hi, proc(s: ^Rich_Seg, data: rawptr) {
		c := (^Class_Change)(data)
		s.class = with_class(s.class, c.class, c.on)
	}, &change)
}

@(private = "file")
Class_Change :: struct {
	class: string,
	on:    bool,
}

// Whether all of content[from:to] of editable paragraph `node` has class
// `class` (a span's text there, a link's too); at a collapsed range,
// whether what typing there takes has it.
rich_has_class :: proc(ui: ^UI, node: Node, from, to: int, class: string, loc := #caller_location) -> bool {
	i := rich_index(ui, node, loc)
	lo, hi := rich_range(ui, i, from, to)
	segs := rich_segs(ui, i)
	if lo == hi do return has_class_in(rich_caret_style(ui, i, segs[:], lo).class, class)
	at := 0
	for s in segs {
		if !s.shown do continue
		if at < hi && at + len(s.text) > lo && !has_class_in(s.class, class) do return false
		at += len(s.text)
	}
	return true
}

// Makes content[from:to] of editable paragraph `node` a link reporting
// `on_click` with `data` (as `link`), keeping its classes; an empty range
// does nothing. No Change event; an undo step once it has had focus.
rich_set_link :: proc(ui: ^UI, node: Node, from, to: int, on_click: $T, data := 0, loc := #caller_location) where intrinsics.type_is_enum(T) {
	i := rich_index(ui, node, loc)
	lo, hi := rich_range(ui, i, from, to)
	if lo == hi do return
	a := make_action(on_click, data)
	rich_restyle(ui, i, lo, hi, proc(s: ^Rich_Seg, data: rawptr) {
		s.kind, s.action = .Link, (^Action)(data)^
	}, &a)
}

// Makes the links in content[from:to] of editable paragraph `node` plain
// spans there, keeping their classes. No Change event; an undo step once
// it has had focus.
rich_clear_link :: proc(ui: ^UI, node: Node, from, to: int, loc := #caller_location) {
	i := rich_index(ui, node, loc)
	lo, hi := rich_range(ui, i, from, to)
	if lo == hi do return
	rich_restyle(ui, i, lo, hi, proc(s: ^Rich_Seg, _: rawptr) {
		s.kind, s.action = .Span, {}
	}, nil)
}

@(private = "file")
rich_index :: proc(ui: ^UI, node: Node, loc := #caller_location) -> u32 {
	i := index_of(ui, node, loc)
	assert(is_rich(ui, i), "gler: an editable paragraph (para with editable = true) only", loc)
	revealing := live(ui, ui.reveal) // for the update after the app's answer (reveal_caret), not this one
	ui.reveal = {}
	update(ui) // its spans' display: which hold offsets
	if revealing != 0 do reveal_caret(ui, revealing)
	return i
}

// `from`, `to` as a range of node `i`'s content, ordered, clamped and on
// rune boundaries.
@(private = "file")
rich_range :: proc(ui: ^UI, i: u32, from, to: int) -> (lo, hi: int) {
	text := content_text(ui, i)
	a := rune_start(text, clamp(from, 0, len(text)))
	b := rune_start(text, clamp(to, 0, len(text)))
	return min(a, b), max(a, b)
}

// Classes `classes` with `class` added or removed (temp-allocated).
@(private = "file")
with_class :: proc(classes, class: string, on: bool) -> string {
	b := strings.builder_make(context.temp_allocator)
	rest := classes
	for c in strings.fields_iterator(&rest) {
		if c == class do continue
		if strings.builder_len(b) > 0 do strings.write_byte(&b, ' ')
		strings.write_string(&b, c)
	}
	if on && class != "" {
		if strings.builder_len(b) > 0 do strings.write_byte(&b, ' ')
		strings.write_string(&b, class)
	}
	return strings.to_string(b)
}

@(private = "file")
has_class_in :: proc(classes, class: string) -> bool {
	rest := classes
	for c in strings.fields_iterator(&rest) do if c == class do return true
	return false
}

// Whether two class lists hold the same classes.
@(private = "file")
same_classes :: proc(a, b: string) -> bool {
	if a == b do return true
	n := 0
	rest := a
	for c in strings.fields_iterator(&rest) {
		if !has_class_in(b, c) do return false
		n += 1
	}
	rest = b
	for _ in strings.fields_iterator(&rest) do n -= 1
	return n == 0
}

// Whether text in style `b` reads as in style `a`: kind, classes, a link's
// action, tooltip and label.
@(private = "file")
same_style :: proc(a, b: Rich_Seg) -> bool {
	if a.kind != b.kind || !same_classes(a.class, b.class) || a.tooltip != b.tooltip || a.label != b.label do return false
	return a.kind != .Link || (a.action.type == b.action.type && a.action.value == b.action.value && a.action.data == b.action.data)
}

// Node `i`'s spans in order (temp memory; their strings borrowed).
@(private)
rich_segs :: proc(ui: ^UI, i: u32) -> [dynamic]Rich_Seg {
	out := make([dynamic]Rich_Seg, 0, 8, context.temp_allocator)
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if !is_span(ui.nodes[c].kind) do continue
		n := &ui.nodes[c]
		append(&out, Rich_Seg{text = n.text, class = strings.join(n.classes, " ", context.temp_allocator), kind = n.kind, action = n.action if n.kind == .Link else {}, tooltip = n.tooltip, label = n.label, node = handle(ui, c), shown = span_shown(ui, c)})
	}
	return out
}

// The style typing at content offset `at` takes (see the top of the file;
// the pending Typing_Style first).
@(private)
rich_caret_style :: proc(ui: ^UI, i: u32, segs: []Rich_Seg, at: int) -> Rich_Seg {
	// (Its classes copied: the edit that takes them spends it.)
	if t := ui.typing; live(ui, t.para) == i && int(t.at) == at do return {kind = .Span, class = strings.clone(t.class, context.temp_allocator)}
	before, after := -1, -1 // the spans ending and starting at `at`, with text
	start := 0
	for s, k in segs {
		if !s.shown || s.text == "" do continue
		end := start + len(s.text)
		if start < at && at < end do return style_of(s)
		if end == at do before = k
		if start == at && after < 0 do after = k
		start = end
	}
	if before >= 0 && segs[before].kind != .Link do return style_of(segs[before])
	if after >= 0 && segs[after].kind != .Link && (before < 0 || segs[before].kind == .Link) do return style_of(segs[after])
	// Beside a link: plain text in its classes.
	if before >= 0 do return {kind = .Span, class = segs[before].class}
	if after >= 0 do return {kind = .Span, class = segs[after].class}
	return {kind = .Span}
}

// The style of the character at content offset `at`.
@(private)
rich_style_at :: proc(segs: []Rich_Seg, at: int) -> Rich_Seg {
	start := 0
	for s in segs {
		if !s.shown do continue
		if start <= at && at < start + len(s.text) do return style_of(s)
		start += len(s.text)
	}
	return {}
}

// Seg `s`'s style alone.
@(private = "file")
style_of :: proc(s: Rich_Seg) -> Rich_Seg {
	return {class = s.class, kind = s.kind, action = s.action, tooltip = s.tooltip, label = s.label, shown = true}
}

// The index in `segs` of the first span at or after content offset `at`,
// splitting the shown one that holds it inside: its first part keeps its
// node, the second is a new span.
@(private = "file")
seg_split :: proc(segs: ^[dynamic]Rich_Seg, at: int) -> int {
	start := 0
	for k := 0; k < len(segs); k += 1 {
		s := segs[k]
		if !s.shown {
			if start >= at do return k
			continue
		}
		end := start + len(s.text)
		if start >= at do return k
		if at < end {
			second := s
			second.text = s.text[at - start:]
			second.node = {}
			segs[k].text = s.text[:at - start]
			inject_at(segs, k + 1, second)
			return k + 1
		}
		start = end
	}
	return len(segs)
}

// Inserts `text` at content offset `at` in style `style`: into the span
// holding `at` or ending or starting there when it has that style, else as
// a new span.
@(private = "file")
seg_insert :: proc(segs: ^[dynamic]Rich_Seg, at: int, text: string, style: Rich_Seg) {
	if text == "" do return
	start := 0
	before, after := -1, -1
	for &s, k in segs {
		if !s.shown do continue
		end := start + len(s.text)
		if start < at && at < end && same_style(s, style) {
			s.text = strings.concatenate({s.text[:at - start], text, s.text[at - start:]}, context.temp_allocator)
			return
		}
		if end == at && s.text != "" do before = k
		if start == at && after < 0 do after = k
		start = end
	}
	if before >= 0 && same_style(segs[before], style) {
		segs[before].text = strings.concatenate({segs[before].text, text}, context.temp_allocator)
		return
	}
	if after >= 0 && same_style(segs[after], style) {
		segs[after].text = strings.concatenate({text, segs[after].text}, context.temp_allocator)
		return
	}
	s := style
	s.text, s.node, s.shown = text, {}, true
	inject_at(segs, seg_split(segs, at), s)
}

// Removes content[from:to] from `segs`: the spans inside go, those at its
// ends are cut.
@(private = "file")
seg_delete :: proc(segs: ^[dynamic]Rich_Seg, from, to: int) {
	if from >= to do return
	a := seg_split(segs, from)
	b := seg_split(segs, to)
	kept := a
	for k in a ..< b do if !segs[k].shown {
		segs[kept] = segs[k]
		kept += 1
	}
	remove_range(segs, kept, b)
}

// Drops the shown spans left empty and merges neighbours of one style
// (neither with an id: the app named it) into the first.
@(private = "file")
seg_normalize :: proc(ui: ^UI, segs: ^[dynamic]Rich_Seg) {
	has_id :: proc(ui: ^UI, n: Node) -> bool {
		i := live(ui, n)
		return i != 0 && ui.nodes[i].id != ""
	}
	out := 0
	for s in segs {
		if s.shown && s.text == "" do continue
		if out > 0 {
			p := &segs[out - 1]
			if p.shown && s.shown && same_style(p^, s) && !has_id(ui, p.node) && !has_id(ui, s.node) {
				p.text = strings.concatenate({p.text, s.text}, context.temp_allocator)
				if live(ui, p.node) == 0 do p.node = s.node
				continue
			}
		}
		segs[out] = s
		out += 1
	}
	resize(segs, out)
}

// Restyles content[lo:hi] of node `i` with `change` (on each span's part
// there), then normalizes: an app edit.
@(private = "file")
rich_restyle :: proc(ui: ^UI, i: u32, lo, hi: int, change: proc(s: ^Rich_Seg, data: rawptr), data: rawptr) {
	if i == live(ui, ui.focused) do end_preedit(ui) // before the spans are read: it may join two of them
	segs := rich_segs(ui, i)
	a := seg_split(&segs, lo)
	b := seg_split(&segs, hi)
	for k in a ..< b {
		s := &segs[k]
		if !s.shown do continue
		before := s^
		change(s, data)
		if s.kind != before.kind do s.node = {} // another kind of node
	}
	caret, anchor := ui.nodes[i].caret, ui.nodes[i].anchor
	// The text stays, and so does a selection that runs over it.
	selected, part := ui.selected, .Selected in ui.nodes[i].bits
	ui.selected = {}
	set_bit(ui, i, .Selected, false)
	rich_commit(ui, i, &segs, .Other, false)
	ui.selected = selected
	set_bit(ui, i, .Selected, part)
	ui.nodes[i].caret, ui.nodes[i].anchor = caret, anchor
}

// Replaces content[from:to] of editable paragraph `i` with `insert` (plain
// text in the style typing takes there; over a range, its first
// character's) or, when `rich`, with `spans` in their own styles; records
// undo (rich_commit), puts the caret after the insertion,
// and reports a Change event when the user did it.
@(private)
rich_edit :: proc(ui: ^UI, i: u32, from, to: int, insert: string, spans: []Rich_Span, rich: bool, kind: Edit_Kind, user: bool) {
	if i == live(ui, ui.focused) do end_preedit(ui) // before the spans are read: it may join two of them
	segs := rich_segs(ui, i)
	style: Rich_Seg
	if from == to {
		style = rich_caret_style(ui, i, segs[:], from)
	} else {
		style = rich_style_at(segs[:], from)
	}
	seg_delete(&segs, from, to)
	at := from
	if rich {
		for sp in spans {
			text := clean_text(sp.text, true)
			seg_insert(&segs, at, text, {kind = .Link if sp.link.type != nil else .Span, class = sp.class, action = sp.link, shown = true})
			at += len(text)
		}
	} else {
		seg_insert(&segs, at, insert, style)
		at += len(insert)
	}
	rich_commit(ui, i, &segs, kind, user)
	ui.nodes[i].caret, ui.nodes[i].anchor = i32(at), i32(at)
}

// Puts `segs` (normalized) into paragraph `i`, in which no composition goes
// on, as one edit: the undo step before it (once it has had focus), the
// spans, a Change event when `user`. The pending typing style is spent.
@(private = "file")
rich_commit :: proc(ui: ^UI, i: u32, segs: ^[dynamic]Rich_Seg, kind: Edit_Kind, user: bool) {
	seg_normalize(ui, segs)
	focused := i == live(ui, ui.focused)
	if history_of(ui, i) != nil { // it has had focus: what the app builds before that is no edit to take back
		if !focused || kind != ui.last_edit || kind == .Other {
			history_push(ui, i, Undo_Step{caret = ui.nodes[i].caret, anchor = ui.nodes[i].anchor, spans = rich_snapshot(ui, rich_segs(ui, i)[:])})
		}
	}
	if focused do ui.last_edit, ui.caret_goal = kind, -1
	typing_spend(ui, i)
	rich_apply(ui, i, segs[:])
	ui.dirty += {.Paint}
	if user do field_event(ui, .Change, i)
}

// `segs` copied into the UI's memory (an undo step, the clipboard).
@(private)
rich_snapshot :: proc(ui: ^UI, segs: []Rich_Seg) -> []Rich_Seg {
	out := make([]Rich_Seg, len(segs), ui.allocator)
	for s, k in segs {
		out[k] = s
		out[k].text = clone(s.text, ui.allocator)
		out[k].class = clone(s.class, ui.allocator)
		out[k].tooltip = clone(s.tooltip, ui.allocator)
		out[k].label = clone(s.label, ui.allocator)
	}
	return out
}

@(private)
rich_snapshot_free :: proc(ui: ^UI, segs: []Rich_Seg) {
	for s in segs {
		delete(s.text, ui.allocator)
		delete(s.class, ui.allocator)
		delete(s.tooltip, ui.allocator)
		delete(s.label, ui.allocator)
	}
	delete(segs, ui.allocator)
}

// Makes paragraph `i`'s spans `segs`, in order: a seg's node, while it is
// still one of them, is kept (its text and classes set when they differ);
// spans no seg keeps go, and segs without one become new spans. Handles to
// the spans kept stay valid.
@(private)
rich_apply :: proc(ui: ^UI, i: u32, segs_in: []Rich_Seg) {
	was_blank := is_blank(ui, i)
	defer if was_blank != is_blank(ui, i) do restyle_state(ui, i, {.Placeholder_Shown})
	selection_text_changed(ui, i)
	if h, has := ui.highlights[i]; has { // (what follows sets the spans' texts one by one)
		delete_key(&ui.highlights, i)
		old := strings.clone(content_text(ui, i), context.temp_allocator)
		rich_put(ui, i, segs_in)
		ui.highlights[i] = h
		highlights_edited(ui, i, old, content_text(ui, i))
		return
	}
	rich_put(ui, i, segs_in)
}

@(private = "file")
rich_put :: proc(ui: ^UI, i: u32, segs_in: []Rich_Seg) {
	// Their strings may be slices of the spans' own, which setting a span's
	// text or dropping one frees: copies first.
	segs := make([]Rich_Seg, len(segs_in), context.temp_allocator)
	for s, k in segs_in {
		segs[k] = s
		segs[k].text = strings.clone(s.text, context.temp_allocator)
		segs[k].class = strings.clone(s.class, context.temp_allocator)
		segs[k].tooltip = strings.clone(s.tooltip, context.temp_allocator)
		segs[k].label = strings.clone(s.label, context.temp_allocator)
	}
	next_span :: proc(ui: ^UI, c: u32) -> u32 {
		c := c
		for c != 0 && !is_span(ui.nodes[c].kind) do c = ui.nodes[c].next_sibling
		return c
	}
	c := next_span(ui, ui.nodes[i].first_child)
	changed := false // spans came or went (what the kept ones' styles follow otherwise restyles itself)
	for s in segs {
		n := live(ui, s.node)
		if n != 0 && ui.nodes[n].parent == i && ui.nodes[n].kind == s.kind {
			ahead := false // it is still to come: what is before it goes
			for k := c; k != 0; k = ui.nodes[k].next_sibling do if k == n {
				ahead = true
				break
			}
			if ahead {
				for c != n {
					changed = true
					next := next_span(ui, ui.nodes[c].next_sibling)
					drop_subtree(ui, c)
					c = next
				}
				if ui.nodes[n].text != s.text do set_node_text(ui, n, s.text)
				if old := strings.join(ui.nodes[n].classes, " ", context.temp_allocator); old != s.class do set_classes(ui, handle(ui, n), s.class)
				if s.kind == .Link do ui.nodes[n].action = s.action
				c = next_span(ui, ui.nodes[n].next_sibling)
				continue
			}
		}
		build(ui, i, Desc{kind = s.kind, class = s.class, text = s.text, action = s.action, tooltip = s.tooltip, label = s.label}, c)
		changed = true
	}
	for c != 0 {
		changed = true
		next := next_span(ui, ui.nodes[c].next_sibling)
		drop_subtree(ui, c)
		c = next
	}
	if changed do restyle_children(ui, i)
	mark_layout(ui, i)
}

// Puts undo step `step`'s spans back into paragraph `i` (undo, redo).
@(private)
rich_restore :: proc(ui: ^UI, i: u32, segs: []Rich_Seg) {
	typing_spend(ui, i)
	rich_apply(ui, i, segs)
}

// Sets paragraph `i`'s content to plain `text` (the app's set_text): one
// span without classes, the caret at its end; undo starts over.
@(private)
rich_set_plain :: proc(ui: ^UI, i: u32, text: string) {
	highlights_free(ui, i)
	segs := make([dynamic]Rich_Seg, context.temp_allocator)
	for s in rich_segs(ui, i) do if !s.shown do append(&segs, s)
	if text != "" do inject_at(&segs, 0, Rich_Seg{text = text, kind = .Span, shown = true})
	rich_apply(ui, i, segs[:])
	typing_spend(ui, i) // after `segs` were copied: it may free what they borrow
	ui.nodes[i].caret = i32(len(text))
	ui.nodes[i].anchor = ui.nodes[i].caret
	history_clear(ui, i)
	if i == live(ui, ui.focused) do end_preedit(ui)
	ui.dirty += {.Paint}
}

// Spends the pending typing style when it is paragraph `i`'s: the app may
// change another one while it waits.
@(private)
typing_spend :: proc(ui: ^UI, i: u32) {
	if live(ui, ui.typing.para) == i do typing_clear(ui)
}

// Spends the pending typing style.
@(private)
typing_clear :: proc(ui: ^UI) {
	preedit_span_drop(ui)
	if ui.typing.para == {} do return
	delete(ui.typing.class, ui.allocator)
	ui.typing = {}
}

// Copies content[lo:hi] of text node `i` to the clipboard: its text, and
// when it has spans, them for a paste in this UI (Rich_Clip).
@(private)
copy_range :: proc(ui: ^UI, i: u32, lo, hi: int) {
	text := content_text(ui, i)
	set_clipboard(ui, text[lo:hi])
	if !has_spans(ui, i) do return
	segs := make([dynamic]Rich_Seg, context.temp_allocator)
	for sp in rich_spans(ui, handle(ui, i), lo, hi) {
		append(&segs, Rich_Seg{text = sp.text, class = sp.class, kind = .Link if sp.link.type != nil else .Span, action = sp.link, shown = true})
	}
	ui.rich_clip = {clone(text[lo:hi], ui.allocator), rich_snapshot(ui, segs[:])} // set_clipboard let the last one go
}

// Forgets what copy_range kept (the clipboard took other text).
@(private)
rich_clip_clear :: proc(ui: ^UI) {
	delete(ui.rich_clip.text, ui.allocator)
	if ui.rich_clip.segs != nil do rich_snapshot_free(ui, ui.rich_clip.segs)
	ui.rich_clip = {}
}

// Pastes the clipboard into editable paragraph `i` over its selection: with
// the styles it was copied with when it still holds what copy_range put
// there, else as typed text.
@(private)
rich_paste :: proc(ui: ^UI, i: u32) {
	text := clipboard(ui)
	caret, anchor := int(ui.nodes[i].caret), int(ui.nodes[i].anchor)
	lo, hi := min(caret, anchor), max(caret, anchor)
	if text != "" && text == ui.rich_clip.text && ui.rich_clip.segs != nil {
		spans := make([]Rich_Span, len(ui.rich_clip.segs), context.temp_allocator)
		for s, k in ui.rich_clip.segs do spans[k] = {text = s.text, class = s.class, link = s.action}
		rich_edit(ui, i, lo, hi, "", spans, true, .Other, true)
		return
	}
	if pasted := field_value(ui, i, text); pasted != "" do rich_edit(ui, i, lo, hi, pasted, nil, false, .Other, true)
}

// A composition at a caret with a pending typing style (rich_set_class)
// shows in that style: an empty span of it at the caret holds it while it
// goes on (UI.preedit_span; the commit types into it, as into any span of
// its style); without a composition, or once it ends, the span goes.
@(private)
preedit_span_sync :: proc(ui: ^UI) {
	if ui.preedit == "" {
		preedit_span_drop(ui)
		return
	}
	i := live(ui, ui.focused)
	if live(ui, ui.preedit_span) != 0 || i == 0 || !is_rich(ui, i) do return
	t := ui.typing
	caret := ui.nodes[i].caret
	if live(ui, t.para) != i || t.at != caret || ui.nodes[i].anchor != caret do return
	segs := rich_segs(ui, i)
	k := seg_split(&segs, int(caret))
	inject_at(&segs, k, Rich_Seg{kind = .Span, class = t.class, shown = true})
	rich_apply(ui, i, segs[:])
	n := 0
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if !is_span(ui.nodes[c].kind) do continue
		if n == k {
			ui.preedit_span = handle(ui, c)
			break
		}
		n += 1
	}
}

// Removes the span preedit_span_sync made, while it is empty (its
// neighbours, cut for it, join again).
@(private)
preedit_span_drop :: proc(ui: ^UI) {
	s := live(ui, ui.preedit_span)
	ui.preedit_span = {}
	if s == 0 || ui.nodes[s].text != "" do return
	p := ui.nodes[s].parent
	segs := rich_segs(ui, p)
	seg_normalize(ui, &segs)
	rich_apply(ui, p, segs[:])
}

// Where the IME composition shows in editable paragraph `i` (focused, with
// a preedit): in the span typing at the caret goes into (or the one beside
// it), at byte `at` of its text; the paragraph itself (its own text, "")
// when it has no span; 0 for none.
@(private)
preedit_host :: proc(ui: ^UI, i: u32) -> (host: u32, at: int) {
	if ui.preedit == "" || i != live(ui, ui.focused) || !is_rich(ui, i) do return 0, 0
	if s := live(ui, ui.preedit_span); s != 0 && ui.nodes[s].parent == i do return s, 0 // a pending style's
	caret := int(ui.nodes[i].caret)
	start := 0
	before, after: u32
	before_at := 0
	any := false
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if !span_shown(ui, c) do continue
		any = true
		end := start + len(ui.nodes[c].text)
		if start < caret && caret < end do return c, caret - start
		if end == caret && ui.nodes[c].text != "" do before, before_at = c, len(ui.nodes[c].text)
		if start == caret && after == 0 do after = c
		start = end
	}
	switch {
	case before != 0 && ui.nodes[before].kind != .Link: return before, before_at
	case after != 0 && ui.nodes[after].kind != .Link:   return after, 0
	case before != 0:                                   return before, before_at
	case after != 0:                                    return after, 0
	case !any:                                          return i, 0
	}
	return 0, 0
}

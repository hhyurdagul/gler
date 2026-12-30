package gler

import "core:strings"
import raster "raster"

// A document: fields that the app edits as one text, a page made of paragraphs,
// say. Each part is a field of its own; what goes over its edge is the app's
// (set_document_part). A selection runs over as many parts as the user likes, by
// mouse, Shift and the arrows, or a Shift press: as one over texts does
// (text_select.odin: `ui.selected`, `ui.spread`), but that the part it began in keeps the
// focus, and what changes the document is reported to the app.

// The selection of a document that runs over several of its parts, from where it
// began to where the user took it, which may be above.
Document_Selection :: struct {
	anchor, caret:       Node, // the parts they are in
	anchor_at, caret_at: int,  // byte offsets into their values
}

// Makes field `node` a part of the document in the box `document` ({}: of none any
// more), of a page made of paragraphs, say. What such a field does not do for itself comes
// to the app as Key events: Undo and Redo (it keeps no history of its own: the app's goes
// over all parts), Tab and Shift+Tab (indenting; keep Escape a way out for who moves with
// the keyboard), Select All once all of it is selected, the arrows and deleting past
// its start and end, and, in an editable paragraph, pasting text of several lines
// (`clipboard`) or with formatting (`clipboard_html`). `Event.command` says which of these a key is on the system the app runs
// on. Text of several lines dropped on an editable paragraph, or pasted there with the
// middle button, is a Drop event with its `text`, the caret being where it fell.
//
// A selection goes on from part to part (`document_selection`, a Select event for each
// change, as of one within a part; what lies between two parts and is none, a picture, say, is the app's to
// show as selected). While it does, typing is a Replace event, and Enter, deleting, Cut and
// Paste are Key events: the app changes its document, and puts the caret where it belongs
// (`focus`, `set_selection`, or `select_document`). Copy and Cut put the text on the clipboard
// first; the app may put something richer there. The parts in between may be read-only:
// whether those change is the app's to say.
//
// A field stays a part until it is removed or, an editable paragraph, made static
// (set_editable).
set_document_part :: proc(ui: ^UI, node: Node, document: Node, loc := #caller_location) {
	i := index_of(ui, node, loc)
	assert(document == {} || is_editor(ui, i), "gler: set_document_part takes an input, a textarea or an editable paragraph", loc)
	if document != {} do _ = index_of(ui, document, loc)
	o := field_opts(ui, i)
	if o.document == document do return
	if in_document_selection(ui, i) do clear_text_selection(ui)
	o.document = document
	set_field_opts(ui, i, o)
	if document != {} do history_free(ui, i)
}

// The selection that runs over several parts of a document; `ok` is false when there is
// none (one within a part is that field's: `selection`).
@(require_results)
document_selection :: proc(ui: ^UI) -> (sel: Document_Selection, ok: bool) {
	i, j := document_spread(ui)
	if j == 0 do return
	return {handle(ui, i), handle(ui, j), int(ui.nodes[i].anchor), int(ui.nodes[j].caret)}, true
}

// Selects from offset `anchor_at` of the part `anchor` to `caret_at` of the part `caret` of the
// same document (the same part, or one above, too), and focuses `anchor`, as a drag from
// there would. False, and nothing changes, when one of them cannot be selected in: it is
// disabled or hidden, or behind a dialog.
select_document :: proc(ui: ^UI, sel: Document_Selection, loc := #caller_location) -> bool {
	i, j := index_of(ui, sel.anchor, loc), index_of(ui, sel.caret, loc)
	assert(i == j || same_document(ui, i, j), "gler: select_document takes two parts of one document", loc)
	update(ui)
	i, j = live(ui, sel.anchor), live(ui, sel.caret)
	if i == 0 || j == 0 || !document_reached(ui, i) || !document_reached(ui, j) do return false
	a, b := edit_value(ui, i), edit_value(ui, j)
	document_select(ui, i, rune_start(a, clamp(sel.anchor_at, 0, len(a))), j, rune_start(b, clamp(sel.caret_at, 0, len(b))))
	return true
}

// Whether part `i` can be selected in now.
@(private)
document_reached :: proc(ui: ^UI, i: u32) -> bool {
	return .Disabled not_in ui.nodes[i].flags && !hidden(ui, i) && reachable(ui, i)
}

// The parts that the document's selection begins and ends in; 0 when it is within one.
@(private)
document_spread :: proc(ui: ^UI) -> (i, j: u32) {
	if ui.spread.to == {} do return 0, 0
	i, j = live(ui, ui.selected), live(ui, ui.spread.to)
	if i == 0 || j == 0 || field_opts(ui, i).document == {} do return 0, 0
	return
}

@(private)
in_document_selection :: proc(ui: ^UI, i: u32) -> bool {
	_, j := document_spread(ui)
	return j != 0 && .Selected in ui.nodes[i].bits
}

@(private)
same_document :: proc(ui: ^UI, i, j: u32) -> bool {
	if i == 0 || j == 0 do return false
	d := field_opts(ui, i).document
	return d != {} && d == field_opts(ui, j).document
}

// Whether a press on `target` is about the document of part `i`: on a part, or on what is
// in its box and takes no press itself.
@(private)
document_takes :: proc(ui: ^UI, i, target: u32) -> bool {
	if i == 0 || target == 0 do return false
	if same_document(ui, i, target) do return true
	box := live(ui, field_opts(ui, i).document)
	return box != 0 && is_ancestor_or_self(ui, box, target) && !is_operable(ui, event_target(ui, target))
}

// The parts of the document that `i` is one of, those that show, in order.
@(private)
document_parts :: proc(ui: ^UI, i: u32) -> []u32 {
	collect :: proc(ui: ^UI, top: u32, document: Node, out: ^[dynamic]u32) {
		for c := ui.nodes[top].first_child; c != 0; c = ui.nodes[c].next_sibling {
			n := &ui.nodes[c]
			if n.style.display == .None || .Generated in n.flags do continue
			#partial switch n.kind {
			case .Text, .Textarea, .Input:
				if field_opts(ui, c).document == document && n.style.visibility != .Hidden && .Disabled not_in n.flags do append(out, c)
			case:
				if n.first_child != 0 && !is_overlay_kind(n.kind) do collect(ui, c, document, out)
			}
		}
	}
	out := make([dynamic]u32, context.temp_allocator)
	document := field_opts(ui, i).document
	top := live(ui, document)
	collect(ui, top if top != 0 else selection_scope(ui, i), document, &out)
	return out[:]
}

// The part of `i`'s document at window point `pos`, or the nearest: of those at its
// height, or the next to it, the one beside it.
@(private)
document_near :: proc(ui: ^UI, i: u32, pos: [2]f32) -> (part: u32, over: bool) {
	if h := text_owner(ui, hit_test(ui, pos)); same_document(ui, i, h) do return h, true
	best := [2]f32{max(f32), max(f32)}
	along := 1 if !vertical_text(ui, i) else 0 // the way its parts follow each other
	for k in document_parts(ui, i) {
		r := ui.nodes[k].rect
		if m := full_xf(ui, k, 1); m != raster.IDENTITY do r = xf_bounds(m, r)
		d := [2]f32{max(r.x - pos.x, pos.x - (r.x + r.w), 0), max(r.y - pos.y, pos.y - (r.y + r.h), 0)}
		d = {d[along], d[1 - along]}
		if d[0] < best[0] || (d[0] == best[0] && d[1] < best[1]) do best, part = d, k
	}
	return
}

// Selects from byte `from` of part `i` to `to` of part `j`; the focus is on `i`.
@(private)
document_select :: proc(ui: ^UI, i: u32, from: int, j: u32, to: int, line_end := false) {
	if _, k := document_spread(ui); k != 0 do clear_text_selection(ui)
	set_focus(ui, i, false)
	typing_clear(ui)
	ui.last_edit = .None
	ui.caret_goal = -1
	ui.nodes[i].anchor = i32(from)
	if i == j {
		place_caret(ui, i, to, line_end)
	} else {
		clear_text_selection(ui) // (another text's)
		ui.nodes[i].caret = i32(from)
		ui.selected = handle(ui, i)
		spread_to(ui, i, j, to)
		ui.caret_line_end = line_end
	}
	ui.dirty += {.Paint}
}

// Tells the app that the selection over parts is another, or none any more: once for
// what happens before it looks. `began`: the part it began in, which may be gone.
@(private)
document_told :: proc(ui: ^UI, began: Node) {
	if n := len(ui.events); n > 0 && ui.events[n - 1].kind == .Select && ui.events[n - 1].node == began do return
	append(&ui.events, Event{kind = .Select, node = began})
}

// The same of a selection within one part, the focused one.
@(private)
document_part_told :: proc(ui: ^UI) {
	now: Document_Selection
	if i := focused_input(ui); i != 0 && field_opts(ui, i).document != {} && live(ui, ui.spread.to) == 0 { // (over several, each has its piece)
		if n := &ui.nodes[i]; n.anchor != n.caret do now = {ui.focused, ui.focused, int(n.anchor), int(n.caret)}
	}
	if now == ui.part_told do return
	began := now.anchor if now.anchor != {} else ui.part_told.anchor
	ui.part_told = now
	document_told(ui, began)
}

// Asks the app to put `text` in the place of the selection.
@(private)
document_replace :: proc(ui: ^UI, text: string) {
	sel, ok := document_selection(ui)
	if !ok do return
	if n := len(ui.events); n > 0 && ui.events[n - 1].kind == .Replace { // typed before the app came to it
		ev := &ui.events[n - 1]
		both := strings.concatenate({ev.text, text}, ui.allocator)
		delete(ev.text, ui.allocator)
		ev.text = both
		return
	}
	append(&ui.events, Event{kind = .Replace, node = sel.anchor, selection = sel, text = clone(text, ui.allocator)})
}

// A composition begins over the selection: the app is to take the selected text away,
// and what is composed shows at its start.
@(private)
document_compose :: proc(ui: ^UI) {
	i, j := document_spread(ui)
	if j == 0 do return
	document_replace(ui, "")
	first, at := document_edge(ui, i, j, 0)
	document_select(ui, first, at, first, at)
	if ui.composing do ui.compose_field = handle(ui, first) // (it goes on there)
}

// The browser's textarea, which has the text of the focused field and its piece of the
// selection, holds `text` now: a soft keyboard deleted, or something replaced what was
// selected. While a document's selection runs on from that field the edit is about all of
// it: a Backspace, or a Replace event. Else as `a11y_set_text`.
// Internal: may change in any release.
textarea_changed :: proc(ui: ^UI, node: Node, text: string, caret := -1, loc := #caller_location) -> bool {
	i := index_of(ui, node, loc)
	if first, j := document_spread(ui); j != 0 && i == first && i == focused_input(ui) && is_editable(ui, i) {
		old, next := edit_value(ui, i), field_value(ui, i, text)
		lo, hi := text_part(ui, i, old)
		if len(next) >= lo + len(old) - hi && strings.has_prefix(next, old[:lo]) && strings.has_suffix(next, old[hi:]) {
			if put := next[lo:len(next) - (len(old) - hi)]; put != "" {
				document_replace(ui, put)
				return true
			}
		}
		if len(next) < len(old) {
			key_down(ui, .Backspace)
			return true
		}
	}
	return a11y_set_text(ui, node, text, caret, loc)
}

// Where the selection from part `i` to `j` starts (`edge` 0) or ends (1).
@(private)
document_edge :: proc(ui: ^UI, i, j: u32, edge: int) -> (part: u32, at: int) {
	forward := len(ui.spread.parts) > 0 && ui.spread.parts[0].index == i
	if forward == (edge == 0) do return i, int(ui.nodes[i].anchor)
	return j, int(ui.nodes[j].caret)
}

// What becomes of a key in a part of a document.
@(private)
Document_Key :: enum u8 {
	Field, // the field's own, as in any other
	Used,
	App,
}

// The keys of part `i`, which has the focus, that concern the document: those that take
// a selection past the part's edge, and all while there is one over several.
@(private)
document_key :: proc(ui: ^UI, i: u32, key, pressed: Key, command: Edit_Command, mods: Mods) -> Document_Key {
	_, j := document_spread(ui)
	c := j if j != 0 else i // the part with the caret
	moves := command != .None && command <= .Text_End
	if moves && .Shift in mods {
		value := edit_value(ui, c)
		at := int(ui.nodes[c].caret)
		forward := (command == .Right || command == .Word_Right) != (ui.nodes[c].style.text_dir == .Rtl)
		by := 1 if forward else -1
		used := false
		#partial switch command {
		case .Text_Start, .Text_End:
			parts := document_parts(ui, i)
			if len(parts) == 0 do return .App
			k := parts[0 if command == .Text_Start else len(parts) - 1]
			document_select(ui, i, int(ui.nodes[i].anchor), k, 0 if command == .Text_Start else len(edit_value(ui, k)))
			return .Used
		case .Word_Left, .Word_Right:
			if at != (len(value) if forward else 0) do used = field_key(ui, c, pressed, mods)
		case .Up, .Down:
			by = -1 if command == .Up else 1
			used = field_key(ui, c, pressed, mods)
		case .Page_Up, .Page_Down:
			if !field_key(ui, c, pressed, mods) do return .App
			used = true
		case: used = field_key(ui, c, pressed, mods)
		}
		if used {
			if j != 0 do document_told(ui, ui.selected)
			return .Used
		}
		parts := document_parts(ui, i)
		next := -1
		for k, n in parts do if k == c do next = n + by
		if next < 0 || next >= len(parts) do return .App
		k := parts[next]
		to := 0 if by > 0 else len(edit_value(ui, k))
		x, line_end := f32(-1), false
		if command == .Up || command == .Down { // its nearest line, at the caret's x
			x = ui.caret_goal if ui.caret_goal >= 0 else caret_x(ui, c)
			if from, vertical := frame_of(ui, c, 1); vertical { // along its lines in the window, then along the other's
				if f, both := frame_of(ui, k, 1); both do x = vunmap(&f, vmap(&from, x, from.lines[0].y)).x
			}
			if ui.nodes[k].kind != .Input {
				lines := text_lines(ui, k)
				to, line_end = offset_on_line(ui, k, lines, 0 if by > 0 else len(lines) - 1, x)
			}
		}
		document_select(ui, i, int(ui.nodes[i].anchor), k, to, line_end)
		ui.caret_goal = x
		return .Used
	}
	if j == 0 {
		// Without a selection the start and the end are the document's.
		if command != .Text_Start && command != .Text_End do return .Field
		parts := document_parts(ui, i)
		if len(parts) == 0 do return .Field
		k := parts[0 if command == .Text_Start else len(parts) - 1]
		at := 0 if command == .Text_Start else len(edit_value(ui, k))
		document_select(ui, k, at, k, at)
		return .Used
	}
	if moves {
		// To the end of it that lies that way, and on from there.
		back := command == .Up || command == .Line_Start || command == .Page_Up || command == .Text_Start
		if command == .Left || command == .Word_Left do back = ui.nodes[c].style.text_dir != .Rtl
		if command == .Right || command == .Word_Right do back = ui.nodes[c].style.text_dir == .Rtl
		part, at := document_edge(ui, i, j, 0 if back else 1)
		document_select(ui, part, at, part, at)
		if command == .Left || command == .Right do return .Used
		does := document_key(ui, part, key, pressed, command, mods)
		if does != .Field do return does
		return .Used if field_key(ui, part, pressed, mods) else .App
	}
	if command == .None && key != .Enter && is_printable_key(key) && mods & TYPING_BLOCKERS == {} do return .Used // its text comes as a Replace event
	return .App
}

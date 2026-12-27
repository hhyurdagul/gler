package gler

import "core:strings"
import raster "raster"

// The selection of text nodes (fields have their own, edit.odin): one at a
// time in a window, from where the mouse was pressed to where it was dragged,
// over as many texts as lie between. Each text of it keeps its part in its
// `anchor` and `caret`, as a field does, so painting, `tree` and assistive
// technology read one the same way whether it is alone or not.

// The selection past the text it began in (`ui.selected`). `to` {}: it is
// within that one.
@(private)
Text_Spread :: struct {
	to:    Node,
	parts: [dynamic]Node, // every text of it, in document order
	gen:   u64,           // `ui.tree_gen` they were found at: between the ends there may be others now
	stale: bool,          // the text of one between the ends changed, or whether one can be selected
	document: bool,       // over the parts of a document (document.odin)
}

// The text selected with the mouse in texts and paragraphs, or in the focused
// field ("" for none), in temp memory: what a "Copy" or "Quote" button, or item
// of the app's own menu, works on; so while a control has the focus, also what
// is selected in the field it took it from. Across several texts, each starts a
// line, but those beside each other: a table's cells have a tab between them,
// others a space. Over the parts of a document, empty ones are lines too; a password
// never is.
selected_text :: proc(ui: ^UI) -> string {
	if _, j := document_spread(ui); j != 0 do return selection_shown(ui)
	if f := live(ui, ui.left_field); f != 0 && is_editor(ui, f) && !field_opts(ui, f).password {
		text := edit_value(ui, f)
		if a, b := text_part(ui, f, text); a != b do return text[a:b]
	}
	return selection_shown(ui)
}

// The text whose selection shows, which Primary+C copies.
@(private)
selection_shown :: proc(ui: ^UI) -> string {
	_, part := document_spread(ui)
	if f := focused_input(ui); f != 0 && part == 0 && !field_opts(ui, f).password {
		text := edit_value(ui, f)
		a, b := text_part(ui, f, text)
		return text[a:b]
	}
	i := live(ui, ui.selected)
	if i == 0 do return ""
	if live(ui, ui.spread.to) == 0 {
		text := content_text(ui, i)
		a, b := text_part(ui, i, text)
		return text[a:b]
	}
	out := strings.builder_make(context.temp_allocator)
	before: u32
	for node in ui.spread.parts {
		k := live(ui, node)
		if k == 0 || field_opts(ui, k).password do continue
		text := content_text(ui, k)
		a, b := text_part(ui, k, text)
		if a == b && !ui.spread.document do continue
		if before != 0 do strings.write_string(&out, text_separator(ui, before, k))
		strings.write_string(&out, text[a:b])
		before = k
	}
	return strings.to_string(out)
}

// The selected part of node `i`'s `text`, on character boundaries whatever
// happened to the text (never half a character on the clipboard).
@(private)
text_part :: proc(ui: ^UI, i: u32, text: string) -> (from, to: int) {
	a, b := rune_start(text, min(int(ui.nodes[i].anchor), len(text))), rune_start(text, min(int(ui.nodes[i].caret), len(text)))
	return min(a, b), max(a, b)
}

// What goes between the texts `a` and `b` of a copy, `b` after `a`.
@(private)
text_separator :: proc(ui: ^UI, a, b: u32) -> string {
	in_cell :: proc(ui: ^UI, i: u32) -> bool {
		for n := i; n != 0; n = ui.nodes[n].parent do #partial switch node_ext(ui, n).a11y.role {
		case .Cell, .Column_Header: return true
		case .Table_Row, .Table: return false
		}
		return false
	}
	ra, rb := ui.nodes[a].rect, ui.nodes[b].rect
	over := min(ra.y + ra.h, rb.y + rb.h) - max(ra.y, rb.y)
	if over * 2 <= min(ra.h, rb.h) do return "\n"
	return "\t" if in_cell(ui, a) && in_cell(ui, b) else " "
}

// Copies the text selection to the clipboard; one within a paragraph with
// its spans' styles, for a paste in an editable paragraph of this UI.
@(private)
copy_selection :: proc(ui: ^UI) {
	i := live(ui, ui.selected)
	if i == 0 do return
	if live(ui, ui.spread.to) != 0 {
		if text := selection_shown(ui); text != "" do set_clipboard(ui, text)
		return
	}
	a, b := text_part(ui, i, content_text(ui, i))
	if a != b do copy_range(ui, i, a, b)
}

// Whether text node `i` holds some of the text selection.
@(private)
in_text_selection :: proc(ui: ^UI, i: u32) -> bool {
	return .Selected in ui.nodes[i].bits || (i != 0 && i == live(ui, ui.selected))
}

// Drops the text selection, if any.
@(private)
clear_text_selection :: proc(ui: ^UI) {
	spread_clear(ui)
	i := live(ui, ui.selected)
	if i == 0 do return
	ui.selected = {}
	if is_editor(ui, i) { // a document's: the caret stays where it began
		ui.nodes[i].caret = ui.nodes[i].anchor
		return
	}
	ui.nodes[i].caret = 0
	ui.nodes[i].anchor = 0
	ui.dirty += {.Paint}
}

// Selects from byte offset `from` of text `i` to `to` of text `j` (offsets in
// their content).
@(private)
select_texts :: proc(ui: ^UI, i: u32, from: int, j: u32, to: int) {
	clear_text_selection(ui)
	ui.selected = handle(ui, i)
	ui.nodes[i].anchor, ui.nodes[i].caret = i32(from), i32(to if i == j else from)
	if i != j do spread_to(ui, i, j, to)
	ui.dirty += {.Paint}
}

// The text of node `i` changed: its offsets no longer point where they did.
// The selection goes when it ended there; a text between its ends stays
// selected whole.
@(private)
selection_text_changed :: proc(ui: ^UI, i: u32) {
	if i == 0 || !in_text_selection(ui, i) do return
	if i == live(ui, ui.selected) || i == live(ui, ui.spread.to) {
		clear_text_selection(ui)
	} else {
		ui.spread.stale = true
	}
}

// Moves the end of the selection that began in text `i` to window point
// `pos`: into the text there, or the nearest one.
@(private)
drag_text_selection :: proc(ui: ^UI, i: u32, pos: [2]f32) {
	if i != live(ui, ui.selected) {
		ui.selecting = {} // the selection was dropped under the drag (its text changed): the drag is over
		return
	}
	j: u32
	over: bool
	if field_opts(ui, i).document != {} do j, over = document_near(ui, i, pos)
	else do j, over = text_near(ui, i, pos)
	if j == 0 do j = i
	if j == i {
		spread_clear(ui)
		if ui.nodes[i].style.user_select == .All {
			ui.nodes[i].anchor, ui.nodes[i].caret = 0, i32(len(content_text(ui, i)))
			return
		}
		anchor, caret := drag_range(ui, i, content_text(ui, i), offset_at(ui, i, pos, ui.press_clicks >= 2))
		if anchor == ui.nodes[i].anchor && caret == ui.nodes[i].caret do return
		ui.nodes[i].anchor, ui.nodes[i].caret = anchor, caret
		ui.dirty += {.Paint}
		return
	}
	at: int
	// Whether the point is before its first line or past its last, in its own space.
	p, r := to_local(ui, j, pos), ui.nodes[j].rect
	above, below := p.y < r.y, p.y >= r.y + r.h
	if vertical_text(ui, j) {
		above, below = p.x < r.x, p.x >= r.x + r.w
		if m := ui.nodes[j].style.writing_mode; m == .Vertical_Rl || m == .Sideways_Rl do above, below = below, above
	}
	switch {
	case ui.nodes[j].style.user_select == .All:
		at = len(content_text(ui, j)) if text_before(ui, i, j) else 0
	case !over && below: at = len(content_text(ui, j)) // past its last line: all of it
	case !over && above: at = 0
	case:                at = offset_at(ui, j, pos, ui.press_clicks >= 2)
	}
	if ui.press_clicks >= 2 {
		// By words, or texts: those the ends are in, whole.
		began := press_unit_in(ui, content_text(ui, i))
		after := text_before(ui, i, j)
		if !(!over && (above || below)) do at = int(select_unit(ui, j, content_text(ui, j), at, ui.press_clicks)[1 if after else 0])
		ui.nodes[i].anchor = began[0 if after else 1]
	}
	if j == live(ui, ui.spread.to) && int(ui.nodes[j].caret) == at do return
	spread_to(ui, i, j, at)
}

// Brings a selection over several texts up to date with the tree: those that
// came between its ends are in it, those that went are not. Without an end it
// is gone. The app hears of it when other parts are in it.
@(private)
spread_sync :: proc(ui: ^UI) {
	s := &ui.spread
	if s.to == {} || (s.gen == ui.tree_gen && !s.stale) do return
	i, j := live(ui, ui.selected), live(ui, s.to)
	if i == 0 || j == 0 {
		clear_text_selection(ui)
		return
	}
	told := len(ui.events)
	was := make([]Node, len(s.parts), context.temp_allocator)
	copy(was, s.parts[:])
	spread_to(ui, i, j, int(ui.nodes[j].caret))
	if len(s.parts) != len(was) do return
	for node, k in s.parts do if node != was[k] do return
	resize(&ui.events, told)
}

// The selection runs from the anchor of text `i` to offset `at` of another
// text, `j`.
@(private)
spread_to :: proc(ui: ^UI, i, j: u32, at: int) {
	spread_clear(ui)
	s := &ui.spread
	if s.parts == nil do s.parts = make([dynamic]Node, ui.allocator)
	s.to, s.gen, s.stale, s.document = handle(ui, j), ui.tree_gen, false, field_opts(ui, i).document != {}
	on := false
	if !(document_between(ui, i, j, &s.parts) if s.document else texts_between(ui, selection_scope(ui, i), i, j, &on, &s.parts)) {
		// An end is out of reach (hidden, or in what takes presses now).
		clear(&s.parts)
		clear_text_selection(ui)
		return
	}
	forward := len(s.parts) > 0 && s.parts[0].index == i
	for node in s.parts {
		k := node.index
		n := i32(len(content_text(ui, k)))
		from, to := i32(0), n
		if !forward do from, to = n, 0
		if k == i && ui.nodes[i].style.user_select != .All do from = ui.nodes[i].anchor // (one selected whole: from its far end)
		if k == j do to = i32(at)
		ui.nodes[k].anchor, ui.nodes[k].caret = from, to
		set_bit(ui, k, .Selected, true)
	}
	if s.document do document_told(ui, ui.selected)
	ui.dirty += {.Paint}
}

// The parts of a document from `i` to `j`, in either order, both in.
@(private = "file")
document_between :: proc(ui: ^UI, i, j: u32, out: ^[dynamic]Node) -> bool {
	on := false
	for k in document_parts(ui, i) {
		end := k == i || k == j
		if on || end do append(out, handle(ui, k))
		if end && on do return true
		on ||= end
	}
	return false
}

// Back to the text the selection began in alone, none of it selected.
@(private)
spread_clear :: proc(ui: ^UI) {
	s := &ui.spread
	if s.to == {} do return
	first := live(ui, ui.selected)
	for node in s.parts {
		k := live(ui, node)
		if k == 0 do continue
		set_bit(ui, k, .Selected, false)
		if k != first do ui.nodes[k].anchor = 0
		ui.nodes[k].caret = ui.nodes[k].anchor
	}
	clear(&s.parts)
	s.to = {}
	if s.document do document_told(ui, ui.selected)
	ui.dirty += {.Paint}
}

// What a selection that begins in text `i` can reach: the open dialog,
// popover or menu it is in, else the window but for those.
@(private)
selection_scope :: proc(ui: ^UI, i: u32) -> u32 {
	for n := i; n != 0; n = ui.nodes[n].parent do if is_overlay_kind(ui.nodes[n].kind) do return n
	return ui.root
}

@(private)
is_overlay_kind :: proc(k: Kind) -> bool {
	#partial switch k {
	case .Dialog, .Popover, .Menu, .Tooltip: return true
	}
	return false
}

// Whether a selection goes into child `c` of its scope: not into what is not
// shown, a control or a clickable box (they take the press), the title bar,
// or an overlay.
@(private)
selection_enters :: proc(ui: ^UI, c: u32) -> bool {
	n := &ui.nodes[c]
	if n.style.display == .None || .Generated in n.flags || c == live(ui, ui.titlebar) do return false
	if is_overlay_kind(n.kind) || is_clickable_box(ui, c) do return false
	#partial switch n.kind {
	case .Col, .Row, .List, .Tabs, .Tab_Panel, .Text: return true
	}
	return false
}

// Whether text `c`, which a selection comes to, is part of it.
@(private)
selection_takes :: proc(ui: ^UI, c: u32) -> bool {
	return selectable(ui, c) && !is_rich(ui, c) && ui.nodes[c].style.visibility != .Hidden
}

// Adds the texts from `i` to `j` (in either order, both in) below `top`; true
// once it met both.
@(private)
texts_between :: proc(ui: ^UI, top, i, j: u32, on: ^bool, out: ^[dynamic]Node) -> bool {
	for c := ui.nodes[top].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if !selection_enters(ui, c) do continue
		if ui.nodes[c].kind != .Text {
			if texts_between(ui, c, i, j, on, out) do return true
			continue
		}
		end := c == i || c == j
		if (on^ || end) && (end || selection_takes(ui, c)) do append(out, handle(ui, c))
		if end {
			if on^ do return true
			on^ = true
		}
	}
	return false
}

// Whether a selection begun in text `i` can go to text `j`.
@(private)
text_reached :: proc(ui: ^UI, i, j: u32) -> bool {
	scope := selection_scope(ui, i)
	if selection_scope(ui, j) != scope do return false
	for n := j; n != 0 && n != scope; n = ui.nodes[n].parent do if !selection_enters(ui, n) do return false
	return true
}

// Whether text `i` comes before text `j` in the document.
@(private)
text_before :: proc(ui: ^UI, i, j: u32) -> bool {
	list := make([dynamic]Node, context.temp_allocator)
	on := false
	if field_opts(ui, i).document != {} do document_between(ui, i, j, &list)
	else do texts_between(ui, selection_scope(ui, i), i, j, &on, &list)
	return len(list) > 0 && list[0].index == i
}

// The text a selection begun in `i` reaches at window point `pos`: the one
// under it (`over`), else the nearest; 0 for none.
@(private)
text_near :: proc(ui: ^UI, i: u32, pos: [2]f32) -> (text: u32, over: bool) {
	if h := text_owner(ui, hit_test(ui, pos)); h != 0 && ui.nodes[h].kind == .Text && selection_takes(ui, h) && text_reached(ui, i, h) do return h, true
	nearest :: proc(ui: ^UI, top: u32, xf: Affine, pos: [2]f32, best: ^f32, text: ^u32) {
		for c := ui.nodes[top].first_child; c != 0; c = ui.nodes[c].next_sibling {
			if !selection_enters(ui, c) do continue
			m := xf
			if is_transformed(ui, ui.nodes[c].style) do m = raster.affine_mul(xf, node_matrix(ui, c, 1))
			if ui.nodes[c].kind != .Text {
				nearest(ui, c, m, pos, best, text)
				continue
			}
			if !selection_takes(ui, c) do continue
			r := ui.nodes[c].rect
			if m != raster.IDENTITY do r = xf_bounds(m, r)
			dx, dy := max(r.x - pos.x, pos.x - (r.x + r.w), 0), max(r.y - pos.y, pos.y - (r.y + r.h), 0)
			if d := dx * dx + dy * dy; d < best^ do best^, text^ = d, c
		}
	}
	best := max(f32)
	scope := selection_scope(ui, i)
	nearest(ui, scope, full_xf(ui, scope, 1), pos, &best, &text)
	return text, false
}

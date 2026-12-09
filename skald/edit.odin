package skald

import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

// Editing in the focused input: caret and selection, word moves, clipboard,
// undo, IME composition. The value lives in the node's `text`; caret and
// anchor are byte offsets at rune boundaries. Every change of the value from
// the user produces a Change event; Enter produces a Submit event.

Edit_Kind :: enum u8 {
	None,
	Typing,   // consecutive typing is one undo step
	Deleting, // so are consecutive deletions
	Other,
}

Undo_Step :: struct {
	text:          string,
	caret, anchor: i32,
}

// Types `text` into the focused input, replacing the selection, as typing on
// the keyboard does (committed IME text arrives here too). Line breaks and
// other control characters are dropped. Returns false when no input is
// focused.
text_input :: proc(ui: ^UI, text: string) -> bool {
	update(ui)
	i := focused_input(ui)
	if i == 0 do return false
	record_text(ui, text)
	end_preedit(ui)
	clean := single_line(text)
	if clean != "" do replace_selection(ui, i, clean, .Typing)
	return true
}

// Shows `text` as the IME composition at the caret of the focused input,
// without changing its value; "" ends the composition. `cursor` is a byte
// offset into `text` (-1 = its end).
set_preedit :: proc(ui: ^UI, text: string, cursor := -1) {
	if focused_input(ui) == 0 do return
	if text != ui.preedit {
		delete(ui.preedit, ui.allocator)
		ui.preedit = clone(text, ui.allocator)
	}
	ui.preedit_cursor = i32(len(text)) if cursor < 0 || cursor > len(text) else i32(cursor)
	ui.dirty += {.Paint}
}

// Caret and anchor of an input as byte offsets into its value; the selection
// runs between them.
selection :: proc(ui: ^UI, node: Node, loc := #caller_location) -> (caret, anchor: int) {
	i := index_of(ui, node, loc)
	return int(ui.nodes[i].caret), int(ui.nodes[i].anchor)
}

// Selects from `anchor` to `caret` (byte offsets, clamped and moved back to
// rune boundaries). Equal offsets place the caret.
set_selection :: proc(ui: ^UI, node: Node, anchor, caret: int, loc := #caller_location) {
	i := index_of(ui, node, loc)
	text := ui.nodes[i].text
	ui.nodes[i].anchor = i32(rune_start(text, clamp(anchor, 0, len(text))))
	ui.nodes[i].caret = i32(rune_start(text, clamp(caret, 0, len(text))))
	ui.last_edit = .None
	ui.dirty += {.Paint}
}

@(private)
focused_input :: proc(ui: ^UI) -> u32 {
	i := ui.focused
	if i == 0 || ui.nodes[i].kind != .Input || .Disabled in ui.nodes[i].flags do return 0
	return i
}

@(private)
end_preedit :: proc(ui: ^UI) {
	if ui.preedit == "" do return
	delete(ui.preedit, ui.allocator)
	ui.preedit = ""
	ui.preedit_cursor = 0
	ui.dirty += {.Paint}
}

@(private)
clear_undo :: proc(ui: ^UI) {
	for s in ui.undo do delete(s.text, ui.allocator)
	for s in ui.redo do delete(s.text, ui.allocator)
	clear(&ui.undo)
	clear(&ui.redo)
	ui.last_edit = .None
}

// Editing keys of the focused input. Returns true when the key was used, so
// it does not reach the app.
@(private)
edit_key :: proc(ui: ^UI, i: u32, key: Key, mods: Mods) -> bool {
	text := ui.nodes[i].text
	caret := int(ui.nodes[i].caret)
	anchor := int(ui.nodes[i].anchor)
	lo, hi := min(caret, anchor), max(caret, anchor)
	shift := .Shift in mods
	word := WORD_MOD in mods
	others := mods - {.Shift, WORD_MOD}

	#partial switch key {
	case .Left, .Right:
		if others != {} do return false
		dir := -1 if key == .Left else 1
		target: int
		switch {
		case word:            target = word_boundary(text, caret, dir)
		case lo != hi && !shift: target = lo if dir < 0 else hi
		case dir < 0:         target = prev_rune(text, caret)
		case:                 target = next_rune(text, caret)
		}
		move_caret(ui, i, target, shift)
		return true

	case .Home, .End:
		if others != {} || word do return false
		move_caret(ui, i, 0 if key == .Home else len(text), shift)
		return true

	case .Backspace, .Delete:
		if others != {} do return false
		if lo == hi {
			dir := -1 if key == .Backspace else 1
			to: int
			switch {
			case word:     to = word_boundary(text, caret, dir)
			case dir < 0:  to = prev_rune(text, caret)
			case:          to = next_rune(text, caret)
			}
			lo, hi = min(caret, to), max(caret, to)
		}
		if lo != hi do replace_range(ui, i, lo, hi, "", .Deleting)
		return true

	case .Enter:
		if mods != {} do return false
		append(&ui.events, Event{kind = .Submit, node = handle(ui, i)})
		return true
	}

	if mods == {PRIMARY_MOD} || mods == {PRIMARY_MOD, .Shift} {
		#partial switch key {
		case .A:
			if shift do break
			ui.nodes[i].anchor = 0
			ui.nodes[i].caret = i32(len(text))
			ui.last_edit = .None
			ui.dirty += {.Paint}
			return true
		case .C, .X:
			if shift do break
			if lo != hi {
				clipboard_set(ui, text[lo:hi])
				if key == .X do replace_range(ui, i, lo, hi, "", .Other)
			}
			return true
		case .V:
			if shift do break
			if pasted := single_line(clipboard_get(ui)); pasted != "" do replace_selection(ui, i, pasted, .Other)
			return true
		case .Z:
			if shift {
				undo_redo(ui, i, &ui.redo, &ui.undo)
			} else {
				undo_redo(ui, i, &ui.undo, &ui.redo)
			}
			return true
		case .Y:
			if shift || ODIN_OS == .Darwin do break
			undo_redo(ui, i, &ui.redo, &ui.undo)
			return true
		}
	}

	// Printable keys type text, which arrives through `text_input`; they never
	// reach the app as Key events while an input is focused.
	return is_printable_key(key) && mods & TYPING_BLOCKERS == {}
}

// Modifiers that turn a printable key into a shortcut instead of typing.
@(private)
TYPING_BLOCKERS :: Mods{.Ctrl, .Super} when ODIN_OS == .Darwin else Mods{.Ctrl, .Alt, .Super}

@(private)
move_caret :: proc(ui: ^UI, i: u32, to: int, extend: bool) {
	ui.nodes[i].caret = i32(to)
	if !extend do ui.nodes[i].anchor = i32(to)
	ui.last_edit = .None
	ui.dirty += {.Paint}
}

@(private)
replace_selection :: proc(ui: ^UI, i: u32, insert: string, kind: Edit_Kind) {
	caret, anchor := int(ui.nodes[i].caret), int(ui.nodes[i].anchor)
	replace_range(ui, i, min(caret, anchor), max(caret, anchor), insert, kind)
}

// Replaces text[from:to] with `insert`, records undo, puts the caret after the
// insertion and reports a Change event.
@(private)
replace_range :: proc(ui: ^UI, i: u32, from, to: int, insert: string, kind: Edit_Kind) {
	old := ui.nodes[i].text
	if kind != ui.last_edit || kind == .Other {
		append(&ui.undo, Undo_Step{clone(old, ui.allocator), ui.nodes[i].caret, ui.nodes[i].anchor})
	}
	for s in ui.redo do delete(s.text, ui.allocator)
	clear(&ui.redo)
	ui.last_edit = kind

	ui.nodes[i].text = strings.concatenate({old[:from], insert, old[to:]}, ui.allocator)
	ui.nodes[i].caret = i32(from + len(insert))
	ui.nodes[i].anchor = ui.nodes[i].caret
	value_changed(ui, i, old)
	delete(old, ui.allocator)
}

@(private)
undo_redo :: proc(ui: ^UI, i: u32, from, to: ^[dynamic]Undo_Step) {
	if len(from) == 0 do return
	step := pop(from)
	append(to, Undo_Step{ui.nodes[i].text, ui.nodes[i].caret, ui.nodes[i].anchor})
	old := ui.nodes[i].text
	ui.nodes[i].text = step.text
	ui.nodes[i].caret = step.caret
	ui.nodes[i].anchor = step.anchor
	ui.last_edit = .None
	value_changed(ui, i, old)
}

@(private)
value_changed :: proc(ui: ^UI, i: u32, old: string) {
	ui.dirty += {.Layout, .Paint}
	if (old == "") != (ui.nodes[i].text == "") do ui.dirty += {.Style} // :placeholder-shown
	append(&ui.events, Event{kind = .Change, node = handle(ui, i)})
}

// --- mouse selection (inputs and text nodes) ------------------------------------

// Places the caret (1 click), selects a word (2) or everything (3+) at
// window point `pos`. Text nodes with `user-select: all` select everything.
@(private)
select_at :: proc(ui: ^UI, i: u32, pos: [2]f32, clicks: int) {
	at := offset_at(ui, i, pos)
	text := ui.nodes[i].text
	switch {
	case clicks >= 3 || (ui.nodes[i].kind == .Text && ui.nodes[i].style.user_select == .All):
		ui.nodes[i].anchor = 0
		ui.nodes[i].caret = i32(len(text))
	case clicks == 2:
		lo, hi := at, at
		for lo > 0 {
			r, size := utf8.decode_last_rune_in_string(text[:lo])
			if !is_word_rune(r) do break
			lo -= size
		}
		for hi < len(text) {
			r, size := utf8.decode_rune_in_string(text[hi:])
			if !is_word_rune(r) do break
			hi += size
		}
		if lo == hi do hi = next_rune(text, hi)
		ui.nodes[i].anchor = i32(lo)
		ui.nodes[i].caret = i32(hi)
	case:
		ui.nodes[i].anchor = i32(at)
		ui.nodes[i].caret = i32(at)
	}
	ui.last_edit = .None
	ui.dirty += {.Paint}
}

// Mouse drag with the button held: moves the caret, keeping the anchor.
@(private)
select_drag :: proc(ui: ^UI, i: u32, pos: [2]f32) {
	if ui.nodes[i].kind == .Text && ui.nodes[i].style.user_select == .All do return
	at := i32(offset_at(ui, i, pos))
	if at == ui.nodes[i].caret do return
	ui.nodes[i].caret = at
	ui.dirty += {.Paint}
}

// Text nodes whose text the mouse can select: `user-select` other than none.
@(private)
selectable :: proc(ui: ^UI, i: u32) -> bool {
	return ui.nodes[i].kind == .Text && ui.nodes[i].text != "" && ui.nodes[i].style.user_select != .None
}

// Drops the text node selection, if any.
@(private)
clear_text_selection :: proc(ui: ^UI) {
	i := ui.selected
	if i == 0 do return
	ui.selected = 0
	ui.nodes[i].caret = 0
	ui.nodes[i].anchor = 0
	ui.dirty += {.Paint}
}

// The selected text of the selected text node, or "".
@(private)
selected_text :: proc(ui: ^UI) -> string {
	i := ui.selected
	if i == 0 do return ""
	a, b := int(ui.nodes[i].anchor), int(ui.nodes[i].caret)
	return ui.nodes[i].text[min(a, b):max(a, b)]
}

// --- geometry -------------------------------------------------------------------

// Content box of a node in logical px.
@(private)
input_content :: proc(ui: ^UI, i: u32) -> Rect {
	r := ui.nodes[i].rect
	s := &ui.nodes[i].style
	return Rect {
		r.x + s.border_width[3] + s.padding[3],
		r.y + s.border_width[0] + s.padding[0],
		r.w - s.border_width[1] - s.border_width[3] - s.padding[1] - s.padding[3],
		r.h - s.border_width[0] - s.border_width[2] - s.padding[0] - s.padding[2],
	}
}

// Width of text[:offset] in logical px at the node's font.
@(private)
input_text_x :: proc(ui: ^UI, i: u32, text: string, offset: int) -> f32 {
	s := &ui.nodes[i].style
	face := &ui.fonts.faces[face_for(ui, s.font, s.font_weight)]
	return line_width(face, face.em_scale * s.font_size, text[:offset])
}

// One line of a text node as laid out: its byte range and top-left corner in
// logical px (mirrors paint_text).
@(private)
Text_Line :: struct {
	start, end: int,
	x, y:       f32,
}

@(private)
text_lines :: proc(ui: ^UI, i: u32) -> (lines: []Text_Line, line_h: f32) {
	s := &ui.nodes[i].style
	face := &ui.fonts.faces[face_for(ui, s.font, s.font_weight)]
	scale := face.em_scale * s.font_size
	line_h = line_height_px(face, s)
	content := input_content(ui, i)
	text := ui.nodes[i].text
	out := make([dynamic]Text_Line, context.temp_allocator)
	start := 0
	for {
		nl := strings.index_byte(text[start:], '\n')
		end := len(text) if nl < 0 else start + nl
		x := content.x
		switch s.text_align {
		case .Start:
		case .Center: x += (content.w - line_width(face, scale, text[start:end])) / 2
		case .End:    x += content.w - line_width(face, scale, text[start:end])
		}
		append(&out, Text_Line{start, end, x, content.y + f32(len(out)) * line_h})
		if nl < 0 do break
		start = end + 1
	}
	return out[:], line_h
}

// Byte offset of the rune boundary in `line` nearest to `x` (from the line's start).
@(private)
nearest_offset :: proc(ui: ^UI, i: u32, line: string, x: f32) -> int {
	prev_x: f32
	for off := 0; off < len(line); {
		next := next_rune(line, off)
		next_x := input_text_x(ui, i, line, next)
		if x < (prev_x + next_x) / 2 do return off
		prev_x = next_x
		off = next
	}
	return len(line)
}

// Byte offset in the node's text nearest to window point `pos`.
@(private)
offset_at :: proc(ui: ^UI, i: u32, pos: [2]f32) -> int {
	text := ui.nodes[i].text
	if ui.nodes[i].kind == .Input {
		return nearest_offset(ui, i, text, pos.x - input_content(ui, i).x + ui.nodes[i].scroll_x)
	}
	lines, line_h := text_lines(ui, i)
	k := clamp(int((pos.y - lines[0].y) / line_h), 0, len(lines) - 1)
	l := lines[k]
	return l.start + nearest_offset(ui, i, text[l.start:l.end], pos.x - l.x)
}

// What the input shows: its value with the IME composition at the caret.
@(private)
display_text :: proc(ui: ^UI, i: u32) -> (text: string, caret: int) {
	value := ui.nodes[i].text
	caret = int(ui.nodes[i].caret)
	if i != ui.focused || ui.preedit == "" do return value, caret
	return strings.concatenate({value[:caret], ui.preedit, value[caret:]}, context.temp_allocator), caret + int(ui.preedit_cursor)
}

// Keeps the caret of the focused input in view and every input's scroll in
// range. Runs after layout.
@(private)
scroll_inputs :: proc(ui: ^UI) {
	for i in 1 ..< u32(len(ui.nodes)) {
		if .Alive not_in ui.nodes[i].flags || ui.nodes[i].kind != .Input do continue
		text, caret := display_text(ui, i)
		width := input_content(ui, i).w
		total := input_text_x(ui, i, text, len(text))
		s := ui.nodes[i].scroll_x
		if i == ui.focused {
			cx := input_text_x(ui, i, text, caret)
			if cx - s > width - 1 do s = cx - width + 1 // room for the 1px caret
			if cx - s < 0 do s = cx
		}
		ui.nodes[i].scroll_x = clamp(s, 0, max(0, total - width + 1))
	}
}

// --- text helpers ---------------------------------------------------------------

@(private)
is_word_rune :: proc(r: rune) -> bool {
	return unicode.is_letter(r) || unicode.is_digit(r) || r == '_'
}

@(private)
prev_rune :: proc(text: string, at: int) -> int {
	if at <= 0 do return 0
	_, size := utf8.decode_last_rune_in_string(text[:at])
	return at - size
}

@(private)
next_rune :: proc(text: string, at: int) -> int {
	if at >= len(text) do return len(text)
	_, size := utf8.decode_rune_in_string(text[at:])
	return at + size
}

@(private)
rune_start :: proc(text: string, at: int) -> int {
	p := at
	for p > 0 && p < len(text) && !utf8.rune_start(text[p]) do p -= 1
	return p
}

// Next word edge in direction `dir`: left goes to the start of the previous
// word, right to the end of the next one.
@(private)
word_boundary :: proc(text: string, at: int, dir: int) -> int {
	p := at
	if dir < 0 {
		for p > 0 {
			r, size := utf8.decode_last_rune_in_string(text[:p])
			if is_word_rune(r) do break
			p -= size
		}
		for p > 0 {
			r, size := utf8.decode_last_rune_in_string(text[:p])
			if !is_word_rune(r) do break
			p -= size
		}
		return p
	}
	for p < len(text) {
		r, size := utf8.decode_rune_in_string(text[p:])
		if is_word_rune(r) do break
		p += size
	}
	for p < len(text) {
		r, size := utf8.decode_rune_in_string(text[p:])
		if !is_word_rune(r) do break
		p += size
	}
	return p
}

// `s` without control characters (line breaks, tabs), as a single line.
@(private)
single_line :: proc(s: string) -> string {
	clean := true
	for r in s do if r < 0x20 || r == 0x7f do clean = false
	if clean do return s
	b := strings.builder_make(context.temp_allocator)
	for r in s do if r >= 0x20 && r != 0x7f do strings.write_rune(&b, r)
	return strings.to_string(b)
}

// --- clipboard ----------------------------------------------------------------------

// The system clipboard while a window is open; an in-memory one otherwise, so
// windowless runs stay deterministic and never touch the user's clipboard.
@(private)
clipboard_get :: proc(ui: ^UI) -> string {
	if window_is_open(ui) do return window_clipboard_get()
	return ui.clipboard
}

@(private)
clipboard_set :: proc(ui: ^UI, text: string) {
	if window_is_open(ui) {
		window_clipboard_set(text)
		return
	}
	delete(ui.clipboard, ui.allocator)
	ui.clipboard = clone(text, ui.allocator)
}

package gler

import "core:math"
import raster "raster"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

// Editing in the focused input: caret and selection, word moves, clipboard,
// undo, IME composition. The value lives in the node's `text` (an editable
// paragraph's in its spans: rich_edit.odin, `edit_value`); caret and anchor
// are byte offsets at rune boundaries. Every change of the value from the
// user produces a Change event; Enter produces a Submit event.

@(private)
Edit_Kind :: enum u8 {
	None,
	Typing,   // consecutive typing is one undo step
	Deleting, // so are consecutive deletions
	Other,
}

@(private)
Undo_Step :: struct {
	text:          string,
	caret, anchor: i32,
	spans:         []Rich_Seg, // an editable paragraph's spans (its text is theirs), owned
	// `partial`: `text` goes in place of value[at:at + cut], the value being
	// the one the field has when the step's turn comes (step_shrink). Else
	// it is the whole one: the last step's, while the edit it began goes on.
	partial:       bool,
	at, cut:       i32,
}

// What a field is beyond its value, for the fields that have any (UI.fields;
// the others take none of the work below).
@(private)
Field_Opts :: struct {
	password:   bool, // an input that shows its value masked (PASSWORD_MASK per grapheme)
	read_only:  bool, // focusable, selectable and copyable, not editable
	max_length: i32,  // graphemes the user can make the value hold; 0 = any
	rich:       bool, // a text node (para) edited as rich text (set_editable)
	purpose:    Input_Purpose,
}

// What an input is for: the keyboard a phone shows for it, and whether that
// corrects and capitalizes what is typed. It checks nothing: the app reads any
// text.
Input_Purpose :: enum u8 {
	Text,
	Number,  // whole, maybe negative
	Decimal,
	Email,
	Url,
	Search,
	Phone,
}

// What a password input shows for each grapheme of its value.
@(private)
PASSWORD_MASK :: "•"

// Makes input `node` a password field, or a plain one again: it shows a
// PASSWORD_MASK per grapheme of its value (also in `tree`, `dump`,
// screenshots and to assistive technology, which knows it as a password
// field), its text cannot be copied or cut, word moves and double clicks
// take the whole value, the IME stays off, and a recording leaves out what is
// typed into it. `get_text` reads the real value.
set_password :: proc(ui: ^UI, node: Node, on: bool, loc := #caller_location) {
	i := index_of(ui, node, loc)
	assert(ui.nodes[i].kind == .Input, "gler: only an input can be a password field", loc)
	o := field_opts(ui, i)
	if o.password == on do return
	o.password = on
	set_field_opts(ui, i, o)
	if i == live(ui, ui.focused) do end_preedit(ui)
	mark_layout(ui, i)
	ui.dirty += {.Paint}
}

// Makes input or textarea `node` read-only, or editable again: it still
// takes focus, its text can be selected and copied, but typing, pasting,
// deleting, `fill`, `type` and assistive technology cannot change it (the app
// still can: `set_text`). CSS matches it as :read-only (an editable,
// enabled field is :read-write). Keys that would type in it reach the app.
set_read_only :: proc(ui: ^UI, node: Node, on: bool, loc := #caller_location) {
	i := index_of(ui, node, loc)
	assert(is_field(ui.nodes[i].kind), "gler: only an input or a textarea can be read-only", loc)
	o := field_opts(ui, i)
	if o.read_only == on do return
	o.read_only = on
	set_field_opts(ui, i, o)
	if i == live(ui, ui.focused) do end_preedit(ui)
	restyle_state(ui, i, {.Read_Only, .Read_Write})
	ui.dirty += {.Paint} // the caret
}

// Limits what the user can make input or textarea `node` hold to `graphemes`
// grapheme clusters (characters as they show: an emoji with its modifiers,
// a letter with its accents; 0 = no limit). Typed, pasted and composed text
// (an IME's commit), `fill`, `type` and assistive technology are cut to
// fit; the app's own `set_text` is not, and a value longer than the limit
// takes no more until it is shorter.
set_max_length :: proc(ui: ^UI, node: Node, graphemes: int, loc := #caller_location) {
	i := index_of(ui, node, loc)
	assert(is_field(ui.nodes[i].kind), "gler: only an input or a textarea has a max length", loc)
	o := field_opts(ui, i)
	o.max_length = i32(clamp(graphemes, 0, int(max(i32))))
	set_field_opts(ui, i, o)
}

// Says what input `node` is for (Input_Purpose).
set_input_purpose :: proc(ui: ^UI, node: Node, purpose: Input_Purpose, loc := #caller_location) {
	i := index_of(ui, node, loc)
	assert(ui.nodes[i].kind == .Input, "gler: only an input has a purpose", loc)
	o := field_opts(ui, i)
	o.purpose = purpose
	set_field_opts(ui, i, o)
}

// The purpose of the field that has the focus, for hosts with a loop of their
// own, beside `text_input_mode`.
// Internal: may change in any release.
input_purpose :: proc(ui: ^UI) -> Input_Purpose {
	i := focused_input(ui)
	return field_opts(ui, i).purpose if i != 0 else .Text
}

// Field `i`'s options (none for most).
@(private)
field_opts :: #force_inline proc(ui: ^UI, i: u32) -> Field_Opts {
	if len(ui.fields) == 0 do return {}
	return ui.fields[i]
}

@(private)
set_field_opts :: proc(ui: ^UI, i: u32, o: Field_Opts) {
	if o == {} {
		delete_key(&ui.fields, i)
		return
	}
	if ui.fields == nil do ui.fields = make(map[u32]Field_Opts, ui.allocator)
	ui.fields[i] = o
}

// A new field's options, from its Desc.
@(private)
field_opts_init :: proc(ui: ^UI, i: u32, desc: Desc) {
	if !is_field(desc.kind) || (!desc.password && !desc.read_only && desc.max_length <= 0 && desc.purpose == .Text) do return
	assert(!desc.password || desc.kind == .Input, "gler: only an input can be a password field")
	set_field_opts(ui, i, {password = desc.password, read_only = desc.read_only, max_length = i32(clamp(desc.max_length, 0, int(max(i32)))), purpose = desc.purpose})
}

// Whether the user can change field `i`.
@(private)
is_editable :: #force_inline proc(ui: ^UI, i: u32) -> bool {
	return !field_opts(ui, i).read_only
}

// What the platform's text input is for while field `i` has focus
// (window_set_text_input, text_input_mode).
Text_Input :: enum u8 {
	Off,       // no field has focus
	Text,      // an editable field: the IME places its candidates at the caret (ime_area)
	Password,  // a password field: typed text, no IME, suggestions or history
	Read_Only, // a read-only field: focused, but nothing types in it (the IME stays off)
}

// What the platform's text input is for now: for hosts with a loop of their
// own, beside `ime_area`.
// Internal: may change in any release.
text_input_mode :: proc(ui: ^UI) -> Text_Input {
	i := focused_input(ui)
	if i == 0 do return .Off
	o := field_opts(ui, i)
	return .Read_Only if o.read_only else .Password if o.password else .Text
}

// The graphemes in `s`.
@(private)
grapheme_count :: proc(ui: ^UI, s: string) -> int {
	n := 0
	for b in grapheme_bounds(ui, s)[1:] do if b do n += 1
	return n
}

// Of `insert` replacing old[from:to] in field `i`, what fits its max length:
// all of it when the result holds no more graphemes than that, else its
// first graphemes as far as they fit (none when the rest of the value has
// them all already).
@(private)
fit_max_length :: proc(ui: ^UI, i: u32, old: string, from, to: int, insert: string) -> string {
	limit := int(field_opts(ui, i).max_length)
	if limit <= 0 || insert == "" do return insert
	joined :: proc(old: string, from, to: int, insert: string) -> string {
		return strings.concatenate({old[:from], insert, old[to:]}, context.temp_allocator)
	}
	if grapheme_count(ui, joined(old, from, to, insert)) <= limit do return insert
	room := limit - grapheme_count(ui, joined(old, from, to, ""))
	if room <= 0 do return ""
	bounds := grapheme_bounds(ui, insert)
	end, k := 0, 0
	for p in 1 ..< len(insert) {
		if !bounds[p] do continue
		k += 1
		end = p
		if k == room do break
	}
	// Joined with what is around it a cut can count more (rarely): fewer
	// then.
	for end > 0 && grapheme_count(ui, joined(old, from, to, insert[:end])) > limit do end = prev_grapheme(ui, insert, end)
	return insert[:end]
}

// What password field `i` shows of `text` (its value): a PASSWORD_MASK per
// grapheme.
@(private)
masked :: proc(ui: ^UI, text: string) -> string {
	return strings.repeat(PASSWORD_MASK, grapheme_count(ui, text), context.temp_allocator)
}

// The offset in a password field's mask of byte `at` of its value `text`.
@(private)
mask_offset :: proc(ui: ^UI, text: string, at: int) -> int {
	n := 0
	bounds := grapheme_bounds(ui, text)
	for p in 1 ..= min(at, len(text)) do if bounds[p] do n += 1
	return n * len(PASSWORD_MASK)
}

// The offset in a password field's value `text` of byte `at` of its mask.
@(private)
unmask_offset :: proc(ui: ^UI, text: string, at: int) -> int {
	want := (at + len(PASSWORD_MASK) / 2) / len(PASSWORD_MASK) // the nearest bullet's edge
	if want <= 0 do return 0
	n := 0
	bounds := grapheme_bounds(ui, text)
	for p in 1 ..= len(text) {
		if !bounds[p] do continue
		n += 1
		if n == want do return p
	}
	return len(text)
}

// The offset in what field `i` shows (display_text) of byte `at` of its
// value: a password field's mask has its own.
@(private)
shown_offset :: proc(ui: ^UI, i: u32, at: int) -> int {
	if !field_opts(ui, i).password do return at
	return mask_offset(ui, ui.nodes[i].text, at)
}

// A field's undo history keeps its latest steps, all fields' together at most
// UNDO_MAX_BYTES (the newest step stays whatever its size, so one undo
// always works).
@(private)
UNDO_MAX_STEPS :: 256
@(private)
UNDO_MAX_BYTES :: 8 << 20

// Types `text` into the focused field, replacing the selection, as typing on
// the keyboard does (committed IME text arrives here too). Control
// characters are dropped, and line breaks too except in a textarea; a max
// length cuts it (set_max_length). Returns false when no field is focused,
// or it is read-only.
text_input :: proc(ui: ^UI, text: string) -> bool {
	update(ui)
	i := focused_input(ui)
	if i == 0 || !is_editable(ui, i) do return false
	take_back_altgr(ui)
	record_text(ui, "" if field_opts(ui, i).password else text)
	end_preedit(ui)
	clean := field_value(ui, i, text)
	if clean != "" do replace_selection(ui, i, clean, .Typing)
	if is_rich(ui, i) do bring_into_view(ui, i, caret = true) // a paragraph scrolls in its container
	return true
}

// The caret of editable paragraph `i` (window logical px: 1px across its
// line box; vertical text's mapped from its frame to the window), its rect
// else.
@(private)
caret_rect :: proc(ui: ^UI, i: u32) -> Rect {
	if !is_rich(ui, i) do return ui.nodes[i].rect
	_, caret := display_text(ui, i)
	at := caret + gen_shift(ui, i)
	lines, line_h := text_lines(ui, i)
	l := lines[line_of(lines, at)]
	r := Rect{shown_caret_x(ui, i, field_text(ui, i), l, at), l.y, 1, line_h}
	if f, vertical := frame_of(ui, i, 1); vertical do r = vmap_rect(&f, r)
	return r
}

// The value field `i` edits: an input's or textarea's text, an editable
// paragraph's content (its spans', temp-allocated).
@(private)
edit_value :: #force_inline proc(ui: ^UI, i: u32) -> string {
	return content_text(ui, i) if ui.nodes[i].kind == .Text else ui.nodes[i].text
}

// Whether text node `i` shows its selection: the selected one, or the
// focused editable paragraph (while no composition shows).
@(private)
text_selection_shown :: proc(ui: ^UI, i: u32) -> bool {
	return in_text_selection(ui, i) || (i == live(ui, ui.focused) && ui.preedit == "" && is_rich(ui, i))
}

// Text dropped at window point `pos` on node `hit`: when that is an input or
// textarea the user can edit, it takes focus and the text (as `text_input`
// cleans it, cut to its max length) goes in at the grapheme boundary nearest
// to the drop, selected, as browsers do: one undo step, a Change event.
// Returns false when it did not take it (the drop is reported as a Drop
// event then).
@(private)
drop_text :: proc(ui: ^UI, hit: u32, pos: [2]f32, text: string) -> bool {
	i := text_owner(ui, hit) // an editable paragraph's span: the paragraph
	if !is_editor(ui, i) || !focusable(ui, i) || !is_editable(ui, i) do return false
	clean := field_value(ui, i, text)
	if clean == "" do return false
	set_focus(ui, i, false)
	at := offset_at(ui, i, pos)
	move_caret(ui, i, at, false)
	replace_range(ui, i, at, at, clean, .Other)
	ui.nodes[i].anchor = i32(at)
	return true
}

// Shows `text` as the IME composition at the caret of the focused input,
// without changing its value; "" ends the composition. `cursor` is a byte
// offset into `text` (-1 = its end).
set_preedit :: proc(ui: ^UI, text: string, cursor := -1) {
	if text_input_mode(ui) != .Text do return // a password's and a read-only field's IME is off
	if text != ui.preedit {
		// Cloned before the old one goes: `text` may be a slice of it.
		next := clone(text, ui.allocator)
		delete(ui.preedit, ui.allocator)
		ui.preedit = next
		mark_layout(ui, focused_input(ui)) // the field's lines hold the composition (display_text)
		preedit_span_sync(ui) // in an editable paragraph, a pending style's span shows it
	}
	// The IME cursor sits on a rune boundary of the composition.
	ui.preedit_cursor = i32(len(text)) if cursor < 0 || cursor > len(text) else i32(rune_start(text, cursor))
	ui.dirty += {.Paint}
}

// A host whose IME reports a composition's start and end (the browser's
// composition events) calls this when one starts in the focused field, and
// `commit_composition` with its text when it ends: the text goes into that
// field only if it kept focus all along. A commit that comes after focus
// moved (an app's timer focusing another field without the IME knowing,
// focus going away and back, the field removed) types nothing.
begin_composition :: proc(ui: ^UI) {
	ui.composing = true
	f := focused_input(ui)
	ui.compose_field = handle(ui, f) if f != 0 else {}
}

// Ends the composition shown as the preedit and types `text` (the IME's
// commit) into its field, as `text_input` does, when that field kept focus
// since `begin_composition`; without a composition begun, into the focused
// field. Returns true when it typed it.
commit_composition :: proc(ui: ^UI, text: string) -> bool {
	set_preedit(ui, "")
	composing, field := ui.composing, ui.compose_field
	ui.composing, ui.compose_field = false, {}
	if text == "" do return false
	if composing && (!is_valid(ui, field) || field.index != focused_input(ui)) do return false
	return text_input(ui, text)
}

// Anchor and caret of an input as byte offsets into its value, in the order
// set_selection takes them; the selection runs between them.
@(require_results)
selection :: proc(ui: ^UI, node: Node, loc := #caller_location) -> (anchor, caret: int) {
	i := index_of(ui, node, loc)
	return int(ui.nodes[i].anchor), int(ui.nodes[i].caret)
}

// Selects from `anchor` to `caret` (byte offsets, clamped and moved back to
// rune boundaries). Equal offsets place the caret.
set_selection :: proc(ui: ^UI, node: Node, anchor, caret: int, loc := #caller_location) {
	i := index_of(ui, node, loc)
	text := edit_value(ui, i)
	typing_spend(ui, i)
	ui.nodes[i].anchor = i32(rune_start(text, clamp(anchor, 0, len(text))))
	place_caret(ui, i, rune_start(text, clamp(caret, 0, len(text))))
	ui.last_edit = .None
	ui.caret_goal = -1
	ui.dirty += {.Paint}
}

@(private)
focused_input :: proc(ui: ^UI) -> u32 {
	i := live(ui, ui.focused)
	if i == 0 || !is_editor(ui, i) || .Disabled in ui.nodes[i].flags do return 0
	return i
}

// Where the IME composes for the focused field: its content box (x, y,
// w, h) and the caret's x in it, window px; `active` false with no field
// focused. A textarea gives the caret's line instead of its box; vertical
// text gives the caret itself, its x 0 (the IME shows its candidates
// after the caret, below the area). Through the field's CSS transforms: the
// box of the area as it shows, the caret's x where it shows in it. Hosts
// with a loop of their own read it after an update; Gler's platforms send
// it to the IME on changes.
// Internal: may change in any release.
ime_area :: proc(ui: ^UI) -> (area: [5]i32, active: bool) {
	i := focused_input(ui)
	if i == 0 do return
	line := input_content(ui, i) // logical, in a vertical field's frame
	text, caret := display_text(ui, i)
	x: f32
	if ui.nodes[i].kind == .Textarea {
		lines, line_h := text_lines(ui, i)
		l := lines[line_of(lines, caret)]
		line.y, line.h = l.y, line_h
		x = line_x(ui, i, text, l, caret)
	} else if ui.nodes[i].kind == .Text {
		// An editable paragraph: its caret's line.
		shown := field_text(ui, i)
		at := caret + gen_shift(ui, i)
		lines, line_h := text_lines(ui, i)
		l := lines[line_of(lines, at)]
		line.y, line.h = l.y, line_h
		x = shown_caret_x(ui, i, shown, l, at)
	} else {
		x = line.x + input_shift(ui, i, text) + input_text_x(ui, i, text, caret) - node_ext(ui, i).text_scroll.x
	}
	m := full_xf(ui, i, 1)
	if f, vertical := frame_of(ui, i, 1); vertical {
		top := line.y if ui.nodes[i].kind == .Textarea || ui.nodes[i].kind == .Text else f.band0 // a paragraph's line too
		r := vmap_rect(&f, {x, top, 1, f.lh})
		if m != raster.IDENTITY do r = xf_bounds(m, r)
		return {i32(r.x), i32(r.y), i32(r.w), i32(r.h), 0}, true
	}
	if m != raster.IDENTITY {
		box := xf_bounds(m, line)
		caret := to_screen(ui, i, {x, line.y + line.h / 2})
		return {i32(box.x), i32(box.y), i32(box.w), i32(box.h), i32(clamp(caret.x - box.x, 0, box.w))}, true
	}
	return {i32(line.x), i32(line.y), i32(line.w), i32(line.h), i32(x - line.x)}, true
}

@(private)
end_preedit :: proc(ui: ^UI) {
	preedit_span_drop(ui)
	if ui.preedit == "" do return
	delete(ui.preedit, ui.allocator)
	ui.preedit = ""
	ui.preedit_cursor = 0
	if f := live(ui, ui.focused); f != 0 do mark_layout(ui, f) // its lines held the composition
	else do ui.dirty += {.Layout}
	ui.dirty += {.Paint}
}

// A field's undo and redo steps. A field has one from its first focus or
// edit until it is removed, whatever has the focus meanwhile; `set_text`
// empties it.
@(private)
Undo_History :: struct {
	field:      u32, // node index; it goes with the node (history_free)
	undo, redo: [dynamic]Undo_Step,
	bytes:      int, // what both hold (step_bytes)
}

// Field `i`'s history, nil for none; valid until the next history_make,
// history_push or history_free.
@(private)
history_of :: proc(ui: ^UI, i: u32) -> ^Undo_History {
	#reverse for &h in ui.histories do if h.field == i do return &h
	return nil
}

@(private)
history_make :: proc(ui: ^UI, i: u32) -> ^Undo_History {
	if h := history_of(ui, i); h != nil do return h
	append(&ui.histories, Undo_History{field = i, undo = make([dynamic]Undo_Step, ui.allocator), redo = make([dynamic]Undo_Step, ui.allocator)})
	return &ui.histories[len(ui.histories) - 1]
}

// Adds the state before an edit of field `i`, whose redo steps end there.
// Past UNDO_MAX_BYTES over all fields, those edited longest ago lose their
// steps first, then `i` its oldest ones (never the last, whatever its size).
@(private)
history_push :: proc(ui: ^UI, i: u32, step: Undo_Step) {
	history_make(ui, i)
	for h, k in ui.histories do if h.field == i && k != len(ui.histories) - 1 {
		moved := h
		ordered_remove(&ui.histories, k)
		append(&ui.histories, moved)
		break
	}
	h := &ui.histories[len(ui.histories) - 1]
	steps_clear(ui, h, &h.redo)
	if n := len(h.undo); n > 0 && step.spans == nil && !h.undo[n - 1].partial {
		// What its edits came to is known now.
		h.bytes -= step_bytes(h.undo[n - 1])
		step_shrink(ui, &h.undo[n - 1], step.text)
		h.bytes += step_bytes(h.undo[n - 1])
	}
	append(&h.undo, step)
	h.bytes += step_bytes(step)

	total := 0
	for o in ui.histories do total += o.bytes
	for &o in ui.histories[:len(ui.histories) - 1] {
		if total <= UNDO_MAX_BYTES do break
		total -= o.bytes
		if o.field == live(ui, ui.focused) do ui.last_edit = .None // its next edit is a step again
		steps_clear(ui, &o, &o.undo)
		steps_clear(ui, &o, &o.redo)
	}
	drop := 0
	for len(h.undo) - drop > 1 && (len(h.undo) - drop > UNDO_MAX_STEPS || h.bytes > UNDO_MAX_BYTES) {
		h.bytes -= step_bytes(h.undo[drop])
		free_undo_step(ui, h.undo[drop])
		drop += 1
	}
	if drop > 0 do remove_range(&h.undo, 0, drop)
}

// Makes `s`, which holds a field's whole value, hold the part of it that
// `value`, the one the field has when `s` is next, does not have.
@(private = "file")
step_shrink :: proc(ui: ^UI, s: ^Undo_Step, value: string) {
	shared := min(len(s.text), len(value))
	p, q := 0, 0
	for p < shared && s.text[p] == value[p] do p += 1
	for q < shared - p && s.text[len(s.text) - 1 - q] == value[len(value) - 1 - q] do q += 1
	whole := s.text
	s.text = clone(whole[p:len(whole) - q], ui.allocator)
	s.partial, s.at, s.cut = true, i32(p), i32(len(value) - p - q)
	delete(whole, ui.allocator)
}

@(private = "file")
step_bytes :: proc(s: Undo_Step) -> int {
	n := size_of(Undo_Step) + len(s.text)
	for r in s.spans do n += len(r.text) + len(r.class) + size_of(Rich_Seg)
	return n
}

// Empties `steps`, the undo or the redo steps of `h`.
@(private = "file")
steps_clear :: proc(ui: ^UI, h: ^Undo_History, steps: ^[dynamic]Undo_Step) {
	for s in steps {
		h.bytes -= step_bytes(s)
		free_undo_step(ui, s)
	}
	clear(steps)
}

// The app gave field `i` another text: nothing to go back to.
@(private)
history_clear :: proc(ui: ^UI, i: u32) {
	if i == live(ui, ui.focused) {
		if h := history_of(ui, i); h != nil {
			steps_clear(ui, h, &h.undo)
			steps_clear(ui, h, &h.redo)
		}
		ui.last_edit = .None
	} else {
		history_free(ui, i)
	}
}

@(private)
history_free :: proc(ui: ^UI, i: u32) {
	for &h, k in ui.histories do if h.field == i {
		steps_clear(ui, &h, &h.undo)
		steps_clear(ui, &h, &h.redo)
		delete(h.undo)
		delete(h.redo)
		ordered_remove(&ui.histories, k)
		return
	}
}

@(private)
free_undo_step :: proc(ui: ^UI, s: Undo_Step) {
	delete(s.text, ui.allocator)
	if s.spans != nil do rich_snapshot_free(ui, s.spans)
}

// Editing keys of the focused input. Returns true when the key was used, so
// it does not reach the app. Left and Right move as they point on screen in
// bidi text too (arrow_target), and in vertical text (logical_arrow).
@(private)
edit_key :: proc(ui: ^UI, i: u32, pressed: Key, mods: Mods) -> bool {
	text := edit_value(ui, i)
	rich := ui.nodes[i].kind == .Text // an editable paragraph
	caret := int(ui.nodes[i].caret)
	anchor := int(ui.nodes[i].anchor)
	lo, hi := min(caret, anchor), max(caret, anchor)
	shift := .Shift in mods
	word := WORD_MOD in mods
	others := mods - {.Shift, WORD_MOD}
	key := logical_arrow(ui.nodes[i].style.writing_mode, pressed) if vertical_text(ui, i) else pressed

	opts := field_opts(ui, i)
	#partial switch key {
	case .Left, .Right:
		if others != {} do return false
		dir := -1 if key == .Left else 1
		target: int
		switch {
		case word && opts.password: target = 0 if dir < 0 else len(text) // no words to show
		case word:               target = word_target(ui, i, caret, dir)
		case lo != hi && !shift: target = selection_side(ui, i, lo, hi, dir)
		case:                    target = arrow_target(ui, i, caret, dir)
		}
		move_caret(ui, i, target, shift)
		return true

	case .Up, .Down:
		// A textarea moves between lines, keeping the caret's x; an input
		// leaves them to the app, and an editable paragraph past its first
		// and last line.
		if rich do return mods - {.Shift} == {} && rich_vertical(ui, i, -1 if key == .Up else 1, shift)
		if ui.nodes[i].kind != .Textarea || mods - {.Shift} != {} do return false
		move_caret_vertical(ui, i, -1 if key == .Up else 1, shift)
		return true

	case .Home, .End:
		if ui.nodes[i].kind == .Textarea && mods - {.Shift} == {} {
			// The visual line's ends. The lines are of what shows (an IME
			// composition in it), so the line is found and its end taken in
			// that, then mapped back into the value.
			shown, shown_caret := display_text(ui, i)
			lines, _ := text_lines(ui, i)
			k := line_of(lines, shown_caret)
			move_caret(ui, i, value_offset(ui, i, lines[k].start if key == .Home else line_end_offset(shown, lines, k)), shift)
			return true
		}
		if rich && mods - {.Shift} == {} {
			// As in a textarea, in what the paragraph shows (its ::before
			// text before its content).
			_, shown_caret := display_text(ui, i)
			shown := field_text(ui, i)
			gen := gen_shift(ui, i)
			lines, _ := text_lines(ui, i)
			k := line_of(lines, shown_caret + gen)
			at := lines[k].start if key == .Home else line_end_offset(shown, lines, k)
			move_caret(ui, i, value_offset(ui, i, max(at - gen, 0)), shift)
			return true
		}
		if (ui.nodes[i].kind == .Textarea || rich) && mods - {.Shift} == {PRIMARY_MOD} {
			move_caret(ui, i, 0 if key == .Home else len(text), shift)
			return true
		}
		if others != {} || word do return false
		move_caret(ui, i, 0 if key == .Home else len(text), shift)
		return true

	case .Backspace, .Delete:
		if others != {} do return false
		if opts.read_only do return true
		if lo == hi {
			dir := -1 if key == .Backspace else 1
			// At an editable paragraph's ends: the app's (joining paragraphs).
			if rich && (caret == 0 if dir < 0 else caret == len(text)) do return false
			to: int
			switch {
			case word && opts.password: to = 0 if dir < 0 else len(text)
			case word:     to = word_boundary(ui, text, caret, dir)
			case dir < 0:  to = prev_grapheme(ui, text, caret)
			case:          to = next_grapheme(ui, text, caret)
			}
			lo, hi = min(caret, to), max(caret, to)
		}
		if lo != hi do replace_range(ui, i, lo, hi, "", .Deleting)
		return true

	case .Enter:
		// An editable paragraph takes Shift+Enter as a line break, Enter as
		// Submit (the app splits it).
		if rich {
			switch mods {
			case {}:
				field_event(ui, .Submit, i)
				return true
			case {.Shift}:
				if !opts.read_only do replace_selection(ui, i, "\n", .Typing)
				return true
			}
			return false
		}
		// A textarea takes Enter as a line break and Primary+Enter as Submit.
		if ui.nodes[i].kind == .Textarea {
			switch mods {
			case {}:
				if !opts.read_only do replace_selection(ui, i, "\n", .Typing)
				return true
			case {PRIMARY_MOD}:
				field_event(ui, .Submit, i)
				return true
			}
			return false
		}
		if mods != {} do return false
		field_event(ui, .Submit, i)
		return true
	}

	if mods == {PRIMARY_MOD} || mods == {PRIMARY_MOD, .Shift} {
		#partial switch key {
		case .A:
			if shift do break
			typing_clear(ui)
			ui.nodes[i].anchor = 0
			place_caret(ui, i, len(text))
			ui.last_edit = .None
			ui.caret_goal = -1 // the caret moved: Up and Down start from where it is
			ui.dirty += {.Paint}
			return true
		case .C, .X:
			if shift do break
			// A password's text stays where it is; a read-only one copies
			// but does not cut.
			if lo != hi && !opts.password && (key == .C || !opts.read_only) {
				if rich {
					copy_range(ui, i, lo, hi) // with its styles, for a paste here
				} else {
					set_clipboard(ui, text[lo:hi])
				}
				if key == .X do replace_range(ui, i, lo, hi, "", .Other)
			}
			return true
		case .V:
			if shift do break
			if opts.read_only do return true
			if !opts.password do record_paste(ui, clipboard(ui)) // as typed text is, a password stays out of the file
			if rich {
				rich_paste(ui, i)
			} else if pasted := field_value(ui, i, clipboard(ui)); pasted != "" {
				replace_selection(ui, i, pasted, .Other)
			}
			return true
		case .Z:
			if opts.read_only do return true
			undo_redo(ui, i, redo = shift)
			return true
		case .Y:
			if shift || ODIN_OS == .Darwin do break
			if !opts.read_only do undo_redo(ui, i, redo = true)
			return true
		}
	}

	// Printable keys type text, which arrives through `text_input`; they never
	// reach the app as Key events while an input is focused (a read-only one
	// types nothing: they do).
	return is_printable_key(key) && mods & TYPING_BLOCKERS == {} && !opts.read_only
}

// Modifiers that turn a printable key into a shortcut instead of typing.
@(private)
TYPING_BLOCKERS :: Mods{.Ctrl, .Super} when ODIN_OS == .Darwin else Mods{.Ctrl, .Alt, .Super}

// Sets the caret of node `i` to `to`. An IME composition shows at the caret:
// moving it moves the composition, so the field's lines change.
@(private)
place_caret :: proc(ui: ^UI, i: u32, to: int) {
	if i == live(ui, ui.focused) && ui.preedit != "" && i32(to) != ui.nodes[i].caret do mark_layout(ui, i)
	ui.nodes[i].caret = i32(to)
}

@(private)
move_caret :: proc(ui: ^UI, i: u32, to: int, extend: bool) {
	typing_clear(ui)
	place_caret(ui, i, to)
	if !extend do ui.nodes[i].anchor = i32(to)
	ui.last_edit = .None
	ui.caret_goal = -1
	ui.dirty += {.Paint}
}

// Up or down one laid-out line in a textarea, at the x the caret had when
// vertical moves began (so passing a short line does not lose it). The
// lines are of what shows (an IME composition in it, display_text): the
// target is found there and mapped back into the value.
@(private)
move_caret_vertical :: proc(ui: ^UI, i: u32, dir: int, extend: bool) {
	text, caret := display_text(ui, i)
	lines, _ := text_lines(ui, i)
	k := line_of(lines, caret)
	x := ui.caret_goal if ui.caret_goal >= 0 else line_x(ui, i, text, lines[k], caret)
	target: int
	switch {
	case k + dir < 0:           target = 0
	case k + dir >= len(lines): target = len(text)
	case:
		l := lines[k + dir]
		target = min(l.start + nearest_offset(ui, i, text[l.start:l.end], x - l.x, l.justify, l.hyphen), line_end_offset(text, lines, k + dir))
	}
	move_caret(ui, i, value_offset(ui, i, target), extend)
	ui.caret_goal = x
}

// Where End puts the caret on line `k`: its end, or before the space it
// wrapped at (the offset after that space is the next line's start). A line
// that wrapped inside a word ends where it is.
@(private)
line_end_offset :: proc(text: string, lines: []Text_Line, k: int) -> int {
	l := lines[k]
	if k + 1 < len(lines) && lines[k + 1].start == l.end && l.end > l.start {
		if r, size := utf8.decode_last_rune_in_string(text[:l.end]); unicode.is_space(r) do return l.end - size
	}
	return l.end
}

@(private)
replace_selection :: proc(ui: ^UI, i: u32, insert: string, kind: Edit_Kind) {
	caret, anchor := int(ui.nodes[i].caret), int(ui.nodes[i].anchor)
	replace_range(ui, i, min(caret, anchor), max(caret, anchor), insert, kind)
}

// Replaces text[from:to] with `insert` (as much of it as the field's max
// length takes), records undo, puts the caret after the insertion and
// reports a Change event.
@(private)
replace_range :: proc(ui: ^UI, i: u32, from, to: int, insert: string, kind: Edit_Kind) {
	if ui.nodes[i].kind == .Text {
		rich_edit(ui, i, from, to, insert, nil, false, kind, true) // an editable paragraph
		return
	}
	put := fit_max_length(ui, i, ui.nodes[i].text, from, to, insert)
	if from == to && put == "" do return // it was full: nothing changes
	splice_text(ui, i, from, to, put, kind)
	ui.nodes[i].caret = i32(from + len(put))
	ui.nodes[i].anchor = ui.nodes[i].caret
	field_event(ui, .Change, i)
}

// Puts `insert` in place of a field's text[from:to], as an undo step (one with
// the edits of the same `kind` right before it, while it has the focus). The
// caret is the caller's to place, the event its to report.
@(private = "file")
splice_text :: proc(ui: ^UI, i: u32, from, to: int, insert: string, kind: Edit_Kind) {
	old := ui.nodes[i].text
	focused := i == live(ui, ui.focused) // the accessibility API and `replace_text` edit others too
	if focused do end_preedit(ui)
	if !focused || kind != ui.last_edit || kind == .Other {
		history_push(ui, i, Undo_Step{text = clone(old, ui.allocator), caret = ui.nodes[i].caret, anchor = ui.nodes[i].anchor})
	}
	if focused do ui.last_edit, ui.caret_goal = kind, -1

	ui.nodes[i].text = strings.concatenate({old[:from], insert, old[to:]}, ui.allocator)
	highlights_edited(ui, i, old, ui.nodes[i].text)
	value_changed(ui, i, old == "")
	delete(old, ui.allocator)
}

// Replaces text[from:to] of input or textarea `node` with `text` ("" deletes
// it), without a Change event: an edit by the app that the user can undo,
// as one step, whether or not the field has the focus (`set_text` replaces
// all of it and starts the history over; `rich_replace` does this for an
// editable paragraph). The offsets are bytes of its value, clamped and moved
// back to rune boundaries; as with `set_text`, the text is taken as it is
// and may pass the field's max length. The caret and the selection stay on
// the text they are on; within the range they go after what replaced it.
//
//	// Ctrl+B: ** around the selection, which stays selected.
//	lo, hi := min(caret, anchor), max(caret, anchor)
//	gler.replace_text(ui, editor, lo, hi, fmt.tprintf("**%s**", gler.get_text(ui, editor)[lo:hi]))
//	gler.set_selection(ui, editor, lo + 2, hi + 2)
replace_text :: proc(ui: ^UI, node: Node, from, to: int, text: string, loc := #caller_location) {
	i := index_of(ui, node, loc)
	assert(is_field(ui.nodes[i].kind), "gler: replace_text takes an input or a textarea (rich_replace: a paragraph)", loc)
	old := ui.nodes[i].text
	lo, hi := rune_start(old, clamp(from, 0, len(old))), rune_start(old, clamp(to, 0, len(old)))
	if lo > hi do lo, hi = hi, lo
	if old[lo:hi] == text do return
	caret, anchor, inserted := int(ui.nodes[i].caret), int(ui.nodes[i].anchor), len(text)
	splice_text(ui, i, lo, hi, text, .Other)
	ui.nodes[i].caret, ui.nodes[i].anchor = edited_selection(caret, anchor, lo, hi, lo + inserted)
}

// Where a caret and an anchor go when the app replaces text[from:to] with
// text that ends at `end`: with the text they are on, or to `end` when both
// are within the range.
@(private)
edited_selection :: proc(caret, anchor, from, to, end: int) -> (new_caret, new_anchor: i32) {
	if min(caret, anchor) >= from && max(caret, anchor) <= to do return i32(end), i32(end)
	moved :: proc(at, from, to, end: int) -> i32 {
		return i32(at if at < from else end if at <= to else at - to + end)
	}
	return moved(caret, from, to, end), moved(anchor, from, to, end)
}

// Takes field `i` one step back, or forward again.
@(private)
undo_redo :: proc(ui: ^UI, i: u32, redo: bool) {
	h := history_of(ui, i)
	if h == nil do return
	from, to := &h.undo, &h.redo
	if redo do from, to = to, from
	if len(from) == 0 do return
	end_preedit(ui)
	step := pop(from)
	h.bytes -= step_bytes(step)
	now := Undo_Step{caret = ui.nodes[i].caret, anchor = ui.nodes[i].anchor}
	rich := ui.nodes[i].kind == .Text // an editable paragraph: its spans
	was_empty := ui.nodes[i].text == ""
	if rich {
		now.spans = rich_snapshot(ui, rich_segs(ui, i)[:])
	} else {
		now.text = ui.nodes[i].text // the field's own: `step`'s takes its place
		if step.partial {
			ui.nodes[i].text = strings.concatenate({now.text[:step.at], step.text, now.text[step.at + step.cut:]}, ui.allocator)
			free_undo_step(ui, step)
		} else {
			ui.nodes[i].text = step.text
		}
		highlights_edited(ui, i, now.text, ui.nodes[i].text)
		step_shrink(ui, &now, ui.nodes[i].text)
	}
	append(to, now)
	h.bytes += step_bytes(now)
	if rich {
		rich_restore(ui, i, step.spans)
		free_undo_step(ui, step)
	}
	ui.nodes[i].caret = step.caret
	ui.nodes[i].anchor = step.anchor
	ui.last_edit = .None
	ui.caret_goal = -1
	if rich do ui.dirty += {.Paint}
	else do value_changed(ui, i, was_empty)
	field_event(ui, .Change, i)
}

@(private)
value_changed :: proc(ui: ^UI, i: u32, was_empty: bool) {
	mark_layout(ui, i)
	ui.dirty += {.Paint}
	if was_empty != (ui.nodes[i].text == "") do restyle_state(ui, i, {.Placeholder_Shown})
}

// --- mouse selection (inputs and text nodes) ------------------------------------

// Places the caret (1 click), selects a word (2) or everything (3+) at
// window point `pos`. Text nodes with `user-select: all` select everything.
@(private)
select_at :: proc(ui: ^UI, i: u32, pos: [2]f32, clicks: int) {
	at := offset_at(ui, i, pos, clicks >= 2)
	ui.caret_goal = -1
	typing_clear(ui)
	text := content_text(ui, i) // a paragraph's: its spans' too
	switch {
	case ui.nodes[i].kind == .Text && ui.nodes[i].style.user_select == .All:
		ui.press_unit = {0, i32(len(text))}
	case clicks >= 2:
		ui.press_unit = select_unit(ui, i, text, at, clicks)
	case:
		ui.press_unit = i32(at)
	}
	ui.nodes[i].anchor = ui.press_unit[0]
	place_caret(ui, i, int(ui.press_unit[1]))
	ui.last_edit = .None
	ui.dirty += {.Paint}
}

// What a press of `clicks` in a row selects at byte `at` of node `i`'s `text`,
// and a drag after it goes on by: a word (2), all of the text (3).
@(private)
select_unit :: proc(ui: ^UI, i: u32, text: string, at, clicks: int) -> [2]i32 {
	if clicks < 2 do return i32(at)
	if clicks >= 3 || field_opts(ui, i).password do return {0, i32(len(text))}
	edges := word_list_line(ui, text)
	bounds := grapheme_bounds(ui, text)
	lo, hi := at, at
	for lo > 0 {
		p := grapheme_before(bounds, lo)
		if !word_grapheme(text, p) || word_list_edge(edges, text, lo) do break
		lo = p
	}
	for hi < len(text) && word_grapheme(text, hi) && (hi == at || !word_list_edge(edges, text, hi)) do hi = grapheme_after(bounds, hi)
	if lo == hi && hi < len(text) do hi = grapheme_after(bounds, hi)
	return {i32(lo), i32(hi)}
}

// Where a drag begun with the last press runs from and to in node `i`, the one
// it began in, with the pointer at byte `at` of its `text`: with a double click
// whole words, the pressed one always in.
@(private)
drag_range :: proc(ui: ^UI, i: u32, text: string, at: int) -> (anchor, caret: i32) {
	u := ui.press_unit
	if ui.press_clicks < 2 do return ui.nodes[i].anchor, i32(at)
	here := select_unit(ui, i, text, at, ui.press_clicks)
	if here[0] < u[0] do return u[1], here[0]
	return u[0], max(u[1], here[1])
}

// Mouse drag with the button held: moves the caret, keeping the anchor; a
// text's selection goes on into the others (text_select.odin).
@(private)
select_drag :: proc(ui: ^UI, i: u32, pos: [2]f32) {
	if ui.nodes[i].kind == .Text && !is_rich(ui, i) {
		drag_text_selection(ui, i, pos)
		return
	}
	anchor, caret := drag_range(ui, i, content_text(ui, i), offset_at(ui, i, pos, ui.press_clicks >= 2))
	if anchor == ui.nodes[i].anchor && caret == ui.nodes[i].caret do return
	typing_clear(ui)
	ui.nodes[i].anchor = anchor
	place_caret(ui, i, int(caret))
	ui.dirty += {.Paint}
}

// Text nodes whose text the mouse can select: `user-select` other than none.
@(private)
selectable :: proc(ui: ^UI, i: u32) -> bool {
	return ui.nodes[i].kind == .Text && (ui.nodes[i].text != "" || has_spans(ui, i) || is_rich(ui, i)) && ui.nodes[i].style.user_select != .None
}

// --- geometry -------------------------------------------------------------------

// Content box of a node in logical px; for a node showing vertical text, in
// its logical text frame (its width and height swapped; vertical.odin).
@(private)
input_content :: proc(ui: ^UI, i: u32) -> Rect {
	r := ui.nodes[i].rect
	b, p := &ui.nodes[i].style.border_width, &ui.nodes[i].edges[PADDING]
	c := Rect {
		r.x + b[3] + p[3],
		r.y + b[0] + p[0],
		r.w - b[1] - b[3] - p[1] - p[3],
		r.h - b[0] - b[2] - p[0] - p[2],
	}
	return {c.x, c.y, c.h, c.w} if vertical_text(ui, i) else c
}

// Where an input's text starts within its content box (logical px, before
// scrolling): right-to-left text that fits sits at the right end.
@(private)
input_shift :: proc(ui: ^UI, i: u32, text: string) -> f32 {
	s := ui.nodes[i].style
	if s.text_dir != .Rtl do return 0
	face := ui.fonts.faces[style_face(ui, s)]
	w := line_width(ui, face, face.em_scale * s.font_size, text, shape_opts(ui, face, s))
	return max(0, input_content(ui, i).w - w - 1) // room for the 1px caret
}

// A line's shaping options: the style's, its spaces `justify` px wider.
@(private)
line_opts :: proc(ui: ^UI, face: ^Font_Face, s: ^Style, justify: f32 = 0) -> Shape_Opts {
	o := shape_opts(ui, face, s)
	if justify != 0 && s.font_size > 0 do o.word += justify / (face.em_scale * s.font_size)
	return o
}

// The caret's x at text[offset] in logical px at the node's font, shaped
// (`text` is one line; bidi runs as they show; spaces `justify` px wider;
// shown with the hyphen it ends in when `hyphen`, shown_line).
@(private)
input_text_x :: proc(ui: ^UI, i: u32, text: string, offset: int, justify: f32 = 0, hyphen := false) -> f32 {
	s := ui.nodes[i].style
	face := ui.fonts.faces[style_face(ui, s)]
	return shape(ui, face, shown_line(ui, i, text, hyphen), line_opts(ui, face, s, justify)).carets[clamp(offset, 0, len(text))] * face.em_scale * s.font_size
}

// The x spans (logical px from the line's start, left to right, merged)
// that text[from:to] of one line covers as it shows (with its hyphen when
// `hyphen`): one span for left-to-right text, more where bidi reorders it.
@(private)
text_spans :: proc(ui: ^UI, i: u32, text: string, from, to: int, justify: f32 = 0, hyphen := false, tab_from: f32 = 0) -> [][2]f32 {
	s := ui.nodes[i].style
	face := ui.fonts.faces[style_face(ui, s)]
	scale := face.em_scale * s.font_size
	a, b := clamp(from, 0, len(text)), clamp(to, 0, len(text))
	line := shown_line(ui, i, text, hyphen)
	sh := shape(ui, face, line, at_line_offset(line_opts(ui, face, s, justify), face, s, line, tab_from))
	out := make([dynamic][2]f32, context.temp_allocator)
	if a >= b do return out[:]
	if sh.rtl == nil {
		append(&out, [2]f32{sh.carets[a] * scale, sh.carets[b] * scale})
		return out[:]
	}
	bounds := grapheme_bounds(ui, line)
	p := a
	for p < b {
		q := p + 1
		for q < b && !bounds[q] do q += 1
		c, w := sh.carets[p], sh.edges[q] - sh.edges[p]
		span := [2]f32{c - w, c} if sh.rtl[p] else [2]f32{c, c + w}
		span *= scale
		merged := false
		for &o in out do if span[0] <= o[1] + 0.01 && span[1] >= o[0] - 0.01 {
			o = {min(o[0], span[0]), max(o[1], span[1])}
			merged = true
			break
		}
		if !merged do append(&out, span)
		p = q
	}
	return out[:]
}

// Byte offset of the grapheme boundary in `text` (one line, shown with its
// hyphen when `hyphen`) whose caret is nearest to `x` (from the line's
// start). `under`: the start of the grapheme that lies under `x` instead, when
// that caret is at its end.
@(private)
nearest_offset :: proc(ui: ^UI, i: u32, text: string, x: f32, justify: f32 = 0, hyphen := false, tab_from: f32 = 0, under := false) -> int {
	s := ui.nodes[i].style
	face := ui.fonts.faces[style_face(ui, s)]
	scale := face.em_scale * s.font_size
	line := shown_line(ui, i, text, hyphen)
	carets := shape(ui, face, line, at_line_offset(line_opts(ui, face, s, justify), face, s, line, tab_from)).carets
	bounds := grapheme_bounds(ui, line)
	best, best_d := 0, max(f32)
	for p in 0 ..= len(line) {
		if !bounds[p] do continue
		if d := abs(carets[p] * scale - x); d <= best_d do best, best_d = p, d // a tie: the later one
	}
	if p := grapheme_before(bounds, best); under && best > 0 && x > min(carets[p], carets[best]) * scale && x < max(carets[p], carets[best]) * scale do best = p
	return min(best, len(text)) // the hyphen's far side is the line's end
}

// Byte offset in the node's text nearest to window point `window_pos`. Past
// the end of a wrapped line it stays on that line. `under`: as nearest_offset's,
// what a double click is about.
@(private)
offset_at :: proc(ui: ^UI, i: u32, window_pos: [2]f32, under := false) -> int {
	pos := to_local(ui, i, window_pos)
	if f, vertical := frame_of(ui, i, 1); vertical do pos = vunmap(&f, pos)
	text := field_text(ui, i)
	at: int
	if ui.nodes[i].kind == .Input {
		at = nearest_offset(ui, i, text, pos.x - input_content(ui, i).x - input_shift(ui, i, text) + node_ext(ui, i).text_scroll.x, under = under)
	} else {
		lines, line_h := text_lines(ui, i)
		// The lines are from the last layout; the text may have changed since
		// (an IME composition ended with no layout in between): keep them
		// inside it.
		for &ln in lines {
			ln.start = clamp(ln.start, 0, len(text))
			ln.end = clamp(ln.end, ln.start, len(text))
		}
		k := 0
		if line_h > 0 do k = clamp(int(math.floor((pos.y - lines[0].y) / line_h)), 0, len(lines) - 1)
		l := lines[k]
		if runs := node_runs(ui, i); runs != nil do return value_offset(ui, i, max(runs_offset_at_x(ui, i, text, lines, k, runs, pos.x, under) - gen_shift(ui, i), 0))
		at = min(l.start + nearest_offset(ui, i, text[l.start:l.end], pos.x - l.x, l.justify, l.hyphen, under = under), line_end_offset(text, lines, k))
	}
	return value_offset(ui, i, at)
}

// The offset of node `i`'s displayed `text` (field_text, with `runs`)
// nearest to window x `x` on line `k` of `lines` (text_lines): the nearest
// caret in its content (its own text, its spans) as the line shows it, in
// the piece under x or nearest to it; a line without content gives its
// start. Past the end of a wrapped line it stays on that line.
@(private)
runs_offset_at_x :: proc(ui: ^UI, i: u32, text: string, lines: []Text_Line, k: int, runs: []Text_Run, x: f32, under := false) -> int {
	l := lines[k]
	pieces, _ := run_pieces(ui, i, text, l, runs)
	content := content_pieces(pieces, runs)
	at := l.start
	if p := piece_at(ui, i, l, content, runs, x); p != nil do at = p.lo + min(nearest_offset(ui, runs[p.run].node, p.str, x - p.x, l.justify, tab_from = p.tab, under = under), p.hi - p.lo)
	return min(at, line_end_offset(text, lines, k))
}

// The caret's window x (logical px) at offset `at` of node `i`'s displayed
// `text` (field_text) on line `l` (text_lines): with runs, in the content
// piece holding it (at a piece's end, that piece's unless it is a link's:
// where typing goes); a line without content gives its start.
@(private)
shown_caret_x :: proc(ui: ^UI, i: u32, text: string, l: Text_Line, at: int) -> f32 {
	runs := node_runs(ui, i)
	if runs == nil do return line_x(ui, i, text, l, at)
	pieces, _ := run_pieces(ui, i, text, l, runs)
	content := content_pieces(pieces, runs)
	if len(content) == 0 do return l.x
	pick := -1
	for p, k in content do if p.hi == at && at > p.lo && ui.nodes[runs[p.run].node].kind != .Link do pick = k
	if pick < 0 do for p, k in content do if p.lo <= at && at < p.hi {
		pick = k
		break
	}
	if pick < 0 do for p, k in content do if p.hi == at do pick = k
	if pick < 0 do pick = 0 if at < content[0].lo else len(content) - 1
	p := content[pick]
	r := runs[p.run]
	face := ui.fonts.faces[r.face]
	s := run_style(ui, r)
	return p.x + shape(ui, face, p.str, p.opts).carets[clamp(at - p.lo, 0, len(p.str))] * face.em_scale * s.font_size
}

// Up or down one laid-out line in editable paragraph `i`, at the x the caret
// had when vertical moves began (as move_caret_vertical); false past its
// first or last line, where the key is the app's.
@(private)
rich_vertical :: proc(ui: ^UI, i: u32, dir: int, extend: bool) -> bool {
	_, caret := display_text(ui, i)
	text := field_text(ui, i)
	gen := gen_shift(ui, i)
	lines, _ := text_lines(ui, i)
	k := line_of(lines, caret + gen)
	if k + dir < 0 || k + dir >= len(lines) do return false
	x := ui.caret_goal if ui.caret_goal >= 0 else shown_caret_x(ui, i, text, lines[k], caret + gen)
	l := lines[k + dir]
	target: int
	if runs := node_runs(ui, i); runs != nil {
		target = runs_offset_at_x(ui, i, text, lines, k + dir, runs, x)
	} else {
		target = min(l.start + nearest_offset(ui, i, text[l.start:l.end], x - l.x, l.justify, l.hyphen), line_end_offset(text, lines, k + dir))
	}
	move_caret(ui, i, value_offset(ui, i, max(target - gen, 0)), extend)
	ui.caret_goal = x
	return true
}

// The offset in node `i`'s value of byte `at` of what it shows (`field_text`):
// an IME composition is not part of the value, so a point on it is the caret
// and one after it is shifted back by its length. On a rune boundary.
@(private)
value_offset :: proc(ui: ^UI, i: u32, at: int) -> int {
	at := at
	value := content_text(ui, i)
	if is_field(ui.nodes[i].kind) && field_opts(ui, i).password do return unmask_offset(ui, value, at) // no IME composition in it
	if i == live(ui, ui.focused) && ui.preedit != "" {
		caret := int(ui.nodes[i].caret)
		if at >= caret + len(ui.preedit) {
			at -= len(ui.preedit)
		} else if at > caret {
			at = caret
		}
	}
	return rune_start(value, min(at, len(value)))
}

// What the input shows: its value with the IME composition at the caret (a
// password field: its mask).
@(private)
display_text :: proc(ui: ^UI, i: u32) -> (text: string, caret: int) {
	value := edit_value(ui, i)
	caret = int(ui.nodes[i].caret)
	if field_opts(ui, i).password do return masked(ui, value), mask_offset(ui, value, caret)
	if i != live(ui, ui.focused) || ui.preedit == "" do return value, caret
	return strings.concatenate({value[:caret], ui.preedit, value[caret:]}, context.temp_allocator), caret + int(ui.preedit_cursor)
}

// Keeps the caret of the focused field in view (when it moves) and every
// field's scroll in range (`all`: after a layout, which can change their
// text and boxes; else only the focused field, whose caret can move by
// itself). Runs after layout.
@(private)
scroll_inputs :: proc(ui: ^UI, all := true) {
	if !all {
		if f := live(ui, ui.focused); f != 0 && is_field(ui.nodes[f].kind) do scroll_input(ui, f)
		return
	}
	kept := 0
	for f in ui.field_nodes {
		if live(ui, f) == 0 do continue // it went
		ui.field_nodes[kept] = f
		kept += 1
		scroll_input(ui, f.index)
	}
	resize(&ui.field_nodes, kept)
}

// scroll_inputs for field `i`. One that does not show has no lines or box to
// go by: it stays where it is.
@(private)
scroll_input :: proc(ui: ^UI, i: u32) {
	if hidden(ui, i) do return
	text, caret := display_text(ui, i)
	content := input_content(ui, i)
	if ui.nodes[i].kind == .Input {
		fs := ui.nodes[i].style
		face := ui.fonts.faces[style_face(ui, fs)]
		total := line_width(ui, face, face.em_scale * fs.font_size, text, shape_opts(ui, face, fs))
		s := node_ext(ui, i).text_scroll.x
		if i == live(ui, ui.focused) {
			cx := input_text_x(ui, i, text, caret)
			if cx - s > content.w - 1 do s = cx - content.w + 1 // room for the 1px caret
			if cx - s < 0 do s = cx
		}
		set_text_scroll(ui, i, 0, clamp(s, 0, max(0, total - content.w + 1)))
		return
	}
	// Textarea: vertical. Follow the caret only when it moved or the text
	// changed, so the wheel can scroll it away.
	line_h := node_line_height(ui, i)
	total := f32(max(ui.nodes[i].line_count, 1)) * line_h
	s := node_ext(ui, i).text_scroll.y
	if i == live(ui, ui.focused) {
		lines := node_lines(ui, i)
		k := 0
		for l, n in lines do if int(l.start) <= caret do k = n
		// The line counts: replacing the text with as many bytes, or the
		// lines wrapping anew, can move the caret to another line.
		key := Caret_Key{handle(ui, i), ui.nodes[i].caret, ui.nodes[i].anchor, len(ui.nodes[i].text), len(ui.preedit), ui.preedit_cursor, i32(k)}
		if key != ui.caret_followed {
			ui.caret_followed = key
			top := f32(k) * line_h
			if top < s do s = top
			if top + line_h > s + content.h do s = top + line_h - content.h
		}
	}
	set_text_scroll(ui, i, 1, clamp(s, 0, max(0, total - content.h)))
}

// Scrolls field `i`'s text to `v` along `axis` (Node_Ext.text_scroll): a
// field that stays at 0 gets no Node_Ext for it.
@(private)
set_text_scroll :: proc(ui: ^UI, i: u32, axis: int, v: f32) {
	if node_ext(ui, i).text_scroll[axis] == v do return
	make_ext(ui, i).text_scroll[axis] = v
}

// --- visual caret moves ---------------------------------------------------------

// A grapheme boundary of a line where the caret can stop, and its x there
// as the line shows (font units).
@(private)
Caret_Stop :: struct {
	at: int,
	x:  f32,
}

// The lines of field `i` in offsets into its value: an input's one line, a
// textarea's laid-out lines (an IME composition shown in them left out).
@(private)
value_lines :: proc(ui: ^UI, i: u32) -> []Text_Line {
	if ui.nodes[i].kind == .Text {
		// An editable paragraph: its ::before text left out too.
		lines, _ := text_lines(ui, i)
		gen := gen_shift(ui, i)
		for &l in lines {
			l.start = value_offset(ui, i, max(l.start - gen, 0))
			l.end = value_offset(ui, i, max(l.end - gen, 0))
		}
		return lines
	}
	if ui.nodes[i].kind != .Textarea {
		one := make([]Text_Line, 1, context.temp_allocator)
		one[0] = {start = 0, end = len(ui.nodes[i].text)}
		return one
	}
	lines, _ := text_lines(ui, i)
	if i == live(ui, ui.focused) && ui.preedit != "" {
		for &l in lines {
			l.start = value_offset(ui, i, l.start)
			l.end = value_offset(ui, i, l.end)
		}
	}
	return lines
}

// Line `k` of field `i` (`lines` from value_lines) as it shows: the caret's
// x at each byte offset from the line's start, and whether it holds
// right-to-left text (or is of a right-to-left paragraph); else its carets
// are in the text's order.
@(private)
line_carets :: proc(ui: ^UI, i: u32, lines: []Text_Line, k: int) -> (carets: []f32, bidi: bool) {
	if field_opts(ui, i).password do return nil, false // its mask runs left to right
	if ui.nodes[i].kind == .Text {
		// An editable paragraph: each offset's caret as its runs show it.
		l := lines[k]
		value := content_text(ui, i)
		shown := field_text(ui, i)
		gen := gen_shift(ui, i)
		shown_lines, _ := text_lines(ui, i)
		carets = make([]f32, l.end - l.start + 1, context.temp_allocator)
		pre := len(ui.preedit) if i == live(ui, ui.focused) else 0 // shown after the caret
		caret := int(ui.nodes[i].caret)
		for b in l.start ..= l.end do carets[b - l.start] = shown_caret_x(ui, i, shown, shown_lines[k], b + gen + (pre if b > caret else 0))
		return carets, ui.nodes[i].style.text_dir == .Rtl || bidi_levels(value[l.start:l.end], false) != nil
	}
	s := ui.nodes[i].style
	face := ui.fonts.faces[style_face(ui, s)]
	sh := shape(ui, face, ui.nodes[i].text[lines[k].start:lines[k].end], shape_opts(ui, face, s))
	return sh.carets, sh.rtl != nil
}

// The grapheme boundaries of line `k` (value_lines) where the caret can
// stop, with their x: up to where End puts it (line_end_offset; where a line
// wrapped inside a word, that offset is the next line's start).
@(private)
line_stops :: proc(ui: ^UI, i: u32, lines: []Text_Line, k: int) -> []Caret_Stop {
	text := edit_value(ui, i)
	l := lines[k]
	carets, _ := line_carets(ui, i, lines, k)
	bounds := grapheme_bounds(ui, text[l.start:l.end])
	end := line_end_offset(text, lines, k)
	if k + 1 < len(lines) && lines[k + 1].start == end do end -= 1
	out := make([dynamic]Caret_Stop, 0, end - l.start + 1, context.temp_allocator)
	for p in l.start ..= end do if bounds[p - l.start] do append(&out, Caret_Stop{p, carets[p - l.start]})
	return out[:]
}

// Where Left (`dir` -1) or Right (1) takes the caret from `at` in field
// `i`: to the nearest stop on that side on its line as the line shows (in
// right-to-left text Right goes back in the text; of stops at one place the
// one nearest in the text), as browsers move on Linux and Windows. Past the
// line's end on that side it goes on to the line before or after (the next
// one where the paragraph's direction goes that way), at its end on the
// side it comes in from. A line of left-to-right text alone moves in the
// text's order (stops of no width included).
@(private)
arrow_target :: proc(ui: ^UI, i: u32, at: int, dir: int) -> int {
	text := edit_value(ui, i)
	lines := value_lines(ui, i)
	k := line_of(lines, at)
	carets, bidi := line_carets(ui, i, lines, k)
	if !bidi {
		to := prev_grapheme(ui, text, at) if dir < 0 else next_grapheme(ui, text, at)
		if to == at || line_of(lines, to) == k do return to
	} else {
		x := carets[clamp(at - lines[k].start, 0, len(carets) - 1)]
		best, best_d := -1, f32(0)
		for s in line_stops(ui, i, lines, k) {
			d := (s.x - x) * f32(dir)
			if s.at == at || d <= 0.001 do continue
			if best < 0 || d < best_d - 0.001 || (d <= best_d + 0.001 && abs(s.at - at) < abs(best - at)) do best, best_d = s.at, d
		}
		if best >= 0 do return best
	}
	forward := (dir > 0) != (ui.nodes[i].style.text_dir == .Rtl)
	// (A line of a composition alone has no stops: past it.)
	next := k
	stops: []Caret_Stop
	for len(stops) == 0 {
		next += 1 if forward else -1
		if next < 0 || next >= len(lines) do return at
		stops = line_stops(ui, i, lines, next)
	}
	// Coming in moving right: the line's left end; of stops there the
	// first in the text coming from the line before, the last from the one
	// after.
	to, to_x := -1, f32(0)
	for s in stops {
		d := (s.x - to_x) * f32(dir)
		if to < 0 || d < -0.001 || (d <= 0.001 && !forward) do to, to_x = s.at, s.x
	}
	return to
}

// Where Left (`dir` -1) or Right (1) with WORD_MOD takes the caret from
// `at` in field `i`: past the graphemes that are no word on that side as
// the text shows, then over the next word to its end on that side (in text
// of one direction, the next word's end going forward and the previous
// one's start going back). Lines of left-to-right text alone move in the
// text's order (word_boundary).
@(private)
word_target :: proc(ui: ^UI, i: u32, at: int, dir: int) -> int {
	text := edit_value(ui, i)
	lines := value_lines(ui, i)
	if _, bidi := line_carets(ui, i, lines, line_of(lines, at)); !bidi do return word_boundary(ui, text, at, dir)
	bounds := grapheme_bounds(ui, text)
	p := at
	seen := false
	for {
		q := arrow_target(ui, i, p, dir)
		if q == p do return p
		// The grapheme passed; a step that jumps (where a run ends) passes
		// none of a word.
		lo, hi := min(p, q), max(p, q)
		word := grapheme_after(bounds, lo) == hi && word_grapheme(text, lo)
		if seen && !word do return p
		seen ||= word
		p = q
	}
}

// Where Left (`dir` -1) or Right (1) collapses selection lo..hi: its end on
// that side as it shows; across lines, the end the paragraph's direction
// puts there.
@(private)
selection_side :: proc(ui: ^UI, i: u32, lo, hi: int, dir: int) -> int {
	lines := value_lines(ui, i)
	if k := line_of(lines, lo); line_of(lines, hi) == k {
		if carets, bidi := line_carets(ui, i, lines, k); bidi {
			xl, xh := carets[lo - lines[k].start], carets[hi - lines[k].start]
			if xl != xh do return lo if (xl < xh) == (dir < 0) else hi
		}
	}
	return hi if (dir > 0) != (ui.nodes[i].style.text_dir == .Rtl) else lo
}

// --- text helpers ---------------------------------------------------------------

// Whether the grapheme cluster starting at byte `at` is part of a word: it
// starts with a letter, digit or '_' (its combining marks, joiners and
// variation selectors go with it; an emoji, a flag or punctuation is no
// word, whatever follows it in its cluster).
@(private)
word_grapheme :: proc(text: string, at: int) -> bool {
	r, _ := utf8.decode_rune_in_string(text[at:])
	return unicode.is_letter(r) || unicode.is_digit(r) || r == '_'
}

// The grapheme boundary before (after) byte `at` in `bounds`
// (grapheme_bounds of the text).
@(private)
grapheme_before :: proc(bounds: []bool, at: int) -> int {
	p := at - 1
	for p > 0 && !bounds[p] do p -= 1
	return p
}

@(private)
grapheme_after :: proc(bounds: []bool, at: int) -> int {
	p := at + 1
	for p < len(bounds) - 1 && !bounds[p] do p += 1
	return p
}

// `at`, or the start of the character of `text` it is inside. A byte that is
// no UTF-8 is a character of its own.
@(private)
rune_start :: proc(text: string, at: int) -> int {
	if at <= 0 || at >= len(text) || utf8.rune_start(text[at]) do return at
	for p := at - 1; p >= max(at - 3, 0); p -= 1 {
		if !utf8.rune_start(text[p]) do continue
		_, size := utf8.decode_rune_in_string(text[p:])
		return p if p + size > at else at
	}
	return at
}

// Next word edge in direction `dir`: back goes to the start of the previous
// word, forward to the end of the next one. Words are of whole grapheme
// clusters (word_grapheme), so a move never ends inside a character.
@(private)
word_boundary :: proc(ui: ^UI, text: string, at: int, dir: int) -> int {
	edges := word_list_line(ui, text)
	bounds := grapheme_bounds(ui, text)
	p := clamp(at, 0, len(text))
	if dir < 0 {
		for p > 0 && !word_grapheme(text, grapheme_before(bounds, p)) do p = grapheme_before(bounds, p)
		from := p
		for p > 0 && word_grapheme(text, grapheme_before(bounds, p)) && (p == from || !word_list_edge(edges, text, p)) do p = grapheme_before(bounds, p)
		return p
	}
	for p < len(text) && !word_grapheme(text, p) do p = grapheme_after(bounds, p)
	from := p
	for p < len(text) && word_grapheme(text, p) && (p == from || !word_list_edge(edges, text, p)) do p = grapheme_after(bounds, p)
	return p
}

// `s` as a value for field `i`: control characters dropped, line breaks too
// except in a textarea or an editable paragraph (CRLF and CR become LF).
@(private)
field_value :: proc(ui: ^UI, i: u32, s: string) -> string {
	return clean_text(s, ui.nodes[i].kind == .Textarea || ui.nodes[i].kind == .Text)
}

@(private)
clean_text :: proc(s: string, keep_newlines: bool) -> string {
	b := strings.builder_make(context.temp_allocator)
	for k := 0; k < len(s); k += 1 {
		ch := s[k]
		switch {
		case ch == '\r' && keep_newlines:
			strings.write_byte(&b, '\n')
			if k + 1 < len(s) && s[k + 1] == '\n' do k += 1
		case ch == '\n' && keep_newlines:
			strings.write_byte(&b, '\n')
		case ch < 0x20 || ch == 0x7f:
		case:
			strings.write_byte(&b, ch)
		}
	}
	return strings.to_string(b)
}

// --- clipboard ----------------------------------------------------------------------

// The clipboard's text: the system clipboard's while a window is open
// (temp-allocated), else an in-memory one, so windowless runs stay
// deterministic and never touch the user's clipboard. In a browser a page
// cannot read the clipboard unasked: this is the text Gler last copied
// (`set_clipboard`, a copy or cut) or the text of the paste event being
// handled, not what other apps copied since.
clipboard :: proc(ui: ^UI) -> string {
	if is_window_open(ui) do return window_clipboard_get()
	return ui.main.clipboard
}

// Puts `text` on the clipboard (`clipboard` says which), as a copy does:
// a recording writes it (`clipboard set`). In a browser, outside a copy or
// cut event, it writes through `navigator.clipboard`, which needs a secure
// context and the page's permission, and fails silently without.
set_clipboard :: proc(ui: ^UI, text: string) {
	record_clipboard(ui, text)
	rich_clip_clear(ui) // a paste takes this text as it is
	if is_window_open(ui) {
		window_clipboard_set(text)
		return
	}
	next := clone(text, ui.allocator) // before the old one goes: `text` may be a slice of it
	clipboard_take_png(ui, nil)
	delete(ui.main.clipboard, ui.allocator)
	ui.main.clipboard = next
}

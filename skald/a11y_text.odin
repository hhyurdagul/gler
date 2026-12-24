package skald

import "core:mem/virtual"
import "core:strings"
import "core:time"

// What the platform backends share beside the tree (a11y.odin): the copy of
// it they published, and a node's text by character, word, line and place.

// The tree a backend published last: its own copy, kept until the next, since
// the tree's strings point into node data and temp memory.
@(private)
A11y_Published :: struct {
	arena:   virtual.Arena,
	tree:    []Accessible,
	at:      []i32, // tree index of each node, by node index (a11y_indices)
	built:   bool,
	frame:   u64, // the UI frame the tree is from...
	taken:   time.Tick, // ...and when it was looked at
	focused: u32,
}

// Nothing changed since the tree was published.
@(private)
a11y_published_is_current :: proc(ui: ^UI, p: ^A11y_Published) -> bool {
	return p.built && p.frame == ui.frame && p.focused == live(ui, ui.focused)
}

// The tree is of the UI as it is now (`a11y_publish`, or a look that found
// nothing changed).
@(private)
a11y_published_mark :: proc(ui: ^UI, p: ^A11y_Published) {
	p.built, p.frame, p.focused = true, ui.frame, live(ui, ui.focused)
}

// Keeps a copy of `cur`, whose node indices are `cur_at`, as the published
// tree. (The strings and slices of the one before are gone.)
@(private)
a11y_publish :: proc(ui: ^UI, p: ^A11y_Published, cur: []Accessible, cur_at: []i32) {
	virtual.arena_free_all(&p.arena)
	al := virtual.arena_allocator(&p.arena)
	p.tree = make([]Accessible, len(cur), al)
	p.at = make([]i32, len(cur_at), al)
	copy(p.at, cur_at)
	kids := make([]i32, max(len(cur) - 1, 0), al) // every node but the window is a child once
	for a, k in cur {
		t := a
		t.name = clone(a.name, al)
		t.description = clone(a.description, al)
		t.value = clone(a.value, al)
		t.children = kids[:len(a.children)]
		copy(t.children, a.children)
		kids = kids[len(a.children):]
		p.tree[k] = t
	}
	a11y_published_mark(ui, p)
}

// A text's characters: a field's value, a combo box's choice, a label's name.
@(private)
a11y_text_of :: proc(a: ^Accessible) -> string {
	return a.value if .Editable in a.states || a.role == .Combo_Box else a.name
}

@(private)
A11y_Text_Unit :: enum u8 {
	Char,
	Word,
	Line,      // a laid-out line where the node's lines are known (a11y_visual_lines), else as Paragraph
	Paragraph, // up to and with a line break
}

// Where each laid-out line of a textarea starts in `text` (its value as
// published), in characters, the first at 0; nil for other nodes, or when
// the value changed since it was published. The lines are of what shows (an
// IME composition in it): their starts map back into the value.
@(private)
a11y_visual_lines :: proc(ui: ^UI, a: ^Accessible, text: string) -> []i32 {
	if !is_valid(ui, a.node) do return nil
	i := a.node.index
	if ui.nodes[i].kind != .Textarea || ui.nodes[i].text != text do return nil
	lines := node_lines(ui, i)
	if len(lines) == 0 do return nil
	out := make([dynamic]i32, 0, len(lines), context.temp_allocator)
	for l in lines {
		at := a11y_chars(text, value_offset(ui, i, int(l.start)))
		if len(out) == 0 do at = 0
		if len(out) > 0 && at <= out[len(out) - 1] do continue // inside the composition: one line
		append(&out, at)
	}
	return out[:]
}

// The character range of the unit around `offset`; `lines` are where the
// laid-out lines start (Line), nil to go by line breaks.
@(private)
a11y_segment :: proc(runes: []rune, offset: i32, unit: A11y_Text_Unit, lines: []i32 = nil) -> (start, end: i32) {
	n := i32(len(runes))
	at := clamp(offset, 0, n)
	switch unit {
	case .Char:
		return at, min(at + 1, n)
	case .Word:
		space :: proc(r: rune) -> bool {return r == ' ' || r == '\t' || r == '\n'}
		start, end = at, at
		// A word is its characters and the spaces after it: from inside a run
		// of spaces, back over it first, to the word it follows.
		if at < n && space(runes[at]) do for start > 0 && space(runes[start - 1]) do start -= 1
		for start > 0 && !space(runes[start - 1]) do start -= 1
		for end < n && !space(runes[end]) do end += 1
		for end < n && space(runes[end]) do end += 1 // with the spaces after it
	case .Line, .Paragraph:
		if unit == .Line && len(lines) > 0 {
			// The laid-out line holding `at` (the last at the text's end), to
			// the next one's start: with the spaces or the break it ends in.
			k := 0
			for s, j in lines do if s <= at do k = j
			return lines[k], (lines[k + 1] if k + 1 < len(lines) else n)
		}
		start, end = at, at
		for start > 0 && runes[start - 1] != '\n' do start -= 1
		for end < n && runes[end] != '\n' do end += 1
		if end < n do end += 1
	}
	return
}

// Where bytes `from` to `to` of `a`'s text (`a11y_text_of`) show, line by
// line, in window coordinates: the parts of it in view. None for an empty
// range, and the node's box for a text it cannot place (a combo box's choice,
// a label the app gave).
@(private)
a11y_text_rects :: proc(ui: ^UI, a: ^Accessible, from, to: int) -> []Rect {
	i := a.node.index
	n := &ui.nodes[i]
	if from >= to do return nil
	own := is_field(n.kind) || (n.kind == .Text && (is_rich(ui, i) || (n.label == "" && !is_valid(ui, n.labelled_by))))
	if !own {
		one := make([]Rect, 1, context.temp_allocator)
		one[0] = a.bounds
		return one
	}
	text := field_text(ui, i)
	if is_field(n.kind) do text, _ = display_text(ui, i) // with an IME composition, a password as its mask
	lo, hi := clamp(a11y_shown_offset(ui, i, from), 0, len(text)), clamp(a11y_shown_offset(ui, i, to), 0, len(text))
	out := make([dynamic]Rect, context.temp_allocator)
	if n.kind == .Input {
		content := input_content(ui, i)
		line_h := node_line_height(ui, i)
		x := content.x + input_shift(ui, i, text) - node_ext(ui, i).text_scroll.x
		for sp in text_spans(ui, i, text, lo, hi) do append(&out, Rect{x + sp[0], content.y + (content.h - line_h) / 2, sp[1] - sp[0], line_h})
	} else {
		lines, line_h := text_lines(ui, i)
		runs := node_runs(ui, i)
		for l in lines {
			start, end := max(lo, l.start), min(hi, l.end)
			if start >= end do continue
			if runs != nil {
				pieces, _ := run_pieces(ui, i, text, l, runs)
				for p in content_pieces(pieces, runs) do for sp in text_spans(ui, runs[p.run].node, p.str, start - p.lo, end - p.lo, l.justify, tab_from = p.tab) {
					append(&out, Rect{p.x + sp[0], l.y, sp[1] - sp[0], line_h})
				}
			} else {
				for sp in text_spans(ui, i, text[l.start:l.end], start - l.start, end - l.start, l.justify, l.hyphen) do append(&out, Rect{l.x + sp[0], l.y, sp[1] - sp[0], line_h})
			}
		}
	}
	f, vertical := frame_of(ui, i, 1)
	xf := full_xf(ui, i, 1)
	kept := 0
	for box in out {
		r := intersect(xf_bounds(xf, vmap_rect(&f, box) if vertical else box), a.bounds)
		if r.w <= 0 || r.h <= 0 do continue
		out[kept] = r
		kept += 1
	}
	return out[:kept]
}

// Where byte `at` of the text the tree publishes for node `i` is in the text
// it displays: after the generated run and the spaces a label's name leaves
// out, and after an IME composition at a field's caret.
@(private)
a11y_shown_offset :: proc(ui: ^UI, i: u32, at: int) -> int {
	n := &ui.nodes[i]
	if n.kind == .Text && !is_rich(ui, i) {
		full := field_text(ui, i)
		return at + len(full) - len(strings.trim_left_space(full))
	}
	shown := at
	if i == live(ui, ui.focused) && at > int(n.caret) do shown += len(ui.preedit)
	return shown + gen_shift(ui, i)
}

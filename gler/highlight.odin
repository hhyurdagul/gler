package gler

import css "css"
import "core:unicode/utf8"

// Ranges of a node's text the app gives a look of their own without touching
// the text: the syntax of a source, marks under misspelled words, a search's
// finds (the web's CSS Custom Highlight API). A stylesheet says how each name
// looks, `::highlight(NAME)`: its color, background and decoration, which move
// no letter, so nothing is laid out for them.

// Bytes `from` up to `to` of a node's text, shown as `::highlight(name)`.
Highlight :: struct {
	from, to: int,
	name:     string,
}

@(private)
Highlights :: struct {
	list:   [dynamic]Highlight_Range, // as the app gave them, moved by the edits since
	looks:  [dynamic]Highlight_Look,
	segs:   [dynamic]Highlight_Seg, // `list` with the looks applied, apart and in order: what paints
	stale:  bool,                   // `segs` is to be made again
}

@(private)
Highlight_Range :: struct {
	from, to: i32,
	look:     i32, // in `looks`
}

// What `::highlight(name)` comes to on the node (highlight_looks).
@(private)
Highlight_Look :: struct {
	name:       string, // ui.allocator
	color:      Maybe(Color),
	background: Color,
	decoration: Decoration,
}

@(private)
Highlight_Seg :: struct {
	from, to:   i32,
	color:      Maybe(Color),
	background: Color,
	decoration: Decoration,
}

// Shows parts of `node`'s text as their `::highlight(name)` rules say; nil for
// none. `node` is a text, a paragraph (offsets in its spans' text together,
// `rich_text`), an input or a textarea; a password field shows none. Where
// ranges overlap, the later one's properties win. Offsets past the text end
// with it.
//
// It is no edit: no Change event, no undo step. While the user types, the
// ranges move along with the text, so colors stay on their words until the app
// answers the Change event with the new list; giving the same one again costs
// next to nothing. `set_text` drops them.
//
//	#editor::highlight(keyword) { color: #8250df; }
//	#editor::highlight(typo) { text-decoration: underline wavy red; }
//
//	case .Change:
//		gler.set_highlights(ui, ev.node, scan(gler.get_text(ui, ev.node)))
set_highlights :: proc(ui: ^UI, node: Node, list: []Highlight, loc := #caller_location) {
	i := index_of(ui, node, loc)
	kind := ui.nodes[i].kind
	assert(kind == .Text || is_field(kind), "gler: set_highlights takes a text, a paragraph, an input or a textarea", loc)
	if len(list) == 0 {
		highlights_free(ui, i)
		return
	}
	h, had := ui.highlights[i]
	if !had {
		if ui.highlights == nil do ui.highlights = make(map[u32]^Highlights, ui.allocator)
		h = new(Highlights, ui.allocator)
		h.list.allocator, h.looks.allocator, h.segs.allocator = ui.allocator, ui.allocator, ui.allocator
		ui.highlights[i] = h
	}
	text := edit_value(ui, i)
	n, same := 0, true
	for r in list {
		from, to := rune_start(text, clamp(r.from, 0, len(text))), rune_start(text, clamp(r.to, 0, len(text)))
		if from >= to do continue
		next := Highlight_Range{i32(from), i32(to), highlight_look(ui, i, h, r.name)}
		if n < len(h.list) {
			same &&= h.list[n] == next
			h.list[n] = next
		} else {
			same = false
			append(&h.list, next)
		}
		n += 1
	}
	if same && n == len(h.list) do return
	resize(&h.list, n)
	h.stale = true
	ui.dirty += {.Paint}
}

// The place of `name` in `h.looks`; a new one gets its style with the node's
// next.
@(private)
highlight_look :: proc(ui: ^UI, i: u32, h: ^Highlights, name: string) -> i32 {
	for l, k in h.looks do if l.name == name do return i32(k)
	append(&h.looks, Highlight_Look{name = clone(name, ui.allocator)})
	mark_restyle(ui, i)
	return i32(len(h.looks) - 1)
}

@(private)
highlights_free :: proc(ui: ^UI, i: u32) {
	if len(ui.highlights) == 0 do return
	h, has := ui.highlights[i]
	if !has do return
	for l in h.looks do delete(l.name, ui.allocator)
	delete(h.looks)
	delete(h.list)
	delete(h.segs)
	free(h, ui.allocator)
	delete_key(&ui.highlights, i)
	ui.dirty += {.Paint}
}

// Node `i`'s text went from `old` to `now` by an edit: the ranges behind it
// move, those it is in grow or shrink with it (typing at a range's end is in
// it), and those whose text went are gone.
@(private)
highlights_edited :: proc(ui: ^UI, i: u32, old, now: string) {
	if len(ui.highlights) == 0 do return
	h, has := ui.highlights[i]
	if !has do return
	short := min(len(old), len(now))
	a := 0
	for a < short && old[a] == now[a] do a += 1
	// (Whole characters: "é" and "è" begin with the same byte.)
	for a > 0 && ((a < len(old) && !utf8.rune_start(old[a])) || (a < len(now) && !utf8.rune_start(now[a]))) do a -= 1
	b := 0
	for b < short - a && old[len(old) - 1 - b] == now[len(now) - 1 - b] do b += 1
	for b > 0 && !utf8.rune_start(old[len(old) - b]) do b -= 1
	// old[a : len(old) - b] became now[a : len(now) - b].
	from, to, moved := i32(a), i32(len(old) - b), i32(len(now) - len(old))
	kept := 0
	for r in h.list {
		r := r
		if r.from >= to do r.from += moved
		else if r.from > from do r.from = to + moved
		if r.to >= to do r.to += moved
		else if r.to > from do r.to = from
		if r.from >= r.to do continue
		h.list[kept] = r
		kept += 1
	}
	resize(&h.list, kept)
	h.stale = true
}

// Works out how node `i`'s highlights look, with its style (pseudo_styles);
// `env` holds its variables.
@(private)
highlight_looks :: proc(ui: ^UI, i: u32, env: ^Var_Env) {
	if len(ui.highlights) == 0 do return
	h, has := ui.highlights[i]
	if !has do return
	for &l in h.looks {
		next := Highlight_Look{name = l.name}
		if .Highlight in ui.pseudo_elements {
			ui.style_index.highlight = l.name
			matches := matches_buffer(ui)
			collect_matches(ui, i, matches, env, .Highlight)
			if len(matches) > 0 {
				own: Var_Env
				set: Prop_Set
				st := cascade_matches(ui, i, matches[:], ui.nodes[i].style, env, &own, nil, .Highlight, &set)
				if prop_has(set, .Color) do next.color = st.color
				if prop_has(set, .Background_Color) do next.background = st.background
				if prop_has(set, .Text_Decoration_Line) {
					next.decoration = st.decoration
					if !prop_has(set, .Text_Decoration_Color) do next.decoration.color = st.color
				}
			}
		}
		if next == l do continue
		l = next
		h.stale = true
		ui.dirty += {.Paint}
	}
}

// The parts of node `i`'s displayed text (field_text) from `lo` to `hi` that
// highlights change, in order and apart; nil for none. Temp memory.
@(private)
highlight_segs :: proc(ui: ^UI, i: u32, lo, hi: int) -> []Highlight_Seg {
	if len(ui.highlights) == 0 || lo >= hi do return nil
	h, has := ui.highlights[i]
	if !has || (is_field(ui.nodes[i].kind) && field_opts(ui, i).password) do return nil
	if h.stale do highlights_flatten(ui, h)
	// From the node's own text to the text it shows: behind ::before, and
	// around an IME composition at the caret.
	shift := gen_shift(ui, i)
	at, room := max(int), 0
	if ui.preedit != "" && i == live(ui, ui.focused) do at, room = int(ui.nodes[i].caret), len(ui.preedit)
	first, last := 0, len(h.segs)
	for first < last { // the first that ends past `lo`
		mid := (first + last) / 2
		to := int(h.segs[mid].to)
		if to + shift + (room if to > at else 0) > lo do last = mid
		else do first = mid + 1
	}
	out: [dynamic]Highlight_Seg
	for s in h.segs[first:] {
		from, to := int(s.from), int(s.to)
		if from >= at do from += room
		if to > at do to += room
		from, to = max(from + shift, lo), min(to + shift, hi)
		if int(s.from) + shift >= hi do break
		if from >= to do continue
		if out == nil do out = make([dynamic]Highlight_Seg, context.temp_allocator)
		s := s
		s.from, s.to = i32(from), i32(to)
		append(&out, s)
	}
	return out[:]
}

// `h.segs` from its list and looks: the ranges cut where another begins or
// ends, each part with what the last range over it to say something says.
@(private)
highlights_flatten :: proc(ui: ^UI, h: ^Highlights) {
	h.stale = false
	clear(&h.segs)
	apply :: proc(s: ^Highlight_Seg, l: ^Highlight_Look) {
		if l.color != nil do s.color = l.color
		if l.background[3] > 0 do s.background = l.background
		if l.decoration.lines != {} do s.decoration = l.decoration
	}
	apart := true
	for k in 1 ..< len(h.list) do if h.list[k].from < h.list[k - 1].to {
		apart = false
		break
	}
	if apart {
		for r in h.list {
			s := Highlight_Seg{from = r.from, to = r.to}
			apply(&s, &h.looks[r.look])
			append(&h.segs, s)
		}
		return
	}
	// The text between one place where a range begins or ends and the next looks
	// the same throughout. For each property, the ranges from the last to the
	// first fill such parts that have none yet; `next` leads past the filled ones,
	// so each is filled once however many ranges are over it.
	cuts := make([]i32, 2 * len(h.list), context.temp_allocator)
	for r, k in h.list do cuts[2 * k], cuts[2 * k + 1] = r.from, r.to
	sort_by(cuts, proc(a, b: i32) -> bool {return a < b})
	n := 1
	for c in cuts[1:] do if c != cuts[n - 1] {
		cuts[n] = c
		n += 1
	}
	cuts = cuts[:n]
	parts := make([]Highlight_Seg, n - 1, context.temp_allocator)
	for &p, k in parts do p.from, p.to = cuts[k], cuts[k + 1]
	next := make([]i32, n, context.temp_allocator)
	for prop in 0 ..< 3 {
		for &to, k in next do to = i32(k)
		#reverse for r in h.list {
			l := h.looks[r.look]
			own: Highlight_Look // the look's `prop` alone
			switch prop {
			case 0: own.color = l.color
			case 1: own.background = l.background
			case 2: own.decoration = l.decoration
			}
			if own.color == nil && own.background[3] == 0 && own.decoration.lines == {} do continue
			for k := next_open(next, cut_at(cuts, r.from)); cuts[k] < r.to; k = next_open(next, k) {
				apply(&parts[k], &own)
				next[k] = i32(k + 1)
			}
		}
	}
	for p in parts do if p.color != nil || p.background[3] > 0 || p.decoration.lines != {} do append(&h.segs, p)

	// Where `at` is in `cuts`.
	cut_at :: proc(cuts: []i32, at: i32) -> int {
		lo, hi := 0, len(cuts)
		for lo < hi {
			mid := (lo + hi) / 2
			if cuts[mid] < at do lo = mid + 1
			else do hi = mid
		}
		return lo
	}
	// The first part from `k` on that is not filled, shortening the way there.
	next_open :: proc(next: []i32, k: int) -> int {
		k := k
		for int(next[k]) != k {
			next[k] = next[next[k]]
			k = int(next[k])
		}
		return k
	}
}

// The color of the glyph for byte `at` of a line whose highlights are `segs`
// (offsets in the line); `color` where none gives one.
@(private)
highlight_color :: proc(segs: []Highlight_Seg, at: i32, color: Color) -> Color {
	lo, hi := 0, len(segs)
	for lo < hi {
		mid := (lo + hi) / 2
		if segs[mid].to > at do hi = mid
		else do lo = mid + 1
	}
	if lo == len(segs) || segs[lo].from > at do return color
	return segs[lo].color.? or_else color
}

// `segs` in the offsets of a line, or piece of one, that starts at `start` and
// shows `kept` bytes of the text, then what makes it `shown` long (a hyphen,
// "…"): that looks as the character before it does.
@(private)
highlight_line :: proc(segs: []Highlight_Seg, start, kept, shown: int) -> []Highlight_Seg {
	for &s in segs {
		s.from, s.to = s.from - i32(start), s.to - i32(start)
		if int(s.from) >= kept do s.from = i32(shown)
		if int(s.to) >= kept do s.to = i32(shown)
	}
	return segs
}

// The backgrounds of the highlights of text `i`, line by line, under its
// selection and its text (a node with runs: paint_text).
@(private)
paint_highlight_backgrounds :: proc(ui: ^UI, i: u32, opacity, scale: f32, out: ^[dynamic]Draw_Cmd) {
	if len(ui.highlights) == 0 || i not_in ui.highlights do return
	text := field_text(ui, i)
	lines, line_h := text_lines(ui, i)
	view, shown := paint_visible(ui)
	cull := shown && !vertical_text(ui, i)
	cut := line_cut(ui, i)
	for l, k in lines {
		if cull && ((l.y + line_h) * scale < view.y || l.y * scale > view.y + view.h) do continue
		segs := highlight_segs(ui, i, l.start, l.end)
		if segs == nil do continue
		line, kept, x, _ := cut_line(ui, i, text, l, k, len(lines), cut)
		for s in highlight_line(segs, l.start, kept, len(line)) {
			if s.background[3] == 0 do continue
			for sp in text_spans(ui, i, line, int(s.from), int(s.to), l.justify) {
				append(out, Draw_Rect{rect = snap(scaled(Rect{x + sp[0], l.y, sp[1] - sp[0], line_h}, scale)), fill = s.background, opacity = opacity})
			}
		}
	}
}

// The decorations of the highlights `segs` (in offsets of `str`, a line or a
// piece of one that starts at physical `x`), those under the glyphs or over
// them (`through`); `node` styles the text, `opts` a piece's shaping.
@(private)
paint_highlight_decorations :: proc(ui: ^UI, node: u32, face: ^Font_Face, s: ^Style, segs: []Highlight_Seg, str: string, x, baseline, scale, opacity: f32, through: bool, out: ^[dynamic]Draw_Cmd, justify: f32 = 0, opts: ^Shape_Opts = nil) {
	for g in segs {
		if g.decoration.lines == {} do continue
		d := g.decoration
		for sp in text_spans(ui, node, str, int(g.from), int(g.to), justify, opts = opts) {
			paint_decorations(ui, face, s, slice_one(&d), x + sp[0] * scale, x + sp[1] * scale, baseline, scale, opacity, through, out)
		}
	}
}

// Whether a rule for `::highlight()` is about the name being matched
// (highlight_looks).
@(private)
highlight_named :: #force_inline proc(ui: ^UI, sel: ^css.Selector) -> bool {
	return sel.pseudo_element != .Highlight || sel.highlight == ui.style_index.highlight
}

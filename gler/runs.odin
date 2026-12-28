package gler

import "core:math"
import "core:strings"
import raster "raster"

// Inline runs: a text-bearing node's ::before and ::after text
// (generated.odin) shows before and after its own text, wrapping with it,
// each in its pseudo-element's style as a CSS inline box: its own font,
// size, spacing, color, decorations and shadows; its inline-start and
// inline-end margin, border and padding take room on the line where the
// box starts and ends (the inline sides follow the writing mode and
// direction); its background and borders paint around its text (block-side
// padding and borders do not move lines). A line is as tall as the tallest
// line box of the runs on it, and the node's own, aligned on one baseline
// (line_boxes). Bidi reorders the line whole, across
// runs: one with text of both directions shows as a piece for each stretch of
// one direction (run_pieces). The node's caret and selection stay in its content
// (offsets shift by the ::before text).
//
// A text node's spans (`span`, `link`: nodes of their own, its children)
// are runs the same way, after its own text: its content is its own text
// and then each displayed span's (`content_text`), one inline formatting
// context. Layout gives each span the bounds of its boxes on the lines it
// is on (`place_spans`), hit testing finds the span under a point
// (`span_at`), and its selection runs across them.

// Which text a run shows: the node's ::before text, its own, a span's, its
// ::after text.
@(private)
Run_Kind :: enum u8 {
	Before,
	Own,
	Span,
	After,
}

// A run names its style by node and kind (run_style), never by address:
// node styles live in the #soa store and pseudo-element styles in an array
// that adding one replaces, so a pointer kept across either moving would
// dangle.
@(private)
Text_Run :: struct {
	start, end:  int, // in the node's displayed text (field_text)
	face:        int,
	lead, trail: f32, // inline-start and inline-end margin, border and padding, px
	node:        u32, // the node whose text it is (the text node; a span's own), or the text node of its ::before/::after
	kind:        Run_Kind,
	lang:        i32, // a span's own language's hyphenation (hyph_lang), HYPH_INHERIT for its paragraph's
}

// The style run `r` shows its text in.
@(private)
run_style :: proc(ui: ^UI, r: Text_Run) -> ^Style {
	switch r.kind {
	case .Before:
		return &pseudo_entry(ui, r.node, .Before).style
	case .After:
		return &pseudo_entry(ui, r.node, .After).style
	case .Own, .Span:
	}
	return ui.nodes[r.node].style
}

@(private)
has_runs :: #force_inline proc(ui: ^UI, i: u32) -> bool {
	return ui.nodes[i].bits & {.Gen_Inline_Before, .Gen_Inline_After} != {} || has_spans(ui, i)
}

// Whether text node `i` holds spans (its children; a text node without
// children answers at once).
@(private)
has_spans :: #force_inline proc(ui: ^UI, i: u32) -> bool {
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do if is_span(ui.nodes[c].kind) do return true
	return false
}

// Whether span `c` shows in its paragraph (`display: none` takes it out).
@(private)
span_shown :: #force_inline proc(ui: ^UI, c: u32) -> bool {
	return is_span(ui.nodes[c].kind) && ui.nodes[c].style.display != .None
}

// The text node a press on node `i` selects in: a span's paragraph (a link
// takes presses itself, but in an editable paragraph), else `i`.
@(private)
text_owner :: proc(ui: ^UI, i: u32) -> u32 {
	if i == 0 do return 0
	k := ui.nodes[i].kind
	return ui.nodes[i].parent if k == .Span || (k == .Link && is_rich(ui, ui.nodes[i].parent)) else i
}

// Where the node's content starts in its displayed text.
@(private)
gen_shift :: proc(ui: ^UI, i: u32) -> int {
	return len(node_ext(ui, i).gen_text[0]) if gen_inline(ui, i, 0) else 0
}

// A span's computed style without what does not apply to an inline box:
// positioning, z-index, transforms, filters, clipping, masks, blending,
// box shadows, border images, overflow, and percentage paddings and
// margins (their px parts stay). Its opacity applies to its own text and
// box (it is never a stacking context).
@(private)
span_style :: proc(s: ^Style) {
	s.position, s.inset, s.has_z, s.z_index = .Static, {}, false, 0
	s.transform, s.filter, s.backdrop_filter, s.clip_path, s.mask_image = 0, 0, 0, 0, 0
	s.isolate, s.blend, s.will_change = false, .Normal, 0
	s.shadows, s.border_image, s.overflow = 0, 0, {.Visible, .Visible}
	s.padding_pct, s.margin_pct, s.edge_calc = {}, {}, {}
}

// The node's content, which its caret and selection offsets are in: its
// text, then its displayed spans' (temp-allocated when it has spans).
@(private)
content_text :: proc(ui: ^UI, i: u32) -> string {
	if !has_spans(ui, i) do return ui.nodes[i].text
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, ui.nodes[i].text)
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do if span_shown(ui, c) do strings.write_string(&b, ui.nodes[c].text)
	return strings.to_string(b)
}

// The node's displayed text: its runs around `own` (temp-allocated), each
// in its text-transform; an editable paragraph's IME composition in the
// span it shows in (preedit_host).
@(private)
run_text :: proc(ui: ^UI, i: u32, own: string) -> string {
	n := &ui.nodes[i]
	gen := node_ext(ui, i).gen_text
	b := strings.builder_make(context.temp_allocator)
	if gen_inline(ui, i, 0) do strings.write_string(&b, transform_text(gen[0], pseudo_entry(ui, i, .Before).style.text_transform))
	host, at := preedit_host(ui, i)
	strings.write_string(&b, transform_text(ui.preedit, n.style.text_transform) if host == i else own)
	for c := n.first_child; c != 0; c = ui.nodes[c].next_sibling {
		if !span_shown(ui, c) do continue
		text := ui.nodes[c].text
		if c == host do text = strings.concatenate({text[:at], ui.preedit, text[at:]}, context.temp_allocator)
		strings.write_string(&b, transform_text(text, ui.nodes[c].style.text_transform))
	}
	if gen_inline(ui, i, 1) do strings.write_string(&b, transform_text(gen[1], pseudo_entry(ui, i, .After).style.text_transform))
	return strings.to_string(b)
}

// Node `i`'s runs in reading order, nil without generated runs or spans.
@(private)
node_runs :: proc(ui: ^UI, i: u32) -> []Text_Run {
	if !has_runs(ui, i) do return nil
	n := &ui.nodes[i]
	// The inline-start and inline-end sides: those of the text frame
	// (run_sides), swapped right to left.
	sides := run_sides(ui, i)
	start, end := sides[3], sides[1]
	if n.style.text_dir == .Rtl do start, end = end, start
	box :: proc(ui: ^UI, a, b: int, node: u32, kind: Run_Kind, start, end: int) -> Text_Run {
		r := Text_Run{start = a, end = b, node = node, kind = kind, lang = HYPH_INHERIT}
		if kind == .Span {
			if l := node_ext(ui, node).lang; l != "" do r.lang = lang_index(ui, l)
		}
		s := run_style(ui, r)
		r.face = style_face(ui, s)
		r.lead = s.margin[start] + s.border_width[start] + s.padding[start]
		r.trail = s.margin[end] + s.border_width[end] + s.padding[end]
		return r
	}
	out := make([dynamic]Text_Run, 0, 3, context.temp_allocator)
	gen := node_ext(ui, i).gen_text
	at := len(gen[0]) if gen_inline(ui, i, 0) else 0
	if gen_inline(ui, i, 0) do append(&out, box(ui, 0, at, i, .Before, start, end))
	spans := has_spans(ui, i)
	host, _ := preedit_host(ui, i) // its composition shows in it
	// An editable paragraph always has a line for the caret, its spans all
	// hidden too.
	blank := is_rich(ui, i)
	for c := n.first_child; c != 0 && blank; c = ui.nodes[c].next_sibling do blank = !span_shown(ui, c)
	if !spans || n.text != "" || blank {
		own := len(ui.preedit) if host == i else len(n.text)
		append(&out, Text_Run{start = at, end = at + own, face = style_face(ui, ui.nodes[i].style), node = i, kind = .Own, lang = HYPH_INHERIT})
		at += own
	}
	if spans do for c := n.first_child; c != 0; c = ui.nodes[c].next_sibling {
		if !span_shown(ui, c) do continue
		size := len(ui.nodes[c].text) + (len(ui.preedit) if c == host else 0)
		append(&out, box(ui, at, at + size, c, .Span, start, end))
		at += size
	}
	if gen_inline(ui, i, 1) do append(&out, box(ui, at, at + len(gen[1]), i, .After, start, end))
	return out[:]
}

// For each side of node `i`'s text frame (top: a line's over side; right;
// bottom; left: the line's left-to-right start), the physical side of a
// run's box it is: vertical text's frame turns (vertical.odin; remap_cmds
// maps its rects back), so its inline sides are the top and bottom.
@(private)
run_sides :: proc(ui: ^UI, i: u32) -> [4]int {
	if !vertical_text(ui, i) do return {0, 1, 2, 3}
	return logical_sides(.Sideways_Lr if ui.nodes[i].style.writing_mode == .Sideways_Lr else .Vertical_Rl)
}

// The part of run `r` on the line (or paragraph) holding text[a:b], b
// being a wrap, the '\n' that ends it or the end of the text: the range
// lo..hi of its text there, whether its box starts and ends there, and
// whether it is there at all (`on`). Every offset is on one line: a wrap's
// on the line after it; a '\n' on the line it ends, with a box opening at
// it or closing right after it (browsers keep a box's edge with the forced
// break next to it, so it is not lost to a line of its own); the end of
// the text on the last line (an empty ::after there).
@(private)
run_on_line :: proc(text: string, r: Text_Run, a, b: int) -> (lo, hi: int, starts, ends, on: bool) {
	nl := 1 if b < len(text) && text[b] == '\n' else 0
	end := b + nl if b < len(text) else b + 1 // the line holds offsets a..<end
	on = r.start < end && (r.end > a || (r.start == r.end && r.start >= a))
	return max(r.start, a), min(r.end, b), r.start >= a, r.end <= b + nl, on
}

// The first of `runs` that ends at byte `a` or after: none before it is on
// a line starting there (run_on_line).
@(private)
first_run_at :: proc(runs: []Text_Run, a: int) -> int {
	// Runs are in reading order: their ends ascend.
	k, hi := 0, len(runs)
	for k < hi {
		mid := (k + hi) / 2
		if runs[mid].end < a do k = mid + 1
		else do hi = mid
	}
	return k
}

// The runs of `runs` that any line of the paragraph text[p0:p1] can hold (nil
// without runs).
@(private)
para_runs :: proc(runs: []Text_Run, p0, p1: int) -> []Text_Run {
	if runs == nil do return nil
	k := first_run_at(runs, p0)
	end := k
	for end < len(runs) && runs[end].start <= p1 + 1 do end += 1
	return runs[k:end]
}

// The room the edges of the boxes of `runs` take on the line ending at
// byte `b` (run_on_line) from byte `a` on: the leads of those opening
// there, the trails of those closing there. For what follows a line's
// last ink: spaces before a box's edge still hang, the edge takes room.
@(private)
box_edges_from :: proc(text: string, runs: []Text_Run, a, b: int) -> (w: f32) {
	for r in runs[first_run_at(runs, a):] {
		if r.start > b + 1 do break
		_, _, starts, ends, on := run_on_line(text, r, a, b)
		if !on do continue
		if starts do w += r.lead
		if ends do w += r.trail
	}
	return
}

// Logical px from text[a] of every offset of text[a:b] (b - a + 1 values),
// each run shaped in its style (spaces `justify` px wider) and its box's
// edges taking room where it starts and ends on the line (run_on_line):
// where a box starts, the edge is the pen before its lead (a line starting
// there takes it), and text[b]'s is the pen after all (the trails ending
// there too, or right after the '\n' at b).
// Tab stops count from text[a] (the line's start, as it paints: run_pieces),
// the runs' boxes taking room; without `tabs` tabs are plain characters (the
// caller shifts them, wrap_paragraph).
@(private)
run_edges :: proc(ui: ^UI, text: string, a, b: int, runs: []Text_Run, justify: f32 = 0, tabs := true) -> []f32 {
	out := make([]f32, b - a + 1, context.temp_allocator)
	pen: f32
	fixed := -1 // where a box starts: later runs meeting there keep its edge
	for r in runs[first_run_at(runs, a):] {
		if r.start > b + 1 do break
		lo, hi, starts, ends, on := run_on_line(text, r, a, b)
		if !on || (lo == hi && !starts && !ends) do continue
		if starts {
			if lo != fixed do out[lo - a] = pen
			fixed = lo
			pen += r.lead
		}
		face := ui.fonts.faces[r.face]
		s := run_style(ui, r)
		scale := face.em_scale * s.font_size
		opts := line_opts(ui, face, s, justify)
		if !tabs do opts.tab = 0
		sh := shape(ui, face, text[lo:hi], at_line_offset(opts, face, s, text[lo:hi], pen))
		for p in lo + 1 ..< hi do out[p - a] = pen + sh.edges[p - lo] * scale
		pen += sh.edges[hi - lo] * scale
		if ends do pen += r.trail
		if hi != fixed || hi == b do out[hi - a] = pen
	}
	return out
}

// The px edges of text[p0:p1] from its start: shaped at one face and
// `opts` (`sh`: the cache entry, valid until the next text is shaped), or
// by its runs (`tabs`: see run_edges; `sh` nil).
@(private)
para_edges :: proc(ui: ^UI, face: ^Font_Face, scale: f32, opts: Shape_Opts, text: string, p0, p1: int, runs: []Text_Run, tabs := true) -> (out: []f32, sh: ^Shaped) {
	if runs != nil do return run_edges(ui, text, p0, p1, runs, tabs = tabs), nil
	sh = shaped_entry(ui, face, text[p0:p1], opts)
	out = make([]f32, p1 - p0 + 1, context.temp_allocator)
	for e, k in sh.edges do out[k] = e * scale
	return
}

// How far a run's line box reaches above and below the baseline its line
// shares (logical px): its line height around its font's rounded ascent and
// descent, half-leading floored, with the fallback faces `extra`. Vertical text
// centers on the run's primary font (as baseline_of).
@(private = "file")
run_box :: proc(ui: ^UI, i: u32, s: ^Style, face_index: int, extra: []u16) -> (box: [2]f32) {
	face := ui.fonts.faces[face_index]
	size := s.font_size
	asc, desc := math.round(face.ascent * face.em_scale * size), math.round(-face.descent * face.em_scale * size)
	if !vertical_text(ui, i) do for e in extra {
		if e == 0 do break
		f := ui.fonts.faces[e - 1]
		asc, desc = max(asc, math.round(f.ascent * f.em_scale * size)), max(desc, math.round(-f.descent * f.em_scale * size))
	}
	lh := line_height_px(ui, face, s, extra)
	above := math.floor((lh - asc - desc) / 2) + asc - run_drop(ui, i, face, s)
	return {above, lh - above}
}

// How far a run's own baseline is under the one the runs on its line share
// (logical px): 0, but in vertical text that is not all turned they share the
// middle of their fonts (CSS's central baseline, as in Chromium).
@(private)
run_drop :: proc(ui: ^UI, i: u32, face: ^Font_Face, s: ^Style) -> f32 {
	n := ui.nodes[i].style
	if n.writing_mode != .Vertical_Rl && n.writing_mode != .Vertical_Lr || n.text_orientation == .Sideways || !vertical_text(ui, i) do return 0
	asc, desc := math.round(face.ascent * face.em_scale * s.font_size), math.round(-face.descent * face.em_scale * s.font_size)
	return asc - math.ceil((asc + desc) / 2)
}

// Sets the `out` line boxes of `lines`, node `i`'s (its displayed `text` with `runs`),
// one under the other, and returns their height together. A line holds the
// line boxes of the runs on it (run_on_line) and, as in CSS, one of the node's
// own font and line height (the strut). An empty last line, after a '\n', is as
// tall as the run that ends there: what is typed on it goes on in its style.
@(private)
line_boxes :: proc(ui: ^UI, i: u32, text: string, runs: []Text_Run, lines: []Line, out: []Line_Box) -> f32 {
	strut := run_box(ui, i, ui.nodes[i].style, style_face(ui, ui.nodes[i].style), nil)
	boxes := make([][2]f32, len(runs), context.temp_allocator)
	for r, k in runs do boxes[k] = run_box(ui, i, run_style(ui, r), r.face, ui.nodes[i].text_faces[:])
	// Lines of one height in a row count from the first of them: no sum of
	// roundings.
	from, height: f32
	same := 0
	for l, n in lines {
		box := strut
		holds := false
		first := first_run_at(runs, int(l.start))
		for r, k in runs[first:] {
			if r.start > int(l.end) + 1 do break
			_, _, _, _, on := run_on_line(text, r, int(l.start), int(l.end))
			if !on do continue
			box = {max(box[0], boxes[first + k][0]), max(box[1], boxes[first + k][1])}
			holds = true
		}
		if !holds && first < len(runs) do box = {max(box[0], boxes[first][0]), max(box[1], boxes[first][1])}
		if h := box[0] + box[1]; h != height do from, height, same = from + f32(same) * height, h, 0
		out[n] = {from + f32(same) * height, height, box[0]}
		same += 1
	}
	return from + f32(same) * height
}

// One run's part of a line as it shows: its range of the displayed text,
// the text it shows (with the hyphen or "…" the line ends in), where that
// text starts (window x, logical px) and its width, and whether the box's
// inline-start and inline-end sides are on the line.
@(private)
Run_Piece :: struct {
	run:          int, // its index in the runs
	lo, hi:       int,
	str:          string,
	x, w:         f32,
	starts, ends: bool,
	opts:         Shape_Opts,
}

// `o` for `text` starting `from` px after its line's start, where tab stops
// count from (a tab-free text shapes the same wherever it starts, so its
// options stay as they are).
@(private)
at_line_offset :: proc(o: Shape_Opts, face: ^Font_Face, s: ^Style, text: string, from: f32) -> Shape_Opts {
	if from == 0 || o.tab <= 0 || s.font_size <= 0 || strings.index_byte(text, '\t') < 0 do return o
	r := o
	r.tab_origin = from / (face.em_scale * s.font_size)
	return r
}

// Line `l` of node `i` (displayed `text`) run by run, in reading order,
// laid out from l.x in visual order (UAX #9 over the whole line: a run is a
// piece for each stretch of it at one level, shaped in that direction; a box's
// start and end sides are its outermost pieces'). A hyphenated line ends in a hyphen in its last
// run's style; with `room` >= 0 the line ends in "…" within `room` px, in
// the style of the run it cuts (the runs after it dropped). `width` is the
// line's, box edges included.
@(private)
run_pieces :: proc(ui: ^UI, i: u32, text: string, l: Text_Line, runs: []Text_Run, room: f32 = -1) -> (pieces: []Run_Piece, width: f32) {
	out := make([dynamic]Run_Piece, context.temp_allocator)
	for k in first_run_at(runs, l.start) ..< len(runs) {
		r := runs[k]
		if r.start > l.end + 1 do break
		lo, hi, starts, ends, on := run_on_line(text, r, l.start, l.end)
		if !on || (lo == hi && !starts && !ends) do continue
		face := ui.fonts.faces[r.face]
		append(&out, Run_Piece{run = k, lo = lo, hi = hi, str = text[lo:hi], starts = starts, ends = ends, opts = line_opts(ui, face, run_style(ui, r), l.justify)})
	}
	if len(out) == 0 do return
	if l.hyphen {
		last := &out[len(out) - 1]
		last.str = strings.concatenate({last.str, hyphen_text(ui.fonts.faces[runs[last.run].face])}, context.temp_allocator)
	}
	if room >= 0 {
		// The last grapheme boundary of any run that leaves room for "…",
		// measured unjustified (a justified line is justified with its "…":
		// text_lines).
		cut_k, cut_p := 0, 0
		pen: f32
		for p, k in out {
			r := runs[p.run]
			face := ui.fonts.faces[r.face]
			s := run_style(ui, r)
			scale := face.em_scale * s.font_size
			if p.starts do pen += r.lead
			opts := line_opts(ui, face, s)
			tail := line_width(ui, face, scale, ELLIPSIS, opts)
			edges := shape(ui, face, p.str, at_line_offset(opts, face, s, p.str, pen)).edges
			bounds := grapheme_bounds(ui, p.str)
			for q in 0 ..= len(p.str) do if bounds[q] && pen + edges[q] * scale + tail <= room do cut_k, cut_p = k, q
			pen += edges[len(p.str)] * scale + (r.trail if p.ends else 0)
		}
		resize(&out, cut_k + 1)
		last := &out[cut_k]
		last.str = strings.concatenate({last.str[:cut_p], ELLIPSIS}, context.temp_allocator)
		last.hi = last.lo + min(cut_p, last.hi - last.lo)
		last.ends = false
	}
	rtl := ui.nodes[i].style.text_dir == .Rtl
	levels := split_levels(&out, rtl)
	// In reading order: a tab stop counts from the line's start, through the
	// pieces before it and their boxes.
	pen: f32
	for &p in out {
		r := runs[p.run]
		face := ui.fonts.faces[r.face]
		s := run_style(ui, r)
		if p.starts do pen += r.lead
		p.opts = at_line_offset(p.opts, face, s, p.str, pen)
		p.w = line_width(ui, face, face.em_scale * s.font_size, p.str, p.opts)
		pen += p.w + (r.trail if p.ends else 0)
	}
	order := visual_order(levels)
	if len(levels) > 0 do box_sides(out[:], order, rtl)
	x := l.x
	for k in 0 ..< len(out) {
		p := &out[order[k] if len(levels) > 0 else k]
		r := runs[p.run]
		lead, trail := r.lead if p.starts else 0, r.trail if p.ends else 0
		p.x = x + (trail if rtl else lead) // the box's left side: its end in rtl
		x += lead + p.w + trail
	}
	return out[:], x - l.x
}

// Cuts a line's pieces where bidi changes level, each to be shaped in its
// direction, and gives each one's level; nil for a line that shows in reading
// order (then nothing is cut). (A direction override, RLO or LRO, turns the
// order of the pieces it is over, not the letters in them.)
@(private = "file")
split_levels :: proc(out: ^[dynamic]Run_Piece, rtl: bool) -> []u8 {
	b := strings.builder_make(context.temp_allocator)
	for p in out do strings.write_string(&b, p.str)
	levels := bidi_levels(strings.to_string(b), rtl)
	if levels == nil do return nil
	whole := clone_slice(out[:], context.temp_allocator)
	clear(out)
	of := make([dynamic]u8, context.temp_allocator)
	at := 0
	for p in whole {
		n := len(p.str)
		lv := levels[at:at + n]
		for a := 0; a < n || a == 0; {
			e := a
			for e < n && lv[e] == lv[a] do e += 1
			q := p
			q.str = p.str[a:e]
			q.lo, q.hi = min(p.lo + a, p.hi), min(p.lo + e, p.hi)
			q.starts, q.ends = p.starts && a == 0, p.ends && e == n
			level := lv[a] if n > 0 else u8(1 if rtl else 0)
			q.opts.rtl = level & 1 == 1
			append(out, q)
			append(&of, level)
			if e == n do break
			a = e
		}
		at += n
	}
	return of[:]
}

// A box in several pieces has its start side on the first of them as they show
// in the paragraph's direction, its end side on the last.
@(private = "file")
box_sides :: proc(pieces: []Run_Piece, order: []int, rtl: bool) {
	for k := 0; k < len(pieces); {
		e := k + 1
		for e < len(pieces) && pieces[e].run == pieces[k].run do e += 1
		starts, ends := pieces[k].starts, pieces[e - 1].ends
		if e - k > 1 && (starts || ends) {
			for &p in pieces[k:e] do p.starts, p.ends = false, false
			left, right := -1, -1
			for o in order do if o >= k && o < e {
				if left < 0 do left = o
				right = o
			}
			pieces[right if rtl else left].starts = starts
			pieces[left if rtl else right].ends = ends
		}
		k = e
	}
}

// What paint_runs_line paints of a line.
@(private)
Runs_Part :: enum u8 {
	Boxes,   // the inline boxes' backgrounds and borders
	Shadows, // the text's shadows
	Text,    // the text and its decorations
}

// Line `l` of node `i` as `pieces` (run_pieces) of its `runs`: each box's
// background and borders, then its text's shadows, then its decorations
// and glyphs (in `color` instead of the runs' own when given, without
// shadows; only its content's runs, its own text and its spans', then), or
// the `parts` asked, with the content's highlights `marks` (in offsets of the
// node's displayed text). A span with `visibility: hidden` paints nothing and
// keeps its room.
@(private)
paint_runs_line :: proc(ui: ^UI, i: u32, l: Text_Line, pieces: []Run_Piece, runs: []Text_Run, opacity, scale: f32, out: ^[dynamic]Draw_Cmd, color: Maybe(Color) = nil, parts := bit_set[Runs_Part]{.Boxes, .Shadows, .Text}, marks: []Highlight_Seg = nil) {
	shared := math.round(l.y * scale) + l.above * scale
	own_only := color != nil
	sides := run_sides(ui, i)
	rtl := ui.nodes[i].style.text_dir == .Rtl
	for part in Runs_Part {
		if part not_in parts || (part == .Shadows && own_only) do continue
		for &p in pieces {
			r := runs[p.run]
			s := run_style(ui, r)
			own := r.kind == .Own
			if own_only && (r.kind == .Before || r.kind == .After) do continue
			if s.visibility == .Hidden && !own do continue
			face := ui.fonts.faces[r.face]
			size := s.font_size * scale
			baseline := shared + run_drop(ui, i, face, s) * scale
			grun := style_run(ui, r.face, s)
			grun.opts = p.opts
			x0, x1 := p.x, p.x + p.w
			if part == .Boxes {
				// The inline box: content area, padding and border (each
				// frame side's, run_sides); its inline-start and inline-end
				// sides only where it starts and ends.
				if own_only || own do continue
				pad, bw: [4]f32
				for j in 0 ..< 4 do pad[j], bw[j] = s.padding[sides[j]], s.border_width[sides[j]]
				colors, styles := s.border_colors, border_line_styles(s)
				permute_sides(&colors, sides, true)
				permute_sides(&styles, sides, true)
				left_shown, right_shown := p.ends if rtl else p.starts, p.starts if rtl else p.ends
				if !left_shown do pad[3], bw[3] = 0, 0
				if !right_shown do pad[1], bw[1] = 0, 0
				asc, desc := math.round(face.ascent * face.em_scale * size), math.round(-face.descent * face.em_scale * size)
				left, right := x0 - pad[3] - bw[3], x1 + pad[1] + bw[1]
				top := baseline - asc - (pad[0] + bw[0]) * scale
				bottom := baseline + desc + (pad[2] + bw[2]) * scale
				border := bw * scale
				if s.background[3] > 0 || border != {} {
					rect := Rect{left * scale, top, (right - left) * scale, bottom - top}
					append(out, Draw_Rect{rect = rect, radii = box_radii(ui, s, rect.w / scale, rect.h / scale) * scale, border = border, fill = s.background, border_colors = colors, border_styles = styles, opacity = opacity * s.opacity})
				}
				continue
			}
			op := opacity * (1 if own else s.opacity)
			decos := text_decorations(ui, i, s)
			if part == .Shadows {
				paint_text_shadows(ui, s, r.face, grun, decos, p.str, x0 * scale, x1 * scale, baseline, scale, op, out)
				continue
			}
			own_marks: []Highlight_Seg
			if marks != nil && (own || r.kind == .Span) {
				own_marks = highlight_line(clone_slice(marks, context.temp_allocator), p.lo, p.hi - p.lo, len(p.str))
				grun.colors = own_marks
			}
			if len(decos) > 0 && !own_only do paint_decorations(ui, face, s, decos, x0 * scale, x1 * scale, baseline, scale, op, false, out)
			paint_highlight_decorations(ui, r.node, face, s, own_marks, p.str, x0 * scale, baseline, scale, op, false, out, opts = &p.opts)
			paint_line(ui, r.face, size, p.str, x0 * scale, baseline, color.? or_else s.color, op, out, grun)
			if len(decos) > 0 && !own_only do paint_decorations(ui, face, s, decos, x0 * scale, x1 * scale, baseline, scale, op, true, out)
			paint_highlight_decorations(ui, r.node, face, s, own_marks, p.str, x0 * scale, baseline, scale, op, true, out, opts = &p.opts)
		}
	}
}

// The pieces of node `i`'s content among `pieces` (its own text's, its
// spans'; not ::before or ::after), in reading order.
@(private)
content_pieces :: proc(pieces: []Run_Piece, runs: []Text_Run) -> []Run_Piece {
	out := make([dynamic]Run_Piece, 0, len(pieces), context.temp_allocator)
	for p in pieces do if k := runs[p.run].kind; k == .Own || k == .Span do append(&out, p)
	return out[:]
}

// The piece of `pieces` (some of one line's pieces) nearest to logical x
// `x`: the one whose box it is in, else the closest; nil for none.
@(private)
piece_at :: proc(ui: ^UI, i: u32, l: Text_Line, pieces: []Run_Piece, runs: []Text_Run, x: f32) -> ^Run_Piece {
	best: ^Run_Piece
	best_d := max(f32)
	for &p in pieces {
		b := piece_box(ui, i, l, p, runs[p.run])
		d := max(b.x - x, x - (b.x + b.w), 0)
		if d < best_d do best, best_d = &p, d
	}
	return best
}

// The border box piece `p` of line `l` paints (paint_runs_line, at scale 1:
// logical px in node `i`'s text frame): its
// content area, its font's ascent and descent about the baseline, with its
// padding and borders; its inline-start and inline-end sides only where it
// starts and ends.
@(private)
piece_box :: proc(ui: ^UI, i: u32, l: Text_Line, p: Run_Piece, r: Text_Run) -> Rect {
	s := run_style(ui, r)
	sides := run_sides(ui, i)
	rtl := ui.nodes[i].style.text_dir == .Rtl
	face := ui.fonts.faces[r.face]
	pad, bw: [4]f32
	for j in 0 ..< 4 do pad[j], bw[j] = s.padding[sides[j]], s.border_width[sides[j]]
	left_shown, right_shown := p.ends if rtl else p.starts, p.starts if rtl else p.ends
	if !left_shown do pad[3], bw[3] = 0, 0
	if !right_shown do pad[1], bw[1] = 0, 0
	baseline := math.round(l.y) + l.above + run_drop(ui, i, face, s)
	asc, desc := math.round(face.ascent * face.em_scale * s.font_size), math.round(-face.descent * face.em_scale * s.font_size)
	left, right := p.x - pad[3] - bw[3], p.x + p.w + pad[1] + bw[1]
	top, bottom := baseline - asc - pad[0] - bw[0], baseline + desc + pad[2] + bw[2]
	return {left, top, right - left, bottom - top}
}

// A span's box on one line (span_boxes).
@(private)
Span_Box :: struct {
	node: u32,
	rect: Rect, // window coordinates, logical px
}

// The boxes of text node `i`'s spans, line by line in reading order, where
// its rect puts them (vertical text's mapped to the window).
@(private)
span_boxes :: proc(ui: ^UI, i: u32) -> []Span_Box {
	out := make([dynamic]Span_Box, context.temp_allocator)
	runs := node_runs(ui, i)
	if len(runs) == 0 do return out[:]
	text := field_text(ui, i)
	lines := text_lines(ui, i)
	f, vertical := frame_of(ui, i, 1)
	for l in lines {
		pieces, _ := run_pieces(ui, i, text, l, runs)
		for p in pieces {
			r := runs[p.run]
			if r.kind != .Span do continue
			b := piece_box(ui, i, l, p, r)
			if vertical do b = vmap_rect(&f, b)
			append(&out, Span_Box{r.node, b})
		}
	}
	return out[:]
}

// Sets the rects of text node `i`'s spans (layout, once the node's box and
// lines are set): the bounds of each one's boxes. A span with none (not
// displayed, or on lines line-clamp drops) gets an empty rect at the
// content box's start.
@(private)
place_spans :: proc(ui: ^UI, i: u32) {
	// (Lines are read off the node's rect, which scrolling moves later.)
	rect := ui.nodes[i].rect
	ui.nodes[i].rect = ui.nodes[i].box
	boxes := span_boxes(ui, i)
	ui.nodes[i].rect = rect
	was := make([dynamic]Rect, context.temp_allocator)
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do if is_span(ui.nodes[c].kind) {
		append(&was, ui.nodes[c].box)
		ui.nodes[c].box.w = -1
	}
	for b in boxes {
		r := &ui.nodes[b.node].box
		r^ = b.rect if r.w < 0 else union_rect(r^, b.rect)
	}
	s := ui.nodes[i].style
	pad := ui.nodes[i].edges[PADDING]
	at := ui.nodes[i].box
	at.x += s.border_width[3] + pad[3]
	at.y += s.border_width[0] + pad[0]
	k := 0
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling {
		if !is_span(ui.nodes[c].kind) do continue
		if ui.nodes[c].box.w < 0 do ui.nodes[c].box = {at.x, at.y, 0, 0}
		if !ui.lay_all && !same_rect(was[k], ui.nodes[c].box) do lay_note(ui, c, was[k])
		k += 1
	}
}

// The span of text node `i` at `p` (in `i`'s layout space): the one whose
// box on the line at p's height spans p along the line; 0 for none, or
// when that span does not take the pointer (`visibility: hidden`,
// `pointer-events: none`): the node itself is hit there.
@(private)
span_at :: proc(ui: ^UI, i: u32, p: [2]f32) -> u32 {
	pos := p
	if f, vertical := frame_of(ui, i, 1); vertical do pos = vunmap(&f, pos)
	runs := node_runs(ui, i)
	if len(runs) == 0 do return 0
	lines := text_lines(ui, i)
	l := lines[line_at_y(lines, pos.y)]
	// Stated so that a point that is not a number (a transform that
	// flattens the box) hits no line.
	if !(pos.y >= l.y && pos.y < l.y + l.h) do return 0
	pieces, _ := run_pieces(ui, i, field_text(ui, i), l, runs)
	for q in pieces {
		r := runs[q.run]
		if r.kind != .Span do continue
		b := piece_box(ui, i, l, q, r)
		if pos.x < b.x || pos.x >= b.x + b.w do continue
		s := ui.nodes[r.node].style
		return r.node if s.visibility == .Visible && s.pointer_events == .Auto else 0
	}
	return 0
}

// The fallback faces a node's runs use (other than each run's own face),
// for its fallback faces (they grow each run's line-height: normal and
// line box, run_box).
@(private)
add_run_faces :: proc(ui: ^UI, text: string, runs: []Text_Run, faces: ^[MAX_FONT_LIST - 1]u16) {
	for r in runs {
		face := ui.fonts.faces[r.face]
		add_faces(faces, shaped_entry(ui, face, text[r.start:r.end], shape_opts(ui, face, run_style(ui, r))).faces)
	}
}

@(private)
border_line_styles :: proc(s: ^Style) -> (out: [4]raster.Line_Style) {
	for st, k in s.border_styles do out[k] = line_style(st)
	return
}

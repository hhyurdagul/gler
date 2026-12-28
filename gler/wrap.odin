package gler

import "base:runtime"
import "core:math"
import "core:slice"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

// Text layout: the lines of every text, button and textarea, computed by
// layout once the node's width is known and read by paint, hit testing,
// selection and carets. Text shows as written: '\n' always breaks; with
// `white-space: pre-wrap` (the initial value) lines also wrap at spaces, and
// with `overflow-wrap` other than normal a word too long for its line breaks
// between characters. Spaces at a wrap hang past the line's end (as in CSS).

// One line: a byte range of the node's text (a '\n' that ends it is not
// included; spaces before a wrap are) and the width of its ink-bearing part,
// a hyphen included when it broke at a hyphenation point (`hyphen`).
@(private)
Line :: struct {
	start, end: i32,
	width:      f32,
	hyphen:     bool,
}

// The box of a line with runs, as tall as what is on it (line_boxes): from `top`
// px under the first line's, its baseline `above` under its top. The lines of a
// text in one style are all as tall (node_line_height) and have none: a long
// text's are copied at every edit.
@(private)
Line_Box :: struct {
	top, height, above: f32,
}

// A line placed in window coordinates, logical px. A justified line's
// spaces are `justify` px wider each (its width then fills the line).
// `align` places a line of another width (one ending in "…") as this one:
// its x moves by `align` times the difference (0 left, 0.5 centered, 1
// right).
@(private)
Text_Line :: struct {
	start, end: int,
	x, y:       f32,
	width:      f32,
	justify:    f32,
	align:      f32,
	h:          f32,  // its line box's height
	above:      f32,  // its baseline under `y`, with runs (baseline_of)
	hyphen:     bool, // shows a hyphen after its text (not on line-clamp's last line, which ends in "…")
}

// The face, its scale (font units to px) and the line height for a style
// (its face alone: node_line_height adds the fallback faces a node uses).
@(private)
text_face :: proc(ui: ^UI, s: ^Style) -> (face_index: int, face: ^Font_Face, scale, line_h: f32) {
	face_index = style_face(ui, s)
	face = ui.fonts.faces[face_index]
	scale = face.em_scale * s.font_size
	line_h = line_height_px(ui, face, s)
	return
}

// Line height of node `i`'s text (logical px), with the fallback faces its
// text uses (wrap_node); with runs, its tallest line's.
@(private)
node_line_height :: proc(ui: ^UI, i: u32) -> f32 {
	if boxes := node_line_boxes(ui, i); boxes != nil {
		tallest: f32
		for b in boxes do tallest = max(tallest, b.height)
		return tallest
	}
	s := ui.nodes[i].style
	return line_height_px(ui, ui.fonts.faces[style_face(ui, s)], s, ui.nodes[i].text_faces[:])
}

// The widest line without wrapping (max-content, the first one indented)
// and, indented too, the widest part wrapping cannot break (min-content: a word, or a
// character with overflow-wrap: anywhere or word-break: break-word); with
// `all_runs`, each run in its style.
@(private)
text_widths :: proc(ui: ^UI, text: string, s: ^Style, all_runs: []Text_Run = nil, lang: i32 = HYPH_EN_US) -> (max_w, min_w: f32) {
	_, face, scale, _ := text_face(ui, s)
	opts := shape_opts(ui, face, s)
	wraps := s.white_space == .Pre_Wrap
	indent := s.text_indent.value if s.text_indent.unit == .Px else 0 // a % has no width to resolve against
	p0 := 0
	for {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		nl := strings.index_byte(text[p0:], '\n')
		p1 := len(text) if nl < 0 else p0 + nl
		para := text[p0:p1]
		runs := para_runs(all_runs, p0, p1)
		ex, sh := para_edges(ui, face, scale, opts, text, p0, p1, runs)
		// Wrapping, a paragraph wider than the window shows on several
		// lines (a box wider than the window or a dropdown's value aside:
		// paint_line shapes it again): they paint, not it.
		if wraps && sh != nil && ex[len(para)] > max(ui.size.x, ui.size.y) do shape_drop_glyphs(ui, sh)
		max_w = max(max_w, ex[len(para)] + indent)
		lead := indent // of its first part
		indent = 0
		if wraps && para != "" {
			if s.overflow_wrap == .Anywhere || s.word_break == .Break_Word {
				// One grapheme.
				bounds := grapheme_bounds(ui, para)
				prev := 0
				for p in 1 ..= len(para) {
					if !bounds[p] do continue
					min_w = max(min_w, ex[p] - ex[prev] + (lead if prev == 0 else 0))
					prev = p
				}
			} else {
				// The widest unbreakable run: between line break
				// opportunities (its trailing spaces hanging, box edges
				// after them not) or hyphenation points (a hyphen added).
				breaks, _ := line_breaks(ui, para, s.word_break)
				hyph := run_hyphen_points(ui, text, p0, p1, runs, {s.hyphens, lang})
				hw := line_width(ui, face, scale, hyphen_text(face), opts) if s.hyphens != .None else 0
				start := 0
				for p in 1 ..= len(para) {
					if !breaks[p] && (hyph == nil || !hyph[p]) do continue
					end := p
					for end > start && para[end - 1] == ' ' do end -= 1
					w := ex[end] - ex[start]
					if !breaks[p] do w += hw
					else if runs != nil do w += box_edges_from(text, runs, p0 + end, p0 + p)
					min_w = max(min_w, w + (lead if start == 0 else 0))
					start = p
				}
			}
		}
		if nl < 0 do break
		p0 = p1 + 1
	}
	if !wraps do min_w = max_w
	return
}

// Texts at least this long keep a copy of what their lines were wrapped
// from (`wrap_memo`), so an edit rewraps only the paragraphs it touched.
@(private)
WRAP_MEMO_MIN :: 2048

// Lays out node `i`'s text at content width `width` into ui.lines and sets
// its line range, text_size (at most line-clamp lines) and wrap_width.
// Returns the text's height. A long text whose style and width stand keeps
// the lines of the paragraphs before and after what changed in it (an
// incremental layout: a keystroke in a long textarea wraps one paragraph).
@(private)
wrap_node :: proc(ui: ^UI, i: u32, width: f32) -> f32 {
	s := ui.nodes[i].style
	_, face, scale, _ := text_face(ui, s)
	text := field_text(ui, i)
	first := len(ui.lines)
	wraps := s.white_space == .Pre_Wrap && ui.nodes[i].kind != .Input && ui.nodes[i].kind != .Dropdown // one line
	opts := shape_opts(ui, face, s)
	indent := text_indent_px(ui, s, width)
	runs := node_runs(ui, i)
	break_words := s.overflow_wrap != .Normal || s.word_break == .Break_Word
	n := &ui.nodes[i]
	old_first, old_count := int(n.line_first), int(n.line_count)
	memo := n.wrap_memo
	from, to := 0, -1 // the paragraphs wrapped again: from `from` up to the one at `to` (-1: the end)
	if !ui.lay_all && memo != "" && runs == nil && s.line_clamp == 0 && n.text_faces == {} && .Style not_in lay_flags(ui, i) &&
	   transmute(u32)width == transmute(u32)n.wrap_width && old_count > 0 && old_first + old_count <= len(ui.lines) &&
	   ui.lines[old_first].start == 0 && int(ui.lines[old_first + old_count - 1].end) == len(memo) {
		shared := min(len(text), len(memo))
		p := 0
		for p < shared && text[p] == memo[p] do p += 1
		q := 0
		for q < shared - p && text[len(text) - 1 - q] == memo[len(memo) - 1 - q] do q += 1
		if nl := strings.last_index_byte(text[:p], '\n'); nl >= 0 do from = nl + 1
		if nl := strings.index_byte(text[len(text) - q:], '\n'); nl >= 0 do to = len(text) - q + nl + 1
		keep_lines(ui, old_first, line_from(ui.lines[old_first:old_first + old_count], from))
	}
	mid := len(ui.lines)
	faces: [MAX_FONT_LIST - 1]u16 // of the paragraphs wrapped
	hy := Hyph{s.hyphens, hyph_lang(ui, i) if s.hyphens == .Auto else HYPH_EN_US}
	next := max(f32) // no line breaks for want of room
	wrap_text(ui, face, scale, text, width, indent, wraps, break_words, s.word_break, hy, opts, &ui.lines, runs, from, to, &faces, &next)
	new_end := len(ui.lines)
	if to >= 0 {
		// The paragraphs after the change, moved by what it added.
		delta := len(text) - len(memo)
		skip := line_from(ui.lines[old_first:old_first + old_count], to - delta)
		keep_lines(ui, old_first + skip, old_count - skip)
		if delta != 0 do for &l in ui.lines[new_end:] {
			l.start += i32(delta)
			l.end += i32(delta)
		}
	}
	n = &ui.nodes[i]
	if len(text) >= WRAP_MEMO_MIN && runs == nil {
		if text != memo {
			delete(n.wrap_memo, ui.allocator)
			n.wrap_memo = clone(text, ui.allocator)
		}
	} else if memo != "" {
		delete(n.wrap_memo, ui.allocator)
		n.wrap_memo = ""
	}
	clamped := s.line_clamp > 0 && len(ui.lines) - first > int(s.line_clamp)
	set_bit(ui, i, .Clamped, clamped)
	if clamped do resize(&ui.lines, first + int(s.line_clamp))
	count := len(ui.lines) - first
	n.line_first = u32(first)
	n.line_count = u32(count)
	n.wrap_width = width
	n.wrap_next = next if runs == nil && s.text_indent == {} && !clamped && from == 0 && to < 0 else 0
	// The fallback faces its lines use (taller ones grow line-height:
	// normal); kept lines used none. Wrapping shaped each paragraph whole:
	// its glyphs' faces are its lines' (a face is chosen per grapheme), so
	// the lines are shaped one by one only when line-clamp cut some, or
	// when the faces fill the list (which keeps those its lines meet first).
	n.text_faces = {}
	if runs != nil {
		add_run_faces(ui, text, runs, &n.text_faces)
	} else if clamped || faces[len(faces) - 1] != 0 {
		for l in ui.lines[mid:min(new_end, len(ui.lines))] do add_faces(&n.text_faces, shaped_entry(ui, face, text[l.start:l.end], opts).faces)
	} else {
		n.text_faces = faces
	}
	height: f32
	n.box_first = NO_BOXES
	if runs != nil {
		n.box_first = u32(len(ui.line_boxes))
		resize(&ui.line_boxes, len(ui.line_boxes) + count)
		height = line_boxes(ui, i, text, runs, ui.lines[first:], node_line_boxes(ui, i))
	} else {
		height = f32(count) * node_line_height(ui, i)
	}
	widest: f32
	for l, k in ui.lines[first:] do widest = max(widest, l.width + (indent if k == 0 else 0))
	n.text_size = {widest, height}
	return height
}

// The first of a node's `lines` that starts at byte `at` or after.
@(private = "file")
line_from :: proc(lines: []Line, at: int) -> int {
	k, hi := 0, len(lines)
	for k < hi {
		mid := (k + hi) / 2
		if int(lines[mid].start) < at do k = mid + 1
		else do hi = mid
	}
	return k
}

// Appends `count` lines of the store, from `first` on, to it again.
@(private = "file")
keep_lines :: proc(ui: ^UI, first, count: int) {
	// (Room first: the store may move from under a slice of it.)
	if need := len(ui.lines) + count; need > cap(ui.lines) do reserve(&ui.lines, max(need, 2 * cap(ui.lines)))
	append(&ui.lines, ..ui.lines[first:first + count])
}

// Whether text node `i`, neither its text nor its style changed, breaks into
// the same lines at `width` as at the one they were wrapped at: they all fit,
// and none has room for what follows it up to its next break.
@(private)
wrap_holds :: proc(ui: ^UI, i: u32, width: f32) -> bool {
	n := &ui.nodes[i]
	if n.line_count == 0 || int(n.line_first) + int(n.line_count) > len(ui.lines) do return false
	return n.wrap_next == max(f32) && n.style.white_space != .Pre_Wrap || n.wrap_next > width + 0.01 && n.text_size.x <= width + 0.01
}

// text-indent in px for a content box `width` wide.
@(private)
text_indent_px :: proc(ui: ^UI, s: ^Style, width: f32) -> f32 {
	#partial switch s.text_indent.unit {
	case .Percent: return s.text_indent.value * width / 100
	case .Calc:    return calc_px(ui, s.text_indent, width)
	}
	return s.text_indent.value
}

// `text` with text-transform applied rune by rune, each rune keeping its
// UTF-8 length (so byte offsets stay valid; a case mapping that would change
// it leaves the rune as written, as a byte that is no UTF-8 is).
// Temp-allocated.
@(private)
transform_text :: proc(text: string, mode: Text_Transform) -> string {
	if mode == .None do return text
	b := strings.builder_make(0, len(text), context.temp_allocator)
	word_start := true
	for cp, at in text {
		if cp == utf8.RUNE_ERROR && !strings.has_prefix(text[at:], "\uFFFD") {
			strings.write_byte(&b, text[at])
			word_start = true
			continue
		}
		to := cp
		switch mode {
		case .None:
		case .Uppercase:  to = unicode.to_upper(cp)
		case .Lowercase:  to = unicode.to_lower(cp)
		case .Capitalize: if word_start do to = unicode.to_title(cp)
		}
		if utf8.rune_size(to) != utf8.rune_size(cp) do to = cp
		strings.write_rune(&b, to)
		if unicode.is_letter(cp) || unicode.is_digit(cp) {
			word_start = false
		} else if cp != '\'' && cp != 0x2019 && !unicode.is_combining(cp) {
			word_start = true
		}
	}
	return strings.to_string(b)
}

// The text a node's lines are laid out from: a field's value with the IME
// composition in it, any other node's text (text-transform applied) with
// its generated runs around it (runs.odin).
@(private)
field_text :: proc(ui: ^UI, i: u32) -> string {
	if is_field(ui.nodes[i].kind) {
		text, _ := display_text(ui, i)
		return text
	}
	own := transform_text(ui.nodes[i].text if ui.nodes[i].text != "" else dropdown_hint(ui, i), ui.nodes[i].style.text_transform)
	if has_runs(ui, i) do return run_text(ui, i, own)
	// An editable paragraph without spans shows an IME composition as its
	// own text (its own text is "": rich_edit.odin).
	if host, _ := preedit_host(ui, i); host == i do return transform_text(ui.preedit, ui.nodes[i].style.text_transform)
	return own
}

@(private)
node_lines :: proc(ui: ^UI, i: u32) -> []Line {
	first := int(ui.nodes[i].line_first)
	if ui.nodes[i].line_count == 0 do return nil // not displayed: `line_first` is of a store since replaced
	return ui.lines[first:first + int(ui.nodes[i].line_count)]
}

// The boxes of node `i`'s lines, nil when they were wrapped without runs.
@(private)
node_line_boxes :: proc(ui: ^UI, i: u32) -> []Line_Box {
	n := &ui.nodes[i]
	first, count := int(n.box_first), int(n.line_count)
	if count == 0 || n.box_first == NO_BOXES || first + count > len(ui.line_boxes) do return nil
	return ui.line_boxes[first:first + count]
}

// Node_Data.box_first of lines without boxes.
@(private)
NO_BOXES :: max(u32)

// Breaks `text` into lines no wider than `width` (when `wraps`; the first
// line `indent` px narrower), one at least per paragraph. Each line holds
// one grapheme at least. With `runs`, each run shapes in its style. Only the
// paragraphs from byte `from` on (a paragraph start) are wrapped, up to the
// one starting at byte `to` (-1: to the end). Without runs, the fallback
// faces of those paragraphs are added to `faces` (add_faces).
@(private)
wrap_text :: proc(ui: ^UI, face: ^Font_Face, scale: f32, text: string, width, indent: f32, wraps, break_words: bool, mode: Word_Break, hyphens: Hyph, opts: Shape_Opts, out: ^[dynamic]Line, runs: []Text_Run = nil, from := 0, to := -1, faces: ^[MAX_FONT_LIST - 1]u16 = nil, next: ^f32 = nil) {
	start := from
	for start != to {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD() // a paragraph at a time: a long text's edges are many times its size
		nl := strings.index_byte(text[start:], '\n')
		end := len(text) if nl < 0 else start + nl
		if wraps {
			wrap_paragraph(ui, face, scale, text, start, end, width, indent if start == 0 else 0, break_words, mode, hyphens, opts, out, runs, faces, next)
		} else {
			ex, sh := para_edges(ui, face, scale, opts, text, start, end, runs)
			if sh != nil && faces != nil do add_faces(faces, sh.faces)
			append(out, Line{start = i32(start), end = i32(end), width = ex[end - start]})
		}
		if nl < 0 do break
		start = end + 1
	}
}

// Wraps text[p0:p1] (one paragraph) from its shaped edges at Unicode line
// break opportunities (after spaces, which hang; between ideographs; after
// hyphens...; as word-break `mode` allows), at hyphenation points when no
// opportunity fits (`hyphens`; the line then ends in a hyphen, which must
// fit too), or, with `break_words`, between graphemes of a word too long for
// the line. Its first line is `indent` px narrower. Without runs, its
// fallback faces are added to `faces` (add_faces) and, when it wraps, its
// shape's glyphs are dropped (shape_drop_glyphs: its lines paint).
// `next_width` comes down to the least width at which some line would take
// more than it does (0: not known).
@(private)
wrap_paragraph :: proc(ui: ^UI, face: ^Font_Face, scale: f32, text: string, p0, p1: int, full_width, indent: f32, break_words: bool, mode: Word_Break, hyphens: Hyph, opts: Shape_Opts, out: ^[dynamic]Line, all_runs: []Text_Run = nil, faces: ^[MAX_FONT_LIST - 1]u16 = nil, next_width: ^f32 = nil) {
	if p0 == p1 {
		append(out, Line{start = i32(p0), end = i32(p1)})
		return
	}
	para := text[p0:p1]
	runs := para_runs(all_runs, p0, p1)
	n := len(para)
	// Tab stops count from a line's start, as it paints (run_pieces). The
	// paragraph shapes once without them (each run in its style) and each
	// line adds its stops over its own span: cost linear in the text.
	line_tabs := strings.index_byte(para, '\t') >= 0
	tab_px: []f32 // each run's tab-size, px (0: none)
	if line_tabs {
		tab_px = make([]f32, max(len(runs), 1), context.temp_allocator)
		if runs != nil {
			for r, k in runs {
				rface := ui.fonts.faces[r.face]
				s := run_style(ui, r)
				tab_px[k] = shape_opts(ui, rface, s).tab * rface.em_scale * s.font_size
			}
		} else {
			tab_px[0] = opts.tab * scale
		}
		line_tabs = slice.any_of_proc(tab_px, proc(t: f32) -> bool {return t > 0})
	}
	tab_opts := opts
	if line_tabs do tab_opts.tab = 0
	// The hyphen first: `sh` stays valid while nothing else is shaped.
	hw := line_width(ui, face, scale, hyphen_text(face), opts) if hyphens.mode != .None else 0
	ex, sh := para_edges(ui, face, scale, tab_opts, text, p0, p1, runs, tabs = !line_tabs)
	if sh != nil && faces != nil do add_faces(faces, sh.faces)
	breaks, bounds := line_breaks(ui, para, mode)
	hyph := run_hyphen_points(ui, text, p0, p1, runs, hyphens) // nil: none
	// A line's width: its ink's, and the box edges after its hanging spaces.
	with_edges :: proc(text: string, runs: []Text_Run, ink: f32, ink_end, end: int) -> f32 {
		return ink + box_edges_from(text, runs, ink_end, end) if runs != nil else ink
	}
	if next_width != nil && (hyph != nil || line_tabs || opts.spacing < 0 || opts.word < 0) do next_width^ = 0
	// Edges that only go forward, and nothing else a line's width counts:
	// what fits is found by bisection.
	leaps := runs == nil && hyph == nil && !line_tabs
	if leaps do for k in 0 ..< n do leaps &= ex[k] <= ex[k + 1]
	first_line := len(out)
	defer if sh != nil && len(out) - first_line > 1 do shape_drop_glyphs(ui, sh)
	line_start := 0
	outer: for line_start < n {
		width := full_width - (indent if line_start == 0 else 0)
		base := ex[line_start]
		ink: f32       // width up to the last non-space
		ink_end := line_start // where that ends
		brk := -1      // the last break opportunity on the line
		brk_ink: f32   // the line's width if it ended there
		brk_hyph: bool // that break hyphenates
		off := line_start
		extra: f32 // the tabs' growth since the line start
		if leaps {
			// On to the last break the line reaches: all before it fits.
			at, past := line_start, n
			for at < past {
				mid := (at + past + 1) / 2
				if ex[mid] - base <= width do at = mid
				else do past = mid - 1
			}
			for at > line_start && !(breaks[at] && bounds[at]) do at -= 1
			if at > line_start {
				off, ink_end = at, at
				for ink_end > line_start && para[ink_end - 1] == ' ' && bounds[ink_end - 1] do ink_end -= 1
				ink = ex[ink_end] - base
			}
		}
		for off < n {
			ui.fonts.wrap_steps += 1
			if off > line_start {
				if breaks[off] {
					// Box edges after the hanging spaces must fit too (else
					// an earlier break, if the line has one).
					w := with_edges(text, runs, ink, p0 + ink_end, p0 + off)
					if w <= width + 0.01 || brk <= line_start do brk, brk_ink, brk_hyph = off, w, false
				} else if hyph != nil && hyph[off] && ink + hw <= width + 0.01 {
					brk, brk_ink, brk_hyph = off, ink + hw, true
				}
			}
			next := off + 1
			for next < n && !bounds[next] do next += 1
			if next == off + 1 && para[off] == ' ' {
				off = next // spaces never overflow: they hang
				continue
			}
			if line_tabs && para[off] == '\t' {
				// The run it is in; where that starts, its box's lead
				// comes first (and is not the tab's own width).
				run, lead := 0, f32(0)
				for r, k in runs {
					ui.fonts.wrap_steps += 1
					if p0 + off < r.start || p0 + off >= r.end do continue
					run = k
					if p0 + off == r.start do lead = r.lead
					break
				}
				if tab := tab_px[run]; tab > 0 {
					at := ex[off] - base + extra + lead
					stop := (math.floor(at / tab + 0.001) + 1) * tab
					extra += (stop - at) - (ex[next] - ex[off] - lead)
				}
			}
			right := ex[next] - base + extra
			if right > width + 0.01 && off > line_start {
				if brk > line_start {
					if next_width != nil {
						// With the text up to the break after it, the line
						// would be this wide.
						e := off + 1
						for e < n && !breaks[e] do e += 1
						for e > off + 1 && para[e - 1] == ' ' do e -= 1
						next_width^ = min(next_width^, ex[e] - base)
					}
					append(out, Line{start = i32(p0 + line_start), end = i32(p0 + brk), width = brk_ink, hyphen = brk_hyph})
					line_start = brk
					continue outer
				}
				if next_width != nil do next_width^ = 0
				if break_words {
					append(out, Line{start = i32(p0 + line_start), end = i32(p0 + off), width = ink})
					line_start = off
					continue outer
				}
				// No break yet: the word overflows until the next opportunity.
			}
			ink, ink_end = right, next
			off = next
		}
		append(out, Line{start = i32(p0 + line_start), end = i32(p1), width = with_edges(text, runs, ink, p0 + ink_end, p1)})
		return
	}
}

// The node's lines placed in its content box (window coordinates, logical px),
// aligned by text-align; a button's block is centered vertically, a
// textarea's scrolled, a checkbox's label placed after its indicator.
@(private)
text_lines :: proc(ui: ^UI, i: u32) -> []Text_Line {
	lines, _, _ := text_lines_in(ui, i, {-max(f32), max(f32)})
	return lines
}

// The lines of text_lines whose top is in `tops` alone (of a long text few
// show), the first of them being its line `first` of `count`.
@(private)
text_lines_in :: proc(ui: ^UI, i: u32, tops: [2]f32) -> (lines: []Text_Line, first, count: int) {
	s := ui.nodes[i].style
	boxes := node_line_boxes(ui, i)
	line_h := node_line_height(ui, i)
	content := input_content(ui, i)
	if offset := label_offset(ui, i); offset > 0 {
		content.x += label_shift(ui, i)
		content.w -= offset
	}
	top := content.y
	#partial switch ui.nodes[i].kind {
	case .Button, .Checkbox, .Toggle, .Radio, .Dropdown, .Option, .Tab, .Menu_Item: top += (content.h - frame_text_size(ui, i).y) / 2
	case .Textarea:
		from_start := [2]f32{-1 if ui.nodes[i].style.text_dir == .Rtl else 1, 1}
		scroll := scroll_px(ui, node_ext(ui, i).text_scroll * from_start)
		content.x -= scroll.x
		top -= scroll.y
	}
	src := node_lines(ui, i)
	if len(src) == 0 {
		out := make([]Text_Line, 1, context.temp_allocator)
		out[0] = {x = content.x, y = top, h = line_h}
		return out, 0, 1
	}
	line_top :: #force_inline proc(boxes: []Line_Box, k: int, line_h: f32) -> f32 {
		return boxes[k].top if boxes != nil else f32(k) * line_h
	}
	// Tops ascend: from the first that is not above, up to the first below.
	ends := [2]int{0, len(src)}
	for &end, side in ends {
		lo, hi := 0, len(src)
		for lo < hi {
			mid := (lo + hi) / 2
			y := top + line_top(boxes, mid, line_h)
			if y < tops[0] || (side == 1 && !(y > tops[1])) do lo = mid + 1
			else do hi = mid
		}
		end = lo
	}
	first = ends[0]
	out := make([]Text_Line, max(ends[1] - first, 0), context.temp_allocator)
	text := field_text(ui, i)
	rtl := s.text_dir == .Rtl
	clamped := .Clamped in ui.nodes[i].bits
	for &o, n in out {
		k := first + n
		l := src[k]
		y, h, above := top + line_top(boxes, k, line_h), line_h, f32(0)
		if boxes != nil do h, above = boxes[k].height, boxes[k].above
		avail := content.w
		x := content.x
		if k == 0 {
			// text-indent: from the start side.
			indent := text_indent_px(ui, s, content.w)
			avail -= indent
			if !rtl do x += indent
		}
		// The last line of a paragraph aligns by text-align-last.
		last := int(l.end) >= len(text) || text[l.end] == '\n'
		align := s.text_align
		if last {
			switch s.text_align_last {
			case .Auto:    if align == .Justify do align = .Start
			case .Start:   align = .Start
			case .Center:  align = .Center
			case .End:     align = .End
			case .Left:    align = .Left
			case .Right:   align = .Right
			case .Justify: align = .Justify
			}
		}
		width, justify := l.width, f32(0)
		if align == .Justify {
			// Spaces (not the hanging ones) share the room left. The line
			// line-clamp ends in "…" is justified with it (css-overflow-4:
			// alignment and justification measure the ellipsis with the
			// line's content): its content cut to leave room for it, its
			// spaces all before it.
			spaces: int
			line_w := l.width
			if clamped && k == len(src) - 1 {
				line_w, spaces = clamp_line(ui, i, text, l, avail)
			} else {
				line := text[l.start:l.end]
				end := len(line)
				for end > 0 && line[end - 1] == ' ' do end -= 1
				spaces = justify_spaces(ui, line[:end])
			}
			if spaces > 0 && line_w < avail {
				justify = (avail - line_w) / f32(spaces)
				width = avail
			}
			align = .Start
		}
		right := align == .Right || (align == .Start && rtl) || (align == .End && !rtl)
		place: f32 = 0.5 if align == .Center else (1 if right else 0)
		x += (avail - width) * place
		// The spaces that hang past a right-to-left line's end show at its
		// left: out of the room, not taking the text out at the right. (A
		// line cut with "…" keeps them inside.)
		if rtl && int(l.end) > int(l.start) && text[l.end - 1] == ' ' && !(clamped && k == len(src) - 1) {
			line := Text_Line{start = int(l.start), end = int(l.end), justify = justify}
			if runs := node_runs(ui, i); runs != nil {
				_, all := run_pieces(ui, i, text, line, runs)
				x -= all - width
			} else {
				face := ui.fonts.faces[style_face(ui, s)]
				x -= line_width(ui, face, face.em_scale * s.font_size, text[l.start:l.end], line_opts(ui, face, s, justify)) - width
			}
		}
		// line-clamp's last line ends in "…" instead of a hyphen.
		o = {int(l.start), int(l.end), x, y, width, justify, place, h, above, l.hyphen && !(clamped && k == len(src) - 1)}
	}
	return out, first, len(src)
}

// The line of `lines` (text_lines, one at least) at height `y`: the first for
// one above them, the last for one below.
@(private)
line_at_y :: proc(lines: []Text_Line, y: f32) -> int {
	k, hi := 0, len(lines) - 1
	for k < hi {
		mid := (k + hi) / 2
		if y >= lines[mid + 1].y do k = mid + 1
		else do hi = mid
	}
	return k
}

// The spaces of `line` justification widens (space_grapheme: U+0020 and
// U+00A0 alone, as shape widens them).
@(private)
justify_spaces :: proc(ui: ^UI, line: string) -> int {
	bounds := grapheme_bounds(ui, line)
	n, g := 0, 0
	for p in 1 ..= len(line) {
		if !bounds[p] do continue
		if space_grapheme(line[g:p]) do n += 1
		g = p
	}
	return n
}

// line-clamp's last line `l` of node `i` (displayed `text`) as it shows
// unjustified, ending in "…" within `room` px: its width and its spaces
// (justify_spaces) before the "…".
@(private = "file")
clamp_line :: proc(ui: ^UI, i: u32, text: string, l: Line, room: f32) -> (width: f32, spaces: int) {
	if runs := node_runs(ui, i); runs != nil {
		pieces, w := run_pieces(ui, i, text, Text_Line{start = int(l.start), end = int(l.end)}, runs, room)
		for p, k in pieces do spaces += justify_spaces(ui, p.str[:len(p.str) - (len(ELLIPSIS) if k == len(pieces) - 1 else 0)])
		return w, spaces
	}
	s := ui.nodes[i].style
	_, face, scale, _ := text_face(ui, s)
	opts := shape_opts(ui, face, s)
	shown := ellipsize(ui, face, s.font_size, text[l.start:l.end], room, opts)
	return line_width(ui, face, scale, shown, opts), justify_spaces(ui, shown[:len(shown) - len(ELLIPSIS)])
}

// Index of the line holding byte offset `at`: the last line starting at or
// before it (so an offset at a wrap belongs to the next line).
@(private)
line_of :: proc(lines: []Text_Line, at: int) -> int {
	k := 0
	for l, n in lines do if l.start <= at do k = n
	return k
}

// Window x of byte offset `at` in `line` of node `i`'s laid-out text.
@(private)
line_x :: proc(ui: ^UI, i: u32, text: string, line: Text_Line, at: int) -> f32 {
	return line.x + input_text_x(ui, i, text[line.start:line.end], clamp(at, line.start, line.end) - line.start, line.justify, line.hyphen)
}

// `line` of node `i`'s text as it shows: with the hyphen a line broken by
// hyphenation ends in (`hyphen`; temp-allocated then), so offsets into it
// are the line's and its carets fall where its glyphs paint.
@(private)
shown_line :: proc(ui: ^UI, i: u32, line: string, hyphen: bool) -> string {
	if !hyphen do return line
	return strings.concatenate({line, hyphen_text(ui.fonts.faces[style_face(ui, ui.nodes[i].style)])}, context.temp_allocator)
}

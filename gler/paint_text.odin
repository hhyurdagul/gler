package gler

import "core:math"
import "core:unicode/utf8"
import "core:strings"
import raster "raster"

// An input: selection, value (or placeholder), IME composition underline and
// caret, clipped to the content box and scrolled to keep the caret in view.
@(private)
paint_input :: proc(ui: ^UI, i: u32, s: ^Style, r: Rect, border: [4]f32, opacity, scale: f32, out: ^[dynamic]Draw_Cmd, ps: ^Paint_State) {
	pad := ui.nodes[i].edges[PADDING] * scale
	content := Rect {
		r.x + border[3] + pad[3],
		r.y + border[0] + pad[0],
		r.w - border[1] - border[3] - pad[1] - pad[3],
		r.h - border[0] - border[2] - pad[0] - pad[2],
	}
	if vertical_text(ui, i) do content.w, content.h = content.h, content.w // its logical frame
	face_index := style_face(ui, s)
	face := ui.fonts.faces[face_index]
	size := s.font_size * scale
	font_scale := face.em_scale * size
	lh := node_line_height(ui, i) * scale
	top := content.y + (content.h - lh) / 2
	baseline := line_baseline(ui, face, ui.nodes[i].text_faces[:] if !vertical_text(ui, i) else nil, size, top, lh)

	text, caret := display_text(ui, i)
	focused := i == live(ui, ui.focused)
	x0 := content.x + (input_shift(ui, i, text) - node_ext(ui, i).text_scroll.x) * scale
	x_at :: proc(ui: ^UI, i: u32, text: string, offset: int, x0, scale: f32) -> f32 {
		return x0 + input_text_x(ui, i, text, offset) * scale
	}

	push_clip(out, ps, vclip(ui, content))
	defer pop_clip(out, ps)

	anchor := shown_offset(ui, i, int(ui.nodes[i].anchor)) // a password's: in its mask
	selecting := (focused || .Selected in ui.nodes[i].bits) && ui.preedit == "" && anchor != caret
	sel_bg, sel_fg, recolor := selection_colors(ui, i, s)
	marks := highlight_segs(ui, i, 0, len(text))
	for m in marks do if m.background[3] > 0 do for sp in text_spans(ui, i, text, int(m.from), int(m.to)) {
		append(out, Draw_Rect{rect = snap(Rect{x0 + sp[0] * scale, top, (sp[1] - sp[0]) * scale, lh}), fill = m.background, opacity = opacity})
	}
	spans: [][2]f32
	if selecting {
		spans = text_spans(ui, i, text, min(anchor, caret), max(anchor, caret))
		if sel_bg[3] > 0 do for sp in spans {
			append(out, Draw_Rect{rect = snap(Rect{x0 + sp[0] * scale, top, (sp[1] - sp[0]) * scale, lh}), fill = sel_bg, opacity = opacity})
		}
	}

	if text == "" {
		if node_ext(ui, i).placeholder != "" do paint_placeholder(ui, i, s, x0, top, lh, opacity, scale, out)
	} else if s.color[3] > 0 || s.text_shadows != 0 || len(marks) > 0 {
		run := style_run(ui, face_index, s)
		decos := text_decorations(ui, i, s)
		x1 := x0 + line_width(ui, face, font_scale, text, run.opts)
		paint_text_shadows(ui, s, face_index, run, decos, text, x0, x1, baseline, scale, opacity, out)
		if len(decos) > 0 do paint_decorations(ui, face, s, decos, x0, x1, baseline, scale, opacity, false, out)
		paint_highlight_decorations(ui, i, face, s, marks, text, x0, baseline, scale, opacity, false, out)
		colored := run
		colored.colors = marks
		paint_line(ui, face_index, size, text, x0, baseline, s.color, opacity, out, colored)
		if len(decos) > 0 do paint_decorations(ui, face, s, decos, x0, x1, baseline, scale, opacity, true, out)
		paint_highlight_decorations(ui, i, face, s, marks, text, x0, baseline, scale, opacity, true, out)
		if selecting && recolor {
			for sp in spans {
				push_clip(out, ps, vclip(ui, snap(Rect{x0 + sp[0] * scale, top, (sp[1] - sp[0]) * scale, lh})))
				paint_line(ui, face_index, size, text, x0, baseline, sel_fg, opacity, out, run)
				pop_clip(out, ps)
			}
		}
	}
	if !focused do return

	thin := max(1, math.floor(scale))
	if ui.preedit != "" {
		start := int(ui.nodes[i].caret)
		a := x_at(ui, i, text, start, x0, scale)
		b := x_at(ui, i, text, start + len(ui.preedit), x0, scale)
		// In right-to-left text the composition's start is its right end.
		append(out, Draw_Rect{rect = snap(Rect{min(a, b), baseline + thin, abs(b - a), thin}), fill = s.color, opacity = opacity})
		if clause := ui.preedit_clause; clause[0] < clause[1] {
			a = x_at(ui, i, text, start + int(clause[0]), x0, scale)
			b = x_at(ui, i, text, start + int(clause[1]), x0, scale)
			append(out, Draw_Rect{rect = snap(Rect{min(a, b), baseline + thin, abs(b - a), 2 * thin}), fill = s.color, opacity = opacity})
		}
	}
	if (anchor == caret || ui.preedit != "") && s.caret_color[3] > 0 && ui.caret_on && is_editable(ui, i) && .Selected not_in ui.nodes[i].bits {
		cx := math.round(x_at(ui, i, text, caret, x0, scale))
		append(out, Draw_Rect{rect = Rect{cx, math.round(top), thin, math.round(lh)}, fill = s.caret_color, opacity = opacity})
	}
}

// A textarea: like an input, on wrapped lines that scroll vertically. As in
// browsers, scrolled text shows through the padding (clipped at the padding
// box, not the content box).
@(private)
paint_textarea :: proc(ui: ^UI, i: u32, s: ^Style, opacity, scale: f32, out: ^[dynamic]Draw_Cmd, ps: ^Paint_State) {
	r, b := snap(scaled(ui.nodes[i].rect, scale)), device_borders(s.border_width, scale)
	push_clip(out, ps, Rect{r.x + b[3], r.y + b[0], r.w - b[1] - b[3], r.h - b[0] - b[2]}, padding_radii(ui, i, scale))
	defer pop_clip(out, ps)

	text, caret := display_text(ui, i)
	focused := i == live(ui, ui.focused)
	anchor := int(ui.nodes[i].anchor)
	selecting := (focused || .Selected in ui.nodes[i].bits) && ui.preedit == "" && anchor != caret
	paint_highlight_backgrounds(ui, i, opacity, scale, out)
	if selecting do paint_text_selection(ui, i, s, opacity, scale, out)
	if text != "" {
		paint_text(ui, i, s, opacity, scale, out)
		if selecting do paint_selected_text(ui, i, s, opacity, scale, out, ps)
	} else if .Selected in ui.nodes[i].bits {
		paint_blank_selection(ui, i, s, opacity, scale, out)
	} else if node_ext(ui, i).placeholder != "" {
		lines, _ := text_lines(ui, i)
		paint_placeholder(ui, i, s, lines[0].x * scale, lines[0].y * scale, node_line_height(ui, i) * scale, opacity, scale, out)
	}
	if !focused do return

	lines, line_h := text_lines(ui, i)
	thin := max(1, math.floor(scale))
	if ui.preedit != "" {
		paint_preedit_lines(ui, i, s, text, int(ui.nodes[i].caret), lines, line_h, opacity, scale, out)
	}
	if (anchor == caret || ui.preedit != "") && s.caret_color[3] > 0 && ui.caret_on && is_editable(ui, i) && .Selected not_in ui.nodes[i].bits {
		l := lines[caret_line(ui, lines, caret)]
		cx := math.round(caret_shown_at(ui, i, text, l, caret, line_x(ui, i, text, l, caret)) * scale)
		append(out, Draw_Rect{rect = Rect{cx, math.round(l.y * scale), thin, math.round(line_h * scale)}, fill = s.caret_color, opacity = opacity})
	}
}

// The underline of the IME composition at offset `at` of field `i`'s displayed
// `text`, line by line: twice as thick under the clause being converted.
@(private = "file")
paint_preedit_lines :: proc(ui: ^UI, i: u32, s: ^Style, text: string, at: int, lines: []Text_Line, line_h, opacity, scale: f32, out: ^[dynamic]Draw_Cmd) {
	thin := max(1, math.floor(scale))
	_, face, _, _ := text_face(ui, s)
	for part, k in ([2][2]int{{0, len(ui.preedit)}, {int(ui.preedit_clause[0]), int(ui.preedit_clause[1])}}) {
		for l in lines {
			a, b := max(at + part[0], l.start), min(at + part[1], l.end)
			if a >= b do continue
			x0, x1 := shown_caret_x(ui, i, text, l, a), shown_caret_x(ui, i, text, l, b)
			y := baseline_of(ui, i, face, s, l.y, line_h, scale) + thin
			append(out, Draw_Rect{rect = snap(Rect{min(x0, x1) * scale, y, abs(x1 - x0) * scale, thin * f32(k + 1)}), fill = s.color, opacity = opacity})
		}
	}
}

// Physical-px baseline of a line of node `i`'s text whose top is `top`
// (logical px); `line_h` is the node's line height (text_lines).
@(private)
baseline_of :: proc(ui: ^UI, i: u32, face: ^Font_Face, s: ^Style, top, line_h, scale: f32) -> f32 {
	if has_runs(ui, i) {
		_, above := run_line_box(ui, i)
		return math.round(top * scale) + above * scale
	}
	// Vertical text centers on its primary font (CSS's central baseline,
	// as Chromium): fallback faces leave it be.
	extra := ui.nodes[i].text_faces[:] if !vertical_text(ui, i) else nil
	return line_baseline(ui, face, extra, s.font_size * scale, top * scale, line_h * scale)
}

// The baseline of a line `lh` tall whose top is `top` (physical px), as
// Chromium places it: the font's ascent and descent rounded to whole
// pixels (the largest of `face` and the fallback faces `extra` its text
// uses), the half-leading above them floored. `size` is the font size in
// physical px.
@(private)
line_baseline :: proc(ui: ^UI, face: ^Font_Face, extra: []u16, size, top, lh: f32) -> f32 {
	ascent := math.round(face.ascent * face.em_scale * size)
	descent := math.round(-face.descent * face.em_scale * size)
	for e in extra {
		if e == 0 do break
		f := ui.fonts.faces[e - 1]
		ascent = max(ascent, math.round(f.ascent * f.em_scale * size))
		descent = max(descent, math.round(-f.descent * f.em_scale * size))
	}
	return math.round(top) + math.floor((lh - ascent - descent) / 2) + ascent
}

// Highlight under the selected part of a text node or textarea, line by line
// (a node with runs: paint_runs_selection).
@(private)
paint_text_selection :: proc(ui: ^UI, i: u32, s: ^Style, opacity, scale: f32, out: ^[dynamic]Draw_Cmd) {
	a, b := int(ui.nodes[i].anchor), int(ui.nodes[i].caret)
	lo, hi := min(a, b), max(a, b)
	bg, _, _ := selection_colors(ui, i, s)
	if lo == hi || bg[3] == 0 do return
	text := field_text(ui, i)
	lines, line_h := text_lines(ui, i)
	cut := line_cut(ui, i)
	for l, k in lines {
		from, to := max(lo, l.start), min(hi, l.end)
		if from >= to do continue
		line, kept, x, _ := cut_line(ui, i, text, l, k, len(lines), cut)
		for sp in text_spans(ui, i, line, cut_offset(from - l.start, kept, len(line)), cut_offset(to - l.start, kept, len(line)), l.justify) {
			append(out, Draw_Rect{rect = snap(scaled(Rect{x + sp[0], l.y, sp[1] - sp[0], line_h}, scale)), fill = bg, opacity = opacity})
		}
	}
}

// An empty part of a document that is selected with others: a stretch of a space's width
// says so.
@(private)
paint_blank_selection :: proc(ui: ^UI, i: u32, s: ^Style, opacity, scale: f32, out: ^[dynamic]Draw_Cmd) {
	bg, _, _ := selection_colors(ui, i, s)
	if bg[3] == 0 do return
	lines, line_h := text_lines(ui, i)
	w := s.font_size * 0.35
	x := lines[0].x - (w if s.text_dir == .Rtl else 0)
	append(out, Draw_Rect{rect = snap(scaled(Rect{x, lines[0].y, w, line_h}, scale)), fill = bg, opacity = opacity})
}

// Byte `at` of a line of the text in what shows of it (cut_line): past the
// `kept` bytes is after the hyphen or "…".
@(private)
cut_offset :: proc(at, kept, shown: int) -> int {
	return shown if at >= kept else at
}

// The highlight under the selected part of line `l` (as `pieces`, cut to its
// room) of selected node `i` with `runs`: over the content's pieces (its own text,
// its spans), between their boxes and their text (paint_text).
@(private)
paint_runs_selection :: proc(ui: ^UI, i: u32, s: ^Style, l: Text_Line, pieces: []Run_Piece, runs: []Text_Run, line_h, opacity, scale: f32, out: ^[dynamic]Draw_Cmd) {
	shift := gen_shift(ui, i) // the selection is in the node's content
	a, b := int(ui.nodes[i].anchor) + shift, int(ui.nodes[i].caret) + shift
	from, to := max(min(a, b), l.start), min(max(a, b), l.end)
	bg, _, _ := selection_colors(ui, i, s)
	if from >= to || bg[3] == 0 do return
	for &p in content_pieces(pieces, runs) do for sp in text_spans(ui, runs[p.run].node, p.str, cut_offset(from - p.lo, p.hi - p.lo, len(p.str)), cut_offset(to - p.lo, p.hi - p.lo, len(p.str)), opts = &p.opts) {
		append(out, Draw_Rect{rect = snap(scaled(Rect{p.x + sp[0], l.y, sp[1] - sp[0], line_h}, scale)), fill = bg, opacity = opacity})
	}
}

// The selection's highlight (::selection's background-color, else
// accent-color) and, when ::selection sets `color`, the selected text's color.
@(private)
selection_colors :: proc(ui: ^UI, i: u32, s: ^Style) -> (bg: Color, fg: Color, recolor: bool) {
	bg = s.accent_color
	if st, set := pseudo_style(ui, i, .Selection); st != nil {
		if prop_has(set, .Background_Color) do bg = st.background
		if prop_has(set, .Color) do fg, recolor = st.color, true
	}
	return
}

// The selected text again in ::selection's color, clipped to the selection
// line by line (a text node or textarea).
@(private)
paint_selected_text :: proc(ui: ^UI, i: u32, s: ^Style, opacity, scale: f32, out: ^[dynamic]Draw_Cmd, ps: ^Paint_State) {
	_, fg, recolor := selection_colors(ui, i, s)
	shift := gen_shift(ui, i)
	a, b := int(ui.nodes[i].anchor) + shift, int(ui.nodes[i].caret) + shift
	lo, hi := min(a, b), max(a, b)
	if !recolor || lo == hi do return
	face_index, face, _, _ := text_face(ui, s)
	run := style_run(ui, face_index, s)
	text := field_text(ui, i)
	lines, line_h := text_lines(ui, i)
	runs := node_runs(ui, i)
	above: f32
	if runs != nil do _, above = run_line_box(ui, i, runs)
	cut := line_cut(ui, i)
	for l, k in lines {
		from, to := max(lo, l.start), min(hi, l.end)
		if from >= to do continue
		if runs != nil {
			// The selected parts of every piece, merged where they meet (a
			// selection across many spans is one stretch, or a few where
			// bidi reorders it), each repainting the line once under its
			// clip: not once per piece, which grows with the square of the
			// pieces on a line.
			pieces, _ := run_pieces(ui, i, text, l, runs)
			spans := make([dynamic][2]f32, context.temp_allocator)
			for &p in content_pieces(pieces, runs) do for sp in text_spans(ui, runs[p.run].node, p.str, from - p.lo, to - p.lo, opts = &p.opts) {
				append(&spans, [2]f32{p.x + sp[0], p.x + sp[1]})
			}
			sort_by(spans[:], proc(a, b: [2]f32) -> bool {return a[0] < b[0]})
			merged := 0
			for sp in spans {
				if merged > 0 && sp[0] <= spans[merged - 1][1] + 0.01 {
					spans[merged - 1][1] = max(spans[merged - 1][1], sp[1])
				} else {
					spans[merged] = sp
					merged += 1
				}
			}
			for sp in spans[:merged] {
				push_clip(out, ps, vclip(ui, snap(scaled(Rect{sp[0], l.y, sp[1] - sp[0], line_h}, scale))))
				paint_runs_line(ui, i, l, above, pieces, runs, opacity, scale, out, fg)
				pop_clip(out, ps)
			}
			continue
		}
		line, kept, x, _ := cut_line(ui, i, text, l, k, len(lines), cut)
		lrun := run
		lrun.opts = line_opts(ui, face, s, l.justify)
		for sp in text_spans(ui, i, line, cut_offset(from - l.start, kept, len(line)), cut_offset(to - l.start, kept, len(line)), l.justify) {
			push_clip(out, ps, vclip(ui, snap(scaled(Rect{x + sp[0], l.y, sp[1] - sp[0], line_h}, scale))))
			paint_line(ui, face_index, s.font_size * scale, line, x * scale, baseline_of(ui, i, face, s, l.y, line_h, scale), fg, opacity, out, lrun)
			pop_clip(out, ps)
		}
	}
}

// A field's placeholder in its ::placeholder style (else the field's), on
// the line box at `top` of height `lh` (physical px).
@(private)
paint_placeholder :: proc(ui: ^UI, i: u32, s: ^Style, x, top, lh, opacity, scale: f32, out: ^[dynamic]Draw_Cmd) {
	ts, op := s, opacity
	if ph, _ := pseudo_style(ui, i, .Placeholder); ph != nil do ts, op = ph, opacity * ph.opacity
	if ts.color[3] == 0 && ts.text_shadows == 0 do return
	face_index := style_face(ui, ts)
	face := ui.fonts.faces[face_index]
	size := ts.font_size * scale
	font_scale := face.em_scale * size
	baseline := line_baseline(ui, face, nil, size, top, lh)
	text := node_ext(ui, i).placeholder
	run := style_run(ui, face_index, ts)
	decos := text_decorations(ui, i, ts)
	x1 := x + line_width(ui, face, font_scale, text, run.opts)
	paint_text_shadows(ui, ts, face_index, run, decos, text, x, x1, baseline, scale, op, out)
	if len(decos) > 0 do paint_decorations(ui, face, ts, decos, x, x1, baseline, scale, op, false, out)
	paint_line(ui, face_index, size, text, x, baseline, ts.color, op, out, run)
	if len(decos) > 0 do paint_decorations(ui, face, ts, decos, x, x1, baseline, scale, op, true, out)
}

// Text nodes with more lines than this paint only the lines that show.
@(private = "file")
CULL_LINES :: 64

// The node's laid-out lines (wrap.odin), in its text color. With
// `text-overflow: ellipsis` on a clipping box, a line wider than the content
// box ends in "…" instead, as does the last line line-clamp keeps.
@(private)
paint_text :: proc(ui: ^UI, i: u32, s: ^Style, opacity, scale: f32, out: ^[dynamic]Draw_Cmd) {
	if s.color[3] == 0 && s.text_shadows == 0 && !has_runs(ui, i) && i not_in ui.highlights do return
	face_index, face, _, _ := text_face(ui, s)
	run := style_run(ui, face_index, s)
	decos := text_decorations(ui, i, s)
	text := field_text(ui, i)
	cut := line_cut(ui, i)
	clamped, left, room := cut.clamped, cut.left, cut.room
	runs := node_runs(ui, i)
	// Lines wholly above or below what shows paint nothing that shows (a
	// textarea's text scrolls inside its box; a long paragraph runs past the
	// window): they are left out, with room for glyphs taller than the line
	// box and for text shadows. Short paragraphs paint whole (whatever they
	// leave out a frame later paints when they scroll). Vertical text lays
	// its lines out in a frame of its own.
	view, shown := paint_visible(ui)
	cull := shown && (ui.nodes[i].kind == .Textarea || len(node_lines(ui, i)) > CULL_LINES) && !vertical_text(ui, i)
	line_h := node_line_height(ui, i)
	reach := 2 * line_h + s.font_size
	for sh in style_shadows(ui, s.text_shadows) do reach = max(reach, 2 * line_h + s.font_size + abs(sh.offset.y) + 1.5 * sh.blur)
	tops := [2]f32{-max(f32), max(f32)}
	if cull do tops = {view.y / scale - reach - 1, (view.y + view.h) / scale + reach + 1}
	lines, _ := text_lines(ui, i, tops)
	culled :: #force_inline proc(cull: bool, l: Text_Line, reach, scale: f32, view: Rect) -> bool {
		return cull && ((l.y + reach) * scale < view.y || (l.y - reach) * scale > view.y + view.h)
	}
	// More text follows line-clamp's last line: it ends in "…" (after its
	// hanging spaces, as Chromium; within its room, placed as the line was).
	// With text-overflow, a line wider than its room does, from the room's
	// left.
	if runs != nil {
		// Generated runs and spans paint run by run (runs.odin), a line at a
		// time as browsers paint line boxes (CSS 2.1 appendix E): its boxes'
		// backgrounds and borders, a selection's highlight, its text's
		// shadows, its text (a line's box or shadow can cover an earlier
		// line's text).
		_, above := run_line_box(ui, i, runs)
		for l, k in lines {
			if culled(cull, l, reach, scale, view) do continue
			last := clamped && k == len(lines) - 1
			line_room := room - (cut.indent if k == 0 else 0)
			overflows := !last && cut.ellipsis && l.width > room + 0.5
			pieces, w := run_pieces(ui, i, text, l, runs, line_room if last else (room if overflows else -1))
			dx := (l.width - w) * l.align if last else (left - l.x if overflows else 0)
			for &p in pieces do p.x += dx
			marks := highlight_segs(ui, i, l.start, l.end)
			if selected := text_selection_shown(ui, i); selected || marks != nil {
				paint_runs_line(ui, i, l, above, pieces, runs, opacity, scale, out, parts = {.Boxes})
				if marks != nil do for &p in content_pieces(pieces, runs) do for m in highlight_line(clone_slice(marks, context.temp_allocator), p.lo, p.hi - p.lo, len(p.str)) do if m.background[3] > 0 do for sp in text_spans(ui, runs[p.run].node, p.str, int(m.from), int(m.to), opts = &p.opts) {
					append(out, Draw_Rect{rect = snap(scaled(Rect{p.x + sp[0], l.y, sp[1] - sp[0], line_h}, scale)), fill = m.background, opacity = opacity})
				}
				if selected do paint_runs_selection(ui, i, s, l, pieces, runs, line_h, opacity, scale, out)
				paint_runs_line(ui, i, l, above, pieces, runs, opacity, scale, out, parts = {.Shadows, .Text}, marks = marks)
			} else {
				paint_runs_line(ui, i, l, above, pieces, runs, opacity, scale, out)
			}
		}
		return
	}
	// All lines' shadows first: they paint under all of the text.
	for pass in (0 if s.text_shadows != 0 else 1) ..< 2 {
		for l, k in lines {
			if culled(cull, l, reach, scale, view) do continue
			line, kept, x, w := cut_line(ui, i, text, l, k, len(lines), cut)
			lrun := run
			if l.justify != 0 do lrun.opts = line_opts(ui, face, s, l.justify)
			baseline := baseline_of(ui, i, face, s, l.y, line_h, scale)
			if pass == 0 {
				paint_text_shadows(ui, s, face_index, lrun, decos, line, x * scale, (x + w) * scale, baseline, scale, opacity, out)
				continue
			}
			marks := highlight_line(highlight_segs(ui, i, l.start, l.end), l.start, kept, len(line))
			lrun.colors = marks
			if len(decos) > 0 do paint_decorations(ui, face, s, decos, x * scale, (x + w) * scale, baseline, scale, opacity, false, out)
			paint_highlight_decorations(ui, i, face, s, marks, line, x * scale, baseline, scale, opacity, false, out, l.justify)
			paint_line(ui, face_index, s.font_size * scale, line, x * scale, baseline, s.color, opacity, out, lrun)
			if len(decos) > 0 do paint_decorations(ui, face, s, decos, x * scale, (x + w) * scale, baseline, scale, opacity, true, out)
			paint_highlight_decorations(ui, i, face, s, marks, line, x * scale, baseline, scale, opacity, true, out, l.justify)
		}
	}
}

// How node `i`'s lines are cut to its content box (paint_text).
@(private)
Line_Cut :: struct {
	ellipsis:           bool, // text-overflow: one wider than `room` ends in "…"
	clamped:            bool, // line-clamp: so does the last
	left, room, indent: f32,
}

@(private)
line_cut :: proc(ui: ^UI, i: u32) -> Line_Cut {
	s := ui.nodes[i].style
	c := input_content(ui, i)
	return {
		ellipsis = s.text_overflow == .Ellipsis && s.overflow[0] != .Visible,
		clamped = .Clamped in ui.nodes[i].bits,
		left = c.x + label_shift(ui, i),
		room = c.w - label_offset(ui, i),
		indent = text_indent_px(ui, s, c.w),
	}
}

// Line `l`, the `k`th of `count`, of node `i`'s `text` (without runs) as it
// paints, with its hyphen or cut with "…", its x and width, and how many bytes
// of the text it shows.
@(private)
cut_line :: proc(ui: ^UI, i: u32, text: string, l: Text_Line, k, count: int, cut: Line_Cut) -> (line: string, kept: int, x, w: f32) {
	line, kept, x, w = shown_line(ui, i, text[l.start:l.end], l.hyphen), l.end - l.start, l.x, l.width
	last := cut.clamped && k == count - 1
	if !last && !(cut.ellipsis && l.width > cut.room + 0.5) do return
	s := ui.nodes[i].style
	face := ui.fonts.faces[style_face(ui, s)]
	opts := line_opts(ui, face, s, l.justify)
	if last {
		// Cut unjustified: a justified line is justified with its "…"
		// (text_lines).
		line = ellipsize(ui, face, s.font_size, line, cut.room - (cut.indent if k == 0 else 0), line_opts(ui, face, s))
		w = line_width(ui, face, face.em_scale * s.font_size, line, opts)
		x = l.x + (l.width - w) * l.align
	} else {
		line, x = ellipsize(ui, face, s.font_size, line, cut.room, opts), cut.left
		w = line_width(ui, face, face.em_scale * s.font_size, line, opts)
	}
	kept = min(kept, len(line) - len(ELLIPSIS))
	return
}

// A line's text shadows, the last first (the first paints on top): its
// glyphs blurred (sigma = half the blur radius) and its decorations (sharp),
// offset and in the shadow's color. `x0`..`x1` and `baseline` are physical.
@(private)
paint_text_shadows :: proc(ui: ^UI, s: ^Style, face_index: int, run: Glyph_Run, decos: []Decoration, line: string, x0, x1, baseline, scale, opacity: f32, out: ^[dynamic]Draw_Cmd) {
	face := ui.fonts.faces[face_index]
	tinted := make([]Decoration, len(decos), context.temp_allocator)
	shadows := style_shadows(ui, s.text_shadows)
	for k := len(shadows) - 1; k >= 0; k -= 1 {
		sh := shadows[k]
		if sh.color[3] == 0 do continue
		d := sh.offset * scale
		// The offset is the window's: vertical text paints at its place in
		// the frame, moved in the window (paint_line by f.shift, the
		// decorations by vshift_cmds), the band each line flips in staying
		// its own.
		f := ui.vframe
		at := d if f == nil else [2]f32{}
		for &t, j in tinted {
			t = decos[j]
			if t.color[3] > 0 do t.color = sh.color
		}
		mark := len(out)
		if len(tinted) > 0 do paint_decorations(ui, face, s, tinted, x0 + at.x, x1 + at.x, baseline + at.y, scale, opacity, false, out)
		if f != nil {
			vshift_cmds(f, out[mark:], d)
			f.shift = d
		}
		paint_line(ui, face_index, s.font_size * scale, line, x0 + at.x, baseline + at.y, sh.color, opacity, out, run, sh.blur * scale / 2, shadow = true)
		mark = len(out)
		if len(tinted) > 0 do paint_decorations(ui, face, s, tinted, x0 + at.x, x1 + at.x, baseline + at.y, scale, opacity, true, out)
		if f != nil {
			vshift_cmds(f, out[mark:], d)
			f.shift = {}
		}
	}
}

@(private)
ELLIPSIS :: "\u2026"

// `line` cut at the last grapheme boundary that leaves room for "…" within
// `room` px, with "…" after it (temp-allocated).
@(private)
ellipsize :: proc(ui: ^UI, face: ^Font_Face, font_size: f32, line: string, room: f32, opts: Shape_Opts) -> string {
	scale := face.em_scale * font_size
	tail := line_width(ui, face, scale, ELLIPSIS, opts)
	edges := shape(ui, face, line, opts).edges
	bounds := grapheme_bounds(ui, line)
	cut := 0
	for k in 1 ..= len(line) do if bounds[k] && edges[k] * scale + tail <= room do cut = k
	return strings.concatenate({line[:cut], ELLIPSIS}, context.temp_allocator)
}

// How a style's glyphs are shaped and drawn: its shaping options and the
// slant synthesized when it asks for italic or oblique but the face is
// upright (neither italic nor oblique: at an angle of 0).
@(private)
Glyph_Run :: struct {
	opts:   Shape_Opts,
	slant:  i8, // degrees
	colors: []Highlight_Seg, // the line's highlights, in its offsets: their colors instead of the text's
}

@(private)
style_run :: proc(ui: ^UI, face_index: int, s: ^Style) -> Glyph_Run {
	face := ui.fonts.faces[face_index]
	run := Glyph_Run{opts = shape_opts(ui, face, s)}
	if s.font_style != .Normal && !face.italic && !face.ital && face.slant == 0 do run.slant = i8(math.round(s.oblique_angle))
	return run
}

// What paint_line last drew a shaped line's glyphs with, kept with the line
// in two slots (Shaped.masks: a line drawn twice a frame, as its text shadow
// and itself or as one label in two places, keeps both; a third way takes
// the slot drawn least recently): drawn again at the same pen x, size, slant
// and blur, its
// glyphs fall on the same subpixel offsets, so they take the same masks,
// without a glyph cache lookup each. Horizontal text only. Valid while the
// glyph cache freed nothing since (`epoch`, Fonts.atlas_epoch); before it
// trims, the masks count as drawn when the line last was (line_masks_mark).
@(private)
Line_Masks :: struct {
	key:    Line_Masks_Key,
	drawn:  u64, // the frame that last drew the line
	glyphs: []Line_Mask, // one per glyph; nil until drawn
	other:  bool, // some of them is of kind Other
}

@(private)
Line_Masks_Key :: struct {
	x, size: f32, // physical px
	blur:    u32, // glyph_blur_step
	slant:   i8,
	shadow:  bool,
	epoch:   u64,
}

// How a glyph of a line was drawn: not at all (a control, no cache entry),
// from a mask without ink, from mask `alpha` placed at window x `x` and
// `y0` below its pen, or another way it takes again each time (a color
// glyph, a huge glyph's tiles). `sub` is the mask's subpixel offset.
@(private)
Line_Mask :: struct {
	alpha:      []u8,
	x, y0, w, h: i32,
	sub:        u8,
	kind:       enum u8 {
		Skip,
		Empty,
		Mask,
		Other,
	},
}

// Marks the masks the lines took from their Line_Masks as drawn when the
// lines were, as the glyph cache lookups they replaced would have (its trim
// frees the least recently drawn).
@(private)
line_masks_mark :: proc(ui: ^UI) {
	f := &ui.fonts
	for _, s in f.shaped do if s.masks != nil do for &m in s.masks {
		if m.glyphs == nil || m.key.epoch != f.atlas_epoch do continue
		size := glyph_size_key(m.key.size)
		for lm, k in m.glyphs {
			if lm.kind != .Mask && lm.kind != .Empty do continue
			g := s.glyphs[k]
			key := Glyph_Key{face = g.face, sub_x = lm.sub, slant = m.key.slant, glyph = i32(g.id), size = size, blur = m.key.blur}
			if e, ok := &f.glyphs[key]; ok do e.used = max(e.used, m.drawn)
		}
	}
}

// Shaped glyphs of one line starting at pen position `x` on `baseline`
// (physical px; `size` is the font size in physical px), blurred by a
// Gaussian of `blur` sigma (physical px) for text shadows. Color (emoji)
// glyphs draw as images, or as their silhouette in `color` for a shadow.
@(private)
paint_line :: proc(ui: ^UI, face_index: int, size: f32, line: string, x, baseline: f32, color: Color, opacity: f32, out: ^[dynamic]Draw_Cmd, run := Glyph_Run{}, blur: f32 = 0, shadow := false) {
	face := ui.fonts.faces[face_index]
	font_scale := face.em_scale * size
	f := ui.vframe
	sh := shaped_entry(ui, face, line, run.opts, painted = true)
	// Horizontal text drawn as it was last time takes the masks it took
	// then; drawn otherwise, it keeps the ones it takes now. Text drawn
	// through a transform rasterizes its glyphs through it (unless they are
	// blurred), at pen positions the line's x does not tell: the long way.
	memo: ^Line_Masks
	reuse := false
	xf, through := glyph_transform(ui)
	through &&= glyph_blur_step(blur) == 0
	if f == nil && len(sh.glyphs) > 0 && !through {
		key := Line_Masks_Key{x = x, size = size, blur = glyph_blur_step(blur), slant = run.slant, shadow = shadow, epoch = ui.fonts.atlas_epoch}
		if sh.masks == nil {
			sh.masks = new([2]Line_Masks, ui.allocator)
			ui.fonts.shape_bytes += size_of(sh.masks^)
		}
		for &m in sh.masks do if m.glyphs != nil && m.key == key {
			memo, reuse = &m, true
			break
		}
		if !reuse {
			// The slot drawn least recently (an empty one first).
			memo = &sh.masks[0] if sh.masks[0].glyphs == nil || (sh.masks[1].glyphs != nil && sh.masks[0].drawn <= sh.masks[1].drawn) else &sh.masks[1]
			if len(memo.glyphs) != len(sh.glyphs) {
				ui.fonts.shape_bytes += (len(sh.glyphs) - len(memo.glyphs)) * size_of(Line_Mask)
				delete(memo.glyphs, ui.allocator)
				memo.glyphs = make([]Line_Mask, len(sh.glyphs), ui.allocator)
			}
			memo.key, memo.other = key, false
		}
		memo.drawn = ui.frame
	}
	// Glyphs wholly left or right of what shows are left out (a long line in
	// a narrow view), with room for a glyph's ink past its pen and a blur.
	// One left out keeps the long way in the memo (kind Other), so a wider
	// view later draws it.
	vis := [2]f32{-max(f32), max(f32)}
	if f == nil {
		if view, shown := paint_visible(ui); shown {
			margin := 2 * size + 3 * blur + 4
			vis = {view.x - margin, view.x + view.w + margin}
		}
	}
	if reuse && !memo.other && run.colors == nil {
		// Written in place, not appended one by one (most of every frame).
		n := len(out)
		non_zero_resize(out, n + len(memo.glyphs))
		blurred := glyph_blur_step(blur) > 0
		pen := i32(raster.px_round(baseline))
		for &m, gi in memo.glyphs {
			if m.kind != .Mask || f32(m.x + m.w) < vis[0] || f32(m.x) > vis[1] do continue
			y := pen
			if up := sh.glyphs[gi].offset.y; up != 0 do y = i32(raster.px_round(baseline - up * font_scale))
			out[n] = Draw_Glyph{x = m.x, y = y + m.y0, w = m.w, h = m.h, alpha = m.alpha, color = color, opacity = opacity, blurred = blurred}
			n += 1
		}
		non_zero_resize(out, n)
		return
	}
	for g, gi in sh.glyphs {
		color := color if run.colors == nil else highlight_color(run.colors, i32(g.cluster), color)
		if reuse {
			m := &memo.glyphs[gi]
			switch m.kind {
			case .Skip, .Empty:
				continue
			case .Mask:
				if f32(m.x + m.w) < vis[0] || f32(m.x) > vis[1] do continue
				append(out, Draw_Glyph{x = m.x, y = i32(raster.px_round(baseline - g.offset.y * font_scale)) + m.y0, w = m.w, h = m.h, alpha = m.alpha, color = color, opacity = opacity, blurred = glyph_blur_step(blur) > 0})
				continue
			case .Other: // drawn the long way below
			}
		}
		kept: Line_Mask
		defer if memo != nil && !reuse {
			memo.glyphs[gi] = kept
			memo.other ||= kept.kind == .Other
		}
		// Tabs and other controls, and soft hyphens, advance but show nothing.
		if line[g.cluster] < 0x20 || strings.has_prefix(line[g.cluster:], SOFT_HYPHEN) do continue
		kept.kind = .Other
		pen_x := x + (g.x + g.offset.x) * font_scale
		if f == nil && (pen_x < vis[0] || pen_x > vis[1]) do continue
		pen_y := baseline - g.offset.y * font_scale
		gf := ui.fonts.faces[g.face]
		color_bitmap := !shadow && glyph_has_color(gf, int(g.id))
		turn: u8
		if f != nil {
			// Vertical text (vertical.odin): pen positions in the window.
			cp, _ := utf8.decode_rune_in_string(line[g.cluster:])
			turn = 0 if color_bitmap else glyph_turn(f, cp)
			if turn == 0 {
				// Upright: centered on the line's central baseline (half
				// way between the primary font's rounded ascent and
				// descent), its vertical advance running down from where
				// its advance starts.
				a, d := math.round(face.ascent * font_scale), math.round(-face.descent * font_scale)
				center := vmap(f, 0, (baseline - (a - d) / 2) / f.scale).x * f.scale + f.shift.x
				top := vmap(f, (x + g.x * font_scale) / f.scale, 0).y * f.scale + f.shift.y
				gs := gf.em_scale * size
				pen_x = center - glyph_h_advance(gf, u16(g.id), gs) / 2 + g.offset.x * font_scale
				pen_y = top + vertical_advance(gf, u16(g.id), gs) * gs * upright_baseline(gf) - g.offset.y * font_scale
			} else {
				p := vmap(f, pen_x / f.scale, pen_y / f.scale) * f.scale + f.shift
				pen_x, pen_y = p.x, p.y
			}
		}
		if color_bitmap {
			if cg, ok := color_glyph(ui, int(g.face), i32(g.id), size, color); ok {
				dest: Rect
				if cg.vector {
					// Rendered at this size: on whole pixels, as outlines' masks.
					dest = Rect{f32(raster.px_round(pen_x)) + f32(cg.origin.x), f32(raster.px_round(pen_y)) + f32(cg.origin.y), f32(cg.image.w), f32(cg.image.h)}
				} else {
					k := size / cg.strike.ppem
					dest = Rect{math.round(pen_x + f32(cg.strike.bearing_x) * k), math.round(pen_y - f32(cg.strike.bearing_y) * k), f32(cg.image.w), f32(cg.image.h)}
				}
				append(out, Draw_Image{image = cg.image, dest = dest, mask = dest, opacity = opacity})
				continue
			}
			// Bitmaps have no outline to fall back to; COLR and sbix glyphs
			// (too large for a canvas) draw as theirs.
			if gf.kind == .Color_Bitmap do continue
		}
		// Under a transform (but for a whole px move), the outline is
		// rasterized through it, at the pen in the window to a quarter px
		// (a blurred shadow's mask is drawn through it as it is).
		if through {
			pen := [2]f32{pen_x, math.round(pen_y)} if turn == 0 else [2]f32{math.round(pen_x), pen_y}
			at := raster.affine_apply(xf, pen.x, pen.y)
			fx, fy := math.floor(at.x), math.floor(at.y)
			sx, sy := u8(math.round((at.x - fx) * 4)), u8(math.round((at.y - fy) * 4))
			if sx == 4 do fx, sx = fx + 1, 0
			if sy == 4 do fy, sy = fy + 1, 0
			dg, fits := get_device_glyph(ui, int(g.face), i32(g.id), size, {sx, sy}, run.slant, turn, {xf.a, xf.b, xf.c, xf.d})
			if fits {
				if dg.w > 0 && dg.h > 0 {
					append(out, Draw_Glyph{x = i32(raster.px_floor(fx)) + dg.x0, y = i32(raster.px_floor(fy)) + dg.y0, w = dg.w, h = dg.h, alpha = dg.alpha, color = color, opacity = opacity, device = true})
				}
				continue
			}
		}
		gx, gy: i32
		glyph: Glyph
		sub: u8
		if turn == 0 {
			x_floor := math.floor(pen_x)
			sub = u8(math.round((pen_x - x_floor) * 4))
			if sub == 4 {
				x_floor += 1
				sub = 0
			}
			glyph = get_glyph(ui, int(g.face), i32(g.id), size, sub, run.slant, blur)
			gx, gy = i32(raster.px_floor(x_floor)), i32(raster.px_round(pen_y))
		} else {
			// Turned: the line runs along y, which carries the subpixel
			// offset (down for a clockwise turn, up for counterclockwise).
			y_px := math.floor(pen_y) if turn == 1 else math.ceil(pen_y)
			sub = u8(math.round(abs(pen_y - y_px) * 4))
			if sub == 4 {
				y_px += 1 if turn == 1 else -1
				sub = 0
			}
			glyph = get_glyph(ui, int(g.face), i32(g.id), size, sub, run.slant, blur, turn)
			gx, gy = i32(raster.px_round(pen_x)), i32(raster.px_floor(y_px))
		}
		if glyph.w > 0 && glyph.h > 0 {
			append(out, Draw_Glyph {
				x = gx + glyph.x0,
				y = gy + glyph.y0,
				w = glyph.w,
				h = glyph.h,
				alpha = glyph.alpha,
				color = color,
				opacity = opacity,
				blurred = glyph_blur_step(blur) > 0,
			})
			kept = Line_Mask{alpha = glyph.alpha, x = gx + glyph.x0, y0 = glyph.y0, w = glyph.w, h = glyph.h, sub = sub, kind = .Mask}
		} else if verts := huge_glyph_outline(gf, i32(g.id), gf.em_scale * size, run.slant); len(verts) > 0 {
			paint_glyph_tiles(ui, int(g.face), verts, i32(g.id), size, {gx, gy}, sub, run.slant, turn, blur, color, opacity, out)
		} else {
			kept = Line_Mask{sub = sub, kind = .Empty}
		}
	}
}

// The transform text paints through when its glyphs are rasterized
// through it (get_device_glyph): one that does more than move by whole px,
// invertible and finite.
@(private)
glyph_transform :: proc(ui: ^UI) -> (Affine, bool) {
	if ui.paint_ps == nil do return {}, false
	m := ui.paint_ps.xf
	if m.a == 1 && m.b == 0 && m.c == 0 && m.d == 1 && m.e == math.floor(m.e) && m.f == math.floor(m.f) do return {}, false
	for v in ([6]f32{m.a, m.b, m.c, m.d, m.e, m.f}) do if !(abs(v) < 1e7) do return {}, false
	_, ok := raster.affine_invert(m)
	return m, ok
}

// The caret of the focused editable paragraph `i` and the underline of an
// IME composition in it, on its lines (as a textarea's: paint_textarea).
@(private)
paint_rich_caret :: proc(ui: ^UI, i: u32, s: ^Style, opacity, scale: f32, out: ^[dynamic]Draw_Cmd) {
	if !is_rich(ui, i) do return
	text := field_text(ui, i)
	lines, line_h := text_lines(ui, i)
	gen := gen_shift(ui, i)
	caret := int(ui.nodes[i].caret) + gen
	anchor := int(ui.nodes[i].anchor) + gen
	thin := max(1, math.floor(scale))
	if ui.preedit != "" do paint_preedit_lines(ui, i, s, text, caret, lines, line_h, opacity, scale, out)
	if (anchor == caret || ui.preedit != "") && s.caret_color[3] > 0 && ui.caret_on && is_editable(ui, i) && .Selected not_in ui.nodes[i].bits {
		at := caret + int(ui.preedit_cursor)
		l := lines[caret_line(ui, lines, at)]
		cx := math.round(caret_shown_at(ui, i, text, l, at, shown_caret_x(ui, i, text, l, at)) * scale)
		append(out, Draw_Rect{rect = Rect{cx, math.round(l.y * scale), thin, math.round(line_h * scale)}, fill = s.caret_color, opacity = opacity})
	}
}

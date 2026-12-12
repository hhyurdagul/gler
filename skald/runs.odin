package skald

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
// padding and borders do not move lines). Lines are as tall as the tallest
// run's line box, aligned on one baseline. In a right-to-left paragraph the
// boxes show right to left, each whole (bidi reorders text within a run, not
// across runs). The node's caret and selection stay in its own text
// (offsets shift by the ::before text).

@(private)
Text_Run :: struct {
	start, end:  int, // in the node's displayed text (field_text)
	style:       ^Style,
	face:        int,
	lead, trail: f32, // inline-start and inline-end margin, border and padding, px
}

@(private)
has_runs :: #force_inline proc(ui: ^UI, i: u32) -> bool {
	g := ui.nodes[i].gen_inline
	return g[0] || g[1]
}

// Where the node's own text starts in its displayed text.
@(private)
gen_shift :: proc(ui: ^UI, i: u32) -> int {
	return len(ui.nodes[i].gen_text[0]) if ui.nodes[i].gen_inline[0] else 0
}

// The node's displayed text: its runs around `own` (temp-allocated), each
// in its text-transform.
@(private)
run_text :: proc(ui: ^UI, i: u32, own: string) -> string {
	n := &ui.nodes[i]
	b, a := "", ""
	if n.gen_inline[0] do b = transform_text(n.gen_text[0], pseudo_entry(ui, i, .Before).style.text_transform)
	if n.gen_inline[1] do a = transform_text(n.gen_text[1], pseudo_entry(ui, i, .After).style.text_transform)
	return strings.concatenate({b, own, a}, context.temp_allocator)
}

// Node `i`'s runs in reading order, nil without generated runs.
@(private)
node_runs :: proc(ui: ^UI, i: u32) -> []Text_Run {
	if !has_runs(ui, i) do return nil
	n := &ui.nodes[i]
	// The inline-start and inline-end sides: those of the text frame
	// (run_sides), swapped right to left.
	sides := run_sides(ui, i)
	start, end := sides[3], sides[1]
	if n.style.text_dir == .Rtl do start, end = end, start
	box :: proc(ui: ^UI, a, b: int, s: ^Style, start, end: int) -> Text_Run {
		return {a, b, s, style_face(ui, s), s.margin[start] + s.border_width[start] + s.padding[start], s.margin[end] + s.border_width[end] + s.padding[end]}
	}
	out := make([dynamic]Text_Run, 0, 3, context.temp_allocator)
	b := len(n.gen_text[0]) if n.gen_inline[0] else 0
	o := b + len(n.text)
	if n.gen_inline[0] do append(&out, box(ui, 0, b, &pseudo_entry(ui, i, .Before).style, start, end))
	append(&out, Text_Run{b, o, &ui.nodes[i].style, style_face(ui, &ui.nodes[i].style), 0, 0})
	if n.gen_inline[1] do append(&out, box(ui, o, o + len(n.gen_text[1]), &pseudo_entry(ui, i, .After).style, start, end))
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

// Logical px from text[a] of every offset of text[a:b] (b - a + 1 values),
// each run shaped in its style (spaces `justify` px wider) and its box's
// edges taking room where it starts and ends within the range: where a box
// starts, the edge is the pen before its lead (a line starting there takes
// it), and text[b]'s is the pen after all (the trails ending there too).
// Tab stops count from text[a] (the line's start, as it paints: run_pieces),
// the runs' boxes taking room; without `tabs` tabs are plain characters (the
// caller shifts them, wrap_paragraph).
@(private)
run_edges :: proc(ui: ^UI, text: string, a, b: int, runs: []Text_Run, justify: f32 = 0, tabs := true) -> []f32 {
	out := make([]f32, b - a + 1, context.temp_allocator)
	pen: f32
	fixed := -1 // where a box starts: later runs meeting there keep its edge
	for r in runs {
		lo, hi := max(r.start, a), min(r.end, b)
		if lo > hi || (lo == hi && (r.start < a || r.end > b)) do continue
		if r.start >= a {
			if lo != fixed do out[lo - a] = pen
			fixed = lo
			pen += r.lead
		}
		face := &ui.fonts.faces[r.face]
		scale := face.em_scale * r.style.font_size
		opts := line_opts(ui, face, r.style, justify)
		if !tabs do opts.tab = 0
		sh := shape(ui, face, text[lo:hi], at_line_offset(opts, face, r.style, text[lo:hi], pen))
		for p in lo + 1 ..< hi do out[p - a] = pen + sh.edges[p - lo] * scale
		pen += sh.edges[hi - lo] * scale
		if r.end <= b do pen += r.trail
		if hi != fixed || hi == b do out[hi - a] = pen
	}
	return out
}

// The px edges of text[p0:p1] from its start: shaped at one face and
// `opts`, or by its runs (`tabs`: see run_edges).
@(private)
para_edges :: proc(ui: ^UI, face: ^Font_Face, scale: f32, opts: Shape_Opts, text: string, p0, p1: int, runs: []Text_Run, tabs := true) -> []f32 {
	if runs != nil do return run_edges(ui, text, p0, p1, runs, tabs = tabs)
	sh := shape(ui, face, text[p0:p1], opts)
	out := make([]f32, p1 - p0 + 1, context.temp_allocator)
	for e, k in sh.edges do out[k] = e * scale
	return out
}

// The line box of node `i`'s runs (logical px): its height and the
// baseline's distance from its top. Each run's line box (its line height
// around its font's rounded ascent and descent, half-leading floored, with
// the fallback faces the node's runs use) sits on the shared baseline.
// Vertical text centers on each run's primary font (as baseline_of).
@(private)
run_line_box :: proc(ui: ^UI, i: u32) -> (lh, above: f32) {
	below: f32
	extra := ui.nodes[i].text_faces[:]
	vertical := vertical_text(ui, i)
	for r in node_runs(ui, i) {
		face := &ui.fonts.faces[r.face]
		size := r.style.font_size
		asc, desc := math.round(face.ascent * face.em_scale * size), math.round(-face.descent * face.em_scale * size)
		if !vertical do for e in extra {
			if e == 0 do break
			f := &ui.fonts.faces[e - 1]
			asc, desc = max(asc, math.round(f.ascent * f.em_scale * size)), max(desc, math.round(-f.descent * f.em_scale * size))
		}
		rl := line_height_px(ui, face, r.style, extra)
		half := math.floor((rl - asc - desc) / 2)
		above = max(above, half + asc)
		below = max(below, rl - half - asc)
	}
	return above + below, above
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
	tab:          f32, // px from the line's start to where its text starts (tab stops count from there)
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
// laid out from l.x in visual order: left to right, or right to left in a
// right-to-left paragraph. A hyphenated line ends in a hyphen in its last
// run's style; with `room` >= 0 the line ends in "…" within `room` px, in
// the style of the run it cuts (the runs after it dropped). `width` is the
// line's, box edges included.
@(private)
run_pieces :: proc(ui: ^UI, i: u32, text: string, l: Text_Line, runs: []Text_Run, room: f32 = -1) -> (pieces: []Run_Piece, width: f32) {
	out := make([dynamic]Run_Piece, 0, len(runs), context.temp_allocator)
	for r, k in runs {
		lo, hi := max(r.start, l.start), min(r.end, l.end)
		if lo > hi || (lo == hi && (r.start < l.start || r.end > l.end)) do continue
		face := &ui.fonts.faces[r.face]
		append(&out, Run_Piece{run = k, lo = lo, hi = hi, str = text[lo:hi], starts = r.start >= l.start, ends = r.end <= l.end, opts = line_opts(ui, face, r.style, l.justify)})
	}
	if len(out) == 0 do return
	if l.hyphen {
		last := &out[len(out) - 1]
		last.str = strings.concatenate({last.str, hyphen_text(&ui.fonts.faces[runs[last.run].face])}, context.temp_allocator)
	}
	if room >= 0 {
		// The last grapheme boundary of any run that leaves room for "…".
		cut_k, cut_p := 0, 0
		pen: f32
		for &p, k in out {
			r := runs[p.run]
			face := &ui.fonts.faces[r.face]
			scale := face.em_scale * r.style.font_size
			if p.starts do pen += r.lead
			tail := line_width(ui, face, scale, ELLIPSIS, p.opts)
			p.opts = at_line_offset(p.opts, face, r.style, p.str, pen)
			edges := shape(ui, face, p.str, p.opts).edges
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
	// In reading order: a tab stop counts from the line's start, through the
	// pieces before it and their boxes.
	pen: f32
	for &p in out {
		r := runs[p.run]
		face := &ui.fonts.faces[r.face]
		if p.starts do pen += r.lead
		p.tab = pen
		p.opts = at_line_offset(p.opts, face, r.style, p.str, pen)
		p.w = line_width(ui, face, face.em_scale * r.style.font_size, p.str, p.opts)
		pen += p.w + (r.trail if p.ends else 0)
	}
	rtl := ui.nodes[i].style.text_dir == .Rtl
	x := l.x
	for k in 0 ..< len(out) {
		p := &out[len(out) - 1 - k if rtl else k]
		r := runs[p.run]
		lead, trail := r.lead if p.starts else 0, r.trail if p.ends else 0
		p.x = x + (trail if rtl else lead) // the box's left side: its end in rtl
		x += lead + p.w + trail
	}
	return out[:], x - l.x
}

// Line `l` of node `i` as `pieces` (run_pieces) of its `runs`: each box's
// background and borders, then its text's shadows, decorations and glyphs
// (in `color` instead of the runs' own when given; only the node's own run
// then).
@(private)
paint_runs_line :: proc(ui: ^UI, i: u32, l: Text_Line, pieces: []Run_Piece, runs: []Text_Run, opacity, scale: f32, out: ^[dynamic]Draw_Cmd, color: Maybe(Color) = nil) {
	_, above := run_line_box(ui, i)
	baseline := math.round(l.y * scale) + above * scale
	own_only := color != nil
	sides := run_sides(ui, i)
	rtl := ui.nodes[i].style.text_dir == .Rtl
	for pass in 0 ..< 2 {
		for p in pieces {
			r := runs[p.run]
			s := r.style
			own := s == &ui.nodes[i].style
			if own_only && !own do continue
			face := &ui.fonts.faces[r.face]
			size := s.font_size * scale
			grun := style_run(ui, r.face, s)
			grun.opts = p.opts
			x0, x1 := p.x, p.x + p.w
			if pass == 0 {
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
			op := opacity * (1 if own_only || own else s.opacity)
			decos := text_decorations(ui, i, s)
			if !own_only do paint_text_shadows(ui, s, r.face, grun, decos, p.str, x0 * scale, x1 * scale, baseline, scale, op, out)
			if len(decos) > 0 && !own_only do paint_decorations(face, s, decos, x0 * scale, x1 * scale, baseline, scale, op, false, out)
			paint_line(ui, r.face, size, p.str, x0 * scale, baseline, color.? or_else s.color, op, out, grun)
			if len(decos) > 0 && !own_only do paint_decorations(face, s, decos, x0 * scale, x1 * scale, baseline, scale, op, true, out)
		}
	}
}

// The piece of node `i`'s own text among `pieces`, nil when the line has
// none.
@(private)
own_piece :: proc(ui: ^UI, i: u32, pieces: []Run_Piece, runs: []Text_Run) -> ^Run_Piece {
	for &p in pieces do if runs[p.run].style == &ui.nodes[i].style do return &p
	return nil
}

// The fallback faces a node's runs use (other than each run's own face),
// for its fallback faces (they grow each run's line-height: normal and
// line box, run_line_box).
@(private)
add_run_faces :: proc(ui: ^UI, text: string, runs: []Text_Run, faces: ^[MAX_FONT_LIST - 1]u16) {
	for r in runs {
		face := &ui.fonts.faces[r.face]
		glyphs: for g in shape(ui, face, text[r.start:r.end], shape_opts(ui, face, r.style)).glyphs {
			if int(g.face) == r.face do continue
			for k in 0 ..< len(faces) {
				if faces[k] == g.face + 1 do continue glyphs
				if faces[k] == 0 {
					faces[k] = g.face + 1
					continue glyphs
				}
			}
		}
	}
}

@(private)
border_line_styles :: proc(s: ^Style) -> (out: [4]raster.Line_Style) {
	for st, k in s.border_styles do out[k] = line_style(st)
	return
}

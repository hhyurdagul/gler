package skald

import "core:math"
import "core:strings"
import raster "raster"

// Inline runs: a text-bearing node's ::before and ::after text
// (generated.odin) shows before and after its own text, wrapping with it,
// each in its pseudo-element's style as a CSS inline box: its own font,
// size, spacing, color, decorations and shadows; its inline-start and
// inline-end margin, border and padding take room on the line where the
// box starts and ends; its background and borders paint around its text
// (vertical padding and borders do not move lines). Lines are as tall as
// the tallest run's line box, aligned on one baseline. The node's caret and
// selection stay in its own text (offsets shift by the ::before text).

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
	if n.gen_inline[0] do b = transform_text(n.gen_text[0], n.pseudo.style[.Before].text_transform)
	if n.gen_inline[1] do a = transform_text(n.gen_text[1], n.pseudo.style[.After].text_transform)
	return strings.concatenate({b, own, a}, context.temp_allocator)
}

// Node `i`'s runs in reading order, nil without generated runs.
@(private)
node_runs :: proc(ui: ^UI, i: u32) -> []Text_Run {
	if !has_runs(ui, i) do return nil
	n := &ui.nodes[i]
	box :: proc(ui: ^UI, start, end: int, s: ^Style) -> Text_Run {
		return {start, end, s, style_face(ui, s), s.margin[3] + s.border_width[3] + s.padding[3], s.margin[1] + s.border_width[1] + s.padding[1]}
	}
	out := make([dynamic]Text_Run, 0, 3, context.temp_allocator)
	b := len(n.gen_text[0]) if n.gen_inline[0] else 0
	o := b + len(n.text)
	if n.gen_inline[0] do append(&out, box(ui, 0, b, &n.pseudo.style[.Before]))
	append(&out, Text_Run{b, o, &ui.nodes[i].style, style_face(ui, &ui.nodes[i].style), 0, 0})
	if n.gen_inline[1] do append(&out, box(ui, o, o + len(n.gen_text[1]), &n.pseudo.style[.After]))
	return out[:]
}

// Logical px from text[a] of every offset of text[a:b] (b - a + 1 values),
// each run shaped in its style (spaces `justify` px wider) and its box's
// edges taking room where it starts and ends within the range.
@(private)
run_edges :: proc(ui: ^UI, text: string, a, b: int, runs: []Text_Run, justify: f32 = 0) -> []f32 {
	out := make([]f32, b - a + 1, context.temp_allocator)
	pen: f32
	for r in runs {
		lo, hi := max(r.start, a), min(r.end, b)
		if lo > hi || (lo == hi && (r.start < a || r.end > b)) do continue
		if r.start >= a do pen += r.lead
		face := &ui.fonts.faces[r.face]
		scale := face.em_scale * r.style.font_size
		sh := shape(ui, face, text[lo:hi], line_opts(ui, face, r.style, justify))
		for p in lo ..= hi do out[p - a] = pen + sh.edges[p - lo] * scale
		pen += sh.edges[hi - lo] * scale
		if r.end <= b {
			pen += r.trail
			out[hi - a] = pen
		}
	}
	return out
}

// The px edges of text[p0:p1] from its start: shaped at one face and
// `opts`, or by its runs.
@(private)
para_edges :: proc(ui: ^UI, face: ^Font_Face, scale: f32, opts: Shape_Opts, text: string, p0, p1: int, runs: []Text_Run) -> []f32 {
	if runs != nil do return run_edges(ui, text, p0, p1, runs)
	sh := shape(ui, face, text[p0:p1], opts)
	out := make([]f32, p1 - p0 + 1, context.temp_allocator)
	for e, k in sh.edges do out[k] = e * scale
	return out
}

// The line box of node `i`'s runs (logical px): its height and the
// baseline's distance from its top. Each run's line box (its line height
// around its font's rounded ascent and descent, half-leading floored) sits
// on the shared baseline.
@(private)
run_line_box :: proc(ui: ^UI, i: u32) -> (lh, above: f32) {
	below: f32
	for r in node_runs(ui, i) {
		face := &ui.fonts.faces[r.face]
		size := r.style.font_size
		asc, desc := math.round(face.ascent * face.em_scale * size), math.round(-face.descent * face.em_scale * size)
		rl := line_height_px(ui, face, r.style)
		half := math.floor((rl - asc - desc) / 2)
		above = max(above, half + asc)
		below = max(below, rl - half - asc)
	}
	return above + below, above
}

// Line `l` of node `i` (displayed `text`) run by run: each box's background
// and borders, then its text's shadows, decorations and glyphs (in `color`
// instead of the runs' own when given; only the node's own run then).
@(private)
paint_runs_line :: proc(ui: ^UI, i: u32, text: string, l: Text_Line, runs: []Text_Run, opacity, scale: f32, out: ^[dynamic]Draw_Cmd, color: Maybe(Color) = nil) {
	_, above := run_line_box(ui, i)
	baseline := math.round(l.y * scale) + above * scale
	ex := run_edges(ui, text, l.start, l.end, runs, l.justify)
	own_only := color != nil
	for pass in 0 ..< 2 {
		for r in runs {
			lo, hi := max(r.start, l.start), min(r.end, l.end)
			if lo > hi || (lo == hi && (r.start < l.start || r.end > l.end)) do continue
			s := r.style
			if own_only && s != &ui.nodes[i].style do continue
			face := &ui.fonts.faces[r.face]
			size := s.font_size * scale
			grun := style_run(ui, r.face, s)
			grun.opts = line_opts(ui, face, s, l.justify)
			x0 := l.x + ex[lo - l.start]
			x1 := x0 + line_width(ui, face, face.em_scale * s.font_size, text[lo:hi], grun.opts)
			if pass == 0 {
				// The inline box: content area, padding and border; its
				// start and end sides only where it starts and ends.
				if own_only || r.style == &ui.nodes[i].style do continue
				starts, ends := r.start >= l.start, r.end <= l.end
				left := x0 - (s.padding[3] + s.border_width[3] if starts else 0)
				right := x1 + (s.padding[1] + s.border_width[1] if ends else 0)
				asc, desc := math.round(face.ascent * face.em_scale * size), math.round(-face.descent * face.em_scale * size)
				top := baseline - asc - (s.padding[0] + s.border_width[0]) * scale
				bottom := baseline + desc + (s.padding[2] + s.border_width[2]) * scale
				border := s.border_width * scale
				if !starts do border[3] = 0
				if !ends do border[1] = 0
				if s.background[3] > 0 || border != {} {
					rect := Rect{left * scale, top, (right - left) * scale, bottom - top}
					append(out, Draw_Rect{rect = rect, radii = box_radii(s, rect.w / scale, rect.h / scale) * scale, border = border, fill = s.background, border_colors = s.border_colors, border_styles = border_line_styles(s), opacity = opacity * s.opacity})
				}
				continue
			}
			seg := text[lo:hi]
			op := opacity * (1 if own_only || s == &ui.nodes[i].style else s.opacity)
			decos := text_decorations(ui, i, s)
			if !own_only do paint_text_shadows(ui, s, r.face, grun, decos, seg, x0 * scale, x1 * scale, baseline, scale, op, out)
			if len(decos) > 0 && !own_only do paint_decorations(face, s, decos, x0 * scale, x1 * scale, baseline, scale, op, false, out)
			paint_line(ui, r.face, size, seg, x0 * scale, baseline, color.? or_else s.color, op, out, grun)
			if len(decos) > 0 && !own_only do paint_decorations(face, s, decos, x0 * scale, x1 * scale, baseline, scale, op, true, out)
		}
	}
}

// The faces a node's runs draw with, added to its fallback faces (they
// grow line-height: normal).
@(private)
add_run_faces :: proc(ui: ^UI, text: string, runs: []Text_Run, primary: int, faces: ^[MAX_FONT_LIST - 1]u16) {
	add :: proc(faces: ^[MAX_FONT_LIST - 1]u16, primary, f: int) {
		if f == primary do return
		for k in 0 ..< len(faces) {
			if int(faces[k]) == f + 1 do return
			if faces[k] == 0 {
				faces[k] = u16(f + 1)
				return
			}
		}
	}
	for r in runs {
		add(faces, primary, r.face)
		face := &ui.fonts.faces[r.face]
		for g in shape(ui, face, text[r.start:r.end], shape_opts(ui, face, r.style)).glyphs do add(faces, primary, int(g.face))
	}
}

@(private)
border_line_styles :: proc(s: ^Style) -> (out: [4]raster.Line_Style) {
	for st, k in s.border_styles do out[k] = line_style(st)
	return
}

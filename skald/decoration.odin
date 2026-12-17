package skald

import "core:math"

// Text decorations (CSS `text-decoration`): lines under, over or through a
// node's text, from every decorating ancestor in the flow and the node
// itself, each in its own color, style and thickness. Positions and
// thicknesses come from the text's font ('post' and 'OS/2' tables).
// Underlines and overlines paint under the glyphs, line-through over them.

// The decorations on node `i`'s text. A field's value is not part of the
// surrounding text, so a field shows only its own.
@(private)
text_decorations :: proc(ui: ^UI, i: u32, s: ^Style) -> []Decoration {
	if is_field(ui.nodes[i].kind) {
		if s.decoration.lines == {} do return nil
		return slice_one(&s.decoration)
	}
	l := &ui.pools.decorations.items[s.decorations]
	return l.items[:l.count]
}

@(private)
slice_one :: proc(d: ^Decoration) -> []Decoration {
	return ([^]Decoration)(d)[:1]
}

// Draws the lines of `decos` that go under the glyphs (`through` false) or
// over them (true) for text from x0 to x1 on `baseline` (physical px), with
// Chromium's geometry: `auto` thickness is a tenth of the font size
// (`from-font`: the font's), drawn in whole pixels; an underline sits half
// its thickness (at least 1px) below the baseline, a line-through is
// centered on the font's strikeout position and an overline's bottom
// touches the text's top (the ascent, in whole pixels).
@(private)
paint_decorations :: proc(ui: ^UI, face: ^Font_Face, s: ^Style, decos: []Decoration, x0, x1, baseline, scale, opacity: f32, through: bool, out: ^[dynamic]Draw_Cmd) {
	if x1 <= x0 do return
	// Dots, dashes and a wave's columns are drawn where they show only.
	view, shown := paint_visible(ui)
	if !shown do return
	vis := [2]f32{view.x - 1, view.x + view.w + 1}
	units := face.em_scale * s.font_size * scale // physical px per font unit
	snapped := math.round(baseline) // a fractional text-shadow offset
	for d in decos {
		if d.color[3] == 0 do continue
		for line in d.lines {
			if (line == .Line_Through) != through do continue
			metric := face.strike if line == .Line_Through else face.underline
			t: f32
			switch {
			case d.thickness.unit == .Px: t = d.thickness.value * scale
			case d.thickness.value > 0:   t = metric[1] * units // from-font
			case:                         t = s.font_size * scale / 10
			}
			drawn := max(1, math.floor(t))
			top: f32
			switch line {
			case .Underline:    top = snapped + max(1, math.ceil(t / 2))
			case .Line_Through: top = math.ceil(snapped - metric[0] * units - t / 2)
			case .Overline:     top = snapped - math.round(face.ascent * units) - drawn
			}
			paint_stroke(d.style, x0, x1, top, drawn, d.color, opacity, out, vis)
		}
	}
}

// One decoration line of thickness `t` whose top is at `y`; the parts of a
// dotted, dashed or wavy one outside `vis` (an x range: what shows) are
// left out, the pattern still counted from x0.
@(private)
paint_stroke :: proc(style: Decoration_Style, x0, x1, y, t: f32, color: Color, opacity: f32, out: ^[dynamic]Draw_Cmd, vis := [2]f32{-max(f32), max(f32)}) {
	bar :: proc(out: ^[dynamic]Draw_Cmd, r: Rect, radius: f32, color: Color, opacity: f32) {
		append(out, Draw_Rect{rect = r, radii = radius, fill = color, opacity = opacity})
	}
	switch style {
	case .Solid:
		bar(out, {x0, y, x1 - x0, t}, 0, color, opacity)
	case .Double:
		bar(out, {x0, y, x1 - x0, t}, 0, color, opacity)
		bar(out, {x0, y + 2 * t, x1 - x0, t}, 0, color, opacity)
	case .Dotted:
		// Round dots one thickness wide, one apart.
		first := x0 + max(0, math.floor((vis[0] - x0) / (2 * t)) - 1) * 2 * t
		for x := first; x + t <= x1 + 0.5 && x < vis[1]; x += 2 * t do bar(out, {x, y, t, t}, t / 2, color, opacity)
	case .Dashed:
		dash, gap := 3 * t, 2 * t
		first := x0 + max(0, math.floor((vis[0] - x0) / (dash + gap)) - 1) * (dash + gap)
		for x := first; x < x1 && x < vis[1]; x += dash + gap do bar(out, {x, y, min(dash, x1 - x), t}, 0, color, opacity)
	case .Wavy:
		// A sine wave, one pixel column at a time.
		amp := max(1, t)
		period := 6 * max(1, t) + 2
		for x := max(math.floor(x0), math.floor(vis[0])); x < x1 && x < vis[1]; x += 1 {
			dy := amp * math.sin(2 * f32(math.PI) * (x - x0) / period)
			bar(out, {x, y + amp + dy, 1, t}, 0, color, opacity)
		}
	}
}

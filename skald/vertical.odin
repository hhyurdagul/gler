package skald

import "core:math"
import stbtt "vendor:stb/truetype"

// Vertical writing modes (writing-mode, text-orientation).
//
// Layout: a box whose writing mode is vertical while its parent's is not
// (an orthogonal root; the window root may be one) lays out its subtree on
// its own, in logical coordinates: its subtree's physical style fields
// (sizes, edges, insets, overflow) are swapped into logical ones (x the
// inline axis, y the block axis), the usual passes run, and the styles are
// swapped back and the rects mapped to physical ones. Its parent sees
// physical sizes: a pre-pass at the width pass lays it out at an inline size
// of its definite height, else the window's (CSS: orthogonal flows), and the
// final pass runs at the height pass, at the box's final size. A vertical
// box's descendants share its writing mode.
//
// Text: a text-bearing node in a vertical mode keeps its text geometry in
// a logical frame (input_content swaps its content box), so lines, carets,
// selections and hit testing work unchanged there; a V_Frame maps that
// frame to the window, line by line (paint remaps the rects its content
// emits; glyphs turn or stay upright in paint_line).

Writing_Mode :: enum u8 {
	Horizontal_Tb,
	Vertical_Rl, // lines top to bottom, stacked right to left
	Vertical_Lr, // lines top to bottom, stacked left to right
	Sideways_Rl, // as vertical-rl, every glyph turned clockwise
	Sideways_Lr, // lines bottom to top, stacked left to right, glyphs turned counterclockwise
}

Text_Orientation :: enum u8 {
	Mixed,    // upright for CJK and other vertical scripts, turned for the rest
	Upright,  // every glyph upright
	Sideways, // every glyph turned clockwise
}

@(private)
is_vertical :: #force_inline proc(m: Writing_Mode) -> bool {
	return m != .Horizontal_Tb
}

// Whether node `i` lays out its subtree on its own (see above).
@(private)
is_ortho_root :: proc(ui: ^UI, i: u32) -> bool {
	if !is_vertical(ui.nodes[i].style.writing_mode) do return false
	p := ui.nodes[i].parent
	return i == ui.root || p == 0 || !is_vertical(ui.nodes[p].style.writing_mode)
}

// For each logical side (top = block-start, right = inline-end, bottom =
// block-end, left = inline-start), the physical side it is.
@(private)
logical_sides :: proc(m: Writing_Mode) -> [4]int {
	switch m {
	case .Horizontal_Tb:            return {0, 1, 2, 3}
	case .Vertical_Rl, .Sideways_Rl: return {1, 2, 3, 0}
	case .Vertical_Lr:              return {3, 2, 1, 0}
	case .Sideways_Lr:              return {3, 0, 1, 2}
	}
	return {0, 1, 2, 3}
}

@(private)
permute_sides :: proc(a: ^[4]$T, sides: [4]int, to_logical: bool) {
	src := a^
	for j in 0 ..< 4 {
		if to_logical {
			a[j] = src[sides[j]]
		} else {
			a[sides[j]] = src[j]
		}
	}
}

// Swaps a style's layout fields between physical and logical (for mode `m`).
@(private)
swap_style :: proc(s: ^Style, m: Writing_Mode, to_logical: bool) {
	sides := logical_sides(m)
	s.width, s.height = s.height, s.width
	s.min_width, s.min_height = s.min_height, s.min_width
	s.max_width, s.max_height = s.max_height, s.max_width
	permute_sides(&s.padding, sides, to_logical)
	permute_sides(&s.margin, sides, to_logical)
	permute_sides(&s.padding_pct, sides, to_logical)
	permute_sides(&s.margin_pct, sides, to_logical)
	permute_sides(&s.margin_auto, sides, to_logical)
	permute_sides(&s.edge_fixed[0], sides, to_logical)
	permute_sides(&s.edge_fixed[1], sides, to_logical)
	permute_sides(&s.border_width, sides, to_logical)
	permute_sides(&s.inset, sides, to_logical)
	s.overflow[0], s.overflow[1] = s.overflow[1], s.overflow[0]
	if s.aspect_ratio > 0 do s.aspect_ratio = 1 / s.aspect_ratio
}

@(private)
swap_subtree :: proc(ui: ^UI, i: u32, m: Writing_Mode, to_logical: bool) {
	swap_style(&ui.nodes[i].style, m, to_logical)
	for c := ui.nodes[i].first_child; c != 0; c = ui.nodes[c].next_sibling do swap_subtree(ui, c, m, to_logical)
}

// A logical rect (relative to the orthogonal root's logical origin) in
// window coordinates, the root's border box being `p`.
@(private)
to_physical :: proc(r: Rect, p: Rect, m: Writing_Mode) -> Rect {
	switch m {
	case .Horizontal_Tb:             return r
	case .Vertical_Rl, .Sideways_Rl: return {p.x + p.w - (r.y + r.h), p.y + r.x, r.h, r.w}
	case .Vertical_Lr:               return {p.x + r.y, p.y + r.x, r.h, r.w}
	case .Sideways_Lr:               return {p.x + r.y, p.y + p.h - (r.x + r.w), r.h, r.w}
	}
	return r
}

@(private)
map_subtree :: proc(ui: ^UI, i: u32, p: Rect, m: Writing_Mode, root: bool) {
	n := &ui.nodes[i]
	if !root do n.rect = to_physical(n.rect, p, m)
	n.text_size = {n.text_size.y, n.text_size.x}
	for c := n.first_child; c != 0; c = ui.nodes[c].next_sibling do map_subtree(ui, c, p, m, false)
}

// The width pass's (axis 0) and the height pass's (axis 1) bottom-up size
// of orthogonal root `r` (see layout.odin: measure).
@(private)
measure_vertical :: proc(ui: ^UI, r: u32, axis: int) -> f32 {
	if axis == 1 do return ui.nodes[r].fit[1] // from the width pass
	s := &ui.nodes[r].style
	room := ui.size.y
	if h, ok := box_size(s, s.height, 1, -1); ok do room = h
	layout_vertical(ui, r, room, false)
	return ui.nodes[r].fit[0]
}

// Lays out orthogonal root `r`'s subtree in logical coordinates: with
// `final`, at its border box (set by its parent) and mapped to the window;
// otherwise at an inline size fitting `room`, for its sizes only.
@(private)
layout_vertical :: proc(ui: ^UI, r: u32, room: f32, final: bool) {
	p := ui.nodes[r].rect
	m := ui.nodes[r].style.writing_mode
	swap_subtree(ui, r, m, true)
	outer := ui.vertical_inner
	ui.vertical_inner = r
	measure(ui, r, 0)
	n := &ui.nodes[r]
	inline := p.h
	if !final {
		if _, ok := box_size(&n.style, n.style.width, 0, -1); ok {
			inline = n.fit[0]
		} else {
			inline = min(n.fit[0], max(n.content_fit[0], room)) // fit-content
		}
	}
	n.rect = {0, 0, inline, p.w}
	arrange(ui, r, 0)
	measure(ui, r, 1)
	if final {
		ui.nodes[r].rect.h = p.w
		arrange(ui, r, 1)
	}
	ui.vertical_inner = outer
	n = &ui.nodes[r]
	fit, content_fit := n.fit, n.content_fit
	swap_subtree(ui, r, m, false)
	if final {
		map_subtree(ui, r, p, m, true)
	} else {
		n.fit = {fit[1], inline}
		n.content_fit = {content_fit[1], content_fit[0]}
	}
	ui.nodes[r].rect = p
}

// --- Text in a vertical frame ---

// Whether node `i` shows its text vertically (a text-bearing node in a
// vertical writing mode).
@(private)
vertical_text :: proc(ui: ^UI, i: u32) -> bool {
	if !is_vertical(ui.nodes[i].style.writing_mode) do return false
	#partial switch ui.nodes[i].kind {
	case .Text, .Button, .Option, .Tab, .Tooltip, .Checkbox, .Toggle, .Radio, .Input, .Textarea, .Dropdown:
		return true
	}
	return false
}

// The text size of node `i` in its text frame (logical for vertical text;
// Node.text_size is physical).
@(private)
frame_text_size :: proc(ui: ^UI, i: u32) -> [2]f32 {
	t := ui.nodes[i].text_size
	return {t.y, t.x} if vertical_text(ui, i) else t
}

// Maps a vertical text node's logical frame to the window: `c` is its
// physical content box, the logical frame's content box is {c.x, c.y, c.h,
// c.w}; lines start at `band0` (logical y) every `lh`.
@(private)
V_Frame :: struct {
	mode:   Writing_Mode,
	orient: Text_Orientation,
	c:      Rect,
	band0:  f32,
	lh:     f32,
	scale:  f32, // physical px per logical px (paint)
}

@(private)
frame_of :: proc(ui: ^UI, i: u32, scale: f32) -> (f: V_Frame, ok: bool) {
	if !vertical_text(ui, i) do return
	s := &ui.nodes[i].style
	r := ui.nodes[i].rect
	f.mode, f.orient, f.scale = s.writing_mode, s.text_orientation, scale
	f.c = {
		r.x + s.border_width[3] + s.padding[3],
		r.y + s.border_width[0] + s.padding[0],
		r.w - s.border_width[1] - s.border_width[3] - s.padding[1] - s.padding[3],
		r.h - s.border_width[0] - s.border_width[2] - s.padding[0] - s.padding[2],
	}
	lines, lh := text_lines(ui, i)
	f.band0, f.lh = lines[0].y, max(lh, 1)
	return f, true
}

// A logical frame point (logical px) in the window.
@(private)
vmap :: proc(f: ^V_Frame, lx, ly: f32) -> [2]f32 {
	c := f.c
	u, b := lx - c.x, ly - c.y
	switch f.mode {
	case .Horizontal_Tb:             return {lx, ly}
	case .Vertical_Rl, .Sideways_Rl: return {c.x + c.w - b, c.y + u}
	case .Vertical_Lr:
		// Lines stack from the left, each with its over side on the right.
		k := math.floor((ly - f.band0) / f.lh)
		t := ly - (f.band0 + k * f.lh)
		return {c.x + (f.band0 - c.y) + (k + 1) * f.lh - t, c.y + u}
	case .Sideways_Lr:               return {c.x + b, c.y + c.h - u}
	}
	return {lx, ly}
}

// A logical frame rect (within one line) in the window.
@(private)
vmap_rect :: proc(f: ^V_Frame, r: Rect) -> Rect {
	if f.mode == .Vertical_Lr {
		// Its line from its middle, then flipped within that line.
		k := math.floor((r.y + r.h / 2 - f.band0) / f.lh)
		top := f.band0 + k * f.lh
		col := f.c.x + (f.band0 - f.c.y) + k * f.lh
		return {col + f.lh - (r.y - top) - r.h, f.c.y + (r.x - f.c.x), r.h, r.w}
	}
	a, b := vmap(f, r.x, r.y), vmap(f, r.x + r.w, r.y + r.h)
	return {min(a.x, b.x), min(a.y, b.y), abs(b.x - a.x), abs(b.y - a.y)}
}

// The logical frame point at window point `p` (hit testing).
@(private)
vunmap :: proc(f: ^V_Frame, p: [2]f32) -> [2]f32 {
	c := f.c
	switch f.mode {
	case .Horizontal_Tb:             return p
	case .Vertical_Rl, .Sideways_Rl: return {c.x + (p.y - c.y), c.y + (c.x + c.w - p.x)}
	case .Vertical_Lr:
		d := p.x - (c.x + (f.band0 - c.y))
		k := math.floor(d / f.lh)
		return {c.x + (p.y - c.y), f.band0 + k * f.lh + ((k + 1) * f.lh - d)}
	case .Sideways_Lr:               return {c.x + (c.y + c.h - p.y), c.y + (p.x - c.x)}
	}
	return p
}

// A window offset (a text shadow's) as the logical frame offset that maps
// to it.
@(private)
vunmap_offset :: proc(f: ^V_Frame, d: [2]f32) -> [2]f32 {
	if f.mode == .Sideways_Lr do return {-d.y, d.x}
	return {d.y, -d.x}
}

// A clip rect (physical px) in the logical frame content paints in, in the
// window; unchanged outside vertical text.
@(private)
vclip :: proc(ui: ^UI, r: Rect) -> Rect {
	f := ui.vframe
	if f == nil do return r
	s := f.scale
	m := vmap_rect(f, {r.x / s, r.y / s, r.w / s, r.h / s})
	return {m.x * s, m.y * s, m.w * s, m.h * s}
}

// Window rects of the draw commands a vertical text node's content emitted
// in its logical frame (physical px): rects and polygons (glyphs, images and
// clips are placed in the window already).
@(private)
remap_cmds :: proc(f: ^V_Frame, cmds: []Draw_Cmd) {
	s := f.scale
	for &cmd in cmds {
		#partial switch &d in cmd {
		case Draw_Rect:
			r := vmap_rect(f, {d.rect.x / s, d.rect.y / s, d.rect.w / s, d.rect.h / s})
			d.rect = {r.x * s, r.y * s, r.w * s, r.h * s}
			// Each logical side's border on the window side it maps to (a
			// line's over side is the right one but in sideways-lr).
			sides := logical_sides(.Sideways_Lr if f.mode == .Sideways_Lr else .Vertical_Rl)
			permute_sides(&d.border, sides, false)
			permute_sides(&d.border_colors, sides, false)
			permute_sides(&d.border_styles, sides, false)
		case Draw_Polygon:
			for &e in d.edges {
				a, b := vmap(f, e[0] / s, e[1] / s), vmap(f, e[2] / s, e[3] / s)
				e = {a.x * s, a.y * s, b.x * s, b.y * s}
			}
		}
	}
}

// How a glyph of `cp` shows in frame `f`: 0 upright, 1 turned clockwise,
// 3 turned counterclockwise.
@(private)
glyph_turn :: proc(f: ^V_Frame, cp: rune) -> u8 {
	switch f.mode {
	case .Horizontal_Tb: return 0
	case .Sideways_Rl:   return 1
	case .Sideways_Lr:   return 3
	case .Vertical_Rl, .Vertical_Lr:
	}
	switch f.orient {
	case .Upright:  return 0
	case .Sideways: return 1
	case .Mixed:
	}
	return 0 if upright_rune(cp) else 1
}

// Characters that stand upright in vertical text (text-orientation: mixed):
// those of Unicode Vertical_Orientation U, Tu and Tr (CJK, kana, Hangul,
// Yi, fullwidth forms, CJK symbols and punctuation, emoji and other pictographs),
// approximated by block.
@(private)
upright_rune :: proc(cp: rune) -> bool {
	switch cp {
	case 0x00A7, 0x00A9, 0x00AE, 0x00B1, 0x00BC ..= 0x00BE, 0x00D7, 0x00F7: return true
	case 0x1100 ..= 0x11FF: return true // Hangul Jamo
	case 0x2100 ..= 0x214F: return true // letterlike symbols
	case 0x2160 ..= 0x218F: return true // number forms
	case 0x2460 ..= 0x24FF: return true // enclosed alphanumerics
	case 0x25A0 ..= 0x27BF: return true // shapes, symbols, dingbats
	case 0x2B50 ..= 0x2B59: return true
	case 0x2E80 ..= 0x2FFF: return true // CJK radicals, Kangxi, description characters
	case 0x3000 ..= 0x9FFF: return true // CJK symbols, kana, Bopomofo, Hangul compatibility, CJK ideographs
	case 0xA000 ..= 0xA4CF: return true // Yi
	case 0xA960 ..= 0xA97F, 0xAC00 ..= 0xD7FF: return true // Hangul
	case 0xE000 ..= 0xFAFF: return true // private use, CJK compatibility ideographs
	case 0xFE10 ..= 0xFE1F, 0xFE30 ..= 0xFE6F: return true // vertical, compatibility and small forms
	case 0xFF01 ..= 0xFF60, 0xFFE0 ..= 0xFFE7: return true // fullwidth forms
	case 0xFF61 ..= 0xFFDC: return true // halfwidth kana, Hangul
	case 0x1F000 ..= 0x1FAFF: return true // emoji, game symbols, pictographs
	case 0x20000 ..= 0x3FFFD: return true // CJK extensions
	}
	return false
}

// Glyph `g`'s vertical advance in font units: 'vmtx' when the face has it,
// else its ascent plus descent (as browsers synthesize: each rounded to
// whole px at `px_per_unit`, when given).
@(private)
vertical_advance :: proc(face: ^Font_Face, g: u16, px_per_unit: f32 = 0) -> f32 {
	start := int(face.info.fontstart)
	vhea, has_vhea := cff2_table(face.data, start, "vhea")
	vmtx, has_vmtx := cff2_table(face.data, start, "vmtx")
	if has_vhea && has_vmtx && len(vhea) >= 36 {
		n, _ := cff2_read(vhea, 34, 2)
		if n > 0 {
			k := min(int(g), n - 1)
			if adv, ok := cff2_read(vmtx, 4 * k, 2); ok do return f32(adv)
		}
	}
	if px_per_unit > 0 do return (math.round(face.ascent * px_per_unit) + math.round(-face.descent * px_per_unit)) / px_per_unit
	return face.ascent - face.descent
}

// Where an upright glyph's baseline sits below the top of its vertical
// advance, as a fraction of it: the OS/2 typographic ascent over ascent
// plus descent (an ideographic em box's 0.88), else the hhea ones'.
@(private)
upright_baseline :: proc(face: ^Font_Face) -> f32 {
	if os2, ok := cff2_table(face.data, int(face.info.fontstart), "OS/2"); ok && len(os2) >= 72 {
		a, _ := cff2_read(os2, 68, 2)
		d, _ := cff2_read(os2, 70, 2)
		asc, desc := f32(i16(a)), f32(i16(d))
		if asc - desc > 0 do return asc / (asc - desc)
	}
	return face.ascent / max(face.ascent - face.descent, 1)
}

// A glyph's horizontal advance in px at font units scale `k`.
@(private)
glyph_h_advance :: proc(face: ^Font_Face, g: u16, k: f32) -> f32 {
	advance, lsb: i32
	stbtt.GetGlyphHMetrics(&face.info, i32(g), &advance, &lsb)
	return f32(advance) * k
}

// Glyph mask `g` turned a quarter turn (`turn` 1: clockwise, 3:
// counterclockwise) about its pen position.
@(private)
turn_glyph :: proc(g: Glyph, turn: u8, allocator := context.allocator) -> Glyph {
	out := Glyph{w = g.h, h = g.w}
	if g.w <= 0 || g.h <= 0 do return out
	out.alpha = make([]u8, len(g.alpha), allocator)
	w, h := int(g.w), int(g.h)
	if turn == 1 {
		out.x0, out.y0 = -(g.y0 + g.h), g.x0
		for j in 0 ..< h do for i in 0 ..< w do out.alpha[i * h + (h - 1 - j)] = g.alpha[j * w + i]
	} else {
		out.x0, out.y0 = g.y0, -(g.x0 + g.w)
		for j in 0 ..< h do for i in 0 ..< w do out.alpha[(w - 1 - i) * h + j] = g.alpha[j * w + i]
	}
	return out
}

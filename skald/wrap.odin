package skald

import "core:strings"
import "core:unicode/utf8"
import stbtt "vendor:stb/truetype"

// Text layout: the lines of every text, button and textarea, computed by
// layout once the node's width is known and read by paint, hit testing,
// selection and carets. Text shows as written: '\n' always breaks; with
// `white-space: pre-wrap` (the initial value) lines also wrap at spaces, and
// with `overflow-wrap` other than normal a word too long for its line breaks
// between characters. Spaces at a wrap hang past the line's end (as in CSS).

// One line: a byte range of the node's text (a '\n' that ends it is not
// included; spaces before a wrap are) and the width of its ink-bearing part.
@(private)
Line :: struct {
	start, end: i32,
	width:      f32,
}

// A line placed in window coordinates, logical px.
@(private)
Text_Line :: struct {
	start, end: int,
	x, y:       f32,
	width:      f32,
}

// The face, its scale (font units to px) and the line height for a style.
@(private)
text_face :: proc(ui: ^UI, s: ^Style) -> (face_index: int, face: ^Font_Face, scale, line_h: f32) {
	face_index = face_for(ui, s.font, s.font_weight)
	face = &ui.fonts.faces[face_index]
	scale = face.em_scale * s.font_size
	line_h = line_height_px(face, s)
	return
}

// The widest line without wrapping (max-content) and the widest part wrapping
// cannot break (min-content: a word, or a character with overflow-wrap:
// anywhere).
@(private)
text_widths :: proc(ui: ^UI, text: string, s: ^Style) -> (max_w, min_w: f32) {
	_, face, scale, _ := text_face(ui, s)
	wraps := s.white_space == .Pre_Wrap
	rest := text
	for {
		nl := strings.index_byte(rest, '\n')
		para := rest if nl < 0 else rest[:nl]
		max_w = max(max_w, line_width(face, scale, para))
		if wraps {
			if s.overflow_wrap == .Anywhere {
				for r in para do min_w = max(min_w, line_width(face, scale, utf8.runes_to_string({r}, context.temp_allocator)))
			} else {
				words := para
				for word in strings.split_iterator(&words, " ") do min_w = max(min_w, line_width(face, scale, word))
			}
		}
		if nl < 0 do break
		rest = rest[nl + 1:]
	}
	if !wraps do min_w = max_w
	return
}

// Lays out node `i`'s text at content width `width` into ui.lines and sets
// its line range and text_size. Returns the text's height.
@(private)
wrap_node :: proc(ui: ^UI, i: u32, width: f32) -> f32 {
	s := &ui.nodes[i].style
	_, face, scale, line_h := text_face(ui, s)
	text := field_text(ui, i)
	first := len(ui.lines)
	wraps := s.white_space == .Pre_Wrap && ui.nodes[i].kind != .Input && ui.nodes[i].kind != .Dropdown // one line
	wrap_text(face, scale, text, width, wraps, s.overflow_wrap != .Normal, &ui.lines)
	count := len(ui.lines) - first
	ui.nodes[i].line_first = u32(first)
	ui.nodes[i].line_count = u32(count)
	widest: f32
	for l in ui.lines[first:] do widest = max(widest, l.width)
	ui.nodes[i].text_size = {widest, f32(count) * line_h}
	return f32(count) * line_h
}

// The text a node's lines are laid out from: a field's value with the IME
// composition in it, any other node's text.
@(private)
field_text :: proc(ui: ^UI, i: u32) -> string {
	if is_field(ui.nodes[i].kind) {
		text, _ := display_text(ui, i)
		return text
	}
	return ui.nodes[i].text
}

@(private)
node_lines :: proc(ui: ^UI, i: u32) -> []Line {
	first := int(ui.nodes[i].line_first)
	return ui.lines[first:first + int(ui.nodes[i].line_count)]
}

// Breaks `text` into lines no wider than `width` (when `wraps`), one at least
// per paragraph. Each line holds one character at least.
@(private)
wrap_text :: proc(face: ^Font_Face, scale: f32, text: string, width: f32, wraps, break_words: bool, out: ^[dynamic]Line) {
	start := 0
	for {
		nl := strings.index_byte(text[start:], '\n')
		end := len(text) if nl < 0 else start + nl
		if wraps {
			wrap_paragraph(face, scale, text, start, end, width, break_words, out)
		} else {
			append(out, Line{i32(start), i32(end), line_width(face, scale, text[start:end])})
		}
		if nl < 0 do break
		start = end + 1
	}
}

@(private)
wrap_paragraph :: proc(face: ^Font_Face, scale: f32, text: string, p0, p1: int, width: f32, break_words: bool, out: ^[dynamic]Line) {
	if p0 == p1 {
		append(out, Line{i32(p0), i32(p1), 0})
		return
	}
	line_start := p0
	outer: for line_start < p1 {
		pen, ink: f32    // pen position; width up to the last non-space
		prev: i32        // previous glyph, for kerning
		brk := -1        // where the next line would start after a space run
		brk_ink: f32     // the line's width if it ended there
		off := line_start
		for off < p1 {
			r, size := utf8.decode_rune_in_string(text[off:])
			g := stbtt.FindGlyphIndex(&face.info, r)
			adv, lsb: i32
			stbtt.GetGlyphHMetrics(&face.info, g, &adv, &lsb)
			step := f32(adv) * scale
			if prev != 0 do step += f32(stbtt.GetGlyphKernAdvance(&face.info, prev, g)) * scale
			if r == ' ' {
				// Spaces never overflow (they hang); the line can break after them.
				pen += step
				prev = g
				off += size
				if off >= p1 || text[off] != ' ' {
					brk, brk_ink = off, ink
				}
				continue
			}
			if pen + step > width + 0.01 && off > line_start {
				if brk > line_start {
					append(out, Line{i32(line_start), i32(brk), brk_ink})
					line_start = brk
					continue outer
				}
				if break_words {
					append(out, Line{i32(line_start), i32(off), ink})
					line_start = off
					continue outer
				}
				// No break yet: the word overflows until the next space.
			}
			pen += step
			ink = pen
			prev = g
			off += size
		}
		append(out, Line{i32(line_start), i32(p1), ink})
		return
	}
}

// The node's lines placed in its content box (window coordinates, logical px),
// aligned by text-align; a button's block is centered vertically, a
// textarea's scrolled, a checkbox's label placed after its indicator.
@(private)
text_lines :: proc(ui: ^UI, i: u32) -> (lines: []Text_Line, line_h: f32) {
	s := &ui.nodes[i].style
	_, _, _, line_h = text_face(ui, s)
	content := input_content(ui, i)
	if offset := label_offset(ui, i); offset > 0 {
		content.x += offset
		content.w -= offset
	}
	top := content.y
	#partial switch ui.nodes[i].kind {
	case .Button, .Checkbox, .Toggle, .Dropdown, .Option: top += (content.h - ui.nodes[i].text_size.y) / 2
	case .Textarea:                   top -= ui.nodes[i].text_scroll.y
	}
	src := node_lines(ui, i)
	out := make([]Text_Line, max(len(src), 1), context.temp_allocator)
	if len(src) == 0 {
		out[0] = {0, 0, content.x, top, 0}
		return out, line_h
	}
	for l, k in src {
		x := content.x
		switch s.text_align {
		case .Start:
		case .Center: x += (content.w - l.width) / 2
		case .End:    x += content.w - l.width
		}
		out[k] = {int(l.start), int(l.end), x, top + f32(k) * line_h, l.width}
	}
	return out, line_h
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
	return line.x + input_text_x(ui, i, text[line.start:], clamp(at, line.start, line.end) - line.start)
}

package gler

import "core:math"

// Checkboxes and toggles: an indicator (a box, or a pill with a knob) before
// the label. Checked, it is filled with `accent-color` (opaque), as browsers
// do for native checkboxes; unchecked, a box outlined (toggle: a track
// tinted) in the text color. A click or Space flips it and reports a Change
// event. A checkbox may be neither (set_indeterminate: filled, with a dash); a
// click checks it then.

@(private)
CHECK_GAP :: 8 // px between the indicator and the label

// Size of node `i`'s indicator: about 1em square, a toggle 1.8em wide.
@(private)
indicator_size :: proc(ui: ^UI, i: u32) -> [2]f32 {
	fs := ui.nodes[i].style.font_size
	h := math.round(fs * 1.15)
	if ui.nodes[i].kind == .Toggle do return {math.round(h * 1.75), h}
	return {h, h}
}

// Where the label starts, from the content box's left edge.
@(private)
label_offset :: proc(ui: ^UI, i: u32) -> f32 {
	if !has_indicator(ui.nodes[i].kind) do return 0
	return indicator_size(ui, i).x + (CHECK_GAP if ui.nodes[i].text != "" else 0)
}

// How far the label starts after the content box's left edge: the room of
// the indicator, which comes first in the text's direction (on the right in
// right-to-left text, the label then at the left edge).
@(private)
label_shift :: proc(ui: ^UI, i: u32) -> f32 {
	return 0 if ui.nodes[i].style.text_dir == .Rtl else label_offset(ui, i)
}

// Flips a checkbox or toggle the user operated.
@(private)
toggle_checked :: proc(ui: ^UI, i: u32) {
	if .Disabled in ui.nodes[i].flags do return
	set_flag(ui, i, .Indeterminate, false) // (not checked: it is now)
	set_flag(ui, i, .Checked, .Checked not_in ui.nodes[i].flags)
	field_event(ui, .Change, i)
}

@(private)
paint_indicator :: proc(ui: ^UI, i: u32, s: ^Style, opacity, scale: f32, out: ^[dynamic]Draw_Cmd) {
	c := input_content(ui, i)
	size := indicator_size(ui, i)
	rtl := s.text_dir == .Rtl // mirrored: the indicator at the right, a toggle's knob on at the left
	box := Rect{c.x + c.w - size.x if rtl else c.x, c.y + (c.h - size.y) / 2, size.x, size.y}
	mixed := .Indeterminate in ui.nodes[i].flags
	on := mixed || .Checked in ui.nodes[i].flags
	accent := s.accent_color
	accent[3] = 255
	ink := s.color
	if ui.nodes[i].kind == .Toggle {
		track := ink
		track[3] = u8(f32(ink[3]) * 0.3)
		append(out, Draw_Rect{rect = snap(scaled(box, scale)), radii = size.y * scale / 2, fill = accent if on else track, opacity = opacity})
		if d := size.y - 4; d > 0 { // none on a toggle too small to hold one
			knob := Rect{box.x + (box.w - d - 2 if on != rtl else 2), box.y + 2, d, d}
			append(out, Draw_Rect{rect = snap(scaled(knob, scale)), radii = d * scale / 2, fill = {255, 255, 255, 255}, opacity = opacity})
		}
		return
	}
	if ui.nodes[i].kind == .Radio {
		// A ring; checked, an accent disc with a white dot.
		if !on {
			edge := ink
			edge[3] = u8(f32(ink[3]) * 0.6)
			w := max(1, math.floor(1.5 * scale))
			append(out, Draw_Rect{rect = snap(scaled(box, scale)), radii = size.y * scale / 2, border = {w, w, w, w}, border_colors = all_sides(edge), opacity = opacity})
			return
		}
		append(out, Draw_Rect{rect = snap(scaled(box, scale)), radii = size.y * scale / 2, fill = accent, opacity = opacity})
		d := math.round(size.y * 0.4)
		dot := Rect{box.x + (box.w - d) / 2, box.y + (box.h - d) / 2, d, d}
		append(out, Draw_Rect{rect = snap(scaled(dot, scale)), radii = d * scale / 2, fill = {255, 255, 255, 255}, opacity = opacity})
		return
	}
	radius := math.round(size.y * 0.22) * scale
	if !on {
		edge := ink
		edge[3] = u8(f32(ink[3]) * 0.6)
		w := max(1, math.floor(1.5 * scale))
		append(out, Draw_Rect{rect = snap(scaled(box, scale)), radii = radius, border = {w, w, w, w}, border_colors = all_sides(edge), opacity = opacity})
		return
	}
	append(out, Draw_Rect{rect = snap(scaled(box, scale)), radii = radius, fill = accent, opacity = opacity})
	if mixed { // a dash
		w, h := math.round(size.x * 0.5), max(2, math.round(size.y * 0.14))
		dash := Rect{box.x + (box.w - w) / 2, box.y + (box.h - h) / 2, w, h}
		append(out, Draw_Rect{rect = snap(scaled(dash, scale)), fill = {255, 255, 255, 255}, opacity = opacity})
		return
	}
	// The check mark: Inter's ✓, white, centered in the box.
	face_index := face_for(ui, s.font, 700)
	face := ui.fonts.faces[face_index]
	glyph_size := size.y * 0.85
	mark := "\u2713"
	w := line_width(ui, face, face.em_scale * glyph_size, mark)
	x := box.x + (box.w - w) / 2
	ascent := face.ascent * face.em_scale * glyph_size
	glyph_h := (face.ascent - face.descent) * face.em_scale * glyph_size
	baseline := math.round((box.y + (box.h - glyph_h) / 2) * scale + ascent * scale)
	paint_line(ui, face_index, glyph_size * scale, mark, x * scale, baseline, {255, 255, 255, 255}, opacity, out)
}
